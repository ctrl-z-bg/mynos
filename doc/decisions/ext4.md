# ext4: read, not written, by a service of its own

- **Issue:** mynos-e35k.14
- **Date:** 2027-01-02
- **Status:** written: `services/ext4/ext4fs.ml`, read only

## The question

A Linux machine's external disks are ext4. `ext2fs` refuses them (extents, block
numbers of 48 bits, a journal to replay). Is ext4 more of `ext2fs`, or a
service beside it?

## Beside it

ext4 is ext2 with more, and the first thought was to extend `ext2fs`. But
`ext2fs` is MyNOS's own disk on many machines, and most of it is about writing:
the order of the writes, the check after a cut. What ext4 needs is only reading,
and what it adds (trees of extents, the journal, data in the inode) would stand in
the middle of code that must not go wrong. What the two share when they read, a
folder's entries and ext2's block numbers, is some 40 lines.

So `ext4fs` reads, as `ntfsfs` does, and what a service that only reads is made of
(paths, open files, locks, the mount, `eject`) is one module of both:
`services/fs/readonly.ml`. `ext2fs` is not touched. Its drives stay its own: one
that `ext2fs` knows is read and written as before.

## The journal

Linux writes what changes in the file system's own blocks in the journal first, and
in its place later. A drive pulled out, or a machine that lost power, has its
last changes only there; without them folders and files can be wrong, not only old.
Linux copies the journal in its place when it mounts. That is a write, so here it is not
done: at the start the journal is read, its complete transactions only (checksums
looked at where there are some), and a table in memory says which blocks it has.
Each block read later is taken from the journal if it is in the table. The files
are those that Linux would show, and the drive stays as it is.

A journal that cannot be read (damaged, on another disk) is left, and the log says
that what was changed last may be missing. Linux's "fast commits", an option, are not read.

## Choices

- **Written only by Linux**: all changes are refused (`read_only`).
- **Encrypted** files and folders: `denied`. Features that change how the disk is read and
  that are not known here: not mounted, and the log says so.
- **Owners and modes** are shown and stop nobody, as on any drive but the system's.
- **Which volume of a drive.** One is shown, as before. An ext4 beside a GPT's EFI
  system partition (a Linux machine's disk) wins over it; on a Raspberry Pi OS card
  the FAT one, with `config.txt`, is shown, as before.
- On an i386, a file over 1 GB cannot be opened, nor a volume over 2^30 blocks.

## Tests

`tests/ext4`: disks that Linux's own ext4 filled in a virtual machine (`make.py`), three of
them switched off in the middle, with blocks that the journal first has and then
takes back; what is found must be what Linux said that it had. Damaged ones. A
stick in the whole system. After each, the disk is the same to the byte.
