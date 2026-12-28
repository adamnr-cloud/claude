/* A top bar and wallpaper in the style of GNOME Shell, which doesn't run on
   the Hurd.  It follows the same settings as GNOME: background, clock, fonts,
   themes and dark style.

   hurd-topbar --write-settings DIR   write DIR/gtk-3.0/settings.ini and exit
   hurd-topbar                        show the bar

   Copyright (C) 2026 the hurd-fb authors.  GPL version 3 or later.  */

#include <string.h>
#include <stdlib.h>
#include <signal.h>
#include <gtk/gtk.h>
#include <gdk/gdkx.h>
#include <X11/Xatom.h>
#include <cairo-xlib.h>
#include <gio/gdesktopappinfo.h>

#ifndef DEFAULT_BACKGROUND
#define DEFAULT_BACKGROUND ""
#endif
#ifndef DEFAULT_BACKGROUND_DARK
#define DEFAULT_BACKGROUND_DARK DEFAULT_BACKGROUND
#endif

static GSettings *interface, *background;
static GtkWidget *clock_label;

static gboolean
prefers_dark (void)
{
  gchar *scheme = g_settings_get_string (interface, "color-scheme");
  gboolean dark = !strcmp (scheme, "prefer-dark");
  g_free (scheme);
  return dark;
}


/* GTK 3 programs get these from gnome-settings-daemon in GNOME.  */

static int
write_settings (const char *dir)
{
  static const char *const keys[][2] = {
    { "gtk-theme", "gtk-theme-name" },
    { "icon-theme", "gtk-icon-theme-name" },
    { "font-name", "gtk-font-name" },
    { "cursor-theme", "gtk-cursor-theme-name" },
  };
  GKeyFile *file = g_key_file_new ();
  gchar *sub = g_build_filename (dir, "gtk-3.0", NULL);
  gchar *path = g_build_filename (sub, "settings.ini", NULL);
  GError *error = NULL;
  gsize i;

  for (i = 0; i < G_N_ELEMENTS (keys); i++)
    {
      gchar *value = g_settings_get_string (interface, keys[i][0]);
      g_key_file_set_string (file, "Settings", keys[i][1], value);
      g_free (value);
    }
  g_key_file_set_integer (file, "Settings", "gtk-cursor-theme-size",
                          g_settings_get_int (interface, "cursor-size"));
  g_key_file_set_boolean (file, "Settings",
                          "gtk-application-prefer-dark-theme",
                          prefers_dark ());
  g_mkdir_with_parents (sub, 0700);
  if (!g_key_file_save_to_file (file, path, &error))
    {
      g_printerr ("hurd-topbar: %s\n", error->message);
      return 1;
    }
  return 0;
}


/* Wallpaper.  */

static GdkPixbuf *
load_background (int width, int height)
{
  gchar *uri = g_settings_get_string (background, prefers_dark ()
                                      ? "picture-uri-dark" : "picture-uri");
  gchar *path = g_str_has_prefix (uri, "file://")
                ? g_filename_from_uri (uri, NULL, NULL) : g_strdup (uri);
  const char *fallback = prefers_dark () ? DEFAULT_BACKGROUND_DARK
                                         : DEFAULT_BACKGROUND;
  GdkPixbuf *image = NULL, *scaled = NULL;

  if (path && *path)
    image = gdk_pixbuf_new_from_file (path, NULL);
  if (!image && *fallback)
    image = gdk_pixbuf_new_from_file (fallback, NULL);
  g_free (path);
  g_free (uri);

  /* Like "zoom", GNOME's default: fill the screen and cut off the rest.  */
  if (image)
    {
      double w = gdk_pixbuf_get_width (image);
      double h = gdk_pixbuf_get_height (image);
      double scale = MAX (width / w, height / h);

      if (w == width && h == height)
        return image;
      scaled = gdk_pixbuf_new (GDK_COLORSPACE_RGB, FALSE, 8, width, height);
      gdk_pixbuf_composite (image, scaled, 0, 0, width, height,
                            (width - w * scale) / 2, (height - h * scale) / 2,
                            scale, scale, GDK_INTERP_BILINEAR, 255);
      g_object_unref (image);
    }
  return scaled;
}

static void
set_background (void)
{
  GdkScreen *screen = gdk_screen_get_default ();
  GdkWindow *root = gdk_screen_get_root_window (screen);
  Display *dpy = GDK_SCREEN_XDISPLAY (screen);
  Window xroot = GDK_WINDOW_XID (root);
  int width = gdk_window_get_width (root), height = gdk_window_get_height (root);
  static Pixmap pixmap;
  Pixmap old = pixmap;
  cairo_surface_t *surface;
  cairo_t *cr;
  GdkPixbuf *image;
  gchar *name;
  GdkRGBA colour;

  if (g_settings_get_enum (background, "picture-options") == 0) /* none */
    image = NULL;
  else
    image = load_background (width, height);

  pixmap = XCreatePixmap (dpy, xroot, width, height,
                          DefaultDepthOfScreen (GDK_SCREEN_XSCREEN (screen)));
  surface = cairo_xlib_surface_create
    (dpy, pixmap, DefaultVisualOfScreen (GDK_SCREEN_XSCREEN (screen)),
     width, height);
  cr = cairo_create (surface);
  name = g_settings_get_string (background, "primary-color");
  if (!gdk_rgba_parse (&colour, name))
    gdk_rgba_parse (&colour, "#241f31");
  g_free (name);
  gdk_cairo_set_source_rgba (cr, &colour);
  cairo_paint (cr);
  if (image)
    {
      gdk_cairo_set_source_pixbuf (cr, image, 0, 0);
      cairo_paint (cr);
      g_object_unref (image);
    }
  cairo_destroy (cr);
  cairo_surface_destroy (surface);

  XSetWindowBackgroundPixmap (dpy, xroot, pixmap);
  XClearWindow (dpy, xroot);
  /* Compositors find the wallpaper here.  */
  XChangeProperty (dpy, xroot, XInternAtom (dpy, "_XROOTPMAP_ID", False),
                   XA_PIXMAP, 32, PropModeReplace,
                   (unsigned char *) &pixmap, 1);
  if (old)
    XFreePixmap (dpy, old);
  XFlush (dpy);
}


/* Clock.  */

static gboolean
update_clock (gpointer again)
{
  GDateTime *now = g_date_time_new_now_local ();
  gboolean seconds = g_settings_get_boolean (interface, "clock-show-seconds");
  gchar *hours = g_settings_get_string (interface, "clock-format");
  gboolean h12 = !strcmp (hours, "12h");
  GString *format = g_string_new ("");
  gchar *text;

  if (g_settings_get_boolean (interface, "clock-show-weekday"))
    g_string_append (format, "%a ");
  if (g_settings_get_boolean (interface, "clock-show-date"))
    g_string_append (format, "%-d %b  ");
  g_string_append (format, h12 ? "%-I:%M" : "%H:%M");
  if (seconds)
    g_string_append (format, ":%S");
  if (h12)
    g_string_append (format, " %p");

  text = g_date_time_format (now, format->str);
  if (strcmp (text, gtk_label_get_text (GTK_LABEL (clock_label))))
    gtk_label_set_text (GTK_LABEL (clock_label), text);
  if (again)
    g_timeout_add_seconds (seconds ? 1
                           : 60 - g_date_time_get_second (now),
                           update_clock, again);
  g_free (text);
  g_free (hours);
  g_string_free (format, TRUE);
  g_date_time_unref (now);
  return G_SOURCE_REMOVE;
}


/* Menus.  */

static void
launch (GtkMenuItem *item, gpointer app)
{
  GError *error = NULL;

  if (!g_app_info_launch (app, NULL, NULL, &error))
    {
      g_printerr ("hurd-topbar: %s\n", error->message);
      g_error_free (error);
    }
}

static int
compare_apps (gconstpointer a, gconstpointer b)
{
  return g_utf8_collate (g_app_info_get_display_name ((GAppInfo *) a),
                         g_app_info_get_display_name ((GAppInfo *) b));
}

static GtkWidget *
applications_menu (void)
{
  GtkWidget *menu = gtk_menu_new ();
  GList *apps = g_list_sort (g_app_info_get_all (), compare_apps), *l;
  gboolean any = FALSE;

  for (l = apps; l; l = l->next)
    if (g_app_info_should_show (l->data))
      {
        GtkWidget *item = gtk_menu_item_new_with_label
          (g_app_info_get_display_name (l->data));
        g_signal_connect_data (item, "activate", G_CALLBACK (launch),
                               g_object_ref (l->data),
                               (GClosureNotify) (void (*) (void)) g_object_unref, 0);
        gtk_menu_shell_append (GTK_MENU_SHELL (menu), item);
        any = TRUE;
      }
  if (!any)
    {
      GtkWidget *item = gtk_menu_item_new_with_label ("No applications");
      gtk_widget_set_sensitive (item, FALSE);
      gtk_menu_shell_append (GTK_MENU_SHELL (menu), item);
    }
  g_list_free_full (apps, g_object_unref);
  gtk_widget_show_all (menu);
  return menu;
}

static void
log_out (GtkMenuItem *item, gpointer data)
{
  const char *pid = g_getenv ("HURD_SESSION_PID");

  if (pid && atoi (pid) > 1)
    kill (atoi (pid), SIGTERM);
  gtk_main_quit ();
}

static GtkWidget *
system_menu (void)
{
  GtkWidget *menu = gtk_menu_new ();
  GtkWidget *item = gtk_menu_item_new_with_label ("Log Out");

  g_signal_connect (item, "activate", G_CALLBACK (log_out), NULL);
  gtk_menu_shell_append (GTK_MENU_SHELL (menu), item);
  gtk_widget_show_all (menu);
  return menu;
}

/* Called when the button is released.  A menu opened on the press closes again
   if the release comes over half a second later, as it may on a slow machine. */
static void
popup (GtkWidget *button, gpointer make)
{
  static GtkWidget *menu;

  if (menu)
    gtk_widget_destroy (menu);
  menu = ((GtkWidget *(*) (void)) make) ();
  gtk_menu_attach_to_widget (GTK_MENU (menu), button, NULL);
  g_signal_connect (menu, "destroy", G_CALLBACK (gtk_widget_destroyed), &menu);
  gtk_menu_popup_at_widget (GTK_MENU (menu), button, GDK_GRAVITY_SOUTH_WEST,
                            GDK_GRAVITY_NORTH_WEST, NULL);
}


/* The bar.  */

static gboolean
draw_power (GtkWidget *area, cairo_t *cr, gpointer data)
{
  double x = gtk_widget_get_allocated_width (area) / 2.;
  double y = gtk_widget_get_allocated_height (area) / 2.;

  cairo_set_source_rgb (cr, .95, .95, .95);
  cairo_set_line_width (cr, 2);
  cairo_set_line_cap (cr, CAIRO_LINE_CAP_ROUND);
  cairo_arc (cr, x, y + .5, 5.5, -G_PI / 2 + .7, 1.5 * G_PI - .7);
  cairo_stroke (cr);
  cairo_move_to (cr, x, y - 6);
  cairo_line_to (cr, x, y - 1);
  cairo_stroke (cr);
  return FALSE;
}

static GtkWidget *
bar_button (GtkWidget *child, GtkWidget *(*make) (void))
{
  GtkWidget *button = gtk_button_new ();

  gtk_container_add (GTK_CONTAINER (button), child);
  gtk_widget_set_can_focus (button, FALSE);
  g_signal_connect (button, "clicked", G_CALLBACK (popup), (gpointer) make);
  return button;
}

static void
style_bar (void)
{
  GtkCssProvider *css = gtk_css_provider_new ();

  gtk_css_provider_load_from_data (css,
    "#topbar { background: #000; }"
    /* Direct children only: the menus are descendants too.  */
    "#topbar > box > label, #topbar > box > button > label { color: #f2f2f2; font-weight: bold; }"
    "#topbar > box > button { background: none; border: none; box-shadow: none;"
    "  text-shadow: none; outline: none; padding: 0 15px; min-height: 0;"
    /* No margin: clicks in the corners of the screen count too.  */
    "  border-radius: 99px; margin: 0; }"
    "#topbar > box > button:hover { background: #333; }", -1, NULL);
  gtk_style_context_add_provider_for_screen
    (gdk_screen_get_default (), GTK_STYLE_PROVIDER (css),
     GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
}

static void
make_bar (void)
{
  enum { HEIGHT = 32 };
  GtkWidget *window = gtk_window_new (GTK_WINDOW_TOPLEVEL);
  GtkWidget *box = gtk_box_new (GTK_ORIENTATION_HORIZONTAL, 0);
  GtkWidget *power = gtk_drawing_area_new ();
  int width = gdk_window_get_width (gdk_get_default_root_window ());
  long strut[12] = { 0, 0, HEIGHT, 0, 0, 0, 0, 0, 0, width - 1, 0, 0 };
  Display *dpy;
  Window xid;

  gtk_widget_set_name (window, "topbar");
  gtk_window_set_title (GTK_WINDOW (window), "Top bar");
  gtk_window_set_type_hint (GTK_WINDOW (window), GDK_WINDOW_TYPE_HINT_DOCK);
  gtk_window_set_resizable (GTK_WINDOW (window), FALSE);
  gtk_window_set_accept_focus (GTK_WINDOW (window), FALSE);
  gtk_window_stick (GTK_WINDOW (window));
  gtk_widget_set_size_request (window, width, HEIGHT);

  clock_label = gtk_label_new ("");
  gtk_widget_set_size_request (power, 16, 16);
  g_signal_connect (power, "draw", G_CALLBACK (draw_power), NULL);

  gtk_box_pack_start (GTK_BOX (box),
                      bar_button (gtk_label_new ("Activities"),
                                  applications_menu), FALSE, FALSE, 0);
  gtk_box_set_center_widget (GTK_BOX (box), clock_label);
  gtk_box_pack_end (GTK_BOX (box), bar_button (power, system_menu),
                    FALSE, FALSE, 0);
  gtk_container_add (GTK_CONTAINER (window), box);

  gtk_widget_realize (window);
  dpy = GDK_WINDOW_XDISPLAY (gtk_widget_get_window (window));
  xid = GDK_WINDOW_XID (gtk_widget_get_window (window));
  XChangeProperty (dpy, xid, XInternAtom (dpy, "_NET_WM_STRUT", False),
                   XA_CARDINAL, 32, PropModeReplace,
                   (unsigned char *) strut, 4);
  XChangeProperty (dpy, xid, XInternAtom (dpy, "_NET_WM_STRUT_PARTIAL", False),
                   XA_CARDINAL, 32, PropModeReplace,
                   (unsigned char *) strut, 12);
  update_clock (GINT_TO_POINTER (1));
  gtk_window_move (GTK_WINDOW (window), 0, 0);
  gtk_widget_show_all (window);
}

int
main (int argc, char **argv)
{
  if (argc == 3 && !strcmp (argv[1], "--write-settings"))
    {
      interface = g_settings_new ("org.gnome.desktop.interface");
      return write_settings (argv[2]);
    }

  gtk_init (&argc, &argv);
  interface = g_settings_new ("org.gnome.desktop.interface");
  background = g_settings_new ("org.gnome.desktop.background");
  style_bar ();
  set_background ();
  make_bar ();
  gtk_main ();
  return 0;
}
