/* Host test for the Hurd's console-client/fb.c.

   Drives the driver through its public functions only, so that it can be built
   against any version of the driver, with the real BDF parser.  The
   framebuffer is allocated with its exact size, for AddressSanitizer to catch
   accesses out of bounds, and each pixel is compared with the font.

   See run.sh for how to build it.  */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <wchar.h>
#include <errno.h>
#include <error.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>
#include <pthread.h>

static char *framebuffer;
static size_t framebuffer_size, mapped_size;
static const char *font_path;
static FILE *test_fopen (const char *f, const char *m)
{ (void) f; return fopen (font_path, m); }
static int test_open (const char *f, int flags) { (void) f; (void) flags; return 1000; }
static int test_close (int fd) { return fd == 1000 ? 0 : close (fd); }
static void *test_mmap (void *a, size_t len, int p, int f, int fd, off_t o)
{
  (void) a; (void) p; (void) f; (void) fd; (void) o;
  mapped_size = len;
  return framebuffer;
}
static int test_munmap (void *a, size_t len) { (void) a; (void) len; return 0; }

#define fopen test_fopen
#define open test_open
#define close test_close
#define mmap test_mmap
#define munmap test_munmap
#include "fb.c"
#undef fopen
#undef open
#undef close
#undef mmap
#undef munmap

char *vga_videomem;
static int freed;
void vga_memset (void *s, int c, size_t n) { memset (s, c, n); }
void vga_memmove (void *d, const void *s, size_t n) { memmove (d, s, n); }
error_t driver_add_display (struct display_ops *ops, void *h)
{ (void) ops; (void) h; return 0; }
error_t driver_remove_display (struct display_ops *ops, void *h)
{ (void) ops; (void) h; return 0; }

error_t get_privileged_ports (mach_port_t *h, mach_port_t *d) { (void) h; *d = 1; return 0; }
mach_port_t mach_task_self (void) { return 0; }
kern_return_t mach_port_deallocate (mach_port_t a, mach_port_t b) { (void) a; (void) b; return 0; }
kern_return_t vm_deallocate (mach_port_t t, vm_address_t a, vm_size_t s)
{ (void) t; (void) s; free ((void *) a); freed = 1; return 0; }
kern_return_t device_open (mach_port_t m, int mode, const char *n, mach_port_t *d)
{ (void) m; (void) mode; (void) n; *d = 2; return 0; }

/* The multiboot information as laid out by GRUB.  */
static unsigned char mbi[120];
static uint32_t kernel_size = 120;	/* The size of the kernel's copy.  */
static int out_of_line;
kern_return_t device_read (mach_port_t d, int mode, int rec, uint32_t n,
			   io_buf_ptr_t *data, uint32_t *count)
{
  (void) d; (void) mode; (void) rec;
  if (n > kernel_size)
    return 2501;		/* D_INVALID_SIZE */
  if (out_of_line)
    *data = malloc (n);
  memcpy (*data, mbi, n);
  *count = n;
  return 0;
}

static int width, height, bpp, pitch, cols, rows, failures;
static int red = 16, green = 8, blue = 0;

/* What each cell should show.  */
static struct { int chr, right; uint32_t fg, bg; } want[400][400];

static uint32_t
get_pixel (int x, int y)
{
  unsigned char *p = (unsigned char *) framebuffer + y * pitch + x * bpp / 8;
  uint32_t v = p[0] | p[1] << 8 | p[2] << 16;
  return ((v >> red) & 0xff) << 16 | ((v >> green) & 0xff) << 8
	 | ((v >> blue) & 0xff);
}

static void
put (void *disp, int row, int col, const wchar_t *text, int fg, int bg, int bold)
{
  conchar_t buf[400];
  int n = 0;

  memset (buf, 0, sizeof buf);
  for (; *text && col + n < cols; text++)
    {
      int wide = *text >= 0x3000 && *text < 0xa000;
      for (int half = 0; half <= wide; half++, n++)
	{
	  buf[n].chr = *text | (half ? CONS_WCHAR_CONTINUED : 0);
	  buf[n].attr.fgcol = fg;
	  buf[n].attr.bgcol = bg;
	  buf[n].attr.intensity = bold ? CONS_ATTR_INTENSITY_BOLD
				       : CONS_ATTR_INTENSITY_NORMAL;
	  want[row][col + n].chr = *text;
	  want[row][col + n].right = half;
	  want[row][col + n].fg = bold ? ansi_colour_bold[fg] : ansi_colour[fg];
	  want[row][col + n].bg = ansi_colour[bg];
	}
    }
  fb_display_ops.write (disp, buf, n, col, row);
}

static void
scroll (void *disp, int delta)
{
  int n = abs (delta);

  if (fb_display_ops.scroll (disp, delta))
    {
      printf ("FAIL scroll refused\n");
      failures++;
    }
  if (delta > 0)
    memmove (&want[0], &want[n], (rows - n) * sizeof want[0]);
  else
    memmove (&want[n], &want[0], (rows - n) * sizeof want[0]);
}

static void
check (struct fb_display *disp, const char *what)
{
  int bad = 0, first_row = -1, first_col = -1;

  for (int row = 0; row < rows; row++)
    for (int col = 0; col < cols; col++)
      if (want[row][col].chr)
	{
	  struct bdf_glyph *gl = bdf_find_glyph (disp->font, want[row][col].chr, 0);
	  int stride = gl ? (gl->bbox.width + 7) / 8 : 0, wrong = 0;
	  if (!gl)
	    continue;
	  for (int y = 0; y < 16; y++)
	    for (int x = 0; x < 8; x++)
	      {
		int gx = x + 8 * want[row][col].right;
		int set = y < gl->bbox.height && gx < gl->bbox.width
			  && gl->bitmap[y * stride + gx / 8] & (0x80 >> gx % 8);
		wrong |= get_pixel (col * 8 + x, row * 16 + y)
			 != (set ? want[row][col].fg : want[row][col].bg);
	      }
	  if (wrong && !bad++)
	    first_row = row, first_col = col;
	}
  /* The bytes after the visible part of each line must be left alone.  */
  for (int y = 0; y < height; y++)
    for (int b = width * bpp / 8; b < pitch; b++)
      if (framebuffer[y * pitch + b])
	{
	  printf ("FAIL %s: wrote to the padding of line %d\n", what, y);
	  failures++;
	  y = height;
	  break;
	}
  if (bad)
    {
      printf ("FAIL %s: %d wrong cells, first at row %d, column %d\n", what,
	      bad, first_row, first_col);
      failures++;
    }
}

static void
fill (void *disp, int n)
{
  wchar_t line[400];

  for (int row = 0; row < rows; row++)
    {
      swprintf (line, 400, L"%d.%d The quick brown fox jumps over the lazy dog"
		L" 0123456789 @#$%%&*() ABCDEFGHIJKLMNOPQRSTUVWXYZ", n, row);
      put (disp, row, 0, line, 1 + row % 7, row % 3 ? 0 : (row + 3) % 8, row % 2);
      if (cols > 200)
	put (disp, row, cols - 20, L"right margin text...", 7, 4, 0);
    }
}

int
main (int argc, char **argv)
{
  const char *test = argv[1];
  struct driver_ops ops;
  void *disp = NULL;
  uint32_t flags = 1 << 12, v;
  uint64_t addr = 0xe0000000;
  unsigned char type = 1, colours[6];

  if (argc < 7)
    return 2;
  setvbuf (stdout, NULL, _IOLBF, 0);
  font_path = argv[2];
  width = atoi (argv[3]), height = atoi (argv[4]);
  bpp = atoi (argv[5]), pitch = atoi (argv[6]);
  cols = width / 8, rows = height / 16;

  if (!strcmp (test, "rgbx"))
    red = 0, blue = 16;
  if (!strcmp (test, "indexed"))
    type = 0;
  if (!strcmp (test, "noflag"))
    flags = 0;
  if (!strcmp (test, "oldkernel"))
    kernel_size = 118;
  out_of_line = !strcmp (test, "outofline");

  memcpy (mbi, &flags, 4);
  memcpy (mbi + 88, &addr, 8);
  v = pitch, memcpy (mbi + 96, &v, 4);
  v = width, memcpy (mbi + 100, &v, 4);
  v = height, memcpy (mbi + 104, &v, 4);
  mbi[108] = bpp, mbi[109] = type;
  colours[0] = red, colours[2] = green, colours[4] = blue;
  colours[1] = colours[3] = colours[5] = 8;
  if (strcmp (test, "nolayout"))
    memcpy (mbi + 112, colours, 6);

  framebuffer_size = (size_t) pitch * height;
  framebuffer = calloc (1, framebuffer_size);

  fb_get_multiboot_params ();
  if (out_of_line && !freed)
    printf ("FAIL leaked the data from device_read\n"), failures++;
  if (type != 1 || !flags || bpp < 24)
    {
      int ok = fb_type == MULTIBOOT_FRAMEBUFFER_TYPE_EGA_TEXT;
      printf ("%s\n", ok ? "PASS" : "FAIL used although unsupported");
      return !ok;
    }
  if (fb_type != MULTIBOOT_FRAMEBUFFER_TYPE_RGB)
    {
      printf ("FAIL framebuffer not used\n");
      return 1;
    }
  fb_display_init (&disp, &ops);
  if (!strcmp (test, "nofont"))
    {
      error_t err;
      font_path = "/nonexistent";
      err = ops.start (disp);
      printf ("%s: %s\n", err == ENOENT ? "PASS" : "FAIL", strerror (err));
      return err != ENOENT;
    }
  vga_videomem = framebuffer;
  if (ops.start (disp))
    {
      printf ("FAIL start\n");
      return 1;
    }
  if (mapped_size > framebuffer_size)
    printf ("FAIL maps %zu bytes, not %zu\n", mapped_size, framebuffer_size),
      failures++;
  fb_display_ops.set_dimension (disp, cols, rows);

  fill (disp, 1);
  check (disp, "text");
  scroll (disp, 3);
  fill (disp, 2);
  scroll (disp, 2);
  check (disp, "scroll up");
  scroll (disp, -1);
  check (disp, "scroll down");
  if (!strcmp (test, "wide"))
    {
      put (disp, 5, 4, L"a\x4f60\x597d" L"b", 2, 0, 0);
      check (disp, "wide characters");
    }
  if (!strcmp (test, "short"))
    {
      put (disp, 6, 4, L"\xb7", 2, 0, 0);
      check (disp, "short glyph");
    }
  if (!strcmp (test, "head"))
    {
      int n = 0;
      for (int i = 0; i < 18; i++)
	n += bdf_find_glyph (((struct fb_display *) disp)->font, 0xef00 + i, 0) != NULL;
      if (n != 18)
	printf ("FAIL %d of 18 glyphs of the GNU head\n", n), failures++;
    }
  if (argc > 7)
    {
      FILE *f = fopen (argv[7], "wb");
      fprintf (f, "P6 %d %d 255\n", width, height);
      for (int y = 0; y < height; y++)
	for (int x = 0; x < width; x++)
	  {
	    uint32_t p = get_pixel (x, y);
	    fputc (p >> 16, f), fputc (p >> 8, f), fputc (p, f);
	  }
      fclose (f);
    }
  if (!failures)
    printf ("PASS\n");
  return failures != 0;
}
