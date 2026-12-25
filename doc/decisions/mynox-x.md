# MyNOX 2: X in MyNOX

Status: works on x86-64 (agent2, mynos-7wqy.5, 2026-12-25; lane c checks
startx, a command typed in xterm, and the way back), on Cesare's order
"/proc, git, X". Built on Alessandro's X server (ports/xserver,
doc/decisions/xserver.md); ports/xserver itself is not changed.

## What is wanted

From MyNOX's console, one command (`startx`) gives an X session: a window
manager, a terminal (xterm), a clock, X's bitmap fonts. When the session
ends, the text console comes back.

## The choices

1. **All of X in one window of displayd's** (`Xmynos -rooted`). MyNOX has
   displayd (its graphical session, its top bar), as MyNOS has. It does
   not have MyNOS's desktop programs: displayd's menu offers them, and
   in MyNOX nothing opens. X's own window manager works inside that one
   window. Each X window as a MyNOS window is ports/xserver's way for
   MyNOS: it needs no window manager of X's.
2. **twm** as the window manager: X.Org's own, small, with its manual
   menus and nothing it needs beyond libXt and libXmu. Its default
   `system.twmrc` is used: the left button on the background gives its
   menu, which has Exit.
3. **xterm** for the terminal, **xclock** to see the time: X.Org's and
   Thomas Dickey's, the usual ones.
4. **Static, as ports/xserver links xeyes.** Each program is linked with
   ports/xserver's libraries (libX11, libXt, libXmu...), plus libXpm,
   libXaw and ncurses (xterm's tgetent: its terminfo entries are compiled
   in, so no terminfo files are needed). The shared libraries of
   ports/xlibs (mynos-1vvg.4) come later, on a branch of their own.
5. **The fonts:** font-misc-misc's Unicode and Latin-1 bitmap fonts
   (6x13, 9x15, 10x20...), with font-alias's names (`fixed`, `6x13`),
   made into PCF on the PC. The Chinese, Japanese and Korean ones are
   left out (large). No FreeType: xterm and xclock without Xft.
6. **Where it lives:** MyNOX's RAM disk, `/usr/bin` (Xmynos, twm, xterm,
   xclock, xeyes, startx, displayctl), `/usr/share/X11` (keymaps,
   app-defaults, twm's file, Xlib's locale files),
   `/usr/share/fonts/X11/misc`. Xmynos is told where with
   `-xkbdir` and `-fp`. Its own build prefix (`/usr/local/pkg/xserver`)
   is MyNOS's package path, which in MyNOX is the disk's.
7. **The session:** `displayctl start` turns displayd's graphical session
   on (display/1's request 7, as `gui` does in MyNOS). Then `startx` runs
   Xmynos `-rooted` at 1016x696 (`GEOMETRY`), then `~/.xinitrc`, or twm,
   xclock and an xterm. When the xterm (or the `.xinitrc`) ends, X is
   stopped and `displayctl stop` gives the console back.

## What it costs, what is missing

- **Size:** MyNOX's RAM disk goes from 28.2 to 42.7 MB. The five programs
  are static, about 2 to 3 MB each, and the fonts are about 1 MB.
- **The pointer in tests:** QEMU's monitor does not move it while vmmouse
  is the active mouse (`mouse_move`), so lane c starts its MyNOX without
  it (`-machine vmport=off`), with the PS/2 mouse alone. It moves the
  pointer off the xterm: what it types then is lost, as twm's focus
  follows the pointer. Back on the xterm, what it types arrives. The
  first xterm is under the pointer's first place anyway. `run-mynox.sh`
  keeps vmmouse, the absolute pointer of a person's QEMU window: for
  Cesare to try.
- **Not there:** FreeType and fontconfig (xterm without Xft), xinit's
  own programs, xrandr, a display manager; only the x86-64 is built.

## Licences

xterm, twm, xclock, libXaw, libXpm, the fonts: MIT/X11 licences.
ncurses: MIT-like. Sources fetched by `ports/mynox-x/build.sh` with their
hashes; xterm's and ncurses's signatures were checked once, when the
hashes were written down.
