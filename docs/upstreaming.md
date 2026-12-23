# Upstreaming review (23 December 2026)

Reviewed against gnumach `298e1a89` and Hurd `4a6d51b3`, both current master,
and Guix `5028042`. Nothing has been sent to either project.

## Can these be sent?

**Guix: no.** The "Coding Assistants (LLM) Policy" in `doc/contributing.texi`
says: "We do not accept contributions that were written by, or based on code
written by, a LLM coding assistant." All the patches here and `guix/hurd-fb.scm`
were. Retyping them would still be "based on" them.

**GNU Hurd and gnumach: ask first.** I found no written ban, but the maintainer,
Samuel Thibault, wrote on
[18 September 2026](https://lists.gnu.org/archive/html/bug-hurd/2026-09/msg00094.html):
"Vibe coding poses various problems: - authorship - reviewing capacity -
responsibility: who will maintain the produced code? We really don't have an
answer on either of them." In December a
[thread about posting LLM output](https://lists.gnu.org/archive/html/bug-hurd/2026-12/msg00178.html)
objected strongly to undisclosed use.

What can be offered now is bug reports: what goes wrong, how to reproduce it,
and which line is responsible, in your own words, saying an LLM helped find it.
Offer the patches only if someone says they want them.

## The split series

`patches/split` replaces the older sets for review. The Guix module still uses
the older ones, because those are what has run on the X230.

### `gnumach`: candidates

| Patch | Verdict |
|---|---|
| 1. Offset of the colour information | Real bug. GRUB writes it at 112, gnumach reads 110. Best single report. |
| 2. multiboot2: pass on the RGB layout | Correct; needs 1. |
| 3. Video request in the x86_64 multiboot1 header | Same EGA text preference as i386. Alone, it doesn't fix the X230. |

### `gnumach-local`: keep these private

| Patch | Why not upstream |
|---|---|
| 1. `--enable-linear-fb` | Avoidable: the multiboot2 header already asks for a framebuffer, and unpatched gnumach got one in QEMU with a `multiboot2` entry. Guix only generates `multiboot`. |
| 2–4. Stop the kernel drawing over the Hurd console | Contradicts the maintainer, who [rejected hiding kernel messages](https://lists.gnu.org/archive/html/bug-hurd/2026-11/msg00119.html) in November and prefers the kernel redrawing only its own text. |

The underlying bug in 2–4 is real and worth reporting: four lines sent to the
kernel console repaint about 45 old ones over the Hurd console
(`docs/9-…`, left without the patch, right with it). The patch has a gap, too.
Kernel output during start-up, after the client clears the screen but before it
takes the keyboard, still ends up on the screen.

### `hurd`: candidates

The old first patch did seven things at once. It is now patches 2 to 8.

| Patch | Verdict |
|---|---|
| 1. `--width` reports the height | Real bug, one character. |
| 2. Free the multiboot information | Real, small leak. |
| 3. Only use the driver for RGB framebuffers | Correct. 16-bit support was dropped: gnumach's own console has none. |
| 4. Remove the unused character matrix | Better than the old fix, which resized it. Nothing reads it, and scrolling overflowed the heap above 1920x1080. |
| 5. Pitch | Real bug: sheared lines when pitch and width differ. |
| 6. Pixel format | Real bug: red and blue swapped. Uses the 112 offset, so it goes with gnumach 1. |
| 7. Assume a format if none is reported | Compatibility with kernels without gnumach 2. Upstream may not want it. |
| 8. Short glyphs | Real bug: reads past the end of the glyph. |
| 9. Wide characters | Feature the VGA driver already has. |
| 10. GNU head | Same. |
| 11. Say why the font failed | Replaces "Function not implemented" with the real error. Does not cover failures to open or map `/dev/mem`. |

Not carried over: old Hurd patch 5, a table of wide characters inside the
console server. It treats a symptom. The cause is the missing C.UTF-8 locale:
removing the locale from a working test system cut wide characters in half, and
putting it back fixed them. In Guix, this in the Hurd config should replace the
patch (**not tested on Guix**):

```scheme
(locale-definitions
 (cons (locale-definition (name "C.UTF-8") (source "C") (charset "UTF-8"))
       %default-locale-definitions))
```

## Checks

| Check | Result |
|---|---|
| gnumach, each of the 7 commits, x86_64 and i386 | All build |
| gnumach candidates, 11 configurations (kdb, SMP, Xen, user32, immc, both architectures) | All build |
| `--enable-immc` on x86_64 | Fails with GCC 13 **without** our patches; builds with `-std=gnu2x` |
| Hurd console and client, each of the 11 commits, x86_64 | All build; no warnings in these files |
| Same, i686, whole series | Compiles, same warnings as unpatched; linked against stubs only |
| Hurd series on Guix's pin `6290b4c`, with Guix's three patches | Applies and builds (x86_64) |
| Driver test (`tests/fb-driver`), 15 cases with AddressSanitizer | Unpatched master passes 1, series passes 15 |
| Debian's 64-bit Hurd in QEMU, framebuffer | Before and after in `docs/8-…` |
| Same, standard VGA text mode | Still works |

Not checked: the split series on real hardware, any build with Guix itself, and
a boot of 32-bit Hurd. The Hurd was not built in full, only its console parts
and the libraries they need.
