# ScummVM

ScummVM 2026.4.0 on MyNOS: the point-and-click adventures of LucasArts,
Revolution, Sierra and others, in a window of the graphical session, with
their sound. ScummVM brings the engines, not the games: you need the
games' files. Three are free: Beneath a Steel Sky, Flight of the Amazon
Queen, Lure of the Temptress (www.scummvm.org/games).

From MyNOS 2.1 (index-2.1.json) the scummvm that pkg installs is pkgsrc's
(games/scummvm, built by ports/pkgsrc; Cesare's choice, 2026-12-28,
doc/decisions/pkgsrc.md): this port's package stays for the generations
before. Publishing it again for 2.1 takes `NATIVE_OVER=scummvm`
(tools/pkg-publish.sh refuses it otherwise).

## Use

1. Put each game's files in a folder of its own, for instance
   `/home/user/games/sky`.
2. In a Terminal of the graphical session:
   `scummvm --add --recursive --path=/home/user/games` finds them;
   `scummvm` opens the launcher, from which a game starts; `scummvm sky`
   starts one at once.

Its settings and saved games: `/home/user/.config/scummvm/scummvm.ini` and
`/home/user/.local/share/scummvm/saves`. The engines' own files (`lure.dat`,
`sky.cpt`, `queen.tbl`, `drascula.dat`) are in the package, in
`/usr/local/pkg/scummvm/data`, where the `scummvm` command tells it to look.

## Where it comes from

ScummVM (GPL 3 or later) with zlib, libogg and libvorbis, on SDL 2
(sdl2-compat 2.32.76 over SDL 3.4.22, both zlib licence) with MyNOS's
drivers: `ports/scummvm`, `ports/sdl2` and `ports/sdl3` in MyNOS's
sources; `SOURCES.txt` in this package lists where the sources are.
