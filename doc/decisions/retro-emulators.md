# Decision: home computers of the 1980s, emulated, and emulators as services

- **Issue:** mynos-0bj
- **Date:** 2026-11-27
- **Status:** accepted (2026-11-27). Done: the ZX Spectrum 48K
  (`zxspectrum` 1.0, with GLAZX), camlboy on emu/1 (1.2), the manual's
  chapter 25; section 11 has the results. Then (2026-11-27) Snake for
  the Spectrum, the games moved into the emulators' packages, and the
  MSX1 (`msx` 1.0, C-BIOS and Westen House; mynos-0bj.3).

## What it is for

MyNOS has a Game Boy, `camlboy`. The owner would like the home computers
of the 1980s too: the ZX Spectrum, the MSX, the Commodore 64. And with
MyNOS's factor, as Studio has it: an emulator that is not only a window
but a citizen of the system, a typed service that a script, the Services
window, the agent and the tests can ask what the machine is doing, and
make it do things.

## What exists

Searched on 2026-11-27. In OCaml, for these three machines, nothing to
port:

- **Z80** (Spectrum, MSX): no core in OCaml. The good ones are in C (the
  "Z80" library of redcode, FUSE's), Rust, C#, Go, JavaScript, Erlang.
- **6502/6510** (C64): `6502-ml` (Virgile Robles, MIT, about 1,100 lines,
  github.com/Firobe/6502-ml), written for `nes-ml`, a NES in OCaml. It
  passes Klaus Dormann's functional tests and nestest, with exact cycle
  counts, unofficial instructions too. A functor over the memory map. It
  needs `stdint` (C stubs) and the ppx `stdint-literals`: to be replaced
  by `int` and masks, as `Bigstringaf` was replaced in CAMLBOY.
- **The C64's chips** (VIC-II, SID, CIA), **the Spectrum's ULA**, **the
  MSX's TMS9918A**: nothing in OCaml.
- In OCaml there are consoles only: CAMLBOY, Goodboy (Game Boy),
  `nes-ml`, a few CHIP-8.

So the emulators are written for MyNOS, MIT, as `apu.ml` was.

## Choices

### 1. The order: Spectrum, MSX, then perhaps the C64

| Machine | Parts | Lines (estimated) |
|---|---|---|
| ZX Spectrum 48K | Z80 (~1,800), ULA (~400), `.sna`/`.z80` and `.tap` with a trap (~300) | ~2,700 |
| + 128K | paging, AY-3-8912 (~350) | +350 |
| MSX1 (the Z80 written) | TMS9918A (~800), the AY (shared), PPI and slots (~250), MegaROM mappers (~350) | ~1,500 |
| C64, line by line | 6502-ml without stdint, VIC-II by lines (~1,300), two CIAs (~500), a simpler SID (~600), PLA (~200), `.prg`, `.crt`, `.d64` by a KERNAL trap (~500) | ~3,500 |

CAMLBOY, for scale: 4,170 lines, of which the CPU 479, the GPU 386, the
APU (MyNOS's) 384.

The Spectrum first: the simplest machine, a ROM that may be shipped,
plenty of free homebrew. The MSX next: it shares the Z80 and the AY. The
C64 last, if at all: the largest, its ROMs cannot be shipped (section 3),
and its speed in bytecode is the open question (section 9).

### 2. Shared code: `packages/retro`

`z80.ml`, `z80_disasm.ml`, later `ay8910.ml`, the protocol
`emu_proto.ml` (section 5) and `emu_service.ml`, the service's thread
and its queue (section 6), in `packages/retro`; each machine's package
lists them in its `spec`, as `camlboy` lists `third_party/camlboy/src`.
Pure OCaml: `int` and `Bytes`, no C stubs, no `stdint`, no `Bigstringaf`,
since the runtime is the bytecode one and packages are compiled inside
MyNOS when their bytecode does not match. Bytes are masked
(`land 0xFF`), never left to overflow: integers are 31 bits on the i386,
63 on x86-64 and AArch64.

The Z80 runs an instruction at a time and returns its T-states (the
cheapest model in bytecode); memory and ports through a record of
closures (`read`, `write`, `input`, `output`), which the MSX's slots
need and which costs the Spectrum a `Bytes.unsafe_get`. The undocumented
flags (bits 3 and 5) and MEMPTR as FUSE has them; the flag tables
precomputed. `set_bus` lets the machine swap the bus for one that checks
watchpoints, only while there are some (section 6).

### 3. ROMs: what may be shipped

- **Spectrum**: Amstrad allows the ROMs to be distributed, keeping their
  copyright, not to be sold nor put in hardware. The 48K ROM goes in the
  package with Amstrad's text: "Amstrad have kindly given their
  permission for the redistribution of their copyrighted material but
  retain that copyright".
- **MSX**: C-BIOS (BSD 2-clause), written from scratch, made to be
  shipped with emulators. It runs cartridges only: no BASIC, no tape, no
  disk. Enough for most MSX1 games, homebrew included.
- **C64**: Commodore's ROMs may not be shipped. The MEGA65's Open ROMs
  (GPLv3, a clean-room reimplementation) can be, as a separate file, with
  less compatibility; or the user puts their own in `/disk`.

### 4. The Spectrum, as a package

`packages/zxspectrum`: `ula`, `keyboard`, `beeper`, `tape`, `snapshot`,
`spectrum`, and `zxspectrum_main.ml` on the model of `camlboy_main.ml`
(a window of 640 x 480 and a status line, 50 frames a second, the sound
from a thread, off by default and turned off by itself below 50 frames
a second; Page Up pauses, Page Down the sound, Escape quits: P and M
are Spectrum keys). Frames of 69,888
T-states, the interrupt at the start, no memory contention (later, if a
game needs it; done 2026-12-31, mynos-frmu: every cycle of the Z80 timed
as FUSE's, the ULA's delays on the 48K and the 128K). `.tap` loaded through a trap on LD-BYTES (0x0556):
instant. The game, a package of data as `tobutobugirl`: GLAZX (Eugeny
Novikov, 2019, MIT), two players at one keyboard, which exercises keys
held together. (Changed afterwards, 2026-11-27: the test games come in
the emulator's package, `games/`, named without a path, `zxspectrum
glazx`; a user's own ROMs and tapes in `/disk/roms/<machine>/`, each
README naming the proprietary ROMs a machine can use. The MSX comes
with C-BIOS and one game.)

Keys: Shift and a letter give CAPS SHIFT and the letter, Ctrl and a letter
SYMBOL SHIFT and the letter. Shift or Ctrl alone do not reach a window
(the console reports only keys that type something); some games use CAPS
or SYMBOL alone. Left for later: it would be a change to `consoled` (the
kitty protocol has codes for modifiers), not to the package. Through
"emu/1" they can be pressed alone already.

### 5. The emulators are services: "emu/1"

One protocol for every emulator (Spectrum, MSX, C64, and `camlboy`
adapted), so that what uses one uses them all; only what `info` says
changes. Each registers `<machine><pid>` (`zx<pid>`, `msx<pid>`,
`camlboy<pid>`), as Studio registers `studio<pid>`; `Emu_proto.find
"zx"` lists the names made of the prefix and digits only (`zx1234`,
not `zxspectrum`). Made with `Ipc.Make`, so it describes itself.

Requests that only read (`safe`):

- `info`: the machine, its ROM, what is loaded, the frame, frames a
  second, paused or not.
- `regs`: the CPU's registers.
- `peek space addr len`: memory; `space` is `"cpu"` (as the CPU sees
  it), `"ram"`, `"vram"` (the MSX's VDP), `"rom"`.
- `disasm addr n`: `n` instructions from `addr`.
- `screen_text`: the screen as text. The Spectrum: each 8 x 8 cell
  compared with the ROM's font (0x3D00), inverse cells too, `?` for the
  others; the MSX in its text modes: the name table. A model that reads
  only text sees the screen.
- `screenshot`: the screen as a PNG in `/tmp`, named after the
  service and the frame (`zx1234-5000.png`), which `view` opens: its
  path. The caller chooses no path: a safe request, which the agent asks
  without confirming, must not be able to overwrite a file.

Requests that change things (confirmed first when the agent asks them):

- `pause`, `resume`, `step n` (instructions), `frames n`. `step` and
  `frames` pause a running machine first, then advance it; `frames` runs
  as fast as it can, not waiting for the clock (in a window or
  headless), so that tests stay quick.
- `break`, `unbreak`, `breaks`: on the PC (the fetch of an
  instruction's opcode), and watchpoints on reads or writes of memory
  (the CPU's reads: not its fetches of instructions).
- `wait timeout`: returns when a breakpoint is hit or the machine
  pauses; at once, `Paused pc`, if it is paused. One connection per
  call, so a call that waits costs nothing.
- `keys`: a sequence of the machine's keys, each group held for some
  frames, in a small notation: groups separated by spaces, names joined
  by `+`, held 2 frames unless `:n` says (`"CS+0:5"`); on the Spectrum
  `"P 2 SS+K 2 ENTER"` types `PRINT 2+2`; it returns once the last
  key is let go, so that what follows (`screen_text`) sees its effect;
  an error ("paused") at once if the machine is paused, whose keys would
  never be let go.
- `poke`, `load` (tape, snapshot, cartridge), `save_state`, `load_state`
  (on the Spectrum the native `.z80` and `.sna`), `reset`.
- Added for Zeta's tools (2026-11-30, bd mynos-3rsx.8; numbers 20 to 23,
  after the others, so a client of before still talks to them):
  `debug_text`, what the program printed on the machine's debug port
  since the last call (an MSX's openMSX debugdevice, ports 0x2E/0x2F;
  "" on the Spectrum); `cycles`, the T-states since the start;
  `profile n`, n frames run with each instruction's T-states summed by
  its address (the time in halt at -1), breakpoints not looked at;
  `queue_keys`, as `keys` but answered at once and allowed when paused,
  so that the next `frames` play them from a known frame (a test's
  keys). camlboy answers them with an error, but `debug_text` ("").

Breakpoints hit and media loaded are marked in the recording
(`Tracer.mark`): the recordings window shows them on the timeline.

No `type` of free text for now: on the 48K a BASIC command is entered
as a keyword (P in K mode is PRINT), so typing "PRINT" letter by letter
does not mean PRINT. A translation from text to keys can come later.

### 6. How the service lives beside the emulation

- **A thread, not a domain.** The lesson of 2026-11-22 (JOURNAL: "A
  second domain slowed camlboy by a tenth"): a domain that waits slows
  every minor collection of the emulator. The service waits on IPC: it
  is a `Thread`.
- **A queue, done between frames.** The service's thread puts each
  request in a queue; the emulation loop does them at the end of a frame,
  or when it stops at a breakpoint, and answers. No lock in the loop that
  runs the CPU; the machine's state is never seen half-way through an
  instruction; a request waits at most a frame (20 ms). The thread does
  not use `Ipc.Make`'s `serve`, which answers one request at a time
  before taking the next (a `wait` would hold every other caller): it
  listens, decodes (`decode`), and queues the request with its channel;
  the loop answers on the channel (`reply`), at once, or later for
  `wait` and `keys`. The loop looks at the queue once a frame through an
  `Atomic.t` (the cost of a field read, and right with any number of
  domains); the lock only when there is something. The thread and the
  queue are the same for every machine: `emu_service.ml`.
- **Two loops.** `run_fast` checks nothing per instruction; `run_checked`
  checks the PC against the breakpoints before each one, and the bus
  that checks watchpoints is put in only while there are watchpoints. An
  emulator whose service is idle runs as fast as one without: to be
  measured.
- **The bus.** The Z80's has `fetch` (an opcode's read, the M1 cycle)
  apart from `read`: the watchpoints on reads look at `read` only (the
  instructions' fetches are the breakpoints'), and the machines that
  need it (contention, paging on M1) can tell them apart. On the
  Spectrum, `fetch` is `read`.

### 7. What the services give, and what they make possible

Because `Ipc.Make` services describe themselves, the emulator gets, for
the price of the protocol:

- **A debugger with a window, unwritten.** The Services window makes a
  form for any request of any typed service from its description:
  registers, memory, disassembly, breakpoints, steps, all there.
- **Scripts.** `sh`, the OCaml toplevel or a program call `zx<pid>` as
  any service: load a tape, run a thousand frames, read the screen.
- **The agent.** `Tools` turns the description into a model's tools; the
  agent uses the emulator as it uses Studio, the requests that change
  things confirmed first. "Load the game, reach the first level, tell me
  how many lives it gives": with `peek` and watchpoints it can find where
  the lives are kept, as players once looked for their POKEs.
- **Tests of the emulators themselves, through the service.** Boot the
  Spectrum, send `"P 2 SS+K 2 ENTER"`, find `4` in `screen_text`,
  rather than by looking at a window. (zexdoc and zexall run elsewhere,
  as native code on the host: section 8.)
- **Retro development inside MyNOS.** Write in Studio, run in the
  emulator, debug with breakpoints and `disasm`; an assembler (Z80, 6502)
  is the missing piece, for later.
- **The recorder.** Breakpoints and loads among the system's calls, on
  one timeline.

### 8. Tests

- The Z80: zexdoc and zexall as CP/M programs (a trap on BDOS 0x0005,
  C = 2 and C = 9, the end at 0x0000), run on the host
  (`tests/z80/run.sh zex`): as bytecode in the dev container, since no
  native compiler is there (about 24 minutes each); FUSE's tests,
  registers, memory and T-states instruction by instruction.
- The Spectrum through "emu/1": the test of section 7, in the suite.
  For it, and for scripts, `zxspectrum --headless`: the machine and its
  service without a window, 50 frames a second by the clock.
- A JOURNAL entry with the results.

### 9. Speed

Measured (`packages/zxspectrum/MYNOS.md`): the Spectrum makes about 300
frames a second in bytecode on the host, about 330 in MyNOS under QEMU
with KVM, 10 without it (a fifth of the 50 it needs, not the third
expected); an idle service costs nothing measurable.

Expected beforehand: CAMLBOY, in bytecode: 360 frames a second on the host, 357 inside MyNOS
under QEMU with KVM, 18 without KVM; the Game Boy needs 60, at 4.19 MHz.
The Spectrum's and the MSX's Z80 run at about 3.5 MHz, with simpler
video: the same margin is expected, full speed under KVM, about a third
of it without. The C64 is the risk: a VIC-II and a SID stepped cycle by
cycle could leave only two or three times real time even with KVM; a
VIC-II drawn line by line is the choice for bytecode. The figures to be
measured and written in the package's `MYNOS.md`, as for `camlboy`.

### 10. Branches

The emulators are packages: user space only, on `Ipc`, `Gui`, `Sound`,
`Tracer` and threads, which `main` (version 1, the book's) and `next`
(version 2) both have. Packages land on `main` and reach `next` when
`main` is merged into it (as `sysmonitor` 1.1 and `utils` 1.2 did).
The Spectrum went so: a branch `retro` from `main`, merged into `main`
when it and its tests were done, then `main` into `next`. Since then
(2026-11-27) the applications have a branch of their own, `apps` (its
worktree `../mynos-apps`): the emulators' work is on `retro`, merged
into `apps`; `apps` goes into `main`, and `main` into `next`, as
someone decides. On `next`
they must also build and run on x86-64 and AArch64 (section 2: masks,
not overflow); without KVM, as on a Raspberry Pi, expect a third of the
speed or less.

### 11. Results (2026-11-27)

- **The Z80** (`packages/retro/z80.ml`, about 900 lines): FUSE's 1356
  tests, zexdoc and zexall (67 of 67 each, 24 minutes each in bytecode)
  all passed; the one bug they found was a table entry (`overflow_sub`).
  FUSE's Q (SCF and CCF's undocumented bits) and its handling of a
  prefix that touches no index register are followed.
- **The Spectrum**: GLAZX loads at once and plays at 50 frames a second
  under KVM; the suite drives it through emu/1 (lane c): the ROM's
  message read, PRINT 2+2 typed and its 4 read back, breakpoints,
  watchpoints, waits, a state saved and loaded, on the i386, x86-64 and
  AArch64.
- **emu/1** served by camlboy too (1.2): what a Game Boy cannot give
  answers an error; the suite drives it after the Spectrum.
- **Changes to this decision while doing it**: `keys`'s frames are
  written `:n` (a number after a group would have been a digit key);
  Page Up and Page Down pause and sound the Spectrum (P and M are its
  keys); the sound goes off below 45 frames a second, not 50; zexall
  ran as bytecode (no native compiler in the containers).

### 12. The MSX1 (2026-11-27)

`packages/msx`: the TMS9918A (`vdp.ml`: four modes, sprites with their
fifth-on-a-line and collision flags, the picture drawn whole at the
frame's end), the cartridges (`cartridge.ml`: plain ROMs where their
"AB" says, MegaROMs Konami, Konami SCC, ASCII8 and ASCII16, guessed from
their code's `LD (nnnn),A`), the keyboard's matrix, the machine
(`msx.ml`: slots 0 BIOS, 1 cartridge, 3 RAM, as C-BIOS's openMSX
configuration; eight blocks of 8 KB the bus reads at once, worked out
again when a slot or a bank changes). In `packages/retro`: the AY-3-8910
(`ay8910.ml`, for the Spectrum 128K too) and `emu_frontend.ml`, the
window, emu/1's service and the command line made generic, which `msx`
uses, and `zxspectrum` too since 1.2 (it came from its main).

C-BIOS 0.29a (BSD) is the BIOS; a real MSX1's, if the user has one, in
`/disk/roms/msx/msx1.rom`. The game: Westen House (Apache 2.0, a 48 KB
cartridge). Results: C-BIOS and the game run at once; about 210 frames
a second under KVM, 600 in bytecode on the host without the picture, 7
without KVM; emu/1's test in the suite (lane c) and `tests/msx/run.sh`
on the host (the VDP's ports, the mappers on made-up MegaROMs, the PSG's
pitch, C-BIOS's message, a state). Not done then: the SCC's sound (14),
the cassette, disks.

### 13. The MSX2 (2026-11-27)

The same package (`msx` 2.0, command `msx2`), the same machine with a
SUB-ROM given (mynos-ccb). Done in two steps:

1. The VDP drawn a line at a time as the beam reaches it, for the MSX1
   too (the same pictures, and now split screens): the machine calls
   `Vdp.line` at each of the frame's 262 lines; the frame's interrupt
   at the picture's end. Without a window the lines are not drawn (only
   the sprites' status), the picture made when asked: a headless
   emulator runs as fast as before. `Emu_frontend` got a horizontal
   scale (1 for the MSX2's 512 columns) and `set_draw`.
2. The V9938 in the same `vdp.ml` (a flag): 128 KB of VRAM, the
   palette, registers 0-46 and status 0-9, the modes up to SCREEN 8 and
   text of 80 columns, sprites of mode 2 (eight a line, a colour a line,
   CC, IC, EC), 212 lines, register 23's scroll, register 19's line
   interrupt; the command engine (`vdp_cmd.ml`), every command done at
   once, HMMC, LMMC and LMCM a unit at a time with TR. The machine:
   slot 3 expanded (0xFFFF), the SUB-ROM in 3-0, a memory mapper of 512
   KB in 3-2 (ports 0xFC-0xFF), the RP5C01 clock (`rtc.ml`, ports
   0xB4-0xB5), as openMSX's C-BIOS MSX2.

C-BIOS 0.29a's MSX2 ROMs come with it; a real MSX2's main ROM and
SUB-ROM, if the user has them, in `/disk/roms/msx/msx2.rom` and
`msx2ext.rom`. The test game: the owner's Robotron (SCREEN 4, sprites
of mode 2), compared with openMSX's pictures of the same frames on the
host; not in the package yet (the owner decides). Results: C-BIOS's
MSX2 and Robotron run; 164 frames a second under KVM (the MSX1 212);
host tests of the palette, HMMV, LMMV, HMMC, the line interrupt, C-BIOS
and Robotron. Not done: the commands' speed, interlace, register 18,
the VRAM's interleaving in SCREEN 7 and 8, the MSX2+.

### 14. The SCC (2026-11-28)

`msx` 2.1 (mynos-0sc8): Konami's SCC, the sound chip of Konami SCC
MegaROMs, whose banks were already emulated. `scc.ml`: five channels,
each a waveform of 32 signed samples stepped every f + 1 clocks of the
CPU's (channels 4 and 5 share one), a volume of 16 levels; its registers
at 0x9800 while the bank at 0x8000 is 0x3F. As the PSG, a frame's writes
kept with their T-states and the samples made at the frame's end, each a
channel's exact mean over the sample's time; added to the PSG's. Reads
there go through an image of the 8 KB block (the bank, then the SCC's 2
KB), so the bus's reads stay a lookup. A state of version 2 keeps the
SCC (version 1 is read too). Checked with openMSX: two made-up MegaROMs
(the same square on the SCC, a tone on the PSG) recorded by openMSX give
the pitch (f + 1: 1119 Hz for f = 99) and the loudness against the PSG
(0.795 in RMS), which `tests/msx` checks. Not done: the SCC+ (SCC-I),
the deformation register.

### 15. The V9938 finished: the commands' time, PAL, register 18, interlace, SCREEN 7 and 8's VRAM (2026-12-10)

`msx` 2.5 (mynos-ccb.1-5), what section 13 left undone, each compared
with openMSX 21 on the host, the reference since real MSX2s are not at
hand:

- The commands take their time. `vdp_cmd.ml` runs a command a unit (a
  byte, a pixel) at a time as the machine's T-states go (`Vdp.sync`, at
  each port's access and each line); CE stays set until it ends. A
  unit's VDP cycles (6 to a T-state) depend on the command and on what
  the beam does: the display off or outside the picture's lines, drawing
  them with the sprites off, with them on; a rectangle's row costs 64
  more. The numbers are openMSX's, measured with
  `tests/msx/rom/cmdtime.asm` (a command started at the picture's start,
  CE polled): they are not the old tables blueMSX and openMSX once had
  (LMMM with the sprites on: 153, not 197; YMMM 89 and 122, not 68 and
  125). Every count of that ROM comes within 2% of openMSX's.
- PAL: with register 9's NT a frame is 313 lines (71,364 T-states, 50 a
  second), chosen at each frame's start; `Emu_frontend`'s machines give
  their rate as a function (`hz`), the window and the headless loop
  pace by it.
- S#2's EO changes at each frame (openMSX's: interlace or not); with
  register 9's EO the bitmaps show register 2's page on odd fields and
  the page before it on even ones, and register 13's blinking alternates
  them too: a write of register 13 starts its on time (the even page, or
  text 2's blinking colours), a time of 0 is skipped (openMSX's
  pictures, taken with `screenshot -raw` in a window: without one it
  takes none). Interlace's half-line shift is not drawn: a picture of 212
  lines.
- Register 18 moves the picture: each nibble from -7 to +8 pixels or
  lines (the nibble xor 7, less 7, as openMSX).
- SCREEN 7 and 8 address the VRAM's two banks interleaved (bit 0 of an
  address the bank): the CPU's accesses, the picture, the sprites and the
  commands in those modes; the VRAM is kept as the chip's, so a picture
  written in one mode shows in another as on an MSX2. A state of msx 2.6
  (the VRAM as the CPU saw it) is converted when it is read.
- `tests/msx/rom` (sjasmplus): test ROMs whose results `openmsx.sh` takes
  from openMSX (`NAME.expect`, kept); `tests/msx/msxtest.ml` runs them on
  msx's MSX2 and compares. `vdp.rom` runs in lane c too, through emu/1
  (`emutest_msx.byte msx2`).
- What it cost: three of Zeta's recorded MSX2 plays relied on instant
  commands. Two are kept off until they are found again (mynos-qe3k).
  landfall's Descent was slower than its original (65 frames from its
  enter to its first update on openMSX, msxdsl's 53): its cells are now
  unpacked, as msxdsl's (Zeta's image option `raw`), and the scenario
  keeps Zeta's own result (mynos-eohz). A recording made on the
  emulator holds only as long as the emulator's timing does.

## Not now

The 128K (its AY is written, with the MSX); memory
contention (done since: 2026-12-31); Shift and Ctrl alone in windows; the C64 cycle by cycle, its 1541 drive emulated; a `type`
of free text with BASIC's keywords; an assembler.
