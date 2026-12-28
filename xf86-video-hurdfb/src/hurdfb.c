/* Xorg video driver for the linear framebuffer that the boot loader sets up,
   on GNU/Hurd.

   The structure follows xf86-video-fbdev, by Alan Hourihane and Michel
   Dänzer, but nothing here depends on Linux's /dev/fb0.  */

#ifdef HAVE_CONFIG_H
#include "config.h"
#endif

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include <xorg-server.h>
#include <xorgVersion.h>
#include "xf86.h"
#include "xf86_OSproc.h"
#include "mipointer.h"
#include "micmap.h"
#include "fb.h"
#include "shadow.h"

#include "mbinfo.h"

#define HURDFB_NAME     "hurdfb"
#define HURDFB_VERSION  1000

typedef struct
{
  struct hurdfb_info info;
  EntityInfoPtr entity;
  OptionInfoPtr options;
  char *map;                    /* start of the mapping */
  size_t map_size;
  char *fb;                     /* first pixel */
  void *shadow;                 /* what X draws in */
  char *shown;                  /* what the framebuffer holds, or NULL */
  Bool redraw;                  /* SHOWN is out of date */
  CloseScreenProcPtr CloseScreen;
  CreateScreenResourcesProcPtr CreateScreenResources;
} HurdfbRec, *HurdfbPtr;

#define HURDFB(scrn) ((HurdfbPtr) (scrn)->driverPrivate)

enum { OPTION_MEMORY, OPTION_MBINFO };

static const OptionInfoRec hurdfb_options[] = {
  { OPTION_MEMORY, "Memory", OPTV_STRING, {0}, FALSE },
  { OPTION_MBINFO, "MbInfo", OPTV_STRING, {0}, FALSE },
  { -1, NULL, OPTV_NONE, {0}, FALSE }
};

static SymTabRec hurdfb_chipsets[] = { { 0, HURDFB_NAME }, { -1, NULL } };


/* Mapping.  */

static Bool
hurdfb_map (ScrnInfoPtr scrn)
{
  HurdfbPtr p = HURDFB (scrn);
  const char *path = xf86GetOptValString (p->options, OPTION_MEMORY);
  size_t skip = p->info.addr & (getpagesize () - 1);
  int fd, err;

  if (!path)
    path = "/dev/mem";
  fd = open (path, O_RDWR);
  if (fd < 0)
    {
      xf86DrvMsg (scrn->scrnIndex, X_ERROR, "cannot open %s: %s\n", path,
                  strerror (errno));
      return FALSE;
    }

  p->map_size = skip + (size_t) p->info.pitch * p->info.height;
  p->map = mmap (NULL, p->map_size, PROT_READ | PROT_WRITE, MAP_SHARED, fd,
                 (off_t) (p->info.addr - skip));
  err = errno;
  close (fd);
  if (p->map == MAP_FAILED)
    {
      p->map = NULL;
      xf86DrvMsg (scrn->scrnIndex, X_ERROR,
                  "cannot map the framebuffer from %s: %s\n", path,
                  strerror (err));
      return FALSE;
    }
  p->fb = p->map + skip;
  return TRUE;
}

static void
hurdfb_unmap (ScrnInfoPtr scrn)
{
  HurdfbPtr p = HURDFB (scrn);

  if (p->map)
    munmap (p->map, p->map_size);
  p->map = p->fb = NULL;
}


/* Shadow framebuffer.  The real one is slow to write and slower to read, so X
   draws in ordinary memory and only pixels that changed are copied out.  X
   reports whole areas as damaged, but when text scrolls, say, most pixels in
   them keep their colour.  A second copy tells which.  */

static void *
hurdfb_window (ScreenPtr screen, CARD32 row, CARD32 offset, int mode,
               CARD32 *size, void *closure)
{
  ScrnInfoPtr scrn = xf86ScreenToScrn (screen);
  HurdfbPtr p = HURDFB (scrn);

  if (!scrn->vtSema || !p->fb)
    return NULL;
  *size = p->info.pitch;
  return p->fb + (size_t) row * p->info.pitch + offset;
}

/* Copy LEN bytes from SRC to the framebuffer at DST, except where SHOWN says
   that they are there already.  */
static void
hurdfb_copy_changed (char *dst, const char *src, char *shown, size_t len)
{
  uint64_t new, old;
  size_t i;

  for (i = 0; i + sizeof new <= len; i += sizeof new)
    {
      memcpy (&new, src + i, sizeof new);
      memcpy (&old, shown + i, sizeof old);
      if (new != old)
        {
          *(volatile uint64_t *) (dst + i) = new;
          memcpy (shown + i, &new, sizeof new);
        }
    }
  if (i < len && memcmp (src + i, shown + i, len - i))
    {
      memcpy (dst + i, src + i, len - i);
      memcpy (shown + i, src + i, len - i);
    }
}

static void
hurdfb_update (ScreenPtr screen, shadowBufPtr buf)
{
  ScrnInfoPtr scrn = xf86ScreenToScrn (screen);
  HurdfbPtr p = HURDFB (scrn);
  size_t cpp = p->info.bpp / 8;
  size_t stride = scrn->displayWidth * cpp;
  size_t width = scrn->virtualX * cpp;
  RegionPtr damage;
  BoxPtr box;
  int n, y;

  if (p->info.bpp == 24)
    {
      shadowUpdate32to24 (screen, buf);
      return;
    }
  if (!p->shown)
    {
      shadowUpdatePacked (screen, buf);
      return;
    }
  if (!scrn->vtSema || !p->fb)
    return;

  if (p->redraw)
    {
      for (y = 0; y < scrn->virtualY; y++)
        {
          memcpy (p->shown + y * stride, (char *) p->shadow + y * stride,
                  width);
          memcpy (p->fb + (size_t) y * p->info.pitch, p->shown + y * stride,
                  width);
        }
      p->redraw = FALSE;
      return;
    }

  damage = DamageRegion (buf->pDamage);
  box = RegionRects (damage);
  for (n = RegionNumRects (damage); n > 0; n--, box++)
    {
      /* Whole 8-byte units, but not past the end of the row.  */
      size_t start = box->x1 * cpp & ~(size_t) 7;
      size_t end = min ((box->x2 * cpp + 7) & ~(size_t) 7, width);

      for (y = box->y1; y < box->y2; y++)
        hurdfb_copy_changed (p->fb + (size_t) y * p->info.pitch + start,
                             (char *) p->shadow + y * stride + start,
                             p->shown + y * stride + start, end - start);
    }
}

static Bool
hurdfb_create_screen_resources (ScreenPtr screen)
{
  HurdfbPtr p = HURDFB (xf86ScreenToScrn (screen));
  Bool ok;

  screen->CreateScreenResources = p->CreateScreenResources;
  ok = screen->CreateScreenResources (screen);
  screen->CreateScreenResources = hurdfb_create_screen_resources;

  return ok && shadowAdd (screen, screen->GetScreenPixmap (screen),
                          hurdfb_update, hurdfb_window, 0, NULL);
}


/* Screen functions.  */

static Bool
hurdfb_switch_mode (ScrnInfoPtr scrn, DisplayModePtr mode)
{
  return TRUE;
}

static void
hurdfb_adjust_frame (ScrnInfoPtr scrn, int x, int y)
{
}

static Bool
hurdfb_enter_vt (ScrnInfoPtr scrn)
{
  HURDFB (scrn)->redraw = TRUE; /* someone else may have drawn */
  return TRUE;
}

static void
hurdfb_leave_vt (ScrnInfoPtr scrn)
{
}

static ModeStatus
hurdfb_valid_mode (ScrnInfoPtr scrn, DisplayModePtr mode, Bool verbose,
                   int flags)
{
  HurdfbPtr p = HURDFB (scrn);

  return mode->HDisplay == p->info.width && mode->VDisplay == p->info.height
         ? MODE_OK : MODE_PANEL;
}

static Bool
hurdfb_save_screen (ScreenPtr screen, int mode)
{
  return TRUE;                  /* there is no way to blank it */
}

static Bool
hurdfb_close_screen (ScreenPtr screen)
{
  ScrnInfoPtr scrn = xf86ScreenToScrn (screen);
  HurdfbPtr p = HURDFB (scrn);

  shadowRemove (screen, screen->GetScreenPixmap (screen));
  /* The Hurd console only redraws its own text area when it gets the screen
     back, so don't leave our picture around it.  */
  if (p->fb)
    memset (p->fb, 0, (size_t) p->info.pitch * p->info.height);
  hurdfb_unmap (scrn);
  free (p->shadow);
  p->shadow = NULL;
  free (p->shown);
  p->shown = NULL;
  scrn->vtSema = FALSE;

  screen->CreateScreenResources = p->CreateScreenResources;
  screen->CloseScreen = p->CloseScreen;
  return screen->CloseScreen (screen);
}

static Bool
hurdfb_screen_init (ScreenPtr screen, int argc, char **argv)
{
  ScrnInfoPtr scrn = xf86ScreenToScrn (screen);
  HurdfbPtr p = HURDFB (scrn);
  VisualPtr visual;

  if (!hurdfb_map (scrn))
    return FALSE;

  p->shadow = calloc (scrn->virtualY,
                      scrn->displayWidth * (scrn->bitsPerPixel / 8));
  if (!p->shadow)
    goto fail;

  /* Without this one, every damaged pixel is copied.  */
  p->shown = malloc ((size_t) scrn->virtualY * scrn->displayWidth
                     * (scrn->bitsPerPixel / 8));
  p->redraw = TRUE;

  miClearVisualTypes ();
  if (!miSetVisualTypes (scrn->depth, TrueColorMask, scrn->rgbBits, TrueColor)
      || !miSetPixmapDepths ()
      || !fbScreenInit (screen, p->shadow, scrn->virtualX, scrn->virtualY,
                        scrn->xDpi, scrn->yDpi, scrn->displayWidth,
                        scrn->bitsPerPixel))
    goto fail;

  for (visual = screen->visuals;
       visual < screen->visuals + screen->numVisuals; visual++)
    if ((visual->class | DynamicClass) == DirectColor)
      {
        visual->offsetRed = scrn->offset.red;
        visual->offsetGreen = scrn->offset.green;
        visual->offsetBlue = scrn->offset.blue;
        visual->redMask = scrn->mask.red;
        visual->greenMask = scrn->mask.green;
        visual->blueMask = scrn->mask.blue;
      }

  if (!fbPictureInit (screen, NULL, 0))
    xf86DrvMsg (scrn->scrnIndex, X_WARNING,
                "RENDER extension initialisation failed\n");

  if (!shadowSetup (screen))
    goto fail;
  p->CreateScreenResources = screen->CreateScreenResources;
  screen->CreateScreenResources = hurdfb_create_screen_resources;

  xf86SetBlackWhitePixels (screen);
  xf86SetBackingStore (screen);
  miDCInitialize (screen, xf86GetPointerScreenFuncs ());
  if (!miCreateDefColormap (screen))
    goto fail;

  screen->SaveScreen = hurdfb_save_screen;
  p->CloseScreen = screen->CloseScreen;
  screen->CloseScreen = hurdfb_close_screen;
  return TRUE;

fail:
  free (p->shadow);
  p->shadow = NULL;
  free (p->shown);
  p->shown = NULL;
  hurdfb_unmap (scrn);
  return FALSE;
}


/* Setup.  */

static void
hurdfb_free (ScrnInfoPtr scrn)
{
  HurdfbPtr p = HURDFB (scrn);

  if (p)
    {
      free (p->options);
      free (p->entity);
      free (p);
    }
  scrn->driverPrivate = NULL;
}

static Bool
hurdfb_pre_init (ScrnInfoPtr scrn, int flags)
{
  HurdfbPtr p;
  const char *path, *err;
  rgb weight, mask;
  Gamma gamma = { 0.0, 0.0, 0.0 };
  DisplayModePtr mode;
  int depth;

  if (flags & PROBE_DETECT)
    return FALSE;
  if (scrn->numEntities != 1)
    return FALSE;

  p = scrn->driverPrivate = xnfcalloc (1, sizeof *p);
  p->entity = xf86GetEntityInfo (scrn->entityList[0]);
  scrn->monitor = scrn->confScreen->monitor;

  p->options = xnfalloc (sizeof hurdfb_options);
  memcpy (p->options, hurdfb_options, sizeof hurdfb_options);
  xf86ProcessOptions (scrn->scrnIndex, p->entity->device->options, p->options);

  path = xf86GetOptValString (p->options, OPTION_MBINFO);
  err = hurdfb_get_info (path, &p->info);
  if (err)
    {
      xf86DrvMsg (scrn->scrnIndex, X_ERROR, "no usable framebuffer: %s\n",
                  err);
      goto fail;
    }
  xf86DrvMsg (scrn->scrnIndex, X_PROBED,
              "framebuffer at 0x%llx, %ux%ux%d, pitch %u, "
              "rgb %d:%d %d:%d %d:%d\n",
              (unsigned long long) p->info.addr, p->info.width,
              p->info.height, p->info.bpp, p->info.pitch,
              p->info.red_size, p->info.red_pos,
              p->info.green_size, p->info.green_pos,
              p->info.blue_size, p->info.blue_pos);

  /* X draws in 32 bits when the framebuffer has 24.  */
  depth = p->info.red_size + p->info.green_size + p->info.blue_size;
  if (!xf86SetDepthBpp (scrn, depth, 0, p->info.bpp == 24 ? 32 : p->info.bpp,
                        Support24bppFb | Support32bppFb
                        | SupportConvert32to24 | PreferConvert32to24))
    goto fail;
  if (scrn->depth != depth)
    {
      xf86DrvMsg (scrn->scrnIndex, X_ERROR,
                  "the framebuffer's depth is %d, and cannot be changed "
                  "to %d\n", depth, scrn->depth);
      goto fail;
    }
  xf86PrintDepthBpp (scrn);

  weight.red = p->info.red_size;
  weight.green = p->info.green_size;
  weight.blue = p->info.blue_size;
  mask.red = ((1u << weight.red) - 1) << p->info.red_pos;
  mask.green = ((1u << weight.green) - 1) << p->info.green_pos;
  mask.blue = ((1u << weight.blue) - 1) << p->info.blue_pos;
  if (!xf86SetWeight (scrn, weight, mask))
    goto fail;
  if (!xf86SetDefaultVisual (scrn, TrueColor))
    goto fail;
  if (!xf86SetGamma (scrn, gamma))
    goto fail;

  scrn->progClock = TRUE;
  scrn->rgbBits = 8;
  scrn->chipset = (char *) HURDFB_NAME;
  scrn->videoRam = ((size_t) p->info.pitch * p->info.height + 1023) / 1024;

  /* The one mode there is.  The timings are made up; 60 Hz.  */
  mode = xnfcalloc (1, sizeof *mode);
  mode->name = xnfstrdup ("current");
  mode->status = MODE_OK;
  mode->type = M_T_BUILTIN | M_T_PREFERRED;
  mode->HDisplay = p->info.width;
  mode->HSyncStart = mode->HDisplay + 16;
  mode->HSyncEnd = mode->HSyncStart + 32;
  mode->HTotal = mode->HSyncEnd + 48;
  mode->VDisplay = p->info.height;
  mode->VSyncStart = mode->VDisplay + 3;
  mode->VSyncEnd = mode->VSyncStart + 5;
  mode->VTotal = mode->VSyncEnd + 10;
  mode->Clock = mode->HTotal * mode->VTotal / 1000 * 60;
  mode->next = mode->prev = mode;
  scrn->modes = scrn->currentMode = mode;
  scrn->virtualX = scrn->displayWidth = p->info.width;
  scrn->virtualY = p->info.height;
  xf86SetCrtcForModes (scrn, 0);
  xf86PrintModes (scrn);
  xf86SetDpi (scrn, 0, 0);

  if (!xf86LoadSubModule (scrn, "fb") || !xf86LoadSubModule (scrn, "shadow"))
    goto fail;
  return TRUE;

fail:
  hurdfb_free (scrn);
  return FALSE;
}

static Bool
hurdfb_probe (DriverPtr drv, int flags)
{
  GDevPtr *sections;
  int i, n;
  Bool found = FALSE;

  if (flags & PROBE_DETECT)
    return FALSE;

  n = xf86MatchDevice (HURDFB_NAME, &sections);
  for (i = 0; i < n && !found; i++)     /* there is only one framebuffer */
    {
      int entity = xf86ClaimNoSlot (drv, 0, sections[i], TRUE);
      ScrnInfoPtr scrn = xf86ConfigFbEntity (NULL, 0, entity, NULL, NULL,
                                             NULL, NULL);
      if (!scrn)
        continue;
      scrn->driverVersion = HURDFB_VERSION;
      scrn->driverName = HURDFB_NAME;
      scrn->name = HURDFB_NAME;
      scrn->Probe = hurdfb_probe;
      scrn->PreInit = hurdfb_pre_init;
      scrn->ScreenInit = hurdfb_screen_init;
      scrn->SwitchMode = hurdfb_switch_mode;
      scrn->AdjustFrame = hurdfb_adjust_frame;
      scrn->EnterVT = hurdfb_enter_vt;
      scrn->LeaveVT = hurdfb_leave_vt;
      scrn->ValidMode = hurdfb_valid_mode;
      scrn->FreeScreen = hurdfb_free;
      found = TRUE;
    }
  if (n > 0)
    free (sections);
  return found;
}

static const OptionInfoRec *
hurdfb_available_options (int chipid, int busid)
{
  return hurdfb_options;
}

static void
hurdfb_identify (int flags)
{
  xf86PrintChipsets (HURDFB_NAME, "driver for the boot loader's framebuffer",
                     hurdfb_chipsets);
}

static Bool
hurdfb_driver_func (ScrnInfoPtr scrn, xorgDriverFuncOp op, void *ptr)
{
  if (op != GET_REQUIRED_HW_INTERFACES)
    return FALSE;
  *(xorgHWFlags *) ptr = 0;     /* no I/O ports */
  return TRUE;
}

_X_EXPORT DriverRec HURDFB_DRIVER = {
  HURDFB_VERSION, HURDFB_NAME, hurdfb_identify, hurdfb_probe,
  hurdfb_available_options, NULL, 0, hurdfb_driver_func, NULL, NULL
};

static XF86ModuleVersionInfo hurdfb_version = {
  HURDFB_NAME, MODULEVENDORSTRING, MODINFOSTRING1, MODINFOSTRING2,
  XORG_VERSION_CURRENT, 0, 1, 0, ABI_CLASS_VIDEODRV, ABI_VIDEODRV_VERSION,
  MOD_CLASS_VIDEODRV, { 0, 0, 0, 0 }
};

static void *
hurdfb_setup (void *module, void *opts, int *errmaj, int *errmin)
{
  static Bool done = FALSE;

  if (done)
    {
      if (errmaj)
        *errmaj = LDR_ONCEONLY;
      return NULL;
    }
  done = TRUE;
  xf86AddDriver (&HURDFB_DRIVER, module, HaveDriverFuncs);
  return (void *) 1;
}

_X_EXPORT XF86ModuleData hurdfbModuleData = {
  &hurdfb_version, hurdfb_setup, NULL
};
