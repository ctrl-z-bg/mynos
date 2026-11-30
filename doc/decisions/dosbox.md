# Decision: DOSBox on MyNOS

- **Issues:** mynos-qih6 (the epic), mynos-qih6.1-.6 (the plan's steps)
- **Date:** 2026-11-29
- **Status:** accepted by the owner (2026-11-29); work on the `dosbox`
  branch. How it reaches users (a port, as NetSurf, or a package) is
  decided once it runs.

## The question

The owner wants DOS programs on MyNOS. DOSEMU was weighed first and set
aside: it runs DOS code on the real processor (vm86 on a 32-bit kernel,
KVM on a 64-bit one), and wants of its host signals with `ucontext`
(DPMI's faults), `modify_ldt`, memory seen at several addresses (memfd,
`mremap`), `dlopen` plugins and a C++ DOS kernel (fdpp): none of which
MyNOS has, and it would run on x86 only. DOSBox emulates everything (the
processor, the BIOS, DOS, VGA, the Sound Blaster) in user space: what it
asks of its host is SDL.

## The choices

1. **DOSBox 0.74-3** (2019, GPL v2 or later), not DOSBox Staging or
   DOSBox-X: it uses SDL 1.2 and plain C++ (C++98), builds with
   autotools and no other library, and is small enough to try in 4 MB.
   Its dynamic core (`core_dynrec`) has back ends for x86, x86-64, 32-bit
   ARM and MIPS: on AArch64 (the Pis) only the interpreter (`core=normal`)
   runs; Staging's arm64 back end is the next step there if it is too
   slow (measured first).
2. **The real SDL 1.2.15** (LGPL 2.1), with MyNOS drivers, not an SDL of
   our own: SDL keeps what it does itself (surfaces, blits, format and
   palette conversion, the audio's mixing callback, pthreads, Unix
   timers), MyNOS gives it
   - **video** (`mynos`): a window of `displayd` (display/1, pixels
     shared, as NetSurf's surface), 32 bits a pixel; DOSBox's 8-bit
     modes go through SDL's shadow surface;
   - **events**: display/1's keys (UTF-8, VT100 sequences, their
     releases) turned into SDL keysyms with press and release; the mouse,
     its buttons; close;
   - **audio** (`mynos`): a thread that calls SDL's callback and writes
     the samples to a stream of `soundd` (sound/1: 22050 Hz, stereo,
     16-bit);
   - joystick, CD-ROM, shared objects: SDL's dummy drivers.
3. **A C++ toolchain for musl.** MyNOS's containers have musl's `gcc`
   only. `tools/containers/dosbox` builds GCC 14.2 for
   i686-, x86_64- and aarch64-linux-musl with musl-cross-make (musl 1.2.5,
   as MyNOS's), whose static `libstdc++` links with libmynos as C
   programs do (libmynos before the C library, at 0x40000000).
4. **A port, as NetSurf:** `ports/dosbox` holds the build script, the
   patches and MyNOS's SDL drivers; the sources (DOSBox, SDL,
   musl-cross-make's) are downloaded at build time, their versions and
   SHA-256 fixed; nothing enters `tools/build-all.sh`.
5. **The 32-bit limit.** A program takes 4 MB at most on the i386: if
   DOSBox does not fit, it is for the 64-bit MyNOS only (the owner,
   2026-11-29).

## What it will not do at first

- **Keys that send no text** (at first): display/1 reported a key by the
  text it types and its release, so Shift, Ctrl and Alt alone, and keys
  with no sequence, did not arrive. Fixed by step 6: a raw key event in
  display/1, for DOSBox and the emulators alike.
- **Full screen, OpenGL, overlays:** a window, software scaling.
- **CD audio, joysticks, serial and IPX networking.**

## Plan

| Step | What | Done when |
|---|---|---|
| 1 | The toolchain container: musl g++ for x86-64 first | a C++ hello world runs in MyNOS (x86-64, QEMU) |
| 2 | SDL 1.2.15 with the video and event drivers | an SDL test program draws in a window and logs keys |
| 3 | DOSBox built, its config and a C: drive in `/disk` | the DOS prompt in a window; `dir`; a `.COM` runs |
| 4 | The audio driver | the Sound Blaster plays |
| 5 | i386 (if it fits) and AArch64 (the interpreter; the Pi 400 measured) | the same on each |
| 6 | Raw keys in display/1 | Shift alone reaches a game |

## Where it stands (2026-11-29)

Steps 1 to 4 done on x86-64 (QEMU, KVM): the C++ toolchain, SDL's
drivers, DOSBox at its prompt with C: in `/disk/dos`, text and mode 13h,
the PC speaker heard through soundd. AArch64 builds and runs the same
under QEMU (the interpreter core); the Pi 400 is to be measured. The
i386 was out: DOSBox's static data is 48 MB, a 32-bit program had 4 MB.
Since 2026-11-30 it has no such limit (doc/decisions/program-memory.md):
DOSBox builds for the i386 (i686, its dynamic x86 core) and runs there,
Arcade Volleyball too (QEMU, 512 MB).
Step 6, raw keys: display/1's `raw_keys` and `scan` (consoled's
`CONSOLE_SCANCODES`), used by SDL's driver: F1-F12, Alt, Shift and Ctrl
alone reach DOSBox.

## Licences

DOSBox: GPL v2 or later; SDL 1.2: LGPL 2.1; both as MyNOS's GPL v2 or
later allows. The toolchain (GCC, binutils: GPL v3) stays in its
container, as NetSurf's; libstdc++ and libgcc carry GCC's runtime
library exception. No DOS programs or games are in the repository.
