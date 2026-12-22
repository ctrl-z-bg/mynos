# CAMLBOY in MyNOS

CAMLBOY, a Game Boy emulator in OCaml by linoscope (MIT licence,
`LICENSE`), from https://github.com/linoscope/CAMLBOY (commit 11ae10a):
its library, `lib/`, flattened into `src/`, unchanged, and a module
`Bigstringaf` of six lines in place of that library (only `create`,
`unsafe_get`, `unsafe_set` are used). Its front ends (SDL, the web) are
not here: MyNOS's is `packages/camlboy/camlboy_main.ml`.

Speed, measured with CAMLBOY's own benchmark (the first 300 frames of
Tobu Tobu Girl, no drawing): 360 frames a second as bytecode on the host;
inside MyNOS, 357 under QEMU with KVM, 18 under QEMU without it (the
Game Boy needs 60).

## Sound: `src/apu.ml`, MyNOS's (2026-11-22)

CAMLBOY has no sound ("TODO: Fill sound related IO registers"). MyNOS
adds `apu.ml`/`apu.mli`, its own code (MIT, as CAMLBOY): the DMG's two
square channels (one with the sweep), the wave channel, the noise
channel, the frame sequencer at 512 Hz, NR50-NR52, advanced by whole
samples at 22050 Hz, with the Game Boy's output capacitor (a high-pass
filter). Three small changes to CAMLBOY's files make room for it:
`bus.ml`/`bus.mli` route 0xFF10-0xFF3F to it, `camlboy.ml` creates it
and runs it with the CPU's cycles, `camlboy_intf.ml` adds
`audio_samples` and `set_audio`. Off by default: then it costs nothing.

Its cost, measured as above on the host: 329 frames a second without
it, 273 with it.

## emu/1: MyNOS's (2026-11-27)

`camlboy` serves emu/1 (`camlboy<pid>`, doc/decisions/retro-emulators.md):
`packages/camlboy/camlboy_main.ml` with `packages/retro`'s service. Four
small changes to CAMLBOY's files make room for it: `cpu.ml`/`cpu.mli`
give the PC, SP, HALT and IME; `camlboy.ml` keeps the bus and the
registers in its record; `camlboy_intf.ml` adds `registers`, `pc`,
`peek`, `poke`.

## The serial port and the link cable: MyNOS's (2026-12-22, mynos-wsnk)

CAMLBOY's `serial_port.ml` kept SB and SC and nothing else: a transfer
never ended, its interrupt never came. MyNOS's `serial_port.ml`/`.mli`
do the DMG's transfer: SC 0x81 (the internal clock) takes eight bits at
8192 Hz (1024 machine cycles), then SB holds the byte that came in
(0xFF with no cable), SC's bit 7 clears and the serial interrupt is
requested; SC 0x80 (the external clock) waits for the other Game Boy's
clock, answered whenever it comes ([receive], called by the cable's
thread: the shift register runs on the cable's clock whatever the CPU
does). A cable is a [link]: [exchange] (our clock: our byte out, theirs
back) and [set_receiver]. Small changes elsewhere: `camlboy.ml` creates
the interrupt controller before the port, passes it, keeps the port in
its record and runs it with the CPU's cycles; `camlboy_intf.ml` adds
`set_link`. The cable itself is MyNOS's `packages/camlboy/gblink.ml`
(over TCP, through netd).
