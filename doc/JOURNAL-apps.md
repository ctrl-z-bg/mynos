# MyNOS applications journal

The engineering diary of MyNOS's applications: the packages
(`packages/`) and the libraries they share (`packages/retro`). Same
format as `doc/JOURNAL.md`: for every non-trivial finding, the symptom,
the diagnosis, the cause, the fix, the lesson. The kernel, the services,
the system's libraries (`mynos-lib`) and the toolchain keep
`doc/JOURNAL.md`; the version 2 line's own work (branch `next`: other
processors, SMP, the Raspberry Pis) `doc/JOURNAL-next.md` there.
Applications land on `main` and reach `next` with its merges; an entry
about a package goes here on either branch.

## 2026-11-27 — A Z80 in OCaml, and a Spectrum as a service

**What was done.** The first of the retro emulators
(doc/decisions/retro-emulators.md): a Z80 in OCaml (`packages/retro/z80.ml`,
int and Bytes only, every byte masked), a 48K Spectrum around it
(`packages/zxspectrum`), and the protocol emu/1, served from a thread
whose requests the emulation loop does between frames.

**The Z80's tests.**
- FUSE's tests (`tests/z80`: 1356 of them, registers, flags, MEMPTR, Q,
  T-states, memory): 1334 passed at the first run; the 22 others were
  SUB, SBC and CP's overflow, from one wrong table (`overflow_sub` with V
  in its places 1 and 5, where FUSE's has 1 and 6). Then all 1356.
- zexdoc and zexall: 67 of 67 each, at the first run, 46.7 billion
  T-states each in 24 minutes of bytecode (the dev container's
  `ocamlrun`, 31-bit ints): 32 MHz of Z80. No native compiler is in the
  containers, nor OCaml on the host: the decision said native code,
  bytecode it was, fast enough.

**Findings.**
- FUSE now models Q (`last_Q`): SCF and CCF take bits 3 and 5 from
  `(Q xor F) or A`, Q being F when the last instruction set the flags,
  0 otherwise. Its tests expect it; the core follows (`setf`).
- FUSE runs an instruction after a DD or FD that uses no index register
  in the same step (its `end_opcode` again): the T-states of the pair,
  R counted twice, no interrupt between; and that second pass resets
  `last_Q`.
- On the i386 an int is 31 bits: the PNG's CRC and Adler (32 bits)
  overflowed; they are Int32 (only screenshots pay).
- The ROM takes a key again only after it has been up for a few
  interrupts: `LOAD ""` typed by emu/1's keys lost its second quote.
  A group that repeats a key of the one before waits six frames.
- The notation of `keys` first read a number after a group as its
  frames; but `"P 2 SS+K 2 ENTER"` must type PRINT 2+2. Frames are
  `:n` now (`CS+0:5`).
- P and M, which the decision gave to pause and sound, are Spectrum
  keys (PRINT; GLAZX's M ends a game): Page Up and Page Down instead.

**Lesson.** A test suite written by another emulator's authors (FUSE's)
finds in seconds what a month of games would: one wrong table entry,
22 failures, all named.

## 2026-11-27 — The Spectrum's sound off at full speed

**Symptom.** GLAZX in a window at 50 frames a second, under KVM: the
status line said "no sound (slow)".

**Cause.** The rule that turns the sound off when the machine is too slow
came from camlboy: below 50 frames a second for two windows of two
seconds. For the Game Boy, at 60, 50 is a margin; for the Spectrum 50 is
its own rate, and a measure of 49.8 (the timer's jitter) counted as slow.
Once off, it stayed off.

**Fix.** Below 45 (nine tenths of 50); Page Down turns it on again even
after it went off by itself.

**Lesson.** A threshold copied from another machine is a fraction of
that machine's rate: write it as one.

## 2026-11-27 — camlboy serves emu/1

**What was done.** The Game Boy gets the protocol the Spectrum has
(`camlboy<pid>`), with `packages/retro`'s service: what drives one drives
the other; `info` says which.

**What a Game Boy could not give.** CAMLBOY keeps its CPU's PC and SP in
a record of its own and its bus behind a functor: four small changes
(MYNOS.md) expose them. Requests the machine has no answer for say so
with an error rather than an empty reply: `screen_text` (no text mode:
`screenshot` instead), `disasm` (no LR35902 disassembler yet), watchpoints
(they would need a bus that checks, inside CAMLBOY's functor), saved
states, `load` of another cartridge (the cartridge's type picks the
emulator's module at start).

**Test.** `tests/emu/emutest_gb.ml`, in the suite after the Spectrum's:
the cartridge's entry read, a breakpoint on the VBlank interrupt's
vector (0x0040) hit by `frames`, buttons, a screenshot, the refusals.

**Lesson.** A protocol shared by machines that cannot all do everything
is honest when a request a machine cannot serve fails with the reason:
a caller (the agent) learns from the error what to ask instead.

## 2026-11-27 — The manual's example of emu/1, three tries

**Symptom.** `hello_zx` (the manual's chapter 25) typed a BASIC line and
RUN, read the screen and stopped the machine at a breakpoint. In MyNOS:
no `hello` on the screen, then `keys` answered "paused".

**Causes.** Two, both in the example, not in the emulator. RUN was typed
as soon as the line's ENTER was let go: the ROM was still putting the
line into the program, and the R was lost (the same keys, run apart in
a test without MyNOS, had frames between them). And the breakpoint was on
the ROM's character printer, which the running program called at once:
the machine stopped before the next `keys` arrived, and `keys` on a
paused machine is an error by design.

**Fix.** Ten frames after a line's ENTER (written in the chapter's
section on keys); the breakpoint on the ROM's keyboard scan, which every
interrupt calls, reached by `resume` and `wait`.

**Lesson.** An example in a manual is a test that nobody runs: this one
runs (built by `tools/build-examples.sh`, its output pasted from MyNOS).

## 2026-11-27 — The games go into the emulators' packages

**Symptom.** Each game was a package of its own (`glazx`,
`tobutobugirl`, then `zxsnake`): a package of a few kilobytes of data and
a command, and the emulator to install first. The index grew by one for
each game, and nothing said where a user's own ROMs should go.

**Decision.** (Cesare's.) The games for trying an emulator come with it:
zxspectrum 1.1 brings GLAZX and Snake, camlboy 1.3 Tobu Tobu Girl, in
the package's `games/`; the emulator takes a name without a path
(`zxspectrum snake`) and, when a name is neither a file nor a game,
says which games it has. The packages `glazx` and `tobutobugirl` are
taken out of the repository's index (`zxsnake` was never published).

**Where a user's files go.** Not into `/disk/pkg/<name>`: `pkg install`
removes that directory before unpacking a new version (`pkg.ml`,
`rm_rf dir`), so a ROM copied there would go at the next update. They go
in `/disk/roms/<machine>/` (`zx`, `gb`, `msx`), and each emulator's
README says which proprietary ROMs it can use: none for the Spectrum
(its ROM may be given away), none for the Game Boy (no boot ROM needed),
for the MSX a real BIOS in place of C-BIOS, for MSX-BASIC.

**How.** `tools/pkg-build.sh`'s EXTRA takes `SOURCE:PATH`, a file put
somewhere in the package other than its top (`games/glazx.tap`): the
sources in `third_party` keep their names and the archive has the
names a user types. The suite's sec_emu starts camlboy by its game's
name, so the lookup is tested.

**Lesson.** Before choosing where a user puts files, read what the
package manager does to its own directories.

## 2026-11-27 — The MSX1, from C-BIOS to Westen House

**What.** `packages/msx`: an MSX1 (the TMS9918A, the AY-3-8910, slots,
cartridges and MegaROMs, the keyboard), with C-BIOS 0.29a and Westen
House; mynos-0bj.3. The Z80 and emu/1 were already there.

**How it went.** C-BIOS started at the first try (its logo in Graphics
II, then its "No cartridge found." in text mode), and so did Westen
House, a 48 KB cartridge whose "AB" is 16 KB in (so its first byte is at
0x0000, over the BIOS's page once the game selects it). Its intro, its
isometric rooms and its sprites showed in the first screenshots. What
came from documents and was right at once: the slots as C-BIOS's own
openMSX configuration puts them (0 BIOS and logo, 1 cartridge, 3 RAM),
the VDP's two-byte writes to 0x99, Graphics II's masks from registers 3
and 4. Westen's `input.asm` says which keys it reads (row 8: the arrows
and Space; row 4: K to R; the joystick through the PSG's register 14),
which the README repeats instead of guessing.

**Speed.** 600 frames a second in bytecode on the host (no picture),
about 210 in MyNOS under KVM, 7 without: the picture is drawn whole each
frame (the ULA redraws only the rows that change); 60 are needed.

**The front end once.** zxspectrum's main (window, sound, emu/1's
requests, `--headless`, `--bench`) was copied, made a functor
(`packages/retro/emu_frontend.ml`) over what a machine gives; `msx` is
the machine and a page of glue. zxspectrum keeps its own copy for now.

**Lesson.** For a machine as documented as the MSX, the work is in the
chips; the parts that make it a MyNOS program were already written.

## 2026-11-27 — A breakpoint on the interrupt's entry was never hit

**Symptom.** emu/1's test of the MSX: `break exec 0x0038`, `frames 3`:
three frames ran, no hit, though the interrupt's handler runs every
frame (a watchpoint on JIFFY, which it counts, was hit).

**Diagnosis.** The machine's step took the interrupt (the Z80 pushes the
PC and jumps to 0x0038) and then ran an instruction, in the same step:
the handler's first, at 0x0038, ran without the PC being looked at.

**Cause.** `one` in `msx.ml`, as in `spectrum.ml` (from which it came),
did both. The Spectrum's test had its breakpoint in the ROM's keyboard
scan (0x02BF), called from the handler, so it never showed there.

**Fix.** An accepted interrupt is a step of its own (its T-states only):
the next step is the handler's first instruction, with its check. In
both machines; the Spectrum's emu/1 test passes as before.

**Lesson.** A step that does two things hides the second from whoever
looks between steps: breakpoints, `step 1`, the recorder.

## 2026-11-27 — The PSG one sample in twelve short

**Symptom.** Westen House's music, with the sound on: 339 samples a
frame where 22050 / 59.92 = 368 were due; a sound stream would run dry
and stutter.

**Diagnosis.** The chip is run in ticks of clock / 8 (223,722 a second,
10.15 a sample). A sample was emitted when its ticks reached 10.15, that
is at the eleventh tick, and the count restarted at 0: each sample took
11 ticks, not 10.15.

**Fix.** The part of the tick past the sample starts the next one (its
mean carried with it); and the half tick a frame leaves (3733.5 ticks)
is carried to the next frame too. 368 samples a frame, and the test's
note of 440.4 Hz (register 0 at 254) measures 440.0.

**Lesson.** Where two rates meet (ticks and samples, T-states and
ticks), carry the remainder; a test that counts the samples finds it.

## 2026-11-27 — zxspectrum onto Emu_frontend; msx's window looked at

**What.** zxspectrum's main (window, sound, emu/1's requests,
`--headless`, `--bench`) was the model `Emu_frontend` was copied from;
it now uses it, as msx does: `zxspectrum_main.ml` is the machine (the
ROM, its keys from a window's) and the functor, 419 lines down to 107.
zxspectrum 1.2.

**One difference found.** emu/1's `reset` emptied `info`'s `loaded` on
the Spectrum (its reset drops the tape) and kept it on the MSX (the
cartridge stays in its slot). The functor did the MSX's; a machine now
says which (`reset_keeps_loaded`).

**msx in a window.** Not seen until now (the tests run without one):
`tools/pkg-shots.sh` with a throwaway `shots.sh` started `msx westen`
in the graphical session under QEMU, its pictures taken and QEMU's sound
recorded. 60 frames a second, the picture right, the keys reach the
game; with Page Down, the PSG's music in the WAV file. The music stops
for some seconds after the title (the letter's screen): Westen's own,
the same on the host (`Msx.audio_samples` second by second, the same
keys). Both emulators start with the sound off, as zxspectrum did.

**A short tap lost.** The same look at zxspectrum on the functor:
`zxspectrum snake`, the keys 9 then Enter (QEMU's `sendkey`, 100 ms
down) left the level at 5, once both, once the 9 only; 1.1, the hand
written main, took both in its one try. The code is the same in both:
the machine's key goes down when `Gui`'s `held` has it and up when it
has it no more, and frames run only at the window's ticks. When the
window is late, the press and the release wait together in its queue,
are handled one after the other with no tick between, and the machine
never sees the key; 1.1 had been lucky. **Fix.** A key that goes down
stays down for two of the machine's frames at least, as emu/1's `keys`
holds one: 9, 3, 7 and Enter then each reached Snake, and a space
Westen. msx 1.1 for it.

**Lesson.** A copy made generic should take the original back soon:
two copies drift, and the drift (here, `reset`) is found only by
putting them side by side. And a window's keys are events, not a state
sampled at the machine's pace: an event shorter than a frame must still
make a frame.

## 2026-11-27 — bench: measuring with a clock of 10 ms, on 31-bit integers

**What.** A benchmark package (mynos-dbt): the processor through OCaml,
the system, the network, the drawing; each measure in its unit and as a
score against a reference run under KVM.

**The clock.** `Mynos.uptime` is `clock_gettime(CLOCK_MONOTONIC)`, and
MyNOS's answers in the PIT's ticks of 10 ms (`time_now` in
`kernel/time.c`): a measure of 50 ms could be off by a fifth. Each
measure waits for the clock to move (a tick's edge), runs a number of
operations grown until they take 0.3 s, three times, the median kept.
Two runs in a row then agree within 6%, most measures within 2%.

**A crash in the sieve.** The first run in MyNOS ended at the first
measure: `process 19 killed: invalid memory access`. The sieve marks
multiples from `i * i`; on the i386 OCaml's integers have 31 bits, and
for `i` above 46340 `i * i` wraps to a negative number: `while !j <= n`
held, and `Bytes.unsafe_set` wrote far before the buffer. On a 64-bit
host it never shows. **Fix**: `i * i` only while `i <= n / i`. The same
line of thought for the pseudo-random generator, whose multiplier did
not even compile (1103515245 is above the 31-bit range): 69069.

**The window went blank while measuring.** A measure ran inside `Gui`'s
frame, after `Gui` had filled the window's buffer with the background
and before the program drew: the buffer is shared with displayd, which
shows it as it is when it composes, so a measure of a second showed a
blank window. **Fix**: draw first, measure at the end of the frame.

**Frames.** `Display.damage` is answered before displayd composes, so a
loop of damages could seem to measure only messages; but displayd is one
thread, and the next damage waits for the last composition: about
17,000 frames of 270 x 200 a second under KVM, the composition's rate.

**Found in the system.** Writing 1 MB to `/disk` takes 1.6 s (0.63
MB/s) when reading it back takes 3 ms (mynos-ro7); fetching a 13 KB file
over HTTP from the host takes 1.5 s every time (mynos-yxl).

**Lesson.** On the i386, an OCaml program's arithmetic is 31-bit: a
product of two numbers above 46340 must be guarded, and code that works
on the host proves nothing about it.

## 2026-11-27 — The MSX2: the VDP a line at a time, then the V9938

**What.** `msx` 2.0 (mynos-ccb): an MSX2 beside the MSX1, `msx2` (or
`msx --msx2`), with C-BIOS's MSX2 ROMs. The test game is the owner's
Robotron (SCREEN 4, sprites of mode 2), not in the package yet.

**The picture a line at a time.** MSX2 games split the screen with the
line interrupt, so the VDP could no longer draw its picture once, at the
frame's end, from the VRAM as it was then. The machine now calls
`Vdp.line` at each of the frame's 262 lines (228 T-states each), the
picture's lines drawn with the registers and VRAM of that moment, the
sprites' status found as each line goes, the frame's interrupt at the
picture's end (line 192, or 212). The MSX1's pictures were checked
unchanged (Westen's) and a test changes the backdrop at line 100.

**And the suite failed.** Lane c's emu-msx stopped after `regs`: the
test asks the headless emulator for 600 frames, which used to cost no
drawing (the picture was made only for a screenshot) and now drew 600
pictures, longer than the test's wait. **Fix**: `Vdp.set_draw`: without
a window the lines only find their sprites' status, and `pixels` draws
the whole picture when asked, the status left alone; `Emu_frontend`'s
headless mode turns the drawing off.

**The V9938.** In the same `vdp.ml`, behind a flag: 128 KB of VRAM, the
palette (port 0x9A), registers 0-46 (port 0x9B too) and status 0-9,
SCREEN 4 to 8 and 80 columns, sprites of mode 2 (eight a line, a colour
a line; CC or's a sprite's colour with the one before, IC keeps it out
of collisions), register 23's scroll, register 19's line interrupt, and
a command engine (`vdp_cmd.ml`) whose commands are done at once. The
machine: slot 3 expanded (0xFFFF, read back complemented), the SUB-ROM
in 3-0, a mapper of 512 KB in 3-2, the RP5C01 clock, as openMSX's
`C-BIOS_MSX2` configuration lays them out.

**C-BIOS stuck, blue.** C-BIOS's MSX2 and Robotron both showed a blue
screen for ever. The PC went round 0x11C2-0x11C8 in the SUB-ROM
(page 0 in slot 3-0): status register 2 read, bit 0, CE, until clear.
A command was still running: C-BIOS writes its text with HMMC, whose
first byte is register 44 *before* the command starts; the engine
waited for that byte from the CPU too, one more than C-BIOS sends.
**Fix**: HMMC and LMMC take register 44 as their first unit. C-BIOS's
message and Robotron then showed, and openMSX's pictures of the same
frames (taken on the host with the owner's msxdsl `run --screenshot`)
match them, but for the blinking and the colour-cycling border.

**Speed.** Under KVM, 164 frames a second for the MSX2 (Robotron), 212
for the MSX1 (as before); on the host in bytecode 157 and 209.

**Lesson.** A change of when the work is done (each line instead of on
demand) is a change of how much: the headless user that asked for 600
frames found it first. And a protocol's first step can be a register
written before the go: read the chip's sequence, not just its list of
commands.

## 2026-11-28 — nettools: SSH in OCaml, and the console's ends

**Goal.** A package of network commands: `ssh` and `sshd` that work with
OpenSSH, `ssh-keygen`, and small tools (`nc`, `dig`, `sntp`, `whois`,
`portscan`), without touching the system: a package is bytecode, so the
cryptography is OCaml too (netd's mbedTLS is out of reach, and has no
Ed25519).

**Design.** One algorithm of each kind, OpenSSH's first since 2014:
curve25519-sha256 with strict kex (Terrapin), ssh-ed25519,
chacha20-poly1305@openssh.com. MyNOS's ints are 31 bits on i386, the
trap bench fell into, so: SHA-256 and SHA-512 on Int32 and Int64;
ChaCha20, the hot one, on halves of 16 bits in plain ints (nothing
boxed); Poly1305 and the curves on Num's big integers, whose C is in the
runtime already. SHA-2's constants are computed (cube and square roots
of the primes, with Num) instead of copied. The protocol is apart from
MyNOS (the transport takes two functions, read and write), so the client
and the server could be tried against each other on the host, and the
server against the host's OpenSSH, before MyNOS saw them.

**Results.** The vectors (made by the host's OpenSSH and OpenSSL with
throwaway keys, and RFC 8439's) passed the first time, on the host and
in MyNOS (`ssh-keygen --selftest`); OpenSSH 10.2 logged in to sshd with
a key and with a password, ran commands with their exit status, and a
shell with a terminal; `ssh-keygen -y` read our key files and we read
its. Under KVM an X25519 takes 2.7 ms and a signature 7. Then the
other way: MyNOS's `ssh` into the host's own OpenSSH server (a
throwaway `sshd` on 127.0.0.1, its keys in the scratchpad, a
ForceCommand, with the owner's leave): the key accepted, exit
statuses, a terminal, 1 MB each way, and with `RekeyLimit 16K` forty
key exchanges started by the server, all answered.

**Bugs on the way, all of the edges.**
- The host's test hung: the client waited for the reply to `exec` and
  threw away what came before it, the command's output (a fast command
  answers before the reply). The reply is now waited for with the rest.
- In the same test, the server's backend wrote from the connection's
  reader thread: with the window full, the reader waited for an adjust
  that only it could read. A session's output must come from another
  thread (in MyNOS, the console's).
- One run in ten of the same test hung, with 3 MB going both ways. Each
  end's reader, given data, sent a window adjust; sending took the
  transport's lock, held by that end's writer, itself stuck in a write
  because the other end was not reading: both readers were waiting to
  write. Waiting by window alone was not enough. Now nothing that sends
  waits: packets go into a queue that a thread of the transport writes
  out; a rekey the peer asks for puts its own packets first and holds
  the others' until NEWKEYS. Then, also intermittent, EPIPE: a closed
  connection's writer outlived it and shut down its descriptor, by then
  the next connection's. The writer is waited for when a connection ends.
- After `exit` from a session, the first letters of the next command
  were lost. The client's keyboard thread was still in a read when the
  program ended; the console kept that read and gave it the next keys
  (mynos-3j9). `ssh` and `nc` now read only when `select` says there is
  input.
- `ssh HOST 'cat > file' < binary` hung. The console's end of input was
  given once, as a Ctrl-D is, and `cat`'s last line, without a newline,
  used it up: the read after waited for ever. An SSH channel's EOF is
  final: every read gets it. And without a terminal Ctrl-C is a byte
  like any other: a `\003` in the data used to end the program.
- The password showed as it was typed: consoled edits a line with the
  echo on whatever the mode says (mynos-tk0z). `ssh` reads it in raw
  mode, a key at a time.
- A client that sent nothing kept a connection for ever: two minutes to
  log in, then no limit.

**Lesson.** The middle (the cryptography, the protocol) was right at
once, because it had vectors and a real peer to answer to. The bugs were
at the ends, where data meets a thread or a console: who reads, who is
left waiting, how often an end is said. A reader that can block on a
write is a deadlock waiting for full buffers: run a test of this kind
tens of times, not once.

## 2026-11-28 — nettools: scp, which is SFTP now

**Goal.** `scp` both ways, asked for by the owner after trying `ssh`.

**Design.** OpenSSH's `scp` speaks SFTP since 9.0, not the old protocol
of `scp -t` run by the remote shell: a server that answers only that
needs `scp -O` from every client. So SFTP version 3, both ends, in one
module (`sftp.ml`): `sshd` serves the "sftp" subsystem over the files
(from `/disk`), and MyNOS's `scp` is an SFTP client, which any OpenSSH
server answers. Version 3's fields are 32 and 64 bits: times pass 2^30
(as floats here), sizes stop at 1 GB on i386's ints. The subsystem
answers from a thread of its own, the reader only queuing (the morning's
deadlock, learnt).

**Tests.** On the host: our client against our server (`sshtest.ml`);
OpenSSH's `scp` (up, down, `-r`) and `sftp` (cd, ls, get, rename, rm)
against our server (`interop.sh`). MyNOS's `scp` against OpenSSH's own
`sftp-server` (spawned as the subsystem of the test's server on the host,
in a folder of the test's): a file each way, the same bytes, and folders
with `-r`. In QEMU: OpenSSH's `scp` into MyNOS's sshd (500 KB in 5.8 s,
out in 2: MyNOS's disk writes are the slow part, mynos-ro7).

**Lesson.** "scp" names two protocols now; the one to speak is the one
clients send by default.

## 2026-11-28 — The MSX's SCC, with openMSX as the ear

**Goal.** Konami's SCC (mynos-0sc8): its MegaROMs' banks worked, their
music did not (Nemesis 2 and 3, Salamander, Space Manbow play it on the
SCC; only the PSG's part was heard).

**Design.** `scc.ml`, beside the PSG and made the same way: a frame's
writes kept with their T-states, the samples made at the frame's end.
A channel steps through its 32 samples every f + 1 CPU clocks, so each
sample's value is the channel's exact mean over its 162 clocks (no
ticks to count, unlike the PSG); the five, weighted by their volumes,
are added to the PSG's samples. The registers answer at 0x9800-0x9FFF
while the bank at 0x8000 is 0x3F; the machine reads memory through a
table of 8 KB blocks, so that block becomes an image (the ROM's bank,
then the SCC's 2 KB, updated when a waveform is written): the bus's
reads stay a lookup.

**The first numbers were half.** The test measured 560 Hz for a tone
of 1118.6: it asked for 735 samples a frame, a frame of 1/30 s at
22050 Hz; a frame is 1/60 s, 368 samples. The test's error, not the
chip's.

**How loud.** Nothing in the chip's documentation says how loud an
SCC channel is against the PSG. openMSX knows: two made-up MegaROMs
(the same square on the SCC's channel 1; a tone on the PSG's channel A,
both at full volume), recorded by openMSX headless (`record start
-audioonly`), measured on the host: 1119 Hz (so f + 1, as written), and
the SCC's RMS 0.795 of the PSG's. Ours was 0.96, too loud; the scale is
now set from that ratio, which `tests/msx` checks (0.794).

**Lesson.** When a number is a matter of taste (a mix's balance), take
it from the emulator everyone checks against, and make it a test.

## 2026-11-28 — emu-msx: a test that took 110 of its 120 seconds

**Symptom.** In the three suites run at once (next, mynos-at59), i386's
`emu-msx` stopped after "keys: SPACE typed", without its last line;
lane c alone was green.

**Diagnosis.** Timed in lane c alone: from the test's start to its state
check, 96 s; the whole test about 110 s, against the suite's wait of
120. The suite's QEMU has no KVM, and the MSX in bytecode runs there at
some 7 frames a second; the test asked for 600 frames before looking
at the cartridge. On a loaded machine the wait ran out first.

**Fix.** The C-BIOS shows the cartridge from frame 138 (measured on the
host, with the modules of `tests/msx`), so 240 frames are enough, and
the screen is Graphics II throughout; the wait is now 300 s, which costs
nothing when the test is quick. In lane c alone the test now takes
64 s.

**Lesson.** A wait for a line is only as good as its margin: time the
check on the slow path (no KVM), not on the PC it was written on.

## 2026-11-28 — Space Manbow: a line interrupt nobody asked for

**Symptom.** Space Manbow (MSX2, Konami SCC) played its music, but its
playing field was a mosaic of wrong tiles; the score bar was right.

**Diagnosis.** On the host, with the package's modules, the game run to
the same frames as openMSX (headless, through the msxdsl driver), and
the VDP's register writes logged with their line. The game splits the
screen with line interrupts: SCREEN 5 for the score bar, SCREEN 4 below
it, the registers of each part sent by an OTIR to port 0x99 from a
table that its interrupt handler finds through a pointer. On the way
from the title, the handler ran with the pointer still 0: it sent 243
bytes of the BIOS as register writes, and one of them left register 3
(the colours' table, with its mask) at 0x17, which nothing set again.
The handler had taken the interrupt for a line interrupt because FH (S#1
bit 0) was set: ours set it at register 19's line whether or not line
interrupts were on (IE1, register 0 bit 4). openMSX sets it only while
IE1 is on.

**Fix.** FH only while IE1 is on. `tests/msx` checks both, and its old
check of the line interrupt, which passed on an FH left over from lines
drawn with IE1 off, now draws the line itself. Space Manbow then runs
as openMSX runs it, frame for frame.

**Lesson.** A flag the chip "always" sets is a guess; a game that reads
it where it should be clear finds the guess out. And a test that passes
on what an earlier step left behind is testing that step.

## 2026-11-28 — Zeta: a game language designed on paper first, and its assembler

**Goal.** The user asked for something to define a game "as easily as
msxdsl" inside MyNOS, not a port of it: msxdsl is Python on the host, and
MyNOS has no Python. The analysis (outside the repository, tmp/zeta/)
found msxdsl's back end portable and its front end not: it executes the
user's Python and works on the live objects (`eval` of constants, class
introspection, Python text generated and parsed again).

**Design, checked before code.** A dedicated language, Zeta
(packages/zeta/doc/SPEC.md), rather than a subset of OCaml: games written
in OCaml would have traded decorators for phantom types and separate
operators for `u8` and `fix`. Version 0.1 was then tested by rewriting
real msxdsl games on paper (MSX Robotron, The Rooms, Castle of Shadows,
LANDFALL, Ruins of Ixtal, Sky Raid), each by an agent that had not seen
the others. It came out at msxdsl's level, 3–13 % shorter: a
transliteration. The user then set the criterion, "a lot by writing
little", and v0.2 added a declarative game vocabulary (rules, flow, a HUD
bound to variables, controllers, combat, waves, tiles that act). A second
round of full rewrites against v0.2 measured The Rooms at 51 code lines
against 156 (without art), Robotron 236 against 851, LANDFALL's Caves 231
against 823. v0.3 closed what that round found.

**The assembler.** The first code: zasm (packages/zeta/asm), the Z80 and
the part of sjasmplus's syntax msxdsl's runtime uses. Three checks: every
instruction through retro's disassembler and back; small sources against
sjasmplus; and msxdsl's 42 example programs, 154,000 lines of generated
assembly, byte for byte and symbol for symbol the same as sjasmplus. Two
of sjasmplus's rules were found by probing it, not from its manual: an
`equ` label opens a scope for the local labels after it, and `$` inside
`dw a, b, $` is the address of the line, not of the word. The first
version of zasm got the second wrong, and only the hand-written test
caught it: no program of the corpus uses `$` after another item of a
`dw`.

**Lesson.** A language for users is cheaper to correct on paper:
independent rewrites of real programs measure it before a line of the
compiler exists. And a corpus, however large, tests what its programs
happen to do; the rules found by probing need tests of their own.

## 2026-11-29 — Zeta's compiler, phase 2: tests that run the ROM

**Goal.** zt, the compiler of the language designed on paper
(packages/zeta/doc/SPEC.md): MSX1 cartridges for msxdsl's first
programs.

**Design.** Four modules (packages/zeta/src): syntax (indented lines, a
recursive descent), check (the build-time evaluator, msxdsl's type rules,
a typed IR), gen (A for 8 bits, HL for 16, conditions as jumps, static
frames), zt (the command). The runtime is msxdsl's, linked a routine at a
time. The procedures a pool needs (spawn, a collision test) are made as
IR in check, so they pass through the same generator as the game's.

**Testing by running.** tests/zeta/run.sh compiles each game of
tests/zeta/games and runs its ROM in packages/msx's emulator as an OCaml
library (C-BIOS, no QEMU): the text on the screen, the sprites in the
SAT, and what the game printed on openMSX's debugdevice, which msx gained
for this (ports 0x2E/0x2F). A game states what it must show in comments
(`# expect log: …`). One expected value could not be worked out by hand:
pool.zt's score after 600 frames of falling rocks, three-shot bursts and
a pool of six that fills. A Python simulation of the same rules, frame by
frame, gave the same number before it was written down as the test.

**Found on the way.** A command's options and its values looked alike
(`text 11, 10, GREETING` took GREETING for an option): an option now
follows a value without a comma. An asm block's labels are written
indented like its instructions, and recognised by their colon. On MSX1
screen 2 there are no characters to read back, so the tests read the name
table: with the font loaded, a pattern's number is its character.

**Lesson.** A compiler's test is the program running, not the code it
emits; and a number nobody can compute by hand is checked against a model
of the rules before it becomes the expectation.

## 2026-11-29 — Zeta's code: from twice msxdsl's cost to 8 % more

**Goal.** mynos-3rsx.14: phase 2's generator was correct and plain. The
README's sixteen balls cost 26.6 kT a frame; msxdsl's 13.8.

**A measure first.** tests/zeta/run_rom.ml counts a frame's cost in
T-states: the frame's 59,736 less the time in halt, the instructions
stepped with Msx.run_checked. The same harness runs msxdsl's own ROM of
the same program (tests/zeta/_cmp), so the comparison is like for like.
The first figure was a median, and three different programs gave the same
one, 15,947 T: C-BIOS scans the keyboard in some frames' interrupts, and
the median landed on that step. The mean does not.

**What moved the number.** In order of effect:

| Change | Balls, kT a frame |
|---|---|
| plain | 26.6 |
| fields in page-aligned columns (msxdsl's layout): an element is `add a,o / ld l,a / ld h,P`; a 16-bit field's high bytes on the next page (`inc h`) | 20.5 |
| the slot in C for a whole method | 18.3 |
| loop counters in B, E or D | 17.6 |
| fields changed in place (`add`/`adc` on the planes) | 16.5 |
| the slot in A for the call; a loop's counter kept across a call by push/pop; small peepholes | 14.8 (msxdsl 13.7) |

The registers are msxdsl's method: generate with the value in a register,
check the text emitted for any instruction that writes it (a call may),
and generate again without it when one does. A call a loop protects with
push/pop is marked `;@safe` for the check.

**Lesson.** A median is not robust to a step every few frames; measure
the comparison program in the same harness, not against a figure from
elsewhere.

## 2026-11-29 — Zeta, phase 3: scenes and a world of rooms

**Goal.** mynos-3rsx.4: the engine The Rooms needs, written so that a game
says what it is and not how: `screen Title: … on fire: go Play`,
`world level = rooms "rooms.txt" tiles t top 1:` with a legend.

**Design.** Everything the engine adds is generated as the compiler's
own IR, not as hand-written assembly: a scene's enter and update, the
dispatchers `zt_enter`/`zt_update` (an if-chain on the scene's number),
the world's `show`, `start` and `step`. They go through the same
generator, register allocation and frame overlay as the game's own code,
and the recursion check sees them. Only the inner loops are runtime
routines (zeta.asm: `zw_flags_at`, `zw_span_v/h`, `zw_load`, `zw_show`,
`zw_set_cell`), called through a new IR node `Rt` with the arguments in
registers. A scene's enter runs in a frame of its own (`go` sets the next
scene; the main loop switches at the top of a frame), so the old scene's
update never runs on the new scene's state. `go` empties every pool; a
world's room change empties all but the hero's.

**Finding.** The world was first stepped only in scenes that named it
(`scene Play world level`), but the target program (rooms.zt) only says
`enter: level.start`. The step now belongs to the scene that started the
world (`zw_scene`), which needs no option and stops by itself when the
game goes to another scene.

**Lesson.** A test that only checks logs can pass on a wrong picture:
the harness now saves the last frame as PNG, and the first look at it is
part of writing a test.

## 2026-11-29 — Zeta's library written in Zeta

**Goal.** The Rooms declares its hero as `actor Hero platformer speed 1.5
jump -4.0 …` with an `anims` line, its bats as `moves wave … bounce
walls` and `harms Hero`, and has `rules:` and `hud top:` blocks. Each of
these is a few hundred lines of behaviour in msxdsl (Body, Hud).

**Design.** A new pass, lib.ml, between the parser and the checker. It
writes each controller as Zeta text (msxdsl's Body.move, walk, ladder,
hop, as methods `move_`, `climb_`, `control`, `look_`), with the actor's
parameters as actor constants (`P_SPEED`, `P_JUMP`…) and the body's box
as numbers, parses it and splices fields and methods into the actor; a
method the game writes itself (an `update:`, a `hurt:`) wins. `rules`
become per-game variables; `hud` two procedures, a reset the world's
start calls and a step its frame calls, which redraw an entry only when
its value changed. Nothing in the checker or the generator knows about
platformers: the controller is compiled like the game's code, with the
same register allocation and frame overlay.

**Finding.** The checker typed a constant operand (`vy += P_GRAVITY`)
with an empty environment: an actor's own constants were invisible in
arithmetic. Fixed (elab_lit, const_typed use the scope's constants).

**Finding.** A stray `;` at the end of a top-level OCaml definition made
the next `let` an expression waiting for `in`: the compiler reported a
syntax error at the end of the file, and every prefix of the file parsed.

**Check.** msxdsl's own ROM of rooms.py, run in the same harness with the
same keys (title, space, right held): the same room, the same lives, the
bats and the hero within a frame or two of each other.

**Lesson.** The library as source text costs nothing in the compiler and
keeps the behaviour readable next to msxdsl's; the price is speed (23.3
kT a frame against 18.4), which is the generator's to recover.

## 2026-11-29 — A profiler in the test harness, and the world's routines

**Symptom.** The Rooms cost 23.3 kT a frame (msxdsl's ROM 18.4) and a
room change took a whole frame (59,736 T: one dropped).

**Tool.** tests/zeta/run_rom.ml takes PROF=FILE.sym (`zt build --sym`):
each instruction's T-states go to the symbol at or below its address
(local labels and `_end` markers left out; two labels at one address
made the first profile blame `p_main__end` for a hit test).

**Diagnosis.** `zw_flags_at`, `zw_span_v` and `zw_span_h` took 6.4 kT: the
spans called `zw_flags_at` once per row or column, recomputing the cell's
address each time. The room change: `zw_load` tested the 736 "taken" bits
one at a time (~28 kT) and the upload ran at the display's safe pace,
both in the same frame as the game.

**Fix.** The spans walk the buffer (a row is +32, a column +1) and read
the flags with `ld h,zw_flags >> 8 / ld l,tile`, the flag table aligned
on a page (`ds (256 - ($ & 255)) & 255`): 2.6 kT. `zw_load` skips a zero
byte of taken bits in one test. `zw_show` only turns the display off and
marks the room pending; `zw_present`, at the top of the next frame in
run's loop, uploads it with `otir` (the VDP takes any speed with the
display off) and turns the display on: msxdsl's two-frame room change.

**Lesson.** Measure per routine before guessing: the first guess (the
generated code of the controller) was not where the time went.

## 2026-11-29 — Zeta's sound, and a bug in msxdsl's music player

**Goal.** The Rooms' songs and effects: `song tune = mml a: "…" b: "…"`,
`sfx jump_s = tone volume […] period […]`, `scene Play music tune`,
`jump sound jump_s`, `hurt sound hurt_s priority 2`, a pickup's `sound
coin_s priority 1`.

**Design.** msxdsl's runtime plays them (music.asm, sfx.asm); the work was
the build-time side. mml.py became mml.ml: exact fractions for the
lengths, Python's round-half-to-even on the running total, the same
stream (articulated notes, loops kept in the stream only when every pass
compiles to the same bytes). Compared with msxdsl's compile_song on the
song of rooms.py, hand-written edge cases and 4000 random channels: the
same bytes and the same errors. The players go first in the frame
interrupt (music, then effects), as msxdsl's hook puts them; a scene
without `music` stops the song (`music keep` lets it play). Declarations
for another machine sit in `when zx48: … else: …` and are parsed but not
checked unless chosen.

**Check.** tests/zeta's harness prints the PSG's registers after every
frame (PSG=1; a `Msx.psg_registers` accessor). Zeta's Rooms and
msxdsl's ROM of rooms.py, same keys: channels A and B, the mixer and the
effects identical for 900 frames, except one frame where msxdsl sets an
effect's mixer one frame earlier (its frame's work ends sooner; the
volume is 0 then).

**Symptom.** From frame 533 both ROMs played a steady tone on channel C,
which the song leaves empty: msxdsl period 0x7C3 then 0x218 at volume 15,
Zeta 0x100 at volume 8.

**Cause.** In rt_music_update the parked marker (0x99, read by a stopped
channel) is handled with HL at the record's +8, the stream pointer's high
byte, and wrote 0 there before stepping back to +5. The channel's stream
became 0x00xx, the BIOS ROM, read 256 ticks later: channel C stopped at
tick 25, read garbage at tick 281, the music having started at frame 252:
frame 533.

**Fix.** Zeta's copy no longer writes +8 (runtime/README.md lists it).
msxdsl has the same bug in its own runtime.

**Lesson.** Comparing two implementations finds the bugs they share only
if the comparison is against what the program means, not against each
other: here the reference was wrong in the same place.

## 2026-11-29 — Zeta's scripts: a state machine in the generator's own IR

**Goal.** Castle's bats and ghost are msxdsl @script generators: `yield
wait(n)`, `yield self.move_to(x, y, speed, max_frames)`, restarted by a
sword hit. Zeta has `script NAME:` with `wait`, `next frame`, `until`,
`move to`.

**Design.** As msxdsl does: the script stays structured code, compiled by
the usual generator; each suspension stores its number k in the slot's
`pc` field and returns, and is followed by a resume point (IR `SResume
k`, a local label `.rk`); the procedure starts with `if pc == 255:
return` (done) and a dispatch (IR `SDispatch`: `dec a / jp z,.rk` per
point) that jumps into the middle of the code. Everything that lives
across a suspension is a field of the slot, never the procedure's static
frame (which other procedures share): the `wait` counter, `move to`'s
target and step budget, the script's `let`s (which therefore need a
type), and the counters of the `for` and `repeat` loops that suspend
(rewritten as `while` over fields, since a `for`'s counter may live in a
register the dispatch would skip). `spawn` zeroes every field, so a slot
starts its scripts at the top.

**Semantics** are msxdsl's ScriptRunner's: `wait n` goes on n frames
later; `until c` and `move to` test or step at once, in the frame they
start; `move to` evaluates its target once and goes on in the frame it
arrives or after max(n, 1) steps. scripts.zt's expected frames were
first written by hand and were wrong by the first frame (a wait from
frame 1 ends at 31, not 30); recomputed from the runner, they are what
the ROM logs.

## 2026-11-29 — PNG and Tiled for Zeta

**Goal.** Castle of Shadows' art is PNG (sprites of two colours, tiles)
and its map a Tiled .tmx with an external .tsx; msxdsl reads them with
Pillow and ElementTree.

**Design.** The compiler reads them itself: packages/view's inflate
(copied, the reading half), a PNG reader that keeps the alpha (view's
lays it on white), msxdsl's rules for colours (the nearest TMS9918 colour
by its weighted distance), sprite planes (the frame's most frequent
colour, the rest in a second plane with `layers 2`, mirrored within
`width`) and tiles (_encode_cell: the background `bg` where a cell has
it), and an XML reader small enough for Tiled's files (tiled.ml). A
drawn sheet of two layers is two display-list entries; the colours,
which differ by frame, come from a ROM table.

**Check.** The six sprite sheets and the tile sheet of Castle, converted
by Zeta and by msxdsl: the same pattern and colour bytes.

**Finding.** A test logged nothing at frame 640 of 700: C-BIOS's boot
takes ~150 frames before the cartridge runs, so a scene's counter lags
the emulator's frames by that much.

## 2026-11-29 — Castle of Shadows in Zeta, and a ROM 986 bytes too big

**Symptom.** The first build of castle.zt overflowed the 32 KB ROM.

**Diagnosis.** "the ROM is full" now reassembles without the assertion
and lists the largest labels: the ghost's script was 2.4 KB (each `move
to` expanded its stepping inline) and the world's `show` 2.3 KB (each
spawn passed all of an actor's ~25 fields, most of them zero).

**Fix.** One stepping method per script and speed, called at the resume
point; spawn procedures per set of fields given, the constant defaults
inside them. The ROM: 31.7 KB.

**Check.** Same keys as msxdsl's ROM: same title screen and same play
frame (bats aside, whose waits are random).

**Lesson.** A size error should say where the size went.

## 2026-11-29 — Two small things the profile showed

**Symptom.** Castle's knight (a singleton) and its skeletons (a pool) spent
much of their methods' time reloading `self` from memory.

**Cause.** A singleton's slot is always 0, yet its methods computed every
field's address from `self`. And a method that called a runtime routine
(`span_v`, `flags_at`) lost the "self in C" register: the check for C
(`writes_c`) did not honour the `;@safe` mark that `writes_reg` honours,
so even a call between `push bc` and `pop bc` counted as writing C.

**Fix.** `self` is the constant 0 in a singleton's methods (its fields at
fixed addresses); a runtime call saves BC (and the loop registers) when
the method keeps them, and `writes_c` skips `;@safe` lines.

**Result.** Castle 20.6 → 19.6 kT a frame, 1.3 KB less ROM.

**Lesson.** Two checks of the same thing drift apart: `writes_c` is now
`writes_reg "c"` (plus the asm blocks).

## 2026-11-29 — zt test inside MyNOS: the same harness over emu/1

**Goal.** Phase 4 (mynos-3rsx.5): the tests that tests/zeta runs on the
host with the emulator linked in (run_rom.ml) should run inside MyNOS
against the msx package, through its service emu/1.

**Design.** emu/1 gains four requests, numbered after the twenty it had
(a client of before still works): `debug_text` (the debugdevice's text,
Zeta's `log`), `cycles`, `profile n` (n frames, T-states by instruction
address, halt apart) and `queue_keys`. The last was needed because
`keys` answers only once the keys are let go and refuses a paused
machine: a test must put a key down at a given frame, then run frames.
zt's tools are a module of their own (zt_emu.ml), linked only into the
package, so the host's zt stays plain OCaml; zt.ml reads the scenarios
(`# frames`, `# keys`, `# poke`, `# expect`, `# scenario`) the same way
tests/zeta/run.sh does.

**Check.** In QEMU, with the packages built locally: `zt test castle.zt`
passes its five scenarios in a headless msx; `zt profile rooms.zt`
gives the host's 19.4 kT a frame.

**Lesson.** A protocol request that blocks until something happens in
real time (keys typed) cannot drive a frame-exact test; the test needs a
request that only queues.

## 2026-11-29 — Zeta on the ZX Spectrum, first light; a border from other frames

**Goal.** Phase 6 (mynos-3rsx.7): the same game source built for the
Spectrum. First milestone: text, numbers, colours, the log.

**Design.** The generator stays one: a ZX target changes the memory map
(a snapshot's code from 0x8000, the RAM's actor columns from 0x5C00 over
the ROM's system variables, the stack below them), the boot (IM2 through
a vector table at 0xFE00, since the ROM's IM1 handler writes those
system variables), the frame interrupt (ours: every register saved) and
the few commands the MSX code did inline (border, colours, screen). The
rest goes through runtime routines with the MSX runtime's names and
registers, written again in runtime/zx.asm (text with the ROM's font at
0x3C00, a cell's bitmap and attribute addresses, the keyboard's
half-rows), which a ZX target reads with math.asm and zeta.asm instead
of msxdsl's MSX files. The log needs a port: the emulator gains 0x2F (A0
set, so not the ULA; A5 set, so not the Kempston), the MSX debugdevice's
data port, which a real Spectrum ignores.

**Symptom.** hello.zt's picture on the Spectrum had a black border above
a red one, though the game set red once and then only waited.

**Cause.** The ULA kept the border's changes, by T-state within a frame,
until the picture was asked for, and forgot them then. The window asks
after every frame; a test asks once at the end, and the changes of every
frame were laid on one frame.

**Fix.** Ula.frame_done at each frame's end: the finished frame's
changes become the ones `render` shows, and a new list begins.

**Lesson.** A renderer that consumes state when called is right only for
callers that call it at the rate the state is produced.

## 2026-11-29 — The Rooms on the Spectrum: software sprites, and a lost column

**Goal.** The Rooms, unchanged, built for zx48.

**Design.** Tiles become the Spectrum's cells: the MSX's pattern and row
colours give each cell's pixels; the most frequent colour is the paper,
the other the ink (a one-colour cell gets a white ink, so that a sprite
over it, which takes the cell's ink, shows). Every drawn cell (text,
world, fill) goes through one routine that also writes a map of the
cell's code and attribute. Sprites keep the MSX's display list: the
flush, right after the swap, draws again from the maps the cells of the
entries drawn last frame, then ORs the new entries into the bitmap; with
`sprites clash` their ink goes into the cells' attributes, which the maps
put back. The beeper plays one step of an effect a frame inside the
interrupt (port 0xFE's bit 4, the border kept); a `tone` without a
`beep` becomes one (the AY's period to a frequency on the MSX's clock).

**Symptom.** With `sprites clash` the sprites left trails; without it
(world.zt, balls.zt) they did not.

**Cause.** zx_spr kept the first column in B and called zx_clash, which
uses B, before drawing: the sprite went to a wrong column while the
erase, a frame later, cleaned the right one.

**Fix.** BC saved around the call.

**Cost.** Shifting each row bit by bit cost 20 kT a frame for four
sprites; pre-shifted frames (8 shifts of 16 rows of 3 bytes, 384 bytes a
frame, made at build time) and a loop per width brought it to 10 kT.
The erase, which computed each cell's addresses again, went from ~18 to
12 kT by walking a row of cells with advancing pointers. The Rooms: 63 →
48 kT a frame of 69.9.

**Lesson.** A runtime routine that calls another must say which
registers survive; the MSX runtime's convention (a call clobbers all)
holds for the generated code, not inside the runtime.

## 2026-11-29 — The Spectrum 128K: one array, banks copied in

**Goal.** A 128K for Zeta's zx128 target (and for 128K games): banks,
the AY, its ROMs.

**Design.** The Z80's bus reads one 64 KB array: the fastest path, and
the 48K's. The 128K keeps it: bank 5 at 0x4000 and bank 2 at 0x8000
live there always; the bank at 0xC000 is copied in, and the one it
replaces copied back, at each write to 0x7FFD (32 KB of copying a
change, a few times a frame at most in real games). The ROM is copied
in the same way. The second screen (bank 7) is rendered from wherever
bank 7 is now. The AY is retro's, the MSX's, at the 128K's clock
(1.7734 MHz); its samples are added to the beeper's.

**Symptom (found writing the test).** Bank 5 paged at 0xC000, a write
at 0x4020, then bank 0 paged: 0x4020 lost.

**Cause.** Banks 2 and 5 at 0xC000 are in two places of the array; the
copy back on leaving them overwrote the other place with the stale
copy.

**Fix.** While 2 or 5 is paged at 0xC000, every write goes to both
places (one compare per write when not: the 48K pays a test of a ref).

**Also.** The tape trap at 0x0556 is the 48K ROM's loader: on the 128K
it fires only with ROM 1 paged (ROM 0 has other code there); the
beeper's samples are counted on the machine's clock (3.5469 MHz), or
the 128K would make 1.3% too many and drift from the AY's.

**Lesson.** A copy-on-switch memory model is correct only if nothing
can reach the copy's original while it is out: on the 128K two banks
can.

## 2026-11-29 — Zeta's music on the 128K: the MSX's players, other ports

**Goal.** zx128: The Rooms' song and effects on the AY, from the source
that plays them on the MSX.

**Design.** The players are msxdsl's (music.asm, sfx.asm), which write
the PSG with `out (PSG_ADDR),a` / `out (PSG_WR),a` and read it with
`in a,(PSG_RD)`. On the Spectrum the AY's ports are 16-bit (0xFFFD,
0xBFFD), and `out (n),a` puts A on the address's high byte: with a
register number there (0-13) the port decodes as 0x7FFD, the paging. So
the library, building a zx128, rewrites those three lines into calls to
zx_ay_sel / zx_ay_wr / zx_ay_rd (every register and the flags kept: the
players rely on BC, DE, HL across a write, and `in a,(c)`, unlike
`in a,(n)`, sets the flags) and adds the routine to their deps; any other
PSG access is a build error. The players stay msxdsl's, byte for byte on
the MSX. The tempo: the MSX reads its frequency (BIOS 0x002B, or R#9);
the Spectrum is 50 Hz, one `;@if ZX`. The pitch: Mml's clock is the
machine's (3,546,900 / 2 on the 128K) for songs; an effect's periods,
in the MSX's units (SPEC §B3), are rescaled; the beeper's delays count
on the 128K's CPU clock.

**Beside the AY, the beeper.** SPEC §B3: a `beep` effect plays on the
beeper anywhere. On the zx48 the beeper's routines were called
rt_sfx_*, the AY's names: they are rt_beep_* now, and a game can have
both kinds on a 128K, each with its update in the frame interrupt.

**Check.** run_zx writes the run's sound (WAV): from The Rooms on the
128K, the dominant frequencies after the Play scene begins are 330, 392,
440 Hz (E4 G4 A4, the tune's EGA) and 66, 98 Hz (C2, G2: the bass).

**Lesson.** On the Spectrum `out (n),a` is not an 8-bit port write: any
code brought from the MSX that uses it must be looked at, not only
assembled.

## 2026-11-29 — The room change on the Spectrum: glyph pages, a flipped screen

**Goal.** LIBRARY D12: no frame shows a room half drawn; the 48K behind
black attributes, the 128K on its second screen.

**Measure first.** A cell through zx_cell, zx_glyph, zx_draw cost ~300
T, ~170 of them the 8 bytes themselves: the glyph's address (code × 8,
two fonts), pushes, the map's pointer in memory. 736 cells: ~230 kT.

**Glyph pages.** Row k of every code on a page of its own (0x7700 +
256 k + code; the ROM's characters copied at the boot, the tiles by
zw_tiles, an animation writes its 8 rows): `ld e,code; ld d,page`, then
`ld a,(de); ld (hl),a; inc d; inc h` eight times. A page of attributes
for the tiles beside (0x7F00). The erase uses them too: 12.4 → 9.2 kT a
frame in The Rooms.

**zx48.** The world's attributes go black at the frame's start (ahead
of the beam), the room's cells are drawn into the maps and the bitmap,
the attributes come back from the map. A cell whose tile is the old
room's is not drawn (~70 T instead of ~315): a sprite's trace on it goes
at the next flush's erase. The Rooms: ~85-90 kT of cells, two to three
frames in all.

**zx128.** Bank 7 stays at 0xC000 (the code must end below it: an ASSERT;
the IM2 table written after the paging, so it is in bank 7). The
routines that compute a screen address have the screen's high byte in
an instruction (`or 0x40`, `ld bc,zx_map - 0x5800`...), marked `;@scr K`
(K the byte's offset); the compiler puts a local label on each and a
table of their addresses (zx_scr_tab) after the runtime; zx_flip turns
bit 7 of each (0x40/0xC0, 0x58/0xD8): no cost in the drawing. The room
change: the sprites erased from the shown screen, its world codes saved,
the routines flipped to the hidden one, the rows above and below drawn
from the maps, the room's cells that differ from what that screen shows
drawn, then at the next interrupt the swap (port 0x7FFD bit 3). The old
room stays on screen, still, for three to four frames (~150 kT; 265 the
first time, when screen 7 has shown nothing).

**Lesson.** The SPEC's estimates (D12: ~16 kT and "two frames") were
not measured; the floor here is 168 T for a cell's 8 bytes, and what
saves time is not drawing what is already there.

## 2026-11-29 — Sixteen sprites on a 48K: computing at build time

**Symptom.** balls.zt on zx48: 16 balls of 6 × 6 pixels, a game frame
~132 kT, the game at 25 frames a second or less.

**Diagnosis.** Each sprite was treated as the MSX's 16 × 16: 16 rows of
3 bytes ORed, 3 × 3 cells erased; and per sprite ~1,000 T went into
working out its shift, columns, addresses.

**Fix.** At build time, each frame's box of pixels (first row, rows,
first column, width: spr_zx_box) and, for each of its 8 shifts, the
address of the box's first byte, the first byte and how many it touches
(spr_zx_desc). zx_spr takes the display list's entry as it is (y, x,
pattern, colour), reads the two tables, draws the box's rows only, the
row counter in B and the cell crossing inline (no call a row). It records
the rectangle of cells it covered; the next flush's erase walks those
rectangles (no box, no pixel arithmetic), and the clash uses the same
rectangle. Steps measured: 132 → 75 kT (boxes) → 72 (rectangles) → 64.6
(descriptors): one frame.

**Lesson.** On the Z80 a sprite's fixed cost matters as much as its
rows: what the compiler knows (the pattern) belongs in a table.

## 2026-11-29 — In MyNOS the Spectrum built with the MSX's runtime

**Symptom.** `zt test rooms.zt` in MyNOS: the MSX's scenario ok, then
"rooms.zt: the runtime has no routine rt_vram_wr" for zx48. On the host
the same build, even three machines in one process, was fine.

**Diagnosis.** The routine asked for was zeta.asm's MSX zw_present
(its deps): the library had no zx.asm to replace it. The package's
runtime/ had every file but zx.asm and zx.inc: the spec's EXTRA names
its files one by one, and the two were never added (since the first ZX
commit). On the host the runtime is the repository's folder.

**Fix.** The two files in EXTRA; a loop checked that every file of
packages/zeta/runtime is listed.

**Lesson.** A package that lists its files by hand must be tried where it
is installed: the host's tests read the tree, not the package.

## 2026-11-29 — Studio and the machines: a choice only where there is one

**Decision.** Studio is an editor for OCaml first; a Zeta game is one
kind of file among others. So the machine is not a setting of Studio
but of a game's tab: the bar shows it (and Test in place of Watch) only
while a `.zt` is shown, and the choices are the machines its own game
line names, read from the file each time (a game line changed, a choice
it no longer names: its first). Studio passes `--target` and `-o` both,
with the image named as zt itself names it (GAME.rom, GAME.z80,
GAME-zx128.z80 after another .z80), so that what Build makes and what
Run plays are the same file whichever way it was built.

**Decision.** The agent is not given the language in its prompt: SPEC
and LIBRARY are ~2,600 lines, and most of them describe what is not
built yet, which would make it write constructs the compiler refuses.
It is given a pointer to a page written for it (doc/GUIDE.md: what is
built, a whole small game, the machines' differences, the scenarios as
tests), the order to read it in (the guide, the SPEC's section, the
examples, "when the SPEC and an example disagree, the example is
right"), and a tool to check its work (`zt test`, every machine).

**Lesson.** For a language whose design runs ahead of its compiler, the
agent's documentation must say which part is real.

## 2026-11-29 — The MSX's M1 wait state, and a sum evaluated backwards

**Symptom.** The msx emulator ran ~10% faster than an MSX (mynos-3rsx.15):
it added Z80.step's T-states only, while an MSX holds every M1 cycle (an
opcode fetch, each prefix, an interrupt's acknowledge) for one more.
The VRAM check (mynos-3rsx.9) already counted the M1s apart, for its
own clock only.

**Fix.** The bus's fetch counts every M1; an instruction's time is its
T-states plus the fetches it made; an interrupt, one more. The VRAM
check's clock is now the frame's own.

**Second symptom.** The first version made every Zeta game fail the
VRAM check at the BIOS (thousands of accesses "too fast"), as if the
waits had vanished from both clocks.

**Cause.** `Z80.step z + t.m1 - m`: OCaml evaluates the operands of an
application from right to left, so `t.m1 - m` was read before the
step ran, always 0; and the check's clock had lost its `+ t.m1`.

**Fix.** The step in a `let` of its own, then the difference.

**Lesson.** In OCaml, an expression with side effects on both sides of
an operator has no order a reader can rely on: name the effect first.

## 2026-11-29 — A game of several files, and lines that know their file

**Decision.** SPEC A1 made the game a folder; but tests/zeta/games and
the package's examples are folders of many games. The rule taken: a
folder's `.zt` files without a game line belong to the game whose file
has one; a file with its own game line is another game.

**Decision.** Every expression, statement and declaration carries an
int, its line, and the checker raises its errors from about sixty
places with it. Rather than a file field everywhere, the k-th file
parsed numbers its lines from k * 1,000,000: Syntax.err takes the file
back from the number. The root is file 0, so a game of one file reads
exactly as before.

**Note.** The checker already collected every name before checking
anything ("so that order does not matter"): a file using what a later
one declares needed nothing more.

**Lesson.** A scenario of 120 frames showed the C-BIOS's logo, not the
game: the MSX's boot takes longer than that (more so with the M1 waits
counted). A test of the screen needs the frames of the boot.

## 2026-11-29 — The same keys on the MSX2: a later start, a later key

**Symptom.** Castle built for the MSX2 passed five scenarios of six;
"door" ended with a score of 40 for the MSX1's 50.

**Diagnosis.** First, C-BIOS MSX2 starts a cartridge 81 frames after
C-BIOS MSX1: keys at the MSX1's frames land elsewhere in the game. The
test harness now shifts the MSX2's events by the difference between the
frames at which each build counts its first (sys_frame, cleared by the
game: before that it holds what the BIOS left, once 1, which first gave
an offset of 0). Then the two runs, traced frame by frame (sys_frame and
the hero's x), matched until the frame the knight goes down the ladder,
the DOWN key held; from there the MSX2 was one frame behind. No frame
over budget on either (27.6 kT at most around it). Most likely the
MSX2's BIOS answers that key a frame later (not verified: its keyboard
scan against the MSX1's).

**Fix.** The door scenario ends at 1160 frames, where both show 50 (the
second coin a few frames before, the next one after 1160).

**Lesson.** A scenario whose expectation falls on the frame of an event
tests the timing of the machine's input as much as the game: leave a
margin of frames around it.


## 2026-11-29 — A second stick on the Spectrum's joystick 2 is its cursors

**Symptom.** controls.zt, with `stick move = cursors, joy 1` and `stick
aim = keys "WSAD", joy 2`, logged `aim 0 1` on the zx48 when the test
held RIGHT; the MSX1 and MSX2 logged only `move 1 0`.

**Diagnosis.** On the Spectrum the test's RIGHT is the key 8 (the cursor
keys are 5 6 7 8), and `joy 2` is the Sinclair joystick, read as the keys
6 7 8 9 0, where 8 is down. The routine did what the declaration said.

**Cause.** The two sources share keys on that machine only.

**Fix.** None in the compiler: the game writes `joy 2 on msx`; the SPEC's
"Built" note in B4 says so. A source shared by two buttons stays allowed
(`key space` for both `fire` and a lock), so overlaps are not an error.

**Lesson.** A source names hardware that differs by machine: test a
`controls:` block on each machine, since one with no overlap on the MSX
can have one on the ZX.

## 2026-11-29 — The guide said the ZX's speeds were rescaled; nothing does it

**Symptom.** Writing `twinstick`, I looked for how the platformer turns
its speeds (written at 60 Hz) into the ZX's 50 Hz frames, as GUIDE.md
says ("Time constants of the vocabulary are rescaled to 50 Hz … use
`hz`").

**Diagnosis.** Nothing in lib.ml, check.ml or gen.ml rescales a speed or
a time, and there is no `hz` constant: The Rooms and Castle on the ZX
run per frame, at 5/6 of the MSX's pace. The sentence came from SPEC C13
and LIBRARY D58, which describe the design, not the compiler.

**Cause.** The guide for the agent was written from the SPEC's text
without checking each claim against the code.

**Fix.** GUIDE.md now says the rescaling is not built; mynos-85sq holds
the work (it changes the existing games on the ZX: the owner decides).

**Lesson.** A guide that tells an agent what exists must be checked
against the code, claim by claim: the SPEC is a design, and the
"Built" notes are the list of what is real.

## 2026-11-29 — A loop counter in a register, read from the RAM

**Symptom.** Robotron's arena kept the title's text and its frame had no
sides: `fill 1, 2, 30, 21, 32` and `fill 0, 2, 1, 21, …` drew their first
row only. Then no electrode was placed: `for i in 0..waves[r].electrodes`
never ran its body.

**Diagnosis.** The generator keeps a `for`'s counter in B, E or D when the
body never writes that register (`attempt` checks the body's lines).
Two paths ignored it. `fill` computes each row's address as `y + j`, and
`bin8`'s operand form `add a,(hl)` read `j` from its RAM cell, which the
register loop never updates (it is stored after the loop): every row
went to the first. The second: with an end that is not a constant, the
test at the top evaluates the end with `ld b,a` as scratch, over the
counter in B, then compares B with itself.

**Cause.** The register allocation was checked against the body's code
only, while the loop's own test and the operand shortcuts (`op (hl)`,
`cp (hl)`) read the variable by its address.

**Fix.** `bin8` and the comparison use the register when the variable is
in one; a counter goes in a register only when the loop's end is a
constant.

**Lesson.** Castle's `fill 0, 22, 32, 2, brick` had the same missing row
for weeks: its tests compare text lines, not that band. A test that
draws must check every row it draws: tests/zeta/games/tilesaim.zt now
reads back each row of a fill and counts a loop up to a variable.

## 2026-11-30 — Robotron's enemies in words: what the LIBRARY did not say

**Context.** Robotron in Zeta was written by hand like msxdsl's (746
lines). Rewriting it with the vocabulary of LIBRARY L21-L23 (513 lines)
needed choices the LIBRARY leaves open.

**Findings and decisions.**
- An update written by hand replaced the whole vocabulary (moves,
  bounds, strikes): a hulk that needs its own frame (by position) and
  its own reaction to a shot could not use `moves wander`. The library's
  steps are now the method `act_()`, called by the default update and
  by one written by hand.
- `look_` without `anims` set the frame to 0 each frame (the `stand`
  state's default): a grunt's `look ^= 1` at each stride was undone. A
  pool without `anims` now keeps the frame the game sets.
- msxdsl's hulks and humans move one pixel on odd frames only
  (`sys.frame & 1`): `moves wander` has `every E` (ours, not in the
  LIBRARY), and grunts step every `grunt_delay` frames, a variable:
  `moves chase … every E` takes a name.
- A grunt that walks into an electrode dies without points: `die` is
  `score` then `die_quiet`, which an electrode redefines to erase its
  tiles.
- `place … away (x, y, r)` keeps a distance of r at least (the
  LIBRARY's ≥); msxdsl's `pick_spot` wants more than SAFE: Robotron's
  r is SAFE + 1 (41).
- `freeze` stops the actors at once, not from the next frame as the
  LIBRARY says: the scene's update, which freezes, runs before them in
  the same frame.

**Lesson.** A vocabulary needs the escape hatch of its building blocks:
a word that does all or nothing forces a game back to writing it all.

## 2026-11-30 — The Spectrum's fill drew the cells but forgot them

**Symptom.** Robotron on the zx128: the arena, cleared with `fill 1, 2,
30, 21, 32`, showed the title's text again wherever a sprite had passed,
and coloured squares where the logo had been.

**Diagnosis.** A small game (text on every row, a fill, a sprite moving
over it) did the same; reading the map in an `asm` block after the fill
gave the old letters. The bitmap was right, the map and the attributes
were not.

**Cause.** zx.asm's `zt_fill` called `zx_cell` (HL: the cell's bitmap,
DE: its attribute's address) and then popped DE back to the row and
column before `zx_glyph`, which takes DE as the attribute's address: the
attribute and the map's entry went to row * 256 + column, in the ROM.
The sprites' erase draws the cells again from the map: the old ones.

**Fix.** DE kept from `zx_cell` to `zx_glyph`; the row and column saved
around the call instead.

**Lesson.** On the Spectrum a cell has three copies (bitmap, attribute,
map): a test of a drawing routine must read the one the others are
rebuilt from, and a sprite passing over is a quick way to see it.

## 2026-11-30 — The Spectrum's sprites: drawn again for nothing, and an order that defeats keeping them

**Symptom.** Robotron on the zx128 spent 36 of its 56 kT a frame of play
drawing, erasing and colouring sprites, though 14 grunts move once in
24 frames and the arena freezes between waves.

**Diagnosis.** The flush erased every rectangle of the frame before and
drew every entry again. Keeping an entry that did not change (the same
4 bytes at its index), unless a cell under it was drawn again, gave 33
kT in a frozen intro but only 54 in play. The profile showed the grunts
redrawn anyway: the display list follows the actors' declarations, and
Robotron declared the shots and the effects before the robots, so each
shot fired or gone moved every grunt's entry to another index.

**Fix.** The flush keeps unchanged entries (zx.asm, `;@if KEEP`, not
with a world or a scroller, whose screens are drawn by other routines);
a glyph drawn, an erase, a cls mark their cells dirty. Robotron declares
the hero and the robots first, the shots and the effects last, as
msxdsl's `update_all` orders them: 46 kT in play.

**Lesson.** A cache keyed by position in a list is only as good as the
list's stability: put what changes often at its end.

## 2026-11-30 — 50 Hz: what rescales, and a constant that wrapped

**Context.** The owner asked for the SPEC's rescaling (C13): on the
Spectrum the vocabulary's numbers, written per frame at 60 Hz, become
times x 5/6, speeds x 6/5, accelerations x 36/25.

**Findings.**
- Rounding defeats small times: `moves wander … every 2` becomes 1.67,
  rounded 2, and hulks and humans would still walk at 5/6 of the MSX's
  pace. At 50 Hz the step comes from an accumulator (6 a frame, a step
  at 10): 3 steps in 5 frames, the exact pace.
- A wave's period of 64 becomes 53, not a power of 2: the bit test
  becomes a counter an axis with comparisons, the same signs frame by
  frame.
- The jump keeps its height: speed x 6/5 and gravity x 36/25 give the
  same v²/2g, in 5/6 of the frames. The Rooms's zx scenarios pass
  unchanged.
- Robotron's own timings, written as `start(DYING, 100 * hz // 60)`,
  broke the game on the Spectrum: in code the expression is computed in
  the type its context wants (u8), 100 * 50 wraps, the death lasted a
  few frames. As `const T_DYING = 100 * hz // 60` the build computes it
  with whole numbers.

**Lesson.** A rescaling is only exact where the numbers are continuous;
small integer timings need a rate, not a rounding. And constants folded
in the game's types surprise: put arithmetic on build constants in
`const`.

## 2026-11-30 — Scene timers: Robotron's waves without a clock by hand

**Context.** bd mynos-3rsx.11: Robotron's grunts speed up every 150
frames and enforcers arrive every 200, two at most at once. The game
kept two counters, reset them in `setup_wave`, and stepped them from the
scene's `update` while the arena was not frozen: twenty lines of
bookkeeping. SPEC A8 had designed scene timers (`every N [while C]:`,
`after N:`) but they were not built, nor was `Grunt.count`.

**Design.**
- A timer is a line of the scene, beside `enter:` and `update:`. Each
  has a u16 counter that is one of the scene's variables, so `enter`
  zeroes it for free. The timers run after the actors and the world's
  step (the loop's step 7), in a `Scene_timers` procedure.
- `freeze` stops them (the same test as the actors'); `thaw` restarts
  the `every`s, as LIBRARY D72 says, but not the `after`s: an `after`
  restarted by `thaw` would run twice.
- `every N while C` counts only the frames with C true. For Robotron's
  arrivals (`while enforcers_due > 0 and Enforcer.count < 2`) this means
  a full period after an enforcer dies, where the code by hand let one
  arrive at once: a small change in pace, kept because it is the
  simpler rule to read.
- A constant N is a vocabulary time, rescaled to 50 Hz like `life` and
  `safe`: Robotron's constants lose their `* hz // 60`.
- `Pool.count` is counted when read (a loop over the alive bytes, ~20 T
  a slot), not kept by `spawn` and `kill` as the SPEC said: the pools
  are small, and a kept count would have to follow every path that
  frees a slot (kill, die, clear, bounds, life, go).

**A false alarm.** The new test stopped logging after frame 32 on the
MSX1 and not on the Spectrum. Nothing hung: a scenario's frames include
C-BIOS's boot, and 200 frames were not enough on the MSX (the other
tests use 400).

**Lesson.** When the design already exists, building it is mostly
deciding the corner it left open (here: what `thaw` does to an `after`).
And a test's frame budget on the MSX starts at power-on, not at `main`.

## 2026-11-30 — Robotron's peak wave on the Spectrum 128K, measured

**Context.** bd mynos-3rsx.12: round 2 had estimated wave 8 (14 grunts,
3 hulks, 8 electrodes, 4 humans, enforcers and sparks) at ~185 kT a
frame on the 128K against 141.8 kT for two frames, and left the choice
(smaller pools, fewer redraws, or slowdown) until the sprite engine
could be measured.

**Measured** (run_zx with COSTS=1, a build that starts at wave 8's
row; 120 frames of play): standing still, 52.3 kT a frame on average,
1 frame in 120 using the whole frame; walking and shooting, 44.4 kT
(the grunts die), about 1 in 25 full. The game runs at 50 Hz with an
occasional late frame: no smaller pools. The KEEP feature (unchanged
sprites neither erased nor redrawn) and the 50 Hz rescaling had already
taken the estimate's margin away.

**Found on the way.** `Grunt.count == 0` (the end of a wave) counted 14
slots every frame, 640 T; a comparison of a pool's count with 0 now
calls an `any` helper that stops at the first live slot (21 T).

**Lesson.** Estimates made before an engine exists are for deciding
what to build, not what to cut: measure before shrinking the game.

## 2026-11-30 — Castle of Shadows played to the exit

**Context.** bd mynos-3rsx.16: castle.zt's scenarios walked, jumped,
died and opened one door with keys poked; no test took the keys, crossed
the spikes or reached the exit.

**How the route was found.** A copy of castle.zt that logs, every 8
frames, the room (`castle.cur`), the knight's position, the keys and the
hearts; then the route built a room at a time, a jump at a time, from
those logs (dbg frame + ~301 = the input's frame). The real ROM, without
the log, plays the same route to VICTORY on the MSX1 and the MSX2.

**Findings.**
- A tap of SPACE is a cut jump (`cut -1.5`): 16 frames held reach a
  platform three rows up, with 2 pixels to spare.
- The tile actions read the tile under the centre: walking fast past a
  key while falling misses it; the library's key needs a step back.
- `hazard` respawns at the room's entry unless `safe`: a hit just before
  the spikes (the dungeon's bat) carries the knight over them.
- msxdsl's ROM, given the same input, matches up to frame 698; at 699
  Zeta's knight, landed a pixel further on the belfry's platform, takes a
  coin msxdsl's does not, and the games part (msxdsl's dies in the great
  hall). Filed as a bug of its own.

**Lesson.** A deterministic game is a test oracle only as long as the
two builds agree to the pixel; log the state, not the screen, to find
where they part.

## 2026-11-30 — Sky Raid in Zeta, MSX1 and MSX2 from one source

**Context.** bd mynos-3rsx.6 asks for Sky Raid on the MSX2. msxdsl has
two files (skyraid.py, 782 lines; skyraid_msx2.py, 804); the Zeta game
is one file, the machine's differences in `when msx2:` blocks.

**What the game needed** (built on the way): `map M = csv` and `tiles …
names csv` (the art's own tables); CSV cells that name a constant
(`weaver`) or are empty; `Pool.count`; the scroller's `map_at`,
`vaddr`, `poke`, `put`, `refresh` (screen rows, on both scrollers),
`state`/`filled`; `draw … first` (the ship out of the MSX1's
multiplexer rotation: msxdsl's `rt_dl_rotk`, already in the runtime);
`vdp.copy`'s source offset; and the MSX2's Scroller hardware: msxdsl's
HWScroller written as runtime routines (hwscroll.asm), its split on a
new H.KEYI hook.

**Findings.**
- A tile number times 8 in an address wrapped at 256 (`vdp.PATTERNS +
  terrain.WATER0 * 8`, 135 × 8): the water rippled in the wrong place.
  The arithmetic now widens an 8-bit operand in a 16-bit context, which
  is what SPEC A6 meant by "the context's type".
- The default colours: the SPEC says a black border, the build left
  C-BIOS's blue; `screen` now sets white on black, black border.
- The test reader looked at the name table at 0x1800 only; with two
  tables it read the one behind half the time. It reads NAMBAS now.
- With a line interrupt `halt` wakes twice a frame: the game ran two
  frames in one and scrolled twice as fast. `wait frame` waits for the
  frame counter when the split is installed (msxdsl does the same).
- I rebuilt the test compiler while a suite was using it: that run's
  results do not count (they were rerun).

**Result.** On the MSX1 the Zeta ROM and msxdsl's show the same
picture, pixel for pixel, at frames 520 to 1800 of a game (the river,
the squads, the air base, the boss's fortress, GAME OVER) and in the
attract mode's first run. On the MSX2 the same game but for one line of
scroll. 615 lines of Zeta (with its scenarios) for 1586 of msxdsl's two files.

**Lesson.** A port to the pixel is the strictest test a compiler gets:
three of the four bugs above were invisible in every scenario that only
read text.

## 2026-11-30 — Scroller cells on axis x

**Context.** bd mynos-3rsx.18: the horizontal Scroller cells was
designed (LIBRARY L5) and not built. msxdsl's HScroller fills the table
behind whole rows at a time (the rows are contiguous in VRAM, one address
set-up a frame, the source jumping by the map's width).

**Done.** runtime/hscroll.asm ports it (without the smooth maps), on the
vertical scroller's variables, swap and HUD copy; maps of any width from
32 up (`txt` and `csv`); a test that scrolls a 64-column map to its end
and reads the flags of a wall and the tile of a gem from the view (right
the first time, after two `jr` that the routine's length pushed out of
range).

**Not done.** The MSX2 (its sprite tables sit where the second name
table goes, as for the vertical one), the Spectrum, the smooth maps.

## 2026-11-30 — The MSX2's bitmaps: screen 5, images, Canvas, BitmapWorld, topdown

**Context.** Ruins of Ixtal (bd mynos-3rsx.6) needs screen 5: an image
sheet in a VRAM page, rooms drawn with VDP commands, palette fades, a
top-down hero. msxdsl's runtime, which Zeta's is, already had the low
level (the RLE image loader, the command engine's waits, the palette
steps, screen 5's set-up); the compiler had none of it.

**Done.**
- `screen bitmap16`, `palette P = pal "f.pal"` (JASC, to 0..7),
  `palette P`, `fade A, B, n`; `image I = png … cells (w, h) palette P`
  (pixels to the palette's nearest entries, 128-byte lines as the
  loader's RLE tokens); `vdp.cmd.fill/copy/copy_t/wait/busy`: the code
  fills msxdsl's command block (rv_vcmd) and calls a routine that issues
  it once the engine is idle.
- Canvas as a compiler object (its pages in RAM, its flip in the frame
  interrupt); BitmapWorld and the topdown controller as Zeta text
  generated by the library, like `Aim`: the room change is msxdsl's
  state machine, written in Zeta.
- Tests: bitmap.zt (a sheet drawn with HMMM, LMMM and HMMV, then a fade),
  canvas.zt, bworld.zt (Ixtal's rooms: a room shown, its slimes spawned,
  a room change in 51 frames, a chest set), topdown.zt (a wall stops the
  hero at x 114).

**Findings.** The test reader printed screen 5's bitmap bytes as text;
it reads characters in screens 2 and 4 only now. The VDP's sprite
patterns in screen 5 live at 0x7800, past the 14 bits rt_vcopy
addresses: R#14 = 1 around the copy.

**Lesson.** Writing a library object in Zeta itself (generated text)
was faster and safer than writing it in the compiler: the type checker
and the code generator were already tested; only the text was new.

## 2026-11-30 — Ruins of Ixtal in Zeta, and why its title was black

**Context.** bd mynos-3rsx.6's second game: msxdsl's Ruins of Ixtal, a
128 KB MegaROM in screen 5 (869 lines of Python). The Zeta version
(tests/zeta/games/ixtal.zt, ~700 lines) uses what this day built: images
and palettes, Canvas, BitmapWorld, topdown, scripts; and three more
pieces: PT3 songs (msxdsl's player was in the runtime; the tone and
volume tables ported), MegaROM data banks (the image sheets' lines in
banks 2.., loaded with the interrupts off), sprites with a game palette
and a sheet's row.

**The black title.** Everything drawn, the palette right, the screen
black. A `main` that drew the same things showed them; the same `main`
followed by `run` did not. Diffing the two programs' assembly: `run`
emitted its own `screen tiles` before the scene loop (screen 4 on the
MSX2), undoing `screen bitmap16`. `run` now keeps a screen the code chose.
The other bugs on the way: two loops of the same `k` in one procedure
defined the local twice (a name reused now gets its variable again);
an object's members could be read but not assigned (`world.pages = 3`).

**Result.** The title and the first room are pixel for pixel msxdsl's
ROM's, at frames 500 and 700 under the same keys; in the next room the
slimes walk elsewhere (the scripts' random waits). The home is nearly
full (32 KB, 23 bytes to spare when a debug log was added): code banks
are the next need.

**Lesson.** When a picture is right in one program and wrong in another,
diff the generated code before reading the runtime: the compiler had
added a statement nobody wrote.

## 2026-11-30 — MegaROM code banks by rewriting the calls

**Context.** Ixtal's home (32 KB) was full to 23 bytes; the next game
needs code in banks. msxdsl places code with a linker and trampolines;
Zeta's generator wrote every procedure into one stream.

**Design.** `proc … bank N`. The generator cuts each banked procedure's
text out of the stream into its bank's buffer, then rewrites the
`call`/`jp` lines: from the home to a banked procedure, from a bank to
another bank, and from a bank to anything in the home (a procedure or a
runtime routine: the home's second half is bank 1 and may not be mapped)
each become a call to a trampoline in page 1 (`tr_B_label`: save the
mapped bank, map B, call, map the old one back; A crosses in AF'). The
tables and strings move to page 1, so banked code reads them whatever is
mapped; the interrupts map bank 1 while they run. Text rewriting rather
than a new IR: every runtime call the generator emits, by whatever path,
is a `call` line, so one rule covers them all.

**Checked.** Ixtal with six procedures in banks 2 and 3 (16
trampolines): the same pictures at frames 500, 700 and 1300 as without
banks; tests/zeta/games/banks.zt (procedures calling across banks, the
home, the runtime, reading tables, waiting frames from a bank).

## 2026-11-30 — The 128K's code banks and paging

**Done.** The MSX's code banks carried to the 128K: `proc … bank N` (1,
3, 4, 6, 7) at 0xC000, trampolines writing port 0x7FFD (the home is
bank 0), the frame interrupt with bank 0 in, the tables under 0xC000; the
generator cuts the banks out of the assembled image after `rom_end` and
the .z80 snapshot stores each in its page. banks.zt is now one source for
the MSX2 MegaROM and the 128K (banks 3 and 4 exist on both; `megarom` is
ignored by a ZX build). `ula.shadow(on|off)` and `ula.bank(n)` are built
for games without a world or a scroller, the program under 0xC000 with
`ula.bank`, not with code banks (the same port, a shadow copy each).

**Not done.** `ula.draw_to`: the ZX runtime's drawing routines have
their screen's address fixed at build time (the `;@scr` lines the SHADOW
feature rewrites); drawing on either screen at run time means a variable
base in every routine that touches the screen. Canvas on the ZX rests on
it.

## 2026-11-30 — Castle and msxdsl frame for frame (mynos-3rsx.20)

**Symptom.** Under the escape scenario's keys msxdsl's Castle took one
coin less at frame 699 and the two games parted: "the knight lands a
pixel behind".

**Diagnosis.** A per-frame trace of both ROMs (run_rom's new `SAT=a..b`,
`HITS=sym:labels` with `HITMEM`, `MEM`) put the first difference much
earlier, at the first room changes, and the landing was only where it
showed. Seven causes, one under the other:

1. The second room change missed a vblank: `zw_load` (704 cells in runs
   of a count and a tile, ~67 T a run and 26 a cell, then 88 bytes of
   taken bits at ~67 T each) brought the frame to ~54 kT against
   msxdsl's ~49. Fix: the rooms are now fills (runs of 8 cells or more,
   written eight at a time) and literals (copied by `ldir`), the taken
   bits skip their zero bytes faster: 35 kT to 11-22.
2. The actors a room change spawns moved a frame late: msxdsl's
   `world.go_edge` runs inside `Hero.update`, before the other actors
   update; Zeta stepped the world after all of them. Fix: the world's
   hero part (edges, pickups, doors, hazards; `edges`) right after the
   hero's behaviour, the rest (`late`: tile animation, the hud) after
   the actors, as msxdsl's Play.update.
3. The bats' waits: `rand(64)` took the high bits (`srl a` × 2),
   msxdsl's `sys.rand(64)` the low ones (`and 63`). Fix: a power of two
   takes the low bits, as msxdsl; the same seed gives the same waits.
4. `Play.enter` took two frames more: `zw_forget` cleared 1056 bytes at
   ~48 T each (now pushes, ~7), and `start` uploaded the world's tiles
   again (45 kT) though the title had loaded them: a game that calls
   `w.load_tiles` now keeps that job (msxdsl's world.enter does not
   upload them).
5. The spikes hid the knight a frame later: msxdsl checks them inside
   Hero.update, before the draw. Fix: `w.hero_step`, the hero's part of
   the step where the game puts it (castle.zt: after `move_()`); the
   automatic one is then left out.
6. The tile animation: a frame every `every + 1` calls, its counters
   reset by `start`; msxdsl's every `every`, set once at boot, and
   skipped while a room waits for its upload (`zw_busy`).
7. The game script's own: the title's Intro keeps its x (msxdsl's one
   Intro is never moved back), `inks()`'s wait before the thirds, the
   spikes skipped in the frame `safe` runs out (`grace`). Also the
   display goes off before the room is decoded, not after (no line of
   the next frame shows half a room).

**Result.** Over the escape route's 3000 frames the two ROMs' sprite
tables are equal in every frame but the room changes' (msxdsl empties
its table while the display is off), and the screens equal but in
single transition frames (a flame's upload half-way through the raster,
the room's upload spread differently).

**Lesson.** "A pixel behind" was the last visible step of a chain that
began at frame 472; comparing the first differing frame, not the
reported one, found it. Behaviour order (who moves before whom, what the
draw sees) is part of a port as much as arithmetic.

## 2026-11-30 — The scrollers' rest: follow max, carried actors, checkpoints, axis x on the Spectrum, cells on the MSX2, smooth maps (mynos-3rsx.18)

**Done.**
- `follow A, margin (m0, m1), max n`: on the hardware scroller (a step
  is a pixel) up to n steps a frame, each while A is out of the margins
  (followmax.zt: a diver sinking 2 pixels a frame held at line 120 with
  max 3; with max 1 it sinks past).
- `actor A … scrolls with VIEW`: every live A moved with the scenery
  after the view's step, by `auto` or by `follow` (carry.zt).
- `checkpoints CP`: generated in Zeta by lib.ml as BitmapWorld's members
  are (`__view_check`, `__view_reach`, `__view_restart`, ROM tables of
  the rows and xs); the scroller's member names fall back to `__o_m`
  when the object has one, and a member procedure without arguments may
  be called without brackets (`view.restart`). The travel's direction is
  the list's order. With `follow`, `reach` runs after its step with the
  followed actor's feet (checkp.zt).
- Axis x on the Spectrum: the ZX build loads hscroll.asm too (zx.asm,
  last in the alphabetical order, replaces its VRAM routines): the same
  state machine and frames, the view rebuilt from the map's columns into
  zw_room at the swap and drawn by zw_rows, only the cells that changed.
  hscroll.zt gives the same logs on msx1, msx2, zx48 and zx128.
- Cells on the MSX2: screen 4's sprite tables sit at 0x1C00, the MSX1's
  second name table; the second table goes to 0x3C00 instead, over the
  sprite patterns past the first 128 of 8x8 (an error counts them when
  the game uses more). `ZS_NT1` in the runtime.
- `Scroller smooth` (L6), msxdsl's Tilemap.smooth_scroll and its
  HScroller over it: the compiler makes the map's pairs of neighbours
  (P), and for each step s the pattern 128 + s·P + p, a's pixels shifted
  by s·8/steps then b's, two colours a row (a third an error naming the
  pair); the flags of a pair those of its left tile. The runtime is
  hscroll.asm under `;@if SMOOTH`: the fill adds tsub·P to each byte, the
  step walks sub 0..steps−1 before the next column, ahead_x and world_x
  carry the sub-step's pixels, the flag lookups add them to the pixel x.
  smooth.zt: 127 steps of 2 pixels to the end of a 64-column map, the
  view moving 2 pixels every 4 frames.

**Not done.** `bank` (the map in a bank: the runtime's routines read it
directly), the 128K's second screen for the view (the shadow screen is
the world's machinery; see the STATUS line).

## 2026-11-30 — A scroller in a bank; the 128K's banks lacked the IM2 table

**Done.** `Scroller … bank N` on the MSX's MegaROM: the scroller's data
(the map, the flags, the rows' addresses) and the runtime's routines
that read them (zs_*, zsx_*, zh_*, zw_tiles, zw_rows; not zh_vblank and
zh_split, which the interrupts run, nor the RAM labels) go to bank N's
text; the generator adds their labels to the banked ones, so the home's
calls (the procs' and now also the home routines') go through the
trampolines, and the bank's calls to the home through bank 1's
(hwbank.zt; checkp.zt's cells in bank 3 give the same logs).

**Finding.** On the 128K the scroller in bank 3 reset the machine after
its first frames. The 128K's interrupt is IM2 through a table at 0xFE00
and a jump at 0xFDFD, both in the 16 KB at 0xC000 that a code bank
replaces: an interrupt while a bank is in jumped through zeros to 0.
banks.zt passed by luck (its banked procs are short). Fix: every bank of
the 128K ends with the same jump and table (`bankN_end <= 0xFDFD`).
The scroller's routines on the Spectrum stay unbanked all the same: they
share the sprites' drawing (exx, af'), which the trampolines' `ex af,af'`
would break; an error says so.

**Lesson.** A bank switch replaces everything in its window, the
interrupt's furniture included; a test that passes on short banked code
says little about interrupts.

## 2026-12-01 — ula.draw_to and the Canvas on the Spectrum (mynos-3rsx.19)

**Done.** The ZX runtime already had a screen chosen at run time: its
code is in RAM, every instruction that names the screen is marked
`;@scr` and zx_flip flips bit 7 of their bytes (0x40/0xC0), which the
128K worlds use for their second screen. `ula.draw_to(5|7)` is that
flip (when the target changes) with bank 7 kept at 0xC000 from the boot
(the program under 0xC000; IM2's table then sits in bank 7). The Canvas
on the Spectrum is new code that reads the back page from g_zc_back
(zc_blit, zc_fill, zc_copy, zc_show, the interrupt's zt_canvas_vblank),
over images converted to bitmap, mask and attributes per cell.

**Finding.** A sprite drawn after `ula.draw_to(7)` and `ula.shadow(on)`
never showed, and wrote into the program: port 0x7FFD's copy
(rv_7ffd) started at 0x10 (bank 0 at 0xC000), so `ula.shadow(on)` wrote
0x18 and unmapped bank 7. The boot meant to set it to 0x17 but asked
`used`, which does not yet hold the routines' dependencies when the boot
is printed. Fix: the copy's first value is 0x17 when bank 7 is kept,
set where the runtime's RAM is laid out (the routines known there).

**Lesson.** A copy of a write-only port must start as the boot leaves
the port; and what the generator knows depends on where in it one asks.

## 2026-12-01 — The 128K's vertical scroller on its second screen (mynos-3rsx.18)

**Done.** On the 128K the vertical scroller drew each new view on the
screen shown at the swap: ~110 kT, a frame that lasted two. Now (feature
SCROLL2, bank 7 kept at 0xC000 when the program fits under it) the next
view goes onto the hidden screen ZS2_K rows a frame while the step fills,
its cells compared with what that screen shows (zx_hm5/zx_hm7, the
world's history maps); zx_map and zx_amap keep describing the screen
shown, so the sprites' erase stays right. At the swap: the last rows,
the sprites erased, the HUD's rows copied across (lines and
attributes), the hidden map into zx_map, the attributes' map copied from
the hidden screen's own attributes, zx_flip, and the port written by the
next frame's interrupt (zs2_vblank), not mid-frame.

**Measured** (scroll.zt, 128K): first try 37 kT a frame on average and
the swap 70.9 kT, over the frame: the swap rebuilt the attributes' map
cell by cell and the next step's start copied two views. Then: row
bases computed once a row, the attributes' map taken from the screen
(ldi), the view read from the map in place, the shown map's history
copied a row at a time with the rows: 26.5 kT on average, the swap at
most 65.7 kT. Higher on average than one screen (13.5 kT) because the
hidden screen is two rows behind, but no frame lasts two and nothing is
drawn under the beam.

## 2026-12-01 — LANDFALL in Zeta, phase 1: the title and the ending

**Done.** The owner's LANDFALL (msxdsl, four genres on an MSX2 MegaROM)
is being ported phase by phase (tests/zeta/games/landfall.zt). Phase 1,
its title and ending, needed screen 8 in Zeta: `screen bitmap256`, mode
8 images (GRB332 as msxdsl's grb332, a 256-byte line as two of the RLE
runs the screen 5 loader reads, loads split at 254 of them), and
`vdp.print` over the runtime's multi-mode text (rt_tb_*, the TBX variant
msxdsl's runtime already had). BitmapHud's numbers are written in the
game as two procs (five digits and a fixed 0, blank cells), which is all
the title and the ending use of it.

**Measured.** Both screens are the same as msxdsl's ROM pixel for pixel,
the blink of PUSH SPACE included, measured from each scene's enter. The
title shows 2 frames earlier than msxdsl's from the boot: msxdsl's main
starts a frame after its boot and its first enter takes one more (the
boot's work, not the drawing). The first try showed the picture while it
loaded: msxdsl draws every enter with the display off (common.begin,
scenes.show); the port does the same with vdp.hide / vdp.show.

**Size.** title.py and ending.py: 154 lines of code (docstrings and
comments left out); the Zeta of both scenes, the game's shared state
and the strip: 100.

## 2026-12-01 — LANDFALL in Zeta, phase 2: Caves

**Done.** caves.py in Zeta (tests/zeta/games/landfall/caves.zt): the
platformer down the shaft on the hardware scroller, the jetpack, the
lifts, the crawlers, the moths' script, the drippers, the checkpoints,
the card, the airlock and its door, the fades in the frame interrupt.
LANDFALL's own recorded run (tests/runs/caves_full.txt, 213 segments)
replayed on both ROMs from their first Caves.update, the frame counter
aligned: the screens are msxdsl's pixel for pixel to the airlock's fade,
and the run ends with the same 5300 points.

**The library it needed** (each with a test or the run as its check):
fixed sprites (`actor … slot N`, `sprites.hide`, the shadow SAT flushed
in the interrupt; a killed actor's sprites hidden, as msxdsl's kill);
sprite groups (`group G`, `sprites.load(G)`); mode 2 sheets with shared
colours (`shared`: a line's colours over all the frames, the planes
split by them); tiles with a palette and their flags from a CSV, at any
base; `screen tiles nofont`; the hardware scroller's `show_rows`,
`span_v`, `span_h`, `world_y`, `top`; `world W` on an actor (the object
its body reads) and a body box without the flag; a scene's `vblank:`
(it was parsed and dropped); M as fire2 on the MSX keyboard.

**Findings, in the order the comparison found them.**
- The pilot drawn twice a frame: the platformer controller adds an
  `update:` running its own control and draw when the actor has none;
  Caves calls its actors' methods in caves.py's order, so each has an
  empty `update:`.
- 8x8 sprites: the screen set 16x16 only when the game had patterns
  outside the groups.
- The pilot landed 3 pixels high when the view stood between two tiles:
  the body's move snapped to the screen's 8-pixel grid; msxdsl's
  Body.move with a vertical scroller (SCROLL_Y) snaps to the tiles'
  edges, 8k - phase (world_y & 7). Zeta's move_ does the same now for a
  hardware scroller.
- The blaster never fired: Zeta's default fire2 on the MSX was trigger B
  only; rt_joy now reads M too (SPEC: "fire2 (M and B)").
- A bolt killed nothing: `kill` in Zeta returns from the method, msxdsl's
  self.kill() goes on; the port does the rest first.
- Generator: an 8-bit operation whose second operand was the pool's
  `self` read it from memory, where the method keeps it in C
  (`4 + self` in the fixed sprites' slot): bin8 uses C now.

**Not equal yet.** Caves' enter lasts 19 frames, msxdsl's 15 (the
VRAM fills of the mode change and the uploads); the comparisons run from
each scene's start.

**Size.** caves.py: 755 lines of code (no comments, docstrings or blank lines); caves.zt: 624. The port follows caves.py method by method; the library pieces above are where Zeta saves, the per-method code is about as long.

## 2026-12-01 — LANDFALL in Zeta, phase 3: Base

**Done.** base.py in Zeta (tests/zeta/games/landfall/base.zt): nine
flip-screen rooms in screen 5 (BitmapWorld) under the bitmap HUD strip,
the pilot on foot (topdown) with its blaster, the sentries' patrol script,
the turrets' aimed zaps, the switches and their doors, the terminal typed
over the strip, the hangar double-buffered with the rover a software
sprite over page 3's clean copy, the gate, the drive out and the fade.
Compared with msxdsl's ROM from Base's first update (start_phase 3):
3200 frames of a run identical to the pixel, and the hangar (pokes put
the pilot there) identical to the frame Run starts. Caves' recorded run
still identical to the airlock.

**The library it needed.** BitmapWorld: msxdsl's fades (8 palettes each
way, the start one left out, where Zeta wrote 9: one frame more each
fade), `fade_out`/`fade_in` tables, `cells_per_frame`, `pages` 1 or 3 (the
spare page drawn by the room change and by `set_tile_at`, never in the
loaded frame), `bank N`; topdown's step bounded at x 240, y 176 as
msxdsl's TopDown.move (Zeta let a step past the edge through); `clear A`
hides the fixed sprites as msxdsl's clear; `const … bank N`; a banked
scene's `vblank:` kept in the home; POKES=symbol+N in the runner.

**Findings.**
- A room change lost a frame: the loaded frame copied the 192 cells with
  a Zeta loop; msxdsl's load_room is an LDIR. It is one now.
- `image.load` from banked code returned to bank 1, not to the caller's
  bank (zt_img_load_b): it restores rv_bank now.
- Base's code filled the home, Caves' procs moved to bank 1 and every
  call from its actors (bank 6) went through a trampoline: Caves' run
  lost a frame where a bolt kills a crawler (the frame at 55 of 59.7 kT)
  and the run diverged. Caves is in bank 6 now, as base.py's phase is in
  its bank; and the frame's dispatcher no longer calls an `update: pass`
  (about 2 kT a frame of trampolines into empty methods).
- The page-1 tables' overflow now says which tables are the largest.
- Comparing two ROMs a frame at a time: the runner's frame labels are not
  the frame interrupt's, so pokes and keys land on an update or the next
  by chance; the frame counter read at each update (HITS with HITMEM) is
  the reliable clock (during an enter's loads, with the interrupts off,
  it misses frames: it times the game, not the screen).
- LANDFALL's recorded Base run (tests/runs/base_full.txt) does not replay
  in packages/msx's emulator, msxdsl's ROM included (the pilot walks onto
  the sparks at once): openMSX's input timing; not chased.

**Size.** base.py: 709 lines of code; base.zt: 638.

## 2026-12-01 — sshd forwards local ports (nettools 1.1, mynos-c9g3.1)

**What.** `sshd` accepts OpenSSH's `direct-tcpip` channels (`ssh -L`,
`ssh -W`): the backend opens the TCP connection (netd in MyNOS, Unix
sockets in the host's test) and the channel carries its bytes both ways,
within the windows as a session does. To MyNOS itself only by default
(127.0.0.1, localhost); `sshd -F` anywhere. For the display over the
network (mynos-c9g3): a VNC server on MyNOS reached through SSH.

**Two choices.**
- The connection is made by a thread of its own: the connection's reader
  must stay free to read the window's adjusts, and a connect may wait.
- A forwarded channel must be confirmed before its first byte goes to
  the client. The channel is created with no window (`C.create`), its
  pump may start at once and waits in `send_data`; `set_peer`, after
  the confirmation, gives it the window.

**Found.** OpenSSH's `ssh -W` says "stdio forwarding failed" for a
refused channel at `LogLevel=ERROR`, not the reason the server gave:
the test reads the refusal in the server's log. MyNOS's sockets have no
half close, so the client's EOF does not reach the forwarded server
(the host's test shuts the write side; MyNOS's sshd leaves it open).

**Tests.** tests/nettools/interop.sh, OpenSSH against the server on the
host: `ssh -W` to an echo server (a word, 1 MB both ways), `ssh -L`, a
refused destination. In MyNOS (QEMU, i386, a clean disk): OpenSSH's
`ssh -W 127.0.0.1:80` and `ssh -L` reached MyNOS's httpd (200, the
listing), a destination elsewhere refused. On the Pi: not yet.

## 2026-12-01 — LANDFALL in Zeta, phase 4: Run

**Done.** run.py in Zeta (tests/zeta/games/landfall/run.zt, the course's
tables in run_tables.zt made by run/make_tables.py with run.py's
arithmetic): the road on a second hardware scroller whose rows make_row
makes as they come in, the HUD rows under it by the line interrupt, the
rover, the haulers and drones, the energy cells, the relays, the night's
16 palette steps in the frame interrupt, the wreck, GAME OVER. LANDFALL's
recorded Run plan (tests/runs/run_full.txt) replayed on both ROMs from
Run's first update, the frame counter aligned: msxdsl's screens to the
pixel to GAME OVER and the title, the same 110, but for one line at the
HUD's split in the frames of a night step (the split a line earlier in
msxdsl's ROM) and the first three frames, while the display comes on.
In packages/msx's emulator neither ROM reaches the beacon with the plan
(openMSX's input timing, as Base's).

**The library it needed.** Two Scroller hardware in a game: the second's
runtime a renamed copy (zhb_*, ZHB_*, its data), each in its bank, both
vblanks in the frame interrupt, a split trying both, both off at a
scene's enter (that also fixes Caves -> Base: the shaft's vblank went on
writing R#2 and R#23 in Base). A road: `Scroller hardware(make_row, tiles
T, length N, buf B, …)`, its RAM ring, `road.tiles()`; `tiles … bank N`;
`Aim(…, bank N)`; sprites `overlap` (msxdsl's planes side by side, the
second CC-mixed).

**Findings.**
- `const … bank N` tables of u16 were emitted with `db`: the low bytes
  only (row 268 read 12). They are `dw` now, as page 1's.
- The road's row proc never ran: put_row calls it through an alias
  (`zh_rowproc equ p_make_row`), which the bank rewriter took for a home
  label and called through bank 1's trampoline. The alias is the
  scroller's bank's now.
- The assembler wants a skipped `if` branch's labels too: a scroller
  without a road defines its road names as 0.
- A table in a bank is for that bank's Zeta code only: Base's fades, put
  in bank 7 to free page 1, were read by the runtime's palette routine
  through a trampoline to bank 1, and the screen went white. They are in
  the home again.
- A poke into the frame counter during an enter's `wait frame` changed
  the enter's length: the comparisons poke it after the enter.

**Size.** run.py: 651 lines of code; run.zt: 557, and 62 of the tables'
generator (run.py computes them in its own module).

---

## 2026-12-01 — MyNOS BASIC, phase 1: the meaning before the code

**Done.** `doc/decisions/basic.md` (mynos-pa14.1): what the owner's
choices of the day (strada 1: a BASIC only for MyNOS) leave open, fixed
with examples that are tests (a `basic` block and its `output`).

**Choices worth remembering.**
- An exact fraction is printed with its first 10 decimals cut, not
  rounded, and `…`: what is shown is the beginning of the true
  expansion. `~` marks the approximate numbers only. So `10 / 3` shows
  `3.3333333333…` and `SQR(2)` `~1.4142135623731`, and neither lies.
- An approximate number is compared by the fraction it really is:
  `APPROX(0.5) = 0.5` is true, `APPROX(0.1) = 0.1` false. `=` has no
  tolerance, `CLOSE` has one.
- The quota on digits (10 000 for numerator and denominator) is what
  makes Esc work inside arithmetic: one Num operation cannot be
  interrupted, so each must be short.
- The first example of a growing fraction was `x = x / 3 + 1 / 7`: its
  denominator gains half a digit a step, so the quota comes after 21 000
  steps, each with a gcd of thousands of digits: minutes, not a test.
  `x = x * x + 1 / 3` doubles the digits a step and stops at the 15th.
- A label is `name:` at the start of a line, and `TICK : TICK` (two
  calls of a SUB) reads the same: a label cannot have a SUB's name.
- Lists and dictionaries are values (copied on assignment and into
  procedures), so no two names see one list, and SPAWN can later pass
  them as messages.
- Jumps have constant targets, so `RUN` checks them all before the first
  statement: a GOTO into a block or out of a procedure stops the program
  before it prints anything.

**Lesson.** An example that is also a test must be cheap to run; a
small change of formula turned an example of minutes into one of a
millisecond.

## 2026-12-01 — MyNOS BASIC: the look, chosen on a page

**Done.** The palette, the colours at power on, the font, the cursor
and the first screen, chosen by the owner on a page that drew six
screens (power on, `LIST` and `RUN`, numbers and errors, `ASK$`
waiting, `EDIT`, graphics) with three palettes and a first font, live
as each choice changed. Written into `packages/basic/palette.txt` and
`packages/basic/font.txt` (draft 2), and "The look" in
`doc/decisions/basic.md`.

**Symptom.** The owner said "I chose everything on the page", and
nothing had reached this session.

**Cause.** The page kept the choices in the browser's own storage:
right for remembering them between visits, invisible to anyone else.
Four of the six points to choose (zero, errors, cursor, first screen)
had no control at all, only a description.

**Fix.** A control for each point, and a button that writes the whole
choice where the session can read it. The choices already made in the
browser stayed, because the page kept its address.

**Choices worth remembering.**
- The border has the background's colour: it is there, and `BORDER`
  shows it, but the first screen is one field of night blue.
- The font is drawn as text (a code point, then 8 rows of `#` and `.`),
  so a character is changed with an editor and a diff shows it.
- Errors in their own colour (orange), unlike the machines of then:
  the colour tells an error from a program's output.

**Lesson.** A page that asks for a decision must hand it over: the
choice is finished when the one who builds can read it, not when it is
clicked.

## 2026-12-01 — MyNOS BASIC: the interpreter, tested on the host

**Done.** `packages/basic`: `number.ml` (Num behind one module, the
quota on digits, the printing with `…` and `~`), `value.ml` (texts,
lists, dictionaries, exact JSON), `lexer.ml`, `parser.ml`, `interp.ml`
(each unit compiled to instructions, the blocks made jumps),
`repl.ml` (Ready.). `tests/basic/host.sh` builds it with `ocamlc
-custom` and Num's C stubs in the dev container, and runs the
Markdown examples as tests in a second.

**Choices worth remembering.**
- A FOR keeps its limit and step in the frame, under the loop's
  number, not on a stack: a GOTO out of a loop leaves nothing to undo,
  as the decision asks.
- A Break waits inside the program: the host's `on_break` runs a
  nested Ready.; CONT returns from it, and the program goes on where it
  was, even deep in procedures. RUN there raises, and unwinds the
  stopped program.
- Lists and dictionaries are copied on change without reference
  counts: one stored in a second place is marked shared, and the first
  place that changes it takes its own copy.

**Symptom.** Every IF and every FOR ran as if their jumps were missing,
or the compiler died with Not_found.

**Cause.** The jumps found later were kept in a `Hashtbl` keyed by
(unit, position), the unit a record with a mutable counter: its hash
changed as instructions were added, and the entries were never found
again.

**Fix.** A table per unit, keyed by the position alone.

**Lesson.** A `Hashtbl` key is hashed by its contents: never a record
that still changes.

## 2026-12-01 — MyNOS BASIC: the window, tried in QEMU

**Done.** The screen, the window, the screen editor, EDIT, graphics
and sound (mynos-pa14.2.2, .3). `basic --test` runs the Markdown
examples inside MyNOS, and lane g of the suite does it: the 68 pass
there as on the host. A try in QEMU (a script of mine, not the suite)
typed a program at Ready., ran it, drew a circle and painted it, and
stopped a loop with Esc: the screens were as the look's page drew them.

**Choices worth remembering.**
- Text is drawn into the pixels (the Spectrum's way), and each cell
  keeps its character too: the editor reads the characters, the
  window draws the pixels, and only the cells that changed, a fill per
  run of one colour (bytecode is slow over pixels).
- The interpreter never waits for the window: it calls the host's
  `poll` every thousand instructions, which reads the events, draws
  what changed (at most 25 times a second) and says whether Esc came.
- The window's modules need MyNOS's library: `tests/basic/host.sh`
  type-checks them against its `.cmi`, copied from a built tree into
  `tmp/basic-host/mynos-lib`, before MyNOS is built.

**Lesson.** The doc's examples run unchanged in both places (the host,
MyNOS): writing the tests as the manual's examples made the second
place free.

## 2026-12-01 — MyNOS BASIC: EDIT lost the keys typed fast

**Symptom.** In EDIT, a program typed quickly (QEMU's sendkey) came out
scrambled: letters of later lines inside the first one, others missing.

**Diagnosis.** A log of the events EDIT received: three for each key
(the key, its scan code, its release), and many keys never came.

**Cause.** EDIT drew the whole page again at every event (768 cells, in
bytecode) and asked for the scan codes (raw keys, for F5): the window's
queue of events filled up while it drew, and displayd dropped them.

**Fix.** Only the cells whose character changed are drawn; after one
event, all those waiting are taken before the page is drawn again; the
scan codes stay on (F5 only comes as one), now that the drawing is
quick. Typed at the same speed, the program came out whole, and F5 ran
it.

**Lesson.** A window that draws slowly loses keys, it does not only
show them late: draw what changed, and empty the queue before drawing.

## 2026-12-01 — LANDFALL in Zeta, phase 5: Descent (the whole game)

**Done.** descent.py in Zeta (tests/zeta/games/landfall/descent.zt; the
spinner's loop, the Warden's sway and the waves in descent_tables.zt, made
by descent/make_tables.py with Python's math): the vertical shooter in
screen 8 on a scrolling bitmap world over a 24-line HUD strip, the scripted
waves, the towers and crawlers, aimed bullets, the twin shot, the Warden (a
32 x 32 figure of two layers), the canyon and the curtains. SPACE on the
title starts it, as in msxdsl: LANDFALL is whole in Zeta. LANDFALL's
whole-game run's Descent keys replayed on both ROMs from Descent's first
update: msxdsl's screens to the pixel to GAME OVER, ~8700 frames, the same
490 (the run held the lives at 3 with pokes; without them both lose).

**The library it needed.** `BitmapScroll(map …, cells …, bottom 24, …)`
(LIBRARY L3; runtime/bwscroll.asm, msxdsl's split); sprites `palette
sprite8` and `figure (32, 32)`; `vdp.putc`; an image over 16 KB in parts,
a bank each; sprite groups in banks (a loader in page 1); the images and
groups kept out of the banks the program names; the line interrupt's
splits, one dispatcher for all.

**Findings.**
- The controls were read after `halt`, so later in the frame the longer
  the interrupt's work: a LEFT -> RIGHT change reached the ship an update
  early. msxdsl reads them first thing in the frame interrupt
  (rt_input_latch); Zeta does now on the MSX (zt_input_latch), and wait
  frame takes them.
- vdp.cmd.fill doubled the colour's nibble (screen 5's two pixels a byte)
  in screen 8 too: the HUD's shade came out green. The byte is the
  screen's at run time now (zt_hmmv_col; a game with screen 8 anywhere).
- The bitmap text's glyph routine leaves the interrupts off (msxdsl's
  callers wrap it in DI / EI): after the first glyph of READY the frame
  never came. vdp.print and vdp.putc end with an `ei`.
- A sprite group's loader in page 1 called rt_vcopy's own calls in page 2,
  where the group's bank was mapped: the pinned routines take what they
  call along now.
- One frame of Descent ran past its budget: the actors' generated
  procedures (spawn, hits) were in the home, a trampoline each call from
  bank 10. They are in the actor's bank now.
- Comparing: the frame labels again (Descent's first update at 432, not
  431, for the screens; the input at the same offset).

**Size.** descent.py: 738 lines of code; descent.zt: 743, and 31 of the
tables' generator. msxdsl's BitmapHud is a library object; here its ~150
lines are the game's (the next candidate for Zeta's `hud`, L18). LANDFALL
in all: Python 3007, Zeta 2662 (+93 of generators).

## 2026-12-01 — MyNOS BASIC: the manual, whose examples are tests

**Done.** `doc/basic` (mynos-pa14.5): ten chapters of tutorial (from
the first `PRINT` to a game, Catch), the reference (statements and
commands, functions, operators), appendices (errors, keys and
characters, the palette, the old machines, the command). 81 examples
run as tests; the drawings and the music, which print nothing, are
compiled, so that a manual's program is always BASIC.

**Choices worth remembering.**
- The tests' machine has a clock of its own, which `WAIT` moves and
  `TIMER` reads: an example about time is exact and instant.
- `basic -e` and `-p` now really wait in `WAIT` (`Mynos.sleep`).
- Music in the examples is in the public domain (Frère Jacques,
  Beethoven's Ode to Joy).

**Lesson.** A manual whose examples run cannot drift from the machine:
when a statement changes, the chapter that shows it fails in the
suite, not in a reader's hands.

## 2026-12-01 — MyNOS BASIC on the whole screen, and at boot

**Done.** `basic --full`: displayd's `fullscreen`, the session started
when it is not (and ended at `SYSTEM`, a new command that leaves
BASIC). `basic --boot on`: MyNOS straight to Ready. (mynos-pa14.6).

**Choices worth remembering.**
- Not another `init.rc`, which is the RAM disk's and the same for
  everyone: a service of the package, `/disk/pkg/services/basic.rc`,
  which init starts after its own, and `--boot off` removes.
- init starts only programs in `/disk/pkg` for a package (its rule), and
  basic's is `/disk/bin/basic.byte`: `--boot on` copies it to
  `/disk/pkg/basic/boot.byte`, and that copy, when it starts, runs the
  installed one and waits for it, so an upgrade is never left behind.

## 2026-12-01 — MyNOS BASIC, phase 3: the model, the network, the services

**Done.** What the decision's phase 3 names, on MyNOS's own pieces:
`Llm` (llmd) for `ASK$`, `LISTING`, `EXPLAIN`; `Http` for `HTTP$` and
`LOAD "http://"`; `Ipc.describe` and `Tools` for `SERVICES`,
`DESCRIBE`, `CALL` (from a description alone, JSON both ways); `Tracer`
for `TRACE`. `TRY … CATCH` and `NULL` as the owner chose.

**Choices worth remembering.**
- `TRY` needs no stack: its body is a range of instructions, known when
  compiling. An error at an instruction goes to the innermost range
  around it; if none, to one around a `GOSUB` still waiting (whose
  return address is in the frame), the waiting `GOSUB`s dropped; else
  up, to the caller's frame, where the call's instruction is the place.
  A `GOTO` out of a `TRY` leaves it with nothing to undo, as `FOR`.
- The interpreter knows nothing of MyNOS: the host gives `ask`, `http`,
  `call`, `confirm`, `trace`. The tests give a fake model ("echo: "),
  a fake server for `.test` and, inside MyNOS, the real services; the
  same Markdown examples run in both places.
- The window waits in a thread for the model or the network, and goes
  on drawing, with the waiting sign turning in the cursor's cell; Esc
  leaves the thread to end by itself, its answer dropped.
- The run's record (each `ASK$` and `HTTP$`, keyed by its question)
  gives `REPLAY` the same answers, in order, offline.
- `TRY`, `CATCH`, `DATA`... are keywords: a manual's example had a
  `SUB TRY` and a variable `data`, and the tests said so.

## 2026-12-01 — Zeta: LANDFALL's tables without Python, a namespace per file, bank auto

**Symptom.** Three things that made Zeta less than a language for
MyNOS alone (mynos-3rsx.24, .25, .26):
- LANDFALL's course and waves came from two Python scripts
  (`run/make_tables.py`, `descent/make_tables.py`) run on the host: a
  game could not be built inside MyNOS from its sources.
- A game's files shared one namespace, so each file had a prefix by
  hand (`C_`, `R_`, `D_`, `r_`, `d_`) to avoid clashes.
- Every proc, actor, scene and table of a MegaROM game carried
  `bank N`, and overflows were fixed by moving things by hand.

**Fix.**
- *Build-time `fn`.* `csv "f.csv"` is a list of records in any build
  expression (`r.row`); `csv_rows`, `sorted(l, "column", reverse)`
  (stable), `append`, `error`; `fn` bodies already had `let`, `while`,
  `for`. `round` and the raw value of a `fix` now round halves to even,
  as Python's. run.zt and descent.zt compute their tables; the two
  scripts and their outputs are gone, and the ROM's tables are byte for
  byte the same.
- *Namespaces.* zt reads the game's files first; a name declared at the
  top of two of the other files becomes each file's own (written
  `FILE__NAME` before the parsing), `FILE.NAME` reaches it from
  elsewhere, a CSV's names are looked up in the reading file first.
  The 88 prefixes in LANDFALL are gone; the RAM layout changed only in
  order (the actors' fields are sorted by name).
- *bank auto.* A first build puts each auto thing in a bank of its own
  past the MegaROM and has Gen note, from the generated text, the const
  tables and the procs each proc names; then the groups (a table and
  its readers) are pinned or packed. A new check makes a table of bank
  N read from another bank an error.

**Findings on the way.**
- Analysing the syntax for "who reads which table" missed reads made
  through an object's methods (`aim.…` reading `__base__aim_vx`); the
  generated assembly is the only complete answer, and the new check
  caught it at once.
- The size checks failed on the assembler's first pass, before the
  long jumps were shortened: a bank that fits was reported full. They
  now apply only once the jumps are settled.
- A scroller's data is aligned to 256 bytes: its padding changes with
  what goes before it, by up to 255 bytes. Such banks keep that spare.
- A scroller's row proc is called from the scroller's runtime through
  an `equ`, invisible to the proc texts: pinned to the scroller's bank.
- Filling banks first-fit to the brim gave 176 trampolines against
  the 79 of the hand placement. Joining first the groups that call each
  other most (a bank with fixed code counts as one), then placing the
  blocks where the room is most, gives 95.
- The `..` of a range is not a field's `.`: the renaming skipped
  `0..MSG_N` at first.

**Lesson.** The compiler's own output is the best source for a
property of the program (who reads what, how big it is). Measure with
a real build, then decide.

## 2026-12-01 — Zeta: LANDFALL all bank auto, and the hud library (BitmapHud, HudLayer)

**Done.** Every `bank N` of LANDFALL's procs, actors, scenes and tables
is now `bank auto` (the objects and tiles keep theirs: mynos-3rsx.27).
Descent's and Run's HUDs, written by hand as procs, are now library
objects, msxdsl's two classes with their methods (LIBRARY L18,
mynos-3rsx.23): `object hud = BitmapHud(…)` and `HudLayer(…)`. Their
options may name the program's constants (an option is written back as
Zeta text into the code generated); a paper of a colour a line becomes
its runs at build time, in a generated `fn`. `grb(g, r, b)` added to the
build functions.

**Symptom.** With bank auto, Descent's recorded run left msxdsl's at
frame 6430: the score 200 points behind, then a different game.

**Diagnosis.** A lag frame. The placement weighed every call site the
same, so Descent's update, which calls each actor's tick every frame,
ended in another bank than the actors: a trampoline per call per frame.
Bisecting the recorded run found the frame; the cross-bank calls of the
two layouts, side by side, found the cause.

**Fix.** A call from the code that a scene's or an actor's update
reaches (run every frame) weighs 16 times one from an enter. The
placement now keeps Descent's frame together: 80 trampolines (79 by
hand), and all five phases are again msxdsl's to the pixel on the
recorded runs (the one-frame difference at 6430 is in the hand layout
too: a digit caught while its copy is in flight).

**Lesson.** Size is not the only cost of a placement: what runs every
frame must not cross banks. A recorded run compared frame by frame
finds a lag frame that the scenarios' logs do not.

## 2026-12-01 — Boot to Shell: a Zeta game to learn Zeta from (four machines)

**Done.** tests/zeta/games/mynos: a platform game about MyNOS
(mynos-3rsx.28):
- a camel (OCaml's) carries the boot from the bootloader to the shell
  through six rooms (the kernel, the IPC bus, the packages, the
  services), gathering packages and root's key, avoiding the kernel
  panics, bugs, segfaults and the garbage collector;
- one source for the MSX1, the MSX2 and the ZX Spectrum 48K and 128K;
- everything is text (art, rooms, MML), and the logo is computed by a
  build-time `fn`.

At the owner's request it is written as an example for a human:
- one topic a file (`mynos.zt` the game, `art.zt`, `sound.zt`,
  `level.zt`), each construct commented with its section of SPEC or
  LIBRARY;
- a README that walks through it and suggests changes to try.

12 scenarios pass on the four machines.

**Symptom.** The title's `enter:` (drawing the logo) did nothing.

**Cause.** A `screen`'s `enter:` was parsed into its methods and never
compiled. Check built a screen from its lines and handlers only, though
LIBRARY L19 documents `enter:`.

**Fix.** The screen's `enter` body runs after its lines are drawn. No
other game had one.

**Found too** (mynos-3rsx.29): five forms LIBRARY describes that zt
refuses:
- `extra life every`;
- `lives … out S after k`;
- `counter a, b` on one line;
- `after N or BUTTON after M`;
- `level.start(rx, ry)`.

The game uses the forms that work.

**Lesson.** Writing a game as a beginner would, from the documents
alone, finds the places where the documents promise more than the
compiler does. A showcase is also a test of the manual.

## 2026-12-02 — LANDFALL's Base: a lost frame after a switch, and faster Zeta code

**Symptom.** Checking Base against msxdsl beyond the recorded runs
(mynos-3rsx.22), I set up each case with pokes (the room and the pilot's
place) and held keys (tmp/zq/swcmp.sh):
- the terminal and the generator's switch were msxdsl's to the pixel;
- the control room's switch was identical until three frames after it.
  Then the sentries ran one frame behind for the rest of the run.

**Diagnosis.**
- Dumping both ROMs' RAM frame by frame showed Zeta's sentries skipping
  one update. HITS with sys_frame showed the update at frame E9 starting,
  and the next starting at EB.
- That update (the HUD strip redrawing the lamp and the score) ended
  past the next vblank. `wait frame` then waits for the frame counter to
  change again, so frame EA was lost.
- The CPU was not overloaded. Zeta's every-frame code in Base was simply
  ~20% slower than msxdsl's, so a heavy frame crossed the line:
  26.6 kT against 21.9.
- The profile could not say where until it told the banks apart
  (run_rom's new PROFASM: the labels of each bank from the assembly,
  page 2's bank from rv_bank). Then it could: the topdown collisions
  (span_v and span_h calling flags_at through memory), comparisons
  with 0 done as full 16-bit signed subtractions, constant indices and
  `x + 0` computed at run time.

**Fix.** In the generator and the library, for every game:
- a comparison with 0 tests the flags (`ld a,h` / `or l`, `bit 7,h`);
- an `or a` after `and`, `or` or `xor` goes;
- `x + 0`, `x * 1` and two constants' operations are folded before the
  code is made;
- a column or SAT entry with a constant index is a constant address;
- BitmapWorld's flags_at, span_v and span_h are written in assembly, as
  msxdsl's flags_at is.

Base now costs 23.9 kT a frame, and the switch is msxdsl's again.

**Lesson.** A port that matches the reference only while it has time to
spare breaks on the heaviest frame. Compare the cost a frame, not only
the pictures, and make the profiler see the banks.

## 2026-12-02 — MyNOS BASIC, phase 4 decided: messages, a debugger that goes back

**Decided by the owner, as proposed** (`doc/decisions/basic.md`, "Phase
4"): the debugger first (`BREAK`, `STEP`, `STEP BACK`), then tasks
(`SPAWN`, `SEND`, `RECEIVE`), `LINK` for two machines, `SHARE` for
programs published on the network.

**Choices worth remembering.**
- One way to talk: messages. A task and a linked machine are the same
  thing to a program (a number to `SEND` to, a mailbox to `RECEIVE`
  from). Values were already copies, so a message is a copy and no
  memory is shared; across domains the copy is deep, since the values'
  "shared until changed" flag is not made for two domains.
- `STEP BACK` keeps, while the program runs, what each statement
  changes. Values shared until changed make keeping one a pointer; the
  screen's cells and pixels are the costly part. The cost is measured on
  `measure.bas` before deciding whether the record is always on.
- What left the machine is not undone, and the machine says so; going
  forward again, `ASK$` and `HTTP$` come from phase 3's record, as
  `REPLAY`, so a step back never asks the model twice.
- `SHARE` needs no new service: httpd already serves `/disk/web` and
  `LOAD "http://…"` already shows a program before running it.
- A decision written before its code keeps runnable examples: the mark
  `<!-- test: not yet -->` makes the tests count them, not run them, so
  the document can say what will be without breaking lane g.

## 2026-12-02 — MyNOS BASIC: accented letters, and the MSX's Insert

**Symptom.** The owner, typing Italian at `Ready.`: the accented
letters "not taken".

**Diagnosis.** The key's path was whole: displayd groups a UTF-8
sequence into one key (`key_length`), the editor writes any code point
from 32 up. The font was not: draft 2 had 109 characters, `à` the only
accented one, and a character the font lacks is drawn as `?`.

**Fix.** The Italian keyboard's letters and signs drawn in the same
style: the small ones with the accent in the two rows above the
x-height, as `à`; the capitals, which fill seven rows, with the accent
in the top row and the letter in the six below.

**The Insert key.** Asked by the owner on the same day: Insert opened a
space (the C64); now it is the MSX's insert mode, a flag of the window,
shown by the cursor's lower half; a character typed in it goes through
the same `write_line` as the old Insert, so a line that grows takes a
new row linked below. The arrows, Home, End and Enter end it, as the
MSX did.

**Lesson.** A font "with the ASCII characters" is not enough for a
machine its owner types Italian on: the characters of the keyboard in
use belong to the font's first draft.

## 2026-12-02 — MyNOS BASIC's debugger: going back by running again

**The plan, and why it changed.** The decision said: keep, while the
program runs, what each statement changes, and undo it. Reading the
interpreter to write it: a procedure's call is OCaml's own recursion
(`exec` calls `exec`, and a `FUNCTION` is called from inside an
expression's evaluation). Undoing a variable is easy; going back into a
`FUNCTION` that has returned, half-way through the expression that
called it, needs a stack that no longer exists.

**The fix.** Go back by running again, as the record-and-replay
debuggers do. A run counts the statements it starts (the compiler marks
the first instruction of each, the ends of blocks left out); everything
that came from outside goes into a journal, in order: INPUT's lines,
INKEY$ and TIMER (runs of the same value kept once, counted: a loop
polling the keys does not fill memory), the answers of ASK$, HTTP$ and
CALL with their errors, Esc while waiting for one, the permissions,
RANDOMIZE's seed, and each stop at Ready. (made at its start, so that
what is typed there comes after it in the journal, as it is done
again). STEP BACK n runs the program from the screen and the random
generator its run found, taking every outside event from the journal,
to the statement wanted; the OCaml stack is rebuilt by running. Costs:
almost nothing while running; going back takes as long as getting there
(no waiting, no sound).

**Details worth remembering.**
- Esc is now heard at a statement's start (or inside a long operation,
  as before): a stop then has an exact place in the count. A line
  typed at Ready. (no counted statements) hears it anywhere, as before.
- Three kinds of stops for the journal: between statements, by `STOP`
  (after its own start), inside a statement (Esc in a long operation:
  the statement starts again, one more in the count).
- A divergence is an OCaml exception of its own: as `Value.Error`, a
  program's `TRY` would have caught it.
- Testing found what phase 2 had: a line typed at a stop inside a `SUB`
  did not see its locals (`n has no value`). Now its names are the
  procedure's when they are its locals, the program's otherwise; it gets
  its own loops, not the procedure's.
- In the tests, what the program writes again while going back is not
  written (the repl's `quiet_back`); in the window it is drawn, and the
  stops' screens are put back.

**Lesson.** A design written before reading the code is a guess about
the code. "Undo each statement" assumed the interpreter kept its state
in data; it keeps half of it in OCaml's stack.


## 2026-12-02 — BASIC's debugger in its window: the screen a stop leaves

**Symptom.** Tried by hand in QEMU (BREAK 20, RUN, STEP, STEP, STEP
BACK 2): the place was right, but the screen put back showed `STEP`
under `Break in 20` and none of what that STEP had printed, as if it
had done nothing.

**Cause.** A stop's screen was taken when the stop ended, after the
line that ended it (the `STEP`) had been typed and echoed.

**Fix.** The screen is taken at each `Ready.` of the stop, before a
line is read: the last one is the screen before the line that left it,
with what the lines typed there wrote.

**Lesson.** The tests do not draw (they run with `quiet_back`): what
going back looks like is seen only in the window.

## 2026-12-02 — BASIC's tasks: SPAWN, SEND, RECEIVE on OCaml's domains

**What.** Phase 4's tasks (mynos-pa14.4.2): `t = SPAWN NAME(…)` runs a
procedure in a domain of its own; `SEND t, v` and `RECEIVE[(s)]` carry
copies between them; `TASK`, `PARENT`.

**Decisions taken while making it.**
- *The program compiled again for each task.* The plan said "the
  program's code shared, read only"; but the compiled code holds its
  variables (`Global of Value.t ref`, the cell itself): shared, a task's
  `GLOBAL` would have been the program's. Compiling again is a few
  milliseconds, and leaves the interpreter as it was.
- *One lock for the machine's host*, not a queue of requests to task 0:
  the host (window, screen, keys, sound) is called by one task at a
  time; the window lets the lock go where it waits (`next_event`, the
  sleeps of `WAIT` and of the network's wait), so a task's `PRINT` shows
  while the program waits for a key. A `PRINT`'s values are worked out
  first and written at once: a FUNCTION in it that waits for a message
  does not hold the screen.
- *Stops go through task 0.* A task's Break (BREAK, STOP, Esc in its
  wait) or error is put in the group; task 0 sees it when it looks
  (every 1000 instructions, in its waits, in the window's `poll`) and
  stops or fails with the task's place: `Break in 20 (task 1)`, `Index 5
  out of 1 to 2 at line 2 (task 1)` (the place records its task). While
  task 0 is at `Ready.` the others wait; when it ends, they end
  (`Task_end`, then joined).
- `Number.check` (Esc in a long operation) became the domain's own: a
  global ref would have been the last task's.
- The host has a `sleep` (a wait for a message sleeps 5 ms at a time):
  OCaml's `Condition` has no timeout, and Esc must be heard.

**Lesson.** The phrase "sharing the program's code (read only)" was true
of the instructions and false of the variables they point to: what
looks read-only must be checked for the references it holds.

## 2026-12-02 — BASIC's LINK: another machine's program as a task

**What.** Phase 4's `LINK` (mynos-pa14.4.3): `other = LINK` waits on
TCP 6502, `other = LINK("10.0.9.10")` reaches it; then `SEND other, v`
and `RECEIVE` as with tasks.

**Decisions taken while making it.**
- *A link is a task's number.* `SEND` looks in the group's links before
  the mailboxes; a reader (a domain of its own, as `Recv` waits) turns
  each line into a value in the mailbox of the task that made the link.
  A link ends with that task, so that the other machine's `RECEIVE`
  says `Link lost` (a marker in its mailbox) rather than waiting forever.
- *The wire is JSON with exact numbers*: a fraction as `10/3` (JSON's
  decimals would have lost 10/3), an approximate one after `~`; the
  JSON reader of `Value` takes both with `~wire:true`.
- *The network is the host's* (`link_wait`, `link_to`): MyNOS's `Net`
  in the program, with `Accept` and `Recv` under a 200 ms timeout so
  that Esc is heard and the program's end is seen; in the examples'
  tests, two ends of a pipe in the process (the tests' 127.0.0.1), as
  `HTTP$` has its `.test` hosts.
- `LINK` asks: waiting, `Allow another machine to link with this one?
  (Y/N)` (`--allow links` for `basic -p`); reaching, as `HTTP$` does for
  a host.

**Lesson.** A connection whose other end ended must become something the
program sees: here, an error in its next `RECEIVE`, which `TRY` catches.

## 2026-12-02 — BASIC's SHARE: programs for others, through httpd

**What.** Phase 4's `SHARE` (mynos-pa14.4.4): `SHARE "name"` writes the
program into `/disk/web/basic` (httpd, started at boot, serves it as
`/basic`) and its entry into `index.json`; `SHARE`, `SHARE OFF`;
`DIR "http://host"` reads another machine's index.

**Details.** Nothing new on the network side: the web server was there,
and `LOAD "http://…"` (phase 3) already shows a program without running
it. The date comes from MyNOS's clock (`Mynos.time`, days turned into a
civil date: Hinnant's algorithm, no Unix library in the package). In the
tests, the fake `.test` hosts serve the shared directory: one session
shares, lists, lists from "another machine" and loads.

**Lesson.** The smallest part of phase 4 was the one whose pieces
already existed: the work was the listing's format and the index.

## 2026-12-02 — BASIC's sound on the MSX's chip: three voices, envelopes, noise

**What.** Phase 4's sound (mynos-pa14.7): `PLAY a$, b$, c$` on the
AY-3-8910 that MyNOS emulates for its MSX (`packages/retro/ay8910.ml`,
now in BASIC's package too), `PLAY(n)`, `S`/`M` envelopes, `X`/`Y`
noise.

**How.** `mml.ml` reads the music into notes (pure: the interpreter
checks a `PLAY`'s strings with it, so that a mistake is the same error in
the window, in `basic -p` and in the tests); `sound_play.ml` keeps a
queue per voice and runs the chip 5 ms at a time, writing a voice's
registers when its note begins (the shape register written again at
each note: the envelope starts again, as the MSX's `PLAY` does), and the
mixer from the voices' `X`. Voices given music in one `PLAY` start
together: the shorter queues get a rest first. `PLAY(n)` is answered
from each voice's end time (uptime), kept when its music is queued: no
need to ask the player thread. For the debugger, `PLAY(n)`'s answers
are in the journal (as `TIMER`'s), since `WHILE PLAY(0) : WEND` would
otherwise count other statements when run again.

**Lesson.** The chip existed and was tested by the MSX's games: BASIC's
part was the bookkeeping of the queues, not the sound.

## 2026-12-02 — BASIC's SCREEN 2, sprites, PALETTE, FRAME

**What.** Phase 4's screen (mynos-pa14.8): `SCREEN 2` (512×384, 64×48
characters, 256 colours), `PALETTE`, `XSIZE`/`YSIZE`, the MSX's sprites
(`SPRITE`, `PUT SPRITE`, `HIT`), `FRAME`.

**How.**
- The screen's size became the screen's (fields instead of module
  constants): `screen.ml` and 39 places of `window.ml`. The border is
  an eighth of the picture each way, so SCREEN 1 at ×2 and SCREEN 2 at
  ×1 fill the same 640×480 window.
- The colours are an array of 256 (the palette file's 16, the
  terminals' cube and greys); `PALETTE` changes it and marks the whole
  picture to draw again.
- Sprites are kept apart from the pixels: moving one marks the cells
  under its old and new places; the window draws the cells, then the
  sprites over its copy, the higher numbers first.
- The drawing statements moved from the window into `screen.ml`, with
  `query` for `XSIZE`, `YSIZE`, `HIT`: the examples' tests now have a
  screen of their own (no font, no text drawn), so `POINT`, `HIT` and
  the colours' limits are tested as in the window.
- `FRAME` sets the window to draw only at the next `FRAME` (`show`
  instead of `render` where a program runs), then sleeps to the next
  50th of a second; reading a line or a Y/N answer turns it off.

**Found by the tests.** The decision's own `HIT` example expected two
sprites to touch that only overlapped by their clear corners: pixel
by pixel they did not. The example moved (102, 101), the rule stayed.

**Lesson.** Moving the statements out of the window was what made the
screen testable: a test that cannot see the screen tests nothing of it.

## 2026-12-02 — Phase 4 tried in QEMU: two machines, the chip's sound, SCREEN 2

**LINK between two QEMUs** (tmp/try-link.sh: QEMU's `-netdev
socket,mcast`, `tools/net-peer.py dhcp`, no `-net user` on the segment):
A waited on 10.0.9.11, B linked; a text, 10/3 and back 20/3 exact in a
list; B ended, A's `RECEIVE` said `Link lost`. The first try showed
nothing: `basic -p` wrote into stdout's buffer, flushed only at an
`INPUT` or the end, and a program waiting in `LINK` had said nothing.
The console's print now flushes at each end of line.

**SHARE**: A shared `dice`, B's `DIR "http://10.0.9.11"` listed it
(`dice 1 KB 2026-12-02 Two dice, for two`), `LOAD` took it, `RUN` ran it.

**The sound, recorded** (`SOUND=wav:`; tmp/try-av.sh): the four parts
in order, the envelope's notes a second apart and dying away, the
noise's zero crossings at about 2900 a second. Without KVM (QEMU
emulating the processor) the music came about three times too slow,
with gaps: the chip in bytecode costs about a tenth of real time on
this PC's processor (5 s of sound in 0.46 s), and emulated it does not
keep up. With KVM it keeps time. To measure on a Pi 400 (mynos-pa14.2.5
is the Pi's measure).

**SCREEN 2**: the cube of 216 colours and the 24 greys, eight sprites
of a pattern of colours, one moved with `FRAME` (no flicker), `HIT`.
On a 1024×768 screen SCREEN 2 is at ×1 (the integer scale the decision
chose; ×2 at 1080p).

## 2026-12-02 — BASIC's manual: every new example a test with its output

**What.** The owner asked for the documentation of phase 4 with
examples that are tests, as the old manuals'. Every example of the
manual now has its output, except the games that read keys (chapter
10), the dice for two real machines (chapter 11) and the drawings'
demonstration of `FRAME` alone.

**How.**
- The examples' screen took the machine's font and palette
  (`Doctest.run ~font ~palette`): a drawing ends with `PRINT POINT(…)`,
  and the numbers are the window's (the background 13, not 0).
- `echo.test`, a machine of the examples' own that sends back what it
  gets, lets chapter 11 show `LINK` as a reader would use it. Two tasks
  linked to each other were a true test but a poor lesson, and their
  two permission questions came in either order.
- The sound examples wait for their music (`WHILE PLAY(0) : WEND`) and
  say so: the same output in the window and in the tests.

**Found by the tests.** Three of the new examples were wrong, not the
interpreter: a colour's square looked for at the wrong place, `PALETTE`
given approximate numbers (it takes whole ones: `INT`), and a count of
frames off by one.

**Lesson.** An example with its output is a claim the tests check; an
example without one only shows that the program is BASIC.

## 2026-12-02 — SHARE's examples inside MyNOS: no directory in /tmp

**Symptom.** The suites on three architectures: inside MyNOS (lane g)
the two `SHARE` sessions failed, `Cannot share:
/tmp/basic-share-test/hello.bas: Invalid argument`; on the host they
passed.

**Cause.** The examples' share directory was a directory made in the
temporary one; MyNOS's `/tmp` makes no directories (the `mkdir` failed
quietly, the file's open then failed).

**Fix.** The tests use their own directory where one can be made, the
temporary directory itself otherwise, and at each example take away
the index and the programs it lists.

**Lesson.** The host's file system is not MyNOS's: a test that makes
directories must be run where the program runs.

## 2026-12-02 — BASIC's manual: keys in the tests, HELP, a game for two

**What** (mynos-pa14.5, the owner's six points, 3, 4 and 6):
- The examples' transcripts press keys: `⟨key q⟩`, `⟨key left⟩`, given
  to `INKEY$` once what comes before them is written (as `⟨Esc⟩`); and
  `RND` draws the same numbers in every run of the tests (a seed of the
  tests'; `RANDOMIZE` alone still draws its own). Chapter 10's games
  are tests now: the keys' codes, and a game of Catch.
- `HELP NAME` at `Ready.` writes the reference's entries for a
  statement or a function, read from the manual in the package (so the
  two never differ), cut into words at the screen's width.
- Chapter 12, "A game for two": Duel, two ships on two machines over
  `LINK`, in lock-step (each frame: send my state, receive the other's,
  both work out the same hits, mirrored), with sprites, `FRAME` and
  `PLAY`; tested against `echo.test`, where the other ship is your
  mirror and the game ends even. The reference moved to chapters 13 to
  15.

**Found.** A program block followed by prose and then its output is
not tested with that output: the output must come right after it. The
game's first draft passed as "compiled" only; a deliberately wrong line
in its output showed it, and the prose moved before the program.

**Lesson.** A passing test that cannot fail tests nothing: break it
once on purpose.

## 2026-12-02 — BASIC's manual: appendix D, a reading, an index

**What** (mynos-pa14.5, the owner's points 1, 2 and 5):
- Appendix D said `SCREEN` and `SPRITE` were "not there": it now says
  how the MSX's `SCREEN`, `SPRITE$`, `PUT SPRITE`, `ON SPRITE`, `COLOR=`,
  `SOUND`, `PLAY` and `TRON` are written here, lists phase 4 among what
  is new, and carries a tested example of an MSX program's sprites.
- A reading: a script compared the reference with the lexer's keywords
  and the parser's functions (all there), the statements' entries were
  put back in alphabetical order (eight were not), `ENDIF` is named
  (it was accepted, never said), and appendix A gained the messages the
  code gives that it did not explain (SHARE's, HELP's, LINK's, the
  statements' "written otherwise", the blocks' misplaced parts): 77.
- Appendix F, the index, is made from the manual by
  `tools/basic-index.py`: BASIC's words with the chapters that use them
  and their reference entry in bold, then the tutorial's topics. The
  suite checks that it is the one the manual makes (on the host: the
  containers have no python3).

**Lesson.** An index written by hand is out of date at the next
chapter; one made from the text, and checked, cannot be.

## 2026-12-02 — MyNOS BASIC did not paste: Ctrl-V was a key like any other

**Symptom.** The owner, through the browser's page /screen (the
clipboard through VNC, mynos-c1xi): the computer's clipboard reached
MyNOS's (a Terminal's right click pasted it), but BASIC's window took
nothing.

**Diagnosis.** BASIC's two editors (the screen editor of Ready. and
INPUT, `read_line`; the page of EDIT) never asked the clipboard:
Ctrl-V came as the key "\022", a control character neither editor
handles.

**Fix.** Ctrl-V types the clipboard (clipboard/1): at Ready. each of its
lines then Enter, as the old machines' users typed listings in, the
rest kept as keys typed ahead when a line is entered (a RUN pasted runs
what came before it); in EDIT its lines inserted with their own
indentation (Enter's, which keeps the line's, would double it). Tried
in QEMU: two numbered lines and RUN pasted, the program ran. Appendix B.

**Lesson.** A shared clipboard is only as shared as the programs that
ask it: each editor needs its own Ctrl-V.

## 2026-12-02 — LANDFALL's Run: a lost frame near the end, the beacon reached

**Symptom.** To reach Run's beacon, which no recorded run gets to, I
kept the lives at 3 and the night's clock away with pokes every 150
frames in both ROMs, and held the throttle after the recorded run
(tmp/zq/rbcmp.sh). Zeta's road was then one pixel behind msxdsl's from
frame 8404 on. The hand-placed ROM did the same, with the same count of
differing pixels.

**Diagnosis.** The road's world_y, dumped in both, showed that Zeta did
not move it in one frame: a lost frame, not a logic difference. The
same count in every build is the same frame lost at the same moment.
The bank-aware profile of that frame gave 51.8 kT in Zeta against 40.9
in msxdsl. The heaviest parts:
- the vehicles' ticks;
- their calls to row_at and road_x, through trampolines: bank auto had
  put Vehicle, Cell and row_at in bank 14, away from the road in bank 4;
- HudLayer.score's division by repeated subtraction, written in Zeta;
- A loaded again from a cell it held already.

**Fix.**
- The placement counts calls to a scroller's runtime routines as calls
  into its bank, so Vehicle, Cell and row_at join the road in bank 4, as
  in msxdsl.
- HudLayer.score converts with msxdsl's assembly loop.
- The generator drops a load of A from a memory cell that A holds
  already, on straight-line code; any instruction not known to leave A
  and memory alone forgets it.

The road stays msxdsl's to the end: the beacon, BEACON REACHED and the
ending (CONGRATULATIONS, PILOT!) match to the pixel. mynos-3rsx.22's
last check.

**Lesson.** The placement must see every call, including those into
the runtime: a call it does not see is a trampoline it does not avoid.

## 2026-12-02 — Zeta: the 128K's second screen along x; a scroller's bank on the Spectrum

**Done (mynos-3rsx.18).**
- The horizontal Scroller cells on the 128K now uses the second screen,
  as the vertical one did since 2026-12-01. During a step the next view
  is drawn on the hidden screen, a few rows a frame; the swap finishes it
  and shows it. hscroll.zt costs 13.8 kT a fill frame and 50.4 kT for
  the swap, inside the 128K's 69.9; on one screen the swap's frame took
  two. The end picture is the 48K's, pixel for pixel.
- `bank N` on a scroller is the MSX MegaROM's and is ignored on the
  Spectrum, as `megarom` already was (the owner's choice), so a game
  that banks its scroller on the MSX still builds for the Spectrum
  (scrollbank.zt: the MSX2 and both Spectrums).

**How.**
- The vertical code took the next view's rows from the map 32 bytes
  apart. zs2_rows now follows a pointer that moves ZS2_STRIDE a row:
  32 for the vertical scroller, the map's width for the horizontal one.
  A zsx2_begin points it at the next view's column.
- zsx_step calls the same zs2_rows and zs2_swap as the vertical one.

**Why not a real bank on the 128K.** The 128K pages one 16 KB window, at
0xC000, and the second screen lives there (bank 7). A map in a bank would
mean switching that window to and fro while drawing on the hidden screen.

**Lesson.** One routine with its step as a parameter served both
directions; the axis was only a question of the stride.

## 2026-12-02 — Zeta: bank auto on objects, tiles and the Spectrum; LANDFALL names no bank

**Done (mynos-3rsx.27, the first two parts).**
- `bank auto` on the library's objects:
  - Aim, BitmapWorld, BitmapScroll, BitmapHud and HudLayer get it on the
    procs and tables they make;
  - a Scroller gets it as one block (its map, its flags and the
    runtime's routines placed with them);
  - `tiles` get it on their tables.
- On the 128K the code's blocks go in banks 1, 3, 4, 6 and 7 at 0xC000;
  tables and tiles stay in the program, since only the MSX's MegaROM
  holds banked tables. On the 48K `bank auto` is the program's memory,
  without an error.
- LANDFALL names no bank at all: 75 trampolines, its scenarios and every
  comparison with msxdsl as before.

**Symptom.** With its objects and tiles in `bank auto`, LANDFALL still
passed its scenarios, which read logs. But Run's screens were wrong from
the first frame compared: about 90,000 pixels.

**Cause.** The road's tiles (run_t) had gone to bank 13 and the road to
bank 9. The road's data names them through `zwb_tile_pat equ t_run_t_pat`.
Neither the measuring build nor the check of a table's bank looked
beyond the procs' text, so neither saw that reference.

**Fix.** Both now scan each bank's whole text: procs, the runtime's
routines and data placed there, and their `equ` lines.
- In the measuring build a table that a bank names joins that bank's
  group.
- In the final build a bank that names another bank's table is an error.

The road and its tiles are now together in bank 7.

**Lesson.** A check on part of a text is a check on part of the program:
the references hide in the runtime's data as well as in the code. And
the scenarios' logs do not see a garbled screen; only the picture
comparison did.

## 2026-12-02 — Zeta: the audio bank; the 128K's rv_bank at boot

**Done (mynos-3rsx.27, the last part).** `bank auto` at the end of a
`song` or `sfx` line puts its data in the audio bank, one bank for every
song and effect.
- Where the data goes. On the MSX it goes in a MegaROM bank, the first
  with room after the images. On the 128K it goes in a bank at 0xC000,
  the first the program does not name; bank auto's code is packed around
  it, because the measuring build sees the bank's end.
- Where the players go. They stay out of the bank window (page 1;
  under 0xC000).
- How a player is called. Every call to one, the frame interrupt's
  included, goes through a `za_` wrapper. The wrapper writes rv_bank
  first, maps the bank, calls the player, then maps back what was there.
  A is kept through AF', as in the trampolines.
- The rule. Every song and effect has `bank auto`, or none does: the
  players read one bank. A program that mixes them gets an error naming
  the one without it.
- Where the data stays in the program. On the 48K, and on the 128K
  when bank 7 stays at 0xC000 (a world's or a scroller's second screen,
  `ula.draw_to`).

LANDFALL's eight songs and its ayFX bank went to bank 7 (7 KB). The PSG
was the same, register for register, on every one of 3081 frames of
Caves (music and effects, 145 different states). On bankauto.zt the
MSX2's PSG and the 128K's AY were the same over 300 frames, compared
with the same game without `bank auto` on its sound.

The picture comparisons with msxdsl first showed Run one metre behind
from its 110th frame. The cause was not a lost frame: Run's frames cost
24 kT of 59.7. The new layout made Run's `enter` one frame faster, and
the comparison script was set for Run's first update at frame 408, with
`sys_frame` poked to suit that frame. Once it was set to 407, every Run
and beacon point was the same as before; Caves's 2600 lost its jitter
line. Z0 is now a setting of tmp/zq's Run scripts.

**Finding: the interrupt mapped back the wrong bank inside a wrapper.**
Until now the frame interrupt mapped the home's bank (MSX bank 1, the
128K's bank 0) without writing rv_bank. A wrapper called from the
handler reads rv_bank to know what to map back. It would have found the
interrupted code's bank and mapped that one under the handler's own
code. The interrupt (and the MSX2's line interrupt) now writes rv_bank
too, and gives it back on the way out.

**Finding: the 128K's rv_bank started at 1.** zt_bank_vars initialises
rv_bank to 1, the MSX's home bank, while the Spectrum boots with bank 0
at 0xC000. The first interrupt with code banks then mapped bank 1 under
a home that reached past 0xC000. The 128K's boot now writes 0.

**Lesson.** A bank variable is a promise that every writer of the port
keeps: the interrupt is a writer too. The WAV of the 128K differed while
the sound did not: it records when each write came, and the wrapper
moves the writes by a few hundred T-states. Comparing the registers
frame by frame was the true test.

## 2026-12-02 — Zeta: the forms LIBRARY promised (mynos-3rsx.29), and how many more it promises

**Symptom.** Writing Boot to Shell, five forms the LIBRARY describes were
refused by zt:
- `extra life every`;
- `lives … out S after k`;
- `counter a, b`;
- a screen's `after N or BUTTON after M`;
- `level.start(rx, ry)`.

**Built.**
- `counter a, b, …` on one line.
- `score … extra life every N [max M] [sound S [priority p]]`. The rules
  make a `per game` threshold, `__life_next`, and a proc that check calls
  after every `score +=`. It is a compare with no division: one life for
  each `score +=`, which is enough for scores added a few points at a
  time.
- A screen's `after N or BUTTON after M: STMT`. At frame N, or at the
  button from frame M on, once in a frame. N is read as arithmetic only,
  so the line's `or` is not taken for a boolean.
- `level.start(rx, ry)`: start's body from that room. The world gets a
  `start_at` proc; the rest of start (tiles, room, present, entry, HUD)
  is now shared by both.

Boot to Shell uses two of them: `counter packages, keys`, and the
Panic's `after 240 or fire after 30`, so a fire still held from the game
does not skip the message. tests/zeta/games/rules.zt checks the five
built ones on the MSX1 and the 48K. The "early" scenarios press fire
before M and expect the title still there: Play's `cls` makes that test
mean something.

**Diagnosis: the gap is wider than five forms.** zt also builds none of
these LIBRARY entries:
- L20 (rules): `best`, the statement `lose life`, the packed BCD score
  (zt's score is a u16), `safe n blink b`, `lives … max m`, `after k`,
  `counter … max m`;
- L1 (the world): `level.enter`, `go_edge`, `exit_edge`, `go(dx, dy)`.
  LANDFALL's base.zt wrote its own exit_edge.

They are now marked "not yet" in LIBRARY, and zt names them in its
errors. The audit of the whole LIBRARY is mynos-3rsx.31.

**Lesson.** A spec written before the compiler describes the language
that was planned, not the one that exists. Each "built" note has to be
earned by a test, and every line without one is suspect, however
confident its wording.

## 2026-12-02 — LANDFALL's whole-game video, and what it found in Zeta: hit's wrap, go's sprites

**The video.** LANDFALL as Zeta compiles it, played from the title to
the ending and back to the title in a headless openMSX (C-BIOS MSX2,
60 Hz), recorded by openMSX's `record` (AVI, then an MP4).
- The tool, in tmp/video, is msxdsl's own (landfall/tools/record_game.py
  and tests/game_run.py: game_full.txt, the lives held at 3, each
  phase's sys_frame and seed set at its first update). It runs on Zeta's
  ROM through a name table: a scene's update and enter are Zeta's page-1
  trampolines tr_B_p_S_P, or the proc itself in the home.
- The re-sync values come from msxdsl's ROM.

**Symptom 1.** The first recording ended with 26,500 points, where
msxdsl's ends with 26,200, and Zeta's Descent lasted 730 frames longer.
The picture comparisons had matched Descent up to its 8740th frame in
run_rom.

**Diagnosis.** In openMSX, with the same keys and the same re-sync, the
two ROMs agree on the seed, sys_frame, the ship's position and the
world's scroll for 4000 updates. Their pools first differ at update
3965:
- in msxdsl a shot takes a ground target at x 240, y 254 (its hp 4 → 3,
  the shot gone);
- in Zeta the same shot flies on.

**Cause.** Zeta's `hit` compared the boxes modulo 2^16. msxdsl's aabb
does it modulo 256, "wrap-safe": a box at y 254, 12 high, also covers
0..9, so a target coming in at the top of the screen can be hit there.
run_rom's play never had a shot meet a target across that edge.

**Fix.** An axis whose two positions are bytes (and whose span fits a
byte) is compared modulo 256, as msxdsl does. Wide positions (a world
wider than the screen) keep 16 bits. Descent's last small picture
difference (frame 6430, 62 pixels) went with it. The whole game's trace
(score, lives, phase) is now the same event for event, 26,200 at the
end. What is left is time:
- the boot reaches the title 12 frames later;
- Caves' enter takes 6 frames more.

The play after each is the same.

**Symptom 2.** On the title after a game over, and on the second title
of the video, sprites of the scene before stayed on the screen.

**Cause.** `go` empties the pools by clearing their alive flags. An
actor with fixed sprites (slot N) keeps its entries in the shadow SAT,
so its last frame stayed. `kill` hides them; msxdsl's begin() kills
each group (clear()).

**Fix.** `go` hides the fixed slots of every pool it empties. The title
after Descent's game over is msxdsl's, pixel for pixel.

**Lessons.**
- Comparisons in one emulator, on one path through the game, certify
  that path only. The video ran another path, in another emulator, and
  found two bugs the 45 picture points never met.
- When a port is meant to be faithful, the reference's own comment
  ("wrap-safe") is the spec. Zeta had a comment too, "modulo 2^16":
  both were deliberate, only one was msxdsl's.
- The comparisons now take 47 s, not 45 min. One run per ROM saves the
  pictures at every point (run_rom PNGS), and run_rom is native,
  ocamlopt in the dev-x86_64 container, 12 times the bytecode.

**Afterwards: Robotron on the 128K.** The suite then failed one
scenario: Robotron's "zx" on the 128K read MEN 02 at frame 600, not 03.
- No collision gave a different answer. With the 8-bit compare enabled
  for one hit proc at a time, none changed the play; any group of three
  did. It was the code's speed.
- With the 16-bit hit the hero is lost between frames 601 and 610 anyway:
  the scenario read the HUD on a knife's edge.

It now reads it at 575 (both compilers, both Spectrums: MEN 03). A
separate test checks hit's answers at the edges on the MSX2, 48K and
128K (tmp/hitt).

## 2026-12-02 — Zeta: the LIBRARY audited form by form (mynos-3rsx.31)

**Symptom.** Doing mynos-3rsx.29, the five forms Boot to Shell had met
turned out to be a sample. Other forms LIBRARY described were missing
too: level.enter, go_edge, best, lose life.

**Method.** Five agents each checked a part of LIBRARY.md against zt's
sources: L0–L3, L4–L10, L11–L18, L19–L23, L24 to the end. Every gap was
verified with a probe compiled by the current zt, in tmp/audit. Then
five more agents marked their part from the reports: a bold **Not yet**,
**zt today:** or **Built so far:** at the place the form is written. The
parts were joined again and the tables checked (every row keeps its
cells).

**Diagnosis.** Of about 580 forms, about 320 are built and about 250 are
not, or are built differently.
- About a dozen "not built" marks were wrong; the forms are in fact
  built: bank auto on scrollers, `vdp.cmd`, `topdown`, `fire … every`,
  `scrolls with view`, `line_irq(on|off)`.
- Four built members were undocumented: `vdp.display_page`,
  `palette_table`, `putc`, `print`.
- Whole subsystems are design only:
  - the `ship` and `racer` controllers;
  - `flow`, `waves`, `demo`, `banner`, `say`, `emits`;
  - `ay.*` and `bios.*`;
  - `font`, `cycle`, the palette schedule.
- About twenty options were accepted and silently ignored. These are the
  worst for a learner, because nothing says they did nothing.

**Fix** (the owner's choice: honest, with errors, nothing new built).
- LIBRARY carries 189 **Not yet**, 54 **zt today:** and 18 **Built so
  far:** marks. L0 says what the marks mean.
- zt now says "not yet" for the options it ignored:
  - a scene's or screen's header options other than music and bank
    (picture, palette, fade, world W);
  - `text … color`;
  - the hud's suffix, spaces, bar, while, icon empty;
  - `moves patrol`'s turn, fly, axis;
  - `bounds` on a platformer or topdown;
  - a twinstick's feet and blocking;
  - anims hurt/dead on a controller;
  - `hurt … blink` and `hp` on a controller's actor;
  - the legend's switch, say, on, spawn, and spawn with fields;
  - txt tiles' paper, dedupe, mirror;
  - a scroller's auto in a game without scenes.
- Two test games had such options: topdown.zt (`scene Play world
  level`) and Boot to Shell's bug (`moves patrol … turn walls turn
  ledges`, which patrol does anyway). Both are gone.
- Each missing subsystem has an issue: mynos-3rsx.32 to .45.

**Lesson.** A library written before its compiler reads like a manual
and is a plan. The cheapest guard is the compiler's: an option it does
not read must be an error. An option accepted and ignored is a lie the
documentation cannot correct. SPEC.md was not part of this audit and may
hold the same kind of gaps.

## 2026-12-02 — Zeta: the SPEC audited form by form too (mynos-3rsx.46)

**Why.** After the LIBRARY (mynos-3rsx.31) the owner asked for the SPEC
too: "dobbiamo essere precisi".

**Method.** Four agents each audited a part of SPEC.md and marked it in
the same pass, every gap verified with a probe built by the current zt
(tmp/specaudit):
- A1–A6;
- A7–A11;
- Part B;
- Parts C–E. §H is history and kept as it is, but its "Not built" list,
  read as today's state, was wrong and is fixed.

The same check went over GUIDE.md, the agents' short guide, by hand.

**Diagnosis.** SPEC now carries 101 **Not yet**, 74 **zt today:**, 22
**Built so far:** and 29 comments in its examples.
- Beyond the vocabulary LIBRARY already marked, Part A describes a
  language core that is not built:
  - enum, flags, str, record variables;
  - assert, slices, most build functions;
  - atomic, inline, budget, traits;
  - `if msx2` in code, parts and .tap.
- The audit also found real bugs, which give wrong results:
  - `i16(f)`/`u16(f)` of a fix keep the raw 8.8 bits;
  - a constant with `hz` is computed at run time, differently from its
    folded twin (100 * hz // 60 → 112 // 60);
  - an actor with vocabulary lines and no update never runs its
    scripts;
  - an actor with a sprite and no update is never drawn;
  - a PT3 song on the 128K fails at link.

  They are mynos-3rsx.47, for 0.6, with the rest.
- GUIDE still said "MSX2 to come" and pointed to LIBRARY's last section
  as the list of what is built.

**Fix.**
- SPEC marked, with a note at its head on what the marks mean. GUIDE
  updated: the four machines, the marks, the namespaces, the MSX2's
  bitmaps, scrollers, palettes and VDP commands, MegaROM and the banks.
- zt now says "not yet", or gives a real error, for these:
  - words after `on vblank` (`on vblank first`);
  - `else when` (it was read as else);
  - a `when` name that is no machine (`when megarom` was always false);
  - `inline`, `budget`, `asm … out`;
  - `number …` and `blink …` words other than digits and every;
  - `palette`/`fade` off the MSX2 (no effect on the MSX1, a link error
    on the ZX);
  - a pool's `hurt … priority` (dropped);
  - `hurt … respawn` values a controller does not do, and a `respawn:`
    method on a controller's actor (never called);
  - a `hud` without a world of rooms (never drawn);
  - `music S` in a game without songs (but a machine whose music is left
    out stays fine).
- Not refused: `reduce` on the MSX. It is the Spectrum's, and a source
  for every machine carries it.
- The fixes go in 0.6: the epic mynos-3rsx.51 gathers mynos-3rsx.32–.45,
  .47, .49, .50 and .51.1.

**Lesson.** The first draft of a check is as fallible as the code. The
music check broke three games on the 48K, where `music none on zx48`
leaves the songs out on purpose. The suite caught it before a commit.

## 2026-12-03 — zt test in MyNOS: two differences from the host's harness

**Symptom.** zeta 0.5's examples, tried in MyNOS (QEMU, local packages)
before publishing, failed where tests/zeta/run.sh passes them:
- Boot to Shell's zx scenarios: no "000000    00   0" (shown as
  "000000   ?00  ?0"). Robotron's "title again" on the zx48 and zx128
  failed the same way.
- Robotron's three MSX2 scenarios: a screen of "?", 32 sprites. It
  failed on i386 and x86-64 alike. The ROM built in MyNOS was identical
  to the host's.

**Diagnosis.** A debug build of zt_emu printed the machine's state. The
MSX2 was at frame 226, with an offset of -1779. The MSX1 reference's
`first_tick` had hit its 2000-frame limit.

**Cause.**
- The Spectrum's screen text marks cells that are not characters with
  "?". run_zx.ml blanks them before matching; zt_emu did not, so the
  HUD's icons broke the line.
- zt_emu's `first_tick` waited for sys_frame at 0, then 1, from the
  moment the cartridge was loaded. run_rom.ml waits for the INIT first.
  Before the INIT the counter's RAM holds what came before. In
  Robotron's MSX1 build the 0 was never seen.

**Fix.** zt_emu blanks the Spectrum's "?" cells. `first_tick` runs to a
breakpoint on the INIT (emu/1's `Break`, `Frames` stopping on `Hit`)
and then waits for the counter, as run_rom.ml does. Every example's
scenarios then passed in MyNOS, on i386 and x86-64.

**Lesson.** The harness exists twice, on the host and in MyNOS. Every
rule of one (what a cell reads as, where the count starts) must be the
other's too. A source comment in zt_emu now names run_rom.ml and
run_zx.ml at each rule.

## 2026-12-03 — The browser package removed (mynos-quc4)

**Symptom.** Two browsers. The `browser` package (phase 1 to 3 and CSS
level A, 2026-11-22 and 23) was a first quick attempt. Ariadne, on the
`browser` branch, is the browser being developed: the HTML Standard's
parser, the cascade, flexbox and grid, JavaScript in jsd.

**Decision.** At the owner's request, `browser` is removed: the
sources (`packages/browser`), the check in the seventh boot
(`browser --dump` of a page with entities, a link, a form and a table),
its lines in the README and the manual, and its entry in
mynos-packages. The decision documents (`doc/decisions/browser.md`,
`netsurf.md`) and `BROWSER-TODO.md` still say that `packages/browser`
stays. They are Ariadne's, so they are left to its branch. The code is
still in git history: `git show 3cd1aa3:packages/browser/html.ml`.

**Lesson.** A quick first version, kept next to the real one, needs its
own checks, its own entries and its own upgrades. Once the real one is
coming, removing the first one costs less than keeping the two in step.

## 2026-12-03 — BASIC's manual moved into its package: packages/basic/doc

**What.** The owner's decision (mynos-mdj1): the package's documentation
in the package. `doc/basic` became `packages/basic/doc` (`git mv`, the
history kept), as Zeta's `packages/zeta/doc`; `doc/` stays the
project's and the system's (the book, the decisions, the guides,
MyNOS's manual, the journals). The decision `doc/decisions/basic.md`
stays where all decisions are.

**What changed with it.** The spec's `EXTRA` (the manual still goes to
`manual/` in the package: `/disk/pkg/basic/manual`, where `HELP` and
lane g read it), `tests/basic/host.sh` and `host_main.ml` (the host's
tests and `HELP`'s directory), `tools/basic-index.py`, the package's
README, the decision. The package built from the new place holds the
same 22 files of the manual, identical to the published ones: nothing
to publish again.

**Why it had been in doc/.** It followed `doc/manual`, MyNOS's manual,
which the package `manual` takes from there; but that is the system's
documentation, and BASIC is an application.

## 2026-12-03 — Zeta: the SPEC audit's five bugs (mynos-3rsx.47)

**Symptom.** The audit (mynos-3rsx.46) found five places where zt gave
a wrong result or silently did nothing:
- `i16(f)` and `u16(f)` of a fix gave its raw 8.8 bits;
- `100 * hz // 60` gave 1 on the MSX, but `100 * N // 60` with a const
  N = 60 gave 100;
- an actor with the vocabulary's lines and a script ran the script
  never;
- an actor with a sprite and nothing else was neither updated nor
  drawn;
- a PT3 song on the 128K failed to link (no rt_pt3_play).

**Diagnosis and cause.**
- gen's `cast`, 16 to 16 bits, converted only an integer into a fix.
- `is_const_expr` did not know `hz`: the expression was computed in the
  game, in the context's type (6000 wraps to 112 in a u8).
- lib.ml writes the update of a vocabulary actor (`act_()`,
  `look_()`), and check.ml adds the scripts' steps only to an actor
  without update.
- No update was made for a plain actor.
- gen's runtime list for the 128K's AY had music, sfx and ayfx, not
  pt3.

**Fix.**
- The cast takes the high byte, sign-extended for a fix.
- `hz` is a constant for `is_const_expr`. Owner's choice: every
  constant expression is computed with whole numbers, then must fit.
- lib's update steps the scripts after `act_()`, before `look_()`.
- A plain actor gets an update that draws.
- pt3.asm joins the 128K's AY files: its `out` pairs go through
  zx_ay_*.

**D54.** As written it also drew an actor whose `update:` holds no
`draw`. LANDFALL's seven actors have `update: pass` because their
scenes draw them: they would have been drawn twice. The owner chose:
an update written by hand draws only with its own `draw`. SPEC and
LIBRARY say so.

**Check.**
- tests/zeta/games/core.zt covers the first four, on the MSX and the
  48K.
- pt3zx.zt plays a song on the 128K. Its `# expect sound: yes` is new:
  run.sh sets run_zx's SOUND, which now says yes or none.
- All 103 images were built before and after each fix. Only vocab2's
  changed: its Rock, a plain actor, is now drawn.

**Lesson.** A rule in the SPEC must be tried on the biggest game before
it is built: D54 read well and would have broken LANDFALL. Building
every image before and after a change (tmp/romb, not in git) shows at
once which games a fix touches.

## 2026-12-03 — Zeta: a screen's frame and the rules' flow (mynos-3rsx.35, .36)

**Goal.** The first of 0.6's general groups (owner, 2026-12-03: small
general groups first, then the ports). The goal was the LIBRARY's L19
(screens) and L20 (rules, flow), as written.

**Design.**
- A screen's update is now:
  - the blinks, then the numbers (each with a hidden last value, drawn
    when it changes);
  - the `on` lines, then the `after`/`every` timers in the order
    written;
  - after each body, `if zt_next != 0: return`. The first `go` closes
    the frame, because `go` only sets zt_next.
- A screen's `every` counts in a hidden counter of the screen, reset as
  it begins.
- Its drawing runs between `zt_vshow 0` and `zt_vshow 1` on the MSX.
  The Spectrum has no display to turn off.
- The rules stay in lib.ml, which writes Zeta:
  - `__lose_life` (`lives -= 1`, at 0 `over`);
  - `__best`;
  - consts that check.ml reads back: `__OUT`, `__OUT_AFTER`,
    `__max_c`.
- `over` (check.ml):
  - calls `zt_over`, a dispatcher like zt_enter, to the current scene's
    `on over:` method;
  - then sets zt_next to the out scene, or `zt_over_t` = k, which the
    scenes' update counts down.
- The run loop calls `__best` when it leaves the out scene. `done` sets
  zt_next to the flow's next scene; the last one before the ring closes
  calls `__best` first.
- `c += k` on a counter is summed in 16 bits and saturated at its max.

**Check.**
- screens.zt: `every … while`, a number redrawn, a second `after` that
  never runs.
- flow.zt: the flow's first scene declared last; saturation; `on over`;
  the out scene 31 frames later (26 on the Spectrum, k rescaled to 25);
  the record kept on leaving it and at the victory.
- The games whose images changed (those with screens or with lives) pass
  their scenarios; tests/zeta has 171 ok.

**Lesson.** `zt_over` is made at the first `over`, which can come from
a library proc typed before the scenes. `new_proc` is defined after
`stmt`, so the record is built in place. The order in which check.ml
types the procs is a constraint any new statement has to respect.

## 2026-12-03 — Zeta: --debug, --tap, the order of the files (mynos-3rsx.50)

**Goal.** The owner's choices for the tools:
- `--debug` built;
- `.tap` for the 48K and the 128K;
- `--report`'s static estimate of a frame's cost dropped (costs are
  measured: `zt profile`, `# cost`).

**Design.**
- `--debug`. Check.debug: without it a `log` is checked and becomes
  `Logs []`, which gen emits as nothing. `log ""` keeps its newline in a
  debug build. zt_emu sets it for run, test and profile; run.sh passes
  it.
- `--tap`. The program is a BASIC line,
  `CLEAR VAL "24575": LOAD "" CODE: RANDOMIZE USR VAL "24576"`. It loads
  a loader at 0x6000; the printer buffer is avoided because the 128K's
  BASIC keeps its paging code there. The loader reads a table and calls
  the ROM's LD-BYTES (0x0556) for each headerless block:
  - the program at 0x8000, with port 0x7FFD at 0x10 on the 128K: the 48K
    BASIC's ROM, whose LD-BYTES it is;
  - on the 128K, banks 1, 3, 4, 6, 7, each paged in and cleared, then
    loaded with its data (trailing zeros trimmed).
  Then it clears the RAM past the program, the screen and the border,
  as a snapshot has them, and jumps to the game's boot, which does the
  rest (di, stack, IM2, its RAM).
- The order of the files. A `use` folder's files came right after the
  file that named it. The folders are now kept in a queue and read after
  the root's folder (SPEC A1, D51). `--report` prints the order.

**Check.**
- zxspectrum's emulator loads a .tap as a machine does: a reset,
  LOAD "" (the 128K: the Tape Loader), LD-BYTES trapped. hello (48K) and
  banks (128K, three banks of code) give their scenarios' screen and
  log; run.sh now tries both. Robotron, bankauto and big128 load too.
- With `--debug` all 110 images are byte for byte those of before;
  without it no debug routine is linked.

**Lesson.** On the 128K the printer buffer is not free: the 128K BASIC
keeps its paging code there. A loader goes above RAMTOP.

## 2026-12-03 — Zeta: the arcade kit in the vocabulary (mynos-3rsx.51.2)

**What.** msxdsl's arcade kit (arcade_msx1: a formation of 24 aliens
drawn with tiles, a cannon, bombs) ported to Zeta, the owner's way: not
a copy of the ROM but new general forms of the LIBRARY, the game then
written with them (tests/zeta/games/arcade.zt, ~170 lines with its
scenarios, against msxdsl's 370 + 50 + 41). Built: `cells T size (w, h)` (D68, an actor
drawn with tiles that moves), the `draw [options]` line (D54), the
`ship` controller (L14) with `fire … dir up`, `emits` (L23, `every E` or
`chance 1 in N`, with fields), `formation F of A grid (c, r) step (dx,
dy)` (new in L23: the march, `on step`, `on empty`, `F.start`,
`F.count`, `F.bottom`), `score E` (an expression), `on hurt:`, `music
tempo d` (SPEC B3), the `hud` of a game without a world with `"TEXT" at
c`. tests/zeta/games/formation.zt tests the forms one by one on both
machines (rate native, no randomness in what it checks).

**Symptom 1.** The first build showed the aliens as accented letters
on the MSX and nothing on the Spectrum.
**Cause.** The run loop called a `__lib_boot` hook for the cells' tiles,
but the library never wrote it: the patterns at 128 were the BIOS font's.
**Fix.** The library writes `__lib_boot` with `T.load()` for every sheet
a cells actor uses; the run loop calls it once after the screen is set.

**Symptom 2.** It played, but cost twice msxdsl's kit: MSX1 a mean of
29 kT a frame (msxdsl: a median of 13), ZX 48K 42 kT with frames at
70 kT (the whole frame: dropped).
**Diagnosis.** tests/zeta's profiler (PROF=game.sym, a routine's
T-states a frame): the formation's scan of its members' extremes every
frame 4.7 kT; each alien's own drawing step, a check that its cell and
frame had not changed, 4.4 kT for 24 (plus 1 kT of calls); `A.count`
2.2 kT: the loop the checker wrote costs ~90 T a slot.
**Fix.** The extremes are scanned as a step starts (they are documented
as of then); a formation draws its cells members itself, a row a frame
as they appear and as they move, and a member with nothing else to do
gets no update at all; `A.count` and `A.count == 0` call two runtime
loops (zt_count, zt_any: ~40 T a slot), for every game. MSX1 16.6 kT on
average, 33.9 at worst (msxdsl: 41); ZX 48K ~30 kT on average, a frame
at 64-70 kT now and then (the beeper's 3 ms beep for every shot, the
software sprites).

**Symptom 3.** GAME OVER showed "LIVES 1".
**Cause.** The last hit goes to the Over screen at once; the HUD was
updated only in scenes, and Over is a `screen … keep`.
**Fix.** As LIBRARY L18 (D56) says: the HUD is updated in the keep
screens too.

**Lesson.** A form that reads well is not done until a profiler has
run over it: the first formation was correct and twice too slow, and
two of its three costs were general (a pool's count, a cells actor's
check), so the fix helped every game.

## 2026-12-03 — BASIC's manual: CC BY 4.0, though it lives in its package

**Symptom.** The two changes of the day met: the manual moved from
`doc/basic` to `packages/basic/doc` in the morning, and the licences
(mynos-d0ga) made `packages/` MIT "the packages' sources, packages/retro,
their documentation" and `doc/` CC BY 4.0. The manual, which would have
been CC BY 4.0 in `doc/`, became MIT by moving, unlike the rest of
MyNOS's documentation.

**Decision.** The owner's: CC BY 4.0, "così uniformiamo". The licence
follows what a text is, not the directory it sits in: a `LICENSE` in
`packages/basic/doc` (the text of `doc/LICENSE`'s terms: the examples of
code also MIT, so a program can take them), shipped in the package as
`manual/LICENSE`; the spec's `LICENSE` is `MIT; the manual and the
decision: CC-BY-4.0` (the decision, `tests/basic.md` in the package, is
`doc/decisions/basic.md`); `packages/LICENSE` and `COPYING` name the
exception.

**Lesson.** Moving a file between directories with different licences
changes its licence: when a directory's `LICENSE` covers "its
documentation", a move is a licensing decision too, to be asked.
Zeta's documentation (`packages/zeta/doc`) is in the same place and
stays MIT unless the owner says otherwise.

## 2026-12-03 — htop, and top's load on several processors

**Symptom.** None before the work: the owner asked for `htop` in utils
(mynos-4gj0). Writing it next to `top`, the two computed the processors'
load differently: `top` said `100 - idle / interval`, `sysmonitor` divided
the idle ticks by the interval *times the processors*.

**Diagnosis.** The kernel's idle ticks (pid 0's `cpu_ticks`) are the
idle time of all the processors together: on x86-64 with four, an idle
second is up to 400 ticks. `top` was written before SMP (or copied from
the first sysmonitor) and on four processors said 0% busy unless the
idle time of all four came to less than one processor's.

**Fix.** The sampling of `top` moved into `Procs` (packages/utils/procs.ml),
shared with `htop`, with `sysmonitor`'s formula and the processors from
`Domain.recommended_domain_count` (1 where the kernel does not tell);
`top`'s header now says how many processors there are. `htop` is a
screen of its own in raw mode: the alternate screen, each line placed
and cut to the width with its escape sequences not counted, nothing
written in the last column (so nothing scrolls), keys as letters since
the console has no function keys (`P M N T` sort, `t` the tree from
the processes' `parent`, `/` and `\` search and filter, `k` ends a
process). The suite runs it in lane c (s7_packages): its table, the
tree, its help, q.

**Lesson.** Two programs that show the same numbers should share the
code that takes them: the formula fixed in one (sysmonitor, at SMP)
stayed wrong in the other for two weeks.

## 2026-12-03 — Zeta: the racer kit in the vocabulary (mynos-3rsx.51.3)

**What.** msxdsl's racer kit (a Road Fighter-like race) ported as forms
of the LIBRARY, the owner's choices: every machine, the zx48 included,
and all the forms before the game. Built: `Road(make_row, …)` on every
machine (L8: the MSX2's hardware scroller, the cell scroller elsewhere),
`R.push`, `R.pushed`, `R.row_at`, `R.row_y`, `scrolls with R`; the
`racer` controller (L16); `waves T on R [at Y]` (L23); the hud's `bar`,
`say`, `at (c, r)` (L18); tiles' `flags {name: …}` (L4). Each with its
test (road.zt, drive.zt), then racer.zt.

**Symptom 1.** The road on the MSX1 showed C-BIOS's error text in the
HUD rows, the font invisible; on the MSX2 "STACK ERROR".
**Cause.** `zw_tiles` and `zh_tiles` took the patterns' length as
`zw_tile_col - zw_tile_pat`, the two tables side by side as a map's are;
a road names its sheet's own tables, apart: the copy ran over the VRAM.
**Fix.** A road's load takes `zw_tile_len`; the hardware one loads from
its sheet's first tile.

**Symptom 2.** On the Spectrum the car was not there.
**Cause.** A tile's row of one colour was made all ink; a Spectrum
sprite is ORed onto the ink: on the asphalt it set bits already set.
**Fix.** A row of one colour is paper, the ink black (the MSX's look
unchanged).

**Symptom 3.** "READY" stayed on the screen.
**Cause.** The hud's reset, after the scene's `enter:`, zeroed the
message's frames the `enter:` had just set.
**Fix.** They are zeroed as a scene starts, before its `enter:`.

**Lesson.** A test of my own run while the suite ran in the background
deleted the suite's directory under it: the rule (one tests/zeta/run.sh
at a time) holds for my own runs too.

## 2026-12-03 — zeta 0.6 in MyNOS: a racer for the MSX2 not built (mynos-3rsx.51.3)

**Symptom.** Before publishing zeta 0.6, `zt test racer.zt` in a MyNOS
VM (the package installed): the MSX1's scenarios ok, then "racer.zt:
the runtime has no routine zh_world_y_get". On the host the suite said
ok on all four machines.
**Diagnosis.** The MSX2's road is the hardware scroller,
runtime/hwscroll.asm. The package's runtime/ had no hwscroll.asm, nor
hscroll.asm or bwscroll.asm.
**Cause.** packages/zeta/spec's EXTRA lists each file of the runtime by
name; the scrollers' three, added with Sky Raid (679cf0c) and the
bitmap worlds (48f0f50), were never listed. zt on the host reads the
runtime from the tree, so nothing failed there; zeta 0.5, published,
builds no game with a scroller in MyNOS.
**Fix.** The three in EXTRA; tests/zeta/run.sh checks first that every
file of packages/zeta/runtime is in EXTRA.
**Lesson.** A package's files are a list made by hand: a test against
the tree is not a test of the package. Try the package in MyNOS before
publishing, each example on each of its machines.

## 2026-12-03 — BASIC's games: STICK, an Esc lost, and a game's keys at Ready.

**Symptom.** Trying the two new games (`packages/basic/games`) in QEMU:
after Esc, `Ready.` came out as `Re d .` with the cursor on it, and
`SYSTEM` typed next became `ReSYSTEM`.

**Diagnosis.** The arrows and spaces of a game read with `STICK` and
`STRIG` also go into the queue of keys typed (`INKEY$`'s), which the
game never empties; at `Ready.` the window replays them as typed ahead
(a feature, for a program that ends while one types): the arrows moved
the cursor, the spaces blanked letters. Looking at it, a second fault:
`INKEY$` (and `STICK`) took the window's events with `poll`, which
returns whether Esc was pressed, and ignored that answer: an Esc read
there was lost, and only a second one stopped the program.

**Fix.** The window keeps Esc (`w.esc`) until the program's own poll
takes it (`pump` reads the events, `poll` answers); after a program read
`STICK` or `STRIG`, the keys typed meanwhile are dropped at the next line
typed.

**Lesson.** A host function that drains an event queue must not drop
what it does not use; and a new way to read the keyboard changes what is
left in the old one's queue.

**Measured.** With KVM both games keep 50 frames a second: Swarm with 30
sprites and `HIT` every frame, Maze with four chasers choosing at each
crossing.

## 2026-12-03 — basic --full FILE.bas: SYSTEM after Esc left the desktop on

**Symptom.** The owner: `basic --full /disk/pkg/basic/games/maze.bas`
from the text shell, Esc, `SYSTEM`: MyNOS's desktop, and no keys. With
`basic --full` alone, `SYSTEM` went back to the shell.

**Diagnosis.** The serial console: `Fatal error: exception Repl.Quit`.
After Esc the program's stop has its own `Ready.`, nested inside the
run; `SYSTEM` there raises `Repl.Quit`, which `Repl.main` catches, but
the branch of `basic_main.ml` that runs a file called `run_program`
itself and caught only errors. `basic` died without `Window.close`: the
session it had started was never stopped, and the shell, behind it,
got the keys unseen. `RUN` or `STEP BACK` typed there (`Restart`,
`Go_back`) would have done the same.

**Fix.** The file is run through `Repl.again`, the way `RUN` typed at
`Ready.` runs: its stops' commands are handled as anywhere else.

**Lesson.** Two ways into the same loop drift apart: the second one
should call the first's code, not copy part of it.

## 2026-12-03 — The first Esc "lost" in Maze: QEMU's sendkey, not MyNOS

**Symptom.** In the automated tries of Maze (QEMU's monitor, `sendkey`
with hold times for the arrows), the first Esc did not stop the game;
the second did. Programs typed by hand, with arrows held and Esc after,
stopped at the first.

**Diagnosis.** The window's events, logged on the serial console: both
Escs reached BASIC 20 ms apart. One level down, displayd's reads from
the console (logged too, for the try): both arrived together, each with
its release. The guest's clock was right throughout: every hold lasted
in MyNOS exactly what `sendkey` asked, and a `TIMER` loop kept time with
the host. But each key's press reached MyNOS as late as the previous
key's hold: QEMU queues the events of a `sendkey` with a hold time, and
the last one stayed in its queue until the next `sendkey` came.

**Fix.** None in MyNOS. The tries send a key, or wait, after the Esc
they look at; the real keyboard (the owner's, in QEMU's window) is not
concerned.

**Lesson.** Before suspecting the guest, check the guest's own clock
against the host's: the arrows' hold times, exact in MyNOS, said the
delay was before it.

## 2026-12-03 — tests/zeta/run.sh in parallel (mynos-3rsx.51.5)

**Symptom.** The Zeta suite took about 30 minutes, one game, machine and
scenario after another on one of 16 cores; every check of a change to
the compiler waited for it. A game run alone (ONLY=NAME) while the suite
ran deleted the suite's directory (`_t`), the rule "never two at once".
**Diagnosis.** By game the run took 8 minutes, castle alone 458 s; by
game and machine 7, castle on the MSX2 409 s; with the scenarios too at
once 5, landfall on the MSX2 last because it started 120th of 126 (its
build alone a minute).
**Fix.** tests/zeta/game.sh runs one game on one machine in a directory
of its own, its scenarios at once; run.sh builds the tools once, runs
the units JOBS at once (the cores), the longest of the last whole run
first (tests/zeta/_times/units.txt), and prints their lines in the
order of before. ONLY=NAME works in `_t_NAME`. 4 min 27 s, the same ok
lines and the same costs as the sequential run, twice in a row.
**Lesson.** The time of a parallel run is its longest unit: split
until no unit dominates, then start the long ones first.

## 2026-12-04 — Zeta: a boss that could not be hurt (mynos-3rsx.51.6)

**Symptom.** In shooter.zt (msxdsl's shooter kit) the boss took the
shots and never lost a point: 5000 frames under fire, its bar full.
**Diagnosis.** Its `hurt` returned at once: `safe` was not 0. A log of
it showed safe stuck; with it counting, `on hurt:` (the flash, a point a
hit) still never ran.
**Cause.** Two gaps of the library's combat for a single actor with
`hp` and no controller: `safe` (set to 8 by a hit when hp > 1) counted
down only in a pool's slots (the controllers count it in their
control()), so the first hit left it safe for ever; and the `hurt`
generated for an actor with `hp` did not run its `on hurt:` lines (only
the controllers' did).
**Fix.** `safe` counts down in every actor without a controller;
`on hurt:` runs at each hit taken, hp already down, before the die.
**Lesson.** A form built for pools (Robotron's, Castle's) was used by a
single actor for the first time: the vocabulary's combinations need a
test each (a boss is a single actor with hp).

## 2026-12-04 — Zeta: a horizontal shooter's hud drawn with the cave (mynos-3rsx.51.6)

**Symptom.** In shooter_x.zt on the MSX the hud's row showed pieces of
rock and a crystal where the boss's bar and the lives' icons go; on the
Spectrum the hud was right. And the title scenario found no "TOP" on
the screen: on the Spectrum the log said "squad 0 at 4" before SPACE.
**Diagnosis.** Two causes. The hud's tiles were at patterns 133..142, and
the Scroller smooth wrote its pre-shifted pairs from pattern 128 over
them: the cave's sheet (5 tiles at 128) is never loaded as it is, only
its pairs (P × steps of them), so the tiles declared after it overlap.
The title: the scroller's `auto` stepped on the title screen (the smooth
one flips its name tables, the title went), and the waves ran there too
(their cursor reset at every screen's enter).
**Cause.** Tiles placed one sheet after the other from 128 assumed every
sheet is loaded as declared, which a smooth map's is not; `auto` and the
library's frame procedures were added to every scene and screen alike,
and the vertical shooter passed by chance (a cell scroller before its
start does not move the screen).
**Fix.** The pairs at the top of the patterns (256 − steps × P .. 255),
an error if another sheet reaches them; `auto` and the waves in the
scenes only (not the screens).
**Lesson.** A test that looks only at the logs passes with a broken hud:
the screenshots of each new game are worth a look on every machine.

## 2026-12-04 — Zeta: the MSX2's title hidden after a game over (mynos-3rsx.51.6)

**Symptom.** shooter.zt on the MSX2 with the hardware scroller: after the
last ship the screen showed the sea and nothing else, GAME OVER and then
the title never appeared; the scenarios passed, as none went past a game
over on the MSX2. racer.zt (zeta 0.6, a Road on the hardware scroller)
did the same: its build with the compiler before the fix showed the
road where the title should be.
**Diagnosis.** The texts were written (the logs, the frame counter went
on) into the normal name table, while R#2 still pointed at the
scroller's ring and the line interrupt went on splitting the screen.
**Cause.** Nothing turned the hardware scroller off when its scene was
left: msxdsl's title calls `unscroll()` itself, skyraid.zt (the
low-level port) its own `view.hide()`; the vocabulary's screens did not.
The cell scrollers hide the problem, their tables being the normal ones.
**Fix.** At the enter of a screen that is not `keep` a shown hardware
scroller is hidden (zh_leave: `hide` if active); scenes and kept screens
keep it (skyraid's Over writes into the ring). The shooter's GAME OVER
went into its HUD row (the rows under it are the ring's there). A
scenario "over" in both games (the lives poked to 1).
**Lesson.** A state a scene sets (a mode, a split) must be undone when it
is left, by the library that set it; and a game's scenarios should go
round its whole flow once on every machine, game over and title again.

## 2026-12-04 — Zeta: an arithmetic battery before optimizing (mynos-3rsx.51.4)

**Symptom.** None seen: the battery was written first, as the owner
asked, so that the code generator's optimizations have something to
break against. It found one wrong result on every machine: an `i16`
shifted right by a constant of 16 or 17 gave 0 for a negative value.
**Diagnosis.** gen.ml's bin16 for `>>` by a constant ≥ 16 emitted `ld
hl,0` whatever the sign; bin8 already gave the sign (`rla; sbc a,a`).
**Cause.** The 16-bit shortcut written for the unsigned case only.
**Fix.** The sign byte into H and L for a signed `>>`. The battery:
tests/zeta/arith/make.py computes every expected value with whole
numbers and SPEC A3's rules (the left operand's type, wrapped; `//`, `%`
rounding down; fix * fix the middle bits rounded down; casts from fix
rounding down) and writes a game per type, plus mixed types and casts:
the operands of two variables read from ROM tables (every pair of eleven
values a type), and a variable with constants (the powers of two and
the constants of two bits of the multiply's shortcuts, divisions by
constants). A mutation (two expected values changed) was caught on all
four machines.
**Lesson.** The rest passed at once: the generator was right in the
cases its shortcuts cover; the battery's value is from now on, each
optimization run against it.

## 2026-12-04 — Zeta: the first optimizations, measured (mynos-3rsx.51.4)

**Symptom.** shooter.zt 40.3 kT a frame on the MSX1, msxdsl's 30.6; the
profile (PROF): Foe's script 4.0 kT, its drawing 3.5, the shots' moves
and bounds 3.2, their hits 3.2.
**Diagnosis.** The code generated for the actors: `bounds kill` as four
16-bit comparisons (`u16(x) + 6 < 5`, two never true); each field's
address made again from self in RAM (`ld a,(self) / add a,N / ld l,a /
ld h,P`, 31 T) because one call in a method was enough to give up self
in C; `ufix(208)` a cast made in the game; `a > K` two jumps; `u8(ticks
>> 3) & 1` a 16-bit shift.
**Fix.** One at a time, each measured on the same play (the same score at
its end) and run against the battery: bounds in 8 bits, its possible
tests only (−1.6 kT); self in C with BC saved around the calls, when a
count of the accesses against the calls and draws says it pays (the
first try, always, was worse: −0.1 kT in the end); constant casts folded
(−0.2); `>` / `<=` with K as `>=` / `<` with K + 1 and the high bytes
only against a K with a low byte 0 (−0.15); the masked shift on the low
byte (−0.15); a field's L kept in the peephole (−0.1). shooter.zt 37.9
kT, −6 %; twin −6 %, arcade −4 %, robotron −3 %. The battery found one
more bug on the way, not in the generator: a typed const (`const C: ufix
= 200.5`) was a bare literal out of a context, so `u8(C)` failed (200.5
does not fit a fix); it keeps its type there now.
**Lesson.** A generator's shortcut can lose: self in C saved 9 T an
access and cost 21 a call and ~60 a draw, so the first version made
Foe's drawing slower; decide per method with a count, then measure. And
on a machine whose frames overrun (balls on the ZX 48K) a faster loop
shows a higher cost a frame: it does more rounds in a frame (the main
loop +6.6 %, the update a round −4 %); compare the work a round there.
The rest of the gap to msxdsl is in the layout (a field a page with the
slot in L would make an address one `ld h,P`, the "H = field, L = actor"
of the Z80's struct-of-arrays) and in the runtime's share.


## 2026-12-04 — Zeta: the second optimizations, and bank auto's padding (mynos-3rsx.51.4)

**Symptom.** shooter.zt 37.9 kT a frame on the MSX1 after the first
round. Codex, asked for advice (read-only, the listing and the profile),
ranked eight changes; the owner chose three: singletons, the in-place
update behind casts, a field read where it is wanted. Once made, the
suite failed only LANDFALL on the MSX2: "bank 9 is full: 81 bytes over",
though every procedure of it was smaller (−1010 bytes in all).
**Diagnosis.** The code: a singleton's slot is 0, yet its hit helpers
built each address from it (`xor a / add a,178 / ld l,a / ld h,194`, 42 T
a read, not `ld a,(0xC2B2)` 13) and its update ran a loop of one; the
vocabulary's `x = ufix(fix(x) + vx)` missed the in-place sum (`add` and
`adc` on the field's planes) because of its casts, though fix and ufix
have the same bits; a 16-bit field went through HL to DE (`ex de,hl`)
and was read whole for its high byte. The bank: bank auto measures each
group alone, then packs; a group with a page-aligned table (the world's
flags, `ds (256 - ($ & 255)) & 255`) was measured with its padding where
it stood alone. With the code smaller the groups moved, LANDFALL's caves
landed in bank 9 with 24 bytes to spare by the measure, and the padding
there was 105 bytes more.
**Cause.** For the bank: the 255 bytes of a possible padding were kept
for the fixed banks only, not for the groups that carry one.
**Fix.** check.ml: hit_proc reads a singleton's fields at their
addresses (its slot K 0), tests a one-slot target alive before computing
its box; the updates call a one-slot actor's method without the loop.
gen.ml: `in_place` drops the casts that keep the bits (same size, both
fixed point or neither) to find `s[i] = s[i] ± b`; `de16` loads a field
(or a constant) into DE; `hi8` / `lo8` read one plane (`ld h,P+1`, no
`inc h`); a wide field's zero test or's its planes; the peephole drops
`ld a,r` after `ld r,a`. auto_pack counts 255 more for a group with an
aligned table. The battery got actors' fields (arith_actor,
arith_actorp: in place, behind casts, copies, zero and high-byte
comparisons, casts to a byte), and two mutations of the new paths (the
in-place sum's sign, the high plane's page) failed on all four machines.
Mean T a frame, MSX1: shooter 37884 → 35406 (−6.5 %), shooter_x 37810 →
35922, twin −4 %, arcade −4 %, robotron −4 %, pool −3 %, racer 29.0 k →
27.8 k.
**Lesson.** The battery's tables of ROM never reach a field's own paths
(columns, planes, a singleton's addresses): an optimization of those
needs cases on actors first. And a packer that works from a measure must
count what depends on where a thing lands (an alignment's padding) at its
worst: shrinking code moved things and turned a slack of 24 bytes into an
overflow.

## 2026-12-04 — Zeta: a sprite's four values without the stack (mynos-3rsx.51.4)

**Symptom.** Foe's drawing in shooter.zt, 3.3 kT a frame, pushed three
of its display-list entry's values (`push af` three times) and popped
them into B, C, D after the colour: 79 T a sprite to move four bytes.
**Diagnosis.** The draw command had two ways: all four values light
(made in A with H and L only), straight into the list; else each one
pushed while the next was made. A colour from a sprite's colour table
(`ld e,a / ld d,0 / add hl,de`) uses DE, so every coloured sprite took
the stack.
**Fix.** gen.ml `Draw`: when one value only is not light and calls
nothing (calls_out: no procedure, no runtime routine; rand only changes
its seed), it is made first into its register (y into B, x into C, the
pattern into D, the colour into E), then the light ones into theirs:
B, C, D and E kept, 16 T. Not with a loop's counter in a register, nor
with self in C (their own ways). The peephole: `ld a,(hl) / ld r,a`
followed by a load of A is `ld r,(hl)` (one byte and 4 T less, the flags
the same). shooter.zt 35.4 → 34.8 kT, skyraid 24.5 → 23.9, robotron
−0.26 kT.
**Lesson.** Evaluating out of order is safe when the moved value calls
nothing: the others are reads; say so in the guard, not in a comment.

## 2026-12-04 — Zeta against msxdsl's code: a log that cost a register (mynos-3rsx.51.4)

**Symptom.** shooter.zt 34.8 kT a frame, msxdsl's shooter_y (profiled
with the same input) 32.0. The runtime was the first suspect.
**Diagnosis.** The runtime is not it: rt_vcopy 2910 T against 2915, the
BIOS 2474 against 2474, rt_dl_out 1650 against 1621 (Zeta's runtime is
msxdsl's). The gap is in the enemies' code (script, update, drawing:
~9.3 kT against ~8.1). Side by side: msxdsl keeps the slot in C in
Foe's script, Zeta read it from RAM (13 T an access); its fields are laid
out on several pages at one offset, so that L = slot serves many of them
(`ld l,c / ld h,P`); its script dispatch is a jump table. Zeta's
heuristic had chosen self in C for the script (a gain of 444) and dropped
it for one line: `log "gone {}"`, whose `call rt_dbg_str` may write C. A
log is in the debug builds only, the ones the tests and the measures
run: the game without --debug had self in C, the measure did not.
**Fix.** gen.ml: a log's calls save BC around them when self is in C,
not counted against it (the debug build decides as the release does);
SDispatch reads pc once (`cp 255 / ret z`, the done test was a second
read, check.ml no longer emits it apart), its jumps through jp_ (made
jr when near); jump threading before the relaxation: a jump to a local
label whose first instruction is an unconditional jump goes to that
one's target (`jp z,.r7` to `.r7: jr .z74`). The jump table: with 7
resume points it costs about what the chain does on average (58 T
against 14 T a point), not taken. shooter.zt 34.8 → 34.0 kT.
**Lesson.** Measure the same thing as the comparison: a debug-only line
changed a register choice, so the measured build was not the game. And
before optimizing the runtime, profile the reference: the same routines
cost the same.

## 2026-12-04 — Zeta: the platformer kit's forms (mynos-3rsx.51.7)

**Symptom.** Porting msxdsl's platformer kit needed what Zeta's
platformer lacked: momentum, lifts, stomping, a camera that follows on
x, enemies born from the level's map. Two surprises on the way: a
walker's `hurt dying 20` did nothing, and the lift test failed on the
Spectrum only.
**Diagnosis.** The hurt options (`safe`, `knock`, `dying`) were read for
a "pool" defined as an actor without a controller *and without a
world*: an actor with `body` that patrols a world had its hurt line
ignored without a word. The lift: the hero's offset on it was exact to
the 256th of a pixel (1120 every frame), but the test compared whole
pixels, and at the Spectrum's speeds (x 1.2) the fractions of the two
x differ: the whole parts' difference swings by one.
**Fix.** lib.ml: the hurt options for any actor without a controller.
The forms: `run` (msxdsl's Body.run), the finer states only when the
anims name them (so other platformers pay nothing), `rides A` (land_
after the move, ride_ before it with A's vx), `edges stop`, `stomps`
generated inside A's harms test (the stomp first, whatever the
declaration order: msxdsl's kit tests it in the foe's update), `follow`
and `scrolls with` on x (the shift on the frame zsx_step gives 1, the
one that passes the edge killed), x snapping at `((px + phase_x) &
0xF8) - phase_x` on smooth maps, legend spawns as a generated table and
a frame procedure (as the waves). The test compares the offsets as ufix.
**Lesson.** An option a form accepts must act or be refused: a silent
no-op hides for months. And a test on positions with fractions compares
them whole, not their integer parts.

## 2026-12-04 — Zeta: the platformer kit ported (mynos-3rsx.51.7)

**Symptom.** platformer.zt, written in the vocabulary, hit three
compiler errors that had nothing to do with it: `'[': pipe_tl solid`
in the map's legend joined the next line to it; `draw ox 16` said "16
is not expected in draw"; `rules: score best top = 2000` with a
platformer said "top is the name of a global". And msxdsl's recorded
run of the level died half way through.
**Diagnosis.** The line joiner counts brackets outside strings, but not
outside a character literal: `'['` opened one. `draw` takes its first
name as the sheet unless it is an option's; `ox` and `oy` were missing
from the list. The library's move_ (and run's walk_) had locals named
`top`, which a game's `best top` makes a global. The run: our physics
are msxdsl's, but small differences (an actor born on its block, not 8
pixels above it; the camera stepping after the hero's move, not before)
add up over 80 segments.
**Fix.** syntax.ml skips `'c'`; `ox`, `oy` are options; the locals are
`__top`. The run: our own, found as msxdsl's find_run.py finds its own
(tmp/plat/search.ml: segments of 12 frames, a beam of 8 savestates kept
by the hero's world x, the dead dropped), 74 segments to the flag.
**Lesson.** A library's generated code must use names a game cannot
take. And a recorded input is a property of one implementation: port
the search that made it, not the input.

## 2026-12-05 — Zeta: the scroller's second name table on the MSX2 (mynos-3rsx.51.8)

**Symptom.** platformer.zt did not build for the MSX2: "Scroller cells
on the MSX2: the sprites use 140 patterns of 8x8, at most 128". Once it
built, its recorded run (the MSX1's, shifted by the MSX2's later boot)
stopped at the last staircase, short of the flag.
**Diagnosis.** Screen 4 keeps the sprite colours and attributes at
0x1C00-0x1E7F, where the MSX1's second name table goes; it had moved to
0x3C00, over the sprite patterns past 128. msxdsl's kits put it at
0x0800 instead, in the second pattern bank, and switch the screen to
one pattern bank (R#3 & 0x9F, R#4 & 0xFC: every third drawn with bank
0's patterns and colours). Two things then write bank 1 while it is a
name table: every copy into the three banks (tile loads, the font,
animated tiles, `T.load`), and the next scene, which expects three
banks. Reading the code for the copies turned up an older bug: the HUD
rows' copy between the tables flipped bit 10 of the address (0x18 ^
0x04), right for 0x1800/0x1C00 only; on the MSX2 it wrote the sprite
colours and patterns. The run: a trace of both builds frame by frame
showed the MSX1 losing a frame at the scene's enter (its slower tile
load) and other frames elsewhere; the MSX2 does not lose the same ones.
**Fix.** ZS_NT1 = 0x0800 on the MSX2; zs_onebank at the view's show;
rt_vcopy3, under ONEBANK, copies a pattern into banks 0 and 2 only
while the screen is in one bank; zs_leave, at a change of scene, moves
the table shown to 0x1800, copies bank 0's patterns into bank 1 and
puts the three banks back; the HUD copy flips (0x1800 ^ ZS_NT1) >> 8.
The MSX2 scenario has its own run, found by the same search on the
MSX2 build.
**Lesson.** A trick that borrows VRAM (a bank as a name table) needs
both ends: every writer of what it borrows, and the way back. And a
recorded run is a property of one machine too, not only of one
implementation: frames lost to a slow load shift it.

## 2026-12-05 — Zeta: the adventure kit's forms (mynos-3rsx.51.9)

**Symptom.** msxdsl's adventure kit (a top-down Zelda-like) needs what
Zeta's worlds did not have: rooms of 16x16 blocks, chests and locked
doors that the hero bumps into, doors that sit on the edge of two rooms
and open together, keys, hearts and a boss that are sprites but must not
come back once taken, a topdown hero with hearts, knock-back and frames
by facing. Writing the tests turned up three older faults: the topdown
never left a room by its left or bottom edge; the world's hero was the
first singleton the map spawned (the kit's boss, in an earlier room);
on the 128K a program past the memory failed instead of being built
again without the second screen.
**Diagnosis.** The topdown's move stops it at x 0..240 and y ..176
(msxdsl's max_x, max_y), but the world's step changed room only past
the screen's edges (the platformer's rule): unreachable on two sides;
topdown.zt only tried the right edge. The hero: load_world took the
first single actor of the legend. The 128K: zt builds again on the
ASSERT that the code ends below 0xC000, but a bigger program failed in
the assembly first (a word out of range), which only the 48K's step
(the sprites in 4 positions) caught. On the way, two of my own: the
topdown hero has blocked_left / blocked_right too (the body's fields),
so the bump code took the platformer's branch; and a knock's last frame
left its velocity, which the world's step read as walking out of the
room. Castle's door (two tiles, the action on the top one) stopped
opening when the doors became groups of the action's tiles.
**Fix.** `tiles … block 16` (a name a block of four tiles) and a world
over them (a character a block); a table zw_after (what a taken tile
becomes: an empty block's quarter, a switch's T), only in the games
that need it; `switch [becomes T]`; the doors as groups of door-flag
cells joined across the rooms' edges, computed by the compiler, opened
by a world procedure `open`; the topdown's bumps (the cell beyond the
side that refused the step); `spawn A(f = v) once` with a hidden field
and taken bits after the rooms'; the topdown's exit margin (2), `hp`,
`hurt … knock v for n` (no room change while knocked, still at its
end), `anims … facing K`; the hero is the singleton with a controller;
a 128K program past the memory with the second screen is treated as
past 0xC000. `take` on a block loops over its four cells (unrolled it
cost 0.4 KB, which the Spectrum needed).
**Lesson.** A controller's limits and the world's rules must be tested
on every side, not the one the first game used. And a group defined by
an action misses the tiles that only carry the flag: define it by the
flag, which is what the runtime sees.

## 2026-12-05 — Zeta: the adventure kit ported (mynos-3rsx.51.9)

**Symptom.** Two measurements of different inputs gave the same cost to
the T-state (16908, worst 41217); later, the whole recorded run showed
a frame of 59.7 kT (a lost frame) when the hero opened the boss's door.
**Diagnosis.** run_rom (and run_zx) applied INPUT only in the frames
before the measured ones: in the measured N frames the keys stayed as
they were, so any measure with inputs inside the window measured
something else (the platformer's had every input before its window:
right). The door: `open` computed each cell's taken byte as room × 88
with the general 16-bit multiplication, twice a cell (a read, a write),
35 kT for the boss's 16 cells and the 24 of the other door.
**Fix.** The inputs go on in the measured frames. The world keeps a
table of each room's first taken byte (no multiplication, in `take`
too); a door's opening is 25.6 kT, in budget. Two tables a cell were
faster still, but did not fit the 128K (100 bytes free). The recorded
run had to be searched again: the door's frame no longer overran, and
every later frame moved.
**Lesson.** A measuring tool must replay the whole scenario it
measures; a constant result across different inputs is a sign that it
does not. And a recorded run depends on the frames the game loses:
making a slow frame fast breaks the run as surely as changing the game.

## 2026-12-05 — Zeta: the adventure kit's MSX2 game in screen 5 (mynos-3rsx.51.10)

**Symptom.** The kit's MSX2 game draws its rooms in screen 5 (a
BitmapWorld: VDP-drawn 16x16 cells, palette fades). Zeta's BitmapWorld
had another form (`object W = BitmapWorld(rooms "f.csv" …)`, Ixtal's)
and none of the legend's actions. Once the world was written, the MSX2
build showed a black title with a dotted green line on top, and the
harness never pressed SPACE (its MSX2 scenarios saw nothing).
**Diagnosis.** `text`, `tile`, `number` and `cls` always called the name
table's routines: in screen 5 they wrote the characters' codes into the
first lines of the bitmap (the green dots: 0x20 is a green pixel and a
black one). The runtime had screen 5 glyph routines (rt_t5_*: they go on
to the name table's in the other modes), used only by `vdp.print`. The
harness: it shifts an MSX2 scenario's frames by the difference between
the frames where each build's frame counter reaches 1; the MSX1 build's
counter went from 0 to 2 in its first frame (a slow start-up), so it
never "reached 1" and the offset came out as -1919.
**Fix.** lib.ml writes a world of rooms in screen 5 from the world's own
declaration and legend (the same rooms file and actions as a world of
tiles: doors whole across rooms, switches, spawns with fields and once,
the cells remembered), over the core it now shares with Ixtal's form;
the hero's edges change room through the fades, its input off while the
room fades out, no actor while it is drawn. `tiles T` naming an image
makes the same declaration this world on the MSX2. The hud draws image
cells by name. A program in screen 5 sends the text commands through
rt_t5_*. The harness takes the counters' difference only when both
builds show 1, else the INITs' (what it did by accident when neither
did: Robotron's case, which a first try, "1 or more", broke).
**Lesson.** A command that compiles on every screen must be tested on
every screen: `text` "worked" on screen 5 for months because nothing
looked at a screen 5 picture with text in it. And a harness that waits
for an exact value of a counter waits for ever when a slow frame skips
it; its fallback was right by accident, so the fix had to keep it.

## 2026-12-05 — Zeta: the SCC, its MegaROM and its music (mynos-3rsx.53.1.1, 53.1.2)

**Symptom.** The MSX1's new game (the most the machine can do) wants
Konami's SCC: five channels of wavetable sound. The emulator had the
chip and the cartridge; Zeta made only ASCII16 MegaROMs, and the SCC is
on another cartridge, Konami's SCC mapper.
**Diagnosis.** Konami SCC has four 8 KB banks (written at 0x5000,
0x7000, 0x9000, 0xB000) where ASCII16 has two of 16 KB; and the SCC
answers at 0x9800 only while bank 0x3F is at 0x8000, that is over the
lower half of page 2, where Zeta's banked code, the audio bank and the
home's second half live.
**Fix.** `megarom N scc` keeps Zeta's 16 KB banks: bank b is the 8 KB
banks 2b and 2b + 1, a map two writes (34 T for 13, A lost), made in the
one place gen.ml writes it and the two loaders that map a bank by
themselves; the boot writes bank 1 too, so that a mapper told by its
writes (openMSX's, fMSX's, ours) finds Konami SCC. The player writes a
shadow of the SCC's registers in RAM while it reads the song with page
2's bank in; rt_scc_flush, pinned in page 1, maps the SCC, writes the
waves that changed (each through a 32-byte buffer, read before the
SCC goes in), the periods that changed (a note's), the volumes and the
channels on, then rv_bank's
half back: so the flush works from the frame interrupt whatever bank
the program was in, and from the audio bank's trampolines too.
**Lesson.** When a chip's registers sit in the address space that code
and data use, keep everything but the last copy away from the window:
a shadow and a short flush in fixed memory make the window's opening
one place to get right.

## 2026-12-05 — Zeta: parallax on the pre-shifted scroller (mynos-3rsx.53.1.3)

**Symptom.** The cave shooter wants a far layer moving slower than the
cave, on the MSX1, whose only scroll is the pre-shifted tile pairs.
**Diagnosis.** A pair's pattern is fixed per step (block of patterns);
the far layer's offset is another, slower number. Every pair holding the
far tile would need rewriting each step: too many patterns.
**Fix.** Only the far tile beside itself shows the far layer: its pair's
pattern, in the block now shown, is written again at each step rolled by
(world_x / d) mod 8 (8 rolls a table, 24 bytes a step, ~1.1 kT); beside
another tile the far tile is its background. With sparse art (stars)
the edges need no care.
**Lesson.** On a machine without the feature, pick the art that makes
the cheap version look right: a parallax of stars costs 24 bytes a step,
a parallax of a full wall would cost every pair.

## 2026-12-05 — Zeta: tile bosses and a scroller's stages (mynos-3rsx.53.1.4, 53.1.6)

**Symptom.** The cave shooter's bosses are big (tens of cells) and its
levels each have their own cave; Zeta's cells actors were up to 16 cells
moving a cell at a time, and a Scroller smooth had one map. Building the
stages, a second map drew with the first map's tiles' patterns, and the
stages' data would not lie at the same addresses.
**Diagnosis.** smooth_map read a tile's pixels at (number - 128): right
only for the first `tiles` of a game. The stages' layout: the second
map's width was the first's after its pairs were made (one column
fewer).
**Fix.** A big cells actor's sheet is made at build time, its frames
shifted down a few pixels at a time (a pixel row moves with its
colours: no clash), the same tiles once, at the source tiles' numbers;
a routine writes it a row at a time and blanks only the cells it
leaves. The stages: one layout for every stage (pairs padded, the far
pair first), each stage's data in its bank with labels renamed and
asserted at the first's addresses; the routines in page 1, the
trampolines mapping the stage's bank. Pairs read their tiles from their
own base. zt writes the failing source to $ZT_FAILASM.
**Lesson.** Assert the layout you rely on: the assembler's ASSERTs
pointed at the one table that moved, and the dumped source showed why
in one count.

## 2026-12-05 — Starvein: the asset packs' art, and page 1 full (mynos-3rsx.53.1.5)

**Symptom.** The MSX1's new game first had art drawn by scripts; the
owner asked for free asset packs. With the packs' bosses (48 x 48) and
seven SCC songs the build stopped: "the tables do not fit in page 1:
2055 bytes over", the songs the largest tables.
**Diagnosis.** With code in banks (the scroller's stages) the ROM's
tables go in page 1, which every bank sees; an SCC song could not go in
the audio bank (`bank auto` was the AY's only). The art: shaded 24-bit
pixel art does not survive a plain nearest-colour mapping on the
TMS9918, which wants two colours a row of 8 pixels in a tile; fixed
luminance thresholds flattened the caves' rock into one tone.
**Fix.** `bank auto` on SCC songs: the songs, the waves and the effects
in the audio bank, the player called through that bank's trampolines
(rt_scc in the audio routines' family), the flush mapping it back.
starvein/convert.py turns the packs' pictures (kept in src/, credited in
CREDITS.md) into MSX1 pictures: each piece's shades in thirds of its own
range, mapped to a stage's three colours, rows of 8 pixels brought to
two colours; the bosses' sheets (58 to 79 shifted tiles) over the
font's lower case, which the game never writes.
**Lesson.** Measure an asset against the machine before drawing the
game around it: the bosses' tile counts decided where their patterns
could live, and the conversion's thresholds had to be the piece's own.

## 2026-12-05 — Starvein's recorded run, and a state that leaks (mynos-3rsx.53.1.5, mynos-kwex)

**Symptom.** A beam search over Starvein's moves (states saved and loaded,
as the adventure's and the platformer's) found runs through the three
stages and bosses, but the same input replayed from the start lost lives
in the third stage and never killed its boss.
**Diagnosis.** Two faults. The search compared the lives with the three
at the start, so after the extra lives a lost one passed unseen. And
the replay left the search's states at one segment (a RAM hash kept for
each move pointed at it): saving a state, playing another candidate on
the same machine and loading the state back does not give the machine
the state had: the RAM then differs from a straight run at frame 5235
(first in the C-BIOS work area); a state loaded into a fresh machine
gives the same RAM for 12600 frames. Something of packages/msx's machine
is not in its .state (mynos-kwex).
**Fix.** The searches (Starvein's, the platformer's) load each state into
a fresh machine, check the lives segment by segment, and replay the run
from the start at the end, comparing each segment's RAM hash. Starvein's
run: the three stages and bosses, no life lost, 5458 points. The smooth
scroller's fill, made faster (its row unrolled), moved the platformer's
busy frames: its two recorded runs were found again.
**Lesson.** A search over savestates is only as good as the states: test
a save/load round trip with something else played in between, not just
save-then-load; and verify every found run by replaying it from scratch.

## 2026-12-05 — Archipelago: MSX2 sprites that cost a frame (mynos-3rsx.53.2)

**Symptom.** The MSX2 game overran its frame about one in eight in busy
stretches; one frame in the profile spent 13.6 kT in rt_spr2_dirty,
another 14.4 kT later.
**Diagnosis.** Sprite mode 2 keeps a table of 16 line colours per
hardware sprite; the flush rewrites a slot's table when the sprite shown
there changes. `draw first` on the player makes the MSX2's flush rotate
the list every frame (the MSX1's multiplexing), so every slot changed
every frame. Without it the list keeps its order, but an actor that goes
shifts all the ones after it by its sprites: a shot dying ahead of the
planes moved every plane piece one slot on.
**Fix.** No `draw first` (the player, declared first, is first anyway);
the one-sprite actors (shots, bullets) declared last, where a shift lands
each on a sprite of the same colours. 3 full frames in 600.
**Lesson.** On the MSX2 the order of the display list is a cost: put what
comes and goes often, and looks alike, at its end.

## 2026-12-06 — Archipelago's clouds and glints: what a frame can still take (mynos-3rsx.53.2)

**Symptom.** With two clouds in sprites (32 x 16, the last in the
display list) the busiest 600 frames of the run went from one full frame
to six, and the recorded run, found frame by frame, no longer reached the
end (any change in which frames overrun moves the game against its
input).
**Diagnosis.** Three costs. The clouds' first picture gave each of their
16 x 16 pieces its own line colours, so a shot gone ahead of them moved
them on to sprites whose colour tables had to be written again
(rt_spr2_dirty, ~600 T a slot). The hud's score, five `% 10` and `// 10`
of a u16, took 17 kT in the frame a plane was shot (rt_div16). And a cloud
costs ~1 kT a frame of its own (its update and its two pieces' entries).
**Fix.** The clouds drawn so that all four pieces have the same colour
for each line (lines 2..15 drawn in every piece, white then the shade):
the compiler gives them one colour block, and a shift moves only the
boundary slot's table. The score's digits by subtraction of 10000, 1000,
100, 10, 1 (a few hundred T). One cloud at a time, 40 frames apart. The
same 600 frames: no full frame (the worst 55.6 kT). The run was searched
again.
**Lesson.** On the MSX2 a sprite's line colours are part of its cost:
pieces that share a colour block move along the display list for free.
And a u16 division is 3.4 kT on the Z80: a counter shown in decimal is
cheaper by subtraction (or kept in BCD).
The glints cost nothing a frame: two palette entries (14, 15) that the
game rewrites every 8 frames (vdp.palette_color, ~100 T), the marks on
the sea drawn once, in the map's cells.

## 2026-12-06 — Archipelago: "the bullets don't hurt the plane" (mynos-3rsx.53.2)

**Symptom.** In the video the owner saw the enemies' bullets cross the
player's plane without a hit.
**Diagnosis.** Frame by frame (the ship's and the bullets' places read
from the RAM): one bullet crossed the cockpit in the last frames of the
2 s of safety at a stage's start (the plane blinks then); all the others
crossed the wings. The hitbox was (13, 5, 6, 6): 6 x 6 on the cockpit of
a plane 26 pixels wide; and the recorded run, found by a search that
drops any try that loses a life, flies as close to the bullets as it can.
**Fix.** The hitbox (10, 3, 12, 10): the fuselage and the wings' inner
half; a shot on a wing's tip still goes by.
**Lesson.** A small hitbox is a shooter's convention, but it must look
fair on the sprite: what the player sees hit must be hit.

## 2026-12-06 — Zeta: a pixel scroller for the Spectrum 128K (mynos-3rsx.53.4.1)

**Symptom.** The ZX128 game (a run-and-gun platformer, the owner's
choice) wants a horizontal scroll of 2 pixels a step; Zeta's Spectrum
scrollers move a character (8 pixels) at a time, every 8 frames.
**Diagnosis.** The ULA has no scroll register: every step redraws the
view. A full-screen copy is ~130 kT (two frames); shifting the bitmap
in place is slower still. Most of a platformer's view is sky or solid
ground, the same at every pixel offset.
**Fix.** PixelScroll (lib.ml, runtime/zxpix.asm): at build time the map's
8 x 8 cells in horizontal pairs, each pair's image at the 4 even phases
pre-shifted and deduplicated, the tables in bank 7 above its screen; each
step draws the hidden screen (bank 5 or 7), only the cells whose pair
changed, or that are not uniform when the view moved (a shadow of the
pair ids per screen), ORs the sprites on it through ula.draw_to, marks
their cells stale, and the frame interrupt swaps the screens. pixscroll.zt:
57 kT a drawing (16 rows), with `tick every 2` (built: the scenes' loop
waits N frames; with rate native) inside the 141 kT of two frames. The
tiles' flags give span_v/span_h/flags_at, so the platformer controller
can use it as its world.
**Lesson.** The hot loop stays in the runtime's assembly (~56 T a cell
kept, ~310 T a cell drawn; the compiler's code would be several times
slower), everything else in Zeta and at build time: the work moves to the
build, where it is free.

## 2026-12-06 — Moonbolt: 16 KB under bank 7 (mynos-3rsx.53.4.3)

**Symptom.** Moonbolt's first build passed 0xC000: with bank 7 kept at
0xC000 (the second screen) the program must end under it, and Zeta
refuses code banks with bank 7. The view's tables were 9.3 KB, the
pre-shifted sprites 8 KB, the songs a few more.
**Diagnosis.** Code banks and a kept bank 7 both want the 16 KB window;
data does not need the window while it is used, only a copy at a level's
start. And on the Spectrum the sprites' unshifted patterns (spr_patterns,
672 bytes) were emitted though the runtime draws only from the shifted
ones.
**Fix.** Data banks on the 128K: `const … bank N` (1, 3, 4, 6) with bank 7
kept puts a table in RAM bank N; zt_bank_copy copies it out through a
buffer under 0xC000 (the asm names it far_LABEL, outside the check of the
tables a bank's code reads). PixelScroll(maps […] banks […]): each level's
tables in its bank, copied into bank 7 and RAM by start(level, x). The
songs of such a game in a data bank too, the audio's trampolines mapping
from the copy of port 0x7FFD (the screen shown kept) and the interrupt
leaving the banks alone. A program past 0xC000 with bank 7 kept is built
again with its sprites in 4 shifts; spr_patterns empty on the Spectrum.
**Lesson.** On the 128K the 16 KB window is the scarce thing, not the
128 KB: what is read once (a level, a song's bytes) belongs in a bank.

## 2026-12-06 — tick every 2 lasted 3 frames (mynos-3rsx.53.4.2)

**Symptom.** Moonbolt's screen changed every 3 frames, not every 2,
though a step's work (~66 kT) was under two frames' 141 kT.
**Diagnosis.** `tick every N` was N `wait frame`s after the work: a step
whose work passed one frame (70.9 kT) waited for the next interrupt and
then one more. Also the tile collisions multiplied (rt_mul16, 2.6 kT a
frame) for the tile map's row.
**Fix.** WaitTick: the frames counted from the last step's start
(sys_frame), halting only while fewer than N have passed; the tile map in
RAM with rows 256 bytes apart. The ground's inside a checker of a 2-pixel
period (the same at every phase: never drawn again). Now 25 Hz (174 of 185
changes 2 frames apart), ~90 kT a step.
**Lesson.** "Every N frames" means from the start of the last step, not N
waits after it.

## 2026-12-06 — Moonbolt's search: three ways to stand still (mynos-3rsx.53.4)

**Symptom.** The beam search for Moonbolt's recorded run stayed for
thousands of segments at the first pit (progress ~330 pixels), or at a
progress no input could explain.
**Diagnosis.** Three causes, one under the other. (1) Walking left past
the screen's edge, the hero's x (a u8) wrapped to ~250, which the view's
follow took for the far right: the view jumped on, the hero with it. (2)
A state saved and loaded did not go on as the machine would have: the
Spectrum emulator's `load` takes a snapshot's first interrupt as already
served (a .z80's first frame has none) and sets the frame's T-state to
0, and a .z80 keeps no HALT: a CPU halted at the save, its PC on the
HALT, took the interrupt before the HALT and halted again for a whole
frame. The game (its steps counted from the frame counter) went a frame
off the run that had not stopped: the search found moves that worked only
across loads (a test: the same run straight on and saved at frame 150,
the RAM compared frame by frame). (3) The search kept one candidate a
place, the place its x: a jump and a walk at the same x were the same
place, the walk kept, the jump dropped for good (its state file deleted),
so no backtracking could find it. And most enemies never came: a column
just in the view was 248..256 pixels on, and spawn_ahead skipped for good
what it could not place under 248.
**Fix.** The hero kept inside the screen; the enemies born at x 240 at
most (moonbolt.zt). Spectrum.load_state (packages/zxspectrum: load, the
next interrupt still to come, the frame's T-state and the HALT from
FILE.ft, which save_state now writes beside the .z80; Z80.set_halted in
packages/retro) for states written by save_state: the same RAM as the
straight run for 1350 frames. The search's place its x and its height,
its rank the progress plus 3 pixels a point of score (a run that shoots).
**Lesson.** A search is a test of the game: what it cannot do points at
a bug, in the game or in the tools, before it points at the search. And
a saved state must resume exactly where the machine was, interrupts
included, or every run found through it is suspect.

## 2026-12-06 — Masked sprites against the beam: the bookkeeping costs more than the pixels (mynos-3rsx.53.3.2)

**Symptom.** The first flush of `sprites masked` (character row by
character row, each row's pieces built from the display list) took ~9 kT
a sprite, twelve balls ~110 kT a flush: two frames; and the rows it
judged ahead of the beam tore.
**Diagnosis.** tmp/zx/calls.ml (each routine's real T-states from its
entry to its return, with its sprite's bytes and lines) and lprof.ml
(T-states by local label): the pixels (the masked drawing, the erase
from the glyphs) were ~3.5 kT a sprite; the rest was bookkeeping: each
piece of a sprite (a character row of it) built, listed and costed
cost ~1.3 kT, three pieces a sprite. Estimating by counting
instructions was wrong by half: IX/IY and memory operands make the
average Z80 instruction ~10 T. The clock, built on those estimates, ran
3-4 times behind the real time: the "ahead" decisions were wrong.
**Fix.** Sprites, not pieces: each sprite's info built once, the old and
new sprites sorted by top line, taken in clusters whose lines overlap
(erased, then drawn: overlaps come out right), the drawing crossing the
character rows itself. The costs measured and fitted (drawing 330 T +
lines x (37 bytes + 35); erase per row 280 + 100 bytes + 22 a byte-line;
build ~1.5 kT a sprite + 120 T a sprite moved in the order) and put in
the descriptors at build time; the clock within ~1 kT of the real one.
A cluster that can be neither ahead of the beam nor behind it is put off
to the next flush instead of waited for (waiting cost 25-40 kT). The
picture check (TORN) counts such a cluster's frame-late picture as torn,
so the test checks the beam itself: no cluster's work overlaps the beam
on its lines (run_zx `beam:`).
**Lesson.** On the Z80, measure, never count: a routine's cost from the
emulator, per call, with its arguments, gives a model in minutes that
instruction counting misses by a factor of two. And when the overhead is
per piece, reduce the pieces before tuning them.

## 2026-12-07 — Lamplighter: the clusters the beam caught in play, a room with no edge (mynos-3rsx.53.3)

**Symptom.** masked.zt caught no cluster, but Lamplighter (tick every 2,
~8 sprites) had 52 caught clusters in 2500 frames; the hero vanished
near the right edge; walking off the right edge showed garbage and hung
the game.
**Diagnosis.** run_zx's `beam:` check gives the frame of the first
caught cluster. With tick every 2 the flush did not start at the frame
interrupt: the step that ran long pushed it into the frame, and the
clock (from the interrupt) was behind. The remaining drift grew with the
time since the interrupt (the clock's costs a little low). The vanishing
hero: the engine skipped a sprite past x 240 (no clipping). The hang: a
world of one room has no room beyond its edge; leaving it loaded the
room at an index past the grid.
**Fix.** The masked flush waits for the interrupt itself (`halt`, or the
beeper song's player) and the main loop waits tick − 1 frames; the
cluster and pending costs measured; the margin grows with the clock
(125 units + now/16). Right-edge clipping (routines for 1 or 2 of a
sprite's 3 bytes). Beyond the grid a room's edge is a wall, as D9 says
(the hero clamped, its speed zeroed). In play now no cluster caught in
~3100 (several 2500-frame runs).
**Lesson.** A frame budget checked on a demo with fixed sprites says
little about a game: the game's long steps move when the work starts.
Check the beam where it is played.

## 2026-12-07 — Lamplighter's second wave never ended (mynos-3rsx.53.3)

**Symptom.** The search for a played run cleared the first wave, then
sat at score 90 in the second for 250,000 frames (and its `timeout`
never stopped it: the signal does not reach the process in the
container).
**Diagnosis.** Two causes, one after the other. First the search's: after
the game over the title keeps lives at 0, a life never "lost", so the
search parked there with its old score. With those runs dropped, the
game's: the glooms stomped, the two moths stayed alive. `moves wave` is a
square wave (D42): with period 32 the moths shuttled ±48 pixels around
their chimney, at the top of the arena, out of reach; they never snuff,
so nothing ended the wave.
**Fix.** The moths' periods 128 in x and y: they cross the arena and
drift down and up again through its upper half (a ledge stops them from
above), within reach of the middle tiers. The search drops runs with no
lives or a dying hero, breaks its ties by the distance to the nearest
creature (from above), and stops itself after MAXSEC seconds of CPU.
**Lesson.** A wave that ends only when every creature dies needs every
creature to be reachable; a search that plays the game finds out. And a
timeout outside a container does not reach the work inside it.

## 2026-12-10 — The V9938's commands were instant, and the old timing tables were wrong (mynos-ccb.1)

**Symptom.** msx did every V9938 command at once: CE was never seen
set, so a program that works while a copy runs, or measures it, saw it
done before it began. The obvious fix, the timing tables blueMSX and
older openMSX carried (cycles a unit, by command, display and sprites),
would have been a guess: nobody here had checked them.
**Diagnosis.** A test ROM (`tests/msx/rom/cmdtime.asm`) starts each
command at the picture's start and counts its polls of CE, on openMSX
21 (headless, `-script`, `set renderer none`) and on msx. Three shapes
of the same 1,024-byte HMMV separated a unit's cost from a row's (64
cycles). The units' costs mostly match the old tables, but not all:
LMMM with the sprites on is 153 cycles, not 197; YMMM 89 and 122, not
68 and 125; LINE and SRCH depend on the sprites too. And a command
started at the vertical blank goes at the display-off speed until the
picture begins: a first ROM that started there measured the blank only
for the short commands.
**Fix.** `vdp_cmd.ml` runs a command a unit at a time from the VDP's
clock (the machine's T-states, six VDP cycles each), at the speed of
the line the beam is on. All the ROM's counts come within 2% of
openMSX's. The same ROMs found two flags msx had wrong: TR stays set
after an HMMC's last byte, and a SRCH that finds nothing leaves BD as it
was.
Three of Zeta's recorded MSX2 plays then failed. With instant commands
and everything else new they passed: the timing alone moved them.
landfall's descent had replayed msxdsl's keys frame for frame; on
openMSX msxdsl's LANDFALL takes 53 frames from Descent's enter to its
first update and Zeta's port 65 (msx now 64, with instant commands 48):
the match was the instant commands', and no shift of the keys gives
the 490 back (mynos-eohz). Adventure's and Archipelago's runs were found
by searches on the instant emulator (mynos-qe3k).
**Lesson.** A timing table is a measurement someone made; measure
again where it matters, against the reference you trust, and measure
where the thing runs (in the picture, not in the blank). And a play
recorded on an emulator holds only its timing: a port that matches its
original there may not on the machine.

## 2026-12-11 — Descent's cells: RLE saves ROM, not time (mynos-eohz)

**Symptom.** With msx 2.7's timed V9938 commands, Zeta's LANDFALL
reached Descent's first update 12 frames after msxdsl's (msx: 64
against 54; openMSX: 65 against 53), and the descent scenario, msxdsl's
recorded keys replayed, no longer ended where it used to.
**Diagnosis.** Both ROMs load the 178 terrain cells with the same
decoder (Zeta's `rt_img_load_di`, msxdsl's `rt_img_load2`): a literal
token sends its bytes with `otir`, about 21 T a byte; a run token with
`out`/`djnz`, about 25 T a byte; each token costs some 80-95 T more.
A run is never faster to load than the same bytes as literals. msxdsl's
Descent asks for `compress=None` (descent.py: "entering Descent is 8
frames shorter"); Zeta's port compressed the cells, and Zeta's
`rle_line` makes a token of every run of two, where msxdsl's waits for
no literal to be pending. Estimated on tiles.png: Zeta's RLE 1.87 M T,
msxdsl's RLE 1.47, raw 1.10. With the commands instant the difference
was hidden; with their time, the CPU's extra work and the waits on CE
add up.
**Fix.** An image option `raw` (SPEC, Screen 8; screen 5 too): each
half-line one literal token, 129 bytes of ROM for 128. descent.zt's
terrain is `raw`: 49.5 KB of ROM, and Descent's first update comes 51
frames after its enter (msxdsl's 54). The replay no longer matches
msxdsl's frame for frame: msxdsl's own ROM, on msx 2.7, does not lose
the game at 490 either, and the keys shifted by any number of frames
part from it after some 6,000 frames (the collisions are the game's own
software, and a frame's difference anywhere moves them). By the owner's
goal for Zeta (not a copy of msxdsl's ROMs, LANDFALL a test game with
its scenarios), the scenario keeps Zeta's own result: two lives lost by
395, the extra life at 500, the boss down with 750, Caves with 2 lives.
**Lesson.** Compression is a trade of ROM against time, and for RLE on
a Z80 the time always goes the same way: unpacked data loads faster.
When a port is slower than its original, compare what the original
chose not to do.

## 2026-12-13 — BASIC said "Model: none" with a model there

**Symptom.** On the owner's Pi 500 (MyNOS 2.1), BASIC's start screen
said `Model: none`, though /etc/secrets/llm.env was written and llmd
answered.

**Diagnosis.** The line was `Sys.file_exists "/etc/secrets/llm.env"`. In
2.1 the secrets are secretsd's, which shows llm.env to llmd only: its log
said "refused: /etc/secrets/llm.env to basic", at each start. The model
itself worked: BASIC's questions go to llmd, which reads the file at
each request.

**Cause.** A check of a file the program has no right to see, written
before the secrets had an owner.

**Fix.** BASIC asks llmd its profiles (`Llm.Profiles`) and shows the
default's name, or `none` when llmd has none or is not there. basic 1.2.
secretsd's rules unchanged.

**Lesson.** Ask the service, not its configuration: the file is the
service's business, and its rules may change.

## 2026-12-13 — The System monitor's file systems over each other

**Symptom.** On the owner's Pi 500 (2.1, a 1920-pixel screen), the
System monitor's row of file systems ran over itself and over the Pi's
line (its clock, temperature): text drawn on text.

**Diagnosis.** The row put the mounts side by side from the left, as many
as there were, and the Pi's line at its right end, at the same height.
2.1 mounts five (`/`, `/tmp`, `/mnt/disk0`, `/etc/secrets`, `/svc`); with
1.x's two or three it had always fitted.

**Fix.** sysmonitor 1.4: the file systems in rows, as many as fit (on the
first, beside the Pi's line), the processes' list lower by the rows
added. Tried on the Pi 500.

**Lesson.** A row laid out by counting on a few items needs a rule for
many.

## 2026-12-13 — zt run: "the msx package is not installed", with msx there

**Symptom.** On the owner's Pi 500 (2.1), `zt run` said the msx package
was not installed; msx was installed and ran by itself. The same for
the Spectrum's zx48 and zx128.

**Diagnosis.** zt starts an emulator as its command does, through
/usr/local/bin/PROGRAM.opt or PROGRAM.byte: an OCaml package, optimized
or not. On a Pi, 2.1's msx and zxspectrum are native packages:
/usr/local/bin/msx is a script whose `#!` names
/usr/local/pkg/msx/bin/msx, and neither file zt looked for exists.

**Fix.** zt_emu.ml: with neither, the command's `#!` line names the
program (not ocamlrun), started as the others: [program; script;
args], the script's name telling msx from msx2, zxspectrum from zx128.
Tried on the Pi 500: zeta 0.10's sources with this file, optimized
there (`pkg optimize -u zeta`, then `pkg optimize zeta`).

**Lesson.** A program that starts another should start it as its
command does, whatever the command is.

## 2026-12-17 — A state loaded into a halted machine skipped a byte (mynos-kwex)

**Symptom.** Starvein's search (2026-12-05) found that saving a state,
playing something else on the same machine and loading the state back
did not give the run a fresh machine makes from that state: the RAM
differed from a straight run some frames later (0xF36C, C-BIOS's work
area, at frame 5235).
**Diagnosis.** A scan over the save points 5200-5260, each state loaded
into a machine that had played 16 frames of other keys and stopped in a
HALT: every state saved while the CPU was halted ran on as the straight
run; 12 of those saved while it ran (Starvein's busy frames overrun into
the next one) differed, within a frame or a few.
**Cause.** packages/msx's state held the registers but not the Z80's
HALT. A HALT keeps the PC on the instruction and leaves a flag that the
interrupt reads to resume a byte later. Loaded into a halted machine, a
state saved outside a HALT kept the flag: the next interrupt that came
before the program reached a HALT of its own pushed PC + 1, and the
program came back a byte past where it was. The flag only matters at an
interrupt, so a game that always waits in a HALT (Westen House) never
showed it. The Spectrum's state has kept the HALT since 2026-12-06; the
MSX's had a byte for the PSG's latch, always written 0.
**Fix.** State version 3: the CPU's hidden state (Z80.hidden: the HALT,
an EI just run, Q) and the PSG's latch (Ay8910.selected). States of
versions 1 and 2 are still read: their HALT is guessed from the PC (on
a HALT instruction). The scan now gives the straight run's RAM at every
save point. tests/msx: a Westen state taken outside a HALT, loaded into
the same machine after 16 frames of other keys, stopped in a HALT: not
halted after the load, and the next 300 frames' RAM are a fresh
machine's (fails without the fix).
**Lesson.** A savestate holds everything the next instruction depends
on, flags the debugger shows apart from the registers too. Test the
round trip from a machine in a different state (halted, other keys),
and at save points where the program is mid-work, not only idle.

## 2026-12-17 — The recorded runs found again, the searches kept (mynos-qe3k)

**Symptom.** adventure.zt's run2 (MSX2) and archipelago.zt's run no
longer won once msx 2.7's V9938 commands took their time: both had been
found by searches on the emulator whose commands were instant, and the
searches' scripts lived in apps/tmp, deleted on 2026-12-10. Both
scenarios were kept off (# on: none).
**Diagnosis.** A recorded input belongs to the machine's timing: a room
drawn by the VDP's commands now takes its frames, the actors and the
enemies move on another schedule, and the input desyncs within seconds.
Writing the searches again turned up two things. The adventure's ranking
by score first, then the waypoints, let the MSX2's runs walk past the
chest (the guide opens it at its waypoint 21) with 20 points of slimes,
one key short of the second door: stuck for good at the first door's
room. And Archipelago logs "clear score" after every boss: the first try
stopped after the first stage.
**Fix.** tests/zeta/search (README there): common.ml, a beam search whose
runs are states in memory (Msx.state and Msx.set_state, new in msx 2.8;
a state loaded into the machine resumes exactly since mynos-kwex), one a
place, backing up and searching wider at a dead end; adventure.ml (the
kit's moves: segments of 12 frames, eight ways or standing, a sword
stroke; guided by the MSX1's run, which still wins: a waypoint passed
only near it, in its room, with the guide's score there at least;
distances in the whole world's pixels, so that a waypoint in the next
room leads to the door); archipelago.ml (a move every 16 frames, fire
held, done at "next 0 lap 1"); run.sh builds the ROMs as game.sh does
and runs the search native (the dev-x86_64 container's ocamlopt), then
replays the run from the start as run_rom does. Found: the adventure in
1250 frames, 940 points (two slimes on the way), Archipelago's three
stages in 9292 frames, no life lost, 6912 points. Both scenarios on
again; tests/zeta's adventure and archipelago: all ok.
**Lesson.** Keep the tools that made a test's data with the test: a
recorded run is output, the search is the source. A guide's waypoints
are a place and a state of the quest, not a place alone.

## 2026-12-24 — Publishing utils 1.7: three things to look at first

**The stamp.** The archive the checks had left was built from a tree with
changes not committed, and named a commit without utils 1.7;
`pkg-build.sh` keeps an archive whose content is the same, stamp and all.
Moved aside, and built again at a clean commit (5dc28ef4).
**The primitives.** utils is linked with this tree's (`PRIMITIVES=tree`):
1.7 names 20 that 1.6 did not, the newest of 2026-12-23. `MIN_MYNOS`
cannot say so: every 2.1 counts as 2.1, whatever its commit. On an older
one `pkg` finds them missing and compiles the sources, and where they do
not compile either it says that the package needs a newer MyNOS (read in
pkg.ml, not tried on such a system).
**The old archives.** `pkg-publish.sh` would have deleted 40 archives of
other packages, which the last publications had left there on purpose:
only the new index-2.1.json and utils's archive were taken from its dry
run.
**Lesson.** Run `DRY_RUN=1` and read all it would do, not only the entry
one came for.

## 2026-12-24 — nettools 1.15: sshd runs another shell, and keeps its job control

**Symptom.** MyNOX (mynos-7wqy.11) wanted its sessions in BusyBox's ash.
Given it, ash printed "can't set tty process group: Not a tty" and ended
at once, in a session with a terminal and without.

**Diagnosis.** ash, interactive, makes a group of its own and makes it the
terminal's foreground (tcsetpgrp: libmynos sends the console a Foreground
of minus the group, then asks Front and compares). sshd's console took a
Foreground only for a child of the caller, a pid, and said the old one back:
ash took the refusal for a fatal error (BusyBox's xtcsetpgrp).

**Cause.** sshd's console knew MyNOS's sh, which names the program it waits
for; groups were left out on purpose (their primitive would keep nettools
from an older MyNOS).

**Fix.** `SHELL` in sshd's environment (MyNOX's init.rc gives it) names the
sessions' shell; without it, `sh.byte` as before. The console takes a group
from its leader or the leader's parent, says it back at Front, and keeps
the leader as the foreground for Ctrl-C and Ctrl-Z; the shell's own group
(its parent is sshd) puts nobody there, and the shell reads its Ctrl-C.
Signals go through the native shell's `kill`. No primitive is new: MyNOS's
sh, which never sends a group, sees no change. The suite logs in to MyNOX
with and without a terminal, and interrupts a job (`sec_mynox`).

**Lesson.** A protocol answered for one client knows that client's
habits: the second client found the refusals the first never met.


## 2026-12-25 — nettools 1.20: ssh under git (mynos-7wqy.17)

**Symptom.** In MyNOX, `git clone user@host:repo` failed at once: ssh
printed its usage line.

**Cause.** git runs `ssh -o SendEnv=GIT_PROTOCOL host git-upload-pack
'repo'`, and our ssh knew no `-o`. Past that, its question about a new
server's key went to standard output and its answer came from standard
input. Under git, both are the protocol's pipe.

**Fix.** ssh takes OpenSSH's `-o` (Port, User, IdentityFile, BatchMode,
StrictHostKeyChecking; the rest ignored). It writes its questions to
stderr and asks only when standard input is a terminal. Clone and push
over ssh work in MyNOX, and lane c checks them.

**Lesson.** A client that other programs run must keep stdin and stdout
for the data. Questions belong to the terminal.

## 2026-12-25 — nettools 1.18: a disk that is not fatfs's (mynos-8byl.4)

- **Symptom:** on a machine with an ext2 disk, the network window shared
  `fatfs`, which is not there; `ext2`, exported by hand and imported by another
  machine, was a service there but no folder of `/net`.
- **Cause:** ipcd had the list of the file services twice, and the disk's name
  in both; the window had it written.
- **Fix:** one list, with `ext2` in it, whose folder is `disk` too; the window
  asks mountd who has `/mnt/disk0`.
- **Not published** yet.

## 2026-12-27 — A package's home: HOME, and not Users.home () (mynos-t6ra.14)

- **Symptom:** an application of ale's said and kept its files at `/home/user/...`:
  the right folder (a second name of each one's home), with a name that tells
  another person nothing.
- **Cause:** the path was written in 16 applications, 25 times in Euterpe alone.
- **Choice:** the library has `Users.home ()`, but a package's sources are compiled on
  the MyNOS that installs it (Optimize, or bytecode of the other word size): with
  a library from before it they would not compile. So each has three lines
  of its own that read `HOME`, with `/home/user` when there is none.
- **What stays the same:** files kept before are found, since both names are the
  same folder; a project of Euterpe's with the old paths in it opens.

## 2026-12-28 — DOSBox for the second user (mynos-t6ra.16)

**Symptom.** DOSBox's configuration and its C: were put in place by `pkg install`, in one
home. Another user who typed `dosbox` got DOSBox's own defaults, and no C:.

**Cause.** From the days of one user: what is each person's was made when the package came, and
not when the person did.

**Repair.** `dosbox-firststart.patch`: without a configuration in `~/.dosbox`, the package's is
copied there, with `~/dos`; what is there stays. It mounts `~/dos`, which DOSBox resolves
itself. pkg does not do it for all: as the system it would write in homes where a
user may have left a link. Tried with two users, each writing a file on their C:.

**Lesson.** An installation is the machine's; what is a person's is made at that person's first start.

## 2026-12-29 — Python said it ran on "linux2" (mynos-7wqy.53)

- **Symptom:** pkgsrc's Python 3.13 on MyNOS: `sys.platform` is `linux2`, which
  Python 3 has not said since 3.3. `sys.platform == "linux"` is false: in the
  standard library `uuid` and `multiprocessing`, outside it many packages.
- **Cause:** `lang/python313/platname.mk` gives `linux` to Linux; for a system
  it does not name, its lower case name and its version: MyNOS's are `linux`
  (what its GNU triplet says) and 2.
- **Fix:** MyNOS beside Linux there, revision nb1. The build machine's Python,
  which a cross build asks for, may be of another revision: it was asked for
  with the same one, and would have been built again.
- **Checked:** the packages of the three processors beside those of before: the
  names of `_sysconfigdata`, and `lchmod`, which Python avoids on Linux.
- **Found on the way, not Python's:** `asyncio` does not start (`clock_getres`
  is not there), nor `multiprocessing`'s `Pool` (`sem_open` wants `/dev/shm`):
  the same before.
- **Lesson:** a port's name for the platform is an interface: compare it with
  what programs test, not with what builds.

## 2026-12-29 — Zeta's isometric rooms on the MSX1: the VDP's port is not the obstacle (mynos-3rsx.54)

- **Question** (the owner's): could Knossos, made for the Spectrum 128K, go to
  the MSX? SPEC C14 said "the MSX1 not": its video memory is behind a port, and
  the engine (`iso.asm`) draws in software. Tried with `isoroom.zt`.
- **Found:** the engine touches the screen in three places: the room's first
  drawing, its colours, the copy of a rectangle composed in RAM. On the MSX the
  first goes through the compositor too, in three bands of 2 KB, so the video
  memory is never read; the copy is new (`zi_vout`): screen 2 keeps a cell's 8
  lines together, so a cell at a time, `outi` and `add hl,de`, 30 T a byte (the
  TMS9918 takes 29 while it shows the screen).
- **Measured** (our emulators, 80 steps with no waits): 170,000 T a step on the
  MSX1, 148,000 on the 48K: 47 ms and 42. The VDP's writes are 3% of it; the rest
  is the composing, the same code, slower by the MSX's wait state at each
  instruction. Our Spectrum has no contention (mynos-frmu): a real one is slower
  than that. A room: 0.8 s and 0.4, the Spectrum's drawn by a shorter way.
- **Checked:** the picture, pixel by pixel: 76 differ from the Spectrum's, none
  from the Spectrum's drawn through its compositor. They are the Spectrum's own:
  its first drawing lays the floor's slabs in the blocks' order, the compositor
  before them all, so a few pixels at the walls' feet change where something has
  walked. Left as it is.
- **Not tried:** a real MSX; Knossos; its duel, which has another engine
  (`zxfig.asm`).
- **Lesson:** measure where the time goes before naming the obstacle.

## 2026-12-29 — The MSX's isometric compositor: a step in a third of the time (mynos-3rsx.54)

- **Symptom:** a step of isoroom's figure took 172,000 T on the MSX1, almost
  three frames. Asked by the owner to bring it down, on the MSX only.
- **Diagnosis:** Codex, asked for advice, counted the loops: the time is in
  choosing the blocks and in composing them, not in the VDP. Measured then to the
  T-state, by label (80 steps): choosing 70,000, drawing 61,000, looking for the
  objects 14,000 (8 records on each of 14 diagonals), products by repeated sums
  6,400, the VDP 5,400. Its estimates were close to that.
- **Fix:** `runtime/isomsx.asm`, read after `iso.asm` on the MSX only, whose
  `zi_rect` and `zi_robjs` replace that file's:
  - each diagonal's layers and columns bounded before a cell is read, the
    diagonals out of the rectangle not visited;
  - one traversal for two: the flat blocks drawn as found, the others listed in
    the end of `zi_buf`, free when the rectangle is small (no RAM; a whole room's
    bands still in two passes);
  - the empty lines at a block's top and bottom left out (`zi_btrim`, by zt;
    a floor's slab has 12 of 28);
  - the pictures read with `pop` (44 T a byte for 77), a loop for each width, the
    interrupts off for a picture at a time;
  - the next diagonal with an object known, not looked for at each.
- **Measured** (our emulator, MSX1): a step 52,000 T (14.5 ms), a room 1.17
  million T for 2.6. 390 bytes more of ROM, 19 of RAM.
- **Checked:** 885 pictures at pseudo-random places, 12 rooms of two shapes, MSX1
  and MSX2, against the engine of before: at first 9 differed. A block cut on the
  left was not cut on the right too, in a rectangle narrower than what was left of
  it: a byte written on the next line. A model written apart said which engine was
  right. Fixed, all 885 the same; that case is in `isopix.zt` (a new expect,
  `vram: NAME MD5`), which fails with the mistake put back. Isoroom, isowalk and
  Knossos for the Spectrum: the same bytes as before.
- **Not tried:** a real MSX; a game with music or raster effects beside it.
- **Lesson:** the game's own tests (positions, no crash) passed with the mistake
  in: a compositor needs its picture compared, at many places, narrow ones too.

## 2026-12-29 — The duel's fighters on the MSX1: write only the cells with ink (mynos-3rsx.55)

- **Question** (the owner's): after the isometric rooms, could Knossos's duel go
  to the MSX? Its engine (`zxfig.asm`) is the 128K's: two figures of 112 and 128
  by 96, composed in a buffer and copied to the screen. Tried: the two fighters,
  Alessandro's frames, over their vase, no rules.
- **Diagnosis:** here the VDP is the obstacle, unlike the rooms: the rectangles of
  both figures are some 2,200 bytes, 29 T each at least, more than a frame to write
  alone. But a frame has ink in 242 (Theseus) or 310 (the Minotaur) bytes of the
  1,100: most of the rectangle is the backdrop, there already.
- **Made:** `runtime/figmsx.asm`: a flush takes, for each column of the screen, the
  rows with ink of the changed figures' old and new frames, composes them in a
  column of RAM and writes those cells only, ORed with the backdrop as they go out
  (38 T a byte: the VDP's wait put to use). The frames kept by columns, so that a
  cell's 8 lines follow each other as in the VRAM. `S.turn()`, which on the
  Spectrum mirrors the frames in RAM, chooses the mirrored copy, in the ROM too.
- **Measured** (our emulators; every pose in turn, a new one each time): one figure
  0.8 to 0.9 of a frame on the MSX1, both 1.8 to 1.9, 2.14 at worst; in time 15 ms
  and 32, for the Spectrum 128K's 27 and 61 (without the ULA's contention).
- **Checked:** a model (the vase, each frame ORed at its place) first compared with
  the duel's screen on the Spectrum: no pixel different; then 780 pictures at random
  (frames, places over the edges, turned, one hidden) on the MSX1 and MSX2 with the
  model: none different. No VRAM access too fast. Three of them kept in `figpix.zt`.
  The Spectrum's knossos, dueltrial, figtest, isowalk: the same bytes as next's.
- **Found by a second emulator:** openMSX (no window, its callback for accesses too
  fast) gives the same picture, and told of one access ours did not: `backdrop`'s
  first read 25 T after its address, where the TMS9918 wants 29. Given its time.
  Ours checks the writes; a port's timing is to be tried in both.
- **Not tried:** a real MSX; the music, the texts and the fight's logic beside it;
  its RAM (7 KB, 6 of them the backdrop) beside Knossos's.
- **Lesson:** where writing is what costs, keep the data in the order it is written
  in, and write only what can have changed.

## 2026-12-30 — Knossos's whole duel on the MSX: the vase made in the figures' backdrop (mynos-3rsx.56)

- **Question** (the owner's, after Alessandro's yes to a Knossos for the MSX, the
  duel first): the Duel Trial itself on the MSX1, one source, with rules, texts,
  music. The doubt was the RAM.
- **Diagnosis:** of the fight's 1,575 lines, five procedures in assembly (450
  lines) write the Spectrum's screen: the curtain, the vase's cells, the puff, the
  bands lowered, the frame. The rest compiles as it is.
- **Made:** the five kept for the Spectrum (`when zx:`), the MSX's in
  `duel/vase_msx.zt`. They draw in the RAM's copy of the screen the figures move
  over, a cell's lines together, and mark the cells: the figures' flush sends
  them. So nothing flickers, and a text under a fighter needs no care. Zeta's
  `backdrop tiles` does the same with tiles and texts (figmsx.asm, text.asm).
- **Pace:** a step takes the 128K 27 ms (its figures are slow to draw), the MSX 20:
  the parries' windows, counted in steps, a quarter shorter. One step in three
  waits a frame more on a 60 Hz machine: 26 ms.
- **Measured:** 7.5 KB of RAM (6 the backdrop) of the 13 a 16 KB MSX leaves a
  game; 9 KB of code, 47 of frames, a 128 KB cartridge. A step with music and
  rules 1.22 frames of 60 Hz before the wait.
- **Checked:** the same fight, blow by blow, on both machines; 445 of its steps
  the same to the pixel (81 at first not: pictures taken while a machine was
  drawing; none left with the frames beside them). The game's 19 scenarios on the
  MSX1 and MSX2, their frames converted (`# msx: A B`, `# msx input:`), two with
  keys of their own: a leap and a counter have windows of 14 and 17 frames.
  openMSX: a fight and back to the menu, no VRAM access too fast. The Spectrum's
  Knossos, Duel Trial, Escape Trial, figtest, isowalk: next's bytes.
- **Not tried:** a real MSX, nor how the music and the effects sound; the rest of
  Knossos, whose isometric world wants what the MSX's engine has not (`once`,
  `flip`, `dark`, `top`).
- **Lesson:** when a port draws faster, the rules counted in steps change too:
  compare the time of a step, not only the picture.

## 2026-12-30 — The MSX's duel at the 128K's pace, step by step (mynos-4zav.77)

- **Question** (the owner's): the MSX's fight as close to the Spectrum's as
  possible. One step in three a frame longer gave the 128K's mean (26 ms for 27),
  but the 128K is not even: its slow steps are the ones the player watches.
- **Measured** (two fights, a step's frames by what it drew again): nothing 1.05
  frames of the 128K (21 ms), Theseus 2.6 (52), the Minotaur 3 (60), both 4.3 (85);
  the MSX 17, 32, 33 and 49 ms. The poses, the tells and the parries' windows the
  MSX's a third shorter.
- **Made:** `pace()` (`duel/vase_msx.zt`) gives each step the 128K's time for what
  it drew, from the figures' poses and places, in fifths of a 60 Hz frame (a 50 Hz
  frame six), what a wait passes by taken off the next. The Spectrum's procedures
  on one line, `when zx: proc …` (Zeta, syntax.ml): `fight.zt` differs from next
  by five prefixes and two lines.
- **Measured after:** 21, 51-54, 59-62 and 85-89 ms. The counter's window 350 ms
  (the 128K's 300), the leap's the same. The scenarios on the MSX at 1.2 frames for
  each of the Spectrum's (`# msx: 209 120`), two with their keys of their own.
- **Checked:** the Duel Trial's scenarios on the 128K, MSX1 and MSX2 (20, 21, 20);
  the 128K's Duel Trial and Knossos the same bytes.
- **Lesson:** to keep a game's feel on a quicker machine, match each kind of
  step's time, not the mean.

## 2026-12-30 — The MSX duel's pace against Fuse, contention counted (mynos-3rsx.56)

- **Question:** Alessandro found the duel's first ROM faster than the Spectrum's. Its
  pace had been set by our emulator, which has no memory contention (mynos-frmu).
- **Measured** (a fight without keys, steps 60 to 440): the 128K in Fuse 29.8 ms a
  step; our emulator 28.3, and 29.5 with the ULA's delays in a throwaway copy. The
  first ROM 25.2 at 60 Hz, 21.8 at 50, where it had no wait at all. With `pace()` step
  by step (mynos-4zav.77), in openMSX: 28.7 and 28.5, the slow steps where they were:
  4 % quicker than Fuse, about what the contention adds.
- **How, in Fuse:** `--debugger-command` with a breakpoint on the scene's update that
  prints a counter, `spectrum:frames` and `ula:tstates` and goes on; in Xvnc with a
  socket for its only door, no window. On the MSX time a step from where its counter
  is written, after the wait: at the update's start two steps are mixed.
- **Lesson:** a time to be copied from a machine is measured where that machine is
  whole. And fetch before starting on a branch that others push to: the same fault was
  being mended twice.

## 2026-12-30 — Knossos's isometric world on the MSX, to the Spectrum's pixel (mynos-4zav.77.1)

- **Question** (the owner's): the four options of Knossos's palace the MSX's
  isometric engine lacked (`once`, `flip`, `dark`, `top`), and with them the painted
  blocks (the bull-leaping fresco) and the pictures in a MegaROM's banks.
- **Made:** `once` and `flip` save the 128K's RAM by shifting and mirroring the
  pictures as they are drawn, in place: a cartridge's ROM cannot be flipped and has
  the room, so on the MSX they are the compiler's copies (the same pixels: once's
  shifts are the copies' 2 pixels). The objects' pictures in the MegaROM's banks,
  each whole in one (alloc_bank); zi_robjs (isomsx.asm) and zi_comp (iso.asm) map
  it in page 2 as they draw or compose, from page 1 (gen.ml's pinned routines),
  zi_mapb the MSX's mapper. Figures in two parts composed in RAM (zi_cbuf, a global
  on the MSX: the Spectrum's is after its pictures, in RAM there). Painted blocks:
  zi_blk draws the base, then iso.asm's zi_fpaint paints the face in the buffer, as
  the Spectrum's zi_rect. `dark`: zi_draw colours the room with zi_attr.
- **Checked:** `isopalace.zt` (new): Knossos's palace with its own options, a room
  built by the game with the fresco, a column, a larnax, spikes, Theseus walked the
  four ways, a labrys, a stone, Ariadne; at every tenth step the screen's bitmap
  dumped on both machines and compared (run_zx's and run_rom's DUMP, game.sh's
  `# expect bits: same`): 17 of 17 the same. Knossos, the Escape Trial, the Duel
  Trial, isoroom, isowalk, isopix, figduel, figpix: the same bytes on every machine.
  Zeta's suite: 615 ok.
- **Measured:** a walking step of Theseus 2.63 frames at 60 Hz on the MSX (44 ms),
  4.76 at 50 on the 128K in our emulator (95 ms; more in Fuse): the labyrinth twice
  as quick, to be paced as the duel when the game is.
- **Not yet:** Knossos itself on the MSX: its own assembly (about 80 places that
  read the Spectrum's screen or the engine's memory), `data N` constants, its RAM.

## 2026-12-30 — Knossos's own assembly on the MSX: the Escape Trial on the MSX1 (mynos-4zav.77)

- **Question** (the owner's): Knossos's own assembly for the MSX, the Escape Trial
  first (the labyrinth, without the duel).
- **Diagnosis:** few blocks touch the Spectrum's hardware (16 procedures; the
  isometric engine's memory is the same on both machines), but they lean on its
  screen model: text and tiles drawn into a bitmap of cells, Spectrum attributes
  read and written by the game (zx_cell's pointers into the screen, light's rows of
  attributes). And the code keeps its scratch inside itself (".x: db 0", ten
  procedures, the labyrinth's generator among them) and writes its own operands
  (light, labyrinth): on a cartridge, ROM.
- **Made:** `game … cells` (runtime/msxcell.asm): the Spectrum's cells on screen 2,
  its attributes kept as the Spectrum's (zx_amap the screen's there, every writer
  keeping it), turned into the TMS9918's nearest as written; text, tiles, cls,
  color, border, pictures (uncompressed in a bank, zc_pic); zx_ula_attr, zt_border,
  zt_map under their Spectrum names. gen.ml moves an asm block's written data to RAM
  and rewrites a written operand to read RAM, on the MSX only. knossos/msx.zt: seven
  procedures' MSX versions (draw_scrolls, bones_m, light, glint, draw_plan, pmap,
  bubbles), game.zt's prefixed `when zx:`. The palace's block pictures in a bank, its
  tables in page 1 (a picture's bank mapped while they are read: the crash as
  Theseus was first drawn). The sound effects' repeat, mixing and volumes on the
  MSX (the AY's players are the PSG's); `data N` tables in the home.
- **Checked:** the Escape Trial on the MSX1: the menu, Daedalus at work, the escape
  in the dark room lit about Theseus, the thread, the time, the messages, the palace
  shaking; its scenarios on both machines (rubble the Spectrum's: its labyrinths
  the ticks'). Knossos, the Escape and Duel Trials for the 128K: the same bytes.
  Zeta's suite: 619 ok.
- **Not yet:** the escape's pace on the MSX (the walk about twice the 128K's), FLASH
  (the sword's glint), knossos.zt's two (menu_key, shade_copy), the duel inside the
  game, its RAM together.
- **Lesson:** to port a game written to one machine's memory, give the other the
  same memory where the game reads it (the attributes in RAM), and draw from there.

## 2026-12-30 — The MSX's escape at the Spectrum's pace (mynos-4zav.77)

- **Question** (the owner's, after playing it): "a touch faster" (20 % he guessed),
  the escape timed on the Spectrum: its timings for the MSX.
- **Diagnosis:** two things. The clock and the messages counted 50 frames a second
  (`ticks`): the MSX's 60, 20 % quicker. And the steps: measured with run_zx's bot
  (and HITS, new there) in the escape's rooms, a step that draws Theseus again took
  the 128K 115 ms, one that does not 20, a room 614; the MSX 73, 22 and 583.
- **Made:** Knossos's times in frames written with `hz` (the clock, the air, the
  messages, the Minotaur's calls: the Spectrum's numbers the same). knossos/msx.zt's
  esc_pace() after Play's and Escape's palace.update(): each step the 128K's time
  for what it drew (slot 4's picture or place changed: 121 ms, else 21; 5 % more
  than our emulator for the ULA's delays, Fuse's in the duel), as the duel's pace.
- **Measured after:** 121.3 ms a step that draws him, 26.8 one that does not (the
  MSX's own), a room 683; the clock a second each 61 frames. The 128K's Knossos and
  both trials the same bytes; the Escape Trial's scenarios ok on both machines.
- **Not yet:** the Spectrum's figures from Fuse itself (here our emulator's and the
  duel's 5 %).

## 2026-12-30 — Knossos, the whole game, on the MSX1 (mynos-4zav.77)

- **Question** (the owner's): on with Knossos's own assembly, the whole game.
- **Made:** `knossos.zt` for zx128, msx1 megarom 256 cells. The RAM (13.3 KB of
  10.2): the labyrinth's compositor's buffers in the duel's backdrop (never on the
  screen together), zx_amap kept but not zx_map (no game's assembly reads it on the
  MSX), two read-only tables marked `;@rom`. The home (1.5 KB over): `bank 0`'s
  code in the MegaROM's last bank, its tables in the home. The duel with the cells:
  `backdrop tiles` copies the bitmap into the figures' backdrop, the text drawn
  there meanwhile, their glyphs from the cells' pages (zf_draw); the chamber card's
  shade from the figure's columns (zc_fig_get, zc_orbyte); the menu's keys none on
  the MSX, its lines "CURSOR KEYS AND SPACE, OR A JOYSTICK IN PORT 1" instead (the
  owner's: its cursor keys and joystick read alike, nothing to choose).
- **Bugs found, all of one kind** (the Spectrum's code in RAM, the MSX's in ROM,
  a ROM write between 0x6000 and 0x7FFF the mapper's): txt_lines, home code given
  its caller's table, read it with the home mapped (the title's red stripes: a text
  run off the screen into the VDP's registers); paint_sign painted a sign's face in
  the ROM (the bank under the running code switched: the Chamber with no key);
  THESEUS FALLS's digit (a global label: moved too now); a call into data bank 3.
  run_rom's WATCH (a byte's writer, the last PCs and their bank) found the second.
- **Checked:** the title, Daedalus, the courtyard, the labyrinth on the MSX1;
  Knossos's scenarios 93 of 93 on the 128K, 88 of 88 on the MSX (5 the Spectrum's
  joysticks; 4 with keys and pokes of their own: the labyrinth made 13 % slower
  there, a step's input read as it begins); the 128K's builds the same bytes.
- **Not yet:** the duel inside the game run; a long play in openMSX; FLASH.

## 2026-12-30 — The Spectrum's FLASH on the MSX: the sword's glint (mynos-4zav.77)

- **Question** (the owner's): "make the sword glint" (the bones' close-up, its cell
  FLASH on the Spectrum; the MSX has none).
- **Made:** msxcell.asm's zc_flash: a cell written with FLASH (zc_attrs_show,
  zx_ula_attr) listed (4 at most), its ink and paper swapped every 19 frames at
  60 Hz (16 at 50: the Spectrum's 0.32 s), called by wait frame with the cells,
  dropped once zx_amap's attribute has it no more, forgotten by cls. 11 bytes of RAM.
- **Checked:** the bones' close-up with the sword (run_rom, the scenario's room,
  the sword's poked): the star yellow on black, then black on yellow, every 19
  frames. Knossos's and the Escape Trial's scenarios ok (stone's poke given the
  escape's start on the MSX: a few frames later it fell before it); the other
  games' builds without the cells untouched.


## 2026-12-30 — Knossos playtest: the lament's pulses, the silent channel, the larnax, standing on feet (mynos-4zav.77)

- **Questions** (the owner's playtest, the MSX ROM and then the 128K's): the bones'
  lament, its first note repeated four times on the MSX, three on the Spectrum; a
  channel silent after a close-up until the next room; Theseus's feet hidden behind
  a larnax he stood on (the Spectrum's too); standing on a larnax with his feet
  beside it ("the foot base is smaller than the whole character"); the border red
  on the title after the last life lost on spikes in the escape.
- **Made:**
  - mml.ml: a tone's steps (its 50 Hz frames) resampled for a 60 Hz machine, its
    loop repeated till a whole number of frames (the flute's 18 frames: five, 108
    at 60 Hz): the pulses as long as on the Spectrum.
  - music.asm (not the Spectrum's: its bytes kept): music resume writes the
    channels' periods and volumes at once (rt_mus_out); the room's music volume
    could come before the player took the resume, a held note left silent.
  - msxcell.asm: zc_pic lets the frame's interrupt in between rows (the music
    stopped 5 frames while a close-up's picture was drawn).
  - iso.asm: zi_place raises a figure's depth to the diagonal of the block under
    its feet (zi_floor's cell, the footprint's middle, half as wide): drawn after
    the block it stands on; a block beside him in a jump no longer counts.
  - lib.ml: the iso walker's `stand n`: what it stands on looked for under its
    feet, a square n wide in the middle of its foot (walls still the whole foot);
    off a block's edge it is sidestepped as at a doorway (slide_x_, slide_y_), the
    place it would land tested first (it once sank a unit into a lid, stuck).
    Knossos: `stand 8` (the least its `slide 3` can step off).
  - Knossos: gt() and chamber_in() in assembly, nearness()'s volumes in a call
    fewer (bank 4 of the 128K full: 19 bytes left in the release); the Collapse
    screen sets the border black (its clock's path did, his last life's did not).
  - The duel's hint (the owner's): where the fight's words are, rows 7 and 8,
    till Theseus's next blow lands (hint_off(), the game's: Knossos's through
    txt_lines, its tables moved to data bank 1 with its spaces' (data 3 is the
    128K's isometric pictures' room: a table more there moved one into the
    audio bank); the Duel Trial's text).
  - Tests: run_rom's "music muted" (a channel the music sounds on, the PSG
    silent 25 frames: found the plan's close-up), its "rom write" (earlier today).
- **Checked:** every game on every machine built from the last commit and the work:
  the changed ones' scenarios run (Knossos 180, the Escape Trial 9, the Duel
  Trial 61, isoroom 20, isowalk 6, isopix 2, isopalace 2, tones 3); the lament's flute traced frame by frame (three pulses);
  the larnax: Theseus walked along its west edge (the pictures equal to his drawn
  over everything), 224 runs jumping onto it and off it from every side, none
  inside it, none stuck but into the room's pit (as the release); the escape's
  clock run out: the border black from Collapse on.
- **Checked too:** the hint in the Duel Trial and Knossos, on the 128K and the MSX
  (pictures before, with it, after the blow: gone, the wall clean); isopix's sums
  7, 11, 15, 23 again (objects over blocks drawn after them, the compositor the same).
- **Not yet:** the compiler's push/pop argument pairs (mynos-luds: room in every
  bank); two scrolls in the HUD after one picked up (mynos-hai4).

## 2026-12-31 — Knossos: seals, not scrolls (mynos-4zav.77)

- **Question** (the owner's): did Minoan Crete have scrolls? None found: its writing
  survives on clay tablets (Linear A and B) and seals; papyrus was Egypt's. The
  duel's four lessons become sealstones, which really showed fights, hunts and
  bull-leaping.
- **Done:** `art/scrolls.py` frames the same figures (pixel for pixel, checked) on
  a cushion seal: its rim lit, a groove within, broken where a figure reaches it
  (the owner chose it of three); the floor item a seal seen lying (the owner chose
  it of four; it was the owner's rolled scroll, redrawn at the owner's word); the
  message AN ANCIENT SEAL; the two cheats' names; the manual's "The seals", with
  what the gem-cutters carved, and its quote from a clay tablet.
- **Cost:** no code changed; the message table one byte shorter, so the audio
  bank's songs, effects and players sit one byte lower (the owner's go). Knossos's
  scenarios 191, the Escape Trial's 20, isopalace's 13, both machines.

## 2026-12-30 — DOSBox-X fell at the full screen, then stayed small in it (mynos-7wqy.63)

- **Symptom:** `dosbox-x -fullscreen`, or F12+F in its window: killed, invalid
  memory access at 0x50AC9AFC. In a window it works; Doom, VICE and ScummVM go
  to the full screen well with the same SDL.
- **Diagnosis:** the instruction's low 12 bits, 0x328, looked for in the
  program's disassembly near where the loader puts it: the only one that fits
  a picture is the write of the scaler `Normal1x`. So the output's address was
  wrong. The log says `Screen report: Method 'None' (-1.000 x -1.000
  pixels)`: -1 in a `uint16_t` is 65535, and (65535 - 640) / 2 pixels of 4
  bytes end in 0xAFC, the address of the fault; with 720, the second fault's,
  0xA5C.
- **Cause:** DOSBox-X reads the screen's size from X11, which our build has not:
  it stays -1 x -1, and two places ask whether it is `!= 0`, not `> 0`. SDL's
  own size, read before, was overwritten.
- **Fix:** `> 0` in both. Then the picture was right but small, in the middle
  of the screen: DOSBox-X leaves enlarging to OpenGL. Its surface output now
  enlarges it, in its proportions, only the lines that changed, at the full
  screen and in a window made larger by hand (`ports/pkgsrc/local/`).
- **Checked:** the published program beside the new one, in MyNOX (the first
  falls, the second not); F12+F back and forth, text and 320x200, a full
  screen resolution larger than the screen, MyNOS's desktop.
- **Lesson:** an address says more than where: its low bits, which paging and
  loading do not move, can be checked against a guess with a pencil.

## 2026-12-30 — Emacs for the i386 did not start on a clean machine (mynos-7wqy.67)

- **Symptom:** `emacs30`, built inside MyNOX i386, installed by pkg on a clean
  disk: `Error loading shared library libgmp.so.10`. Where it was built it ran.
- **Cause:** GMP was in the build machine, for SWI-Prolog; Emacs's configure takes
  it if it is there, and pkgsrc's package does not say so. The x86-64's, built
  before GMP came, uses Emacs's own small one.
- **Fix:** `--without-libgmp` in `mk.conf.native`, for both Emacs: the same package
  whatever is installed. The libraries that the twelve packages ask for were
  compared with those they declare: no other case.
- **Beside it:** a compiler killed for want of memory (AArch64, emulated: 1 GB at
  most, eight at once) left half an object file, and make took it for good at
  every new try. All of Perl's objects were built again.
- **Lesson:** where packages are built one after the other in one machine, each finds what
  the others left. Only a clean disk tells.

## 2026-12-31 — sshd: a session's last input was the next session's (mynos-2sfy)

- **Symptom:** in MyNOX on the i386, `git push` over ssh to its own sshd failed in
  about 4 % of the turns: the remote `git-receive-pack` found its input ended before
  anything was sent (`fatal: the remote end hung up unexpectedly`). Pushes one after
  the other never failed, only a clone and then a push.
- **Suspected:** the ssh client's read of its input, the pipes around a fork.
- **Cause:** neither. sshd gives each session a console and uses it again for a later
  one. A session's command ended, its console was emptied and free; but the client,
  who did not know yet, still sent its end of input (a clone's git does, at the
  end), and `input_eof` marked the console, the next session's by then. Counted with
  a line in sshd's log: 42 late ends, 42 sessions born with their input ended. In 16
  more the late thing was data: 181 bytes of the push before, given to a clone.
- **Worse than git:** what one client sent late was input to whoever logged in next,
  whoever that was, a shell too. Seen between sessions of one user; between two
  users it is the same code, not tried.
- **Fix:** once its program has ended, a session does not touch its console any more
  (`live`, sshd.ml, under the console's lock): what comes late is dropped.
- **Checked:** the git loop, six MyNOX at once: 48 bad in 700 turns before, 0 in 1000
  after. And without chance: `yes | ssh HOST true`, then `ssh HOST cat < /dev/null`:
  2 MB of the first in the second, 8 times of 8, before; nothing after. That one is
  in the suite, in MyNOX's section (`mynox-late-end`). nettools 1.25, not published.
- **Lesson:** what is used again must be let go by everyone who held it, not only
  emptied. And a fault in 4 % of the turns had a way to be made certain: ask what
  would make the unlucky moment last.

## 2027-01-01 — AArch64's Emacs wanted a library it did not declare, and GMP's C++ half one that MyNOS has not (mynos-7wqy.67)

- **Symptom:** `emacs30` (with X), built inside MyNOX AArch64, installed by pkg on a
  clean disk: it did not start, for want of `libXfixes`. And `libgmpxx`, of the GMP
  cross-built with pkgsrc, asks for `libstdc++.so.6`.
- **Cause:** the first is the i386's of two days before (GMP, mynos-7wqy.67) again:
  libXfixes had been put in the build machine beforehand, and Emacs's configure takes
  it if it is there. The second: MyNOS has no shared libstdc++, and the cross
  compiler links a C++ library to it all the same.
- **Fix:** Emacs built again in the machine without libXfixes: it asks for the same
  libraries as the i386's, and has the same files. GMP built inside MyNOX, as the
  i386's: a C++ program that uses it runs, exceptions too.
- **Not fixed:** the cross compiler. With libstdc++ put inside the library it links, but
  the programs that use it crash as they start, and the cause is not known. The C++
  libraries of ncurses, db4, flac and tiff, published for the three processors, have
  the same defect; no published package uses them (mynos-7wqy.68).
- **Lesson:** in the build machine only what the package declares. And `NEEDED`, compared
  with another processor's archive of the same package, tells it before the clean disk does.
