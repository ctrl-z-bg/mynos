# imager

The MyNOS Imager inside MyNOS: a card or a USB stick of MyNOS, ready,
written from this MyNOS, with the profiles of the PC's imager
(`tools/mynos-imager.sh`; the profile's words: doc/guides/imager.md).

    imager devices
    imager install
    imager [-n] [--yes] PROFILE DEVICE [--from self | --from release TAG | --from FILE.img]

`imager install` opens **the installer's window**: MyNOS put on this PC's
own disk from the stick it runs from, step by step (the welcome window
offers it on a stick's MyNOS). It asks the keyboard (changed at once) and
the computer's name; the network (a cable, or a Wi-Fi network joined
there and kept on the installed MyNOS); the first user and its password
(only bcrypt's hash leaves the window); sshd and packages of the
published index; the disk (this PC's own: never a stick, a card or the
one MyNOS started from). The answers make a profile; the summary shows
the plan (as `-n`), or why the disk is not written (e.g. no
`/etc/drivers/ahciwrite` naming it); after "Erase everything on..." it
installs, with the progress, then offers to restart. A PC only.
`tests/imager/wizard.sh` drives it under QEMU.

`imager devices` lists the block devices (`usb1`, `ahci0`...): their size,
their model, the one MyNOS started from, those mounted.

The device is written whole, then read back and compared, from:

- **self** (the default): this MyNOS's own disk, its partitions and the boot
  loader before them. Then everything of this machine's own is taken off the
  copy: /etc/secrets, /var/log, /var/trace, /var/cache, /var/hwinfo and the
  homes emptied; /etc/ipc/name, /etc/ipc/peers, /etc/keymap, /etc/ntp,
  /etc/hosts, /etc/services, /etc/users, /etc/autostart, /etc/drivers and
  the first boot's packages removed; the first user asked for again.
- **release TAG** (or `latest`): the release's image (`NAME-pc.img.xz`,
  `NAME-raspi.img.xz`), downloaded, its SHA-256 checked, decompressed here.
  Needs a 64-bit MyNOS.
- **FILE.img**: an image already on this MyNOS.

Then the profile's settings, secrets and packages go on its MyNOS disk, as
the PC's imager puts them: the packages as a repository of the device's own,
installed at its first start. The device MyNOS started from is never written;
a SATA disk (`ahci0`) only if its driver takes writes. Without `--yes`, the
device's name is typed to write it; `-n` shows the plan and writes nothing.

**A machine's own disk** (`ahci0`, `ata0`, `nvme0`...: not a stick nor a card)
gets MyNOS **installed**, as this machine starts: GRUB says how it started
the stick (`firmware=` on init's line: `pc`, a BIOS; `efi`, UEFI), or the
profile says `partitions mbr` or `partitions gpt` (mynos-85gq, mynos-hxql,
`install.ml`). Started by UEFI:

- a GPT: a protective MBR, the primary table, one EFI system partition from
  1 MB, the backup table at the disk's end; the rest unallocated. New disk
  and partition GUIDs, a new FAT serial, at each install;
- the partition holds MyNOS's FAT32 volume, the system's (its files where
  they were, its FATs grown): 4 GB, or the profile's `size MB` (the system's
  size at least, the disk's at most). The firmware starts
  `\EFI\BOOT\BOOTX64.EFI` (GRUB), the path it tries on any disk when no boot
  entry names another: MyNOS sets no EFI variable.

Started by a BIOS, the disk is laid out as the stick is: an MBR holding
GRUB's boot code (the stick's), GRUB's core in the first MB, one FAT32
partition from 1 MB, active, with the same volume, grown. A BIOS starts it
on a 64-bit or a 32-bit PC; UEFI starts it too, from the partition's
`\EFI\BOOT\BOOTX64.EFI`, as it starts the stick (`tests/imager/bios.sh`).
In both:

- all the disk held is lost: before anything its tables are made invalid;
  the first and last MB of each old partition are zeroed (their file
  systems' signatures), everything written is read back, the tables last;
- a SATA disk is written only when ahcid takes it (`/etc/drivers/ahciwrite`
  names its serial); the installed MyNOS gets an `ahciwrite` naming that
  disk alone, so it writes its own disk;
- with a stick of MyNOS beside it, each starts its own system: GRUB takes
  the partition the firmware loaded it from (`$cmdpath`), and tells MyNOS
  which volume (`disk=`, the FAT serial: fatfs's `MYNOS_DISK`). Started
  from the stick, the disk is mounted read only at `/mnt/ahci0`.

`keep PATH` (a profile's word, `--from self` only): a file or folder of this
MyNOS kept on the copy, which the clean-up would take off (a hardware round's
program, switches and ssh keys: `tests/hwround`).

The command reads the profile and the files it names; its service (`imager`,
started when an administrator asks) writes the device.
