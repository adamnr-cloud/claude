/* Framebuffer description passed on by the boot loader.  */

#ifndef HURDFB_MBINFO_H
#define HURDFB_MBINFO_H

#include <stdint.h>

struct hurdfb_info
{
  uint64_t addr;                /* physical address */
  uint32_t pitch;               /* bytes per scan line */
  uint32_t width, height;       /* pixels */
  int bpp;                      /* bits per pixel: 16, 24 or 32 */
  int red_pos, red_size;
  int green_pos, green_size;
  int blue_pos, blue_size;
};

/* Decode the first LEN bytes of a multiboot information structure, as GNU
   Mach's "mbinfo" device returns it.  Returns NULL on success, otherwise a
   message saying what is wrong.  */
const char *hurdfb_parse_mbinfo (const uint8_t *buf, size_t len,
                                 struct hurdfb_info *info);

/* Fill in INFO from the file PATH, or if that is NULL from GNU Mach.
   Returns NULL on success, otherwise an error message.  */
const char *hurdfb_get_info (const char *path, struct hurdfb_info *info);

#endif
