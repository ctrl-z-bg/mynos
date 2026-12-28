# imager

The MyNOS Imager inside MyNOS: a card or a USB stick of MyNOS, ready,
written from this MyNOS, with the profiles of the PC's imager
(`tools/mynos-imager.sh`; the profile's words: doc/guides/imager.md).

    imager devices
    imager [-n] [--yes] PROFILE DEVICE [--from self | --from release TAG | --from FILE.img]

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

The command reads the profile and the files it names; its service (`imager`,
started when an administrator asks) writes the device.
