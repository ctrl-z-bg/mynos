# Decision: the display over the network

- **Issues:** mynos-c9g3 (the epic), .1 (sshd's forwarding), .2 (displayd's
  viewers), .3 (vncd), .4 (the browser), .5 (remote windows), .6 (only the
  tiles that changed)
- **Date:** 2026-12-01
- **Status:** accepted by the owner (2026-12-01: "Mi va bene partire da
  vncd. Ma forse possiamo prima aggiungere port forwarding al nostro
  sshd"; vncd for SSH's tunnel first, "va bene così, procedi pure");
  .1-.6 implemented: the three roads are built.

## What it is for

MyNOS's screen, keyboard and mouse from another machine: a Raspberry
Pi 400 without a monitor driven from a PC, MyNOS in QEMU from a phone,
a session shown to a class; and screenshots on real hardware, where no
QEMU monitor takes them.

## The roads (2026-12-01)

1. **A VNC server**, vncd: any client, the screen as displayd composes it.
   Chosen first.
2. **A viewer in the browser**, served by httpd (WebSocket, or noVNC in
   front of vncd): nothing to install. After 1 (mynos-c9g3.4). Built
   (2026-12-01): `/screen`, a page of our own (an RFB client of about 250
   lines, one file on the RAM disk, which has no folders for noVNC's
   modules), over `/screen/ws`, a WebSocket httpd joins to vncd (SHA-1
   and base64 for the handshake, in OCaml, Int32 for the i386). Allowed
   as httpd's writes (QEMU's host, `httpd -w`) and to 127.0.0.1 (an
   `ssh -L` to httpd); Host and Origin must name the server.
3. **Remote windows**, display/1 over the network (X11's way): a program
   opens a window on another MyNOS. Built (2026-12-02, mynos-c9g3.5 by
   mynos-3vfk.3, phase 2 of doc/decisions/remote-ipc.md): the program is
   started with `MYNOS_DISPLAY=MACHINE/display`, its display/1 crosses
   ipcd over SSH, and its pixels go by value (display/1's `attach_copy`,
   `put`, `resize_copy`: the 16 x 16 tiles that changed since the last
   `damage`). The machine that shows exports `display windows`: its
   windows only, not its screen. Manual 9 ("Windows on another machine's
   screen"), doc/guides/remote-ipc.md section 6, lane h's wintest.

## Choices

- **Security through SSH.** VNC's own authentication is weak (DES, eight
  characters) and its traffic clear. vncd accepts connections from
  127.0.0.1 only; another machine comes through `ssh -L`, which sshd
  forwards since nettools 1.1 (direct-tcpip, to MyNOS itself by default).
  The login and the encryption are SSH's; vncd offers the security type
  None. `-a ADDRESS` admits one more address with no password, for QEMU's
  host (10.0.2.2, through QEMU's forwarding: the tests). A password for
  the local network (VNC authentication) is for later.
- **Not any program of this machine** (mynos-ljp7, 2026-12-24). 127.0.0.1
  is every local program's address too: one could connect, or ask httpd's
  `/screen/ws`, and press Allow in the Approvals window. netd knows both
  ends of such a connection: `peers` (net/1, 24) gives the processes at the
  other one. vncd takes nettools (sshd) and httpd, httpd takes nettools, a
  person's (`mynos_notPersons`). Considered: a password kept in a file, which the
  same programs could read, or people would have to type.
- **displayd gives viewers** (display/1, cases 16-21, doc/decisions/
  gui.md): the composed picture by rectangles that changed, keys in the
  console's raw format, the pointer absolute. Anyone may open one to
  look; with input, vncd only, started by a person (mynos-ljp7); the
  top bar says SHARED or REMOTE.
- **Keys as MyNOS's keyboard types them.** X11's keysyms become what
  consoled sends in raw mode: the scan code (set 1, US positions; the
  grey keys E0), then the text (Return \r, BackSpace 0x7F, control
  characters with Ctrl, VT100 sequences, Shift with the arrows), and on
  release the scan code with 0x80 and the release of the text the press
  sent. Games and emulators that read scan codes get theirs; F1-F12 and
  the modifiers alone send scan codes only, as the keyboard does.
- **Raw pixels**, in the client's pixel format (true colour: 32 bits,
  16, 8; Int32 where an int of 31 bits is too small); updates only of
  what changed, as RFB's incremental requests ask; DesktopSize when the
  session restarts at another size. One client at a time.
- **Only the tiles that differ** (2026-12-01, mynos-c9g3.6). Measured
  first: a pointer moved over a window sent 800 KB (the window draws
  itself again whole on a mouse event), 1.1 s on QEMU's NE2000 (about
  0.75 MB/s), 2 s through SSH (sshd's cipher in bytecode, about 1 MB/s);
  virtio, 0.07 s direct. vncd now keeps a copy of what the client has
  and sends the 16x16 tiles of a composed rectangle that differ from it,
  runs merged: twenty pointer moves, 174 KB in all.
- **The client's cursor** (RFB's Cursor pseudo-encoding): displayd gives
  the pointer's shape and leaves the pointer out of that viewer's frames
  (display/1's `own_pointer`: what the pointer covers, kept as it draws
  it); the client draws it where its mouse is, at once.

## Tests

tests/vnc/rfbtest.py, an RFB client of the standard library, in lane c:
the handshake, the screen, a Terminal opened with the pointer, keys typed
into tests/keys' window, a 16-bit format. By hand: the same through `ssh
-L` and nettools' sshd (a direct connection refused).

## Not yet

- Compression (ZRLE, Tight; Hextile or RRE for flat areas), the
  clipboard, the text console (vncd serves the graphical session only).
- sshd's cipher in native code (64 bits: `pkg optimize nettools`).
- VNC's password for the local network; macOS's Screen Sharing wants one.
- Remote windows (road 3; doc/decisions/remote-ipc.md, phase 2):
  - the pointer's shape, the clipboard (a program uses its own machine's
    `clipboard`; nothing sends it to the display's), the sound (sound/1's
    shared ring does not cross the bridge);
  - speed: raw pixels, a whole 640 x 480 window about 1.2 MB, a second
    through SSH in bytecode;
  - a window lives on one display: it is not moved to another once open
    (the program starts again with another `MYNOS_DISPLAY`), nor shown on
    two;
  - input only from the machine that shows it, and its events do not say
    whose they are: two people in one window, each from their own
    machine, needs the window on two displays and their events merged,
    with the seat in each event (the idea "a quattro mani", 2026-12-09).
    Today two people share a whole screen through vncd or the viewers,
    one pointer between them.
