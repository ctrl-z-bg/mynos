# Decision: which of a machine's hardware MyNOS supports (`hwsupport`)

- **Issues:** mynos-ypwd (follow-ups: mynos-akwd, a Raspberry Pi's board;
  the hardware it found without a driver: mynos-xguh SD readers,
  mynos-r9g1 UHCI, mynos-x2pf Bluetooth, mynos-vta5 Broadcom tg3)
- **Date:** 2026-12-29
- **Status:** asked by the owner (2026-12-29), built the same day.

## The question

On any computer running MyNOS, the owner wants to know which of its
devices are supported, which in part, which not: what is outstanding on
that machine. Until now it took reading hwinfo's files, the services'
logs and the beads.

## MyNOS's principles here

- **No hardware access in a user program.** The PCI's configuration
  wants the io privilege; `hwsupport` reads what the drivers and hwinfo
  publish, and asks the services over their typed IPC.
- **Data, not code.** What MyNOS drives is a plain text file in the
  repository, on every image: a new driver changes a line of it, not a
  program.
- **Hardware-neutral.** The table names devices by their ids and classes,
  never a machine; a class's line gives every unknown device its kind and
  name.

## The choices

1. **The table**, `system/hwsupport.txt`, on the RAM disk as
   `/share/hwsupport.txt`: a line each, `BUS MATCH KIND STATUS DRIVERS NAME
   | NOTE`. BUS `pci`, `usb`, `hda` (a codec), `acpi` (a _HID); MATCH a
   vendor and device (`1002:9806`), a range (`1002:9802-980a`), a vendor
   (`1002:*`), each perhaps of a class too (`1002:*/03`: a Radeon's
   display, not its HDMI sound), or a class alone (`0c.03.30`); STATUS
   supported, partial, unsupported (known, without a driver), internal
   (needs none: hidden but with `--all`), unknown (a class's name: what
   only it matches is "not in the table"). The most precise line wins.
   About 190 lines at first, from the drivers in `services/*`,
   `system/init.rc`, devd's rules and the beads.
2. **A new driver updates the table in the same change** (CLAUDE.md
   says it), as a new Zeta word updates QEmacs's mode.
3. **The PCI list: hwinfo writes it at every boot**, in
   `/tmp/hwinfo/pci.txt` (the same lines as its `pci.txt`), before it waits
   for `/var/hwinfo`, which it fills only when that folder is there. A
   scan of the configuration space, a few milliseconds. On a Pi there is no
   such list (mynos-akwd).
4. **The rest from the services**: usbd's devices and who holds each
   interface (usb/1); soundd's codecs, a new request of sound/1, `card`
   (its name, what it set up, the codecs it asked and the one it drives:
   hwinfo's `hda.txt` cannot read a codec soundd is already driving);
   acpid's parts, a new request of acpi/1, `parts` (batteries, the AC
   adapter, the lid, the power buttons, the embedded controller, each with
   its state); displayd's backend and mode, netd's interfaces, the block
   services, Wi-Fi connected or not (never its network's name).
5. **Running this boot**: init's services (supervisor/1's `details`): a
   driver running, off at boot, ended, or that found nothing it drives,
   with `service log NAME` to look further; devd's drivers (devices.rc)
   are said to start when their device comes. A USB interface's driver is
   the process that holds it.
6. **The command**, `hwsupport`: a summary line (supported, partial,
   unsupported, of which not in the table; internal hidden), then each
   kind, each device with its place and ids, its status and name, what
   works and what is missing, its class (an unknown one's ids to report),
   its driver; `--all`, `--pci FILE` (a stick's `pci.txt`, another
   machine's), `--table FILE`, `--check`.
7. **The window**, Hardware (`hardware.byte`), from Settings' "Elsewhere"
   row: the same report, the status in a colour, Show all, Look again. Not
   in the MyNOS menu: its items are clicked by place in the suite.

## Rejected

- *hwsupport reading the PCI itself*: a program of the user's with the io
  privilege, for a list hwinfo already makes.
- *Parsing the services' logs* for the codecs and the ACPI parts: their
  wording changes, and the log goes round.
- *A service of its own for the table*: a file and a library module do it.
