;;; X11 and GNOME programs on GNU/Hurd, on a boot loader framebuffer.
;;;
;;; GNOME Shell can't run on the Hurd: see ../README.md.  This gives the
;;; parts of GNOME that only need X11, starting with Metacity, GNOME's own
;;; window manager.

(define-module (hurd-desktop)
  #:use-module (guix packages)
  #:use-module (guix gexp)
  #:use-module (guix records)
  #:use-module (guix utils)
  #:use-module (guix build-system gnu)
  #:use-module (guix build-system trivial)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (gnu packages autotools)
  #:use-module (gnu packages base)
  #:use-module (gnu packages bash)
  #:use-module (gnu packages gnupg)
  #:use-module (gnu packages hurd)
  #:use-module (gnu packages compression)
  #:use-module (gnu packages pkg-config)
  #:use-module (gnu packages xdisorg)
  #:use-module (gnu packages fonts)
  #:use-module (gnu packages fontutils)
  #:use-module (gnu packages xorg)
  #:use-module (gnu services)
  #:use-module (gnu services hurd)
  #:use-module (gnu services shepherd)
  #:use-module (gnu system)
  #:use-module (hurd-fb)
  #:export (xorg-server/hurd
            xf86-video-hurdfb
            xf86-input-keyboard/hurd
            xf86-input-mouse/hurd
            hurd-x11-console-service-type
            hurd-x11-service-type
            hurd-x11-configuration
            xterm/hurd
            hurd-session/xterm
            operating-system-with-x11))

;; Xorg without what needs Linux (udev, DRM, logind) or Mesa (GLX, glamor).
;; Everything is drawn by the CPU anyway.
(define xorg-server/hurd
  (package
    (inherit xorg-server)
    (name "xorg-server-hurd")
    (source (origin
              (inherit (package-source xorg-server))
              (patches '())))           ;they only concern Linux drivers
    (propagated-inputs
     (list libpciaccess libxcvt pixman xorgproto))
    (inputs
     (list libgcrypt libxau libxdmcp libxfont2 libxkbfile libxshmfence
           xkbcomp xkeyboard-config xtrans zlib))
    (native-inputs (list pkg-config))
    (arguments
     (list
      #:tests? #f                       ;needs Xvfb
      #:configure-flags
      #~(list (string-append "--with-xkb-path="
                             #$(this-package-input "xkeyboard-config")
                             "/share/X11/xkb")
              "--with-xkb-output=/tmp"
              (string-append "--with-xkb-bin-directory="
                             #$(this-package-input "xkbcomp") "/bin")
              "--with-default-font-path=built-ins"
              "--with-sha1=libgcrypt"
              "--localstatedir=/var"
              "--enable-xorg"
              "--disable-xvfb" "--disable-xnest" "--disable-xephyr"
              "--disable-glx" "--disable-glamor" "--disable-libdrm"
              "--disable-dri" "--disable-dri2" "--disable-dri3"
              "--disable-config-udev" "--disable-config-hal"
              "--disable-systemd-logind" "--disable-suid-wrapper"
              "--disable-xselinux" "--disable-unit-tests"
              "--disable-docs" "--disable-devel-docs")
      #:phases
      #~(modify-phases %standard-phases
          (add-before 'configure 'leave-/var-alone
            (lambda _
              ;; Installing would create /var/log, outside the store.
              (substitute* "hw/xfree86/Makefile.in"
                (("\\$\\(MKDIR_P\\).*logdir.*") "true\n")))))))
    (synopsis "Xorg server for GNU/Hurd, without 3D acceleration")))

(define-syntax-rule (with-xorg-server/hurd p)
  "Return P, an Xorg driver, built against xorg-server/hurd."
  (package
    (inherit p)
    (inputs (modify-inputs (package-inputs p)
              (replace "xorg-server" xorg-server/hurd)))))

(define xf86-input-keyboard/hurd (with-xorg-server/hurd xf86-input-keyboard))
(define xf86-input-mouse/hurd (with-xorg-server/hurd xf86-input-mouse))

(define xf86-video-hurdfb
  (package
    (name "xf86-video-hurdfb")
    (version "0.2.0")
    (source (local-file "../xf86-video-hurdfb" "xf86-video-hurdfb-checkout"
                        #:recursive? #t))
    (build-system gnu-build-system)
    (arguments
     (list #:configure-flags
           #~(list (string-append "--with-xorg-module-dir="
                                  #$output "/lib/xorg/modules"))))
    (inputs (list xorg-server/hurd))
    (native-inputs (list autoconf automake libtool pkg-config))
    (home-page "https://www.gnu.org/software/hurd/")
    (synopsis "Xorg driver for the boot loader's framebuffer on GNU/Hurd")
    (description
     "This Xorg video driver draws on the linear framebuffer that the boot
loader hands to GNU Mach, for instance the one Libreboot sets up.  It needs
neither a video BIOS nor a kernel graphics driver.")
    (license license:x11)))


;;;
;;; Services.
;;;

;; Guix's own console service, with the mouse, and with the "repeaters" that
;; hand the keyboard and the mouse over to X while it runs.
(define (hurd-x11-console-program hurd)
  (program-file
   "hurd-x11-console"
   #~(let* ((console (string-append #$hurd "/bin/console"))
            (common '("-c" "/dev/vcs" "-d" "vga" "-d" "generic_speaker"
                      "-d" "pc_kbd" "--repeat=kbd"))
            (mouse '("-d" "pc_mouse" "--protocol=ps/2" "--repeat=mouse")))
       ;; The client gives up when any driver fails to start.  Without it
       ;; nobody can log in, so do without the mouse rather than that.
       (define status (apply system* console (append common mouse)))
       (unless (status:term-sig status)
         (format (current-error-port)
                 "console client exited; trying without the mouse~%")
         (apply execl console console common)))))

(define hurd-x11-console-service-type
  (service-type
   (name 'hurd-x11-console)
   (extensions
    (list (service-extension
           shepherd-root-service-type
           (lambda (hurd)
             (list (shepherd-service
                    (documentation "Run the Hurd console client, for X11.")
                    (provision '(console))
                    (requirement '(user-processes))
                    (start #~(make-forkexec-constructor
                              (list #$(hurd-x11-console-program hurd))))
                    (stop #~(make-kill-destructor))))))
          (service-extension
           activation-service-type
           (const
            ;; The console client puts the repeaters in /dev/cons.
            #~(for-each (lambda (name)
                          (let ((link (string-append "/dev/" name)))
                            (false-if-exception (delete-file link))
                            (symlink (string-append "cons/" name) link)))
                        '("kbd" "mouse"))))))
   (default-value hurd/fb)
   (description "Run the Hurd console client so that X11 can use the keyboard
and the mouse.")))

;; Settings: the XKB keyboard layout, and the program to run as the session.
(define-record-type* <hurd-x11-configuration>
  hurd-x11-configuration make-hurd-x11-configuration
  hurd-x11-configuration?
  (keyboard-layout hurd-x11-configuration-keyboard-layout ;string
                   (default "us"))
  (session         hurd-x11-configuration-session)) ;file-like

(define (hurd-xorg.conf config)
  (mixed-text-file "hurd-xorg.conf" "\
Section \"Files\"
  ModulePath \"" xf86-video-hurdfb "/lib/xorg/modules\"
  ModulePath \"" xf86-input-keyboard/hurd "/lib/xorg/modules\"
  ModulePath \"" xf86-input-mouse/hurd "/lib/xorg/modules\"
  ModulePath \"" xorg-server/hurd "/lib/xorg/modules\"
EndSection
Section \"ServerFlags\"
  # There is no udev to find devices with.
  Option \"AutoAddDevices\" \"false\"
  Option \"AutoAddGPU\" \"false\"
  # Allow Ctrl-Alt-Backspace: there is no other way out of a stuck session.
  Option \"DontZap\" \"false\"
EndSection
Section \"ServerLayout\"
  Identifier \"layout\"
  Screen \"screen\"
  InputDevice \"keyboard\" \"CoreKeyboard\"
  InputDevice \"mouse\" \"CorePointer\"
EndSection
Section \"Device\"
  Identifier \"framebuffer\"
  Driver \"hurdfb\"
EndSection
Section \"Screen\"
  Identifier \"screen\"
  Device \"framebuffer\"
EndSection
Section \"InputDevice\"
  Identifier \"keyboard\"
  Driver \"kbd\"
  Option \"XkbLayout\" \"" (hurd-x11-configuration-keyboard-layout config) "\"
  Option \"XkbOptions\" \"terminate:ctrl_alt_bksp\"
EndSection
Section \"InputDevice\"
  Identifier \"mouse\"
  Driver \"mouse\"
  Option \"Protocol\" \"OSMouse\"
  Option \"Device\" \"/dev/mouse\"
EndSection
"))

(define (start-desktop config)
  "Return the 'start-desktop' command: run X as root, which it needs to be to
map the framebuffer, and the session as an ordinary user."
  (program-file
   "start-desktop"
   (with-imported-modules '((guix build utils))
     #~(begin
         (use-modules (guix build utils)
                      (ice-9 binary-ports)
                      (ice-9 match)
                      (rnrs bytevectors))

         (define (die . args)
           (apply format (current-error-port) args)
           (newline (current-error-port))
           (exit 1))

         (define (wait-for ready? seconds)
           (let loop ((n (* 2 seconds)))
             (or (ready?)
                 (and (> n 0)
                      (begin (usleep 500000) (loop (- n 1)))))))

         (unless (zero? (getuid))
           (die "Run this as root: sudo start-desktop"))

         (define user
           (match (command-line)
             ((_ name) name)
             ((_) (or (getenv "SUDO_USER") "root"))
             (_ (die "Usage: start-desktop [USER]"))))
         (define pw
           (or (false-if-exception (getpwnam user))
               (die "No such user: ~a" user)))
         (define (user-groups name gid)
           ;; NAME's groups, as a vector of IDs, starting with GID.
           (setgrent)
           (let loop ((ids (list gid)))
             (match (getgrent)
               (#f (endgrent) (list->vector (reverse ids)))
               (group (loop (if (and (member name (group:mem group))
                                     (not (= gid (group:gid group))))
                                (cons (group:gid group) ids)
                                ids))))))
         (define home (passwd:dir pw))
         (define log "/var/log/Xorg.0.log")
         (define socket "/tmp/.X11-unix/X0")

         ;; The console client takes a while to set these up at boot; X
         ;; gives up at once when they are missing.
         (unless (wait-for (lambda () (file-exists? "/dev/kbd")) 30)
           (die "/dev/kbd is missing: is the 'console' service running?"))

         ;; Only this user may connect to the display.
         (define cookie
           (string-concatenate
            (map (lambda (n)
                   (string-pad (number->string n 16) 2 #\0))
                 (bytevector->u8-list
                  (call-with-input-file "/dev/urandom"
                    (lambda (port) (get-bytevector-n port 16))
                    #:binary #t)))))
         (define (write-authority file uid gid)
           (false-if-exception (delete-file file))
           (close-port (open file (logior O_CREAT O_EXCL O_WRONLY) #o600))
           (chown file uid gid)
           (invoke #$(file-append xauth "/bin/xauth") "-q" "-f" file
                   "add" ":0" "MIT-MAGIC-COOKIE-1" cookie)
           (chown file uid gid))
         (define server-auth "/var/run/start-desktop.xauth")
         (define user-auth (string-append home "/.Xauthority"))
         (write-authority server-auth 0 0)
         (write-authority user-auth (passwd:uid pw) (passwd:gid pw))

         (define (spawn* thunk)
           (match (primitive-fork)
             (0 (dynamic-wind
                  (const #t)
                  thunk
                  (lambda () (primitive-_exit 127))))
             (pid pid)))
         (define (redirect file)
           ;; Text on the console would end up in the middle of the picture.
           (let ((port (open file (logior O_CREAT O_TRUNC O_WRONLY) #o600)))
             (dup2 (fileno port) 1)
             (dup2 (fileno port) 2)))

         ;; Look through the fonts once, rather than in every program at the
         ;; same time.  That takes long enough on a slow machine for GNOME
         ;; Terminal to give up waiting for its server.
         (let ((fonts #$(file-append font-adwaita "/share/fonts"))
               (stamp "/var/cache/fontconfig/start-desktop"))
           (unless (equal? fonts
                           (false-if-exception
                            (call-with-input-file stamp read)))
             (format #t "Preparing the fonts, once after an update...~%")
             (when (zero? (system* #$(file-append fontconfig "/bin/fc-cache")
                                   fonts))
               (call-with-output-file stamp
                 (lambda (port) (write fonts port))))))

         (false-if-exception (delete-file socket))
         (define x-server
           (spawn*
            (lambda ()
              (redirect "/var/log/Xorg.0.stderr")
              (execl #$(file-append xorg-server/hurd "/bin/Xorg") "Xorg"
                     ":0" "-config" #$(hurd-xorg.conf config)
                     "-logfile" log "-auth" server-auth
                     "-noreset" "-nolisten" "tcp"))))

         (define (x-running?)
           (match (waitpid x-server WNOHANG)
             ((0 . _) #t)
             (_ #f)))
         (unless (wait-for (lambda ()
                             (or (file-exists? socket)
                                 (not (x-running?))))
                           60)
           (kill x-server SIGTERM)
           (die "X did not start; see ~a" log))
         (unless (file-exists? socket)
           (die "X stopped; see ~a" log))

         (define session
           (spawn*
            (lambda ()
              ;; On the Hurd the effective group is simply the first one, and
              ;; setgid replaces it, so this must come before setgroups.
              (setgid (passwd:gid pw))
              (setgroups (user-groups user (passwd:gid pw)))
              (setuid (passwd:uid pw))
              (chdir home)
              (redirect (string-append home "/.start-desktop.log"))
              (setenv "HOME" home)
              (setenv "USER" user)
              (setenv "LOGNAME" user)
              (setenv "SHELL" (passwd:shell pw))
              (setenv "DISPLAY" ":0")
              (setenv "XAUTHORITY" user-auth)
              ;; GNOME Terminal refuses to start in another encoding.
              (unless (getenv "LANG") (setenv "LANG" "en_GB.utf8"))
              ;; Its bus only makes programs wait for a time-out here.
              (setenv "NO_AT_BRIDGE" "1")
              (setenv "GTK_A11Y" "none")
              (execl #$(hurd-x11-configuration-session config)
                     "session"))))

         ;; Finish when either of them does.
         (let loop ()
           (match (waitpid WAIT_ANY)
             ((pid . _)
              (cond ((= pid session) (kill x-server SIGTERM)
                     (waitpid x-server))
                    ((= pid x-server)
                     (false-if-exception (kill session SIGTERM)))
                    (else (loop))))))))))

;; The profile only takes packages.
(define (start-desktop-package config)
  (package
    (name "start-desktop")
    (version "0")
    (source #f)
    (build-system trivial-build-system)
    (arguments
     (list #:builder
           #~(begin
               (mkdir #$output)
               (mkdir (string-append #$output "/bin"))
               (symlink #$(start-desktop config)
                        (string-append #$output "/bin/start-desktop")))))
    (home-page "https://www.gnu.org/software/hurd/")
    (synopsis "Start X11 and a desktop session on the Hurd")
    (description "Run X11 on the boot loader's framebuffer, with a session.")
    (license license:gpl3+)))

(define hurd-x11-service-type
  (service-type
   (name 'hurd-x11)
   (extensions
    (list (service-extension profile-service-type
                             (compose list start-desktop-package))))
   (description "Provide the 'start-desktop' command.")))

;; glibc's headers define TIOCLSET, but the Hurd's terminals reject it, and
;; xterm then exits.  It sets the same modes with termios anyway.
(define xterm/hurd
  (package
    (inherit xterm)
    (arguments
     (substitute-keyword-arguments (package-arguments xterm)
       ((#:phases phases #~%standard-phases)
        #~(modify-phases #$phases
            (add-after 'unpack 'do-without-TIOCLSET
              (lambda _
                (substitute* "main.c"
                  (("^#ifdef TIOCLSET")
                   "#if defined(TIOCLSET) && !defined(__GNU__)"))))))))))

;; The smallest useful session, to check that X itself works.
(define hurd-session/xterm
  (program-file
   "hurd-session-xterm"
   #~(execl #$(file-append xterm/hurd "/bin/xterm") "xterm" "-ls")))

(define* (operating-system-with-x11 os #:key (keyboard-layout "us")
                                    (session hurd-session/xterm))
  "Return OS, a Hurd operating-system, with the 'start-desktop' command, which
runs SESSION under X.  KEYBOARD-LAYOUT is an XKB layout name such as \"gb\"."
  (operating-system
    (inherit os)
    (services
     (cons* (service hurd-x11-console-service-type hurd/fb)
            (service hurd-x11-service-type
                     (hurd-x11-configuration
                      (keyboard-layout keyboard-layout)
                      (session session)))
            (modify-services (operating-system-user-services os)
              (delete hurd-console-service-type))))))
