# Ladybird on 64-bit Guix GNU/Hurd: feasibility

Tested on 25 December 2026 in QEMU (software emulation), not on the X230.

## Result

- Ladybird commit `0bb37f9c` (May 2024, the last of Sergey Bugaev's Hurd
  commits I found) cross-builds with Guix's `x86_64-pc-gnu` GCC 14.3
  toolchain. It needs one patch to run: `patches/ladybird/`.
- `js` runs, and `headless-browser` renders local pages to PNG using its
  SQLServer, RequestServer and WebContent processes. See
  `11-ladybird-engine-on-guix-hurd.png`; Acid1 and Acid2 also finish.
- Not built: the Qt window. Not tested: network access, ImageDecoder,
  WebWorker, audio, the X230.
- Current Ladybird (`cc0af621`, 25 December 2026) was not built. It still has
  Hurd code, but also needs Rust, Skia, ANGLE and Qt 6.10 or later.

## The patch

Just after a process starts, `kill (pid, 0)` on the Hurd fails with `EPERM`
for up to about 50 ms. Ladybird took any error to mean that the process had
died. Only `ESRCH` means that.

## Build

1. Host tools: configure `Meta/Lagom` with the host compiler and
   `-DBUILD_LAGOM=OFF -Dpackage=LagomTools`, then install.
2. Hurd build: configure `Meta/Lagom` with a toolchain file
   (`CMAKE_SYSTEM_NAME GNU`, compilers `x86_64-pc-gnu-gcc` and `-g++`),
   `-DLagomTools_DIR=<tools>/share/Lagom -DBUILD_LAGOM=ON
   -DENABLE_LAGOM_LADYBIRD=ON -DENABLE_QT=OFF -DBUILD_TESTING=OFF
   -DENABLE_ACCELERATED_GRAPHICS=OFF -DENABLE_LAGOM_CCACHE=OFF`.
   libxcrypt must be in the cross include and library paths.
3. Build `js headless-browser WebContent RequestServer ImageDecoder SQLServer`.

Keep the Unicode 15.1.0 data on: without it, CSS parsing aborts. Resources
(`Base/res`) must be at `/res`, with a CA bundle at `ladybird/cacert.pem`.
With `BUILD_TESTING=OFF`, `Tests/LibMarkdown/CMakeLists.txt` still downloads
the CommonMark specification; skip that include if the host is blocked.
