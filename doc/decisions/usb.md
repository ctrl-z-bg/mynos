# USB devices: usbd as a service, a process for each kind of device

mynos-e35k.1 (the split), mynos-7xhb (USB audio). Status, 2026-12-08:
the devices' list works in QEMU; claims, control requests, streams, uaudiod
and soundd's sources are written and start, but have not driven a
microphone yet. Playing is not written.

## The question

usbd drives the xHCI controller, the hubs, keyboards and mice, in one
process with the `io` privilege. Any other device is logged and left
alone. The owner wants USB audio first, then game controllers, MIDI,
storage. Each of them inside usbd would make the privileged process grow,
and a fault in any would take the keyboard away.

## Choices

### 1. usbd keeps the controller; a class driver is an ordinary process

Only usbd touches the registers and the DMA memory, so only usbd needs
`io`. A class driver asks it for transfers by messages (`usb/1`). It is
started by init.rc with `start`, not `driver`.

Hubs stay in usbd: they are how devices are found. Keyboards and mice
(the boot protocol's) stay too, for now: they are needed early, they
work, and nobody else should be able to read what is typed.

### 2. The protocol, `usb/1`

- `devices`: each device's number, place ("1.2.1"), vendor and product,
  speed, names, and its interfaces with who holds each. A number is never
  used again: a device unplugged and plugged in again has another.
- `changed`: waits until the list differs from the one the caller has
  seen (a counter), then answers: no polling.
- `configuration`: the configuration's descriptors, as the device gave
  them. The class driver reads its own class's parts.
- `claim`, `release`: an interface, for the calling process. Released
  when that process ends.
- `control`: a request on endpoint 0.
- `setting`: an interface's alternate setting, its endpoints configured.
- `stream`: an isochronous endpoint's data through a ring shared with the
  class driver (choice 4).
- `bulk`: one transfer on a bulk endpoint, up to 64 KB, with a time
  limit; a stall is the error "stalled", the endpoint already cleared on
  both sides. `clear`: an endpoint made new on both sides (after a
  class's reset). For storage (choice 6).
- `reports`: a claimed interface's interrupt IN endpoint read from then
  on, each report into a ring shared with the driver (its length, a byte,
  then its bytes), as a stream's: one transfer always queued, so no
  request waits for a key or a button. For game controllers (choice 7).

### 3. Who may claim what

- An interface usbd uses itself (a hub, a boot keyboard or mouse) cannot
  be claimed by anyone.
- Only init's children may claim, the rule the registry has for provided
  names (service-providers.md). Otherwise any program could take the
  microphone from under soundd, whose `input` must remain the one answer
  to "who hears me" (sound.md, 8).
- `control` is limited to the claimed interface and its endpoints, and to
  reading standard descriptors. A request to the whole device
  (SET_CONFIGURATION, SET_ADDRESS) is usbd's only.

A package's service is init's child too, so it passes today: packages that
bring class drivers (mynos-e35k.11) will need a finer rule here.

### 4. Streams: a shared ring, not a message a packet

A full-speed device sends a packet every millisecond. usbd copies each
packet into (or out of) a ring shared with the class driver, as soundd's
`open_shared` does, with the same two counters. The controller never
writes to the class driver's memory: usbd's DMA buffers are its own.

usbd looks at its events every 5 ms, so it keeps 32 packets queued on an
isochronous endpoint: it may be 30 ms late before one is lost. Packets
lost or failed are counted in the ring's header, and a recording's are
replaced with silence, so that time does not slip.

### 5. USB audio is its own process, `uaudiod`; soundd still mixes

uaudiod reads the audio class's descriptors, chooses a setting (16 bits
before 24; the rate nearest the mix's, not below it), sets the rate, and
offers soundd an input or an output. Programs keep using `sound/1` and do
not know where the sound comes from.

- **An input** is a ring at the device's own rate and channels. soundd
  resamples it, as it does a virtio card's, and doubles a mono one.
- **The microphone is on only while someone records**: soundd tells
  uaudiod to start and stop, and stopped means alternate setting 0, where
  the device sends nothing.
- **Which one:** a USB device, when there is one, before the machine's
  own; the last plugged in first. Unplugged while recording: the reader
  gets an error, not silence. Unplugged while playing: the sound goes on
  from the machine's own output. A choice in the desktop can come later.
- soundd has to stay when the machine has no sound card of its own (a Pi
  without a screen that takes sound), since a USB one may come.

Audio class 1 first (the K38 below, most headsets), class 2 after.

### 6. Drives are their own process, `umsd`, in the base system

Sticks, card readers and disks (mass storage, Bulk-Only Transport, SCSI
commands): `umsd` claims each storage interface, asks how many units it
has (a card reader: one a slot), waits until each is ready or says it
has no medium, and serves each medium as a block service, `usb0`,
`usb1`... in the order found: the protocol of `ata0`, `vblk0` and
`sd0`. Units of one drive take turns; a failed command's reason is
asked (REQUEST SENSE) and the command tried once more; a transfer gone
wrong gets the specification's reset recovery.

`/disk` on a drive: fatfs tries `usb0` after the others, and waits 30 s
instead of 10 when there is USB (a reader's slots take seconds). A Pi
started from USB (its bootloader's `/chosen/bootloader/boot-mode`, 4 or
5; `mynos_piDevices` bit 8) gets `/disk` from the drive even with a
card in its slot: sdhcid serves the card as `sd1` then (the owner's
choice, mynos-sf5h). Several drives at once, each as a folder of its
own, and drives plugged in later, with a safe way to remove them:
mynos-e35k.12. Sectors of 512 bytes only, for now.

A drive that goes for a moment (a reset: a Pi 400's 5 V dips when a hub
is plugged in elsewhere, and its reader drops off its USB 3 port) comes
back: usbd handles its own ports' changes (a device gone with its
connection, a USB 3 link left inactive warm reset, a new connection
attached), umsd knows the same drive (maker, product, name, size) and
serves it under its old name, and a read or write that failed meanwhile
waits up to 15 s for it and is tried again (mynos-e35k.15).

### 7. Game controllers: `hidpadd`, and the service `gamepad`

Any HID interface whose report descriptor has a Joystick or a Game Pad
application collection: hidpadd reads where its axes (X, Y, Z, Rx, Ry,
Rz, sliders), its hat switch (the D-pad) and its buttons are, and offers
`gamepad/1`: `pads` (the controllers plugged in), `state` (buttons as
bits, the D-pad 0-7 or -1, axes from -32767 to 32767), `changed` (the
state once it moves, for a program that waits). `hidpadd watch` prints
the first controller's state at each change. The MSX and Spectrum
emulators read the first controller each frame (Gamepad, in MyNOS's
library): the MSX's joystick 1, the Spectrum's Kempston joystick and the
cursor keys that Zeta's games read. Xbox controllers speak their own
protocol (mynos-e35k.7); a browser's Gamepad API comes later (e35k.9).

## Order of work, and how each step is tested

1. `usb/1` without streams, and `usb`, a command that lists the devices.
   QEMU: keyboard and mouse as before (the suite's USB check), the list.
2. Recording: isochronous IN, uaudiod, soundd's inputs. QEMU's own USB
   audio device only plays, so the test is a real microphone handed to
   the virtual machine (`-device usb-host`): the owner's K38 (31b2:0011),
   audio class 1, mono, 16 or 24 bits, 48000 or 96000 Hz, asynchronous,
   full speed. Then the Pi 400, where it sits behind a high-speed hub's
   transaction translator.
3. Playing: isochronous OUT, with the device's clock followed (its
   feedback endpoint, or the packets' pace). QEMU's `usb-audio`, recorded
   to a file and its frequencies checked, as the suite does for the other
   cards.

A crash of uaudiod must leave the keyboard working and let init start it
again: checked in each step by ending it.
