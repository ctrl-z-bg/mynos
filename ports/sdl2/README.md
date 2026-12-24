# SDL 2

SDL 2's interface for MyNOS: sdl2-compat 2.32.76, SDL 2 written over SDL 3,
on `ports/sdl3`. A program written for SDL 2 builds as it is and gets SDL 3's
MyNOS drivers: displayd windows with no copy per frame, modes enlarged by
the display, soundd, the clipboard. Why it is built this way:
`doc/decisions/sdl3.md`, "SDL 2".

sdl2-compat loads SDL 3 with `dlopen`. Here SDL 3 is linked into the program,
as every MyNOS program is static: the build makes a copy of `libSDL3.a`
whose names `SDL_x` are `SDL3R_x` (so they are not SDL 2's own), and a patch
(`patches/sdl2-compat-static-sdl3.patch`) has sdl2-compat take those in
place of `dlsym`'s.

## Build

    ports/sdl2/build.sh [x86_64|aarch64|i386]

It builds `ports/sdl3` first if its library is not there. It makes
`build/sdl2-ARCH/inst` (`libSDL2.a`, `libSDL3-for-sdl2.a`, `libSDL2_test.a`,
the headers in `include/SDL2`) and `build/sdl2-ARCH/stage` (the check
programs).

## A port on it

A program's build asks `sdl2-config`, pkg-config's `sdl2` or CMake's `SDL2`,
as on any system:

    SDL_CONFIG=build/sdl2-x86_64/inst/bin/sdl2-config
    PKG_CONFIG_LIBDIR=build/sdl2-x86_64/inst/lib/pkgconfig
    -DSDL2_DIR=build/sdl2-x86_64/inst/lib/cmake/SDL2

`--libs` (and the others) include SDL 3 and MyNOS's static link (libmynos, at
0x40000000). Compile with the cross compiler of the mynos-dosbox container.
A program is about 3 MB.

What SDL 3 lacks on MyNOS, SDL 2 lacks too: OpenGL (`SDL_GL_*`, the `opengl`
renderer), Vulkan, game controllers. The software renderer and window
surfaces are there.

## Check

    ports/sdl2/check.sh [ARCH]

As `ports/sdl3/check.sh`: MyNOS headless in QEMU on a disk of its own,
`sdl2test` with a tone (SDL 2's audio callback), typed at, clicked,
scrolled, the whole screen and back, the clipboard, its window moved, 640 x
480 on the whole screen; `sdl2test --surface`; then sdl2-compat's
`testsprite2`. Screens, sound and logs go to `build/sdl2-ARCH/shots`.

In MyNOS itself, with the check programs copied to a folder: `./sdl2test
--tone` (T, F, M, C, P, Esc as sdl3test), `testsprite2`, `testdraw2`,
`testwm2`, `checkkeys`, `testmouse`, `testscale`, `testrendertarget`,
`loopwave`. Start them from their folder, where they find `icon.bmp`,
`sample.bmp`, `sample.wav`.
