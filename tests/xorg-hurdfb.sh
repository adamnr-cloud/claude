#!/bin/bash
# Run a real Xorg with the hurdfb driver on a simulated framebuffer, on Linux.
#
# Usage: xorg-hurdfb.sh DRIVER.so OUT.png [COMMAND...]
#
# The framebuffer is a sparse file standing in for /dev/mem, and the multiboot
# information another file, laid out as GRUB does.  COMMAND runs as an X
# client; after WAIT seconds (default 4) the raw framebuffer memory, not X's
# idea of the screen, is saved as OUT.png.  WIDTH, HEIGHT, PITCH and BPP
# default to a ThinkPad X230 panel under Libreboot.  Run as root.  With QUIT=1,
# X is stopped before the picture is taken.
set -eu
drv=$(realpath "$1"); out=$(realpath "$2"); shift 2
export WIDTH=${WIDTH:-1366} HEIGHT=${HEIGHT:-768} BPP=${BPP:-32}
export PITCH=${PITCH:-5504} ADDR=${ADDR:-0xe0000000}
display=${DISPLAY_NUMBER:-77}
dir=$(mktemp -d)
trap 'kill ${client:-} ${xpid:-} 2>/dev/null || true; wait 2>/dev/null; rm -rf "$dir"' EXIT

mkdir -p "$dir/modules/drivers"
cp "$drv" "$dir/modules/drivers/hurdfb_drv.so"
python3 -I - "$dir" <<'P'
import os, struct, sys
d = sys.argv[1]
w, h, bpp, pitch, addr = (int(os.environ[k], 0)
                          for k in ("WIDTH", "HEIGHT", "BPP", "PITCH", "ADDR"))
rgb = (11, 5, 5, 6, 0, 5) if bpp == 16 else (16, 8, 8, 8, 0, 8)
b = bytearray(120)
struct.pack_into("<I", b, 0, 0x1000)
struct.pack_into("<QIIIBB", b, 88, addr, pitch, w, h, bpp, 1)
b[112:118] = bytes(rgb)
open(d + "/mbinfo", "wb").write(b)
with open(d + "/mem", "wb") as f:
    f.truncate(addr + pitch * h + 4096)
P
cat > "$dir/xorg.conf" <<C
Section "ServerLayout"
  Identifier "l"
  Screen "s"
  Option "AutoAddDevices" "false"
  Option "AutoAddGPU" "false"
EndSection
Section "Files"
  ModulePath "$dir/modules"
  ModulePath "/usr/lib/xorg/modules"
EndSection
Section "Device"
  Identifier "d"
  Driver "hurdfb"
  Option "MbInfo" "$dir/mbinfo"
  Option "Memory" "$dir/mem"
EndSection
Section "Screen"
  Identifier "s"
  Device "d"
EndSection
C
Xorg ":$display" -config "$dir/xorg.conf" -logfile "$dir/log" -noreset \
     -novtswitch -sharevts vt7 -nolisten tcp >"$dir/stderr" 2>&1 & xpid=$!
for _ in $(seq 50); do [ -S "/tmp/.X11-unix/X$display" ] && break; sleep .2; done
if ! kill -0 $xpid 2>/dev/null; then tail -40 "$dir/log"; cat "$dir/stderr"; exit 1; fi
if [ $# -gt 0 ]; then DISPLAY=":$display" "$@" & client=$!; fi
sleep "${WAIT:-4}"
grep -E "hurdfb|\(EE\)" "$dir/log" || true
[ -n "${QUIT:-}" ] && { kill $xpid; wait $xpid || true; }
python3 -I - "$dir/mem" "$out" <<'P'
import os, sys
from PIL import Image
w, h, bpp, pitch, addr = (int(os.environ[k], 0)
                          for k in ("WIDTH", "HEIGHT", "BPP", "PITCH", "ADDR"))
with open(sys.argv[1], "rb") as f:
    f.seek(addr); data = f.read(pitch * h)
mode = {16: "BGR;16", 24: "BGR", 32: "BGRX"}[bpp]
Image.frombytes("RGB", (w, h), data, "raw", mode, pitch).save(sys.argv[2])
P
