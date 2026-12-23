#!/bin/bash
# mkboot.sh KERNEL ISO multiboot|multiboot2 INITRD [kernel args]
K=$1 I=$2 MB=$3 R=$4; shift 4; M=${MB/multiboot/module}
d=$(mktemp -d -p .); mkdir -p $d/boot/grub
case $K in *.gz) gzip -dc $K > $d/boot/gnumach;; *) cp $K $d/boot/gnumach;; esac
cp $R $d/boot/initrd; cp ext2fs.static exec.static $d/boot/
cat > $d/boot/grub/grub.cfg <<C
set timeout=0
insmod all_video
menuentry x {
 $MB /boot/gnumach root=device:rd0 $*
 $M /boot/initrd initrd '\$(ramdisk-create)'
 $M /boot/ext2fs.static ext2fs --multiboot-command-line='\${kernel-command-line}' --host-priv-port='\${host-port}' --device-master-port='\${device-port}' --exec-server-task='\${exec-task}' -T typed '\${root}' '\$(task-create)' '\$(task-resume)'
 $M /boot/exec.static exec '\$(exec-task=task-create)'
}
C
strip -g $d/boot/gnumach 2>/dev/null
grub-mkrescue -o $I $d >/dev/null 2>&1; rm -r $d
