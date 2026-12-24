AC_PREREQ([2.60])
AC_INIT([xf86-video-hurdfb], [0.1.0], [bug-hurd@gnu.org], [xf86-video-hurdfb])
AC_CONFIG_SRCDIR([src/hurdfb.c])
AC_CONFIG_HEADERS([config.h])
AC_CONFIG_AUX_DIR([.])
AM_INIT_AUTOMAKE([foreign dist-xz])
AM_MAINTAINER_MODE

AC_PROG_CC
AC_USE_SYSTEM_EXTENSIONS
LT_INIT([disable-static])
PKG_PROG_PKG_CONFIG

AC_ARG_WITH([xorg-module-dir],
  [AS_HELP_STRING([--with-xorg-module-dir=DIR],
    [Xorg modules directory [default=$libdir/xorg/modules]])],
  [moduledir="$withval"], [moduledir="$libdir/xorg/modules"])
AC_SUBST([moduledir])

PKG_CHECK_MODULES([XORG], [xorg-server >= 1.20 xproto])

# On the Hurd the framebuffer is described by the kernel's "mbinfo" device,
# which only root can open, through get_privileged_ports.  Elsewhere the
# driver is only good for testing, with the "MbInfo" and "Memory" options.
AC_CANONICAL_HOST
AS_CASE([$host_os], [gnu*], [on_hurd=yes], [on_hurd=no])
AS_IF([test "x$on_hurd" = xyes], [
  AC_CHECK_HEADER([hurd.h], [],
    [AC_MSG_ERROR([hurd.h is missing or does not compile; see config.log])])
  AC_CHECK_LIB([machuser], [device_open], [:],
    [AC_MSG_ERROR([libmachuser is missing])])
])
AM_CONDITIONAL([ON_HURD], [test "x$on_hurd" = xyes])

AC_CONFIG_FILES([Makefile src/Makefile man/Makefile])
AC_OUTPUT
