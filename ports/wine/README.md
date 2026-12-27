# Wine 11.0 for MyNOS (phase 0)

Wine runs Windows programs by turning their calls into the host's. This is
phase 0 of doc/decisions/wine.md: Wine **builds** for MyNOS x86-64 and its
own programs **start**, but no Windows program runs yet. What stops it, and
what MyNOS must gain first, is in wine.md, "Phase 0 results".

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

No display driver (nulldrv), no sound, no X11, no FreeType. The patch
(`patches/wine-mynos.patch`) only changes `configure`: for the host
`x86_64-mynos-linux-musl` there is no preloader (a static program of raw
Linux calls) and the programs are position-independent.

What the package takes is in `build/wine-x86_64/stage`: 203 MB (187 MB of
PE files), 65 MB compressed.

## Trying it

Not published. On a MyNOS with the stage in /usr/local/pkg/wine:

    mkdir /tmp/w
    export WINEPREFIX=/tmp/w/wp
    export WINESERVER=/usr/local/pkg/wine/bin/wineserver
    /usr/local/pkg/wine/lib/wine/x86_64-unix/wine --version     # wine-11.0

The prefix goes in /tmp: Wine makes symbolic links in it (dosdevices),
which tmpfs has and fatfs does not. `wine wineboot` creates the prefix and
then stops (wine.md, "Phase 0 results").

## Licence

Wine is LGPL 2.1 or later (`LICENSE`, `COPYING.LIB` in the package).
