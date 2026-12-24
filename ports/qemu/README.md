# QEMU

QEMU 11.2.0 on MyNOS: a whole PC, 32 or 64 bits, in a window. It boots the
disks and CDs of other systems: Linux, FreeDOS, MyNOS itself. For the
64-bit MyNOS (x86-64 and AArch64).

Everything is emulated, the processor too, so a guest is several times
slower than the machine it runs on. A small Linux takes about 20 seconds to
reach its prompt on a PC, four minutes on a Raspberry Pi 4.

## Use

In a Terminal of the graphical session:

    qemu-system-x86_64 -m 256 -cdrom alpine.iso

The window has the guest's screen. Ctrl+Alt+F: the whole screen, and back.
Ctrl+Alt+2: QEMU's monitor (`info status`, `quit`...); Ctrl+Alt+1: the
guest again. Closing the window switches the guest off, at once: shut it
down from the inside first.

A disk for it, 2 GB that take room only as they are written, and a start
from the CD with that disk:

    qemu-img create -f qcow2 disk.qcow2 2G
    qemu-system-x86_64 -m 256 -drive file=disk.qcow2,if=virtio -cdrom alpine.iso -boot d

A disk is locked while a guest has it: a second guest, or `qemu-img`, is
refused (`qemu-img info -U` looks at it all the same). `qemu-img resize
--shrink` makes it smaller. (On a MyNOS from before 2026-12-22 neither:
there, never start two guests on one disk, and remove an old image before
you create a smaller one with its name.)

Other options:

- `-usb -device usb-tablet`: the guest's pointer follows yours exactly
  (else they may drift apart), if the guest knows USB tablets. Then, and
  with the whole screen, MyNOS's arrow is hidden over the guest's picture
  (`-display mynos,show-cursor=on` keeps it; a MyNOS from before 2026-12-24
  always does).
- `-smp 2`: two processors.
- `-audiodev mynos,id=a -device AC97,audiodev=a`: a sound card (`-device
  sb16,audiodev=a` for DOS: port 220, IRQ 5, DMA 1 and 5, playing only). The
  AC97 records from MyNOS's microphone, which is on only meanwhile; without
  one, or with another program recording, the guest hears silence. (Linux
  starts with the card's capture muted: `amixer sset Capture 100% cap`.)
- `-machine pc,pcspk-audiodev=a -audiodev mynos,id=a`: the PC speaker.
- `-device qemu-xhci -device usb-host,hostport=1.2`: a real USB device for
  the guest: the one MyNOS's `usb` shows at that place (or `vendorid=0x...,
  productid=0x...`). MyNOS asks you first, in the Approvals window or with
  `approve` in another terminal. To MyNOS it is then unplugged (a stick's
  folder goes) until QEMU ends. Not for the keyboard and mouse MyNOS
  uses. MyNOS after 2026-12-22. Microphones, speakers and cameras too, if
  they are on a USB 3 controller (xHCI) and are not USB 3 devices
  themselves; some devices take their orders by an endpoint that a MyNOS
  from before 2026-12-24 does not serve.
- `-bios uefi.fd`: a PC with UEFI in place of the BIOS. For a system that
  is installed on a disk and must find its boot entry again, the firmware
  needs a memory of its own, a copy of the file, one for each guest:
  `cp /usr/local/pkg/qemu/bios/uefi.fd my-uefi.fd`, then `-drive
  if=pflash,format=raw,file=my-uefi.fd` instead of `-bios`. No Secure Boot.
- `-nic none`: no network. By default the guest has one, behind MyNOS's
  address: it reaches the network, nothing reaches it.
- `-nographic`: no window, the guest's serial port in the terminal
  (Ctrl+A, then X, ends QEMU). It works over ssh too.
- `-serial pty`, `-monitor pty`: the guest's serial port, or the monitor, on
  a terminal of its own, `/dev/pts/0` or the next free one: QEMU says which
  as it starts. A program that is given that path reads and writes there.
- Without a window or a serial port in the terminal, Ctrl+C, or `kill`,
  ends QEMU in order.

## What it does not do

- No virtualization by the processor (KVM): only emulation.

## Where it comes from

QEMU (GPL 2), edk2's UEFI firmware (BSD, `bios/uefi-licenses.txt`), with GLib, pixman, PCRE2, libffi, zlib and libslirp, and
MyNOS's display and sound: `ports/qemu` in MyNOS's sources, which say where
the sources come from.
