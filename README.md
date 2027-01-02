# GNU/Hurd console on Libreboot (coreboot framebuffer)

64-bit Guix Hurd boots on a Libreboot ThinkPad, but the screen freezes on the
last thing GRUB drew (for Guix: loading `exec.static`, the last multiboot
module) and no console ever appears. The same system works in QEMU.

This repository holds the missing pieces: patches for gnumach (one set for the
version Guix packages, a smaller one for upstream) and the Hurd, and a Guix
module that builds them into a Hurd system.

## Why the screen stays blank

A Libreboot `corebootfb` ROM leaves the display in a linear framebuffer mode.
Nothing sits behind the EGA text buffer at `0xb8000`. QEMU's default VGA has
one, which is why QEMU works.

| Step | What happens today | Fixed by |
|---|---|---|
| gnumach multiboot header | x86_64 `boothdr.S` sets flags `0x3` and never requests video information. Upstream `7ea3a05d` only changed the i386 header. | gnumach 0003 |
| GRUB (coreboot platform, `GRUB_MACHINE_HAS_VGA_TEXT=1`) | With no video request, or with an EGA-text preference, GRUB runs `set_video_mode("text")` and reports an EGA text buffer at `0xb8000`. A `set gfxpayload=keep` placed before `multiboot` is overwritten by that preference (`grub-core/loader/multiboot.c`). | gnumach 0003 (`--enable-linear-fb`) |
| gnumach kernel console (`kd.c`) | Writes only to `0xb8000`, so every kernel message is lost. This is also why upstream kept the EGA-text preference. | upstream `b4fbcd6c` |
| multiboot struct | gnumach reads the RGB field layout at offset 110. GRUB writes it at 112, because its `multiboot_info` aligns the union. | gnumach 0001, hurd 0001 |
| console-client `fb` driver | Ignores the pitch (5504 bytes vs 1366×4 = 5464 on this panel, which shears every line), writes pixels as R,G,B bytes (swaps red and blue on XRGB8888), and has the same struct offset bug. | hurd 0001 |

The unpatched kernel is probably not stuck at `exec.static`. That's just the
last thing drawn before the kernel took over the screen and wrote to memory
nobody displays. With these patches you'll see what actually happens.

## Patches

`patches/gnumach-upstream` (against master at `3f859930`, 30 December 2026).
Upstream gnumach has its own framebuffer console on x86_64 since `b4fbcd6c`
(8 December 2026). It replaces the one this repository used to carry for the
version Guix packages, in `patches/gnumach`. What is still needed:

1. **multiboot: Fix offset of the framebuffer colour information.** Adds the
   two bytes of padding GRUB leaves before the colour-info union.
2. **multiboot2: Pass on the RGB field layout of the framebuffer.** gnumach
   drops the pixel format when GRUB loads it with `multiboot2`, so the console
   client cannot tell which bits are red, green and blue.
3. **x86_64: Request video information through multiboot1 too.** Without it,
   upstream's console only works when GRUB uses `multiboot2`, and the
   `grub.cfg` Guix generates only uses `multiboot`. The configure switch
   `--enable-linear-fb` asks GRUB for a linear framebuffer; EGA text stays the
   default.
4. **kd: Leave the framebuffer to the user-land console while it runs.** The
   kernel console and the Hurd console client draw on the same framebuffer,
   each over the other's text. The kernel now stops drawing while the client
   has the keyboard, and redraws its own text when the client exits, when the
   debugger starts and on halt. If the client is killed without closing the
   keyboard, the kernel console stays hidden until one of the last two.
   Tested in QEMU by switching the state from gdb, and used on an X230 with
   the client running.
5. **pmap: Map the framebuffer for user space with Write Combining.** Programs
   that draw on the screen through `/dev/mem`, X and the console client, had to
   write each pixel uncached; upstream only sped up the kernel's own console.

`patches/gnumach-smp` (on top of the ones above), only used by `gnumach/smp`,
see "Several CPUs". Both are from bug-hurd, 30 December 2026, sent by "Claude
Code" for Brent Baccala, and not merged yet; drop each one once it is:

1. **acpi_parse_apic: Map whole ACPI tables.** The kernel hangs or resets early
   in the boot if an ACPI table crosses a page boundary. Lines that were
   wrapped in the mail are joined again.
2. **smp: Keep the BSP's lapic enabled when starting other cpus.** For virtual
   machines: under KVM, the clock could stop while the other CPUs start.

A third patch from that series, `pit: Use mode 0 for delays`, is in upstream
master as `3f859930`.

`patches/hurd` (against upstream `92b00125`, 23 December 2026; Guix's own
version is from October 2025 and has no journal):

1. **console-client: Fix the framebuffer driver on real hardware.** Adds
   pitch, RGB field positions, 16/24/32 bpp, the correct offset, bounds
   checks, and compatibility with older kernels' `/dev/mbinfo`. Falls back to
   the usual pixel format when the kernel reports none; without that, an
   unpatched upstream gnumach booted with `multiboot2` gives an all-black
   console.
2. **console: Report `--width` with the width.** One-character fix in
   `fsysopts` output.
3. **console-client: Say why the framebuffer driver failed to start.** Every
   font problem used to be reported as "Function not implemented"; now the
   failing step and the real error are printed.
4. **console-client: Draw the GNU head and wide characters.** The logo in the
   welcome message showed as question-mark boxes, because only the VGA text
   driver added its glyphs to the font. Characters two cells wide (Chinese,
   Japanese, Korean) were scrambled.
5. **console: Give wide characters two cells without the C.UTF-8 locale.** Guix
   doesn't install that locale when it cross-compiles glibc, so the console
   took every character to be one cell wide and cut wide ones in half.
6. **rumpnet: Don't lose packets that arrive together.** On x86_64 the network
   driver server dropped every packet but the first when several arrived at
   once, so downloads crawled. Upstream Hurd still has this bug.
7. **rumpnet: Don't let a stuck interrupt line stop the system.** When a device
   without a driver holds the network card's shared interrupt line, the system
   hung as soon as rumpnet found the card. Now the line is checked at intervals
   and `irqhelp: irq N never goes quiet` is logged. No fix found upstream.

8. **Build with the older rumpkernel.** Leaves out the NVMe, Realtek and
   Atheros drivers, which Guix's rumpkernel lacks.
9. **libdiskfs: Don't hold a journal handle while waiting for a translator.**
   Upstream bug: with the root file system journaled, looking up a node such as
   `/dev/tty1` could hang the whole system for good. No fix or report found
   upstream.

## Journal for the root file system

The Hurd's ext2fs can use an ext3 journal since May 2026. Without one, cutting
the power can leave names in `/etc` pointing at the wrong files, so that
`passwd` holds `group`, and the next boot stops.

Create the journal from Linux, once, with the partition unmounted, after
installing a system built from this version (older ones ignore the journal):

    sudo e2fsck -f -p /dev/sda4
    sudo tune2fs -j /dev/sda4

The boot messages then include `ext2fs: journaling enabled`. To go back:
`sudo tune2fs -O ^has_journal /dev/sda4`, then `e2fsck -f`.

Guix never checks the Hurd's root file system at boot, as its `fstab` lacks the
field that asks for it. `hurd/fb` runs `e2fsck -p` on the root itself, which
also replays the journal. After a crash it repairs the disk and restarts the
machine once; if a manual repair is needed it says so and stops.

Only a Hurd with journal support writes to the journal. An older system booted
from the same disk ignores it, and a crash there does the old damage: that
happened in one of two test cuts.

The journal protects the file system's structure, not the contents of files
that were being written: those can come back as zeros unless they were synced.

Tested in QEMU by copying the disk at random moments while `/etc/passwd`,
`group` and `shadow` were being replaced: with the journal 34 of 34 copies were
repaired automatically with the three files intact, without it 0 of 5 were
repaired, and 4 had the files mixed up. QEMU keeps writes in order, which a real
SSD losing power may not.

## Using it on Guix

In the **Hurd** system configuration:

```scheme
(use-modules (gnu) (gnu system hurd) (hurd-fb))

(operating-system-with-fb-console
  (operating-system
    ;; ... your existing Hurd configuration, unchanged ...
    ))
```

`operating-system-with-fb-console` swaps in `gnumach/fb-upstream` (upstream
gnumach, patched, configured with `--enable-linear-fb`) and `hurd/fb`. It also points the console, getty
and login services at `hurd/fb`, because the console client binary comes from
the console service's own `hurd` field, not the OS `hurd` field.

`gnumach/fb-upstream` works with both `multiboot` and `multiboot2` menu
entries, so existing Guix ones need no change. It leaves out Guix's own two
gnumach patches: the `ACC_CALL_GATE` fix is already upstream, and the other
only adds a version suffix. The rest of the system still uses the older gnumach
headers, and that combination has not been booted. Keep the old menu entry.

If the Hurd console client doesn't start, Guix's login prompts are no use,
because they are shown through it. `mach-console-getty-service-type` adds a login on
the kernel's own console, which doesn't need the client;
`examples/hurd-config-debug.scm` uses it, without `eth0` or SSH. It evaluates,
but hasn't been booted yet.

Rebuild the Hurd system the way you normally do, adding `-L` for this
repository, e.g.

```sh
guix system -L ~/src/hurd-libreboot/guix build --target=x86_64-gnu hurd.scm
```

gnumach and hurd get built locally; nothing else changes.

To use another build of the Hurd package, wrap the finished configuration in
`operating-system-with-hurd`, from `guix/hurd-variant.scm`. It changes the
servers, the system profile and every service here together, so that the system
doesn't end up with two copies of the Hurd:

```scheme
(use-modules (hurd-variant))
(operating-system-with-hurd my-finished-os my-hurd-package)
```

### Several CPUs

Guix builds gnumach for one CPU, whatever the machine has: several need
`--enable-ncpus`, and `maxcpus=` is not a gnumach option. `gnumach/smp` is
`gnumach/fb-upstream` with `--enable-ncpus=8` and `patches/gnumach-smp`;
`examples/hurd-config-librewolf-smp.scm` uses it with the desktop and
LibreWolf.

**It is experimental.** With four emulated CPUs, a complete Debian GNU/Hurd
stalled shortly before or at its login prompt in 8 of 18 boots, with all CPUs
idle: 4 of 6 with plain upstream master, and 4 of 12 with the patches here.
Without SMP, the same upstream sources booted 8 times out of 8. So upstream
SMP has a bug that none of these patches fix. Keep the other kernel in the
GRUB menu, and keep backups: a stalled system can't shut down cleanly.

Programs don't use the other CPUs by themselves. gnumach keeps them in a
separate processor set, and everything runs on the first CPU unless it is
started, as root or through a setuid `smp`, with

```sh
smp /path/to/program
```

Its child processes stay on the other CPUs too. In QEMU, three jobs started
that way ran on CPUs 1 to 3 at the same time, but took as long in total as on
CPU 0, so measure before expecting a gain.

To try it without replacing the working kernel, build it and copy it to where
the "fb test kernel" entry of `examples/sys-config.scm` looks for it:

```sh
guix build -L ~/hurd-fb/guix --target=x86_64-pc-gnu -e '(@ (hurd-fb) gnumach/smp)'
sudo cp /gnu/store/...-gnumach-.../boot/gnumach.gz /hurd/boot/gnumach-fb
```

Then reconfigure the Linux system, and choose that entry in the GRUB menu.

Don't add `--enable-ncpus` to the gnumach Guix packages (February 2026): before
`838240bb` (November 2026), starting the other CPUs overwrote kernel memory.

**The dual-boot entry in the Linux system's GRUB menu must point at the new
kernel.** If that `menu-entry` hard-codes `/gnu/store/…-gnumach…` paths, it
still boots the old kernel. Either update the store paths after every Hurd
rebuild, or refer to the Hurd system profile on the Hurd partition:
`/var/guix/profiles/system/kernel/boot/gnumach`, and
`/var/guix/profiles/system/hurd/hurd/*.static` for the modules.

After booting you should see kernel messages starting with
`kd: framebuffer at 0x…, 1366x768x32, pitch 5504, rgb 16:8 8:8 0:8`, then
the Hurd boot, then the console client's login on the same screen.
(`gnumach/fb-upstream` does not print the `kd: framebuffer` line.) If boot
stops somewhere, the last lines on screen now say where. With `--enable-kdb`
(Guix's default) a panic drops into `db>`, which also works on this screen.

The console client uses an 80x25 area by default. That limit comes from the
`/dev/vcs` translator, not the driver. To fill a 1366x768 screen, add
`(service hurd-console-size-service-type (list 170 48))` (columns and rows) to the
services. On an installed system, this does the same from the next boot on:

```sh
settrans --passive --keep-active /dev/vcs /hurd/console --width=170 --height=48 --lines=96
```

The size stays set after the service is removed; use 80 and 25 to go back.
The driver's drawing is tested at 170x48 on a host, but neither way of
setting the size has been tried on Hurd yet.

## A GNOME desktop

**GNOME Shell doesn't run on the Hurd at the moment.** It needs Mutter, which
needs Wayland, libinput and logind, and gjs, which needs SpiderMonkey. On
24 December 2026 Debian's hurd-amd64 port, the most complete one, had none of
mutter, gjs and gnome-shell: `wayland` fails to build there (no
`SFD_CLOEXEC`), and `mozjs140` doesn't accept GNU as an operating system.

What runs here is the part of GNOME that only needs X11: Metacity, the window
manager GNOME had before the Shell (GNOME Flashback still uses it), GTK 3 and
GNOME Terminal. `hurd-topbar/` is a small program that stands in for the
Shell's look: the black top bar, a menu of applications under "Activities",
the clock, "Log Out" and the wallpaper. It has no overview, dock, search,
notifications or quick settings.

![The desktop on Guix GNU/Hurd](docs/12-guix-hurd-topbar.png)

- `xf86-video-hurdfb/` is an Xorg video driver for the framebuffer that the
  boot loader hands to GNU Mach. Xorg had none that works here: `fbdev` needs
  Linux and `vesa` needs a video BIOS.
- `guix/hurd-desktop.scm` has Xorg without what needs Linux or Mesa, a console
  service that hands the keyboard and mouse to X, and `start-desktop`.
- `guix/hurd-gnome.scm` has GTK 3, Metacity and GNOME Terminal in variants
  that cross-compile for the Hurd, and the session.
- `examples/hurd-config-desktop.scm` is `hurd-config-debug.scm` plus these.

Log in on the Hurd console and run

```sh
sudo start-desktop
```

X runs as root, because it maps the framebuffer; the session runs as you.
Leave with "Log Out" under the power symbol, or with Ctrl-Alt-Backspace; the
console comes back. Closing the terminal doesn't end the session. The first start after an update takes longer, because it prepares the fonts.
The logs are `/var/log/Xorg.0.log`, `/var/log/Xorg.0.stderr` and
`~/.start-desktop.log`. If GNOME Terminal can't start, xterm opens instead.

Window shadows are off, because they double the work for the X server. To have
them, run `sudo META_COMPOSITOR=xrender start-desktop`.

### Taking over the look of GNOME on Linux

The session starts out with GNOME's own defaults: the Adwaita theme, fonts,
cursors and wallpaper. To copy your own settings from GNOME on Linux, mount the
Hurd's partition there and run, as yourself:

```sh
bash examples/copy-gnome-settings.sh
```

It copies fonts, dark style, theme names, clock format, wallpaper, window
buttons and shortcuts, and GNOME Terminal's profiles, and nothing else. An
existing settings file on the Hurd is kept as `keyfile.old`. Themes, icons and
fonts that aren't GNOME's own must be installed on the Hurd as well, and GNOME
Shell extensions can't work. The wallpaper is cut to 1366x768.

The keyboard layout is the `#:keyboard-layout` in the configuration (`"gb"` in
the example).

Tested by building the example with `guix system init` into a disk with the
Hurd on its fourth partition, and booting it in QEMU, without KVM, on a
1366x768 framebuffer with no text mode: login, `sudo start-desktop` as an
ordinary user, typing with the UK layout, moving windows, the menus, "Log Out" or
Ctrl-Alt-Backspace, the return to the console, and `halt`. Built with Guix
`e2115d6` (24 December 2026).

It also runs on a ThinkPad X230 with Libreboot. Scrolling was slow there, so
since then the driver only writes pixels that changed (a sixth of the data for
scrolling text) and `gnumach-upstream` 0005 makes each write faster. The effect
on the ThinkPad hasn't been measured. Because unchanged pixels are left alone, a
kernel message drawn over the desktop stays until something changes there.

Known limits:

- LibreWolf 162 runs, but without a sandbox, sound or video calls, and it has
  only been tested in QEMU. It isn't in the default configuration, because it
  takes hours to build. See `docs/librewolf.md`.
- No 3D, no video modes other than the boot loader's, no sound.
- Settings changes are saved, but running programs don't notice them: GLib has
  no file monitor on the Hurd.
- No SVG icons, because librsvg needs Rust for the target.
- An ordinary user can't own the terminals they open, so GNOME Terminal is
  patched to do without, as xterm does. Other users of the machine can then
  access them.

## Wired networking

`guix/hurd-network.scm` sets up a wired Intel card by DHCP:

```scheme
(service hurd-network-service-type)
```

Guix's usual `/dev/eth0` uses netdde, whose Linux 2.6 drivers don't know the
ThinkPad X230's Intel 82579LM (`8086:1502`). This service uses the Hurd's
rumpnet instead: NetBSD's `wm` driver, which lists that card.

The usual DHCP clients don't support the Hurd, so `hurd-dhcp/hurd-dhcp.c` is a
small one. It gets an address, writes `/etc/resolv.conf`, starts pfinet and
renews the lease. It logs to `/var/log/hurd-dhcp.log`, and the driver logs to
`/var/log/messages`. Booting doesn't wait for it, and the cable can be
plugged in later.

The first version stopped the X230 from booting right after finding the card.
`examples/hurd-config-desktop.scm` therefore no longer starts it at boot
(`(auto-start? #f)`); run `sudo herd start networking`. A stuck shared interrupt
gives the same hang in QEMU, and patch 7 fixes that, but whether that is the
X230's problem is not confirmed.

For a static address, leave the service out and run as root:

```sh
settrans -c /dev/rumpnet /hurd/rumpnet
settrans -c /dev/wm0 /hurd/devnode -M /dev/rumpnet wm0
settrans -cfga /servers/socket/2 /hurd/pfinet -i /dev/wm0 \
  -a 192.168.1.50 -g 192.168.1.1 -m 255.255.255.0
```

Tested in QEMU with an Intel 82574L, which uses the same driver: booting with
the cable in, unplugged and with no card; plugging in later; renewing and
losing a lease; DNS; HTTPS through a proxy; 20 MB down and 4 MB up with
matching checksums; the desktop; and `halt`.

On the X230, the driver finds the 82579LM and its PHY. Not tested: whether it
carries traffic (QEMU can't emulate that card), and unplugging then
moving to a different network, which is only noticed when the lease is renewed.
There is no IPv6, no Wi-Fi, and only cards that `wm` supports work.

## What was verified, and what was not

This section is about the console; for the desktop, see above.

Verified here:

- x86_64 and i386 gnumach build with each patch, and each variant's multiboot
  header decodes as intended: flags `0x7`, preference `(1,80,25,0)` or
  `(0,0,0,32)`. Before the patches the x86_64 header read `0x3` with no video
  fields, the same as the installed binary.
- Boot through GRUB in QEMU (`tests/qemu-boot.sh`), screenshots in `docs/`:
  - `bochs-display` (framebuffer, no EGA text buffer): the unpatched kernel is
    blank, exactly your symptom (`docs/1-…`), and the patched kernel shows its
    console (`docs/2-…`).
  - Standard VGA: the patched kernel works in a VBE mode (`docs/3-…`), and
    the text-preference build still uses real text mode (`docs/4-…`).
- The GRUB offset was confirmed by reading `boot_info` from a running guest
  with gdb: the RGB layout sits at offset 112.
- The console-client driver was compiled with `-Wall -Wextra` against stub
  Hurd headers. A host harness (`tests/console-client-harness.c`) ran it on
  a simulated 1366x768 framebuffer with pitch 5504 and XRGB8888, reading
  `/dev/mbinfo` laid out as GRUB lays it out, from both old (118-byte) and new
  (120-byte) kernels (`docs/5-…`).
- All patches stack cleanly on top of Guix's own gnumach and hurd patches
  (except `gnumach-upstream`, which replaces Guix's).
- Upstream gnumach with `patches/gnumach-upstream` boots in QEMU with both
  `multiboot` and `multiboot2`, without a text buffer (`--enable-linear-fb`,
  `docs/6-…`) and on standard VGA (default build). gdb shows the right RGB
  layout in the `mbinfo` data in every framebuffer case. It also compiles with
  the MIG version Guix packages.
- With no RGB layout from the kernel, the harness shows the previous console
  client drawing black and the current one drawing the right colours.
- The Guix module loads against Guix `a1e5f12` (22 December 2026), and
  `examples/hurd-config-fb.scm` evaluates with either kernel.

- `gnumach/smp`, compiled outside Guix, with QEMU's software emulation and the
  X230's topology (2 cores, 4 threads): all CPUs start. With an ACPI table
  placed across a page boundary, the kernel hung in 5 boots out of 5 without
  patch 1 and in none out of 5 with it. gnumach's own tests pass with 4 CPUs.
- With Guix `37cd67e` (29 December 2026), `gnumach/fb-upstream`, `gnumach/smp`
  and `hurd/fb` build for x86_64, and both kernels boot in QEMU.

Not verified:

- **The KVM clock fix** (`gnumach-smp` 0002). The hang needs KVM, which wasn't
  available. Interrupts do stay disabled while the CPUs start, which the patch
  relies on.
- **SMP on the X230**, or with Guix's userland.
- **Real hardware.** Nothing here has run on the ThinkPad.
- **A full Hurd boot to login with the patched console client.** No Hurd
  userland was reachable from the build environment, so the patched driver
  only ran in the host harness.
- **GRUB's coreboot platform.** QEMU can't run coreboot here. The coreboot
  path (`cbfb` driver, `auto;text` mode string) was checked by reading GRUB
  2.12 sources; `bochs-display` stands in for the missing text buffer.
- **Building a whole system with Guix.** The configurations were evaluated. Only
  the kernels and the Hurd were built.
- **Speed.** The kernel console maps the framebuffer uncached. A full-screen
  scroll repaints about 2000 cells, which may be visibly slow on real hardware
  during boot. It only affects kernel messages, not the console client.

## Tests and tools

- `tests/qemu-boot.sh KERNEL OUT.png [SECONDS]` boots a kernel through GRUB
  with no EGA text buffer (or `VGA="-vga std"`) and saves a screenshot.
- `tests/console-client-harness.c` is the host test for `console-client/fb.c`
  (build instructions at the top of the file).
- `tests/multiboot-header.py KERNEL` decodes a kernel's multiboot header and
  video preference.
- `tests/upstream-review.sh [DIR]` clones gnumach, hurd and rumpkernel and
  lists upstream changes since the versions Guix packages, by area.
- `tests/hurd-dhcp-parser.sh` checks the DHCP client's packet parser on Linux,
  including two million damaged packets under AddressSanitizer.
- `tests/mkfont.py` regenerates `kd_fb_font.h` from `unifont.otf`.

## Upstream

**Don't send these patches to the GNU projects as they are.** They were written
with an AI, and GNU Mach's and the Hurd's maintainers said on bug-hurd on 27
December 2026 that GNU doesn't accept such code, for copyright reasons. A
description of the bug can still be reported. gnumach 0001 and hurd 0001, 0006
and 0009 fix real bugs whether or not the rest goes in.

Looked at on 28 December 2026 and left out:

- *Increase libpipe/pq performance*, a patch on bug-hurd that would speed up
  pipes and local sockets, which X uses. It wasn't accepted. As posted
  (second version) it returns old memory contents as data after some writes.
  With that corrected it passes a randomised test on Linux, where it isn't
  faster for writes of up to 200 bytes, but the system here doesn't boot with
  it: "error in signal delivery thread" without end. The same system without
  it boots.
- An Intel graphics driver for the Hurd (pull request 88 of the unofficial
  `hurdkit/hurd`): unreviewed, and only sets up the display, without
  acceleration.
