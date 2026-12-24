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

## Check

    ports/sdl3/check.sh [ARCH]

MyNOS boots headless in QEMU on a disk of its own. In the graphical
session, `sdl3test` plays a tone and is typed at, clicked, scrolled, put
on the whole screen and back. Then SDL's `testsprite` runs. The screens,
the recorded sound and sdl3test's log go to `build/sdl3-ARCH/shots`.

In MyNOS itself, with the check programs copied to a folder: `./sdl3test
--tone` (T: a tone, F: the whole screen, Esc: the end), and SDL's
`testsprite`, `testdraw`, `testwm`, `testkeys`, `testmouse`. Start these from
their folder, where they find `icon.png`.
