# NTFS: read, not written

- **Issue:** mynos-e35k.14
- **Date:** 2027-01-02
- **Status:** written: `services/ntfs/ntfsfs.ml`, read only. ext4 is to come, in `ext2fs`

## The question

External disks are mostly sold as NTFS, or come from a Windows machine. MyNOS
did not mount them. What they are wanted for is their files.

## Read only

Writing NTFS safely is a large job: a change touches the table of files, its
copy, two bitmaps, the folder's tree, and a journal whose format only Windows
fully knows. A mistake costs the owner's files, on the disk that often has the only
copy. Reading has none of that. So the drive is mounted read only, the service
has no code that writes, and the tests compare the disk to the byte afterwards.

It is a service of its own, `ntfsfs`, as `exfatfs` is, and for the same reasons
(`doc/decisions/exfat.md`): a process for each drive, which reads its sectors.
Written from what is publicly documented of the format.

## Choices

- **What is in the journal and not yet in the files is not seen.** A volume that
  Windows did not let go of (pulled out; "fast startup", on a machine's own disk)
  is mounted, and the log says so. What was changed last may be missing.
- **Compressed files** (NTFS's own compression) are read. Those that Windows 10
  compresses its own way (WOF, mostly programs of its system), and those that
  OneDrive keeps elsewhere, are an error at `open`, with the reason in the log:
  never wrong bytes. Encrypted ones: `denied`.
- **Links**: symbolic ones, junctions, and those made by Linux (ntfs-3g, WSL)
  are links here. A Windows path, `C:\Users`, is said as `C:/Users`, and leads
  nowhere.
- **Second streams** of a file are not shown, nor the file system's own files
  (`$MFT`, ...).
- **Capitals**: a name is found by its own, else by any of ASCII's letters, as
  on FAT; a folder made on Linux may have `Case` and `case`, and each is found.
- **A damaged file or folder is an error**, with the reason in the log, and the rest
  of the drive is read. Every number from the disk is checked before it is used.
- **Owners and permissions** are not read: all the files are everyone's to read.
- On an i386, a disk over 512 GB is not mounted (sector numbers), and a file over
  1 GB cannot be opened, as on the other file systems.

## Tests

`tests/ntfs`: disks filled by two systems that write NTFS, ntfs-3g (`make.py`:
clusters of 512 bytes to 64 KB, sectors of 4 KB, tables in hundreds of pieces,
compression, holes, links) and Linux's ntfs3; damaged ones; a stick in the whole
system. No disk written by Windows itself was there to try.
