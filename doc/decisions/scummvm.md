# Decision: ScummVM on MyNOS

- **Issues:** mynos-n34g (the epic), mynos-n34g.1-.6 (the plan's steps)
- **Date:** 2026-11-29
- **Status:** accepted by the owner once DOSBox's toolchain and SDL ran
  (2026-11-29: "if it looks feasible, go on"); work on the `scummvm`
  branch, made from `dosbox`. It runs on x86-64 (State, below). How it
  reaches users (a port, as NetSurf, or a package) is decided later.

## The question

ScummVM runs the adventure games of the 1980s and 1990s (LucasArts'
SCUMM, Sierra's, Revolution's and some hundred more engines) by
reimplementing their engines: it emulates no processor and no PC. What
it asks of its host is a surface of pixels, events, a sound callback,
threads, timers and files. Could MyNOS give it that, and at what cost,
now that DOSBox brings a C++ toolchain and SDL to MyNOS?

## What ScummVM asks, what MyNOS has

| ScummVM needs | MyNOS (2026-11-29) |
|---|---|
| C++11, a static libstdc++ | the musl g++ of `tools/containers/dosbox` (mynos-qih6.1) |
| SDL 1.2, 2 or 3 (2026.4.0's `configure` still takes 1.2.x) | SDL 1.2.15 with MyNOS's video, event and audio drivers (mynos-qih6.2, qih6.4) |
| the mouse | display/1's, absolute in the window |
| keys, with F5 (the game's menu) and Ctrl-F5 (ScummVM's) | display/1's keys are text and releases: no F1-F12, no modifiers alone, no Alt+key (consoled makes none); raw keys are mynos-qih6.6 |
| audio at any rate | soundd: 22050 Hz, 16-bit stereo; ScummVM takes the rate SDL obtains |
| threads, mutexes, timers | pthreads on `clone` and `futex`, the timer at 1000 Hz |
| files: stat, directories, mkdir, rename, `access` | all in libmynos; `access` added for this (2026-11-29) |
| plugins, network, OpenGL | none: a static build, no cloud, no libcurl, no OpenGL |

## The choices

1. **ScummVM 2026.4.0** (GPL v3 or later), the current release, its
   sources fetched at build time with their SHA-256 fixed, as NetSurf's
   and DOSBox's.
2. **On DOSBox's SDL 1.2**, not a backend of our own: ScummVM's SDL
   backend keeps what it does (scaling, the cursor, the overlay, palettes,
   the keymapper); MyNOS gives SDL its drivers once, for DOSBox and
   ScummVM alike. The drivers and SDL's build move to a `ports/sdl` the
   two share (agreed with the DOSBox work; done on 2026-11-30,
   mynos-n34g.2). If ScummVM drops SDL 1.2 (its default is SDL2, 1.2 is
   kept for a few ports), the way on is an SDL2 driver of the same kind
   (a window's framebuffer); a MyNOS backend inside ScummVM would mean
   writing its graphics manager again.
3. **The engines of the freeware games**, and SCUMM: `sky` (Beneath a
   Steel Sky), `queen` (Flight of the Amazon Queen), `lure` (Lure of the
   Temptress), `drascula`, `dreamweb`, `cge` and `cge2` (Soltys, Sfinx),
   `scumm` (for whoever has the games):
   `--disable-all-engines --enable-engine=... --disable-detection-full`.
   Their data files (`sky.cpt`, `queen.tbl`, `lure.dat`, `drascula.dat`)
   from ScummVM's `dists/engine-data`, in `/disk/scummvm/data`, the
   build's `DATA_PATH` (`--datadir`): no `--extrapath` to type.
4. **Libraries:** zlib (saved games, themes) and libvorbis with libogg
   (the freeware releases' OGG speech and music: Queen, BASS CD; the
   reference decoder rather than Tremor: both 64-bit machines have
   floating point); music by ScummVM's
   AdLib emulation. No FluidSynth, no MT-32 (ROMs that may not be given,
   and much processor), no FreeType or PNG at first: the built-in classic
   theme.
5. **64 bits first.** x86-64 first, then AArch64: with no processor to
   emulate, the Pi 400 should run it (to be measured). On the i386 the
   program's 4 MB would hold ScummVM's common code and little else.
   (2026-11-30: that limit is gone, mynos-dbrv.2, and ScummVM runs on
   the i386 too, 11.4 MB, mynos-5wib.)
6. **The keys:** display/1's raw keys (mynos-qih6.6, 2026-11-29) came
   before ScummVM ran: F5, Ctrl-F5 and the modifiers reach it through
   SDL's driver, ScummVM's defaults stand.
7. **Its own disk to try it** (`ports/scummvm/try.sh`, as NetSurf's):
   the games' data pass the 64 MB of `system/disk.img`. No games in the
   repository; a package of a freeware game's data only after its licence
   is read.

## What it will not do at first

The 3D engines (Grim Fandango, Myst III: OpenGL or TinyGL), MIDI
devices, CD audio, the cloud and the local web server, text to speech,
full screen.

## Plan

| Step | What | Done when |
|---|---|---|
| 0 | `access` in libmynos | the stdio test's checks pass (2026-11-29) |
| 1 | `ports/sdl`: SDL 1.2.15 and its MyNOS drivers shared with DOSBox | DOSBox, sdltest and ScummVM link with it (2026-11-30) |
| 2 | `ports/scummvm`: zlib, libvorbis, ScummVM built for x86-64 | the launcher in a window, a game added (2026-11-29) |
| 3 | A game through | BASS played, saved, loaded; music and speech (2026-11-29) |
| 4 | AArch64 | the same in QEMU (2026-11-29); on the owner's Pi 400 (2026-11-29) |
| 5 | The keys | ScummVM's defaults: F5, Ctrl-F5 (2026-11-29, on mynos-qih6.6's raw keys) |
| 6 | i386 | the same as x86-64, on the 32-bit MyNOS without the 4 MB limit (2026-11-30) |

## State (2026-11-29)

`ports/scummvm/build.sh` builds it in the mynos-dosbox image (SDL from
the DOSBox port's drivers, by their path; zlib 1.3.1, libogg 1.3.5,
libvorbis 1.3.7): a static 10.3 MB program, eight engines, at the first
try. `ports/scummvm/try.sh` makes a disk with it and three freeware
games (Lure of the Temptress, Beneath a Steel Sky's floppy version,
Flight of the Amazon Queen's), fetched from ScummVM's site with their
hashes fixed; `ports/scummvm/check.sh` drives it without a window:
`--add` finds the three, the launcher lists them, each game opens its
window, takes the mouse, plays its music (soundd records it), and
`scummvm.ini` and ScummVM's log are on `/disk` afterwards. Two gaps of
libmynos appeared on the way, both fixed on `v1.x` first: `access`
(ENOSYS) and `mkdir` of `/disk` (EBUSY instead of EEXIST: no settings
kept). The SDL mixer gets 22050 Hz, soundd's rate, instead of the
44100 it asks for: ScummVM resamples.

A game through, by hand on the headless machine (the QEMU monitor's
keys and pointer, screen dumps): Beneath a Steel Sky's F5 opens its
panel (display/1's raw keys), a game saved under a typed name, Foster
walked away, the game restored where it was saved;
`/disk/.local/share/scummvm/saves` holds SKY-VM.001 after the machine
is off. The CD version speaks: with music and effects at 0, its intro
is loud (RMS 4300-8400 in soundd's recording), with speech at 0 too,
silent. Typed at 50 ms a key, the save's name lost one key in two: the
engine's panel keeps one key per pass of its loop (`_keyPressed =
event.kbd`, engines/sky/control.cpp), not MyNOS's; at a person's pace,
none.

AArch64: `build.sh aarch64` builds it the same way (9.8 MB);
`check.sh aarch64` on QEMU's virt (emulated, every wait three times
longer, the relative pointer) gives the same screens as on x86-64: the
three games added, the launcher, each game in its window, the settings
and log on `/disk`. virt has no sound card: ScummVM says "Could not open
audio device" and plays muted. On the owner's Pi 400 (the same
program, on a card with the dosbox branch's AArch64 system: next and the
raw keys) ScummVM works; frames and underruns were not measured.

## On SDL 2 (2026-12-24, the owner's word)

ScummVM moved from `ports/sdl`'s SDL 1.2 to `ports/sdl2` (sdl2-compat over
SDL 3, doc/decisions/sdl3.md): the SDL2 driver choice 2 foresaw, written
once for every SDL program. ScummVM's configure takes it through
`sdl2-config` (`Backend... sdl (2.32.76)`); `--opengl-mode=none` keeps its
OpenGL graphics manager out (MyNOS has no OpenGL). DOSBox stays on SDL 1.2:
0.74-3 has no SDL 2 build, and the owner kept it rather than change DOSBox.

What changes: its frames go through SDL 3's driver, in displayd's two
buffers (no copy by displayd, paced by the display), with the clipboard,
windows placed and real full-screen modes. Its whole screen
(`SDL_WINDOW_FULLSCREEN_DESKTOP`: its picture, one texture, stretched by
SDL_RenderCopy) is enlarged by the display, a layer, as SDL 1.2's small
modes were: SDL 3's renderer gives such a frame to the driver
(doc/decisions/sdl3.md, "A texture enlarged"). The owner caught this when
it was not so, before the publish: "scaling is no longer HW? Why?". In a
window ScummVM keeps its own 2x scaler (640 x 400), as on SDL 1.2.

At 1x (mynos-ky7z, 2026-12-25) the display would enlarge its 320 x 200 in
a window too, but ScummVM draws its launcher and menus at its picture's
size: at 1x they take its small 320 x 200 look. The owner chose to keep
ScummVM's 2x. Its 2x scaler only doubles pixels, the same picture as the
display's nearest pixel, and full screen is enlarged by the display all
the same. A user who wants a larger window has displayd's zoom button.

`ports/scummvm/check.sh` on x86-64 under KVM: the three free games added,
listed in the launcher, Lure of the Temptress, Beneath a Steel Sky and
Flight of the Amazon Queen started and drawn, their sound
recorded from the emulated card; Lure on the whole screen by Alt+Enter, SDL's
log saying `frames as a layer, 640x480 enlarged to 1024x768 at 0,0
(nearest)`, and back in its window. i386 and AArch64 built. The program is
12.8 MB on x86-64.

## Licences

ScummVM: GPL v3 or later; SDL 1.2: LGPL 2.1; zlib's, libogg's and
libvorbis's (BSD) licences. Linked statically with libmynos (GPL v2 or later), the
program as a whole is under GPL v3, which libmynos's "or later" allows;
the toolchain (GCC, binutils) stays in its container. ScummVM's port
lives in `ports/scummvm` with its sources fetched, as NetSurf's. The freeware games' licences differ from game to
game: none is in the repository.
