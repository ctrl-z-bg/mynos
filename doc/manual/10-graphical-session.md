# 10. The Graphical Session

MyNOS has windows. They are not the system's main face: MyNOS starts at
the text console, and the graphical session is a program you start from
it, and leave, coming back to the console as you left it. This chapter
goes through the session one step at a time: starting it, the screen,
the MyNOS menu, windows and tabs, then each program of the menu, and
how to leave. Chapters 11 and 12 come back to the windows that watch the
system and talk to language models.

## 10.1 Step 1: starting the session

At the prompt, type `gui`:

```
mynos:/home/user$ gui
```

The screen turns graphical (1024 x 768 pixels) and the welcome window
opens (figure 10-1). `gui` waits, in the text console, until the session
ends. The display server, `displayd`, needs QEMU's standard VGA card,
which `tools/run-demo.sh` gives; without it, `gui` says `gui: no display
service (displayd: QEMU's standard VGA is needed)`.

**A bigger screen.** `gui 1280x800` (or `1600x900`, `1920x1080`...)
starts the session with the screen at that size, and keeps it in
`/home/user/.display` for the next `gui`; `gui 1600x900 once` does not keep
it. `gui sizes` lists the usual sizes this machine holds. A width is a
multiple of 8, from 800 x 600 up to what the video
memory holds (QEMU's standard VGA has 16 MB: 1920 x 1080 fits; displayd
tells its memory in the log). A size it cannot show is refused, and the
session starts at 1024 x 768. On a Raspberry Pi, or a PC whose firmware
gives its screen, the session starts at the screen's own size when none
is kept, and a size kept larger than the screen gives way to it; if the
firmware drives the screen at another mode than its own (a small panel
given a TV mode: a squashed picture), `displayinfo` says so and
`displayinfo mode` sets the screen's own from the next start. Windows keep their sizes; the resizable
ones grow when maximized. The font stays 8 x 16 pixels, so a bigger
screen shows more, not bigger.

![Figure 10-1. The graphical session as it starts](../screenshots/welcome.png)

*Figure 10-1. The welcome window.*

The welcome window says what MyNOS is, how many processes and threads
are running, how much memory is free and how long the system has been
up. Its buttons open a Terminal, a Clock, the Tour and the Agent; Close
closes it.

## 10.2 Step 2: the screen

The **top bar** (figure 10-1) has, from the left: the **MyNOS menu**; a **tab** for
each window, the focused one lit; and a clock, in
the machine's time zone (10.7). The rest is the
**desktop**, with the project's logo, a Minotaur from the 2003 website,
faint in its corner.

**The volume.** With a sound card (5.5), the top bar shows a
loudspeaker and the volume, left of the clock. A click opens a slider;
the wheel over the loudspeaker changes it by 5. It is soundd's volume,
for every program (`play`, a game); the bar follows a change made
elsewhere within five seconds.

**The network.** Left of the volume (or of the clock), an icon says
whether MyNOS is on the Internet: light, it is; amber, there is a local
network but the Internet does not answer; grey with a red cross, there
is none (no network service, no address, no link, the Wi-Fi not
connected). On a cable (or QEMU's card) it shows a small network; on a
Raspberry Pi's Wi-Fi, four bars that follow the signal. A click opens a
panel: the state in words, the card, the network (the Wi-Fi's name and
its signal in dBm; QEMU's user network as such), the address, netmask,
gateway, DNS server and MAC address. displayd asks netd (and wifid)
every five seconds, and whether the Internet answers (a name resolved)
every thirty, and at once when the panel opens. On the Wi-Fi the panel
ends with **Wi-Fi networks...**: a window (`wifi_window`) that lists the
networks in range and joins one, its passphrase typed there, and turns
the Wi-Fi off (a cable plugged in is then used) or on; the button is
there on a Pi with a Wi-Fi also when the cable is the network, and
before any network is joined (netd answers only once it has an
address: the panel then says "Not connected: choose a network"). The
command `wifi` does the same at the console.

**Someone reading the screen.** While a program reads the screen as a
viewer (`screenshot`, a VNC server), the top bar shows SHARED, left of
the network; REMOTE, in red, when that program may also type and move
the pointer. It goes when the program ends.

**Another machine calling this one.** While another MyNOS calls this
machine's services through `ipcd` (9.10), the top bar shows IPC, in
green, left of SHARED or REMOTE; it goes a few seconds after the last
call.

The pointer follows the mouse. In QEMU's window the mouse is not
captured: it moves in and out of the window freely (QEMU's `vmmouse`).

## 10.3 Step 3: the MyNOS menu

Click **MyNOS**, top left. The menu opens:

| Item | Opens |
|---|---|
| Terminal | a terminal window with its own `sh` (10.6) |
| Welcome | the welcome window (10.1) |
| Clock | a clock (10.7) |
| Services | the service explorer (10.8) |
| Agent | the agent's window (10.12, chapter 12) |
| Recordings | the recordings of the event recorder (10.10, chapter 11) |
| System | the system as it runs (10.11, chapter 11) |
| Files | the file manager (10.9) |
| Tour | lessons on how an operating system works (10.13, chapter 11) |
| Log | the kernel's log, its messages and the services', followed as it grows (`log -f` in a window) |
| Packages | the packages: demos and programs to install from the web (10.14) |
| Applications | the installed packages that open a window; a click starts one (10.14) |
| Text | the text editor (10.9) |
| Ask MyNOS | MyNOS itself, answering in the first person (10.12, chapter 21.7) |
| Approvals | what agents ask before they change things, answered with a click (12.6) |
| Agents | the agents of the network of machines at work, live (12.12) |
| Clipboard | what was copied, to choose from (10.4) |
| Exit | ends the session: back to the text console (10.17) |
| Reboot | restarts the machine (10.17) |
| Shut down | turns the machine off (10.17) |

Click an item to start it; a click anywhere else closes the menu. Each
item starts a new program, so choosing Clock twice gives two clocks.

![Figure 10-2. The MyNOS menu, open, with the pointer on Files](../screenshots/menu.png)

*Figure 10-2. The MyNOS menu, open, with the pointer on Files.*

## 10.4 Step 4: windows and tabs

Every window has a title bar, with its zoom and a close box at its
right:

```
   ┌─ Terminal ───────────────────────[1x][x]┐   ◄── drag the title bar to move it
   │                                          │       [1x]: the zoom; [x]: close (on release)
```

- **Focus.** A click in a window brings it to the front and gives it the
  keyboard. Everything typed goes to that window, Ctrl-C included.
- **Moving.** Drag a window by its title bar.
- **Changing window.** Alt+Tab gives the keyboard to the window under
  the one in front and raises it; the one in front goes to the back, so
  pressing it again goes through every window in turn. Alt+Shift+Tab
  brings back the window at the very back. It works the same from a VNC
  client; not while a window has the whole screen.
- **Closing.** Press the close box and release on it: the window closes.
  If you slip off it before releasing, nothing happens.
- **Zoom.** The button left of the close box shows each of the window's
  pixels a quarter larger (1¼), then 1½, 1¾, 2 x 2, 3 x 3, 4 x 4, and
  back to 1 x 1, as far as the window still fits on the screen;
  Ctrl-Alt-Page Up and Ctrl-Alt-Page Down do the same for the window that
  has the keyboard. At 2, 3 and 4 the pixels stay sharp (each one becomes
  a square: no blur); at the quarters between they are blended, smooth,
  a little soft. Nothing is asked of the processor's graphics: displayd
  draws them. The program does not know: it draws at its own size and
  gets the clicks at its own coordinates, so every program zooms, an
  emulator, a game, an old package. (Settings' Text and controls, below,
  makes a Gui program's own text larger instead: sharp at any size.) A
  window zoomed when it takes the whole screen (an emulator's fullscreen)
  is shown as large as fits, in the middle, past 4 x 4 too: an MSX's 256
  x 192 on 1024 x 768 is 4 x 4, the screen exactly.
- **Copy and paste.** One clipboard for every window and the console:
  a service (`clipboard`), so what Text copies Studio pastes, and back.
  Ctrl-C, Ctrl-X, Ctrl-V in the text boxes and fields; in a Terminal a
  right click pastes. From `sh`, the package `utils`'s `clip` prints it
  or copies (`ls | clip`). It holds files and pictures too: Files copies
  and pastes them (10.9), `screenshot -c` copies the screen.
- **What was copied before.** The menu's **Clipboard** shows the last 20
  things copied (8 MB at most); the first is what Paste gives, and a click
  on another copies it again. They are in memory until the machine stops:
  after you copied a password, **Forget all** empties it.
- **Editing a field.** A one-line field (the agent's question, Find,
  a file's name) has a cursor: a click places it, Left and Right move
  it, Home and End (or Ctrl-A, Ctrl-E) go to its ends, Backspace and
  Delete erase around it, and what is typed or pasted goes there.
- **Selecting with the mouse.** In a Terminal, and in the windows that
  show text (Log, the agent, Services, Recordings, Studio's panes, the
  manual, Wiki, Feeds, a story of zmachine...), dragging selects, in
  blue, and a double click selects a word; the selection is copied when
  the button is let go, as in xterm (Ctrl-C in a Terminal still stops
  the program). A Terminal's selection stays on its lines while they
  scroll, and dragging above or below it scrolls the history. Programs
  get it from `Gui`: what `Gui.label`, `Gui.paragraph` and `Gui.text`
  draw is selectable.
- **Unsaved changes.** Text, Paint and Studio ask before their close box
  ends them with changes not saved.
- **Resizing.** A window that can be resized (Terminal, Files, Packages,
  Applications, Log, Agent, Tour, Text, and the packages' manual, wiki, feeds
  and view) has a grip at its bottom right corner: drag it, an outline
  shows the new size, the window takes it when you let go. A double
  click on its title maximizes it, and another brings it back.
- **Tabs.** A click on a window's tab in the top bar brings it to the
  front, wherever it is: a window hidden under others is found without
  moving them. Tabs keep their order.
- **The wheel** scrolls the window under the pointer, focused or not.

Windows open in a cascade, a little to the right of and below the last
one. A window whose program ends disappears within a second.

![Figure 10-3. Five windows, each one a process, and their tabs in the top bar](../screenshots/tabs.png)

*Figure 10-3. Five windows, each one a process, and their tabs in the top bar.*

## 10.5 The welcome window

Described in 10.1. It is the first window `gui` opens; the menu's
Welcome opens another.

## 10.6 The Terminal

The menu's **Terminal** opens a window with `sh` running in it, as at the
text console: 80 columns by 25 lines at first, as many as fit once it is
resized or maximized; the same commands, the same line editing.

```
mynos:/home/user$ ps
  pid  ppid thr io  name            services
  ...
   48    10   4     terminal        term48
   49    48   1     sh
```

The terminal is itself a small console service, registered as
`term` followed by its pid: `sh` and the programs it starts read their
keys from it and write to it, not to the text console. Full-screen
programs such as `edit` run in it too.

- **What terminal it is.** A VT100, with what xterm added: `TERM` is
  `xterm-256color`, and everything that terminfo entry promises works:
  the scrolling region, insert mode, tab stops, line drawing, bold, dim,
  italic, underline, blink, reverse, invisible and crossed-out text,
  8, 16, 256 and 24-bit colours, the alternate screen, the cursor keys'
  application mode, bracketed paste, the mouse for programs that ask
  for it, answers to the cursor's position and the device's kind. The
  function keys, Shift-Tab and Alt (as Meta: ESC before the key) send
  what xterm sends. So programs written for Unix terminals (an editor
  such as mg or GNU Emacs, or one written with curses) work as they
  would in xterm. It is checked against another terminal emulator
  (`tests/vt`).

- **Scrolling back.** The last 1000 lines that went off the top are
  kept. The wheel, or a drag on the bar at the right, scrolls back; a key
  brings the view to the bottom again.
- **Ctrl-C** ends the program `sh` is waiting for; **Ctrl-Z** stops it,
  and `fg` goes on with it (chapter 6, 6.10).
- **The font's size.** It starts at a size chosen from the screen:
  larger on a dense one (from the size the screen reports, its EDID),
  the usual 8 by 16 pixels a character elsewhere. **Ctrl+=** (or Ctrl++)
  makes the text larger, **Ctrl+-** smaller, **Ctrl+0** goes back to the
  screen's size; Settings has the same under Terminal. The window
  follows, keeping its columns and lines as far as the screen has room.
  The choice is kept in `~/.terminal` (`font auto`, or `font 18`): new
  terminals open with it, and open ones take it when they get the focus.
- **Leaving.** `exit` in the terminal ends `sh` and closes the window.
  Closing the window while `sh` runs is a hang-up: `sh`, and what it
  started, end with it. A program that has left `sh`'s family (a service
  an agent started, for example) keeps running.

A graphical program started from a terminal (`/bin/clock.byte`, or your own
with `&`) opens its window in the session. Games and demos come as
packages (9.8): `pkg install 2048`, then `2048`, a game written for
OCaml's `Graphics` (20.6): h, j, k and l slide the tiles, q quits.

![Figure 10-4. A Terminal window: `ls /home/user`, then the OCaml toplevel](../screenshots/terminal.png)

*Figure 10-4. A Terminal window: `ls /home/user`, then the OCaml toplevel.*

## 10.7 The Clock

A round clock with three hands, the time in figures under it, in
the machine's time zone. It redraws itself every second. Close it with its close box.

**The time zone.** A new system shows UTC. **Time zone...**, at the top of
Settings, opens the list of all the zones: type some of a city's name
(`rome`), and click the zone. An administrator's to do. The clocks follow in
a few seconds, and summer time begins and ends by itself. The command is
`date zone Europe/Rome`.

## 10.8 Services: a form for any request

The **Services** window shows MyNOS's typed services, the requests each
understands, and lets you send any of them, without knowing anything in
advance. It works this way because each service **describes its own
protocol** (chapter 17): the window asks for the description and builds
a form from it.

The window has two tabs: **Typed**, the explorer below, and **Manage**,
init's services (at the end of this section).

**Step 1.** Open the menu's Services. On the left are the services that
answered: `display`, `net`, `llm`, `ata0`.

**Step 2.** Click `net`. The middle column lists the requests of
`net/1`: `config`, `ping`, `resolve`, then the others, marked `*`.
A `*` means the request **changes things** (opens a connection, sends
data); the others only read.

**Step 3.** Click `resolve`. On the right: what it does ("A host name's
IPv4 address (DNS)"), and a field for each argument, with its type:
`name (string)`.

**Step 4.** Click in the field, type `example.com`, click **Call**. The
reply appears below, as JSON:

```
Reply
"104.20.23.154"
```

(or another of `example.com`'s addresses: 9.4).

A request without arguments says `(no arguments)`; `net`'s `config`, so
called, gives the same facts as `ifconfig`. A refused request shows
**Error** and the service's message, in red. Fields are typed as their
types say: an `integer` field must hold a number; a field of a
structured type takes JSON.

The window asks every service the registry knows (but the terminal
windows' consoles), each one about its protocol: `ata0`, `clipboard`,
`console`, `display`, `fatfs`, `llm`, `memrofs`, `net`, `pager`, `power`,
`registry`, `sound`, `tmpfs`, and any service of your own. The agent can use them too
(chapter 12).

![Figure 10-5. Services: `fatfs`'s `list`, called with the path `/`; the reply, as JSON](../screenshots/services.png)

*Figure 10-5. Services: `fatfs`'s `list`, called with the path `/`; the reply, as JSON.*

**Manage** lists the services `init` supervises (the shell's `service`,
chapter 13): each with its state, a colour (green running, orange
stopped, red failed, grey ended or off), and whether it starts at boot
(`always`: an essential one). Click one: on the right its command line,
kind, pid, how long it has run, its restarts, its memory, what it needs
and what needs it; the buttons that apply to it, **Start**, **Stop**,
**Restart**, **At boot: on/off** and **Default**; and below, what it
wrote (its log, kept by `logd`), live. A driver is only turned on or off
at boot; an essential service is only restarted. Stopping or turning off
one that others need says which, and asks for a second click. `services
manage` opens the window on this tab.

## 10.9 Files, and the file picker

The menu's **Files** is a file manager:

![Figure 10-6. Files on `/home/user`: on the left, the process that serves it; two folders and a file chosen](../screenshots/files.png)

*Figure 10-6. Files on `/home/user`: on the left, the process that serves it; two folders and a file chosen.*

**Step 1.** Click a place on the left: `/` (the RAM disk), `/tmp` (in
memory) or `/home/user` (the FAT disk). Under the places, the window says
**which process serves the files you see**, its pid, and whether it is
written in OCaml or in C: in MyNOS a file is what a service gives over
IPC.

**Step 2.** Click a name to choose it; the line at the bottom says what
it is and what Open will do. Click it again (or Open, or Enter) to open
it:

| What | Open does |
|---|---|
| a folder | enters it (Up, or Backspace, goes back up) |
| a program, `.byte` | starts it |
| a recording, `.trc` or `.trace` | shows it in the Recordings window |
| a picture: PNG, JPEG, GIF, BMP, SVG, PGM | shows it in the window; `<` and `>`, or the arrows, go to the folder's others; Copy puts it on the clipboard |
| a web page | opens it in Ariadne |
| music, a video | plays it in Orpheus |
| a story (`.z5`), a Game Boy, Spectrum or MSX game | starts its package |
| text, and anything else | shows it in the window if it is text (Edit opens it in Text) |

If a package is needed and not installed, the window says which one.

**Step 3.** To choose several: click the little boxes at the left, or
click with **Ctrl** held; with **Shift** held, all those between two
clicks. Ctrl-A chooses them all.

**Step 4.** To change things, use the buttons, the **right button**'s
menu or the keys:

- **Copy** or **Cut** (Ctrl-C, Ctrl-X), then go to another folder, or to
  another Files window, and **Paste** (Ctrl-V). Folders go with all that
  is in them. If a name is already there, Files asks: keep both (the new
  one is called `notes 2.txt`), replace, or cancel. A long copy shows how
  far it is, and can be stopped: no half file stays, and what was not yet
  moved is still where it was.
- A text or a picture on the clipboard is pasted as a new file,
  `pasted.txt` or `pasted.png`.
- **New folder** and **Rename** ask for a name at the bottom.
- **Delete** (the Delete key) asks first, and says how many things are in
  the folders. "It cannot be undone."

`/` is read-only: changes there fail with the service's message.

**Step 5.** To find things: a click on **Name**, **Kind** or **Size**
sorts by it, a second click the other way. Type in **Search** (Ctrl-F) to
see only the names with those letters; Enter looks in the folders below
too. Escape shows all again. There is no sorting by date: MyNOS's file
services do not keep one.

Names starting with `.` are shown, unlike in `ls`.

**The network.** The place **Network** lists the machines of the local
network that share files: a NAS, a Windows PC with shared folders, a Mac
or Linux machine running Samba. MyNOS finds them as other systems' file
managers do (mDNS's `_smb._tcp`, and NetBIOS for older machines); a
machine that does not announce itself can be reached by its address
(`192.168.1.50`, or `ADDRESS:PORT`), typed at the bottom. Click a machine
to see its shared folders, and a folder to open it: it is mounted at
`/net/MACHINE-FOLDER`, served by `smbfs`, and appears with the other
places. If the machine wants a login, Files asks for the user and the
password at the bottom; **Keep it** keeps them for the next time (in
`/etc/secrets/smb/`, which only Files and `smbfs` may read). **Log
in...** changes from the guest's access to an account's.

Files speaks SMB 2, which every NAS and Windows since Vista does. An old
NAS that offers nothing newer than SMB1 (a D-Link DNS-320, for one) is
opened with SMB1, and Files says so: SMB1 is an old protocol with known
weaknesses, used only when there is no other way.

**Larger or smaller.** Settings' **Text and controls** makes every
window's text, buttons and pictures larger or smaller, from 75% to 200%:
sharp, as the text is drawn at the size it is shown. It starts at a size
chosen from the screen (larger on a dense one, from the size the screen
reports); **Automatic** goes back to it. Each window follows when you
click into it. The browser's tabs and address bar follow too, but not
its pages (Ctrl-plus and Ctrl-minus zoom those); the emulators, Paint
and the music programs keep their own sizes (their pictures are their
own).

**The file picker.** Recordings and System have a **Files** button that
opens a picker over their window, to choose a recording:

```
 ┌─ Open a recording ─────────────────────────────────┐
 │ [/] [/tmp] [/home/user] [Up]                 [Filtered] │
 │ / › tmp                                            │
 │   agent.trc                               47 KB    │
 │   last.trace                              12 KB    │
 │ /tmp/agent.trc                  [Cancel] [Open]    │
 └────────────────────────────────────────────────────┘
```

The three places, Up, and the path, each part of which is a link. Only
folders and the files that fit are listed (here `.trc` and `.trace`);
**Filtered** becomes **All files** at a click. A click enters a folder or
chooses a file; a second click, Open or Enter picks it; Cancel or Escape
gives up. While the picker is open, the rest of the window does not
react.

**Text, the text editor.** The menu's **Text**, or **Edit** over a text
file Files shows, or `text FILE` in a Terminal, opens a file in an
editor of its own: New, Open (the picker), Save, Save as, Find. The
keys of an editor: the arrows, Home, End, Page Up and Down (with Shift
to select), Ctrl-A, Ctrl-C, Ctrl-X, Ctrl-V (the system's clipboard,
10.4), Ctrl-Z and Ctrl-Y, Ctrl-S to save, Ctrl-F to find. OCaml
files are coloured. The window is resizable.

## 10.10 Recordings

The menu's **Recordings** opens a recording of the event recorder: by
default the agent's last (`/tmp/agent.trc`), else `trace`'s last
(`/tmp/last.trace`). It shows who called whom, when, and for how long,
as a timeline or as a list. Chapter 11 explains it.

## 10.11 System

The menu's **System** draws MyNOS as it is at this moment: the hardware
at the bottom, the kernel, then the drivers, the services and the
programs, one box per process (figure 10-7). A row with more boxes than
fit scrolls sideways: the wheel over it, an arrow at the end with more.
A recording can be replayed on it, message by message, each step's
processes brought into view. Chapter 11 explains it.

![Figure 10-7. The System window](../screenshots/system.png)

*Figure 10-7. The System window. Every box is a process; orange ones
reach the hardware themselves; each says what it is written in.*

**This machine's devices.** Settings' **This machine...** (or `hardware &`
in a Terminal) opens the Hardware window: what the computer has, and which
program drives it. Under **Devices**, at the left, each device with its
kind, a green edge if MyNOS supports it, amber if in part, red if not; at
the right the chosen one: what works and what is missing, and its driver
as it runs now, since when, how many times it was started again, its
processor time and memory, its last lines. Under **Drivers**, the drivers
that run, and the devices of each; a click on a driver's name or on a
device goes from one to the other. A device plugged in or taken out is
said at the left's bottom within a few seconds, for a minute, with the
driver that took it, or that none did. **Show all** adds the parts that
need no driver (bridges, memory controllers) and the drivers that found
nothing here. The window only looks: the menu's Services starts and stops
what can be. `hwsupport` prints the same list in a Terminal (chapter 13).

## 10.12 Agent

The menu's **Agent** (or the welcome window's button) opens a
conversation with the agent of chapter 12: you type a task at the
bottom, and confirm with buttons what it wants to do. Chapter 12, 12.7.

The menu's **Ask MyNOS** is the same window with another voice: the
system itself, in the first person. Ask it what it is, what it is doing
now, which service is the busiest, how to write a driver: it looks
before it answers (its processes, its log, its services' descriptions, a
few seconds under its event recorder, its manual if the package
`manual` is installed), and says where a fact comes from. A language
model speaks for it (the window says so); it only looks, unless you
ask it to do something, which waits for your yes. While the window is
open it is also a service, `mynos` (protocol mynos/1, one request,
`ask`): the Services window, a script or another agent can ask it a
question. Chapter 21.7.

## 10.13 Tour

The menu's **Tour** lists lessons on how an operating system works, each
a command recorded and replayed in the System window with words at each
step. Chapter 11, 11.6.

## 10.14 Packages

The menu's **Packages** shows the packages of chapter 9 (9.8): demos and
programs that are not on the RAM disk, to install from the web. The list
on the left has every package of the index, under the categories'
headings (Productivity, Internet, Games...: a click on a heading hides or
shows its packages; a category with no package yet is greyed), with
`installed` beside those on your disk (`newer` when the index has a
newer version). Above the list, a **search** field keeps only the
packages whose name, description or category has the words typed, as
`pkg search WORD` (9.8), the categories open and those with nothing
found left out: typing anywhere in the window types there, **Enter**
chooses the first package found, **Esc** empties the field and the whole
list comes back. On the right,
the chosen one: its description, licence, size, the MyNOS it was built
on, the packages it needs and the commands it brings, and whether it is
installed, with buttons:

| Button | What it does |
|---|---|
| Install | downloads, checks and installs it (`pkg install NAME`) |
| Upgrade | the same, when the index has a newer version |
| Run | starts the installed program, in a window of its own (only for packages that open one) |
| Optimize | compiles it to native code (`pkg optimize NAME`; where the disk has the compiler: a Raspberry Pi's card, the disk of an x86-64 or AArch64 build); then Bytecode goes back (`pkg optimize -u NAME`) |
| Remove | uninstalls it (`pkg remove NAME`) |
| Update index | reads the index again (`pkg update`) |

The window does not do the work itself: each button runs `pkg`, the
command of chapter 9, as a process of its own, and shows its output
under the buttons as it comes; while a package's archive is downloaded
(the packages it needs too, each in turn), a bar fills there, with the
package's name and how much of it has arrived. The window keeps answering meanwhile, and
the result is the same as at `sh`: the programs go to `/usr/local/bin`, where
a Terminal finds them by name. The first time, when there is no copy of
the index on the disk yet, the window reads it by itself.

To use another repository, write its address in the file
`/usr/local/pkg/url` (one line): the window and `pkg` both read it.

The menu's **Applications** lists the installed packages that open a
window, under their categories, each with its description: a click
starts it. Among the
packages, `studio` is an IDE for OCaml inside MyNOS (MyNOS Studio: build
and run, completion from the running services, an agent that edits
through Studio's own protocol); its page is on the packages' repository.
`bench` measures how fast this MyNOS is (the processor, system calls,
IPC, threads, files, the network, the drawing) and gives a score, 1000
being MyNOS under KVM on the PC it is developed on; `bench -t` does the
same in a terminal, and the agent can run it (its tool `benchmark`).

## 10.15 Graphical programs outside the session

A graphical program started from the text console, where there is no
session, says so and ends (exit status 2):

```
mynos:/home/user$ clock
clock.byte: no graphical session: start it with gui.
A graphical program: start the graphical session (gui), then run it from a
Terminal window, from Files, or with &.
```

Inside the session, start one from a Terminal window, from Files, or
with `&` from `sh`.

> **THE MyNOS FACTOR — Every window is a process, with its pixels in its
> own memory.**
> Type `ps` in a Terminal window: `welcome`, `clock`, `terminal`, `files`
> are processes like `fatfs` or `sh`. Each window's pixels are a buffer
> in its program's memory, which the program shares with `displayd` over
> IPC; the program draws there, then tells `displayd` which part changed,
> and `displayd` copies it to the screen. A window that crashes takes
> nothing else with it; a window is closed by ending its process. And the
> drawing itself is visible: the Recordings window, with "GUI: shown",
> lists every frame a window sends.

## 10.16 The screen from another computer — `vncd`

`vncd` shows the session's screen to a VNC client on another computer
(TigerVNC's `vncviewer`, Remmina, noVNC, a phone's VNC app), and takes
its keyboard and mouse. It accepts connections from MyNOS itself only:
from elsewhere you reach it through SSH (chapter 9.9), which gives the
login and the encryption.

**Step 1.** In MyNOS, start `sshd` (package nettools) and `vncd`, then
the session:

```
mynos:/home/user$ sshd &
mynos:/home/user$ vncd &
vncd: listening on port 5900, for this machine only (ssh -L 5900:127.0.0.1:5900)
mynos:/home/user$ gui
```

**Step 2.** On the other computer, forward a port to it through SSH, and
point the VNC client there:

```
$ ssh -L 5900:127.0.0.1:5900 alice@MYNOS
$ vncviewer 127.0.0.1
```

(In QEMU, MYNOS is `-p 2222 127.0.0.1` after the forwarding of 9.9.)
While a client is connected, the top bar says REMOTE. One client at a
time: a new one takes the place of the one before. Only the pixels that changed travel (a window drawn again the same
sends nothing), uncompressed; a client that draws the cursor itself
(TigerVNC, Remmina do) moves the pointer at once, without waiting for
MyNOS's screen. In QEMU, `tools/run-demo.sh` gives MyNOS virtio's
network card, which carries forty times what QEMU's NE2000 does (about
0.75 MB a second; `VIRTIO=0` gives the NE2000).
VNC's own password is not used (SSH's login stands for it), so a client
that insists on one (macOS's Screen Sharing) does not connect yet.
`screenshot` (chapter 13) saves the screen as a picture instead.

**Trying it in QEMU, step by step.** On the host, with MyNOS built
(`tools/build-all.sh`) and TigerVNC (`vncviewer`) or Remmina installed:

1. Start MyNOS with this terminal as a console (and virtio's network
   card, the default: the NE2000 is slow for pictures):

   ```
   $ SERIAL=1 tools/run-demo.sh
   ```

2. *The quick way, for QEMU only: no SSH.* In MyNOS, let QEMU's host in
   (`-a 10.0.2.2`: the host as MyNOS sees it), then start the session:

   ```
   mynos:/home/user$ vncd -a 10.0.2.2 &
   mynos:/home/user$ gui
   ```

   In QEMU's monitor (Ctrl-A then C in this terminal; Ctrl-A C again to
   come back; or Ctrl-Alt-2 and Ctrl-Alt-1 in QEMU's window), forward a
   port of the host to MyNOS's 5900:

   ```
   (qemu) hostfwd_add n0 tcp:127.0.0.1:5900-:5900
   ```

   Then, on the host: `vncviewer 127.0.0.1` (Remmina: a VNC connection to
   `127.0.0.1`). The top bar says REMOTE; move the mouse, click, type.

3. *The way a real machine is reached: through SSH.* Install nettools
   once (`pkg install nettools`), give a login, and start the servers
   before the session:

   ```
   mynos:/home/user$ mkdir /etc/secrets/ssh
   mynos:/home/user$ echo alice secret > /etc/secrets/ssh/passwd
   mynos:/home/user$ sshd &
   mynos:/home/user$ vncd &
   mynos:/home/user$ gui
   ```

   In QEMU's monitor: `hostfwd_add n0 tcp:127.0.0.1:2222-:22`. On the
   host, in two terminals:

   ```
   $ ssh -p 2222 -L 5900:127.0.0.1:5900 alice@127.0.0.1     (password: secret; leave it open)
   $ vncviewer 127.0.0.1
   ```

   Slower than the quick way: sshd ciphers in bytecode, about 1 MB a
   second (the first picture, 3 MB, takes a few seconds; then only what
   changes travels).

**In a browser.** MyNOS's web server shows the screen too, in a page:
`http://MYNOS/screen` (in QEMU with `tools/run-demo.sh`,
http://localhost:8080/screen). Its client talks over a WebSocket to
`httpd`, which joins it to `vncd`; start `vncd &` and `gui` first.
Nothing to install, a phone will do. The page is allowed to whoever may
write to the web server (QEMU's host; anyone, with `httpd -w`) and to
whoever comes through SSH, so from another computer:
`ssh -L 8080:127.0.0.1:80 alice@MYNOS`, then http://localhost:8080/screen.
Click the screen to type into it.

**Copy and paste with the other computer.** Through `vncd` the two
clipboards are one: what the VNC client's computer copies is in MyNOS's
clipboard (10.4: Ctrl-V in a field, a right click in a Terminal, `clip`),
and what is copied in MyNOS reaches the client within a second. TigerVNC
and Remmina do it by themselves. In the browser's page, Ctrl+V on the
page gives the computer's clipboard to MyNOS and then presses Ctrl-V
there (Cmd+V on a Mac: the clipboard only); what MyNOS copies goes to
the computer's clipboard, or, if the browser wants a click first, at the
next click on the page (the page says so). Text only. VNC carries
Latin-1: letters outside it (Greek, emoji) reach a VNC client as `?`;
the page sends all of Unicode to MyNOS.

**On a Raspberry Pi.** The same as step 3, from another computer on the
LAN, with the Pi's address: `ssh -L 5900:127.0.0.1:5900 alice@PI`, then
`vncviewer 127.0.0.1`. (Not yet tried on a Pi.)

**Who gets the keyboard and the mouse.** Whoever drives the screen could
press Allow in the Approvals window, so MyNOS gives them to people only.
Start `vncd` yourself, from a shell or a terminal window: one started by an
agent, or by another program, shows nothing. Of the programs on MyNOS
itself, `vncd` lets in `ssh -L` and `httpd`'s page; another program that
connects is refused, and `vncd` prints its name.

**If something is wrong.** `vncd -v` prints each client and why it went;
"refused: this machine only" means a direct connection without `-a` (use
SSH, or `-a`). The window shows the screen but the pointer lags: the
NE2000 (`VIRTIO=0` chose it) or SSH's speed. No window at all: is `gui`
running? vncd waits for the session before it answers.

## 10.17 Step 5: leaving the session

- **Exit**, in the MyNOS menu, closes every window and returns to the
  text console, as it was when you typed `gui`. `gui` then prints `gui:
  the graphical session ended` and the prompt comes back. The terminal
  windows' shells end with their windows.
- **Reboot**, in the MyNOS menu, ends the session and restarts the
  machine.
- **Shut down**, in the MyNOS menu, ends the session and turns the
  machine off: QEMU ends. With more than one person (6.14), who is no
  administrator is asked for an administrator's password, in a window,
  if somebody else is in; the same for Reboot.
- `gui stop`, typed in a terminal or anywhere else, ends the session
  like Exit.
- **Ctrl-Alt-End** ends it like Exit too, from the keyboard: on a
  screen without a mouse (a Raspberry Pi, for now), or from a serial
  terminal (which sends it as `ESC [ 1 ; 7 F`).
- **Ctrl-Alt-Backspace** does the same, for a keyboard whose End is
  not to be had with Ctrl and Alt held (a Pi 500's, behind its Fn key).

A game that looks round with the mouse holds the pointer: the arrow is
gone, and the mouse only turns the view. **Ctrl-Alt-Esc** takes the mouse
and the keyboard back from any window; a click in the window gives them
to it again. Alt-Tab and another workspace let the pointer go too.

`shutdown` and `reboot` (chapter 13) do the same from the shell:
`init` ends the session first, then turns the machine off or restarts
it.

## 10.18 When nobody is there: the Labyrinth

After 10 minutes without a key or the mouse, the screen goes dark and a
labyrinth builds itself around the Minotaur. Ariadne's thread comes in
from the edge, tries the corridors, winds back from the dead ends, and
finds him. Then all crumbles, and another labyrinth begins, never the
same. After 20 minutes the screen goes off.

![Figure 10-8. The Labyrinth](../screenshots/screensaver.png)

*Figure 10-8. The Labyrinth, and Ariadne's thread.*

Any key or the mouse brings the session back as it was; that key is not
typed in your window. While a window has the whole screen (a video, a
game), neither comes.

```
mynos:/home/user$ screensaver 5 15      the Labyrinth after 5 minutes, off after 15
mynos:/home/user$ screensaver off       neither
mynos:/home/user$ screensaver           the Labyrinth, now
```

It is for the graphical session only: the text console stays on. If the
first user has a password (`user password`), who comes back has to give
it: the first key, or the mouse, shows the names and asks it (10.19).
Without one nothing is locked: whoever moves the mouse has the session.

## 10.19 A desktop for somebody else

The screen is the first user's. Another user (6.14) who types `gui` in their ssh
session gets a desktop of their own, on no screen: it is seen from another
computer, while yours goes on in front of you.

```
ale@computer:~$ ssh ale@MYNOS
  mynos:/home/user$ gui
  Your desktop is on this machine's port 5901, for you only. From yours:
    ssh -L 5901:127.0.0.1:5901 ale@THIS-MACHINE
  and, while that is open, a VNC viewer on 127.0.0.1:5901. It stays when you leave: gui stop ends it.
```

`gui 1920x1080` chooses its size. Nobody else's ssh, nor program, reaches that port.

**At the same screen.** Ctrl-Alt-Home, or **Switch user** in the MyNOS menu (there
once you have added somebody), asks who is there. Choose a name with the arrows, type
the password, Enter: that person's desktop has the screen, and yours goes on
behind, as you left it. The same key, or **Switch user** in that desktop's menu,
gives it back to you, with your password. It
is also how to lock the screen: set yourself a password first (`user password`).
