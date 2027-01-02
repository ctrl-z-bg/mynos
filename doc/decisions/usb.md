# USB devices: usbd as a service, a process for each kind of device

mynos-e35k.1 (the split), mynos-7xhb (USB audio), mynos-b66o.5 (the
controllers apart, choice 8: done 2026-12-10 on QEMU). Status, 2026-12-13:
recording works (the K38, in a VM and on the Pi 400); playing works in
QEMU (its usb-audio, lane j), not yet tried with a real speaker; an
asynchronous device's clock is followed (its feedback endpoint), which
QEMU cannot show (its device follows ours).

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
  both sides. An interrupt OUT endpoint too (a HID's output reports): on the
  wire the same transaction, and the controllers that keep lists run it
  from the bulk one. `clear`: an endpoint made new on both sides (after a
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

usbd looks at its events every 5 ms, and keeps 96 ms of packets queued on
an isochronous endpoint (up to 1024): it may be 90 ms late before one is
lost (a busy machine: a call's encoding, a page's scripts, starved it of
30 ms now and then, when 32 were queued). Packets
lost or failed are counted in the ring's header, and a recording's are
replaced with silence, so that time does not slip.

A speaker's (an OUT endpoint's) packets are queued 24 ms ahead: each one
queued is that much later heard. Its class driver may ask fewer, in its
ring header's `ahead_ms` (mynos_usb.h; 2 at least, never more than 24),
read at each refill: uaudiod asks 12 while soundd's duplex stream plays
through it (mynos-nxp9.5). Not fewer: usbd's look every 5 ms, and a
wake now and then 10 ms late, ran a queue of 4 or 8 dry (QEMU, fakedev
at 128 and 64 frames: empty packets, the device's clock lost).

A camera's packets cannot run together so: each begins with a header of
its own (UVC's: which picture, its end, an error). A stream asked for
with `packet` -1 is *framed*: each packet goes into the ring whole, after
4 bytes of its length, and a lost one is a header alone, marked lost
(mynos_usb.h). A high-speed camera's packets are up to three transactions
of 1024 bytes a microframe (xHCI's burst count and last burst's packets
set for them); 96 ms of them stay queued, 768 packets, the ring of
1024 four pages.

On EHCI (mynos-3a9g.116.3.1.1: four of the owner's laptops have their
camera there) the same streams are iTDs, a frame's packets each (up to
eight, wMaxPacketSize times its multiplier), put at the head of their
frame's entry in the frame list, before the interrupt endpoints' queue
heads, 96 ms of them (a speaker's 24) at least four frames ahead of the
controller. No interrupt: usbd's look every 5 ms reads FRINDEX, takes
back the iTDs two frames behind it (a transaction with an error bit, or
still active because its frame went by first, is a lost packet), and
queues more. EHCI keeps no account of bandwidth: ehci.c refuses a stream
past 6000 bytes a microframe for all of them (USB 2's 80%). A full-speed
device's (siTDs, through a hub's transaction translator) are not done:
such a device is not addressed on EHCI yet.

### 4b. Cameras are their own process, `uvcd`

uvcd claims a USB Video Class camera's interfaces, reads its YUY2 and
MJPEG sizes and rates, and answers `camera/1` (mynos_camera.h) for mediad, as
`tests/camera/testcam` does: mediad's open chooses the size (the camera's
own, the smallest that covers the one asked for) and the rate (the
nearest), agreed with the camera (UVC's probe and commit); then, while
mediad wants pictures, the setting whose packets carry what the camera
said it sends, a framed stream, pictures put together by their headers
(one with a packet lost or the wrong size dropped), YUY2 turned into
I420. Not wanted: setting 0. A size in both formats is YUY2's if it has
the rate asked for (nothing to decode), else MJPEG's if faster (many
cameras' larger sizes: USB 2 carries 1280x720 YUY2 at 10 a second, MJPEG
at 30): each picture a JPEG, its Huffman tables put back when left out
(the standard's, as UVC's MJPEG payload means), decoded by stb_image
(services/uvc/mjpeg.c). The EasyCamera's 1280x720 so: 23.9 ms a picture
on an x86-64 VM; 640x360 YUY2 stays what mediad gets.

### 5. USB audio is its own process, `uaudiod`; soundd still mixes

uaudiod reads the audio class's descriptors, chooses a setting (16 bits
before 24; the rate nearest the mix's, not below it), sets the rate, and
offers soundd an input or an output. Programs keep using `sound/1` and do
not know where the sound comes from.

- **An input** is a ring at the device's own rate and channels. soundd
  resamples it, as it does a virtio card's, and doubles a mono one.
- **An output** (sound/1's `sink`) is a ring the other way: soundd mixes
  into it, 40 ms ahead of what uaudiod took, at its own rate (44100 Hz,
  stereo, 16 bits); uaudiod resamples it to the device's rate and
  format and puts a packet a millisecond in usbd's ring (44100 Hz: 44
  frames, every tenth 45), 32 of them ahead; usbd keeps 24 ms of them
  queued to the controller (fewer ran dry in QEMU: usbd looks every 5
  ms), an empty packet when the ring has none. The device's clock paces
  it all: soundd mixes when uaudiod takes, uaudiod when usbd sends.
- **The device's clock.** An adaptive or synchronous device follows the
  host's (USB's frames): a packet of the nominal size each millisecond
  is right. An asynchronous one plays by a crystal of its own, a little
  faster or slower than USB's frames, and says by how much through a
  feedback endpoint (the IN one beside its OUT one: USB Audio 1's
  bSynchAddress): the frames it plays a millisecond, 10.14 fixed point
  at full speed, 16.16 a microframe at high speed (some send it a
  millisecond's: the one within 10% of the nominal rate is taken, as
  Linux does). Sent a nominal size, its buffer would run dry or over
  slowly: a click every so many seconds. usbd reads the feedback
  endpoint with the OUT one and puts its last value in the ring's header;
  uaudiod sizes each packet by it, the fraction carried to the next
  (48.003: a 49-frame packet every 333 ms).
- **The microphone is on only while someone records**: soundd tells
  uaudiod to start and stop, and stopped means alternate setting 0, where
  the device sends nothing.
- **Which one:** a USB device, when there is one, before the machine's
  own; the last plugged in first. Unplugged while recording: the reader
  gets an error, not silence. Unplugged while playing: the sound goes on
  from the machine's own output. A choice in the desktop can come later.
  While a USB output plays, the card plays silence.
- soundd stays when the machine has no sound card of its own (a Pi
  without a screen that takes sound) if it has USB, since a USB one may
  come: the mix goes nowhere then, at the clock's pace, so programs that
  play go on as they would.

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
own, and drives plugged in later: a fatfs or an ext2fs for each
(mynos-ewyy.3). Taken out safely (`eject`, mynos-e35k.12): who knows what is
left to write is the file service, so it is asked, by fs/1's `finish`, which
init uses at the power-off; it refuses while files are open, writes,
unmounts, and has umsd let the drive go (block/1's `eject`). umsd then
answers nothing for it until it is plugged in again, so that nobody mounts
it meanwhile. No forcing: a stick can always be pulled. Sectors of 512 bytes only, for now.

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

### 8. One part for all controllers, one for each kind (mynos-b66o.5)

usbd was written around one xHCI: its slots, contexts and rings run
through the whole file. A Raspberry Pi 3's and Zero 2 W's USB is a
Synopsys DWC2, which knows none of them, and a Pi 500 has two xHCIs
inside its RP1, found by address, not on PCI (mynos-lm9z.3). So usbd is
split:

- `usbd.c`, the common part: the devices (their descriptors, numbers,
  places), hubs, keyboards and mice, `usb/1`, the streams' and reports'
  rings shared with class drivers, the main loop. It knows no register.
- `usbhc.h`: a controller described by a structure of operations,
  `struct usb_hc`. More than one at a time: usbd keeps a list, and each
  device the controller it is on.
- `xhci.c`: today's code, behaviour unchanged (the lanes with `USB=1`
  pass as before). `dwc2.c`: the new one.
- since then `ehci.c`, and its companions for USB 1.1 devices: `ohci.c`
  (AMD's chipsets, mynos-gnfg) and `uhci.c` (Intel's and VIA's,
  mynos-r9g1).

What the structure asks of a controller:

- **its root ports:** how many; a port's state (connected, enabled, its
  speed, changed since last asked); a port reset, which gives the speed;
- **a device:** made reachable (xHCI: a slot and Address Device;
  DWC2: SET_ADDRESS sent to address 0) with endpoint 0 at a first size,
  then at the size its descriptor gives; told it is a hub (xHCI's slot
  context wants to know); forgotten when unplugged;
- **a control transfer**, waited for: setup, data, status;
- **an endpoint** opened from its descriptor, closed, and recovered after
  a failure (halted: the toggle kept, unless the device stalled);
- **an interrupt IN transfer** queued, whose end comes later;
- **a bulk transfer**, or an interrupt OUT one, waited for, with a time
  limit;
- **an isochronous endpoint's packets**, kept queued ahead (choice 4);
- **its events looked at** (every 5 ms, from the main loop), each
  finished transfer handed back to the common part with the device, the
  endpoint's address, how it went and how many bytes.

The common part names an endpoint by its address (0x81), never by an
xHCI DCI. Its buffers are ordinary memory: each controller copies through
DMA memory of its own, since what a bus address is differs (a Pi 4's
PCIe; the VideoCore's alias at 0xC0000000 a Pi 3's DWC2 sees memory
through). A copy of at most 64 KB costs nothing next to a USB 2 transfer.

Which controllers: every xHCI on PCI, up to four (until 2027-01-01 a PC's
first only: with Thunderbolt that is the port's own, and all the rest is on
the chipset's: mynos-gx3x.2); a Pi 3's or Zero's DWC2
(0x3F980000) if its id register says so. One list, so a Pi 500's two
RP1 xHCIs only add a way of finding them. A device's place starts with
its root port ("1.2"), as now; on a second controller with its number
first ("2-1.2").

A USB 3 hub (mynos-e35k.2) is two hubs in one box: a USB 2 one and a USB 3
one, each on its own half of the port, with its own devices; neither knows
of the other, and neither does usbd. The USB 3 one differs in what it is
asked (USB 3.2, chapter 10): a descriptor of its own, its depth told to it
(each hub reads its four bits of a packet's route), the port's power in
another bit, other changes to acknowledge, and links instead of wires: an
inactive one comes back only with a warm reset. `hub_port_status` puts its
answer in the USB 2 form, so that over-currents, unplugging and the rest
are one code. Its devices are told to the controller as of 5 Gb/s, which
they may exceed: the link's rate is the hub's affair. Tested against a hub
made of a script (`fakedev.py hub3`), which has no devices behind it.

The DWC2 (Linux's dwc2, the BCM2835's datasheet, chapter 15, and QEMU's
model, `hcd-dwc2.c`) leaves the driver much that an xHCI does itself:

- it is powered by the firmware (the mailbox's SET_POWER_STATE, device
  3), reset, forced into host mode (on a Zero the port is OTG; a Pi 3's
  is wired to its hub), its port powered and reset by hand;
- eight channels, each set up for one transaction at a time: the
  device's address, the endpoint, its type and size, the packet count,
  the data PID; nothing is queued in the controller;
- the data toggle (DATA0, DATA1) is the driver's, kept per endpoint;
- an interrupt endpoint is polled by the driver: its IN transfer started
  again each time the device answered NAK, at the main loop's pace
  (5 ms; a keyboard's interval is usually 8 or 10);
- buffer DMA mode only (QEMU's model writes no FIFO);
- a low- or full-speed device behind a high-speed hub needs split
  transactions (SSPLIT, CSPLIT, timed to the microframe): not in step 1.
  QEMU's hub is full speed, so splits are tried on a board only;
- the Pi 3 B's LAN9514 (a hub and its Ethernet) is behind the port: a
  keyboard on a Pi 3 B needs splits; on a Zero, plugged into the port
  through an OTG adapter, it does not.

### 9. A driver runs while its device is there: `devd` (mynos-e35k.16)

The owner, 2026-12-13: "start on plug, kill on unplug", not a resident
daemon for every possible device. Before, init started every class
driver at boot (umsd, uaudiod, uvcd, hidpadd, ucdcd), and each waited
for a device of its kind that most machines never see: five processes on
a Pi 500 with nothing but its keyboard.

- **devd**, an ordinary process (no privilege), in init.rc's first phase
  (a Pi started from USB needs umsd before its disk): it waits on usb/1's
  `changed` (no polling), and matches each device's interfaces against
  its rules, `/sbin/devices.rc`:

      usb 8/6/0x50 umsd
      usb 2/6 2/2/0xFF 0xE0/1/3 0xEF/4/1 ucdcd

  a class, subclass, protocol (the last two may be left out). An
  interface matches if nobody holds it, in the configuration in use, or
  in another the device may be set to (`configuration at`: an Ethernet
  adapter's ECM is often in its second).
- **Started** through init (supervisor/1's `start`, as `service start`):
  the drivers stay init.rc's, declared `manual`, so init still says what
  runs, with what privilege, and restarts one that crashes. A `manual`
  service of the system is not essential (init: it can be stopped), and
  init's first phase starts only what starts at boot.
- **Stopped** (`stop`) 30 s after the last device it matched went: a
  drive that resets comes back within 15 s and umsd serves it under its
  old name (choice 6). Only what devd started: one turned on at boot in
  `/etc/services` stays.
- **A driver may end by itself** when what it was started for is not
  its: hidpadd, started for any HID interface usbd leaves (a keyboard's
  media keys are one), ends when it drives no controller. devd does not
  start it again for that device (a device plugged in again has another
  number).
- **One devd for every class**, a driver per kind of device, not per
  device: umsd numbers its drives (usb0, usb1), uaudiod offers soundd
  each microphone. A package that brings a class driver (mynos-e35k.11)
  will bring its rule.

Not here: the machine's own devices (PCI, a Pi's), whose drivers need
the `io` privilege, which init gives at boot only; which of them to start
is init's to know at boot (mynos-e35k.17).

### 10. A device lent to a program, a person asked each time (mynos-n9y1)

QEMU's guest may be given a real device, but QEMU is an ordinary program,
and choice 3 lets only init's children claim. The owner, 2026-12-22, among
asking each time, a command that lends, and no permission: **ask each
time**.

- **`borrow`**, for any program: a whole device. usbd itself puts the
  question to approvalsd (`approvals/1`), in words of its own: which
  program, which device, which driver uses it now. No answer in two
  minutes, or the program gone meanwhile: no.
- **To everybody else the device goes and comes back.** Lent, it gets a
  new number and all its interfaces are held: a driver sees its device
  unplugged (umsd's drive goes, its folder with it), devd starts none.
  When the borrower ends, or releases it, it gets another number, held by
  nobody: plugged in again. Only umsd has lines for this: it keeps an
  unplugged drive's requests waiting for 15 s, which a loan must not do
  (the filesystem would go on with a FAT the guest has changed), so a lent
  drive's requests fail at once, and it is served again 6 s after the loan
  began at the earliest, its filesystem ended by then.
- The device's configuration is set to none and set again on both
  occasions: what one left half done the other does not find.
- **The borrower** may send any request to the device but SET_ADDRESS;
  the configuration and the settings go through `configure` and `setting`,
  since the endpoints are usbd's.
- **Not lent:** hubs, the keyboard and mouse usbd reads itself.
- The borrower cannot say yes to itself: approvalsd takes a person's
  answer only (mynos-tvlq; agents.md, who may answer).

## Order of work, and how each step is tested

`tests/usb/fakedev.py` is a USB device made of a script (QEMU's `usb-redir`):
a microphone whose samples count, an asynchronous speaker that checks such
a count, a HID with an interrupt OUT endpoint: what QEMU's own devices lack.

1. `usb/1` without streams, and `usb`, a command that lists the devices.
   QEMU: keyboard and mouse as before (the suite's USB check), the list.
2. Recording: isochronous IN, uaudiod, soundd's inputs. QEMU's own USB
   audio device only plays, so the test is a real microphone handed to
   the virtual machine (`-device usb-host`): the owner's K38 (31b2:0011),
   audio class 1, mono, 16 or 24 bits, 48000 or 96000 Hz, asynchronous,
   full speed. Then the Pi 400, where it sits behind a high-speed hub's
   transaction translator.
3. Playing: isochronous OUT. QEMU's `usb-audio`, recorded to a file and
   its frequencies checked, as the suite does for the other cards: lane
   j's USB machine (no card of its own), a tone of 880 Hz; then unplugged.
   Done 2026-12-13, with the feedback of an asynchronous device (not in
   QEMU, whose device is adaptive). Still to do: a real speaker or
   headset, and an asynchronous one's feedback seen in uaudiod's log
   ("the device's clock").
3b. EHCI's isochronous IN and OUT (iTDs). QEMU's `usb-audio` is full
   speed only, refused on an EHCI port (which hands such a device to a
   companion), so `fakedev.py high`: the same device at high speed, its
   microphone and speaker counted as on xHCI (lane c). Then the PC's
   EasyCamera passed through to QEMU's `usb-ehci`, its pictures counted
   (`tests/camera/camwatch`), then a laptop's own camera.

A crash of uaudiod must leave the keyboard working and let init start it
again: checked in each step by ending it.

The DWC2 (choice 8, epic mynos-b66o), in its own steps:

4. The split, then the DWC2 up to a keyboard on its port: control
   transfers, enumeration, interrupt IN (mynos-b66o.5). QEMU raspi3b
   and raspi3ap with `usb-kbd` and `usb-mouse`, a check in lane j; the
   lanes with `USB=1` unchanged; then a keyboard typed on in a Zero's
   shell.
5. The port's changes, hubs, split transactions (mynos-b66o.6): a
   keyboard and a mouse behind a USB 2 hub, on the board only. Done
   2026-12-11, as Linux's dwc2: each packet a start-split the hub ACKs,
   then complete-splits until the answer (NYET: not yet). For an
   interrupt endpoint the two follow each other at once, in a short spin
   (the complete-split must come in the same frame: usbd's 5 ms between
   two looks at its channels made every one a NYET); control and bulk
   transfers wait on channel 0 as before. On a Zero 2 W: a Genesys USB 2
   hub, a low-speed keyboard and a mouse behind it.
6. Bulk and isochronous transfers (mynos-b66o.7): QEMU's `usb-storage`,
   then a stick and the K38 on the board.
