# LibreWolf on 64-bit Guix GNU/Hurd

LibreWolf 162.0.1-1, from Guix's own source, cross-compiled from Linux.
Tested on 28 December 2026 in QEMU (software emulation, 3 GB of RAM), not on
the X230.  Emulation makes everything very slow (minutes for a page), so this
says nothing about the speed on real hardware.

## What was tested

| | Result |
|---|---|
| Window on the Metacity desktop | Works (`13-librewolf-page.png`) |
| Tabs in separate processes | Works |
| CSS grid, gradients, shadows, canvas, SVG | Works |
| JavaScript, with its JIT compiler | Works |
| WebAssembly, including memory | Works |
| Page and `fetch` over HTTP | Works (`14-librewolf-network.png`) |
| A real site, nodejs.org, over HTTPS | Works (`15-librewolf-website.png`) |
| Certificates that aren't trusted | Refused, as they should be |
| Keyboard, mouse, address bar | Works |
| `--headless --screenshot` | Works |

The real site, the refused certificates, the keyboard and the mouse were tested
with the Guix package itself, run as an ordinary user.  The other rows are from
the same patched source, built by hand.

The test machine's network replaces web sites' certificates with its own, so
LibreWolf had to be told to trust that one.  Its built-in list of authorities
loads, and NSS accepts nodejs.org's real certificate with it, but the browser
hasn't yet been seen to accept a site by that list alone.

Not tested: video, extensions, printing, downloads, long sessions, several
busy tabs.

## What is missing

- **No sandbox.** On Linux, web pages run in processes that can't touch your
  files. Firefox has no sandbox for the Hurd, so a page that exploits a bug
  in the browser gets everything your user can reach. Don't run it as root,
  and don't use it for banking or untrusted sites.
- No sound: ALSA doesn't build for the Hurd, and there is no audio driver.
- No WebRTC, so no video calls.
- No graphics acceleration. Everything is drawn by the processor.
- Not Mozilla's memory allocator, which makes some bugs harder to exploit.
- No translations, crash reporter or speech synthesis.

The Hurd limits each process's address space to the size of the machine's
memory, so pages that need a lot of memory fail sooner than on Linux.

## Install

`examples/hurd-config-librewolf.scm` is the desktop configuration plus
LibreWolf. The first build compiles all of LibreWolf, which took 72 minutes on
a 4-core cloud machine with 15 GB of memory; expect hours on an X230. Have
about 20 GB free in `/tmp` and `/gnu/store`, and preferably 8 GB of memory
(both are estimates). It adds about 360 MB to the Hurd.

Build it first, on its own, with a root so that `guix gc` keeps it:

    sudo guix build -L "$PWD/guix" --target=x86_64-pc-gnu \
      -e '(@ (hurd-librewolf) librewolf/hurd)' -r /root/librewolf-hurd

The `sudo` makes this use the same Guix as the installation below, so that
nothing is built twice. If memory runs out, add `--cores=2`. Then install as usual, naming the
configuration:

    sudo HURD_CONFIG=$PWD/examples/hurd-config-librewolf.scm \
      bash examples/build-hurd64.sh

On the Hurd, start the desktop and run `librewolf` in the terminal.

## How it works

`guix/hurd-librewolf.scm` has:

- `hurd-clang`: Guix's Clang, with the Hurd's C library and GCC's C++ library.
- `rust-with-hurd-std`: Guix's Rust, plus Rust's standard library built for
  `x86_64-unknown-hurd-gnu`.
- Hurd variants of NSS, libvpx and libwebp.
- `librewolf/hurd`.

`patches/librewolf/librewolf-162-hurd.patch` changes 39 files:

- The build system: accept GNU as a kernel (it had a fixed list), define
  `PATH_MAX` and similar limits the Hurd leaves out, turn off audio and VA-API,
  and use the settings for other Unix systems in ANGLE.
- Finding the browser's own executable: ask the Hurd's proc server.
- Closing file descriptors in new processes: use `/dev/fd`.
- JavaScript: read registers from Mach's signal context, and reserve less
  address space for compiled code and WebAssembly memory.
- Assorted places that took "not Linux" to mean BSD, or `__MACH__` to mean
  macOS.

Updating LibreWolf in Guix will probably break this patch.
