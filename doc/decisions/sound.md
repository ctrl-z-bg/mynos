# Decision: sound

- **Issue:** mynos-7jn
- **Date:** 2026-11-22
- **Status:** accepted (2026-11-22: "level 2", sampled sound, chosen over
  the PC speaker alone); implemented the same day.

## What it is for

Sound in MyNOS the way the rest is done: a driver that is an ordinary
process, a server that programs talk to over typed IPC, and as little in
the kernel as possible. WAV files and tones from the command line
(`play`); streams that any program can open (module `Sound`), mixed.

## Choices

### 1. The card: a Sound Blaster 16

QEMU emulates several cards (PC speaker, SB16, AdLib, AC97, ES1370, HDA);
v86, which runs MyNOS in the browser, emulates the PC speaker and the
SB16. The SB16 is the one both have, and the simplest that plays samples:
ports at `0x220`, IRQ 5, ISA DMA. The PC speaker plays only square waves;
AC97 and HDA are PCI bus masters, with buffer descriptor lists, for no
gain here.

### 2. The kernel's part: a DMA area

ISA DMA reads RAM by itself, below 16 MB, without crossing 64 KB: a
driver needs memory whose physical address it knows. MyNOS's drivers
could map device memory (`mapPhysical`, call 28) but not RAM. The
smallest addition: at boot the kernel keeps 64 KB on a 64 KB boundary
below 16 MB, and call 29 (`dmaArea`) maps it for a driver, or gives its
physical address.

Where: the bootloaders load the modules right after the kernel, and the
RAM disk (26 MB) covers 4 to 31 MB; GRUB puts the small modules between
1 and 2 MB. The kernel keeps the first 4 MB but uses, between its page
directory (1 MB) and its image (2 MB), nothing: the area is chosen at
boot in that gap, avoiding the modules and the bootloader's structures,
else above 4 MB in pages still free. Fixed addresses were measured and
rejected: they differ between QEMU's own multiboot loader and GRUB.

The pages are counted as shared pages are: the area keeps one reference,
each mapping one more, which the process's end drops. No change to the
memory manager.

### 3. The driver and the server: one process, soundd

`soundd` (C, `services/sound/`, a `driver`) programs the 8237 (channel 5,
16-bit, auto-init) and the card (22050 Hz, 16-bit stereo, auto-init),
gets IRQ 5 as `netd` gets IRQ 9, and fills the half of the buffer that
has just played (two halves of 4 KB: 46 ms) with the mix. Driver and
mixer in one process: the mix must be ready at the interrupt, and an IPC
hop there would add latency for nothing. After half a second of silence
the card pauses (DSP 0xD5), and resumes (0xD6) with the next sound, which
goes into the half to be played next.

### 4. The protocol: sound/1

`info`, `open` a stream, `write` samples (the request waits while the
stream holds more than a second: the card sets the pace, as `displayd`'s
`next_event` waits), `close` (waits until played), `stop`, `tone`,
`volume`. One format, the card's: programs convert (module `Sound` reads
WAV, PCM 8/16-bit, mono/stereo, any rate, by linear interpolation, a
second at a time). Samples travel in the request, copied: 88 KB a second
is little; a shared buffer, as for the windows' pixels, can come later.

### 5. The host's side

`run-qemu.sh` adds the card with `SOUND=BACKEND` (or `SOUND=wav:FILE`,
which records it: the tests check the recording's frequencies);
`run-demo.sh` and the release's `run-mynos.sh` choose the host's backend
that the installed QEMU has (PipeWire, PulseAudio, ALSA, Core Audio), and
run silent if none. On the web, the page wakes the browser's audio at the
first click or key (browsers keep it suspended until then).

### 6. A Raspberry Pi 4 or 400: HDMI (btq.12, 2026-11-28)

The Pi 400 has no analogue output: its sound is HDMI's. `soundd` keeps
its mixer and protocol, and on a Pi 4 sends the mix to the HDMI
transmitter that the firmware has set up for the picture
(`services/sound/hdmi.c`, written from the registers' descriptions in
Linux's vc4 driver and Circle's HDMI sound device):

- The MAI FIFO takes IEC 958 subframes (24-bit sample, channel status,
  parity, a block's start); a DMA channel (7, a "lite" one the
  firmware's device tree leaves to the ARM) fills it, paced by the MAI's
  DREQ, from two buffers whose control blocks point at each other. No
  interrupt: a thread looks every 10 ms which buffer the DMA plays and
  fills the other (43.5 ms each, ten IEC 958 blocks).
- 44100 Hz out (HDMI's sinks take 32, 44.1 or 48 kHz): the mixer's own
  rate since media.md's choice 5 (until then 22050, each frame doubled
  with a midpoint before it).
- The sink rebuilds the audio clock from the TMDS clock: N (6272) and
  CTS = pixel clock × N / (128 × 44100). The firmware chose the mode and
  does not say its pixel clock: it is the frame's size (the HDMI block's
  timing registers) times its rate, measured with the HD block's frame
  counter against the ARM's counter and rounded to a usual rate (60,
  59.94...) when within 0.05 %.
- Only with a screen: the firmware must have its EDID (QEMU's raspi4b
  answers that tag without one, and an access to its HDMI's registers
  never ends), and the HDMI must be in HDMI mode, not DVI (its packet
  RAM on). Otherwise `soundd` says so and ends; elsewhere (not a Pi 4)
  `mapPhysical` refuses the addresses and it tries its Sound Blaster.

### A virtio sound card (media.md's A5)

On QEMU's AArch64 `virt` and, with `VIRTIO=1`, the x86-64, the card is
`virtio-sound-pci` (`vsnd.c`): soundd tries it first, then HDMI, then
the Sound Blaster. The same mix at 44100 Hz, in periods of 1024 frames,
four offered to the card at a time; a stream's position counts from the
oldest of them.

## Not now

The Game Boy's sound in camlboy (CAMLBOY does not emulate it); a shared
buffer instead of copied samples. The Pi 4's analogue jack (PWM); 48 kHz.

A Pi 3's and a Zero 2 W's HDMI (mynos-b66o.8, 2026-12-11) is not driven
by soundd's registers (hdmi.c is the BCM2711's) but by the VideoCore's
firmware, as Linux's snd-bcm2835: its audio service, AUDS, through
vchiqd (VCHIQ, the firmware's messaging, which also gives the H.264
decoder), offered to soundd as `vcaudio/1`; soundd (vcout.c) mixes
blocks of 40 ms by the clock, three ahead, and sends them there; the
firmware plays them on the HDMI (CONTROL: destination HDMI; CONFIG:
44100 Hz, stereo, 16 bits; the samples in messages of 4000 bytes, AUDS
version 2). Heard on a Zero 2 W's screen.

### 7. 44100 Hz, a stream's rate, its position (media.md, 2026-12-02)

For music and for media (`media.md`, choice 5): the card plays 44100 Hz
(the SB16's DSP 4.xx, and HDMI without doubling), in halves of 8 KB (46
ms, as before). A stream has its own rate: `open` keeps 22050 Hz, what
every program sent until then, and `open_at` takes 8000 to 96000; the
mix resamples each stream to the card's by linear interpolation (a
stream above 44100 Hz loses what the card cannot play, without a
filter). A stream has its own volume (`stream_volume`), and `position`
says how many of its frames the card has played: those mixed before the
half it plays now, and of that half's as many as the time since it
began, so within a few milliseconds. A player's pictures follow it.

A stream's samples can also come through a ring shared with its program
(`open_shared`, `mynos_sound.h`): a shared message of a 64-byte header
(the program's count of frames written, soundd's of frames taken, each
read with acquire and written with release) and the frames. The mix
reads the ring where soundd's own queue would be; `wait` answers once the
ring holds no more than asked. No request and no copy per write: what
mediad (media.md) and SDL's audio need.

A stream can be paused (`pause`, 2026-12-02, for mediad): it is not
mixed and its position stays, so what its ring holds is heard when it
plays again, not after the pause. mediad also opens a stream paused and
lets it play once its ring holds a quarter of a second.

### 8. Recording (mynos-o7p, 2026-12-07)

- **The card:** the virtio one's input stream (`vsnd.c`: its receive
  queue), at 44100 Hz, 16-bit, stereo. QEMU has it on every architecture,
  so no driver for another card (the issue's first idea: ES1370, AC97).
  The Sound Blaster's input is left out: it shares the card's DMA
  channels with what plays. A Raspberry Pi has no microphone input: a
  USB one, mynos-7xhb.
- **The protocol:** three requests more in `sound/1`. `input` says what
  the card records at (0 channels: nothing to record with) and which
  process records now (0: none). `record` opens the recording, at a rate
  of its own, resampled as the mix does; `read` waits for that many
  frames and gives them. `stop` (or `close`) ends it.
- **Copied samples,** in `read`'s reply: 176 KB a second. No ring shared
  with the program as `open_shared`'s, until a measure asks for one.
- **A slow program:** soundd holds its last two seconds; older ones go,
  and `read` says how many frames were lost before those it gives.
- **Who may record:** one program at a time (another is refused, told
  which one records), so that "who hears me" has one answer, which
  `input` gives to anyone who asks: the desktop's sign. Every program of
  the machine may ask, as it may read the disk: permission per site is
  the browser's (mynos-3a9g.116.1).
- **The microphone is on only meanwhile:** the card's input starts with
  the recording and stops with it, or with its program's end (seen within
  a second). The first period after a start is thrown away: it may hold
  what the card had heard before.
- **The host's side:** `MIC` gives the card an input stream, the host's
  own microphone (and chooses the virtio card on the x86-64). QEMU opens
  the host's stream with the card, whatever the guest does: inactive
  until the guest records with PipeWire, but live from the start with
  ALSA (seen with the check's server). So `run-demo.sh` gives it by
  itself (the owner, 2026-12-07) on PipeWire only; elsewhere, and in
  `run-qemu.sh`, only when asked.
- **The command:** `record FILE.wav [SECONDS]`; the file's header is kept
  right as it goes, so one interrupted still plays.

### 9. A low-latency duplex stream, for recording against what plays (mynos-nxp9, 2026-12-25)

**Status:** built on the virtio card (2026-12-25; the owner: recording in
Euterpe, "any ASIO card"). What ASIO and JACK give a DAW, in sound/1's way:

- **One stream, both ways, on the card's clock.** `duplex` opens it: the
  card's rate as it is (no resampling), stereo in and out, a **period**
  the program asks for (64 to 1024 frames; the card may round it), and a
  **ring** shared with the program (one shared message, as `open_shared`'s):
  a 64-byte header, then 16 input periods and 16 output periods, float32
  interleaved. The header's counters, each written by one side with
  release and read with acquire: periods recorded (soundd's), periods
  answered (the program's), periods the card wanted and found unanswered
  (xruns), and the **round trip** in frames.
- **A wake each period.** When the card hands soundd an input period k,
  soundd writes it to the ring and sends the program a word on the
  stream's channel; the program reads period k, writes output period
  k + L (L periods ahead, 2 by default), counts it answered. When the card
  wants output period j, soundd takes it from the ring if it was
  answered, else plays silence and counts an xrun. No request and no copy
  between the program and soundd per period: a word and a ring.
- **Exclusive, as recording is:** one duplex stream at a time, and no
  `record` meanwhile (one answer to "who hears me"). The other streams
  are still mixed into what it plays (a notification is heard), after it.
- **The round trip:** L periods, the card's queued periods out and in,
  plus what the card says of itself (virtio: nothing; USB: its descriptors'
  delays); then measured with a loopback (mynos-nxp9.2) and corrected. A
  DAW places a take that many frames earlier.
- **The card's period changed for it:** virtio's set again (SET_PARAMS) to
  the stream's period on `duplex`, and back to 1024 frames when it ends.
- **Real time:** soundd's card thread and the program's audio thread must
  wake within a period; what MyNOS's scheduler gives, and whether a
  priority is needed, is what the measures will say (no promise before).
- **The word never waits:** a MyNOS send waits for its receiver unless
  told not to; soundd's word goes with MYNOS_IPC_NONBLOCK (a program that
  stopped reading had the card's thread, and soundd's lock, waiting for
  it: a deadlock, seen at its first test).
- **The lead found, not guessed:** a card may take output further ahead
  of its input than its periods say (QEMU's buffers it). When an input
  period comes, soundd knows the next output period it will need: the
  lead is raised to reach it at once (and by an xrun, as a last resort),
  the round trip with it; it settles in the first few periods.
- **Measured** (tests/sound/duptest, a loopback; QEMU x86-64 under KVM on
  a PC, the virtio card both ways, `SOUND=none,timer-period=1000 MIC=1`;
  6 s each): 1024 frames, round trip 92.9 ms; 256 frames, 17.4 ms; 128
  frames, 11.6 ms; 64 frames, 7.3 ms; wakes at the period's pace (the
  worst 4 to 7 ms late below 256 frames), 1 to 5 xruns at the start
  only. QEMU's own audio timer (5 ms by default) is the floor below
  256 frames without timer-period. A real interface's numbers (the Pi
  500, a USB one) are to come.
- **USB interfaces** (mynos-nxp9.4): a device that records and plays is
  uaudiod's source and sink, both saying the same `device` in their
  rings' headers, at the same rate: with no card that does both, `duplex`
  pairs them. The device's own clock paces both, as the card's does:
  - the sink kept two periods and its driver's share (uaudiod's packets
    ahead of usbd, and its turn) ahead, a period added when it falls below,
    the program's if answered, else silence: pulled, never pushed (pushed,
    each silence added stayed as latency, until the program ran a whole
    ring ahead and played slots 16 periods old);
  - the sink's frames at the device's rate, from the frame it says on
    (`rate_from`: the ones before still at soundd's mix rate), so nothing
    is resampled; uaudiod keeps 8 packets ahead instead of 32, waking
    every millisecond (4 starved it: empty packets, the output slower than
    the input);
  - the periods counted from the first input period (the microphone takes
    a while to start: the output counted from the request was more than
    the ring ahead of it), silence in the sink until then;
  - an input period handed on only while its answer lands on a slot after
    the ones not played yet: a burst waits in the source's ring (QEMU's
    usb-redir hands the microphone's packets over 32 at a time);
  - the client skips no slot: a lead that rose leaves periods nobody
    writes, made silent by the client libraries (else 16 periods old).
  The round trip adds what soundd cannot see, by the queues' sizes (the
  sink's, uaudiod's, usbd's, the microphone driver's turn): an estimate,
  to be measured by a loopback on the device. usbd's output queue is 12
  ms instead of 24 meanwhile (uaudiod asks it in the ring's `ahead_ms`;
  4 and 8 ran dry: usb.md's 4).
- **Measured over USB** (QEMU x86-64, `tests/usb/fakedev.py` on qemu-xhci:
  its microphone counts samples, its speaker checks the count and how long
  each took to come back; duptest's loopback, 8 s each): at 256 and 128
  frames every sample back in order, none lost; at 64 frames 13 to 40
  periods lost (the test program, in QEMU, up to 10 periods behind after
  the 32-packet bursts). The device saw its samples back after 132, 126
  and 120 ms (256, 128, 64 frames), flat; the estimate said 77, 64 and
  61 ms: about 55 ms more, in queues not counted (QEMU's usb-redir
  buffers isochronous streams; on a real controller, to be seen). With
  usbd's queue at 12 ms: 125, 111 and 101 ms seen (estimate 65, 60, 54),
  still in order at 256 and 128 frames. A real interface measured by a
  cable loop is what is left (mynos-nxp9.2).
- **Where:** first the virtio card in QEMU (both ways on one clock); then a
  PC's HD Audio (mynos-gx3x.13) and USB audio interfaces both ways
  (above). HDMI out with a USB microphone are two clocks: refused for
  `duplex` until a drift follower is worth it.
  Euterpe records there all the same (mynos-dchy.45): the microphone's
  `record` against its ordinary playing, the take placed where the
  playing is heard when the first input comes; no metronome or
  monitoring then.

### 10. Choosing the devices: `devices` and `prefer` (mynos-dchy.46, 2026-12-28)

**Status:** built (the owner, 2026-12-28: "Euterpe should choose between
available devices for rec/playback, from an options entry").

- **Names, not numbers.** Each device is named: the card by soundd (its
  kind: "HDMI", "Virtio sound card", "HD Audio", "Sound Blaster 16"), a
  USB one by its driver, who writes the product's name in its ring's
  header (`name`, 20 bytes: uaudiod's, from usbd's device list). A USB
  device plugged again gets new numbers and the same name: a choice
  outlives the plug.
- **`devices`** (safe: `/svc/sound/devices`) lists them, the card first,
  then each USB device once (its microphone and speaker together), each
  with what it does: 1 plays, 2 records, 4 the output now, 8 the input
  now; then the input and the output preferred.
- **`prefer (input, output)`**, by those names; `""` is the rule before
  this: the last one plugged in. A preferred device that is not there
  counts as `""` until it comes back. The output is followed at once
  (`sink_choose`), the input from the next recording or duplex stream; a
  duplex stream on the card only if the card is not passed over for
  another input, over a USB interface only through the preferred one.
- **For the whole machine, not a program:** soundd has one mix and one
  recording at a time, so one output and one input; a program that
  prefers changes them for all (Euterpe says so). Separate outputs per
  program would be a mix per output: not now.
- **Nothing kept by soundd:** a program that wants its choice keeps it
  and says it again (Euterpe: `~/.euterpe/devices`, at its start). A
  settings panel for the whole system can come later on the same two
  requests.
