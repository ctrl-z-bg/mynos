# Wine 11.0 for MyNOS

Wine runs Windows programs by turning their calls into the host's
(doc/decisions/wine.md). On MyNOS x86-64 it runs 64-bit Windows programs:
console ones (`wine cmd /c echo hello`), and windowed ones through Wine's
X11 driver on Xmynos, each Windows window a MyNOS window (`notepad`, typed
into: mynos-m3mx.23), with sound on soundd (since 11.0nb2); and 32-bit
ones too, through Wine's WoW64 (since 11.0nb3, mynos-m3mx.31); OpenGL and
Direct3D through the mesa package (since 11.0nb4, mynos-rawl.17). Not yet:
MIDI, Vulkan, display mode changes.

**Wine's package is pkgsrc's** (mynos-m3mx.8): MyNOS's own package in
pkgsrc's tree, `ports/pkgsrc/pkgs/emulators/wine-mynos`, the same Wine,
patch and files, with pkgsrc's X libraries and FreeType as its
dependencies (doc/decisions/wine.md, "From pkgsrc"). That package also has
the X extensions Xmynos answers (RandR, XInput 2, Xcursor, XFIXES:
mynos-m3mx.25, "X's extensions" there); this folder's build has none.
This folder stays as
the first build's record, and the way to try a change to Wine quickly.

## Building

    tools/build-x86_64.sh          # MyNOS for x86-64 first (its loader's libc)
    ports/wine/build.sh            # about 10 minutes on 12 processors

`build.sh` fetches Wine 11.0 and llvm-mingw 20261215 (hashes fixed in it)
and builds in the mynos-dosbox container:

- Wine's own tools for the build host (widl, winebuild, winegcc...);
- the Unix half (`wine`, `wineserver`, `ntdll.so` and the other `.so`
  files) with musl's gcc: dynamic programs and libraries started by
  ld-mynos with MyNOS's libc (doc/decisions/loader.md);
- the Windows half (757 PE DLLs and programs) with llvm-mingw.

Its display driver is X11's (`winex11.drv`), built against X's client
libraries of `ports/xlibs` (libX11, libXext, libXrender: `build.sh`
builds them first if they are not); FreeType comes from MyNOS's pkgsrc
packages (pkgsrc-2.1: freetype2, brotli, bzip2, png, zlib, fetched with
their hashes and unpacked in `build/wine-x86_64/ft` for the headers and the
link). Without fontconfig Wine used only its own fonts (the pkgsrc package reads
/share/fonts too, below). The X extensions Wine
loads when they are there (Xrandr, XInput, Xcursor, Xfixes, Xcomposite,
Xinerama, Xxf86vm) are not: no changes of the screen's mode, the cursor
X's. The Unix libraries find X's and FreeType's through their RPATH
(/usr/local/pkg/xlibs/lib, /usr/local/lib): MyNOS's loader takes no
LD_LIBRARY_PATH. No sound. The patch
(`patches/wine-mynos.patch`) only changes `configure`: for the host
`x86_64-mynos-linux-musl` there is no preloader (a static program of raw
Linux calls) and the programs are position-independent.

What the package takes is in `build/wine-x86_64/stage`: 203 MB (187 MB of
PE files), 65 MB compressed.

## Where the prefix goes: an ext2 disk

Wine keeps a Windows machine's files in its prefix, `~/.wine`
(`/home/user/.wine`): `C:` and the registry, about 350 MB once `wineboot`
has made it. It makes symbolic links there (`dosdevices/c:`, `z:`), so the
prefix must be on a file system that has them:

- **ext2: the one to use.** A MyNOS whose disk is ext2 (a stick made with
  `EXT2=1 tools/make-usb-pc.sh`, doc/decisions/ext2-system-disk.md) has
  `/home` on it, and Wine's default prefix works as it is. Another ext2
  disk does as well: `export WINEPREFIX=/mnt/usb0/wine`.
- **FAT** (MyNOS's default disk) has no symbolic links: Wine cannot make
  its prefix there.
- **/tmp** (tmpfs) has them, but keeps the prefix in memory (about 360 MB)
  and loses it at every start: for a try only, in a folder of one's own
  (Wine makes a prefix only in a folder its user owns, and /tmp is the
  system's): `mkdir /tmp/w; export WINEPREFIX=/tmp/w/wine`.

## Trying it

Published from pkgsrc (2026-12-31, x86-64, MyNOS 2.1): `pkg install wine`
brings it with its X libraries and the X server, the package xserver (since
11.0nb1, `ports/pkgsrc/needs`). Then, in the graphical session, `Xmynos :0 &`,
`export DISPLAY=:0`, and `wine notepad`, the prefix on an ext2 disk as
above. Without X (no server, or no DISPLAY) a window cannot open, and Wine
says so: `No X server: start one (Xmynos :0 &), then export DISPLAY=:0
(package xserver)` (unless WINEDEBUG hides its errors). Console programs
(`wine cmd`) run without X.

Fonts: Windows programs find MyNOS's own, `/share/fonts` (Liberation,
DejaVu), besides Wine's; Liberation Sans, Serif and Mono stand for Arial,
Times New Roman and Courier New (the same widths). No fontconfig.

Sound (since 11.0nb2, mynos-m3mx.35): Wine's audio driver is MyNOS's own,
`winesoundd.drv` (`ports/pkgsrc/pkgs/emulators/wine-mynos/files`): each
Windows stream a stream of soundd's through a ring shared with it, as
SDL's and QEMU's sound; waveOut, DirectSound and WASAPI play, through one
device, "MyNOS sound"; waveIn and WASAPI record from the microphone,
"MyNOS microphone" (one program records at a time, as soundd allows).
Any rate from 8000 to 96000 Hz (soundd converts it), 8 to 32-bit and float
samples, up to eight channels mixed down to two; a program's volumes
apply. No MIDI devices (no synthesizer). No X needed for it.

32-bit programs (since 11.0nb3, mynos-m3mx.31): Wine's WoW64, one 64-bit
Unix half for both, the 32-bit Windows DLLs in `lib/wine/i386-windows`
(`C:\windows\syswow64`). The 32-bit code runs in the processor's
compatibility mode in the same process, its code segment and each
thread's TEB segment (`%fs`) in the process's LDT, as Wine does on macOS
(the kernel's `modify_ldt`, x86-64 only). Seen working: the 32-bit
notepad, typed into; Cave Story (freeware, 2004: DirectDraw drawn without
OpenGL, its DirectSound music, keys held). A program that asks for
another display mode is refused (Xmynos has one) and stays at its own
size in a corner.

OpenGL and Direct3D (since 11.0nb4, mynos-rawl.17): Wine's GLX path on
the mesa package's `libGL.so.1` (VirtualGL over Mesa), which Wine loads
after libX11; Direct3D 1 to 11 are Wine's wined3d over that OpenGL. The
graphics chip draws where mesa has one (a Pi 4, 400, 5 or 500, an Ivy
Bridge PC), the processor elsewhere. In QEMU (the processor, KVM):
`tests/gl.c`, a WGL triangle 54-59 frames a second, 64-bit and 32-bit,
and a Direct3D 9 triangle about 81, both read back. wined3d's command
thread (CSMT) is on, as Wine has it, from 11.0nb5: until then it was off,
since with it Direct3D drew 0-1 frames a second, which was libmynos's
getrusage walking all the page tables under the kernel's lock at each
sched_yield (mynos-5xe5); now about as many as without it.
`check-x11.sh GL=1` (or `GL=32`) runs it.

`ports/wine/check-x11.sh` boots MyNOS in QEMU with Wine,
the X server, X's libraries and FreeType on an ext2 disk of its own, starts
the graphical session, Xmynos, `wineboot` and `notepad` (the prefix in
`/home/user/.wine`), types into it, and keeps the screens
(`build/wine-x86_64/x11/shots`). With `PKGSRC=DIR` (a folder of pkgsrc's
archives: `wine-11.0nb1.tgz` and what it needs) Wine is installed by
`pkg install wine` from a repository on that disk instead, the X server
with it (its package); `tests/fonts.c` then lists the fonts a Windows
program finds; with `NODISPLAY=1` too, no graphical session: `wine cmd`
and `wine notepad` at the console, without X. `APP=PROGRAM` runs another
program in notepad's place (the 32-bit notepad: the script's comment),
`EXTRA=DIR` puts a program's files on the disk, in /home/user/extra;
`KEYS`, `CLICK="X Y"` and `HOLD="K ..."` (keys held 300 ms, for games)
drive it; `SOUND=wav:FILE` records the card. Cave Story was run so:

    APP="Z:\home\user\extra\Doukutsu.exe" EXTRA=DIR CLICK="320 240" \
    HOLD="z z right right right" SOUND=wav:card.wav PKGSRC=DIR \
    sh ports/wine/check-x11.sh

`ports/wine/check-sound.sh`
(`PKGSRC=DIR` the same way) installs Wine from such a repository and runs
`tests/sound.c` at the console, QEMU's sound card recorded into a WAV file
and a test microphone (`tests/sound/tonemic`) as a service: the devices
found; tones through waveOut, WASAPI, 5.1 and DirectSound, which
`tests/tones.py` finds in the card's recording, in order and without a
break; a recording through waveIn (`SOUNDCARD=sb16|virtio|hda`); with
`WOW64=1`, `tests/hello32.c` (a 32-bit program's TEB, threads,
exceptions) and 32-bit waveOut and DirectSound tones. By hand, on a MyNOS whose `/home` is ext2,
with the stage in /usr/local/pkg/wine, the packages xlibs and xserver, and
pkgsrc's freetype2:

    export WINESERVER=/usr/local/pkg/wine/bin/wineserver
    /usr/local/pkg/wine/lib/wine/x86_64-unix/wine --version     # wine-11.0

For windows, in the graphical session's terminal:

    /usr/local/pkg/xserver/bin/Xmynos :0 -ac &
    export DISPLAY=:0
    /usr/local/pkg/wine/lib/wine/x86_64-unix/wine wineboot     # the prefix: over two minutes
    /usr/local/pkg/wine/lib/wine/x86_64-unix/wine notepad

## Licence

Wine is LGPL 2.1 or later (`LICENSE`, `COPYING.LIB` in the package).
