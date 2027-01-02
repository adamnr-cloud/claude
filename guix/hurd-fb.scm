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
  #:use-module (gnu packages)
  #:use-module (gnu packages hurd)
  #:use-module (gnu services)
  #:use-module (gnu services hurd)
  #:use-module (gnu services shepherd)
  #:use-module (gnu system)
  #:use-module (ice-9 match)
  #:export (gnumach/fb
            gnumach/fb-upstream
            gnumach/smp
            rumpkernel/debian-9
            hurd/fb
            hurd-fb-services
            hurd-console-size-service-type
            mach-console-getty-service-type
            operating-system-with-fb-console))

;; Upstream gnumach draws its console on a framebuffer by itself since
;; December 2026, so it needs fewer patches: the ones here give the console
;; client the pixel format, and make the framebuffer work with GRUB's
;; "multiboot" command, the only one Guix's grub.cfg uses, as well as with
;; "multiboot2".
(define gnumach/fb-upstream
  (let ((commit "3f85993064e9779f58973c38527de9b6ccc8190d")
        (revision "0"))
    (package
      (inherit gnumach)
      (version (git-version "1.8+git20261230" revision commit))
      (source
       (origin
         (method git-fetch)
         (uri (git-reference
               (url "https://git.savannah.gnu.org/git/hurd/gnumach.git")
               (commit commit)))
         (sha256
          (base32 "0zsbcrg0658c49xbly86lrbjfzyinmwcsdka4c84hkby9hipxmsz"))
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
            "../patches/gnumach-upstream/0004-kd-Leave-the-framebuffer-to-the-user-land-console-wh.patch")
           (local-file
            "../patches/gnumach-upstream/0005-pmap-Map-the-framebuffer-for-user-space-with-Write-C.patch")))))
      (arguments
       (substitute-keyword-arguments (package-arguments gnumach)
         ((#:configure-flags flags ''())
          `(cons "--enable-linear-fb" ,flags)))))))

;; The older name, from when this repository carried its own framebuffer
;; console for the gnumach Guix packages.
(define gnumach/fb gnumach/fb-upstream)

;; The same with support for several CPUs, which gnumach only has when built
;; with --enable-ncpus; Guix's gnumach always runs on one CPU, and "maxcpus"
;; is not a gnumach option.  The two patches are from bug-hurd, December 2026,
;; and not merged yet.  Don't use --enable-ncpus with a gnumach older than
;; 838240bb (November 2026): starting the other CPUs corrupted kernel memory.
(define gnumach/smp
  (package
    (inherit gnumach/fb-upstream)
    (source
     (origin
       (inherit (package-source gnumach/fb-upstream))
       (patches
        (append
         (origin-patches (package-source gnumach/fb-upstream))
         (list
          (local-file
           "../patches/gnumach-smp/0001-acpi_parse_apic-Map-whole-ACPI-tables.patch")
          (local-file
           "../patches/gnumach-smp/0002-smp-Keep-the-BSP-s-lapic-enabled-when-starting-other.patch"))))))
    (arguments
     (substitute-keyword-arguments (package-arguments gnumach/fb-upstream)
       ((#:configure-flags flags ''())
        `(cons "--enable-ncpus=8" ,flags))))))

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

;; Guix's "fsck --all" skips the root file system: fstab entries come without
;; the fs_passno field, and name the device in a way e2fsck cannot open.
;; ext2fs leaves replaying its journal to e2fsck, and stays read-only until
;; that is done, so check the root explicitly.
(define %check-root-commands
  "\
root=
for i in \"$@\"; do
    case $i in
        (root=part:*:device:*)
            root=${i#root=part:}
            root=/dev/${root##*:}s${root%%:*}
            ;;
        (root=device:*)
            root=/dev/${i#root=device:}
            ;;
    esac
done

if test -n \"$root\"; then
    echo \"Checking the root file system, $root...\"
    e2fsck -p \"$root\"
    status=$?
    # Make ext2fs notice what e2fsck changed.
    fsysopts / --update --readonly
    if test $status -ge 4; then
        echo
        echo \"The root file system has errors that need a manual repair.\"
        echo \"Nothing was started.  From another system, run e2fsck -f on\"
        echo \"this partition, then boot again.\"
    fi
    (exit $status)
else
    echo \"Unknown root device, not checking it\"
fi
")

(define hurd/fb
  ;; Upstream Hurd of 23 December 2026, for ext2fs's journal: Guix's version
  ;; is from October 2025.  hurd-headers, which glibc is built with, stay at
  ;; Guix's version; the interfaces haven't changed.
  (let ((commit "92b00125d58570fed04829ea68275f126a845775")
        (revision "0"))
    (package
      (inherit hurd)
      (version (git-version "0.9.git20261223" revision commit))
      ;; rumpdisk is linked statically against the rump kernel libraries.
      (inputs (modify-inputs (package-inputs hurd)
                (replace "rumpkernel" rumpkernel/debian-9)))
      (source
       (origin
         (method git-fetch)
         (uri (git-reference
               (url "https://git.savannah.gnu.org/git/hurd/hurd.git")
               (commit commit)))
         (sha256
          (base32 "0bhyaaymkq2r2vv88m2crj3mc64d0s24x0rfyvn794f6fb2ds3zl"))
         (file-name (git-file-name "hurd" version))
         (patches
          (append
           ;; Guix's other two patches: one is upstream now, the other is
           ;; part of 0008.
           (search-patches "hurd-refcounts-assert.patch")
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
             "../patches/hurd/0007-rumpnet-Don-t-let-a-stuck-interrupt-line-stop-the-sy.patch")
            (local-file
             "../patches/hurd/0008-Build-with-the-older-rumpkernel.patch")
            (local-file
             "../patches/hurd/0009-libdiskfs-Don-t-hold-a-journal-handle-while-waiting-.patch"))))))
      (arguments
       (substitute-keyword-arguments (package-arguments hurd)
         ((#:phases phases)
          `(modify-phases ,phases
             (add-after 'create-runsystem 'check-root
               (lambda _
                 (substitute* "daemons/runsystem.sh"
                   (("^if test -f /etc/fstab; then")
                    (string-append ,%check-root-commands
                                   "\nstatus=$?\n\nif false; then"))
                   (("^    echo .No /etc/fstab found.*")
                    "    (exit $status)\n")))))))))))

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
     (hurd-console-size-activation (list columns rows hurd/fb)))
    ((columns rows hurd)
     #~(system* #$(file-append hurd "/bin/settrans")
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
of columns, rows and optionally the Hurd package to use.")))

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

(define* (operating-system-with-fb-console os #:key (gnumach gnumach/fb-upstream))
  "Return OS, a Hurd operating-system, booting GNUMACH with the servers and
console client from hurd/fb.  GNUMACH can be gnumach/fb-upstream or
gnumach/smp."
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
