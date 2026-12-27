;; hurd-config-debug.scm plus X11, GNOME's window manager, Metacity, and wired
;; networking.  Log in on the Hurd console, then run: sudo start-desktop

(use-modules (gnu) (gnu system hurd)
             (gnu bootloader)
             (gnu bootloader grub)
             (hurd-fb)
             (hurd-desktop)
             (hurd-gnome)
             (hurd-network))

(use-service-modules networking)
(use-package-modules curl nss)

(operating-system-with-x11
 (operating-system-with-fb-console
  (operating-system
    (inherit %hurd-default-operating-system)
    (host-name "guix-hurd64")
    (timezone "Europe/London")
    (locale "en_GB.utf8")

    (bootloader (bootloader-configuration
                 (bootloader grub-minimal-bootloader)
                 (targets '("/dev/sda"))))

    (kernel-arguments '("noide"
                        "maxcpus=1"
                        "--verbose"))

    (file-systems (cons (file-system
                          (device "part:4:device:wd0")
                          (mount-point "/")
                          (type "ext2"))
                        %base-file-systems))

    (users (cons (user-account
                  (name "adam")
                  (group "users")
                  (supplementary-groups '("wheel")))
                 %base-user-accounts))

    (packages (cons* curl nss-certs %base-packages/hurd))

    (services
      (cons* (service mach-console-getty-service-type)
             (service hurd-console-size-service-type (list 170 48))
             (simple-service 'login-locale etc-profile-d-service-type
                             (list (plain-file "locale.sh" "\
export LANG=\"${LANG:-en_GB.utf8}\"\n")))
             (service static-networking-service-type
                      (list %loopback-static-networking))
             ;; Wired Ethernet, by DHCP.  Progress: /var/log/hurd-dhcp.log
             ;; Not started at boot until it's known to work on the X230:
             ;; run 'sudo herd start networking'.
             (service hurd-network-service-type
                      (hurd-network-configuration
                       (auto-start? #f)))
             %base-services/hurd)))
  #:gnumach gnumach/fb-upstream)
 ;; The console's layout is not affected by this.
 #:keyboard-layout "gb"
 #:session hurd-session/metacity)
