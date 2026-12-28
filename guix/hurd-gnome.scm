;;; The parts of GNOME that cross-compile for GNU/Hurd: GTK 3 with only its
;;; X11 backend, and Metacity, GNOME's window manager for X11.
;;;
;;; Guix's own packages can't be cross-compiled as they are: they pull in
;;; Mesa, Wayland, Rust (librsvg) and Python modules for the target.  These
;;; variants leave out what needs those.

(define-module (hurd-gnome)
  #:use-module (guix packages)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (guix build-system gnu)
  #:use-module (guix gexp)
  #:use-module (guix utils)
  #:use-module (guix download)
  #:use-module (hurd-desktop)
  #:use-module (gnu packages bash)
  #:use-module (gnu packages c)
  #:use-module (gnu packages compression)
  #:use-module (gnu packages cpp)
  #:use-module (gnu packages fonts)
  #:use-module (gnu packages fontutils)
  #:use-module (gnu packages freedesktop)
  #:use-module (gnu packages fribidi)
  #:use-module (gnu packages gettext)
  #:use-module (gnu packages gperf)
  #:use-module (gnu packages linux)
  #:use-module (gnu packages pcre)
  #:use-module (gnu packages xml)
  #:use-module (gnu packages gl)
  #:use-module (gnu packages glib)
  #:use-module (gnu packages gnome)
  #:use-module (gnu packages image)
  #:use-module (gnu packages imagemagick)
  #:use-module (gnu packages gtk)
  #:use-module (gnu packages base)
  #:use-module (gnu packages autotools)
  #:use-module (gnu packages pkg-config)
  #:use-module (gnu packages python)
  #:use-module (gnu packages tls)
  #:use-module (gnu packages web)
  #:use-module (gnu packages xdisorg)
    #:use-module (gnu packages xorg)
  #:export (libepoxy/hurd
            gdk-pixbuf/hurd
            at-spi2-core/hurd
            gsettings-desktop-schemas/hurd
            gtk+/hurd
            metacity/hurd
            vte/hurd
            gnome-terminal/hurd
            hurd-topbar
            hurd-session/metacity))

;; Ghostscript and Spectre are for cairo's tests; libpaper, which they need,
;; doesn't build for the Hurd.
(define cairo/hurd
  (package
    (inherit cairo)
    (inputs (modify-inputs (package-inputs cairo)
              (delete "ghostscript" "libspectre")))))

(define with-cairo/hurd
  (package-input-rewriting `((,cairo . ,cairo/hurd))))
(define harfbuzz/hurd (with-cairo/hurd harfbuzz))
(define pango/hurd (with-cairo/hurd pango))

;; No GLX: GTK asks epoxy whether there is any OpenGL, and does without.
(define libepoxy/hurd
  (package
    (inherit libepoxy)
    (arguments
     (list #:tests? #f
           #:configure-flags
           #~(list "-Degl=no" "-Dglx=yes" "-Dtests=false")
           #:phases
           #~(modify-phases %standard-phases
               (add-after 'unpack 'fix-pkg-config-file
                 (lambda _
                   ;; Without OpenGL this is an empty string, which ends up as
                   ;; an empty package name that pkg-config rejects.
                   (substitute* "src/meson.build"
                     (("' '\\.join\\(gl_reqs\\)") "gl_reqs")))))))
    (propagated-inputs (list libx11 xorgproto))))

(define gdk-pixbuf/hurd
  (package
    (inherit gdk-pixbuf)
    (outputs '("out"))
    (arguments
     (list #:tests? #f
           #:glib-or-gtk? #t
           #:configure-flags
           #~(list "-Dinstalled_tests=false" "-Dtests=false" "-Dman=false"
                   "-Ddocumentation=false" "-Dintrospection=disabled"
                   "-Dglycin=disabled" "-Dothers=enabled"
                   ;; Loaders in files of their own need a cache file that
                   ;; only a program run on the Hurd could write.
                   "-Dbuiltin_loaders=all")))
    (native-inputs
     (list gettext-minimal `(,glib "bin") pkg-config
           shared-mime-info))))

(define at-spi2-core/hurd
  (package
    (inherit at-spi2-core)
    (arguments
     (list #:tests? #f
           #:glib-or-gtk? #t
           #:configure-flags
           #~(list "-Dintrospection=disabled" "-Duse_systemd=false"
                   "-Dgtk2_atk_adaptor=false" "-Ddefault_bus=dbus-daemon"
                   (string-append "-Ddbus_daemon="
                                  #$(this-package-input "dbus")
                                  "/bin/dbus-daemon"))))
    (native-inputs
     (list gettext-minimal `(,glib "bin") pkg-config python))))

(define gsettings-desktop-schemas/hurd
  (package
    (inherit gsettings-desktop-schemas)
    (arguments
     (list #:configure-flags #~(list "-Dintrospection=false")
           #:phases
           #~(modify-phases %standard-phases
               ;; This one refers to gnome-backgrounds; hurd-topbar has its own
               ;; copy of the default background.
               (delete 'patch-schemas))))
    (inputs (list glib))
    (native-inputs
     (list gettext-minimal `(,glib "bin") pkg-config python))))

(define gtk+/hurd
  (package
    (inherit gtk+)
    (outputs '("out"))
    (arguments
     (list #:tests? #f
           #:glib-or-gtk? #t
           #:configure-flags
           #~(list "-Dx11_backend=true" "-Dwayland_backend=false"
                   "-Dbroadway_backend=false" "-Dintrospection=false"
                   "-Dcolord=no" "-Dcloudproviders=false"
                   "-Dprint_backends=file" "-Dman=false"
                   "-Ddemos=false" "-Dexamples=false" "-Dtests=false")))
    (propagated-inputs
     (list at-spi2-core/hurd cairo/hurd fontconfig freetype fribidi
           gdk-pixbuf/hurd glib libepoxy/hurd libx11 libxcomposite
           libxcursor libxdamage libxext libxfixes libxi libxinerama
           libxrandr libxrender pango/hurd))
    (inputs (list bash-minimal harfbuzz/hurd)) ;bash for the wrappers
    (native-inputs
     (list gettext-minimal `(,glib "bin") hicolor-icon-theme
           ;; gdk-pixbuf-csource and gtk-update-icon-cache for this machine.
           gdk-pixbuf `(,gtk+ "bin")
           pkg-config python-wrapper sassc))))

;; Its configure script otherwise tries to run a program made for the Hurd.
(define libxres/hurd
  (package
    (inherit libxres)
    (arguments
     (list #:configure-flags
           #~(list "--disable-static" "--disable-malloc0returnsnull")))))

;; Likewise.
(define startup-notification/hurd
  (package
    (inherit startup-notification)
    (arguments
     (substitute-keyword-arguments (package-arguments startup-notification)
       ((#:configure-flags flags #~'())
        #~(cons "lf_cv_sane_realloc=yes" #$flags))))))

;; Guix's Metacity 3.46 stops at start-up with Guix's current
;; gsettings-desktop-schemas, which no longer have the 'toggle-shaded' key.
;; This version also draws its own dialogs instead of needing Zenity.
(define metacity/hurd
  (package
    (inherit metacity)
    (version "3.58.1")
    (source
     (origin
       (method url-fetch)
       (uri (list (string-append "mirror://gnome/sources/metacity/"
                                 (version-major+minor version)
                                 "/metacity-" version ".tar.xz")
                  (string-append "https://deb.debian.org/debian/pool/main/m/"
                                 "metacity/metacity_" version
                                 ".orig.tar.xz")))
       (file-name (string-append "metacity-" version ".tar.xz"))
       (sha256
        (base32 "1c6isy0v64rqxk5c3pm3fk2bqfrx3skm1gfslj8jzvq94jlwhc74"))))
    (arguments
     (list #:tests? #f
           #:configure-flags
           #~(list "--disable-canberra" "--disable-vulkan")))
    (inputs
     (list bash-minimal gsettings-desktop-schemas/hurd gtk+/hurd libice libsm
           libx11 libxcomposite libxcursor libxdamage libxext libxfixes
           libxinerama libxpresent libxrandr libxrender libxres/hurd
           pango/hurd startup-notification/hurd))))

;; These two only fail to build their tests and extras.
(define fast-float/hurd
  (package
    (inherit fast-float)
    (arguments (list #:tests? #f #:configure-flags #~(list "-DFASTFLOAT_TEST=OFF")))
    (native-inputs '())))

(define simdutf/hurd
  (package
    (inherit simdutf)
    (arguments
     (list #:tests? #f
           #:configure-flags
           #~(list "-DBUILD_SHARED_LIBS=ON" "-DSIMDUTF_TESTS=OFF"
                   "-DSIMDUTF_TOOLS=OFF" "-DSIMDUTF_BENCHMARKS=OFF"
                   "-DSIMDUTF_CXX_STANDARD=20")))))

(define vte/hurd
  (package
    (inherit vte)
    (name "vte-with-gtk+3")
    (arguments
     (list #:tests? #f
           #:configure-flags
           #~(list "-Dgtk3=true" "-Dgtk4=false" "-Dgir=false" "-Dvapi=false"
                   "-Dicu=false" "-D_systemd=false")
           #:phases
           #~(modify-phases %standard-phases
               (add-after 'unpack 'undefine-ED
                 (lambda _
                   ;; ED is an error code on the Hurd, and "erase in display"
                   ;; here.
                   (substitute* "src/vteinternal.hh"
                     (("^#define _VTE_CMD_HANDLER\\(" all)
                      (string-append "#undef ED\n" all)))))
               (add-after 'unpack 'carry-on-without-owning-the-terminal
                 (lambda _
                   ;; On the Hurd, grantpt changes the owner of the terminal
                   ;; and unlockpt revokes access to it.  Only root may do
                   ;; that to the terminals Guix creates.  They are open to
                   ;; all users, so do without; xterm does the same.
                   (substitute* "src/pty.cc"
                     (("(grantpt|unlockpt)\\(fd\\.get\\(\\)\\) != 0" all)
                      (string-append all " && errno != EPERM"))))))))
    (native-inputs
     (list pkg-config gettext-minimal `(,glib "bin") gperf python libxml2))
    (inputs (list fast-float/hurd lz4 simdutf/hurd))
    (propagated-inputs (list gnutls gtk+/hurd pcre2))))

(define gnome-terminal/hurd
  (package
    (inherit gnome-terminal)
    (arguments
     (list #:tests? #f
           #:glib-or-gtk? #t
           #:configure-flags
           #~(list "-Ddocs=false" "-Dnautilus_extension=false"
                   "-Dsearch_provider=false")
           #:phases
           #~(modify-phases %standard-phases
               (add-before 'install 'disable-gtk-update-icon-cache
                 (lambda _
                   (setenv "DESTDIR" "/"))))))
    (native-inputs
     (list desktop-file-utils gettext-minimal `(,glib "bin") itstool libxml2
           libxslt pkg-config python))
    (propagated-inputs '())
    (inputs
     (list bash-minimal gsettings-desktop-schemas/hurd gtk+/hurd
           `(,util-linux "lib") vte/hurd))))

;; GNOME's default background, for light and dark.  Neither GdkPixbuf here nor
;; a laptop screen has a use for the original, a JPEG XL file of 4096x4096.
(define gnome-background
  (computed-file
   "gnome-background"
   (with-imported-modules '((guix build utils))
     #~(begin
         (use-modules (guix build utils))
         (mkdir #$output)
         (for-each
          (lambda (name)
            (invoke #+(file-append libjxl "/bin/djxl")
                    (string-append #+gnome-backgrounds
                                   "/share/backgrounds/gnome/" name ".jxl")
                    "image.ppm")
            (invoke #+(file-append imagemagick "/bin/convert") "image.ppm"
                    ;; Cut to the X230's screen, so that there is nothing left
                    ;; to do there; other sizes are scaled.
                    "-resize" "1366x768^" "-gravity" "center"
                    "-extent" "1366x768" "-quality" "95"
                    (string-append #$output "/" name ".jpg")))
          '("adwaita-l" "adwaita-d"))))))

;; Only the cursors: the icons are SVG, which nothing here can read.
(define adwaita-cursors
  (computed-file
   "adwaita-cursors"
   (with-imported-modules '((guix build utils))
     #~(begin
         (use-modules (guix build utils))
         (copy-recursively
          (string-append #+adwaita-icon-theme "/share/icons/Adwaita/cursors")
          (string-append #$output "/Adwaita/cursors"))))))

(define hurd-topbar
  (package
    (name "hurd-topbar")
    (version "0.1.0")
    (source (local-file "../hurd-topbar" "hurd-topbar-checkout"
                        #:recursive? #t))
    (build-system gnu-build-system)
    (arguments
     (list #:tests? #f
           #:phases
           #~(modify-phases %standard-phases
               (delete 'configure)
               (replace 'build
                 (lambda _
                   (invoke #$(string-append "sh") "-c"
                           (string-append
                            #$(cc-for-target) " -O2 -g -Wall"
                            " -DDEFAULT_BACKGROUND='\""
                            #$gnome-background "/adwaita-l.jpg\"'"
                            " -DDEFAULT_BACKGROUND_DARK='\""
                            #$gnome-background "/adwaita-d.jpg\"'"
                            " -o hurd-topbar hurd-topbar.c"
                            " $(" #$(pkg-config-for-target)
                            " --cflags --libs"
                            " gtk+-3.0 gio-unix-2.0 x11)"))))
               (replace 'install
                 (lambda _
                   (install-file "hurd-topbar"
                                 (string-append #$output "/bin")))))))
    (inputs (list gtk+/hurd libx11))
    (native-inputs (list pkg-config))
    (home-page "https://www.gnu.org/software/hurd/")
    (synopsis "Top bar and wallpaper like GNOME Shell's")
    (description
     "This program shows a bar with a menu of applications and a clock, and
sets the wallpaper.  It follows GNOME's settings, and stands in for GNOME
Shell, which doesn't run on the Hurd.")
    (license license:gpl3+)))

;; Metacity, the top bar and GNOME Terminal.  The session ends with "Log Out"
;; or, if the bar isn't running, when the terminal is closed.
(define metacity-session-inside-dbus
  (program-file
   "hurd-session-metacity-inside-dbus"
   #~(begin
       (use-modules (ice-9 match))
       (define (start program name)
         (match (primitive-fork)
           (0 (dynamic-wind
                (const #t)
                (lambda () (execl program name))
                (lambda () (primitive-_exit 127))))
           (pid pid)))
       (start #$(file-append metacity/hurd "/bin/metacity") "metacity")
       (define bar
         (start #$(file-append hurd-topbar "/bin/hurd-topbar") "hurd-topbar"))
       ;; GNOME Terminal gives up on its server after 25 seconds, which a slow
       ;; machine may need the first time, so try a few times.  Its exit status
       ;; is that of the shell and doesn't say whether it worked; the file does.
       ;; Xterm needs neither GTK nor D-Bus: when those have a problem, it
       ;; leaves something to look into it with.
       (define mark (string-append (getenv "HOME") "/.start-desktop-ok"))
       (define (terminal)
         (false-if-exception (delete-file mark))
         (system* #$(file-append gnome-terminal/hurd "/bin/gnome-terminal")
                  "--wait" "--" "/bin/sh" "-c"
                  ": > \"$HOME/.start-desktop-ok\"; exec \"$SHELL\" -l")
         (file-exists? mark))
       (or (terminal) (terminal) (terminal)
           (system* #$(file-append xterm/hurd "/bin/xterm") "-ls"
                    "-fa" "Monospace" "-fs" "11"
                    "-geometry" "100x30+60+60"))
       ;; This returns at once if the bar has stopped already.
       (false-if-exception (waitpid bar)))))

(define hurd-session/metacity
  (program-file
   "hurd-session-metacity"
   #~(begin
       (setenv "XDG_DATA_DIRS"
               (string-append #$gnome-terminal/hurd "/share:"
                              #$gtk+/hurd "/share:"
                              #$gsettings-desktop-schemas/hurd "/share:"
                              #$metacity/hurd "/share:"
                              #$shared-mime-info "/share:"
                              ;; Fontconfig looks for fonts here as well.
                              #$font-adwaita "/share:"
                              "/run/current-system/profile/share"))
       ;; Dconf isn't available; keep settings in ~/.config instead.
       (setenv "GSETTINGS_BACKEND" "keyfile")
       (setenv "GDK_BACKEND" "x11")
       (setenv "XCURSOR_PATH" #$adwaita-cursors)
       (setenv "XCURSOR_THEME" "Adwaita")
       (setenv "XCURSOR_SIZE" "24")
       ;; For the menu of applications.
       (setenv "PATH"
               (string-append (or (getenv "PATH") "") ":"
                              #$gnome-terminal/hurd "/bin:"
                              #$xterm/hurd "/bin"))
       ;; "Log Out" ends this process, and start-desktop does the rest.
       (setenv "HURD_SESSION_PID" (number->string (getpid)))
       ;; Hand GNOME's settings to GTK, as gnome-settings-daemon would.
       (let ((directory (string-append (getenv "HOME")
                                       "/.cache/hurd-session")))
         (system* #$(file-append hurd-topbar "/bin/hurd-topbar")
                  "--write-settings" directory)
         (setenv "XDG_CONFIG_DIRS" (string-append directory ":/etc/xdg")))
       ;; Window shadows double the work X does for each change on the screen,
       ;; all of it on the processor.
       (unless (getenv "META_COMPOSITOR")
         (setenv "META_COMPOSITOR" "none"))
       (system* #$(file-append xsetroot "/bin/xsetroot")
                "-solid" "#3465a4" "-cursor_name" "left_ptr")
       (execl #$(file-append dbus "/bin/dbus-run-session")
              "dbus-run-session"
              (string-append "--dbus-daemon="
                             #$(file-append dbus "/bin/dbus-daemon"))
              (string-append "--config-file="
                             #$(file-append dbus
                                            "/share/dbus-1/session.conf"))
              "--" #$metacity-session-inside-dbus))))
