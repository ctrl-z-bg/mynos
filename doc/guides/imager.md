# A card ready to start: the MyNOS Imager

**What you get:** an SD card for a Raspberry Pi, or a USB stick for a PC,
that starts MyNOS already set up: the machine's name, its keyboard, the
Wi-Fi joined, your ssh key let in, the language models' keys, the
packages you chose installed, the services you want on. The same card
again at each new version, with one command, from a file of a few lines:
a **profile**.

**What you need:**

- this repository, built for the machine (`tools/build-aarch64.sh` for a
  Pi, `tools/build-x86_64.sh` for a PC; `tools/build-all.sh` too for an
  i386 PC). The imager makes the card from this build; **or**, without a
  build, `--release TAG` (`--release latest`): the card starts from that
  release's base image, a Pi's card or a PC's stick, downloaded once
  (kept in `build/imager-cache/releases`) and checked against the
  release's SHA-256. Releases carry these images from the first one made
  by `tools/make-release.sh` after 2026-12-28; a release's Pi card has
  OCaml's native compiler unless `ocaml-native no`, and no `verbose`;
- Linux, with `python3`, `mtools`, `lsblk` and `pkexec` (to write the
  card; the desktop asks for your password);
- the network, the first time, to download the packages (they are kept in
  `build/imager-cache` for the next cards);
- for `filesystem ext2`: e2fsprogs.

**How long:** a minute, after the build.

Why it works this way: the epic mynos-36y6 in beads, and
`tools/imager/imager.py`'s first lines. `tests/imager/run.sh` runs this
guide's steps on a PC's stick and a Pi's card under QEMU.

## 1. The profile

A text file, one setting a line; `#` starts a comment line. No secret is
written in it: a secret is named by the host file that holds it, and read
when the card is written. `tools/imager/example.profile` is one to copy.

```
machine pi400
name study
keymap it
wifi-ssid MyNetwork
wifi-passphrase ~/.config/mynos/wifi-passphrase
ssh-key ~/.ssh/id_ed25519.pub
package nettools ariadne
service on sshd
```

| Word | What it gives the card |
|---|---|
| `machine NAME` | the board (required): one of `tools/imager/machines` (`pi3`, `pi3plus`, `pizero2w`, `pi4`, `pi400`, `pi5`, `pi500`, `pc`) |
| `name NAME` | the machine's name for remote IPC and the MyNOS network (`/etc/ipc/name`, manual 9) |
| `keymap us` or `it` | the keyboard's layout (`/etc/keymap`) |
| `wifi-ssid NAME` | the Wi-Fi network to join (spaces allowed) |
| `wifi-passphrase FILE` | its passphrase: FILE's first line. Without it, the imager asks when it writes a card (not shown) |
| `wifi-env FILE` | instead of the two: a `wifi.env` as MyNOS writes it (`SSID=`, `PASSPHRASE=`), e.g. from another card |
| `llm FILE` | the language models' profiles (`llm.env`, manual 5.7) |
| `telegram FILE` | Telegram's token file (`telegram.env`, manual 12) |
| `ssh-key FILE` | a public key let in by ssh (`authorized_keys`); one line each, as many as you like |
| `ssh-host-key FILE` | the machine's own host key (FILE and FILE.pub, `ssh-keygen -t ed25519`): the same fingerprint at every new card |
| `package NAME...` | packages to install, with those they need (manual 11) |
| `packages-from URL` or `FOLDER` | another repository than the published one (a folder: `tmp/packages` of a build) |
| `service on NAME` or `off NAME` | a service on or off at boot (`/etc/services`, manual 13, `service`) |
| `ntp SERVER` | a time server instead of pool.ntp.org's (`/etc/ntp`) |
| `host ADDRESS NAME...` | a line of `/etc/hosts` |
| `file FILE PATH` | a file of yours, put at PATH (in `/etc`, `/home`, `/var` or `/usr/local`) |
| `secret FILE PATH` | the same, a secret, in `/etc/secrets` |
| `size MB` | the image's size (a Pi's 2048, a PC's 512 by default); the card may be bigger |
| `filesystem fat` or `ext2` | MyNOS's disk FAT (the default) or ext2 (doc/decisions/ext2-system-disk.md) |
| `verbose yes` | the kernel's and the services' messages on the screen while it starts |
| `ocaml-native yes` | a Pi: OCaml's native compiler on the card (`pkg optimize`; 35 MB) |
| `partitions mbr` or `gpt` | MyNOS's imager installing on a PC's own disk: an MBR, as a BIOS starts it, or a GPT, as UEFI does; without it, as this PC started the stick |
| `keep PATH` | MyNOS's imager, `--from self`: a file or folder of that MyNOS kept on the copy (From MyNOS itself, below) |

## 2. The plan, first

```
$ tools/mynos-imager.sh -n study.profile /dev/sdX
mynos-imager: pi400 (Raspberry Pi 400) onto /dev/sdX
mynos-imager: its name study; keymap it; Wi-Fi on; ssh keys 1; services on sshd; filesystem fat
mynos-imager: packages: nettools ariadne (with what they need: ariadne nettools), 15602 KB to put on the card
```

`-n` checks the profile and reads the package index; it builds and
writes nothing. It refuses, with the reason:

- a board with no Ethernet (the Zero 2 W) and no Wi-Fi in the profile;
- a package that is not in the index, or has nothing for the board's
  processor (a native package for x86-64 only, on a Pi);
- packages bigger than the card (when it is made).

## 3. The card

Put the card (or the stick) in, find its name with `lsblk` (it says
`usb`, or `mmcblk`), then:

```
$ tools/mynos-imager.sh study.profile /dev/sdX
...
mynos-imager: /dev/sdX: SanDisk, 30436 MB: written whole, all it holds lost
mynos-imager: type its name (sdX) to write it: sdX
mynos-imager: /dev/sdX: written and read back the same; it can be taken out
```

The imager writes only a removable device (USB, an SD card), never one
holding this machine's system; it asks you to type the device's name
(`--yes`: not asked); then `pkexec` asks for your password. The card is
read back and compared with the image: a cheap card that misplaces
blocks is found now, not at the first boot.

Other places it can make the card:

- `FILE.img`: an image, for `dd` or another computer. **Without the
  secrets** (the Wi-Fi's passphrase, keys, host key): it says which it
  left out. `--with-secrets` puts them in, with a warning: never share
  such an image, nor a card written from it;
- a folder: a Pi's card made before, its partition mounted (the desktop
  mounts it at `/run/media/$USER/MYNOS`): MyNOS brought up to date, the
  card's own files kept, the profile's put on it;
- a folder: a PC's stick made before, mounted the same way: the profile's
  settings, keys and packages put on it (`verbose` sets GRUB's default
  entry); its system (kernel, services, GRUB) stays as it was: a newer
  MyNOS needs the stick written whole.

## 4. The first boot

Put the card in the board and start it. At the first boot MyNOS installs
the packages from the card itself (no network needed): the imager put
them there as a repository of its own, `/usr/local/pkg/firstboot`, and
`pkg boot` installs them as `pkg install` does, then removes that folder.
The log says, a few seconds after the prompt:

```
pkg: nettools 1.18 installed (its bytecode): net nc ...
pkg: the first boot: 2 packages from the card, installed
```

## Checking it worked

```
mynos:/home/user$ cat /etc/ipc/name
study
mynos:/home/user$ pkg list -i
mynos:/home/user$ wifi
```

From the PC, if the profile let your key in and turned sshd on:
`ssh user@study` (or its address, `ifconfig` on the board).

## From MyNOS itself

The package `imager` (installed on every stick and card the scripts make)
does the same inside MyNOS, with the same profiles: a card or a stick in a
USB reader, written from the MyNOS that runs.

```
mynos:/home/user$ imager devices
usb0       512 MB  QEMU USB HARDDRIVE           MyNOS started from it (/mnt/disk0)
usb1      1024 MB  QEMU USB HARDDRIVE
mynos:/home/user$ imager -n study.profile usb1
mynos:/home/user$ imager study.profile usb1
```

- `--from self` (the default): this MyNOS's own disk, copied, then
  everything of this machine's own taken off the copy (its secrets, logs,
  caches, homes, name, peers, services, users; `packages/imager/README.md`
  has the list); `--from release TAG` (or `latest`): the release's image,
  downloaded, checked, decompressed (a 64-bit MyNOS only);
  `--from FILE.img`: an image on this MyNOS.
- The device MyNOS started from is never written; the device is read back
  and compared; then the profile's files and packages go on it.
- An administrator's: the command reads the profile and its files, the
  service `imager` (the system's rights, which a disk's sectors want)
  writes the device. `filesystem ext2` and a Pi's `verbose` are the PC's
  only, for now.
- `tests/imager/inside.sh` runs it under QEMU.

### Installing MyNOS on a PC's own disk

The device can be the PC's own disk (`ahci0`: its SATA disk): MyNOS is then
**installed** on it, and the PC starts from it without the stick.

```
mynos:/home/user$ echo SERIAL > /etc/drivers/ahciwrite   # (imager devices, log | grep ahcid: its serial)
mynos:/home/user$ imager -n pc.profile ahci0
mynos:/home/user$ imager pc.profile ahci0
```

- **Everything on that disk is lost** (Windows, Linux, their files): the
  whole disk becomes MyNOS's, a GPT with one EFI system partition of 4 GB
  (`size MB` in the profile for another), the rest left free.
- The disk's driver writes it only when `/etc/drivers/ahciwrite` names its
  serial number: a stick that installs on one machine never writes
  another's disk. The installed MyNOS gets an `ahciwrite` naming its own
  disk.
- A UEFI PC (not an old BIOS one). Its firmware finds MyNOS on the disk by
  itself (`\EFI\BOOT\BOOTX64.EFI`); if it does not, choose the disk in its
  boot menu or setup. Secure Boot off, as for the stick.
- **An Acer (InsydeH2O) says "no bootable device"**: it starts only the
  loaders it was told of. In its setup: set a supervisor password, turn
  Secure Boot on, then Security > *Select an UEFI file as trusted for
  executing* > the disk > `EFI` > `BOOT` > `BOOTX64.EFI`; save, then turn
  Secure Boot off again (the TravelMate P253-M, 2026-12). The password can
  be cleared afterwards.
- A disk in IDE mode (the firmware's SATA setting "IDE" or "compatibility",
  or an old IDE disk) shows as `ata0`, not `ahci0`: MyNOS reads it, writes it
  only when `/etc/drivers/ahciwrite` names its serial, and is not installed
  on it yet. Set the controller to AHCI in the firmware's setup.
- The stick and the disk both in: each starts its own system (the
  firmware's choice); the other disk is seen at `/mnt/usb0` (the stick) or
  read only at `/mnt/ahci0` (the disk).
- `tests/imager/install.sh` runs it under QEMU.

## When it did not

- **"no build for ... here"**: build the machine's MyNOS first (What you need).
- **"not removable"**: the imager will not write that device. Check `lsblk`:
  a card reader inside a laptop may show as `mmcblk`, a USB reader as `usb`.
- **"does not read back as the image"**: the card is faulty, or was taken
  out. Try another.
- **"not installed: NAME (pkg install them)"** in the log: a package could
  not be installed at the first boot (its reason is on the line before).
  With the network up, `pkg install NAME`.
- **No Wi-Fi**: `wifi` on the board says why; the passphrase file's first
  line is the passphrase, nothing else.
