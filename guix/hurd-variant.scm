;;; Use another build of the Hurd package in a whole system.
;;;
;;; The Hurd is not only the operating-system's "hurd" field: the system
;;; profile, where /hurd points, and several services name the package too.
;;; If they differ, the system has two copies of the Hurd side by side.

(define-module (hurd-variant)
  #:use-module (guix packages)
  #:use-module (gnu services)
  #:use-module (gnu services hurd)
  #:use-module (gnu system)
  #:use-module (hurd-desktop)
  #:use-module (hurd-fb)
  #:use-module (hurd-network)
  #:use-module (ice-9 match)
  #:export (operating-system-with-hurd))

(define (service-with-hurd svc hurd)
  "Return SVC, using HURD if it uses a Hurd package."
  (let* ((kind (service-kind svc))
         (old (service-value svc))
         (new (cond
               ((or (eq? kind mach-console-getty-service-type)
                    (eq? kind hurd-x11-console-service-type))
                hurd)
               ((eq? kind hurd-console-size-service-type)
                (match old
                  ((columns rows . _) (list columns rows hurd))))
               ((eq? kind hurd-network-service-type)
                (hurd-network-configuration (inherit old) (hurd hurd)))
               ((eq? kind hurd-console-service-type)
                (hurd-console-configuration (inherit old) (hurd hurd)))
               ((eq? kind hurd-getty-service-type)
                (hurd-getty-configuration (inherit old) (hurd hurd)))
               ((eq? kind hurd-login-service-type)
                (hurd-login-configuration (inherit old) (hurd hurd)))
               (else old))))
    (if (eq? old new)
        svc
        (service kind new))))

(define (operating-system-with-hurd os new-hurd)
  "Return OS, a Hurd operating-system, with the package NEW-HURD in every place
that uses the Hurd.  Apply it last, to the finished configuration."
  (operating-system
    (inherit os)
    (hurd new-hurd)
    (packages (map (lambda (p)
                     (if (and (package? p) (string=? (package-name p) "hurd"))
                         new-hurd
                         p))
                   (operating-system-packages os)))
    (services (map (lambda (svc) (service-with-hurd svc new-hurd))
                   (operating-system-user-services os)))))
