# zxspectrum

A ZX Spectrum 48K or 128K, in a window: MyNOS's own emulator, written in
OCaml (MIT), with the Spectrum's ROMs (Amstrad's permission:
ROM-LICENSE).

```
mynos:/home/user$ pkg install zxspectrum
mynos:/home/user$ zxspectrum glazx             a game that comes with it
mynos:/home/user$ zxspectrum ~/roms/zx/game.tap
mynos:/home/user$ zx128 ~/roms/zx/game.z80 a 128K
```

**The 128K** (`zx128`, or `zxspectrum --128`): its two ROMs (the menu,
128 BASIC, 48 BASIC), its eight banks of RAM paged at 0xC000 and its
second screen (port 0x7FFD), the AY sound chip (ports 0xFFFD and 0xBFFD,
mixed with the beeper), frames of 70,908 T-states. Its service is
`zx128<pid>`. A tape loads through the menu's Tape Loader; snapshots of a
128K (`.z80`) and of a 48K load. The +2 and +3 are not emulated.

**ULAplus** (2026-12-31, mynos-4zav.10; zxspectrum 1.17): a program's 64 colours (ports
0xBF3B and 0xFF3B, four tables of 8 inks and 8 papers chosen by FLASH and
BRIGHT, each colour G3 R3 B2) shown when it turns the palette on; a reset
or a snapshot loaded turns it off. Zeta's `palette` writes them.

**Contention, as on the machines** (2026-12-31, mynos-frmu): while the ULA
draws the picture, the CPU waits on 0x4000-0x7FFF (the 128K's banks 1, 3,
5 and 7 at 0xC000 too) and on the ULA's ports, cycle by cycle as FUSE
times it: a program running there, or a loader's loop, takes as long as
on a real Spectrum. `tests/z80/contention.ml` checks it against FUSE's
own counts.

**Games that come with it** (in `/usr/local/pkg/zxspectrum/games`, named
without their extension): `glazx`, GLAZX (Eugeny Novikov, 2019, MIT), an
arcade duel for two at one keyboard (W A S D and F; I J K L and O); `snake`, Snake (David Crespo, 2020, MIT), for one player (1 to 9
the speed, Enter, then W A S D). Their licences and notes are beside
them.

**Other games and ROMs.** Nothing proprietary is needed: the Spectrum's
ROM comes with the package (Amstrad allows it to be given with an
emulator: `ROM-LICENSE`). Tapes (`.tap`) and snapshots (`.z80`, `.sna`,
of a 48K; `.z80` of a 128K for `zx128`) of your own: copy them to `~/roms/zx/` (not into
`/usr/local/pkg/zxspectrum`, which `pkg` empties when it updates the
package) and give the path. Many free ones are on
https://spectrumcomputing.co.uk; `.tzx` tapes are not read.

A `.tap` loads at once (its blocks given to the ROM's loader), after the
machine has typed `LOAD ""` itself; `.sna` and `.z80` snapshots (48K)
load as they are. Without a file, the Spectrum's BASIC: `P` in K mode is
`PRINT`, as on the machine.

**Keys.** Letters, digits, Enter, Space; Shift and a letter: CAPS SHIFT
and it; Ctrl and a letter: SYMBOL SHIFT and it; the punctuation the
Spectrum has, typed as on a PC (`"`, `:`, `+`...), as SYMBOL SHIFT and
its key; Backspace: DELETE; the arrows: CAPS SHIFT and 5 to 8. Several
keys at once, held as long as they are held. F2 opens the poke screen
(below), Page Up pauses, Page Down turns the sound on and off (off at
the start), Escape quits.

**Pokes.** A game's cheats, from a .POK file beside it (`GAME.pok` for
`GAME.z80` or `GAME.tap`: the format of Fuse and other emulators; Zeta's
`zt build` writes one for a game that declares `cheat`s). F2 lists
them over the picture, the machine still: Up and Down choose one, Enter
or Space switches it on or off (a value it asks for typed, then Enter),
F2 or Escape goes back to the game. A cheat that is on is held: poked
again after each frame, so a counter it fills stays full. A poke into a
128K's paged bank (above 0xBFFF) is left out.

**The manual.** A game's manual beside it (`GAME-manual.pdf` or
`GAME.pdf`: zeta's Knossos has one) adds Manual... to the Machine menu,
which opens it in the PDF reader (the pdf package; without it, the menu
says to install it). The MSX and CAMLBOY do the same.

**The menu bar and the picture.** Machine: pause, the sound, the pokes, the manual if any,
quit (each with its key). Media: Open... a tape (.tap, .tzx), a snapshot
(.z80, .sna) or a recording (.rzx), from `~/roms/zx` on; the
tape played, stopped, rewound, its block shown in the status line; its
speed, **instant** (the ROM's loads at once, other loaders flat out),
**fast** (every block played as a signal, flat out) or **normal** (at its
true pace: the border's stripes, the sound), F3 going round them; Save
state (a .z80 in `~/roms/zx/states`, named after the game),
Load state...; Record (RZX) and Stop recording (in
`~/roms/zx/recordings`), Play recording...; Reset.

**The Interface 1 and its Microdrives.** Media, Interface 1 (Microdrives)
attaches it (off at first: its ROM takes every RST 8, which some games
do not expect; the machine starts again); opening a cartridge (.mdr,
the format of Fuse and Spectaculator) attaches it too. Microdrive 1 and
2: a cartridge inserted (its changes written back to its file when the
drive stops and on quitting), a new one (blank: `FORMAT "m";1;"name"`
from BASIC; kept in `~/roms/zx/microdrives`), ejected. Then
BASIC's own: `CAT 1`, `SAVE *"m";1;"name"`, `LOAD *"m";1;"name"`. The
Interface 1's ROM (version 2) comes with the package, as Fuse ships it
(ROM-LICENSE).

**The DivIDE.** Media, DivIDE (IDE disk) attaches it (and takes the
Interface 1 off: both take RST 8, and clash on the real machines too); opening a disk
image (.hdf, Fuse's and RealSpectrum's, or a raw .img) does too, as its
master. Its firmware is yours: put ESXDOS's for the DivIDE (ESXIDE.BIN,
8 KB, from esxdos.org) in `~/roms/zx`; the disk then needs
ESXDOS's own folders (BIN, SYS) on its FAT, as on the real thing, and
from BASIC `.ls`, `.cd`, and a game's `.tap` or `.z80` started from it.
The emulator says so when you attach the DivIDE without it; the
firmware is looked for each time the DivIDE is attached. Without the firmware the DivIDE is still there for a program that drives
it itself, but it never maps itself in. Changes go straight to the
image's file; disks are kept in `~/roms/zx/disks`.

**The Spectranet.** Media, Spectranet (network) attaches it (or start
the emulator with `--spectranet`); it takes the Interface 1 and the
DivIDE off, as all three take RST 8. Its sockets are MyNOS's: a program
on the Spectrum connects to and listens on the network as MyNOS does,
and the card gets MyNOS's own address when its firmware asks by DHCP.
Its firmware is yours, put in by its own installer as on the real card:
build `installer.tap` from github.com/spectrumero/spectranet (make in
its `installer` folder), open it from the Media menu (the emulator
types `LOAD "" CODE`), then type `RANDOMIZE USR 27000`. The flash is
kept in `~/roms/zx/spectranet.flash`; the next reset starts
the Spectranet (its banner, its address), and its BASIC commands work:
`%connect #4,"host",port`, `PRINT #4;...`, `%close #4`. **F5** is the
NMI button (`NMI` through emu/1): the Spectranet's own menu. After an
install its settings are blank (an address of all ones); choose
Configure network settings (A), then A and Y to use DHCP, and I to save:
from the next reset it asks, and gets MyNOS's address. Not yet: its
state in saved snapshots.

Video: the picture's look,
**Crisp** (the pixels as they are), **Television: scanlines** (dark rows
between the lines, light, medium or dark, and a little softness across),
**Television: glowing scanlines** (the same, bright lines glowing over
their gaps as on a tube: a copy of the picture laid over them, opaque
as it is bright), **Television tube** strong, classic or soft (the scanlines made by the
beam itself: bright colours close their gaps as on a tube; strong the
most visible and the darkest, soft the brightest) or **LCD** (a grid
between the pixels); its size, 2, 3 or 4 times (the window's, from the
next start; a television's or an LCD's look needs 3 or more); and
Adjust... (F4), the looks' numbers in the status line: Up and Down a
setting (the brightness, the scanlines' width, the softness across, the
LCD's grid), Left and Right its value, seen at once on the game; F4 or
Escape closes. The looks are the display's own work (enlarged, softened
and overlaid: on a Raspberry Pi its display controller's, the tube's too;
on a PC displayd's). Scanlines show best at 4 times, where the
screen has room. Kept in `~/.zxspectrum.video`. `zxspectrum --crt
GAME` starts with the television's look. The picture is enlarged by the
display (displayd's layers and scaling kernels: on a Raspberry Pi 5 by
its display controller): this version needs MyNOS 2.0.1+1020 or later.

**A game controller** (a USB joystick or pad: MyNOS's `gamepad` service,
hidpadd) is the joystick chosen in the Media menu (or with `--joystick
KIND`), as some games are at odds with one or another: **Kempston** (the
default; port 0x1F answers only with it), **cursor keys** (Protek, AGF:
5 6 7 8, 0 to fire; `cursor`), **Sinclair 1** or **Sinclair 2** (the
Interface 2's: keys 6-0, or 1-5; `sinclair1`, `sinclair2`), or **none**.
Its D-pad or its first stick; buttons 1 and 3 fire, 2 and 4 the second
button (M, Zeta's games' fire2). Zeta's games read the Kempston (and the
cursor keys).

**Sound.** The beeper, through the sound service when there is a sound
card (Page Down turns it on); below 45 frames a second for a few seconds
it turns itself off, and Page Down tries again.

**A service.** Each zxspectrum registers `zx<pid>` and serves emu/1: its
registers, memory, a disassembly, the screen as text or as a PNG; pause,
steps, frames, breakpoints and watchpoints; keys typed; tapes and
snapshots loaded, the state saved. The Services window, scripts and the
agent can use it. `zxspectrum --headless [FILE]`: the machine and its
service without a window.

The picture is composed as the beam goes (2026-12-06): a write to the
screen first draws the cells the beam already fetched, so a picture
changed while the beam passes it tears as on the real machine; the ports
nobody answers read the floating bus (the byte the ULA fetches then).

Not emulated: effects within 8 pixels, turbo
loaders (a tape's blocks reach the machine only through the ROM's loader).
