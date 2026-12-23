#!/bin/bash
# gnumach-matrix.sh SRC OUTDIR CONFIG... : build gnumach configurations. Needs
# x86_64-gnu-mig and i686-gnu-mig in PATH, and a configure script in SRC.
S=$(realpath $1); O=$(realpath -m $2); shift 2; export O
one() { S=$1; T=$2; c=$3
 case $c in
  x64) h=x86_64-gnu;a="";; x64-kdb) h=x86_64-gnu;a="--enable-kdb";;
  x64-guix) h=x86_64-gnu;a="--enable-kdb --disable-net-group --disable-pcmcia-group --disable-wireless-group";;
  x64-smp) h=x86_64-gnu;a="--enable-ncpus=4 --enable-apic --enable-kdb --disable-linux-groups";;
  x64-immc) h=x86_64-gnu;a="--enable-immc";; x64-user32) h=x86_64-gnu;a="--enable-user32";;
  x64-xen) h=x86_64-gnu;a="--enable-platform=xen";;
  x64-lfb) h=x86_64-gnu;a="--enable-kdb --enable-linear-fb";;
  x64-immc23) h=x86_64-gnu;a="--enable-immc";F23=-std=gnu2x;;
  i386) h=i686-gnu;a="";; i386-kdb) h=i686-gnu;a="--enable-kdb";;
  i386-smp) h=i686-gnu;a="--enable-ncpus=4 --enable-apic --enable-kdb --disable-linux-groups";;
  i386-immc) h=i686-gnu;a="--enable-immc";; i386-xen) h=i686-gnu;a="--enable-platform=xen --enable-pae";;
 esac
 case $h in x86*) F=-m64;; *) F=-m32;; esac
 d=$O/$c; mkdir -p $d; cd $d
 [ -f Makefile ] || $S/configure --host=$h --prefix= $a CC="gcc $F $F23" MIG=$h-mig >c.log 2>&1 || { echo "$c CONFIGURE-FAIL: $(tail -1 c.log)"; exit; }
 if make gnumach >m.log 2>&1; then r=OK; else r="FAIL: $(grep -E 'error|undefined' m.log | head -2 | tr '\n' ' ')"; fi
 echo "$c $r warnings=$(grep -c 'warning:' m.log)"; }
export -f one
printf '%s\n' "$@" | xargs -P${JOBS:-4} -I{} bash -c "one $S . {}"
