;;; Wired networking on GNU/Hurd with NetBSD's drivers (rumpnet) and DHCP.
;;;
;;; Guix's /dev/eth0 uses netdde, whose drivers come from Linux 2.6 and don't
;;; know newer cards such as the ThinkPad X230's Intel 82579LM (8086:1502).
;;; The Hurd's rumpnet has NetBSD's wm(4), which does.

(define-module (hurd-network)
  #:use-module (guix build-system gnu)
  #:use-module (guix gexp)
  #:use-module ((guix licenses) #:prefix license:)
  #:use-module (guix packages)
  #:use-module (guix records)
  #:use-module (guix utils)
  #:use-module (gnu packages hurd)
  #:use-module (gnu services)
  #:use-module (gnu services shepherd)
  #:use-module (hurd-fb)
  #:export (hurd-dhcp
            hurd-network-configuration
            hurd-network-configuration?
            hurd-network-service-type))

(define hurd-dhcp
  (package
    (name "hurd-dhcp")
    (version "0.1")
    (source (local-file "../hurd-dhcp" "hurd-dhcp-source" #:recursive? #t))
    (build-system gnu-build-system)
    (arguments
     (list
      #:tests? #f                       ;tests/hurd-dhcp-parser.sh
      #:phases
      #~(modify-phases %standard-phases
          (delete 'configure)
          (replace 'build
            (lambda _
              (invoke #$(cc-for-target) "-O2" "-Wall" "-o" "hurd-dhcp"
                      "hurd-dhcp.c" "-lmachuser")))
          (replace 'install
            (lambda _
              (install-file "hurd-dhcp" (string-append #$output "/sbin")))))))
    (supported-systems %hurd-systems)
    (home-page "https://www.gnu.org/software/hurd/")
    (synopsis "Small DHCP client for GNU/Hurd")
    (description
     "This DHCPv4 client gets an address by talking to the Hurd's network
device directly, then starts the TCP/IP server, pfinet, with that address.  It
keeps running to renew the lease.")
    (license license:gpl2+)))

(define-record-type* <hurd-network-configuration>
  hurd-network-configuration make-hurd-network-configuration
  hurd-network-configuration?
  (hurd      hurd-network-configuration-hurd    ;package
             (default hurd/fb))
  (client    hurd-network-configuration-client  ;package
             (default hurd-dhcp))
  ;; NetBSD's name for the card.  The Hurd version used here only has wm,
  ;; for Intel cards.
  (interface hurd-network-configuration-interface
             (default "wm0"))
  ;; Whether to start at boot.  If not, use 'herd start networking'.
  (auto-start? hurd-network-configuration-auto-start? ;Boolean
               (default #t)))

(define (hurd-network-activation config)
  ;; Guix only makes nodes for netdde.  These start their servers on demand.
  (let ((settrans (file-append (hurd-network-configuration-hurd config)
                               "/bin/settrans"))
        (interface (hurd-network-configuration-interface config)))
    #~(begin
        (system* #$settrans "--create" "--passive" "/dev/rumpnet"
                 "/hurd/rumpnet")
        (system* #$settrans "--create" "--passive"
                 #$(string-append "/dev/" interface)
                 "/hurd/devnode" "--master-device=/dev/rumpnet"
                 #$interface))))

(define (hurd-network-shepherd-service config)
  (let ((hurd (hurd-network-configuration-hurd config)))
    (list (shepherd-service
           (documentation "Get an address by DHCP and run the TCP/IP server.")
           (provision '(networking))
           (requirement '(user-processes))
           (auto-start? (hurd-network-configuration-auto-start? config))
           (start #~(make-forkexec-constructor
                     (list #$(file-append
                              (hurd-network-configuration-client config)
                              "/sbin/hurd-dhcp")
                           #$(string-append
                              "--interface=/dev/"
                              (hurd-network-configuration-interface config))
                           (string-append "--settrans="
                                          #$hurd "/bin/settrans")
                           (string-append "--pfinet=" #$hurd "/hurd/pfinet"))
                     #:log-file "/var/log/hurd-dhcp.log"))
           (stop #~(make-kill-destructor))))))

(define hurd-network-service-type
  (service-type
   (name 'hurd-network)
   (extensions
    (list (service-extension activation-service-type
                             hurd-network-activation)
          (service-extension shepherd-root-service-type
                             hurd-network-shepherd-service)))
   (default-value (hurd-network-configuration))
   (description "Configure a wired Intel network card by DHCP, using the
Hurd's rumpnet driver server.")))
