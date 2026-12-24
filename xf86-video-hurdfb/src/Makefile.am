AM_CFLAGS = $(XORG_CFLAGS) -Wall
hurdfb_drv_la_LTLIBRARIES = hurdfb_drv.la
hurdfb_drv_la_LDFLAGS = -module -avoid-version -no-undefined \
	-Wl,--unresolved-symbols=ignore-all
hurdfb_drv_la_LIBADD = $(XORG_LIBS)
hurdfb_drv_ladir = @moduledir@/drivers
hurdfb_drv_la_SOURCES = hurdfb.c mbinfo.c mbinfo.h
if ON_HURD
hurdfb_drv_la_LIBADD += -lmachuser -lhurduser
endif
