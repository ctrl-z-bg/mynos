# xlibs: X's client libraries for MyNOS

Shared libraries for MyNOS programs that draw through X (with the
`xserver` package's Xmynos): libX11, libxcb and its extension libraries,
libXau, libXext, libXrender, and cairo with pixman, libpng and zlib.
Only what plugins' windows need (Euterpe's claphost and lv2host,
guitarix's UIs); not a Linux's whole set.

They are installed in `/usr/local/pkg/xlibs/lib`. MyNOS's loader takes no
`LD_LIBRARY_PATH` (doc/decisions/loader.md): a program finds them by an
rpath, `-Wl,-rpath,/usr/local/pkg/xlibs/lib`. cairo has no FreeType nor
fontconfig: it draws text with its own font.

Building: `ports/xlibs/build.sh x86_64` (or `aarch64`), in the
mynos-dosbox container; `build/xlibs-ARCH/deps` then has the headers and
pkg-config files to build against. `ports/xlibs/test/xltest` is a small
program opening a window and drawing with cairo:

    pkg install xserver xlibs
    /usr/local/pkg/xserver/bin/Xmynos :1 &
    DISPLAY=:1 xltest
