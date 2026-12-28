# SDL 3

SDL 3.4.22 for MyNOS, for programs written for SDL 3. It has a video
driver of MyNOS's own (each SDL window is a window of the graphical
session) and an audio driver (soundd, and the microphone). It is a static
library, linked into each program, as SDL 1.2 (`ports/sdl`) is for DOSBox
and ScummVM. Why it is built this way, and what it leaves out:
`doc/decisions/sdl3.md`.

## Build

    ports/sdl3/build.sh [x86_64|aarch64|i386]

It needs that architecture's MyNOS built first. It makes
`build/sdl3-ARCH/inst` (the library, its headers, CMake's and
pkg-config's files) and `build/sdl3-ARCH/stage` (the check programs).

## A port on it

A program's build takes the flags from `sdl3-flags`:

    CFLAGS="$(build/sdl3-x86_64/inst/bin/sdl3-flags --cflags)"
    LIBS="$(build/sdl3-x86_64/inst/bin/sdl3-flags --libs)"

`--libs` includes MyNOS's static link (libmynos, at 0x40000000). A CMake
build can use the cross compiler of the mynos-dosbox container and
`-DSDL3_DIR=build/sdl3-ARCH/inst/lib/cmake/SDL3`, with the same link flags.

Only SDL's software renderer is there: no OpenGL, no Vulkan, no GPU API.
Its frames reach the screen without a copy (displayd's buffers), and a game
asking for a mode smaller than the screen (640 x 480) is enlarged by the
display: `SDL_MYNOS_SMOOTH=1` for a smooth picture in place of crisp
pixels, `SDL_MYNOS_SCALE=integer` for whole multiples only. A program
stretching one texture to its window or the whole desktop (an emulator's
picture, ScummVM's) has it enlarged by the display too, a layer, in place
of SDL's software stretch (`SDL_MYNOS_NO_STRETCH=1`: never).

## Check

    ports/sdl3/check.sh [ARCH]

MyNOS boots headless in QEMU on a disk of its own. In the graphical
session, `sdl3test` plays a tone and is typed at, clicked, scrolled, put
on the whole screen and back, copies to the clipboard, moves its window,
goes to 640 x 480 on the whole screen; `sdl3test --surface` draws without
a renderer; `sdl3test --stretch` enlarges a 320 x 200 texture (in its
window, then on the whole screen: the display's layer, its log says). Then SDL's `testsprite` runs. `ports/sdl3/bench.sh` measures
the frames a second with and without displayd's buffers.

In the suite (lane f, x86-64, where SDL 3 is built: `tools/build-x86_64.sh`
then puts sdl3test in the tree, linked again when libmynos changes, and
builds SDL 3 again when its sources differ from the library's, a hash:
`ports/sdl3/sources.sh`):
`tests/sdl3/run.sh` runs `sdl3test --pattern`, a known pattern drawn on
the whole screen on the window's surface in pieces, each shown alone, the
last ones at the pixels' first address as an SDL 2 program through
sdl2-compat draws; the surface's pixels must stay where they were, and the
screen read back whole must be the pattern (`tests/sdl3/pattern.py`). The screens,
the recorded sound and sdl3test's log go to `build/sdl3-ARCH/shots`.

In MyNOS itself, with the check programs copied to a folder: `./sdl3test
--tone` (T: a tone, F: the whole screen, M: 640 x 480 on it, C: the
clipboard, P: the window moved, Esc: the end), and SDL's
`testsprite`, `testdraw`, `testwm`, `testkeys`, `testmouse`. Start these from
their folder, where they find `icon.png`.
