;; hurd-config-desktop.scm plus LibreWolf, which takes hours to build the
;; first time.  See docs/librewolf.md.  Keep both files in one directory.

(use-modules (gnu) (hurd-librewolf))

(define desktop
  (load (string-append (dirname (current-filename))
                       "/hurd-config-desktop.scm")))

(operating-system
  (inherit desktop)
  (packages (cons librewolf/hurd (operating-system-packages desktop))))
