# Decision: MyNOS's graphical interface

- **Issue:** mynos-9lr
- **Date:** 2026-11-17
- **Status:** accepted (2026-11-17, all the choices below as proposed);
  phases 1 to 3 implemented the same day, 4 to come.

## What it is for

Not a generic desktop first, but what shows MyNOS's ideas, on the least of
a desktop it needs (windows, a terminal):

- a **service explorer**: every typed service describes its protocol
  (`doc/decisions/llm.md`, section 8), so a window can list the services,
  their requests, and make a form for any request from its shape; calling
  it shows the reply;
- a **trace viewer**: the event recorder's calls on a time line, nested;
- an **agent window**: the agent's conversation, its tool calls, the
  confirmations as buttons.

## Choices

### 1. A display server, windows in shared memory

`displayd` (C, `services/display/`) owns the screen. Each window's pixels
are a buffer of its program, shared with `displayd` through IPC's shared
pages (`MYNOS_IPC_SHARED`): the program draws in it, says which part
changed, and `displayd` composes the windows (with their title bars), the
pointer and the desktop into the screen. As in Wayland, and unlike X, no
drawing commands travel. Programs are separate processes, isolated as
the rest of MyNOS. The protocol is typed, `"display/1"`, and describes
itself.

### 2. Pixels in C, everything else in OCaml

OCaml runs as bytecode: a loop over pixels in OCaml is far too slow. So:

- `displayd` is in C (composition, the pointer, input);
- programs draw with a few primitives in C, in the OCaml runtime (module
  `Gfx`: fill a rectangle, draw text, a line, copy pixels, on a buffer of
  32-bit pixels);
- windows, widgets and applications are in OCaml (module `Gui`, a small
  immediate-mode toolkit: a program redraws its window from its state and
  gets events).

### 3. The screen

QEMU's standard VGA card has the Bochs extension (BGA): a linear frame
buffer, set by I/O ports `0x1CE`/`0x1CF`; its address is the card's first
PCI memory region (vendor 0x1234, device 0x1111). 1024 x 768, 32 bits a
pixel. `displayd`, a driver (`io` privilege), sets it and maps the frame
buffer with a new native call, `mapPhysical` (28, `io` only): physical
pages that are not RAM, mapped into the caller. Leaving the graphical mode
turns the extension off, and the VGA text console is back as it was.

### 4. Input

- **Pointer:** the PS/2 mouse (IRQ 12), read by `displayd`; when QEMU's
  `vmmouse` is there (I/O port 0x5658), absolute coordinates, so the
  pointer moves in and out of QEMU's window without being captured.
- **Keyboard:** `consoled` keeps it, with its layouts. While the graphical
  mode is on, `displayd` reads the console in raw mode, as any program
  can, and gives the keys (UTF-8, and VT100 sequences for the others) to
  the window that has the focus.

### 5. Text programs in windows

A terminal window must be the console of the programs it runs. Today
their output goes to the kernel's text screen. Each terminal window will
be a console service of its own (the console protocol, plus writing), and
`libmynos` will send a program's standard input and output there when its
environment names one (`MYNOS_CONSOLE`), as it does for files with
`MYNOS_STDOUT`. The terminal draws a VT100 screen (as the kernel's
terminal, in OCaml).

### 6. Starting it

The text console stays the system's console. `displayd` starts at boot
(a `driver` line in `init.rc`) and waits; the `gui` command starts the
graphical session and its first windows, and returns to the text console
when the session ends (the menu's "Exit"; there is no key for it: every
key goes to the focused window).

### 7. Characters

A bitmap font with a Unicode table: Terminus 8x16 (`Uni2-Terminus16`, in
PSF form, from Debian's console-setup; SIL Open Font License), in
`third_party/fonts/`: Latin, Greek, Cyrillic, box drawing. Characters
without a glyph show as a box. Larger fonts or TrueType can come later.

**TrueType, antialiased** (the owner's, 2026-12-25, mynos-uqow: "the font
is pretty ugly"; for all programs, through Gui): the same 8x16 cells, so
that no program's layout moves, each character drawn in Liberation Mono
(`/share/fonts`, SIL OFL) at 13 pixels to the em (its advance, 0.6 em,
fills a cell), its baseline 12 pixels down as Terminus's. In the programs,
`Gfx.text` calls a drawer installed by `Gui.run` (`Uifont`): the glyphs
come from fontd, asked for in batches and kept by the program, and are
drawn as Gfx's masks (fontd's coverage and Gfx's masks read alike: no new
primitive). displayd draws its titles and its bar with the same face,
rasterized by stb_truetype at its start for Latin and some punctuation
(`aafont.c`, nothing to lock). Terminus stays: for characters the face has
not, when fontd or the faces are missing, and with MYNOS_BITMAP_FONT=1.

**Labels in a proportional face** (step 2, the owner's word): `Gfx.label`
and `Gfx.label_width` draw and measure text in Liberation Sans at the same
size and baseline, for what is read and not edited; their widths come from
the face's advances and kerning, which fontd gives once (no call to
measure). Without the face, they are the cells. Gui's buttons, list items,
menus, the menu bar and the file picker's titles use them; text fields,
`Gui.text` (its selection is by cells), terminals and editors stay in the
cells. Programs move their labels over one by one (Euterpe first: its
numbers right-aligned by measure, a proportional face's spaces not being
its digits). displayd's titles and bar stay monospaced.

**The terminal's font, at any size** (the owner's, 2026-12-29,
mynos-qmih: screens of many densities): the Terminal draws its cells in
Liberation Mono at a size the user chooses, Ctrl+= (Ctrl++) larger,
Ctrl+- smaller, Ctrl+0 automatic again, whatever the program's mode.
`Uifont.cells` makes the cells of a size: the face's advance rounded for
the width, the default's line (16/13 of the size) for the height.
Terminus's bitmaps, scaled to the cell, draw what the face has not, box
drawing and block elements (U+2500 to U+259F, which must fill the cell
for their lines to join), and everything without fontd. A size keeps the
grid the user wants (80 x 25, or the last resize) as far as the screen
has room, and resizes the window; the program is told (SIGWINCH) when
the grid changes. Ctrl+Shift+- stays the program's (Ctrl-_, as xterm
sends it).

**Its size from the screen, or the user's** (the owner's: "starting size
for the screen size, modifiable via settings"): displayd tells the
screen's picture size in millimetres from its EDID (display/1's
`physical`: its first detailed timing, else its size in centimetres; 0
where not known: the PC's firmware screens, read by no EDID here, a
projector, a TV giving only its aspect ratio). Automatic, the size is the
default's 13 pixels at 96 pixels an inch, as many more as the screen is
denser (the session's width over the picture's), never below 13 and never
so large that 80 x 24 cells do not fit. The setting is `~/.terminal`
(`font auto`, the default, or `font N`), written by the Terminal's keys
and by Settings (its Terminal section: -, +, Automatic), read by a
terminal when it opens and when it gets the focus (`gui/termfont.ml`).

**Every program's text and controls at a scale** (the owner's,
2026-12-29, mynos-69ff: "the gui in general to have options for
upping/shrinking the fonts... on all apps using gui.ml"; both ways, sharp
in Gui and displayd's window zoom in fractions, "they're different
things"; Ariadne's page untouched; no slowdown at 1x). Programs lay out
in fixed pixels, so the text cannot grow alone: the whole window does,
sharp. Gfx draws a buffer at a scale (75 to 200%, steps of 25, so that a
cell of 8 x 16 is whole pixels: 10 x 20, 12 x 24, 14 x 28, 16 x 32):
fill, rect, line, get, blit and the clips scale their coordinates; text
and labels are drawn at the real size (fontd's Liberation faces at 13 x
the scale, the baseline 12 x it: `Uifont`'s scaled hooks); masks and
pictures are resampled once and kept. The scale is kept beside the
buffers (the record is the C stubs' and the runtime's, four fields), so
no new primitive and no new runtime. `Gui.run` makes its windows at the
scale, gives the program its own pixels (sizes, the pointer, `width`,
`height`), presents and compares frames in the window's; it reads the
setting (`~/.gui-scale`: `scale auto`, the default, or `scale N`;
`Guiscale`) at its start and when its window gets the focus, and made
again at a new scale. Automatic: 100% at 96 pixels an inch, as much more
as the screen is denser (the EDID's size, as the terminal's), to the
nearest step, never below 100% and never so large that the screen holds
less than 1024 x 720 of programs' pixels. Settings: "Text and controls",
-, +, Automatic, applied to itself at once. Programs that draw pixels
themselves ask for none (`Gui.run ~scale:false`): Ariadne (its page as
it is), Euterpe, Orpheus (its video layer), Paint, the emulators, PDF,
View, Bench. At 100%, each primitive asks one test more (a bytecode call:
+0.16 us a fill, +2.5% a text run, +11% a blit in MyNOS on QEMU x86-64);
`Gfx.Raw` gives the primitives as before, for a program that asks for no
scale and draws much (Ariadne). Ariadne's toolbar (its tabs, the
address bar and its suggestions) is drawn at the scale all the same
(mynos-pl2x): the window's buffer given the scale while it draws them,
the pointer in their pixels, with the primitives that scale; the page's
box below them in the window's pixels, as before (re-read when the
window gets the focus; at 100% nothing more is done). Packages link the
library into their bytecode: they scale once rebuilt. displayd's title bars and top bar are
its own (not scaled by this).

**displayd's window zoom in quarters** (mynos-69ff.4, the other way the
owner asked for): the zoom a window's title button and Ctrl-Alt-PgUp/PgDn
give went 1x to 4x by whole factors; it now steps 1x, 1¼, 1½, 1¾, 2x,
3x, 4x (kept in quarters, `zq`). Whole factors stay as they were (each
pixel k x k, copied); the quarters blend the four source pixels round
each screen pixel's centre (bilinear, 1/256ths), smooth and a little
soft: a magnifier for any program, packages and emulators too, where the
Gui scale draws sharp text for Gui programs. The pointer, the resize
limits, the video and program layers, popups and the fullscreen fit
(now the largest step that fits) follow the fraction; what a window
damages is composed one pixel wider at a fraction (the blend's reach).

### 8. Tests

The drawing primitives are tested in MyNOS (pixels read back). The
graphical session is tested from screen dumps of QEMU's monitor: given
pixels have given colours, and the windows' titles are where they should
be.

## Phases

1. `mapPhysical`; `displayd`: the mode, the desktop, the pointer, windows
   and their composition; `display/1`; `Gfx` and `Gui`; the `gui` command;
   first windows (a welcome window, a clock).
2. The service explorer (forms from descriptions).
3. Terminal windows (consoles per window).
4. The agent window (with streamed answers) and the trace viewer. The
   agent window and the recordings window are built (below); streaming
   is not.

## As built (phases 1 and 2)

- **The text console is kept.** In QEMU's VGA, the Bochs frame buffer
  and VGA's text-mode memory (the screen and the font, in plane 2) are
  the same video memory. The picture starts 256 KB in (BGA's Y offset),
  and the card is enabled without clearing its memory; VGA's registers
  are saved before and put back after (turning BGA off leaves them in
  graphics mode, where a BIOS would set the text mode again). The text
  console comes back as it was, font included.
- **Composition** is in a back buffer, one rectangle at a time (the
  damage, the pointer's old and new places), then copied to the frame
  buffer. Moves of the pointer over the focused window are sent to it,
  only the last one queued.
- **The mouse in tests.** QEMU's monitor moves the mouse relatively, which
  vmmouse (absolute) ignores: the tests turn vmport off and use the PS/2
  mouse. PS/2 acknowledgements (0xFA) look like a packet's first byte and
  are skipped.
- **Programs:** `gui` (the session; `gui check` compares displayd's
  description with `display.ml`'s), `welcome`, `clock`, `services` (the
  explorer: `display`, `net`, `llm`, `ata0`, asked by name).

## As built (phase 3)

- `libmynos`: when `MYNOS_CONSOLE` names a service, a program's reads,
  terminal modes and window size go to it, and so does the output of
  fds 1 and 2 (`CONSOLE_WRITE`, a new request of the console protocol,
  with the bytes after it). OCaml programs (and C programs using `write`)
  follow; musl's stdio writes with direct system calls and still goes to
  the kernel's screen (kilo).
- `terminal` (OCaml): registers `term<pid>`, starts `sh` with
  `MYNOS_CONSOLE` naming it. The service domain never waits for input (a
  read with nothing to give stays pending, served when keys come or its
  VTIME passes); the window domain gets the keys, edits lines in line
  mode, passes them on in raw mode. A VT100 emulator (cursor, erasing,
  insert and delete, scrolling, SGR colours, the alternate screen, UTF-8)
  draws an 80 x 25 grid in runs of cells of the same attributes, only the
  rows that changed. `edit` (Notty) runs in it.

## Scrolling (2026-11-18)

Windows must scroll: a terminal above all. Two things go by that name.

- **A terminal's scrollback** is no toolkit's business: the VT100
  emulator keeps the lines that leave the top of its main screen (1000;
  not those of the alternate screen of full-screen programs) and shows
  them on demand. `terminal` has a scrollbar beside its grid; the wheel
  and the bar move the view, a key brings it back to the bottom, and
  output while one looks back keeps the same lines in view.
- **Content taller than its box** (a list of requests, a long reply, a
  conversation) is the toolkit's: `Gui.scroll`, a box whose content is
  drawn shifted and clipped, its height measured as it is drawn and used
  at the next frame (immediate mode knows a content's size only after
  drawing it), with a bar and the wheel.

Both need **clipping** (`Gfx.with_clip`: every primitive draws inside a
rectangle, nested clips intersected) and **the wheel** (`displayd`:
vmmouse's z, and the PS/2 mouse switched to IntelliMouse mode, packets of
four bytes; a `wheel` event, positive downwards, for the window under the
pointer; QEMU's monitor turns a negative `dz` into "down").

**Our toolkit, or microui?** microui (about 1100 lines of C, immediate
mode) has scrollable containers, layout rows and text boxes. But it would
put the widgets' logic in C, against choice 2 above; OCaml would be a
client of bindings (about forty functions, callbacks from C for text
sizes, mutable C state); it manages windows of its own, which displayd
already does; and clipping and the wheel were needed with it too.
Nuklear is the same, larger. So `Gui` stays OCaml, and borrows microui's
design: containers that clip and remember their content's size.

## The agent window (phase 4, 2026-11-18)

`agent_window` (`gui/agent_window.ml`; the menu's Agent, the welcome
window's button) is the agent's conversation in a window, on the same
loop as the `agent` command (the module `Agent`, `doc/decisions/llm.md`
section 9):

- the task is typed at the bottom (Enter or Send); above, in a scroll
  box that follows the end, the task, the model's words, each action
  and the first lines of its result, the stops and the recording's file.
  The header shows the model (the first profile) and the tokens so far;
- the agent runs in a domain of its own, as a model call takes seconds.
  It adds entries to the log under a mutex; the window draws four times a
  second, and at every event;
- a confirmation is a box in the conversation (the action, as the
  command would print it) and, **where the task's field was**, three
  buttons: Allow, Deny, Allow all (for the rest of the window's life).
  The agent's domain waits on a condition for the answer. Replacing the
  field means no task can be typed meanwhile, the buttons are always in
  the same place (the test clicks Allow there), and a click meant for the
  field cannot allow anything;
- a follow-up continues the conversation (the session keeps the
  messages of the tasks the model finished).

Not yet: answers streamed as they come (llmd answers whole messages),
stopping a task midway.

## The recordings window (phase 4, 2026-11-18)

`recordings [FILE]` (`gui/recordings.ml`; the menu's Recordings, the
agent window's Recording button) shows a recording of the event recorder
(`doc/decisions/tracer.md`), from `Tracer.calls`:

- **Timeline**: a lane per process; each call is a light box on its
  client's lane (waiting) and a dark one, coloured by program, on its
  server's (serving); the selected call is outlined, with a line from
  client to server. The marks are a band of labels above and lines
  across; clicking a label shows that step, to the next mark (an agent's
  task is mostly waiting: for the model, for the user's Allow). The wheel
  zooms where the pointer is, a drag moves along, Whole shows it all.
- **Calls**: the list of `trace calls`, nested, the marks between;
  choosing one centres the timeline on it.
- **The detail**, under either: client and server, the request and the
  reply in words, when, how long, how long it waited for the server and
  how long the server worked (and on which thread), the first bytes of
  both messages in hex.
- The field opens a file (Open), or runs a command under `trace -o`, in
  a domain, and opens its recording (Record). The display's own traffic
  (every window's frames) is hidden by default: "GUI: shown" brings it
  back.

## The System window (2026-11-18, the owner's idea)

`system [FILE]` (`gui/system.ml`; the menu's System) draws MyNOS's
architecture as it is now, not as a document says it is:

- from the bottom: **the hardware** (CPU, memory, timer, keyboard,
  mouse, serial ports, disk, network card, video); **the microkernel**,
  with its parts (processes, IPC, memory, timer and scheduler, the
  recorder) and a lane through which messages pass; **the drivers**
  (processes with the io privilege, wired to their devices, beside the
  kernel: they reach the hardware themselves); **the services**
  (processes that registered a name, the boot modules, what init
  started); **the programs** (the rest);
- the boxes are the live processes (`Mynos.processes`,
  `Mynos.registered`), polled every second: a new one appears outlined
  in orange for six seconds, one that ends fades, then goes. When an
  agent starts a service (sh's `&`), its box appears, and moves to the
  services when it registers its name;
- a **recording** (the field: a file to Open, or a command to Record) is
  replayed on it, step by step (Prev, Next, Play, Next mark, or a click
  on the progress bar, where the marks are): a call is a red arrow from
  its client down into the kernel's lane, along it, and up into its
  server, with its reply in green; IPC lights up; an interrupt is a
  purple arrow from its device to its driver; a mark outlines the
  process that made it, with its label. The processes of the recording
  that have ended are grey ghosts. The display's traffic (and the
  mouse's interrupts) are left out;
- the panel at the bottom explains the step, or what was clicked: a box
  (its layer, who started it, its threads, its registered names and
  ports, its children, its calls in the recording), the kernel, a
  device.

Each live box says what its program is written in: **OCaml** (bytecode,
run by `ocamlrun`) or **C** (native code): the kernel remembers, when it
starts a process, whether its program was `ocamlrun`
(`MYNOS_PROC_BYTECODE` in the list of processes, `Mynos.process.bytecode`).
The interpreter itself is never a box: the kernel names a process after
the bytecode it runs (`ocamlrun /bin/sh.byte` is `sh`); init, which the
kernel starts as a bare `ocamlrun`, is shown as `init`.

A process of a recording is drawn as the live box only if the pid **and**
the program are the same: a recording of an earlier boot has the same
pids for other processes (pids start again at each boot), and its
processes are ghosts then, in the layer the recording shows (a known
driver; a service, if it served calls; else a program).

The layers are read from what the kernel and the registry say, with two
rules of thumb: a driver is a process with the io privilege that a
process started (the boot modules have it too, being started by the
kernel: they are services); init's children other than sh are services
even when they register no name (httpd). The terminal registers a
console for its sh, and is drawn as the service it is.

Not live: arrows for the traffic as it happens. The window would record
itself drawing (each frame a message to displayd), so a live view needs
a filter in the recorder first.

## The top bar's tabs; closing (2026-11-18)

- Every window has a tab in the top bar, between the MyNOS menu and the
  clock, in the order the windows were made (a tab does not move when its
  window is raised); the focused one is lit. A click on a tab brings its
  window to the front and focuses it: a window under the others is found
  without moving them.
- The close box acts on release, not on press: pressed, it darkens; it
  closes only if the button is released on it. A slip is not a close.

## Choosing files; Files (2026-11-18)

- **`Gui.file_picker`**: a panel over the window, opened by
  `Gui.open_file_picker id ~filter ~dir`, drawn last in the frame,
  answering `Picked path` or `Cancelled`. Places (`/`, `/tmp`, `/disk`),
  the path in parts (each a link), Up, the entries (directories first,
  sizes; the filter hides other files unless "All files"). A click
  enters a directory or chooses a file, a second click (or Open, or
  Enter) picks it, Escape cancels, Backspace goes up. While it is open
  the window's other widgets get no pointer and no keys (`Gui.hovered`
  and `text_field` know), so an immediate-mode panel behaves as a modal
  one. Recordings and System have a Files button for their recordings.
- **Files** (`gui/files.ml`, the menu's Files): the places on the left,
  with **the service that serves the one shown** (memrofs, tmpfs, fatfs
  and the ata driver under it: pid, OCaml or C), the entries in the
  middle, and New folder, Rename, Delete (asked first), Copy or Cut then
  Paste (between services a copy and a removal, as `mv` does), Open: a
  directory is entered, a `.byte` started, a recording shown in
  Recordings, a text or a PGM image viewed in the window. Folders are not
  copied yet.

## A window outside the session (2026-11-18)

displayd refuses to make a window when the graphical session is not on
("no graphical session: start it with gui"), and `Gui.run` says where a
graphical program runs (a Terminal window, Files, or `&` in the session)
and ends with status 2. Before, a window made from the text console was
never shown, and its program waited for events forever.

## The tour (2026-11-18)

MyNOS as a teaching system (mynos-5zp): **Tour** (`gui/tour.ml`; the
menu's Tour, the welcome window's button) lists lessons on how an
operating system works, each with MyNOS as the specimen: a file from the
RAM disk, a directory from the disk (and its cache, the second time), a
program born, the network, a language model.

- A lesson (`gui/lesson.ml`; the lessons in `/share/tour.txt` on the RAM disk,
  more in `/disk/tour.txt`) is a title, a command, the programs to show,
  notes, and a text. Notes are `PATTERN | words`: the words are said at
  the first step whose description contains the pattern (`fs/1 Open
  ("init.rc"`, `spawn of hello`, `IRQ 9`), once.
- "Run and watch" records the command (`trace -o`, in a domain) and opens
  the System window on the recording with `--lesson`: only the lesson's
  programs, the others faint, the lesson's text before the first step,
  its words at the steps it explains, "Next note" to go from one to the
  next, a tick on the progress bar at each.
- The System window now also shows a process born (a green arrow from
  its parent, through the kernel, to it) and one ending: lessons are
  about programs starting as much as about messages.

A note says what a step *is*: the first try said "the newborn process
reads its program" at a step where sh, not the newborn, opened the file
(to see whether it is bytecode). The test caught the wrong step; the
lessons are checked against the recordings they make.

## The logo (2026-11-18)

The 2003 website's drawing (`doc/website/img/mynos-logo.jpg`, a Minotaur:
Minos's) is the session's logo: in the welcome window's banner, light on
blue, and faint in the desktop's corner. MyNOS reads no JPEG and the
build container has no image tools, so `gui/make-logo.sh` (ImageMagick,
on the host) turns it into two grey PGM files kept in the repository,
its levels cleaned so that the paper is white. A grey image is drawn as
a *mask*: black is ink of a chosen colour, white is left as it was
(`Gfx.load_mask`, `Gfx.draw_mask` with an opacity; displayd blends the
large one into its gradient). One drawing serves on light and dark.

## Viewers: the screen read and driven by a program (2026-12-01)

For the display over the network (mynos-c9g3: a VNC server, `vncd`),
and screenshots on a real machine (QEMU's monitor takes them, a Pi has
none), display/1 has viewers (mynos-c9g3.2):

- `screen_open input` makes one. `changes` waits, as `next_event` does
  (its channel kept, the timer for its timeout), for the rectangles
  `compose` drew again since the viewer's last call, merged when they
  touch, sixteen at most (then the whole screen); its first answer is
  the whole screen, and so is the one after the session starts or ends.
  `frame` copies a rectangle of the composed picture (`back`), the
  pointer in it.
- With `input`, `inject_keys` takes keys as consoled gives them in raw
  mode, so a remote keyboard is the same as the real one (releases and
  scan codes included: games and emulators get theirs); the keys
  thread's handling of one key is a function both use. `inject_pointer`
  places the pointer (absolute) as the mice do.
- Anyone may open a viewer without input; one with input, vncd only,
  started by a person (mynos-ljp7, 2026-12-24; until then anyone, and any
  program could press Allow: agents.md, "Who may answer"). The top bar says so,
  SHARED, or REMOTE in red with input, while one is open. Four at most,
  each its opener's; the timer closes those of programs that ended.
- `own_pointer` (2026-12-01): the viewer draws the pointer itself (a VNC
  client's cursor); displayd keeps what the pointer covers as it draws
  it, and that viewer's frames show it in the pointer's place.
- `screenshot` (`screenshot/`, on the RAM disk) is the first viewer: a
  PNG, not compressed, its CRC and Adler in Int32 (an int is 31 bits on
  the i386). `tests/viewer` checks all of it from inside (lane c).

## The screensaver (2026-12-08, the owner's idea; mynos-o31g)

After X minutes a picture, after Y > X the screen off.

- displayd has the mechanism, two requests. `wait_idle` answers when
  nobody touched the keyboard or the mouse for so many seconds: the
  program that asks sleeps until then, it does not ask again and again.
  `screen_off` shows nothing until the next input. When, what is shown
  and where that is kept are `screensaver`'s, an OCaml program `gui`
  starts with the session.
- One program waits at a time, a new one in the place of the old:
  `screensaver 5 15` starts another, and the one that waited for the old
  time ends.
- A window with the whole screen counts as somebody there (a video). A
  video in a window does not: the Labyrinth comes over it.
- The picture is a full-screen window like any other, so the input that
  ends it goes to it, not to the window below. It stays there, black,
  while the screen is off, for the same reason. Shift alone ends it when
  it is let go: ended at its first scan code, the letter's own event
  would go to the window below.
- Off: black, on a PC's screen and a virtio GPU; on a Raspberry Pi also
  the firmware's "blank screen". The HDMI signal stays, unless config.txt
  has `hdmi_blanking=1`: not put there, as it was not tried on a real Pi
  and would take HDMI's sound away too. The viewers (vncd) still see what
  is composed.
- The Labyrinth (`gui/labyrinth.ml`): rings of cells, carved by a
  depth-first walk; soft discs stamped with Gfx's masks, in C, so the
  bytecode has few things to do in a frame (3 ms of 33, 1024x768, i386
  under KVM). A frame shows what changed, one rectangle for each band of
  64 rows. Each one is a little aside, so that the same pixels are not lit
  for hours.

## Files and the clipboard (2026-12-09; mynos-0bvw)

The clipboard held one text; Files copied one file at a time, no folders,
inside one window.

- clipboard/1 has an item: a text, files (their paths, copied or cut) or a
  picture (a PNG's bytes). `get` and `set` are as before, so that packages
  built before go on working: files are their paths, one a line.
- Files are paths, not their contents: a copy costs nothing until it is
  pasted, and a file changed meanwhile is pasted as it is then. Files that
  were cut are for one paste, and not kept in the history.
- The history is the service's: 20 things, 8 MB in all. It is not `safe`
  (an agent asks before it reads it): a password may be in it.
- `gui/fileops.ml` does the work a step at a time, in the window's own
  frames: no thread, and the window answers, shows how far it is, stops it.
  A file is written beside its place (`~copy1.tmp`) and renamed when whole;
  one it replaces steps aside until then. Moving removes a source only
  after that. `tests/clipboard` runs it on the host over random trees too.
- What opens a file is a table in Files (`gui/kinds.ml`), not in the
  packages: a package that says what it opens is better, when there are
  more.
- `/tmp` has folders (tmpfs): a folder could not be pasted there.
- Found on the way: fatfs let a folder be moved inside itself, and lost it.

## The Terminal, a VT100 and an xterm-256color (2026-12-09; mynos-17kh)

The owner: "make it vt100 compliant, ANSI escapes and all".

- The spec is a list, not a feeling: terminfo's xterm-256color, every
  capability it says a terminal has (infocmp), and the keys it says a
  terminal sends. `TERM=xterm-256color` is set only because of that.
- The emulator is a module of its own, `gui/vt.ml`, without a window:
  `tests/vt` runs it on the host and compares it with pyte, another
  emulator: every capability as tput writes it, then random streams.
  Where pyte is no VT100 (CBT, REP, SU/SD, NEL, the alternate screen, the
  DEC character sets, DECSTR, origin mode, a region's odd parameters,
  the cursor after the last column) the cases say what xterm shows
  instead. One difference is left on purpose: LF after the last column
  forgets the pending wrap, as VTE and st do.
- MyNOS has no tty between a program and its terminal, and its C
  library says ONLCR is on: the Terminal writes LF as CR LF, as a tty
  would. A program that turns it off (Emacs, curses) means LF as a move
  down: libmynos tells the console service so, console/1's mode bit
  CONSOLE_RAWOUT. (Without it, Emacs's Tetris fell at the screen's left
  edge.)
- Keys come from consoled through displayd: Shift-Tab, Alt (ESC before
  the key, xterm's metaSendsEscape) and Ctrl-H (not Backspace) are
  consoled's, and its function keys are ESC [ n ~ (11 to 24, Ariadne's
  too). The Terminal sends F1 to F4 as its terminfo entry has them
  (ESC O P to S), and the cursor keys in their application mode.
- Not done: double-width characters (CJK, emoji), left and right margins
  (DECLRMM), the palette set by OSC 4, a printer.

## Windows as the display controller's elements (2026-12-18, mynos-6acg)

The owner's direction: the OS provides the fast path, for every program
to use; programs do not each rebuild compositing (duplication,
obsolescence).

**As built (in next, 34a4e71a).** On a Raspberry Pi 4 or 5, `displayd`
hands the display controller (the HVS) a list of elements, bottom to top:

- the desktop's background, an element of its own, drawn once a session;
- each window, an element: its frame, shadow and content in a DMA buffer
  of displayd's, drawn whole when its frame changes (focus, title, the
  close box, zoom, size) and in a rectangle when the program says one
  changed (one copy: the program's buffer to the element);
- each window's video layer just above it;
- the screen (the top element): only the bar, menus, panels, the resize
  outline and the pointer, transparent elsewhere, composed only there.

Moving or raising a window changes the list, not pixels (a drag: 111-155
ms of composition every 5 s before, 0-1 ms now, a Pi 500). Elements copy
the firmware's screen element (on a Pi 4 scaled as it is). Choice 1
holds: programs own their buffers, `display/1` is unchanged. Elsewhere
(QEMU, a PC), with a window on the whole screen, or when the controller
runs out of elements, handles or line buffer, `displayd` composes as
before. Viewers (VNC, screenshots) compose the elements in software;
`/etc/drivers/nowinplanes` turns the elements off.

**Proposed: `display/1` additions (the owner to decide).** Additions only:
programs that do not use them keep working.

1. **Buffers from displayd.** A program asks for its window's buffers
   (two) in memory the controller reads, draws in one while the other is
   shown, and says "show this one": no copy at all, and no tearing. As
   `video_frames` does for a video. Games, the Terminal, Ariadne.
2. **Sub-layers.** A window gives a rectangle of itself as a layer of its
   own (its buffer, its place in the window, an offset into its buffer):
   scrolling becomes the offset changed; a fixed element, a menu, an
   animated element do not make the rest drawn again. A browser's
   layers (its scrolling page, `position: fixed`, animated `transform`
   and `opacity`) map onto it; the video layer is already a case of it.
3. **Opacity and position set by displayd.** A window's or a layer's
   alpha and place changed without its program drawing: fades, slides,
   the desktop's own animations (the "Not now" below).

Each is a few requests in `display/1` and `display.ml`, the controller's
elements under them (the Pi's HVS; elsewhere composed in software, the
same requests).

The owner chose them, in order, saying the protocol is not to be a
Raspberry's: it says what programs need, each controller's limits stay
in its backend.

**1, as built (2026-12-19, mynos-vpe1).** `buffers` (request 38): two
buffers of the window's size in shared memory displayd allocates, their
rows `pitch` pixels apart (padded as controllers need: 64 bytes);
`show` (39): buffer k shown from now on, with the rectangle that changed
since the one shown before, answered once the other is the program's
again. Behind them, per display:

- everywhere, displayd keeps no copy of such a window: it composes, and
  viewers read, the buffer shown;
- where the controller says which list it shows (the Pis' HVS: the
  backends' `shown`), the buffer shown is the window's content element
  itself, opaque, over its frame's: a show writes the buffer back from
  the processor's caches (they are cached: the program draws through
  its own) and puts a new list; the answer waits until the controller
  shows it, so the program never draws into what is on the screen. With
  no room for these elements (handles, fetch memory, list words),
  displayd copies into the frame's element, as before.

`Gfx` got a stride (option A, the owner's): a picture's rows may be
longer than its width (Gfx.index; old bytecode, three fields, still
works). `Gui.run ~direct:true` draws each frame into a buffer and shows
it: for programs that draw only through `Gfx` (Welcome and Clock now).
`Display_buffers` (its primitive the system runtime's, not in 2.0's
list) links it in the system's programs; packages built for 2.0 run as
before. Checked on a Pi 500: the controller's own picture (a writeback
probe) shows Welcome's content straight from its buffer, advancing.

**2, as built (2026-12-19, mynos-irm1).** `layer` (request 40): a
rectangle of a window (x, y, width x height of its content; 0 wide or
high: hidden) shows a buffer of its own, 1 or 2 of them, of any size up
to 16 MB, from an offset; flag 1 reads its pixels' alpha (0xAARRGGBB,
not premultiplied), else it is opaque. `layer_show` (41): buffer k from
(ox, oy), and the rectangle that changed; scrolling is the offset alone.
`layer_place` (42) moves or resizes it, `layer_drop` (43) ends it; its
window's end ends it. Layers lie over the window's content and video, in
the order made. Behind them:

- where the controller has elements, each layer is one, its offset the
  element's address, with the window's content an element too, room
  allowing (all of a window's or none of them: else displayd draws them in
  the frame's element); the rows a show changed, and with two buffers
  those changed for the one shown before, written back from the caches;
  the answer once the controller shows the new list, as `show`'s;
- elsewhere displayd draws them, zoomed with their window, blended where
  they have alpha; viewers see them either way.

With one buffer a program draws only where the layer does not show
(scrolling a tall page: the rows coming into view drawn before the
offset moves to them). On 32-bit machines an OCaml int holds no alpha
between 0x40 and 0xBF: such pixels are written as Int32 into the
buffer's `pixels`. Checked by tests/viewer from the screen (shown,
scrolled, moved, blended, dropped) and on the Pis from the controller's
own picture.

**3, as built (2026-12-19).** `animate` (request 44): a window (layer 0:
its content's place on the screen, as `move`'s) or one of its layers
(its place in the window) goes to a place (flags 1) and/or an opacity
from 0 to 255 (flags 2) in a number of milliseconds, eased; displayd's
timer drives it every 10 ms while one runs, the program draws nothing,
another for the same target replaces it from where it is. Where the
controller has elements, the opacity is each element's alpha (a
layer's times its window's; mixed with the pixels' own alpha) and a
slide is new lists: no pixels drawn, a fade free. Elsewhere displayd
composes a window less than opaque over a copy of what is under it and
blends it back, and blends layers by their opacity. The desktop's own:
a new window fades in over 150 ms where the controller does it, at no
cost; elsewhere it appears at once, as before (an old PC would pay for
each step). Checked by tests/viewer (a layer's opacity and slide, a
window's opacity and slide) in QEMU and on a Pi 500 from the
controller's own picture. Intel's planes, few and in a fixed order, need
displayd to choose what gets them (mynos-pw9k).

**Scaled layers (2026-12-20).** `layer_view` (request 45): a layer's view
in its buffer from its offset (width x height; 0: its rectangle's size)
scaled to its rectangle, the nearest pixel (crisp: an emulator draws
its machine's screen at its own size, the display enlarges it) or
smooth. A layer's rectangle may then be larger than its buffer. The Pi
5's HVS scales it as an element (PPF up, TPZ down; Linux's
nearest-pixel kernel beside the Mitchell one); elsewhere displayd scales
it, nearest or bilinear. Checked by tests/viewer (10 x 10 shown 40 x 40)
in QEMU and on a Pi 500 from the controller's picture. Not yet: the Pi
4's HVS (mynos-sare), Intel's scalers (mynos-tpsh): displayd scales.

**Scaling kernels (2026-12-20, mynos-zkyj).** `layer_kernel` (request
48): a layer's scaling filter along an axis, in place of layer_view's,
given by the program: a symmetric kernel, 16 weights in 1/256ths, its
values at 0, 1/8 .. 15/8 of a source pixel from its centre (0 from 2
on). Plain weights, no controller's format: each backend converts them.
They need not add up to 256: a kernel narrower than a pixel leaves
darker gaps between the pixels, one heavier than 256 brightens. The
owner's: the protocol stays general (no "scanlines" in it), the looks
are the programs'. `layer_view` sets both axes back to its filter.
displayd scales with them in software (up to four taps an axis, the
weights interpolated between the samples, never normalised); a window
with a kernel layer is composed by displayd until the backend says it
scales with kernels (`vl_ops`'s `kernels`; `vl_window`'s `kern` gives
them): the Pi 5's HVS next, its polyphase filter loaded per layer (the
media session's). Checked by tests/viewer in QEMU (a green picture shown
4 times down with a Gaussian narrower than a line: rows of 186 and 114).
The emulators' looks (`Retro_screen ~look`): the MSX and the Spectrum's
`--crt` (3 times down, scanlines need it; 1.5 across): down a Gaussian
beam (sigma 0.3) 1.4 times as bright, across a soft one, so bright
colours close their gaps and dark ones keep them, as a tube's beam;
CamlBoy's `--lcd`: a flat kernel a little narrower than a pixel both
ways, a handheld's faint grid.

**Intel's planes (2026-12-20, mynos-pw9k; off until seen on the
machines: /etc/drivers/igfxwindows).** Intel's screen is its lowest
plane, with few planes above it in a fixed order, so the model is the
Pis' turned over: the topmost windows are lifted onto planes of their
own over the screen (vl_ops.lift), the rest composed into it as before.
Gemini Lake: planes 2 to 4, the three topmost windows with their
shadows (per-pixel alpha) and their fades (the plane's alpha). Ivy
Bridge: its one sprite, the top window opaque (no alpha there: its
shadow drawn on the screen, no fade). A lifted window's damage redraws
its buffer only; a move is the plane's position. Not while a menu,
panel or outline is open, a window has the whole screen, a video plays
(it has the planes), or displayd draws the pointer. Left out for now:
Skylake-class PCs (mynos-7aji), layers and buffers on planes
(mynos-tpsh), the Pi 3 (mynos-0j5b).

**A Radeon's panel at its own mode (2026-12-22, mynos-6hp8; seen on
the ASUS from its round 13, the scaler in its automatic mode).** The ASUS X501U's UEFI firmware gives 1024x768
on its 1366x768 panel: its display controller (AMD's DCE 4.1, Palm)
drives the panel at the panel's timing and its scaler stretches the
picture. No mode set is needed for the panel's own mode: at a session's
start `radeon.c` makes the surface the panel's size at the same place
(the firmware's framebuffer, larger), the scaler off, and displayd's
session that size; at its end the firmware's setup comes back, for the
kernel's console. Only when the firmware left exactly that (one CRTC,
the scaler at the ratios between the two sizes, a linear surface), each
register written logged and checked a frame on, else undone. Programs
see a screen of another size, nothing more: `display/1` unchanged. A
real mode set (another timing: PLLs, encoders, AtomBIOS) is left out.

**A Radeon's copy engine (2026-12-23, mynos-6hp8; with
`/etc/drivers/radeondma`).** DCE 4.1 has no overlay plane and no YUV
formats (Linux's evergreen_reg.h): the display controller cannot take a
window or a video off the processor, as the Pis' and Intel's planes do.
The GPU's engines can. The first one used is the async DMA engine (no
microcode): displayd's composed rows copied into the screen by it, a
packet a row (Palm's engine copies linearly only), instead of the
processor's `memcpy` through the aperture. It needs the GART (the GPU's
VM context 0: a page table in video memory mapping system pages after the
video memory's window); displayd's back buffer is then one physical piece
of DMA memory, and the next frame waits for the last copies' fence. The
memory controller is kept as the firmware set it; every GART and engine
register is saved and given back at the session's end. The engine is in
radeon.c, displayd's back end, for now: displayd's own copy to its own
screen. When gpud comes (the GPU's engines for programs: mynos-rawl),
the engines move to the GPU's owner and displayd asks it, with the same
split decided for Intel (one PCI device, two protocols). Parked: on the
ASUS (round 15) the engine's first write was never done, and the
session after it could not set the panel's mode.

**The Radeon's engines are gpud's (2026-12-29, mynos-rawl.1;
doc/decisions/gpu.md).** The DMA engine moved out of radeon.c into gpud,
which owns the GPU but for the display controller (the registers'
split is in gpu.md), with the CP and the 3D engine; displayd is its
client: `/etc/drivers/gpuscreen` (the screen's copies by the GPU, in
place of radeondma) and `/etc/drivers/gpuvideo` (video layers on a
controller without planes: the pictures converted and scaled by the GPU
into the screen, keyed on displayd's holes).

## Settings (2026-12-23, the owner's choices)

A Settings window in the MyNOS menu, where what is now typed in a
terminal or put in `/home/user` by hand is set:

- **The resolution, changed live**: the screen's size changed while the
  session runs, its windows kept (moved inside the new size, told of it;
  maximized ones resized). displayd re-makes its screen on each backend
  (the firmware's framebuffer and a Radeon's panel, a Pi 4's and 5's,
  Intel's planes and flip buffers, virtio-gpu, the PC's Bochs VGA); a
  request in `display/1`, hardware-neutral. The sizes offered: `sizes`'
  list with the screen's own (its EDID's) first. Not a monitor's mode:
  where the firmware sets the output's (a Pi 4's `config.txt`), that is
  the next item.
- **The screen's own mode**: the mode the output is driven at and the
  screen's own, as `displayinfo` says; where they differ, the button that
  `displayinfo mode` is (a Pi's `config.txt`, used from the next start).
- **The screensaver's times**: when the Labyrinth starts and the screen
  goes dark (`screensaver M N`).
- **The display backend's switches**: the switch files of `/etc/drivers`
  (`igfxwindows`, `igfxvideo`, `hvs5noscale`, `radeoncursor`...) as
  toggles, each said what it does, as `displayinfo` lists them.
- **The others, linked**: Wi-Fi, Services and the sound, their existing
  windows opened from it.

The owner asked for it on 2026-12-23, after a new monitor on the Pi 400
kept the old panel's forced mode and saved size: with the screen's own
mode shown and the size changed live, a new monitor is a click.

## Workspaces (2026-12-23, the owner's wish; mynos-3ko8)

As GNOME's: several workspaces, each window on one, the current one's
windows shown. Four by default, from 1 to 8 in Settings (kept in
/home/user/.workspaces; gui applies it at the session's start).

- In displayd, all of it: each window has its workspace, and `shown`
  means drawn once and on the current one (`drawn`: drawn once). So
  composing, the controller's elements and planes, the bar's tabs,
  clicks and Alt+Tab follow the current workspace without a word of
  their own.
- Programs change nothing. A window on another workspace is answered as
  a covered one is (its show at once); its program goes on.
- Each workspace has its own window on the whole screen and its own
  focus, given back when it is current again.
- Ctrl+Alt+Left, Right: the workspace before, after (Up and Down are the
  backlight, PgUp and PgDn the zoom). With Shift, the focused window is
  taken along, as GNOME does. The bar shows the numbers, the current one
  lit, and a click on one makes it current.
- display/1: workspaces (the current one, how many), set_workspace,
  set_workspaces (the windows on those gone moved to the last one left).
- Not now: an overview with the workspaces' live pictures (GNOME's
  Activities), and workspaces that come and go as windows are put on
  them.

## Not now

- Several screens, other cards
  (virtio-gpu, real hardware).
- Transparency, animations, window decorations drawn by programs.
- Copy and paste between windows (the host's: `SERIAL=1`, see
  `doc/decisions/console.md`).

## Second windows (mynos-dchy.50, 2026-12-29)

The owner: "We don't have windows, just the one, we should" (Euterpe's
effect chains, which were a section of its main window).

- **A program opens more windows from inside `run`:** `Gui.open_window`
  gives a `sub`, a window with a `ui` of its own (pointer, keys, fields,
  presses); the program draws it at each of its frames with
  `Gui.window_frame sub draw`, with the same widgets. `window_frame` is
  false in the frame after the user clicked its close box: the program
  closes it (`close_window`) or keeps it.
- **Shown as the main window is with `~back`:** a buffer and a last frame
  of its own, through `present` (only the bands and rectangles that
  changed): a second window that does not change sends nothing, a moving
  meter a few small rectangles. The main frame's promise (`unchanged`),
  its layer entries, its selection and its right press are put aside
  meanwhile.
- **One wait for all of them:** display/1's `next_events (windows,
  timeout)` (66) waits on several of a program's windows and says whose
  event came. Gui.run's one wait goes through `wait_all`, which calls the
  program's own `next_event` hook (read at each call: a program may set
  it any time) when no second window is open. An event of a second
  window is kept for its next `window_frame`, and the main loop runs a
  frame. A click or a key in a second window gives one more frame at
  once, as in the main one. A displayd without `next_events`: the second
  windows polled, the main wait 50 ms at most while one is open.
- **Shared state stays shared:** a menu open in one window holds the
  pointer in the others (Gui's modals count all of them). A popup belongs
  to the window that draws it: Euterpe draws an effect's popups (its
  impulse-response picker, its presets' menu and box) in that effect's
  chain window.

## The pointer held (2027-01-02, mynos-ep9e)

A game that looks round with the mouse needs how far it went, not where the
arrow is, which stops at the screen's edge. X has grabs and raw motion,
Wayland pointer constraints, browsers a pointer lock; display/1 has
`hold_pointer` (69) and the event `motion` (dx, dy, buttons).

- **Only the window with the keys holds it.** One rule in place of a list:
  Alt-Tab, another workspace, the gate, the window or its program gone take
  the keys, so they take the pointer. The program knows from its focus
  event and asks again at the next; there is no event of its own for it.
- **Ctrl-Alt-Esc** is the user's: no window has the keys, until a click. No
  program sees it in time to stop it. vncd sends it too.
- **Distances add up** in a window's queue, where places keep only the last:
  a slow frame loses no turning. They are the mouse's counts, not divided by
  the window's zoom.
- **What the user is doing goes first:** while a window is dragged or a menu
  is open the pointer is the user's, held from when that ends.
- **Mice that say where they are** (vmmouse, a tablet, a viewer's) give the
  distance between two places, so there the edge remains.

Left out: a pointer that is seen and kept in a window (strategy games); a
program inside a session shown by another displayd (a seat's) has the
distance between places; Ariadne's Pointer Lock.
