# Partitions and formats: MyNOS's own tools

- **Issues:** mynos-onhm (this epic, steps .1 to .9), mynos-85gq (the installer)
- **Date:** 2027-01-02
- **Status:** accepted: the six choices as proposed (the owner, 2027-01-02). The scope is the owner's: all four ways
  of choosing the disk in the installer, FAT32, ext2 and exFAT made by MyNOS,
  a command and a window
- **Before it:** `ext2-system-disk.md` (a system disk of two partitions),
  `identity-and-permissions.md` (who may write a disk's sectors), `users.md`

## The question

MyNOS can put itself on a disk, but it cannot partition or format one. The
installer erases the whole disk, writes a GPT or an MBR with one partition,
and copies the stick's own FAT volume there, grown to fit. It never formats
anything. A new stick, a data partition or a disk shared with another system
all need tools that MyNOS does not have: reading and changing a partition
table, and making an empty file system.

## What is there today

- **Tables.** Three pieces of code read them, each for itself:
  `services/fs/drives.ml` (the first FAT partition of an MBR or a GPT, for
  fatfs and ext2fs), the imager's `Disks` and `Install` (a GPT or an MBR of
  one partition, written whole). `ext2-system-disk.md` already asked for one
  module that both file services use.
- **Formats.** fatfs reads and writes FAT16 and FAT32, ext2fs ext2. Neither can
  make a volume: every FAT or ext2 volume MyNOS has ever used was made on a
  Linux host (`mkfs.fat`, `mke2fs` in `tools/`). exFAT is not read at all
  (mynos-e35k.13).
- **Mounting.** fatfs and ext2fs mount one volume of a drive, the first FAT or
  ext2 one (mynos-e35k.18 adds the others).
- **Who may write sectors.** Any process may (`identity-and-permissions.md`:
  to be closed "when MyNOS has users", which it now has). A PC's own disk is
  written only if named in `/etc/drivers/ahciwrite`: that is the driver's
  switch, and it stays.

## 1. One module for partition tables

A library module, `Parttab`, in mynos-lib: an MBR or a GPT read from sectors
into a list of partitions and gaps, changed (add, delete, grow into the gap
after it, set the type or name), and written back with its checksums and the
GPT's copy at the disk's end. It does no I/O, so it can be tested on byte
strings. drives.ml, the imager and the new tools all use it; the three
readers of today go.

**Choice 1.** *Proposed:* that. The other way is each program keeping its own
reader, as now.

## 2. Who writes: a service, for the administrator

A system service, `disks` (disks/1), does every change: the partitions, the
formats, and later the installer's writing. The command, the window and the
installer ask it and follow its jobs, as the installer follows the imager's
today. It:

- answers the administrator only (`Ipc.caller`, `users.md`). Anyone may ask
  what is on a disk;
- refuses a disk that has a volume in use. It asks the file service that
  serves it to let go (as eject does) and writes only once that service has
  gone. After the change it announces the disk again, so the new volumes are
  mounted;
- never touches the disk MyNOS is running from;
- writes nothing it has not shown first: every job has a plan (`-n`), and the
  plan's text is what the window shows before the owner agrees.

Once the service exists, writing raw sectors can be closed to everyone
else, as `identity-and-permissions.md` planned: block/1 writes from the file
services, `disks` and the imager only.

**Choice 2.** *Proposed:* a system service. The other ways: the imager's
service (already has jobs, but it is a package, and formatting a stick is the
system's work), or each tool writing sectors itself (what is open today, and
what is to be closed).

## 3. Making file systems

Written from the formats' documentation, as ext2fs was:

- **FAT32** (and FAT16 under 512 MB): the boot sector, FSInfo and its copy,
  two FATs, an empty root folder, a label. The installer's growing of the
  stick's volume is kept: that is a copy, not a format.
- **ext2:** the superblock and its copies, the groups' table, bitmaps and
  inodes, the root folder and `lost+found`, as `mke2fs -t ext2` lays them out,
  so that `e2fsck` finds nothing to say. ext2fs's own check then knows the
  disk.
- **exFAT:** first read and written (mynos-e35k.13, fatfs extended or a
  service of its own), then made. Microsoft published the specification in
  2019.

The test for each: a volume made by MyNOS, checked by the host's `fsck.fat`,
`e2fsck -fn` or `fsck.exfat`, then written by MyNOS and checked again. A
volume made by the host is read by MyNOS the same.

**Choice 3.** *Proposed:* that order: FAT32, ext2, exFAT.

## 4. The command and the window

- `disk list`: the drives, their tables, partitions, gaps and formats.
- `disk part DRIVE new gpt|mbr`, `disk part DRIVE add SIZE TYPE [NAME]`,
  `disk part DRIVE delete N`, `disk part DRIVE grow N`.
- `disk format VOLUME fat32|ext2|exfat [LABEL]`.
- `-n` on every one: the plan, nothing written.

A **Disks** window shows each drive as a bar of partitions and gaps. You pick
one and choose New, Delete, Grow or Format. Every change is a list of steps
shown first, then written when you press Apply.

**Choice 4.** *Proposed:* both, the command first, the window on the same
service.

## 5. The installer's disk page

Four ways, on the page where the disk is chosen:

1. **The whole disk, sized:** as now, but MyNOS's size is chosen, and the
   rest is left free or made into a data partition (ext2 or FAT32, mounted
   at `/home`, or as a drive).
2. **The free space:** MyNOS goes in a gap of the disk, and the partitions
   already there are kept.
3. **A partition replaced:** one partition chosen, erased, and MyNOS put
   there. The others are kept.
4. **By hand:** the Disks window's editor in the installer. You then name
   the partition for MyNOS.

The summary lists each partition as it will be, kept or new, before
anything is written. The ahciwrite guard is unchanged.

**What MyNOS needs from the disk to start.** A BIOS starts GRUB from the
MBR and the gap before the first partition: the partitions must start at
sector 2048 or later, as every tool has made them since about 2010. GRUB then
finds MyNOS's partition by its label, not by its number. UEFI starts
`\EFI\BOOT\BOOTX64.EFI` from a FAT partition of type ESP.

**Choice 5.** *Proposed:* ways 1 to 4 on disks where no other system
starts: empty disks, disks of data, disks of an old system being replaced.
The installer says so when it sees another system's boot files (an ESP with
`\EFI\Microsoft`, a Linux partition with `/boot`, an MBR's boot code that is
not GRUB's).

## 6. Beside another system (a step of its own)

Keeping Windows or Linux startable is a different problem from
partitioning:

- **UEFI:** the firmware starts what its boot entries say, and Windows' entry
  comes first. MyNOS would need its own folder in the existing ESP
  (`\EFI\MyNOS`) and a boot entry of its own. Writing the entry takes UEFI's
  runtime services, which MyNOS does not call. The other way is GRUB offering
  the other system in its menu (it can start Windows' boot manager) and made
  the first entry, which Windows' updates tend to undo.
- **BIOS:** GRUB in the MBR, with a menu entry for the other system's
  partition (chainloaded).
- **Making room:** shrinking NTFS or ext4 from MyNOS is large and risky.
  Instead, you shrink the other system from itself first, and MyNOS installs
  into the free space (way 2).

**Choice 6.** *Proposed:* a later step of its own, after 1 to 5, with its own
note.

## Order

1. `Parttab`, with drives.ml and the imager moved onto it (nothing changes
   for the user; the tests of today must pass).
2. The `disks` service and `disk list`, `disk part`.
3. FAT32 made by MyNOS; `disk format`.
4. The installer: the whole disk sized, the free space, a partition replaced.
5. ext2 made by MyNOS; a data partition at `/home`.
6. The Disks window; the installer's "by hand".
7. block/1 writes closed to all but the file services, `disks` and the
   imager.
8. exFAT: read and write (mynos-e35k.13), then made.
9. Beside another system (6).
