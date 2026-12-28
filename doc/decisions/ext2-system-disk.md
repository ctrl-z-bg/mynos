# ext2 as the system disk, by choice

- **Issues:** mynos-8byl.4 (this step of the epic mynos-8byl)
- **Date:** 2026-12-24
- **Status:** accepted: the five choices as proposed (the owner, 2026-12-24).
  Steps 1 to 5 of the order at the end are written; the last is the owner's,
  on a Raspberry Pi
- **Before it:** `ext2.md` (dates, permissions, links), `filesystem.md` (the
  hierarchy)

## The question

ext2 is read and written on a second disk, `/mnt/usb0`. The system's own disk
is FAT: a file of `/home/user` has no execute bit, no link, a date to two
seconds. This step lets the system's disk be ext2 for who chooses it.

FAT stays the default. No existing disk is converted: a new disk or card is
made beside the old one, and the old one is not written.

## What is there today

- The kernel, the services and init come from the RAM disk, not from the disk.
  The disk holds `/etc`, `/home`, `/var` and `/usr/local`, so changing its
  format does not touch how MyNOS starts.
- A Raspberry Pi's firmware and a PC's UEFI read FAT only. Their card or stick
  has one FAT partition, which holds the boot files and is the disk as well.
- `fatfs` finds the system's disk (the volume labelled `MYNOS`), and starts an
  `ext2fs` or another `fatfs` for each other drive.
- Six places of the system know the disk by the name `fatfs`: `/etc/fstab`,
  init's `await disk`, secretsd, Files (two), the tracer. In the packages,
  nettools does: `fatfs read-only` is a line of `/etc/ipc/exports`, on
  machines already paired.
- `/etc/secrets` is guarded by `fatfs`, which gives the folder to secretsd
  only. **`ext2fs` has no such guard.** And `fatfs`'s compared the path as
  text: another case (`/etc/SECRETS`) or the folder `etc` renamed got past it
  (mynos-5nvd, closed by step 1).
- An ext2 disk that was not left clean is read only until `e2fsck`, on a Linux
  machine. For a stick it is a nuisance. For the system's disk it is a machine
  that cannot save after a power cut.

## 1. The card: two partitions

A FAT partition of 256 MB for the boot files, and ext2 for the rest. The
modules' archive is about 65 MB, so an update fits beside the version in use.
The FAT one is mounted at `/boot`; `config.txt`, which Settings changes, is
there. In QEMU the disk image is ext2 whole, without partitions.

GPT is not needed: cards and sticks made by our scripts have an MBR, which
both services read. It matters for a PC's internal disk, which is Alessandro's
work (mynos-gx3x.4): ahcid serves it read only unless the administrator names
it, by its serial, in `/etc/drivers/ahciwrite` (mynos-85gq, the installer).
When it comes, finding the partition should be one module that both services
use.

**Choice 1.** *Chosen:* two partitions, `/boot`. The other way is the FAT
partition left as it is, with an ext2 image inside a file: no partitions to
make, but each write goes through two file systems, and FAT's limit of 4 GB a
file is the disk's.

## 2. How the system finds it

`fatfs` goes on looking at the drives. If the drive it would take has a Linux
partition labelled `MYNOS`, it starts `ext2fs` as the system's, and itself
serves the FAT partition at `/boot`. Without one, all is as today.

The service is called what it is, `ext2`. The word `disk` in `/etc/fstab`
stands for whichever of the two has the system's disk; init, secretsd and Files
ask the mount table who serves `/mnt/disk0` instead of naming `fatfs`.

**Choice 2.** *Chosen:* that. The other way is `ext2fs` registering as
`fatfs`: nothing to change and paired machines go on, but `ps`, the log and
`ipc exports` would say a thing that is not so. With the proposal nettools
needs a new version to export an ext2 disk; a FAT one is exported as before.

## 3. After a power cut

What a cut leaves is known, because the writes have an order (step 2) and the
tests cut it at 300 points: blocks and inodes marked and nobody's, counts that
are wrong. Most of it only wastes room. One case does not: a `rename` cut in
the middle leaves two names and a count of one. Removing one name would then
free a file that the other still names. So the disk cannot simply be written
again; it has to be looked at first.

**Choice 3.** *Chosen: a check of our own, in `ext2fs`, at boot, only when
the disk was not left clean.* It walks the folders, counts each inode's names
and blocks, then puts right the counts and the bitmaps. If it meets anything
our writes cannot leave (a block of two files, a number out of the disk), it
changes nothing: read only, and the log says to use `e2fsck`.

- It reads the inodes in use, the folders and the lists of blocks, not the
  files' contents. The time follows how many files there are, not how large
  the disk is. By arithmetic, 20,000 files are about 5 MB of inodes, plus the
  folders. **To be measured** on a Pi's card before it is trusted.
- Reading works meanwhile, so the boot goes on; the first write waits.
- The judge exists: the same 300 cuts, repaired by us in place of `e2fsck`,
  after which `e2fsck` must find nothing and no promised file may be missing.
  Then a second round of writes and cuts on the repaired disk.

The other ways: `e2fsck` itself ported (complete, but large, GPL, and C with
raw access to the disk), or the journal of step 5 now (no check at all, but
the largest piece of work, and every change of names written twice). If the
check is as quick as the arithmetic says, step 5 may not be needed.

## 4. Whose files are they

MyNOS has no users (since then it has, and a new file is its maker's: `users.md`) and
makes files that belong to root. On a Linux machine, a
card in a reader shows them, and only root can change them: editing
`etc/secrets/wifi.env` on the card would need `sudo`.

**Choice 4.** *Chosen:* on the system's disk new files belong to user and
group 1000, the first user of most Linux machines. MyNOS shows the number and
does nothing else with it.

**Changed (Cesare, 2026-12-26).** With several users the owner and the mode decide who
may what (`users.md`, step 5), and what is the system's cannot be the first user's:
`/etc`, `/var` and `/usr/local` belong to 0, on the disks already made too, put in order
once at their first start. The homes stay their users', so 1000 for the first. What this
choice avoided comes back, knowingly: on a Linux machine, editing the card's
`etc/secrets/wifi.env` needs `sudo`. An older MyNOS started from a converted disk works as
before, as it only shows owners and modes; what it makes meanwhile in `/etc` is 1000's again,
and the newer one, finding the mark, leaves that as it is.

## 5. The first settings, from any computer

Windows and macOS do not read ext2. Who prepares a card there writes
`wifi.env` on it today, and could not any more.

**Choice 5.** *Chosen:* a `wifi.env` found in `/boot` at start is moved into
`/etc/secrets`, and removed from the FAT partition only once it is written and
read back. The partition `/boot` can be read by any program, so the password
is exposed there until the first start. The other way is to say in the guide
that ext2 cards are prepared on Linux.

## What changes for who chooses it

- **Case matters.** On FAT `README.TXT` and `readme.txt` are one file; on ext2
  two. A program that relied on it stops finding its file. The suite run on an
  ext2 disk is what finds ours; it cannot find what is in people's own files.
- The scripts that put files on a disk image use mtools, FAT only.
  `tools/ext2-disk.py` does the same on an ext2 image (`debugfs`), under the
  same names. `grow-disk.sh` still makes FAT disks only.
- What remote IPC shares is said by the service's name: `ext2 read-only` in
  `/etc/ipc/exports`, where a FAT disk has `fatfs read-only` (nettools 1.18).

### Speed

`tools/bench-disk.py`, 2026-12-25: the same program (`tests/bench/disk.c`) on
a disk of 256 MB of each kind, i386, a virtio disk in QEMU with KVM on the PC;
the reading after a restart. Milliseconds, the median of three:

| | FAT32 | ext2 |
|---|---:|---:|
| a file of 24 MB written, `fsync` | 6856 | 2883 |
| 400 files of 3 KB written, one `fsync` at the end | 11097 | 6063 |
| 40 files of 3 KB, an `fsync` each | 459 | 572 |
| the 24 MB read | 3244 | 2931 |
| the folder of 400 files listed | 55 | 134 |
| 400 `stat` | 7261 | 900 |
| the 400 files read | 10783 | 1140 |
| all of them removed | 10982 | 4269 |

The drive had fewer writes with ext2: 5611 against 9654 while writing, 2812
against 12009 while removing. It had more reads (273 against 34 while writing),
since FAT keeps its whole table in memory. **A PC's memory is behind that
drive, not a card:** what a request costs on a Pi's card is not in these
times, and is still to be measured there. The single runs differ by up to a
third, and one FAT `stat` run took 17 s against 7: read the table for which is
faster and roughly by how much, not for the digits.

## The order of the work

1. The guard of `etc/secrets`: **done**, `Fsguard.secrets`, for both services
   (`ext2fs` calls it when it serves the system's disk, step 3). By the path
   after all, not by the folder's inode: as FAT compares names, a second name
   (`link`) or another one (`rename`) for what is inside refused as opening it
   is, and `etc` itself never renamed. So the path is the only way there.
2. The check after a cut: **done**, `services/ext2/ext2check.ml`, for any ext2
   disk (a stick too). It runs before the disk is served, not beside it: a
   disk of 32 GB with 20,000 files takes 0.4 s in the PC's bytecode, 2,700
   reads. **On a Pi's card not measured yet.** A file with something in it and
   without a name goes to `lost+found`; a folder moved half way stays where it
   was. Checked on some 10,000 images: 3,100 cuts repaired and found right by
   `e2fsck`, nothing promised lost, the repair cut in the middle too; and
   disks broken at random, each refused without a byte changed or repaired.
3. The word `disk`, `/boot`, and `ext2fs` as the system's: **done**. Which
   drive has the disk is one module of the two services (`services/fs/
   drives.ml`). `fatfs` looks, as before; if it is an ext2 volume labelled
   `MYNOS` the process *becomes* `ext2fs` (`execv`): on a FAT disk there is no
   process more, and init has the same service to start again (it calls it
   `fatfs` still). The service that has the disk mounts itself at
   `/mnt/disk0`, and mountd puts its name wherever `fstab` said `disk`. The
   FAT partition of the same drive is `fatfs-boot`, at `/boot`, mounted
   first. secretsd moves `wifi.env`.
4. A QEMU image with an ext2 disk (`tools/ext2-disk.py make`), and the whole
   suite on it: `EXT2DISK=1` for `run-tests-all.sh` and `remote-suite.sh`.
   **Done**, 2026-12-25: 574, 572 and 595 checks right (x86-64, i386, AArch64),
   one wrong on each, two test machines' 16 MB images being full; right with
   4 MB more. Nothing of the system was found that counted on FAT, but nettools.
   What the suite had to be told: the service's name, and that `ETC/Secrets`
   is no file there.
5. `make-sd-raspi.sh` and `make-usb-pc.sh` with `EXT2=1`, for new cards and
   sticks: **done**. They make their FAT image as before, then
   `tools/ext2-disk.py card` makes the card of two partitions from it. The
   same command copies a card already in use into a new image, and only reads
   the old one.
6. The owner tries a card on a Pi, power cuts included.

Each step goes to `next` by itself, and none changes anything for a FAT disk
but the first, which closes the bug.

## Not here

Conversion in place; ext2 as the default; MyNOS making a file system by itself
(`mke2fs` runs on Linux); internal disks of PCs; users.
