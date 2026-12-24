;;; The parts of GNOME that cross-compile for GNU/Hurd: GTK 3 with only its
;;; X11 backend, and Metacity, GNOME's window manager for X11.
;;;
;;; Guix's own packages can't be cross-compiled as they are: they pull in
;;; Mesa, Wayland, Rust (librsvg) and Python modules for the target.  These
;;; variants leave out what needs those.

(define-module (hurd-gnome)
  #:use-module (guix packages)
  #:use-module (guix gexp)
  #:use-module (guix utils)
  #:use-module (guix download)
  #:use-module (hurd-desktop)
  #:use-module (gnu packages bash)
  #:use-module (gnu packages fontutils)
  #:use-module (gnu packages freedesktop)
  #:use-module (gnu packages fribidi)
  #:use-module (gnu packages gettext)
  #:use-module (gnu packages gl)
  #:use-module (gnu packages glib)
  #:use-module (gnu packages gnome)
  #:use-module (gnu packages gtk)
  #:use-module (gnu packages base)
  #:use-module (gnu packages autotools)
  #:use-module (gnu packages pkg-config)
  #:use-module (gnu packages python)
  #:use-module (gnu packages web)
  #:use-module (gnu packages xdisorg)
    #:use-module (gnu packages xorg)
  #:export (libepoxy/hurd
            gdk-pixbuf/hurd
            at-spi2-core/hurd
            gsettings-desktop-schemas/hurd
            gtk+/hurd
            metacity/hurd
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
               (add-after 'unpack 'patch-schemas
                 (lambda _
                   ;; There are no GNOME backgrounds or fonts to refer to.
                   (substitute* (find-files "schemas"
                                            "\\.gschema\\.xml\\.in$")
                     (("'Source Code Pro 10'") "'Monospace 11'")))))))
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

;; Metacity and a terminal.  Closing the terminal ends the session.
(define hurd-session/metacity
  (program-file
   "hurd-session-metacity"
   #~(let ((spawn (lambda (program . args)
                    (when (zero? (primitive-fork))
                      (dynamic-wind
                        (const #t)
                        (lambda () (apply execl program program args))
                        (lambda () (primitive-_exit 127)))))))
       (setenv "XDG_DATA_DIRS"
               (string-append #$gtk+/hurd "/share:"
                              #$gsettings-desktop-schemas/hurd "/share:"
                              #$metacity/hurd "/share:"
                              #$shared-mime-info "/share:"
                              "/run/current-system/profile/share"))
       ;; Dconf isn't available; keep settings in ~/.config instead.
       (setenv "GSETTINGS_BACKEND" "keyfile")
       (setenv "GDK_BACKEND" "x11")
       (system* #$(file-append xsetroot "/bin/xsetroot")
                "-solid" "#3465a4" "-cursor_name" "left_ptr")
       (spawn #$(file-append metacity/hurd "/bin/metacity"))
       (execl #$(file-append xterm/hurd "/bin/xterm") "xterm" "-ls"
              "-fa" "Monospace" "-fs" "11" "-geometry" "100x30+60+60"))))
