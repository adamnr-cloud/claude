/* Read the framebuffer description that GNU Mach got from the boot loader.  */

#ifdef HAVE_CONFIG_H
#include "config.h"
#endif

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

#include "mbinfo.h"

#ifdef __GNU__
#include <mach.h>
#include <hurd.h>
#include <device/device.h>
#endif

/* Byte offsets in the multiboot (version 1) information structure.  The
   colour information is at 112, not 110: GRUB aligns it.  */
#define MB_FLAGS          0
#define MB_FB_ADDR       88
#define MB_FB_PITCH      96
#define MB_FB_WIDTH     100
#define MB_FB_HEIGHT    104
#define MB_FB_BPP       108
#define MB_FB_TYPE      109
#define MB_FB_COLOUR    112     /* red pos, size, green pos, size, blue ... */
#define MB_SIZE         118     /* all that is needed of it */

#define MB_FLAG_FRAMEBUFFER     0x1000
#define MB_FB_TYPE_RGB          1

static uint32_t
get32 (const uint8_t *p)
{
  return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t) p[3] << 24;
}

const char *
hurdfb_parse_mbinfo (const uint8_t *buf, size_t len, struct hurdfb_info *info)
{
  const uint8_t *c = buf + MB_FB_COLOUR;

  if (len < MB_SIZE)
    return "the multiboot information is too short";
  if (!(get32 (buf + MB_FLAGS) & MB_FLAG_FRAMEBUFFER))
    return "the boot loader reported no framebuffer";
  if (buf[MB_FB_TYPE] != MB_FB_TYPE_RGB)
    return "the screen is not in an RGB graphics mode";

  info->addr = get32 (buf + MB_FB_ADDR)
               | (uint64_t) get32 (buf + MB_FB_ADDR + 4) << 32;
  info->pitch = get32 (buf + MB_FB_PITCH);
  info->width = get32 (buf + MB_FB_WIDTH);
  info->height = get32 (buf + MB_FB_HEIGHT);
  info->bpp = buf[MB_FB_BPP];
  info->red_pos = c[0];
  info->red_size = c[1];
  info->green_pos = c[2];
  info->green_size = c[3];
  info->blue_pos = c[4];
  info->blue_size = c[5];

  if (info->bpp == 15)
    info->bpp = 16;
  if (info->bpp != 16 && info->bpp != 24 && info->bpp != 32)
    return "unsupported number of bits per pixel";
  if (info->width == 0 || info->height == 0
      || info->width > 32767 || info->height > 32767
      || info->pitch < info->width * (info->bpp / 8))
    return "the framebuffer's dimensions make no sense";

  if (info->red_size == 0 && info->green_size == 0 && info->blue_size == 0)
    {
      /* Unpatched kernels booted through multiboot2 leave this out.  Assume
         the usual layout.  */
      if (info->bpp == 16)
        {
          info->red_pos = 11, info->red_size = 5;
          info->green_pos = 5, info->green_size = 6;
          info->blue_pos = 0, info->blue_size = 5;
        }
      else
        {
          info->red_pos = 16, info->green_pos = 8, info->blue_pos = 0;
          info->red_size = info->green_size = info->blue_size = 8;
        }
    }
  if (info->red_size < 1 || info->red_size > 8
      || info->green_size < 1 || info->green_size > 8
      || info->blue_size < 1 || info->blue_size > 8
      || info->red_pos + info->red_size > info->bpp
      || info->green_pos + info->green_size > info->bpp
      || info->blue_pos + info->blue_size > info->bpp)
    return "unsupported pixel layout";

  return NULL;
}

static const char *
read_file (const char *path, uint8_t *buf)
{
  ssize_t n;
  int fd = open (path, O_RDONLY);

  if (fd < 0)
    return strerror (errno);
  n = read (fd, buf, MB_SIZE);
  close (fd);
  if (n < 0)
    return strerror (errno);
  return n == MB_SIZE ? NULL : "the multiboot information is too short";
}

static const char *
read_device (uint8_t *buf)
{
#ifdef __GNU__
  mach_port_t master, dev;
  io_buf_ptr_inband_t data;
  mach_msg_type_number_t n = sizeof data;
  kern_return_t err;

  err = get_privileged_ports (NULL, &master);
  if (err)
    return strerror (err);
  err = device_open (master, D_READ, "mbinfo", &dev);
  mach_port_deallocate (mach_task_self (), master);
  if (err)
    return "GNU Mach has no \"mbinfo\" device";
  err = device_read_inband (dev, 0, 0, MB_SIZE, data, &n);
  device_close (dev);
  mach_port_deallocate (mach_task_self (), dev);
  if (err)
    return strerror (err);
  if (n < MB_SIZE)
    return "the multiboot information is too short";
  memcpy (buf, data, MB_SIZE);
  return NULL;
#else
  return "only possible on GNU/Hurd; set Option \"MbInfo\"";
#endif
}

const char *
hurdfb_get_info (const char *path, struct hurdfb_info *info)
{
  uint8_t buf[MB_SIZE];
  const char *err = path ? read_file (path, buf) : read_device (buf);

  return err ? err : hurdfb_parse_mbinfo (buf, sizeof buf, info);
}
