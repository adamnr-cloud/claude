#!/bin/bash
# watch.sh ISO KERNEL PREFIX PORT: 5 screenshots with the kernel's state at each
mkfifo $3.mon; qemu-system-x86_64 -cpu max -m 2048 -cdrom $1 -vga none -device bochs-display,xres=1280,yres=800 -display none -monitor stdio -serial null -gdb tcp::$4 < $3.mon >/dev/null 2>&1 & 
exec 3> $3.mon; sleep 22
for n in 1 2 3 4 5; do sleep 7; echo "screendump $3$n.ppm" >&3; sleep 1; timeout 6 gdb -batch -ex "target remote :$4" -ex 'printf "mode %d pollc %d\n",kb_mode,kd_pollc' -ex 'p fb_visible' $2 2>&1 | grep -E 'mode|^\$' | tr '\n' ' '; echo; done
echo quit >&3; exec 3>&-; wait; rm $3.mon
python3 -I -c "
import sys
from PIL import Image
o=Image.new('RGB',(2200,800),(255,0,255))
for n in range(5): o.paste(Image.open(f'{sys.argv[1]}{n+1}.ppm').crop((0,0,435,800)),(440*n,0))
o.save(sys.argv[1]+'.png')" $3; rm $3?.ppm
