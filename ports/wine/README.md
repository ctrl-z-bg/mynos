# Wine 11.0 for MyNOS

Wine runs Windows programs by turning their calls into the host's
(doc/decisions/wine.md). On MyNOS x86-64 it runs 64-bit Windows programs:
console ones (`wine cmd /c echo hello`), and windowed ones through Wine's
X11 driver on Xmynos, each Windows window a MyNOS window (`notepad`, typed
into: mynos-m3mx.23). Not yet: 32-bit programs (mynos-m3mx.10), sound,
OpenGL and Direct3D.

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
link). Without fontconfig Wine uses its own fonts. The X extensions Wine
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

## Trying it

Not published. `ports/wine/check-x11.sh` boots MyNOS in QEMU with Wine,
the X server, X's libraries and FreeType on a disk of its own, starts the
graphical session, Xmynos, `wineboot` and `notepad`, types into it, and
keeps the screens (`build/wine-x86_64/x11/shots`). By hand, on a MyNOS with
the stage in /usr/local/pkg/wine, the packages xlibs and xserver, and
pkgsrc's freetype2:

    mkdir /tmp/w
    export WINEPREFIX=/tmp/w/wp
    export WINESERVER=/usr/local/pkg/wine/bin/wineserver
    /usr/local/pkg/wine/lib/wine/x86_64-unix/wine --version     # wine-11.0

The prefix goes in /tmp: Wine makes symbolic links in it (dosdevices),
which tmpfs has and fatfs does not. For windows, in the graphical
session's terminal:

    /usr/local/pkg/xserver/bin/Xmynos :0 -ac &
    export DISPLAY=:0
    /usr/local/pkg/wine/lib/wine/x86_64-unix/wine wineboot     # the prefix: over two minutes
    /usr/local/pkg/wine/lib/wine/x86_64-unix/wine notepad

## Licence

Wine is LGPL 2.1 or later (`LICENSE`, `COPYING.LIB` in the package).
