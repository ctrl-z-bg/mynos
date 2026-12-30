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

1. **X as the only view** (`Xmynos -rooted -fullscreen`, Cesare's word
   after trying it in a window, 2026-12-25). All of X is in one window of
   displayd's, and that window has the whole screen: no top bar, no
   desktop. So there is no MyNOS menu either: displayd's would offer
   MyNOS's programs, which MyNOX has not. X's own window manager works
   on that screen. `-fullscreen` is an option of ours in ports/xserver,
   off by default, so the other ways stay as they were: each X window a
   MyNOS window (MyNOS's, ssh -X), and `-rooted` in a window
   (`WINDOW=1 startx`).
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
   Xmynos `-rooted -fullscreen` at the screen's size, then `~/.xinitrc`,
   or twm, xclock and an xterm. It ends when twm ends (its menu's Exit),
   or the first xterm ends, or X ends; Ctrl-Alt-End ends displayd's
   session and so X. Then `displayctl stop` gives the console back.
   twm places new windows by itself (`RandomPlacement`, since 2026-12-30):
   as it comes it asks where, with a grid that follows the pointer.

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
  own programs, xrandr, a display manager. (Built and started on the i386
  and AArch64 too since 2026-12-30: mynos-7wqy.50.)

## Licences

xterm, twm, xclock, libXaw, libXpm, the fonts: MIT/X11 licences.
ncurses: MIT-like. Sources fetched by `ports/mynox-x/build.sh` with their
hashes; xterm's and ncurses's signatures were checked once, when the
hashes were written down.
