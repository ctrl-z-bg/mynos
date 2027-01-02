# exFAT: a file service of its own

- **Issue:** mynos-e35k.13 (the epic of USB, mynos-e35k)
- **Date:** 2027-01-02
- **Status:** written: `services/exfat/exfatfs.ml`, read and write

## The question

USB sticks over 32 GB and external disks are sold formatted as exFAT, and
`fatfs` knows FAT16 and FAT32 only. `fatfs` extended, or a service beside it?

## Beside it

What the two share is a name and the table of clusters, which exFAT mostly
does not use. What is different is nearly everything a file system does:

| | FAT | exFAT |
|---|---|---|
| free space | the FAT's zeros | a bitmap |
| a file's clusters | always a chain | a chain only if it is in pieces |
| a name | 8.3 and VFAT's slots | a set of slots with a checksum and a hash, by the disk's own table of capitals |
| a length | 32 bits | 64, and how much of it was ever written |
| in memory | the whole FAT | the bitmap (1 MB for 1 TB); the FAT is read where it is needed |

So `exfatfs`, as `ext2fs` is beside `fatfs`: a process for each drive, which
only reads and writes that drive's sectors. `fatfs`, which has most machines'
system disk, is not touched. What the file services have in common is in the
library and stays there (`Sectors`, `Fsguard`, `Fslock`), and in `Drives`, which
says which program a drive gets and lets it go (`eject`).

MyNOS's own disk is never exFAT: no links, no permissions, and one copy of its
tables.

## Choices

- **A disk with both an exFAT volume and a FAT one** shows the exFAT: on a Mac's
  disks and Ventoy's sticks the FAT one is what starts a PC.
- **The order of writing**: bitmap, FAT, entries; a file removed or cut, the
  entry first. A stick pulled at any moment has at worst clusters that are
  nobody's, never one of two files (mynos-9hl9: looked at after every write,
  `tests/ext2/fatcuts.py exfat`). A rename is one write where both sets are in
  one sector. Else the new set says that it is the new one, in a byte exFAT does
  not use, until the old one is deleted; if the stick is pulled before, the walk
  of the next mount deletes the old. A file renamed over another takes its set:
  the name is there all the time. A set's first two slots, which every write to
  a file changes, are in one sector; the root, as long as its chain, gets its
  new end on the disk before it is led to.
- **Left dirty** (pulled while it was written): walked before it is mounted, and
  clusters that files have but the bitmap says are free are marked. It stays
  marked dirty, so that Windows or `fsck.exfat` looks at it and finds the
  clusters lost. If two files have the same cluster, or a chain leads nowhere:
  read only.
- **Capitals** are compared by the disk's table, but a name that differs by the
  capitals of letters that are not ASCII (`É`, `é`) is not found, and cannot be
  made beside the other: the fences (`Fsguard`) compare ASCII capitals, and
  what they hide must not have another way in.
- **Names that exFAT forbids** (`" * : < > ? \ |`) are refused, not changed.
- **Names that a sane disk has not** (`.`, `..`, with `/` or a control character): not
  shown. Cut by C at its NUL such a name is the folder itself, and `cp -r` never ends.
  (Since mynos-jdu2 `Fs` leaves those out of every service's lists; the control
  characters, which exFAT forbids and ext2 has not, here.)
- Two FATs (TexFAT) and a medium that says it fails: read only.

## Not there

Volume labels shown, a repair of its own (clusters lost stay so until another
system's `fsck`), sectors of 4096 bytes on the drive's side (mynos-e35k.18: umsd
refuses them; the file system itself takes them).

## Checked

`tests/exfat/run.sh`: operations at random against a model, on clusters of 512
bytes to 128 KB, then `fsck.exfat` and a reader written from the
specification (`judge.py`); a stick filled by Linux's own driver, read; the machine
stopped dead in the middle of its writing, and the stick used again; sticks with
bytes changed at random in their tables. Once by hand: a file of 4.2 GB on a 1 TB disk;
Linux's driver read what MyNOS had written, the same.
