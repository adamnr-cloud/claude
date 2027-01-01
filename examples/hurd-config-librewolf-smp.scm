;; hurd-config-librewolf.scm on all CPUs of the machine.  The desktop and
;; LibreWolf are unchanged, only the kernel differs.  See "Several CPUs" in
;; the README first.  Keep the hurd-config-*.scm files in one directory.

(use-modules (gnu) (hurd-fb))

(define librewolf
  (load (string-append (dirname (current-filename))
                       "/hurd-config-librewolf.scm")))

(operating-system
  (inherit librewolf)
  (kernel gnumach/smp))
