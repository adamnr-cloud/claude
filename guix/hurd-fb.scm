;;; Framebuffer console for GNU/Hurd on coreboot/Libreboot machines.
;;;
;;; Variants of Guix's gnumach and hurd packages with the patches from
;;; ../patches applied, and a procedure that switches an existing Hurd
;;; operating-system declaration over to them.
;;;
;;; Use with `guix system -L /path/to/this/repo/guix ...' and
;;; `(use-modules (hurd-fb))' in the Hurd system configuration.

(define-module (hurd-fb)
  #:use-module (guix packages)
  #:use-module (guix gexp)
  #:use-module (guix git-download)
  #:use-module (guix utils)
  #:use-module (gnu packages hurd)
  #:use-module (gnu services)
  #:use-module (gnu services hurd)
  #:use-module (gnu services shepherd)
  #:use-module (gnu system)
  #:use-module (ice-9 match)
  #:export (gnumach/fb
            gnumach/fb-upstream
            rumpkernel/debian-9
            hurd/fb
            hurd-fb-services
            hurd-console-size-service-type
            mach-console-getty-service-type
            operating-system-with-fb-console))

(define gnumach/fb
  (package
    (inherit gnumach)
    (source
     (origin
       (inherit (package-source gnumach))
       (patches
        (append
         (origin-patches (package-source gnumach))
         (list
          (local-file
           "../patches/gnumach/0001-multiboot-Fix-offset-of-the-framebuffer-colour-infor.patch")
          (local-file
           "../patches/gnumach/0002-kd-Draw-the-console-on-a-linear-framebuffer-when-the.patch")
          (local-file
           "../patches/gnumach/0003-multiboot-Request-video-information-on-x86_64-option.patch"))))))
    (arguments
     (substitute-keyword-arguments (package-arguments gnumach)
       ;; Ask GRUB for a linear framebuffer rather than EGA text; on
       ;; coreboot with a framebuffer there is no EGA text buffer.
       ((#:configure-flags flags ''())
        `(cons "--enable-linear-fb" ,flags))))))

;; Upstream gnumach draws its console on a framebuffer by itself since
;; December 2026, so it needs fewer patches: the ones here give the console
;; client the pixel format, and make the framebuffer work with GRUB's
;; "multiboot" command, the only one Guix's grub.cfg uses, as well as with
;; "multiboot2".
(define gnumach/fb-upstream
  (let ((commit "298e1a89055548b93a04bea70624e6a8329d76de")
        (revision "0"))
    (package
      (inherit gnumach)
      (version (git-version "1.8+git20261221" revision commit))
      (source
       (origin
         (method git-fetch)
         (uri (git-reference
               (url "https://git.savannah.gnu.org/git/hurd/gnumach.git")
               (commit commit)))
         (sha256
          (base32 "0rv6qay0rbyrps3n0l1jvrg4qkwszwfizz2918azd2rb1nwwgka8"))
         (file-name (git-file-name "gnumach" version))
         ;; Guix's own patches are left out; see the README.
         (patches
          (list
           (local-file
            "../patches/gnumach-upstream/0001-multiboot-Fix-offset-of-the-framebuffer-colour-infor.patch")
           (local-file
            "../patches/gnumach-upstream/0002-multiboot2-Pass-on-the-RGB-field-layout-of-the-frame.patch")
           (local-file
            "../patches/gnumach-upstream/0003-x86_64-Request-video-information-through-multiboot1-.patch")
           (local-file
            "../patches/gnumach-upstream/0004-kd-Leave-the-framebuffer-to-the-user-land-console-wh.patch")))))
      (arguments
       (substitute-keyword-arguments (package-arguments gnumach)
         ((#:configure-flags flags ''())
          `(cons "--enable-linear-fb" ,flags)))))))

(define rumpkernel/debian-9
  ;; Debian's rumpkernel packaging at 0~20250111-9, which adds Michael
  ;; Kelly's DMA bounce buffer support (patches/dma_bounce_buffers.diff) for
  ;; rumpdisk on real hardware.  Guix itself still packages -6.
  (let ((commit "9406e1fbbfd3de0a3265046dadb0d9e5e5748a0a")
        (revision "9"))
    (package
      (inherit rumpkernel)
      (version (git-version "0-20250111" revision commit))
      (source
       (origin
         (method git-fetch)
         (uri (git-reference
               (url "https://salsa.debian.org/hurd-team/rumpkernel.git")
               (commit commit)))
         (sha256
          (base32 "0z47lrcgkpiinzdy55wy6aaaqwp2r04zbwslda05pw6pi6snsyv7"))
         (file-name (git-file-name "rumpkernel" version))))
      (arguments
       (substitute-keyword-arguments (package-arguments rumpkernel)
         ((#:phases phases)
          #~(modify-phases #$phases
              ;; debian/rules defines NOGCCERROR since -9; NetBSD make
              ;; picks it up from the environment.
              (add-before 'build 'no-gcc-error
                (lambda _
                  (setenv "NOGCCERROR" "yes"))))))))))

(define hurd/fb
  (package
    (inherit hurd)
    ;; rumpdisk is linked statically against the rump kernel libraries.
    (inputs (modify-inputs (package-inputs hurd)
              (replace "rumpkernel" rumpkernel/debian-9)))
    (source
     (origin
       (inherit (package-source hurd))
       (patches
        (append
         (origin-patches (package-source hurd))
         (list
          (local-file
           "../patches/hurd/0001-console-client-Fix-the-framebuffer-driver-on-real-ha.patch")
          (local-file
           "../patches/hurd/0002-console-Report-width-with-the-width-not-the-number-o.patch")
          (local-file
           "../patches/hurd/0003-console-client-Say-why-the-framebuffer-driver-failed.patch")
          (local-file
           "../patches/hurd/0004-console-client-Draw-the-GNU-head-and-wide-characters.patch")
          (local-file
           "../patches/hurd/0005-console-Give-wide-characters-two-cells-without-the-C.patch")
          (local-file
           "../patches/hurd/0006-rumpnet-Don-t-lose-packets-that-arrive-together.patch")
          (local-file
           "../patches/hurd/0007-rumpnet-Don-t-let-a-stuck-interrupt-line-stop-the-sy.patch"))))))))

(define mach-console-getty-service-type
  ;; Guix's own gettys all wait for the Hurd console client, so when that
  ;; fails to start there is no way to log in.  This one runs on the kernel's
  ;; console, /dev/console, and doesn't depend on the client.
  (service-type
   (name 'mach-console-getty)
   (extensions
    (list (service-extension
           shepherd-root-service-type
           (lambda (hurd)
             (list (shepherd-service
                    (documentation "Run getty on the GNU Mach console.")
                    (provision '(term-console))
                    (requirement '(user-processes))
                    (start #~(make-forkexec-constructor
                              (list (string-append #$hurd "/libexec/getty")
                                    "38400" "console")))
                    (stop #~(make-kill-destructor))))))))
   (default-value hurd/fb)
   (description "Provide a login on the GNU Mach console, for when the Hurd
console client doesn't work.")))

;; Guix sets up /dev/vcs once, at the default 80x25, and afterwards leaves any
;; existing translator alone.  Set it on each boot, before the Shepherd starts
;; the console client.  By then boot code may already have started the old
;; translator by looking up /dev/vcs/1, hence "--goaway --force".
(define (hurd-console-size-activation size)
  (match size
    ((columns rows)
     #~(system* #$(file-append hurd/fb "/bin/settrans")
                "--passive" "--goaway" "--force"
                "/dev/vcs" "/hurd/console"
                #$(string-append "--width=" (number->string columns))
                #$(string-append "--height=" (number->string rows))
                ;; Total lines kept, scrollback included: twice the height,
                ;; as with the defaults.
                #$(string-append "--lines=" (number->string (* 2 rows)))))))

(define hurd-console-size-service-type
  (service-type
   (name 'hurd-console-size)
   (extensions
    (list (service-extension activation-service-type
                             hurd-console-size-activation)))
   (default-value '(170 48))            ;1366x768 with the 8x16 font
   (description "Set the size of the Hurd's virtual consoles, given as a list
of columns and rows.")))

(define (hurd-fb-services services)
  "Return SERVICES with the Hurd console, getty and login services using
hurd/fb, so that the console client is the patched one."
  (modify-services services
    (hurd-console-service-type
     config => (hurd-console-configuration
                (inherit config)
                (hurd hurd/fb)))
    (hurd-getty-service-type
     config => (hurd-getty-configuration
                (inherit config)
                (hurd hurd/fb)))
    (hurd-login-service-type
     config => (hurd-login-configuration
                (inherit config)
                (hurd hurd/fb)))))

(define* (operating-system-with-fb-console os #:key (gnumach gnumach/fb))
  "Return OS, a Hurd operating-system, booting GNUMACH with the servers and
console client from hurd/fb.  GNUMACH can be gnumach/fb or
gnumach/fb-upstream."
  (operating-system
    (inherit os)
    (kernel gnumach)
    (hurd hurd/fb)
    ;; /hurd, where the translators such as the console server are run from,
    ;; is a link into the system profile, so hurd/fb must be there too.
    (packages (map (match-lambda
                     ((? package? p)
                      (if (string=? (package-name p) "hurd") hurd/fb p))
                     (p p))
                   (operating-system-packages os)))
    (services (hurd-fb-services (operating-system-user-services os)))))
