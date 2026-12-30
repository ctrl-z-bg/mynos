# Decision: SDL 3 on MyNOS

- **Issue:** mynos-ruu2
- **Date:** 2026-12-24
- **Status:** asked for by the owner (2026-12-24: "go for sdl 3", after Wine
  was set aside, wine.md); work on `next`, `ports/sdl3`.

## The question

MyNOS has SDL 1.2 (`ports/sdl`), for DOSBox and ScummVM. Most of the free
programs of the last ten years (games and their engines, emulators,
DOSBox Staging, today's ScummVM) are written for SDL 2 or SDL 3. SDL is
not one more program: every port written for it is then a build and
little else. What does SDL 3 need from MyNOS?

Almost nothing new. SDL needs a window with pixels, keys, the mouse and a
sound stream, and MyNOS has all of them already: display/1 and soundd, used
in C by SDL 1.2's drivers and QEMU's display and sound. No kernel change
and no new service.

## The choices

1. **SDL 3.4.22** (2026-12-01), the latest stable release, not the 3.5
   previews. Its hash is fixed in `build.sh`.
2. **Drivers of MyNOS's own**, about 900 lines:
   - `SDL_mynosvideo.c`: each SDL window is a displayd window.
   - `SDL_mynosaudio.c`: a soundd stream through its shared ring, plus the
     microphone.

   A small patch (`patches/`) puts them in SDL's build and its lists of
   drivers. SDL's dummy drivers stay as a fallback.
3. **The window's pixels are SDL's framebuffer.** At first the window's
   shared message, shown by `damage` (displayd copies what changed); since
   the same day displayd's own buffers, shown where they are, and layers
   for small modes ("All of display/1", below).
4. **Keys as scan codes** (display/1's `raw_keys`), mapped to SDL's
   scancodes. Text comes from the keymap, as SDL's text input. Key codes
   are a US keyboard's for now (see below).
5. **A wait in slices.** SDL's `WaitEvent` is display/1's `next_event`
   with a timeout of 10 ms (on one window), so that another thread's
   events are seen. An idle program costs about 100 requests a second, not
   one every millisecond.
6. **Static, like the other ports:** `libSDL3.a`, linked with libmynos at
   0x40000000. `sdl3-flags` gives a port its flags.
7. **Built with CMake** in the mynos-dosbox container (musl's GCC), CMake
   installed there at build time, as QEMU installs meson.

## Left out

- OpenGL, Vulkan and SDL's GPU API: MyNOS has none of them. The software
  renderer only.
- A cursor made from a picture: it is shown as displayd's arrow.
  displayd has four shapes (arrow, hand, I-beam, none), and SDL's system
  cursors map onto them.
- Relative mouse mode is the motion between two events. displayd has no
  grab, so the pointer still stops at the edge of the screen (a game
  played with the mouse may notice).
- The keyboard's layout as SDL's keymap: key codes are US ones; typed text
  follows the layout.
- Joysticks: SDL's Linux backend finds no `/dev/input` and reports none
  (mynos-e35k.8).
- Clipboard, message boxes of the system's own, drag and drop.

## Then

sdl2-compat, so that SDL 2 programs run. It normally loads SDL 3 with
`dlopen`, which MyNOS has (loader.md); a static build is tried first.
After that, the first programs built on it. (Done: "SDL 2", below.)

## The suite's check (2026-12-28, mynos-7wqy.46)

`sec_sdl3`, lane f, x86-64 where SDL 3 is built: `sdl3test --pattern` on the
whole screen, on the window's surface, 12 x 16 cells drawn half a row at a
time and shown alone, then 20 changed one by one at the pixels' first
address (an SDL 2 program through sdl2-compat keeps it). The screen read
back (screendump) must be the pattern, cell by cell, and the surface's
pixels must keep their address over the 63 shows. On the driver before
e64b9fac both fail (the pixels move at the second show; 20 cells of 192
old); on today's both pass.

## As checked (2026-12-24)

`ports/sdl3/check.sh` on the three architectures (x86-64 and i386 under KVM,
AArch64 emulated), each on a MyNOS built from `next` that day. On each:

- `sdl3test` reports `video mynos, audio mynos` and the software renderer.
- A click, the wheel both ways, "Hi!" typed (Shift, the scancodes, and the
  text "H", "i", "!"), the whole screen (1024x768) and back (480x300), and
  Esc to end it.
- The tone recorded from the emulated sound card: 1.00 s at 439 Hz (440
  asked for).
- SDL's `testsprite`: its sprites drawn in a MyNOS window.

`libSDL3.a` is 4.4 MB on x86-64, and a program linked with it about 2.8 MB.
No kernel, service or libmynos change was needed.

## All of display/1 (2026-12-24, the owner: "we certainly want #1, all the displayd capabilities available")

The driver now uses what displayd offers, the best first:

- **buffers and show** for every window: SDL draws in one of displayd's
  two buffers while the display reads the other, so no frame is copied.
  `show` answers once the other buffer is free again, so frames go at the
  display's pace (SDL's framebuffer vsync). After each `show` SDL's surface
  points at the other buffer. A program on SDL's renderer redraws whole
  frames (SDL says the back buffer is undefined after a present). A
  program drawing on the surface itself gets the rectangles it changed
  copied into the next buffer, so its picture stays whole.
- **Modes smaller than the screen, enlarged by the display.** SDL emulates
  the mode switch (`VIDEO_DEVICE_CAPS_MODE_SWITCHING_EMULATED`, as on
  Wayland): a game asking for 640 x 480 keeps a 640 x 480 window. Its
  frames are a double-buffered `layer` over the whole screen, enlarged with
  `layer_view`: the nearest pixel by default, smooth with
  `SDL_MYNOS_SMOOTH=1`, whole multiples only with `SDL_MYNOS_SCALE=integer`.
  The image keeps its proportions, black around it. The mouse is mapped
  back to the mode's pixels. The modes offered are displayd's `sizes` and
  the usual ones up to the screen's.
- **attach and damage** remain for a displayd without buffers
  (`SDL_MYNOS_NO_BUFFERS=1` forces them, to compare).
- Windows placed by the program (`move`). The clipboard is the clipboard
  service's text (clipboard/1 `get` and `set`).

Measured with `ports/sdl3/bench.sh`: sdl3test on the whole screen
(1024x768), 600 frames without waits or vsync, the two ways in turns, three
times each, in one boot of MyNOS x86-64 under KVM:

| | frames a second |
|---|---|
| buffers and show | 2390, 2410, 2335 |
| attach and damage | 2041, 2048, 1929 |

That is QEMU, where displayd composes every frame; what it shows is the
copy saved, about 18% here. On a Pi, where a buffer can be a plane of the
display controller, and at 1920x1080, it is to be measured (mynos-cf9q).

## A texture enlarged (2026-12-24, the owner: "I thought we had put into SDL all that displayd could do")

The video driver alone did not reach the commonest way of scaling: a
program on SDL's renderer (SDL 2's RenderCopy, SDL 3's RenderTexture)
stretching its picture, one texture, to the window or the whole desktop:
emulators, ScummVM, games with a logical size. SDL's software renderer
stretched it before the driver saw a pixel. ScummVM on SDL 2 showed it:
SDL 1.2's driver had its small modes enlarged by the display, SDL 2's
whole screen was stretched in software.

Now SDL's software renderer asks the driver first (a patch of 21 lines,
`patches/sdl3-mynos-render.patch`: `MYNOS_RenderBatch` before it runs a
batch of commands for the window, `MYNOS_RenderPresent` at a present). A
frame of one batch made of viewports, clip rectangles, colours, a clear,
then a single copy of a texture, opaque (no blending, or a format without
alpha), unmodulated, enlarged or shrunk, wholly inside the window and its
clip, is the driver's: the texture's rectangle converted into a
double-buffered layer of the window (`layer`, `layer_show`), placed where
the frame put it and enlarged by the display (`layer_view`: the nearest
pixel for a texture whose scale mode is nearest, else smooth). The first
such frame, and one whose place, size or clear changes, is also drawn by
the renderer, so that the window behind the layer has the clear around
the picture; the frames after it are only the conversion (640 x 480 for
ScummVM) and a `layer_show`, paced by the display. Any other frame drops
the layer after the window is shown again. A target texture's batches
are not looked at. Where displayd has no layers, software as before.
`SDL_MYNOS_NO_STRETCH=1` turns it off, to compare.

Checked on x86-64: `sdl3test --stretch` (320 x 200 enlarged to its window,
480 x 300, then to 1024 x 640 on the whole screen, black above and below;
the pointer's square where the pointer is) and ScummVM's Lure on the whole
screen (`frames as a layer, 640x480 enlarged to 1024x768 at 0,0
(nearest)`); the rest of both checks as before.

Not yet: SDL's YUV textures (video players) as a `video_layer`, which the
Pi 5's controller converts and scales. They live in SDL's renderer, not
in the video driver, so they need a renderer of MyNOS's own (mynos-cf9q's
follow-up).

OpenGL and Vulkan wait for the GPU's own service (mynos-rawl).

## SDL 2 (2026-12-24, mynos-cc9i)

`ports/sdl2`: sdl2-compat 2.32.76, SDL 2's interface over SDL 3, static as
the rest. sdl2-compat finds SDL 3 with `dlopen` and every function by
`dlsym`, into a table of pointers; the two libraries cannot simply be linked
together, since both define `SDL_Init`, `SDL_CreateWindow` and the rest.
So the build makes one object of `libSDL3.a` (`ld -r`), renames its names
`SDL_x` to `SDL3R_x`, makes local what SDL 3 keeps hidden, and archives it
again (`libSDL3-for-sdl2.a`); it then checks that no name is defined in
both. A patch of some 20 lines has sdl2-compat fill its table from `SDL3R_x`
when built with `SDL2COMPAT_STATIC_SDL3`: no `dlopen`, no lookup at start,
and the compiler checks each function's type against sdl2-compat's list.

Why not the dynamic way: it works (loader.md), but each SDL 2 program
would then be the only dynamic one among MyNOS's programs, with
`libSDL3.so` to ship beside it, for nothing a static program lacks.

`ports/sdl2/check.sh` on x86-64 under KVM (the owner's rule of the day:
tests on x86-64 only; i386 and AArch64 built):

- `sdl2test` reports SDL 2.32.76, `video mynos, audio mynos`, the software
  renderer, 8 modes up to 1024x768.
- A click, the wheel both ways, "Hi!" typed (keys and text), the whole
  screen (`SDL_WINDOW_FULLSCREEN_DESKTOP`, 1024x768) and back, the clipboard
  ("copied by sdl2test" read back), the window moved, 640x480 by
  `SDL_SetWindowDisplayMode` on the whole screen with a click in its middle
  at 320,240, Esc.
- The tone through SDL 2's audio callback, recorded from the sound card:
  1.00 s at 439 Hz.
- `sdl2test --surface` (`SDL_GetWindowSurface`) and sdl2-compat's
  `testsprite2` drawn in MyNOS windows.

`libSDL2.a` is 0.9 MB on x86-64; a program with SDL 2 and SDL 3 is about
3 MB. Nothing in MyNOS or SDL 3's drivers changed.

## X11 too, for MyNOX's X session (2026-12-30, mynos-7wqy.60)

Cesare: "prova a compilare sdl con X11". Under `startx` X has the whole
screen, and a window of displayd's own, as this driver makes, stayed behind
it: Doom was heard and not seen. pkgsrc's SDL3 (3.4.16nb1) has now both
drivers. In SDL's list **X11 comes first, MyNOS's next**: X11's opens the
server that `DISPLAY` names, and where there is none (MyNOS's desktop,
MyNOX's console, a `DISPLAY` left over) SDL goes on to ours, as before.
`SDL_VIDEO_DRIVER=mynos` asks for ours inside X. The sound is MyNOS's in
both. SDL2's programs take it through sdl2-compat; Doom, VICE, DOSBox-X and
ScummVM, already published, need not be built again: only `SDL3` changes.

- It costs eleven more packages to who installs an SDL program, X's client
  libraries: 3.7 MB of archives, used on MyNOS's desktop too only to find
  that there is no server.
- Frames go through MIT-SHM, which came with this (xserver.md): on a MyNOS
  before it, they go through the socket, 20 times slower.
- Inside X a window does not take the whole screen (Alt-Enter in Doom): SDL
  asks the window manager for it (`_NET_WM_STATE`), and twm knows nothing of
  that. `fullscreen PROGRAM`, from the console, is the way.
- `ports/sdl3`'s own static library, for MyNOS's packages, stays without X11.
