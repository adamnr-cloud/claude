;;; LibreWolf for the 64-bit GNU/Hurd, cross-built from Guix System on Linux.
;;;
;;; See docs/librewolf.md for what works.  Building this takes hours and needs
;;; about 20 GB of free disk space and 8 GB of memory.

(define-module (hurd-librewolf)
  #:use-module (guix)
  #:use-module (guix packages)
  #:use-module (guix utils)
  #:use-module (guix gexp)
  #:use-module (guix build-system gnu)
  #:use-module (guix build-system trivial)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (gnu packages)
  #:use-module (gnu packages assembly)
  #:use-module (gnu packages base)
  #:use-module (gnu packages bash)
  #:use-module (gnu packages compression)
  #:use-module (gnu packages cross-base)
  #:use-module (gnu packages fontutils)
  #:use-module (gnu packages gcc)
  #:use-module (gnu packages glib)
  #:use-module (gnu packages gtk)
  #:use-module (gnu packages icu4c)
  #:use-module (gnu packages image)
  #:use-module (gnu packages libevent)
  #:use-module (gnu packages libffi)
  #:use-module (gnu packages librewolf)
  #:use-module (gnu packages llvm)
  #:use-module (gnu packages m4)
  #:use-module (gnu packages node)
  #:use-module (gnu packages nss)
  #:use-module (gnu packages perl)
  #:use-module (gnu packages pkg-config)
  #:use-module (gnu packages python)
  #:use-module (gnu packages rust)
  #:use-module (gnu packages rust-apps)
  #:use-module (gnu packages video)
  #:use-module (gnu packages xdisorg)
  #:use-module (gnu packages xorg)
  #:use-module (hurd-gnome)
  #:use-module (ice-9 match)
  #:use-module (guix profiles)
  #:use-module (guix build-system cargo)
  #:export (hurd-clang
            rust-with-hurd-std
            librewolf/hurd))

(define-syntax-rule (gnome x) (@@ (hurd-gnome) x))

(define %target "x86_64-pc-gnu")
(define %rust-target "x86_64-unknown-hurd-gnu")


;;;
;;; Libraries.
;;;

;; The extra inputs are for example programs, and freeglut needs OpenGL.
(define libwebp/hurd
  (package/inherit libwebp
    (inputs (modify-inputs (package-inputs libwebp)
              (delete "freeglut" "giflib" "libtiff")))))

(define nss/hurd
  (package/inherit nss-next
    (arguments
     (substitute-keyword-arguments (package-arguments nss-next)
       ((#:phases phases)
        #~(modify-phases #$phases
            (add-after 'unpack 'support-hurd
              (lambda _
                ;; The Hurd has no fixed path limit, so nothing defines these.
                (let ((port (open-file "nss/coreconf/config.mk" "a")))
                  (display "\nDEFINES += -DPATH_MAX=4096 -DMAXPATHLEN=4096\n"
                           port)
                  (close-port port))
                (with-directory-excursion "nss/lib"
                  (substitute* "sysinit/nsssysinit.c"
                    (("^#ifndef LINUX")
                     "#if !defined(LINUX) && !defined(__GNU__)"))
                  (substitute* '("ssl/sslmutex.h" "ssl/sslmutex.c"
                                 "ssl/sslsnce.c")
                    (("defined\\(LINUX\\) \\|\\|")
                     "defined(LINUX) || defined(__GNU__) ||")))))))))))

;; Guix's libvpx ignores the target and builds a library for Linux.
(define libvpx/hurd
  (package/inherit libvpx
    (arguments
     (substitute-keyword-arguments (package-arguments libvpx)
       ((#:configure-flags flags)
        `(cons* "--target=x86_64-linux-gcc" "--disable-examples"
                "--disable-tools" "--disable-docs" "--disable-unit-tests"
                "--enable-pic" ,flags))
       ((#:phases phases)
        `(modify-phases ,phases
           (add-before 'configure 'set-cross-tools
             (lambda _ (setenv "CROSS" "x86_64-pc-gnu-")))))))))


;; Everything LibreWolf links with, in one directory.
(define libraries
  (profile
   (content
    (packages->manifest
     (list (gnome gtk+/hurd) (gnome cairo/hurd) (gnome pango/hurd)
           (gnome harfbuzz/hurd) (gnome gdk-pixbuf/hurd)
           (gnome at-spi2-core/hurd) (gnome libepoxy/hurd)
           glib dbus dbus-glib freetype fontconfig libwebp/hurd
           libjpeg-turbo pixman libffi libevent icu4c-78 nspr nss/hurd zlib
           libvpx/hurd libx11 libxext libxt libxtst libxrandr libxcursor
           libxi libxcomposite libxdamage libxinerama libxfixes libxrender
           libxcb libpthread-stubs libxft xorgproto)))
   (hooks '())
   (locales? #f)
   (allow-collisions? #t)))


;;;
;;; Compilers.  These run on Linux and produce code for the Hurd.
;;;

(define cross-libc/hurd (cross-libc %target))
(define cross-binutils/hurd (cross-binutils %target))
(define cross-gcc/hurd
  (cross-gcc %target #:xbinutils cross-binutils/hurd #:libc cross-libc/hurd))

;; 'hurd-clang' and 'hurd-clang++': Clang with the Hurd's C library and GCC's
;; C++ library.  Firefox needs Clang to generate its Rust bindings.
(define hurd-clang
  (package
    (name "hurd-clang")
    (version (package-version clang-21))
    (source #f)
    (build-system trivial-build-system)
    (arguments
     (list
      #:modules '((guix build utils))
      #:builder
      #~(begin
          (use-modules (guix build utils) (ice-9 ftw) (srfi srfi-1))
          (define sysroot (string-append #$output "/sysroot"))
          (define gcc #$cross-gcc/hurd)
          (define gcc:lib #$cross-gcc/hurd:lib)
          (define libc #$cross-libc/hurd)

          (define (link-tree from to)
            ;; Link the files of FROM into TO, keeping those already there.
            ;; Not with 'find-files': it visits a directory that has two names,
            ;; such as mach/machine and mach/x86_64, under only one of them,
            ;; and which one depends on the file system.
            (mkdir-p to)
            (for-each
             (lambda (name)
               (let ((file (string-append from "/" name))
                     (new (string-append to "/" name)))
                 (cond ((directory-exists? file) (link-tree file new))
                       ((not (file-exists? new)) (symlink file new)))))
             (scandir from (lambda (name)
                             (not (member name '("." "..")))))))

          ;; The C library, with the Hurd and Mach headers it uses.
          (for-each
           (lambda (dir)
             (when (directory-exists? (string-append dir "/include"))
               (link-tree (string-append dir "/include")
                          (string-append sysroot "/usr/include"))))
           (list libc #$@(map cadr
                              (package-propagated-inputs cross-libc/hurd))))
          (link-tree (string-append libc "/lib")
                     (string-append sysroot "/usr/lib"))
          (mkdir-p (string-append sysroot "/gnu"))
          (symlink "/gnu/store" (string-append sysroot "/gnu/store"))
          (for-each (lambda (file)
                      (let ((new (string-append sysroot "/usr/lib/"
                                                (basename file))))
                        (unless (file-exists? new) (symlink file new))))
                    (filter (lambda (file)
                              (not (string-suffix? ".py" file)))
                            (find-files gcc:lib "^lib.*\\.(so.*|a)$"
                                        #:stat stat)))

          ;; Clang has no __float128 for the Hurd.
          (let ((header (string-append sysroot "/usr/include/bits/floatn.h")))
            (delete-file header)
            (copy-file (string-append libc "/include/bits/floatn.h") header)
            (make-file-writable header)
            (substitute* header
              (("^/\\* Defined to 1 if __HAVE_FLOAT128.*" all)
               (string-append "#if defined __clang__ && defined __GNU__
# undef __HAVE_FLOAT128
# define __HAVE_FLOAT128 0
#endif

" all))))

          (let* ((crt (dirname (car (find-files gcc:lib "^crtbegin\\.o$"))))
                 (gcc-version (basename crt))
                 (install (string-append #$output "/gcc/lib/gcc/" #$%target
                                         "/" gcc-version))
                 (c++ (string-append gcc "/include/c++"))
                 (runtime (string-append libc "/lib:" gcc:lib "/lib:"
                                         gcc:lib "/" #$%target "/lib")))
            (link-tree crt install)
            (for-each
             (lambda (name includes)
               (let ((file (string-append #$output "/bin/hurd-" name)))
                 (mkdir-p (dirname file))
                 (call-with-output-file file
                   (lambda (port)
                     ;; The variables are those Guix sets for Linux.
                     (format port "#!~a
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH LIBRARY_PATH
exec ~a/bin/~a --target=~a --sysroot=~a --gcc-install-dir=~a -nostdlibinc ~a \\
  $HURD_CLANG_FLAGS -idirafter ~a/usr/include -Wl,-rpath=~a \\
  -Wl,--dynamic-linker=~a/lib/ld-x86-64.so.1 --ld-path=~a/bin/~a-ld \\
  -Wno-unused-command-line-argument \"$@\"~%"
                             #$(file-append bash-minimal "/bin/sh")
                             #$clang-21 name #$%rust-target sysroot install
                             includes sysroot runtime libc
                             #$cross-binutils/hurd #$%target)))
                 (chmod file #o555)))
             '("clang" "clang++")
             (list ""
                   (string-append "-isystem " c++ " -isystem " c++ "/"
                                  #$%target)))))))
    (home-page (package-home-page clang-21))
    (synopsis "Clang set up to compile for the 64-bit GNU/Hurd")
    (description "This package provides @command{hurd-clang} and
@command{hurd-clang++}, which run on GNU/Linux and produce code for the
GNU/Hurd.")
    (license (package-license clang-21))))

;; Guix's Rust, with the standard library for the Hurd added.  Guix's
;; 'make-rust-sysroot' would build the whole compiler again.
(define rust-with-hurd-std
  (package
    (name "rust-with-hurd-std")
    (version (package-version rust))
    (source (package-source rust))
    (build-system gnu-build-system)
    (arguments
     (list
      #:tests? #f
      #:strip-binaries? #f
      #:validate-runpath? #f
      #:phases
      #~(modify-phases %standard-phases
          (replace 'unpack
            (lambda* (#:key source #:allow-other-keys)
              (invoke "tar" "xf" source "--wildcards"
                      "--strip-components=1" "*/library")
              (chdir "library")
              (mkdir-p ".cargo")
              (call-with-output-file ".cargo/config.toml"
                (lambda (port)
                  (display "[source.crates-io]
replace-with = \"vendored-sources\"
[source.vendored-sources]
directory = \"vendor\"
" port)))))
          ;; Changing vendored files would invalidate their checksums.
          (delete 'patch-source-shebangs)
          (delete 'patch-usr-bin-file)
          (delete 'configure)
          (replace 'build
            (lambda _
              (setenv "HOME" (getcwd))
              (setenv "RUSTC_BOOTSTRAP" "1")
              (setenv "CFG_RELEASE" #$version)
              (setenv "CFG_VERSION" #$version)
              (setenv "CFG_RELEASE_CHANNEL" "stable")
              (setenv "__CARGO_DEFAULT_LIB_METADATA" "stablestd")
              (setenv "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER" "gcc")
              (setenv "CARGO_TARGET_X86_64_UNKNOWN_HURD_GNU_LINKER"
                      (which "hurd-clang"))
              (setenv "CC_x86_64_unknown_hurd_gnu" (which "hurd-clang"))
              (setenv "RUSTFLAGS" "-Cembed-bitcode=yes \
-Cforce-frame-pointers=yes -Zforce-unstable-if-unmarked")
              (invoke "cargo" "build" "--offline" "--release"
                      "--target" #$%rust-target "-p" "sysroot"
                      "--features" "panic-unwind backtrace"
                      "-j" (number->string (parallel-job-count)))))
          (replace 'install
            (lambda _
              (let* ((rust #$(this-package-native-input "rust"))
                     (rustlib (string-append #$output "/lib/rustlib"))
                     (hurd (string-append rustlib "/" #$%rust-target "/lib"))
                     (bin (string-append #$output "/bin")))
                (mkdir-p hurd)
                (mkdir-p bin)
                (for-each (lambda (file) (install-file file hurd))
                          (find-files (string-append "target/" #$%rust-target
                                                     "/release/deps")
                                      "\\.rlib$"))
                (for-each
                 (lambda (dir to)
                   (for-each
                    (lambda (file)
                      (symlink (string-append dir "/" file)
                               (string-append to "/" file)))
                    (filter (lambda (file)
                              (not (member file '("." ".." "rustlib"))))
                            (scandir dir))))
                 (list (string-append rust "/lib")
                       (string-append rust "/lib/rustlib"))
                 (list (string-append #$output "/lib") rustlib))
                (symlink (which "cargo") (string-append bin "/cargo"))
                (call-with-output-file (string-append bin "/rustc")
                  (lambda (port)
                    (format port "#!~a~%exec ~a/bin/rustc --sysroot ~a \"$@\"~%"
                            (which "sh") rust #$output)))
                (chmod (string-append bin "/rustc") #o555)))))
      #:modules '((guix build gnu-build-system) (guix build utils)
                  (srfi srfi-1) (ice-9 ftw))))
    (native-inputs
     `(("rust" ,rust)
       ("rust:cargo" ,rust "cargo")
       ("hurd-clang" ,hurd-clang)))
    (home-page (package-home-page rust))
    (synopsis "Rust compiler that can also compile for the 64-bit GNU/Hurd")
    (description "This package adds Rust's standard library for the GNU/Hurd
to Guix's Rust compiler, which runs on GNU/Linux.")
    (license (package-license rust))))


;;;
;;; LibreWolf.
;;;

;; The tools that Guix packs the source with depend on whether this is first
;; needed while cross-compiling.  Settle that now, so that LibreWolf is the
;; same whether it is built alone or as part of a system.
(parameterize ((%current-target-system #f))
  (force (origin-uri (package-source librewolf))))

(define librewolf/hurd
  (package
    (inherit librewolf)
    (arguments
     (list
      #:tests? #f
      #:strip-binaries? #f              ;done when packaging
      #:validate-runpath? #f
      #:imported-modules %cargo-utils-modules
      #:modules '((guix build gnu-build-system) (guix build utils)
                  (guix build cargo-utils) (srfi srfi-1) (ice-9 match))
      #:phases
      #~(modify-phases %standard-phases
          (add-after 'unpack 'support-hurd
            (lambda _
              (invoke "patch" "-p1" "--force" "-i"
                      #$(local-file
                         "../patches/librewolf/librewolf-162-hurd.patch"))))
          ;; The next two are from Guix's librewolf.
          (add-after 'unpack 'neuter-genai
            (lambda _
              (substitute* "lw/librewolf.cfg"
                (("defaultPref\\(\"browser\\.ml\\.")
                 "lockPref(\"browser.ml."))))
          (add-after 'patch-source-shebangs 'patch-cargo-checksums
            (lambda _
              (let ((null-hash
                     (string-append "e3b0c44298fc1c149afbf4c8996fb924"
                                    "27ae41e4649b934ca495991b7852b855")))
                (substitute* (find-files "." "Cargo\\.lock$")
                  (("(checksum = )\".*\"" all name)
                   (string-append name "\"" null-hash "\"")))
                (for-each generate-all-checksums
                          '("build" "dom/media" "dom/webauthn" "gfx" "intl"
                            "js" "media" "modules" "mozglue/static/rust"
                            "netwerk" "remote" "security/manager/ssl" "servo"
                            "storage" "third_party/rust" "toolkit"
                            "xpcom/rust" "services")))
              ;; Let cargo update Cargo.lock.
              (substitute* "build/RunCbindgen.py"
                (("args.append\\(\"--frozen\"\\)") "pass"))))
          (delete 'bootstrap)
          (replace 'configure
            (lambda _
              (define top (getcwd))
              (define libraries #$libraries)
              (define (host-compiler name)
                ;; Keep the search paths Guix sets for Linux out of the
                ;; environment: libclang would use them for the Hurd too.
                (let ((file (string-append top "/host-bin/host-" name)))
                  (mkdir-p (dirname file))
                  (call-with-output-file file
                    (lambda (port)
                      (format port "#!~a~%" (which "sh"))
                      (for-each
                       (lambda (variable)
                         (when (getenv variable)
                           (format port "export ~a=~a~%" variable
                                   (getenv variable))))
                       '("C_INCLUDE_PATH" "CPLUS_INCLUDE_PATH"
                         "LIBRARY_PATH"))
                      (format port "exec ~a -Wl,-rpath,~a/lib \"$@\"~%"
                              (which name)
                              #+(this-package-native-input "gcc:lib"))))
                  (chmod file #o755)
                  file))

              (setenv "HOST_CC" (host-compiler "clang"))
              (setenv "HOST_CXX" (host-compiler "clang++"))
              (for-each unsetenv
                        '("CPATH" "C_INCLUDE_PATH" "CPLUS_INCLUDE_PATH"
                          "LIBRARY_PATH" "CROSS_C_INCLUDE_PATH"
                          "CROSS_CPLUS_INCLUDE_PATH" "CROSS_LIBRARY_PATH"))
              (setenv "HURD_CLANG_FLAGS"
                      (string-append
                       "-idirafter " libraries "/include"
                       " -L" libraries "/lib"
                       " -Wl,-rpath-link=" libraries "/lib"
                       " -Wl,-rpath-link=" libraries "/lib/nss"
                       " -Wl,-rpath=" libraries "/lib/nss"
                       " -Wl,-rpath=" libraries "/lib"))
              (setenv "CC" (which "hurd-clang"))
              (setenv "CXX" (which "hurd-clang++"))
              (for-each (match-lambda
                          ((variable tool) (setenv variable (which tool))))
                        '(("AR" "llvm-ar") ("RANLIB" "llvm-ranlib")
                          ("NM" "llvm-nm") ("OBJCOPY" "llvm-objcopy")
                          ("STRIP" "llvm-strip") ("RUSTC" "rustc")
                          ("CARGO" "cargo") ("SHELL" "bash")
                          ("CONFIG_SHELL" "bash")
                          ("PKG_CONFIG" "pkg-config")))
              (setenv "PKG_CONFIG_PATH" "")
              (setenv "PKG_CONFIG_LIBDIR"
                      (string-append libraries "/lib/pkgconfig:"
                                     libraries "/share/pkgconfig"))
              (setenv "HOME" top)
              (setenv "LC_ALL" "C.UTF-8")
              (setenv "MACH_BUILD_PYTHON_NATIVE_PACKAGE_SOURCE" "none")
              (setenv "MOZBUILD_STATE_PATH" (string-append top "/state"))
              (mkdir-p "state")
              (setenv "MOZ_NOSPAM" "1")
              (setenv "MOZ_BUILD_DATE"
                      #$(@@ (gnu packages librewolf) %librewolf-build-id))
              (setenv "MOZCONFIG" (string-append top "/mozconfig.hurd"))
              (call-with-output-file "mozconfig.hurd"
                (lambda (port)
                  (format port "mk_add_options MOZ_OBJDIR=~a/obj~%" top)
                  (for-each
                   (lambda (flag) (format port "ac_add_options ~a~%" flag))
                   (list
                    "--enable-application=browser"
                    (string-append "--target=" #$%target)
                    "--enable-default-toolkit=cairo-gtk3-x11-only"
                    "--disable-bootstrap"
                    (string-append
                     "--with-libclang-path="
                     #+(this-package-native-input "clang") "/lib")
                    "--with-system-pixman"
                    "--with-system-ffi"
                    "--with-system-icu"
                    "--with-system-jpeg"
                    "--with-system-libevent"
                    "--with-system-libvpx"
                    "--with-system-nspr"
                    "--with-system-nss"
                    ;; Not --with-system-png: GTK would load a libpng that
                    ;; lacks animated PNG first.
                    "--with-system-webp"
                    "--with-system-zlib"
                    "--without-wasm-sandboxed-libraries"
                    "--disable-jemalloc" ;not ported
                    "--disable-webrtc"   ;not ported
                    "--disable-crashreporter"
                    "--disable-updater"
                    "--disable-tests"
                    "--disable-debug"
                    "--disable-debug-symbols"
                    "--disable-webdriver"
                    "--disable-synth-speechd"
                    "--disable-default-browser-agent"
                    "--disable-cargo-incremental"
                    "--enable-optimize"
                    "--enable-release"
                    "--enable-update-channel=release"
                    "--allow-addon-sideload"
                    "--with-unsigned-addon-scopes=app,system"
                    "--enable-proxy-bypass-protection"
                    "--with-distribution-id=org.guix"
                    "--with-branding=browser/branding/librewolf"
                    "--with-app-name=librewolf"))
                  (format port "export MOZ_TELEMETRY_REPORTING=
export MOZ_REQUIRE_SIGNING=
export MOZILLA_OFFICIAL=1
export MOZ_APP_REMOTINGNAME=LibreWolf
export MOZ_PKG_VERSION=~a
export CFLAGS=\"~a\"
export CXXFLAGS=\"~a\"~%" #$(package-version this-package)
"-ftrivial-auto-var-init=zero -fwrapv -Wno-backend-plugin"
"-ftrivial-auto-var-init=zero -fwrapv -Wno-backend-plugin")))
              (invoke "python3" "./mach" "--log-no-times" "configure")))
          (replace 'build
            (lambda* (#:key (parallel-build? #t) #:allow-other-keys)
              (invoke "python3" "./mach" "--log-no-times" "build"
                      (string-append
                       "-j" (if parallel-build?
                                (number->string (parallel-job-count))
                                "1")))))
          (add-after 'build 'neutralise-store-references
            ;; about:buildconfig names the compilers.  Without this they
            ;; would all be installed on the Hurd.
            (lambda _
              (substitute* "obj/dist/bin/chrome/toolkit/content/global/buildconfig.html"
                (("/gnu/store/([0-9a-z]{8})([0-9a-z]{24})" _ start end)
                 (string-append "/gnu/store/" start
                                "<!-- not a runtime dependency -->" end)))))
          (replace 'install
            (lambda _
              (define libraries #$libraries)
              (define lib (string-append #$output "/lib/librewolf"))
              (define bin (string-append #$output "/bin"))
              (define applications
                (string-append #$output "/share/applications"))
              (invoke "make" "-C" "obj" "stage-package")
              (copy-recursively "obj/dist/librewolf" lib)
              (when (file-exists? (string-append lib "/librewolf-bin"))
                (delete-file (string-append lib "/librewolf-bin")))
              (mkdir-p bin)
              (call-with-output-file (string-append bin "/librewolf")
                (lambda (port)
                  (format port "#!~a
export LD_LIBRARY_PATH=\"~a/lib/nss${LD_LIBRARY_PATH:+:}$LD_LIBRARY_PATH\"
export XDG_DATA_DIRS=\"~a/share${XDG_DATA_DIRS:+:}$XDG_DATA_DIRS\"
export MOZ_LEGACY_PROFILES=1
export MOZ_ALLOW_DOWNGRADE=1
exec ~a/librewolf \"$@\"~%"
                          #$(file-append bash-minimal "/bin/sh")
                          libraries libraries lib)))
              (chmod (string-append bin "/librewolf") #o555)
              (for-each
               (lambda (size)
                 (let ((dir (string-append #$output "/share/icons/hicolor/"
                                           size "x" size "/apps")))
                   (mkdir-p dir)
                   (symlink (string-append lib "/browser/chrome/icons/default"
                                           "/default" size ".png")
                            (string-append dir "/librewolf.png"))))
               '("16" "32" "48" "64" "128"))
              (mkdir-p applications)
              (call-with-output-file
                  (string-append applications "/librewolf.desktop")
                (lambda (port)
                  (format port "[Desktop Entry]
Type=Application
Name=LibreWolf
GenericName=Web Browser
Exec=~a/librewolf %u
Icon=librewolf
Terminal=false
Categories=Network;WebBrowser;
MimeType=text/html;x-scheme-handler/http;x-scheme-handler/https;
StartupWMClass=librewolf~%" bin))))))))
    (inputs (list bash-minimal))
    (native-inputs
     `(("clang" ,clang-21)
       ("gcc:lib" ,gcc "lib")
       ("hurd-clang" ,hurd-clang)
       ("llvm" ,llvm-21)
       ("m4" ,m4)
       ("nasm" ,nasm)
       ("node" ,node-lts)
       ("perl" ,perl)
       ;; Guix's cross pkg-config would ignore PKG_CONFIG_LIBDIR.
       ("pkg-config" ,(@@ (gnu packages pkg-config) %pkg-config))
       ("python" ,python)
       ("rust-cbindgen" ,rust-cbindgen-0.29)
       ("rust" ,rust-with-hurd-std)
       ("unzip" ,unzip)
       ("which" ,which)
       ("zip" ,zip)))))
