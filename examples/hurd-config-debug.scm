;; Loopback only, plus a login on the kernel's console.  Use this to get a
;; shell when the Hurd console client doesn't start: with no eth0 and no SSH
;; there is less that can fail.

(use-modules (gnu) (gnu system hurd)
             (gnu bootloader)
             (gnu bootloader grub)
             (hurd-fb))

(use-service-modules networking)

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

    (packages %base-packages/hurd)

    (services
      (cons* (service mach-console-getty-service-type)
             ;; Fill a 1366x768 screen.
             (service hurd-console-size-service-type (list 170 48))
             ;; The Hurd's login doesn't read /etc/environment, where Guix
             ;; puts the locale, so set it for login shells here.
             (simple-service 'login-locale etc-profile-d-service-type
                             (list (plain-file "locale.sh" "\
export LANG=\"${LANG:-en_GB.utf8}\"\n")))
             (service static-networking-service-type
                      (list %loopback-static-networking))
             %base-services/hurd)))
  ;; This kernel stops drawing on the screen while the Hurd console runs.
  #:gnumach gnumach/fb-upstream)
