#!/bin/bash
# Test console-client/fb.c of a Hurd source tree on the host.
#
#   tests/fb-driver/run.sh HURD-SOURCE [FONT.bdf]
#
# Needs gcc with AddressSanitizer.  FONT defaults to a small one made by
# mkbdf.py from GNU Unifont (python3-pil and fonts-unifont).
here=$(cd "$(dirname "$0")" && pwd)
hurd=$(cd "$1" && pwd) || exit 2
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
mkdir -p "$out/inc/hurd" && ln -s "$hurd/libihash/ihash.h" "$out/inc/hurd/"
font=${2:-$out/font.bdf}
[ -f "$font" ] || python3 "$here/mkbdf.py" > "$font" || exit 2
cc="gcc -g -w -D_GNU_SOURCE -DEGRATUITOUS=EINVAL -DQUAERENDO_INVENIETIS -DDEFAULT_VGA_FONT_DIR=\"/\"
  -fsanitize=address -I$hurd/console-client -I$hurd -I$here/../console-client-stub -I$out/inc"
$cc -c "$here/fbtest.c" -o "$out/t.o" && $cc -c "$hurd/console-client/bdf.c" -o "$out/bdf.o" || exit 2
# Only the GNU head is needed from the VGA driver, not the hardware access.
$cc -c "$hurd/console-client/vga-dynafont.c" -o "$out/dynafont.o" || exit 2
gcc -fsanitize=address -z noexecstack -Wl,--unresolved-symbols=ignore-all -o "$out/t" "$out"/*.o || exit 2
# The test itself does not free everything.
export ASAN_OPTIONS=detect_leaks=0
fail=0
t () {
  r=$("$out/t" "$1" "$font" "$2" "$3" "$4" "$5" 2>&1); s=$?
  [ $s = 0 ] || fail=1
  printf '%-10s %4sx%-4s %2s bpp pitch %5s  %s\n' "$1" "$2" "$3" "$4" "$5" \
    "$(grep -E '^(PASS|FAIL)|ERROR: AddressSanitizer' <<<"$r" | sed 's/^==[0-9]*==//; s/ on address.*//' | head -3 | paste -sd';')"
}
t plain 1280 800 32 5120
t pitch 1366 768 32 5504
t oldkernel 1366 768 32 5504
t outofline 1366 768 32 5504
t plain24 1024 768 24 3072
t rgbx 1280 800 32 5120
t nolayout 1280 800 32 5120
t large 2560 1440 32 10240
t indexed 1024 768 8 1024
t noflag 1024 768 32 4096
t rgb16 1024 768 16 2048
t wide 1280 800 32 5120
t short 1280 800 32 5120
t head 1280 800 32 5120
t nofont 1280 800 32 5120
exit $fail
