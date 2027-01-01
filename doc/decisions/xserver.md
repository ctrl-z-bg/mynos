# Decision: X11 programs on MyNOS's display, then Wayland's

- **Issues:** mynos-1vvg (the epic, a child for each phase), mynos-coe7 (CLAP plugins' windows, which waits)
- **Date:** 2026-12-25
- **Status:** accepted by the owner (2026-12-25); phases 0, 1 and 2 done; the bridge (the other way) done
  the same day (its results at the end). The other figures come from reading xorg-server 26.1.0's sources and MyNOS's.

## The question

The owner wants an X11/Wayland server that is a client of displayd, as a
package, so that X programs show their windows in MyNOS, and X through
ssh. The idea came from audio plugins, whose windows are X11's. Two uses:

1. **Programs of another machine:** `ssh -X host gimp` in MyNOS. The
   programs exist, on any Linux machine; nothing of theirs is ported.
2. **Programs compiled for MyNOS** against X's libraries: CLAP plugins
   first. A Linux program's or plugin's binary still does not run here.

## The roads

| | For | Against |
|---|---|---|
| **A. X.Org's server, a display part of ours** | everything a toolkit asks is there (RENDER, XKB, XInput 2, RANDR, SHAPE, SYNC); MIT; still maintained (26.1.0) | C, large; parses strangers' bytes, with security fixes several times a year to follow |
| B. A server of our own | small, OCaml, memory-safe | GTK and Qt use so much of X that it is years of details |
| C. A Wayland compositor of ours, with Xwayland in it | both protocols at once | needs descriptors passed between programs (`SCM_RIGHTS`), which MyNOS lacks, before the first window; two servers between a program and displayd; Wayland does nothing for `ssh -X` |

**Proposed: A now, Wayland after**, on the same windows and input code.

## Choices proposed

### 1. `ports/xserver`: xorg-server 26.1, one new directory

`hw/mynos` beside `hw/vfb` (the server without a screen, the starting
point), drawing in software (`fb`, pixman). Built without DRI, udev,
D-Bus and the like. It brings pixman, libXfont2, libxkbfile (so libX11,
libxcb, libXau), and `xkbcomp` with its keyboard data. A native package for
the three architectures, static as the services are. Its updates follow
X.Org's security releases.

### 2. Each X window a MyNOS window

As Xwayland does it: no root window on the screen; each top-level window
is redirected by the Composite extension to a pixmap of its own, whose
memory is the window's buffer shared with displayd, and what changed goes
as `damage`. Not `miext/rootless`, XQuartz's older way: it quarrels with
Composite, and X.Org has talked of folding it away.
A small window manager inside the package speaks for them (titles, sizes,
closing, focus: ICCCM and EWMH). `Xmynos -rooted` keeps the whole X screen
in one window, for old window managers and for tests.

### 3. What displayd lacks (display/1, for every program)

- **windows without a frame** that belong to another and do not take the
  focus: menus, tooltips, drop-downs. Without them no toolkit is usable.
- **where a window is**, told when it moves: X programs place their menus
  by the screen's coordinates.
- **a pointer's shape from pixels**; today four shapes.
- more than 32 windows: done at once, for every program (mynos-uh08).
- a window raised and focused at its program's request.

### 4. The keyboard, the clipboard

Scan codes (`raw_keys`) are X's keycodes less 8, the layout from MyNOS's
own keymap. X's CLIPBOARD is clipboard/1, text and PNG, both ways; the
selection by the mouse (PRIMARY) stays among X programs.

With `-rooted` too (2026-12-26, mynos-opkq, the owner: "make the clipboard
bridge work for rooted X too"): the X screen is one window of displayd's,
its windows are X's own window manager's (twm), so of wm.c only the
clipboard runs, a client of the server as before. "X has the keys" is then
that one window having displayd's focus: what MyNOS copied is X's when the
window gets the keys, and what an X program copies is clipboard/1's at once.
`ports/xserver/check.sh` (x86-64, KVM) checks the three ways: MyNOS copies
and X pastes, X copies and MyNOS pastes, MyNOS copies again while the
terminal has the keys and X pastes it once its window has them back. Its
test program, `tests/xcliptest.c`, copies and pastes on either side
without a mouse; it is built with the server, not packaged. MyNOX's
`startx` gets it too once MyNOX starts the clipboard service (`clipboard.byte`,
not in its init.rc).

### 5. X through ssh, both ways (nettools)

- **`ssh -X`:** `x11-req` with a made-up cookie; the "x11" channels the
  server opens go to the X server here, the cookie put right.
- **sshd:** a display for the session, `DISPLAY` and the cookie, an "x11"
  channel for each connection: a program of MyNOS's on the screen of who
  connected (below, The bridge).

### 6. Security

The server listens on `/tmp/.X11-unix` and never on the network; a cookie
always. X programs can read each other's keys and windows, as everywhere,
but not those of MyNOS's own programs, which are displayd's. `ssh -X` lets
the far machine do as much among X's windows: it is never on by itself.
The server runs without privileges.

### 7. Wayland, after

`waylandd`, on libwayland-server and the same windows and input. Needs
`SCM_RIGHTS` and a file's memory shared by descriptor, which Wine wants as
well (wine.md, 3): made once, in libmynos and the services.

## The phases

0. **Prototype, measured.** The server built for x86-64 with one window
   (`-rooted`), `xclock` and `xterm` of a Linux machine on it over TCP on
   the test network only. Written down: the package's size, Linux calls
   that MyNOS does not answer, the time from a key to the screen. A report
   before going on.
1. **A window each.** displayd's part (3), the redirection, the window
   manager, keyboard, clipboard. Goal: a GTK and a Qt program used for
   real, menus and dialogs in their places.
2. **`ssh -X`.** From here the owner can use it daily.
3. **X's libraries for programs of MyNOS's**, shared: libX11, libxcb,
   Xext, Xrender, Xcursor, Xrandr, Xi. Then claphost's windows
   (mynos-coe7); sshd's side of 5.
4. **OpenGL** (GLX) with Mesa's software renderer: many plugins draw with
   it. A large port; its own decision.
5. **Wayland** (7).

## Left out

The network's port 6000, XDMCP, several screens, DRI and the GPU
(mynos-rawl first), printing.

## Phase 0: what it showed (2026-12-25)

`ports/xserver` (`build.sh`, then `try.sh`) builds Xmynos for the x86-64, the
X screen in one window. In QEMU under KVM: `xeyes`, built with it, looks where
the pointer goes; from a Linux PC over the test's own forwarded port, `xterm`
(typed in, its text back) and a GTK 4 window (zenity's calendar).

- **MyNOS needed no change.** The one Linux call not answered is
  `clock_getres`, asked once: the server takes the finer clock. `getifaddrs`
  has no answer either: a line in the log.
- **Changed in X.Org's sources:** 99 lines of patch, for the keymaps, plus our
  `src/mynos.c`. The server starts `xkbcomp` through a shell: ours reads the
  layouts compiled when the package is built (`-layout it`).
- **Size:** the server 3.1 MB, `xeyes` 1.8 MB (static, Xt and Xlib in it), 13
  layouts 0.15 MB; 1.9 MB packed (xz).
- **Key to screen:** 21 ms, the median of 20 (15 to 30), from the key's press
  in QEMU to the letter in the screen's pixels: through X to the PC's `xterm`
  and back. A screen read by the test takes 6 of them.
- **Not there yet:** the pointer is always displayd's arrow; no GLX (GTK 4
  says so and draws by itself); no MIT-SHM (there since 2026-12-30, below);
  no clipboard; no window manager,
  so windows have no title and cannot be moved. Only the x86-64 is built and
  tried.

## Phase 1: a window each (2026-12-25)

`-rooted` keeps phase 0's one window; without it each X window is one of
MyNOS's. Tried in QEMU under KVM, the programs on a Linux PC over the test's
own port: a GTK 3 program (menus, a dialog, a list, resizing, moving, the
menus in their places after it), a Qt 5 one (submenus, the whole screen and
back, maximized, closed by its button), GIMP 3.2 (an image made and painted
on, its brush as the pointer), VLC, xfig (its menus by press and drag), zenity (it draws its own title),
xterm; 150
windows opened, sized and closed at random.

- **`src/windows.c`**, in the server: each window's pixmap is memory shared
  with displayd. What displayd knows is made what X has once before each wait,
  not in the middle of X's work: many changes in a request are one.
- **`src/wm.c`**, the window manager: a client of the server, on a thread of
  its own, over a socket pair. A client, because what programs ask of a window
  manager is told by the protocol to a client; in the process, because it dies
  with the server and needs no program more. The clipboard is there too, and X
  programs get MyNOS's only while an X window has the keys.
- **displayd says what is over what.** X does not know MyNOS's own windows:
  which X window the pointer is over is displayd's word, not X's stacking.
- **A menu's press outside.** X's menus close at a press anywhere, by a grab
  of the pointer. displayd tells the topmost popup of a press outside its
  program's windows; X takes it only while a program holds the pointer.
- **The keyboard** is MyNOS's console's (us, it) unless `-layout` says.
- **displayd's fonts**: the bold one, of the titles, has its characters in
  another order than the plain one: "—" was "Ú" in every program's title.

- **Key to screen:** 21 to 23 ms, the medians of three runs of 20 with `xterm`, as
  in phase 0 (21).

**Limits.** A program moves the pointer (X's warp) only while it hides it
("A pointer moved by a program"); the X screen keeps
the size it had when the server started; a window not a rectangle has white
corners; a window is sized by its lower right corner only; X's old bitmap fonts
are not there but `fixed` (xfig says so; mynos-1vvg.7). The pointer's
picture in Intel's and Radeon's hardware cursor is written, not tried on them.
Only the x86-64 is built.

## Phase 2: `ssh -X` (2026-12-25)

`packages/nettools/ssh_x11.ml` (nettools 1.15), and Ssh_client.run that takes
the channels a server opens. Tried in QEMU with OpenSSH's sshd of a Linux PC:
xterm, two at once from a shell left with `exit`, GIMP.

- **An X server for each connection**, not one for all (a choice more than in
  5): the programs of a far machine cannot read those of another. It starts
  at the first X program, on a free number, and ends when ssh does, however
  that is: it holds the other end of its input (`-lifeline`). With `DISPLAY`
  set, the server it names.
- **The cookies:** the far machine has a made-up one; a program that does not
  give it is refused; the X server gets its own, never sent.
- **After `exit`** ssh waits for the windows still open, as OpenSSH.
- **Key to screen:** 22 ms (median of 100), as without ssh.
- **Throughput:** 0.86 MB/s in bytecode, as nettools is published; 5.7 and
  6.8 native (`pkg optimize nettools`, 64-bit machines), the PC to its own
  QEMU. A program that sends whole pictures is slow in bytecode; the
  ciphers in C: mynos-rcry.
- **Found on the way:** `seteuid` in a program with threads ended it: musl
  tells every thread by a signal of its own, which MyNOS does not deliver.
  libmynos answers it now (MyNOS has one user, 0).

## The bridge: MyNOS's programs on another X screen (2026-12-25, mynos-1vvg.9)

`ssh -X mynos` from Linux, `files`: its window on the Linux desktop. The
owner's idea: a program that MyNOS's speak to as if it were displayd, and that
speaks X on the outside; displayd untouched.

- **The way of ipcd's** (remote-ipc.md), at the owner's request: a bridge in
  user space, under a name of its own (`x10/display`), with `MYNOS_DISPLAY`,
  the pixels by value, only the changed tiles, and only the requests of a
  program's own windows: `Display.window_requests`, one list for both. A dead
  program's windows are closed; the X side gone, who waits gets an error that
  names it; nothing is sent twice.
- **Three pieces.** `sshd_x11.ml` forwards X, and knows nothing of windows
  (xeyes works through it); `xclient.ml` is the X protocol that is needed, no
  Xlib; `xbridge.ml` the service. It reads `DISPLAY` as any X program: tried on
  OpenSSH's forwarding and, with no ssh, on Xmynos.
- **Not in ipcd:** that one carries messages as they are, this one translates.
- **Whose it is.** An import is the machine's; this display is one session's:
  a caller must descend from the session's shell (the kernel's table of
  processes), and once let in stays so (the shell may end first).
- **A local socket, not 127.0.0.1:6010** as first written: `/tmp/.X11-unix/X10`,
  no port of the network's.
- **Off until allowed:** `X11Forwarding yes` in `/etc/ssh/sshd_config`, or `-X`.
- **The window's content is a pixmap on the X side:** a part uncovered is copied
  from there, nothing is sent again.
- **Pixels sent small.** A whole window raw was 2 s at bytecode ssh's speed, and
  white meanwhile. In blocks of 16 x 16: one colour, a filled rectangle; two, a
  bitmap, a bit a pixel; else pixels. A window of text: 32 KB instead of 1000.
  After a resize the old picture stays until the new one comes.
- **Connected only while there are windows** (2 s more), or ssh would never end.
- **Key to screen:** 35 ms at most in 20 keys, 20 of them the look at the screen
  itself.
- **Not there:** C programs (they look up `display`, not `MYNOS_DISPLAY`; the same
  on another MyNOS's screen), X servers not of 24 bits.

### The rest of it: clipboard, sound, dead keys, speed (mynos-1vvg.10)

- **A name for each session** (`x10-3f9a1c/display`): the display's number alone
  was taken again by the next session while the last one's bridge was ending, and
  the new programs were refused (1.16).
- **Two more names beside the display's:** `x10/clipboard` and `x10/sound`,
  that `MYNOS_CLIPBOARD` and `MYNOS_SOUND` tell module `Clipboard` and module
  `Sound`, as `MYNOS_DISPLAY` module `Display`. Both held to the session.
- **Clipboard** (`xclip.ml`): what is copied here makes the bridge the owner of
  X's CLIPBOARD; what is copied there is fetched when a program here pastes, not
  before. The connection stays while something copied is asked of it, and ends
  with the session.
- **Sound** (`xsound.ml`, `pulse.ml`): X has none. The way is ssh's own `-R`, a
  local socket that leads to the far PulseAudio's or PipeWire's: sshd learnt it
  for any socket, and one called for pulse is told to the session by
  `PULSE_SERVER`, in a place of its own, so that two sessions do not collide.
  The far person's consent is again a word of theirs on ssh's line. The server
  holds 150 ms, the rest waits here.
- **mediad's sound too** (mynos-b4mg): with a pass its program asks the bridge;
  media.md, choice 15. Its pictures wait for their way there too: a `put` of
  64 KB or more returns when the X server has drawn it (mynos-tuot).
- **Speed:** the cipher was the limit. ChaCha20 and Poly1305 in C in the OCaml
  runtime (`crypto_stubs.c`), as gzip: 32-bit words, which bytecode on 31-bit
  ints must halve. ssh from 0.9 to 20 MB/s, a picture of 1000 x 700 from 3 s to
  0.14. They are called by name (the runtime's capabilities) and are not in the
  list of primitives, so that a program linked here starts on an older MyNOS
  too, and there uses OCaml's, which stay and are tested against them.

## X's client libraries for MyNOS's programs (2026-12-25, mynos-1vvg.4)

What the MyNOS media session added for plugins' windows (mynos-coe7), only
what those need (the owner: no Linux clone):

- **`ports/xlibs`, the `xlibs` package:** libxcb and its extension libraries,
  libXau, libX11 (and libX11-xcb), libXext, libXrender, from the same sources and
  hashes as `ports/xserver`; cairo 1.18.6 (xlib and xcb surfaces, PNG; no
  FreeType nor fontconfig, cairo's own font) with pixman, libpng and zlib. Shared,
  built with musl's cross compilers in mynos-dosbox, as C++ plugins are; each
  under its soname (no links on FAT), finding the others by `$ORIGIN`. x86_64
  and aarch64.
- **No `LD_LIBRARY_PATH`:** MyNOS's loader drops it (loader.md), so a program
  names `/usr/local/pkg/xlibs/lib` in its rpath; claphost and lv2host `dlopen`
  libxcb from there, only when a window is asked for.
- **Shown:** `ports/xlibs/test/xltest` draws with cairo in a window of Xmynos
  (`pkg install xserver`, QEMU x86_64); guitarix's GxTubeScreamer's own UI,
  opened from Euterpe, with its settings in step both ways (daw.md).
- **Not done:** Xcursor, Xrandr, Xi, libXdmcp, FreeType (nothing that uses
  them yet); sshd's X11 forwarding (the rest of 1vvg.4).

## MIT-SHM, and a program that hides the pointer (2026-12-30, mynos-7wqy.60)

Doom inside X, with SDL's X11 driver, was slow, 20 frames a second or so: a
frame of 800x600 is 1.9 MB, sent to the server through a local socket (two
of tmpfs's pipes), 16 KB a request. The server is now built with
**MIT-SHM** (`-Dmitshm=true`), and libmynos has the calls it is made of,
`shmget` and the rest (`mynos-lib/src/sysvshm.c`): the program draws in
memory that the server sees, and sends 40 bytes. Measured in MyNOX under
KVM, four processors, an image and an `XSync`:

| | milliseconds |
|---|---|
| 800x600 through the socket (`XPutImage`) | 43 to 58 |
| 800x600 in shared memory (`XShmPutImage`) | 0.65 |
| `XSync` alone | 0.5 |

Doom's `-timedemo demo1`: 418 frames a second inside X, 509 with SDL's own
MyNOS driver. A program from far away, or without MIT-SHM, still pays the
socket: its reads (`recvmsg`, which looks for passed descriptors each time)
cost twice a plain `recv` (mynos-7wqy.61).

**A hidden pointer.** A program hides it with a cursor all transparent,
which X's pointer code gives to the display part as *no cursor*. Xmynos did
nothing then, and the arrow stayed over the game: now it gives displayd a
picture of one clear pixel. X still cannot move displayd's pointer
(`XWarpPointer`): after a program that does (Doom, leaving the mouse), the
arrow is where X thinks only at the mouse's next motion.

**A pointer moved by a program** (2027-01-01, mynos-9td1). A game that looks
round with the mouse hides the pointer and puts it back in the middle at each
picture. displayd's cannot be moved, so while the pointer is hidden X's is
apart from it: it goes from where the program put it as far as the mouse
goes, until the pointer is seen again or is over another window. And XInput 2's
raw events carry the distance, as the mouse's axes say (relative); they
carried the place, which SDL took for a distance. And past the screen's
edge (mynos-ep9e): while such a program's window has the keys, displayd
holds the pointer for it (gui.md, "The pointer held") and tells how far the
mouse goes. Asked when the program moves the hidden pointer, or hides it and
keeps it in its window (a grab confined); let go when the pointer is seen
again.
