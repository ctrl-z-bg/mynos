# camlboy

A Game Boy, in a window: CAMLBOY, the emulator written in OCaml by
linoscope (MIT licence), with a window of MyNOS's.

```
mynos:/home/user$ pkg install camlboy
mynos:/home/user$ camlboy tobutobugirl         the game that comes with it
mynos:/home/user$ camlboy /home/user/roms/gb/game.gb
```

Arrows: the cross; X: A; Z: B; Enter: Start; Space: Select; P pauses;
M turns the sound off and on; Escape quits.
`camlboy --record FILE GAME` writes the buttons held, each time they
change, as `# input:` lines (`FRAME:BUTTON+BUTTON`), on quitting: the MSX's
and the Spectrum's `--record` notation.

**The menu bar and the picture.** Game Boy: pause, the sound, the link
cable, quit.
Media: Open cartridge... (from `/home/user/roms/gb`: CamlBoy starts again
on it), Reset.
Video: the picture's look, **Crisp**, **LCD** (a faint grid between the
pixels, as the Game Boy's own screen) or Television (scanlines, glowing or not; or a
tube's, strong, classic or soft); its size, 2, 3
or 4 times (from the next start); Adjust... (F4), the looks' numbers in
the status line (Up and Down a setting, Left and Right its value).
Kept in `/home/user/.camlboy.video`; `camlboy --lcd GAME` starts with the
LCD's look. Enlarged by the display (displayd's layers): this version
needs MyNOS 2.0.1+1020 or later.

**Sound.** The Game Boy's four channels (two squares, the wave, the
noise) are emulated by MyNOS's `apu.ml` and played through the sound
service, when there is a sound card (`run-demo.sh` gives one). Below 50
frames a second for a few seconds the sound would stutter, so it turns
itself off (the status line says "no sound (slow)").

It needs a fast machine: the Game Boy's 60 frames a second, it reaches
under QEMU with KVM (`run-demo.sh` uses it when it can) or on a PC;
QEMU without KVM gives about a third. A button is down exactly while its
key is held, several at once: Right held and X, and the jump goes on
running.

**The link cable.** Two Game Boys linked, as with Nintendo's cable, for
the games played by two (a trade, a match): two camlboys, on one MyNOS
or on two machines, over the network. On one, Game Boy menu, **Link
cable: wait for a partner** (the status line shows its address and the
port, 7174); on the other, **Link cable: connect to...**, and its
address (`10.0.0.5`, or `10.0.0.5:7174`). From the command line:
`camlboy --link-listen 7174 GAME` and `camlboy --link-connect HOST[:PORT]
GAME`. **Link cable: unplug** takes it away. Each Game Boy runs its own
cartridge, as on the real ones (both need the game). Between two
machines the port must be reachable (a router forwards it to the one
that waits; QEMU's `hostfwd`, as `tools/gblink-test.sh` does). Without a
partner, a game that looks for one finds none, as with no cable.

**The game that comes with it** (in `/usr/local/pkg/camlboy/games`):
`tobutobugirl`, Tobu Tobu Girl (Tangram Games, 2017; its code MIT, its
art and music CC BY 4.0), an arcade platformer.

**Other games and ROMs.** No boot ROM is needed (the machine starts
where Nintendo's would leave it). Cartridges (`.gb`) of your own: copy
them to `/home/user/roms/gb/` (not into `/usr/local/pkg/camlboy`, which `pkg`
empties when it updates the package) and give the path. The cartridges
it knows: no mapper, MBC1, MBC2, MBC3 (without its clock); not MBC5, nor
the Game Boy Color's. Many free homebrew games are on
https://hh.gbdev.io.

**A service.** Each camlboy registers `camlboy<pid>` and serves emu/1, as
`zxspectrum` does: the CPU's registers, memory (cpu, rom, vram, ram), a
screenshot; pause, steps, frames, breakpoints on the PC; buttons pressed
(`A B START SELECT UP DOWN LEFT RIGHT`). Not here yet: a disassembler,
watchpoints, saved states; a Game Boy has no text screen. `camlboy
--headless ROM.gb`: the machine and its service without a window.
