# ext2: dates, permissions and links

- **Issues:** mynos-8byl (the epic), mynos-8byl.3 (this step); it covers
  mynos-oqwf (files have dates)
- **Date:** 2026-12-24
- **Status:** steps 1 and 2 (reading, writing) written, no choice of theirs
  here (appendix E.9, `services/ext2/ext2fs.ml`). Step 3, below: accepted
  by the owner on 2026-12-24, links as in 3.A; written, on `next` the same
  day. Step 4 has its own document, `ext2-system-disk.md`

## The question

MyNOS's files have a name, a size and bytes. Programs that come from Unix
expect more: when a file was changed (`make`, `git`, `rsync`, a list sorted
by date), whether it is a program (`chmod +x`), a second name or a symbolic
link. Today `chmod` answers yes and does nothing, `symlink` fails, every date
is 0. ext2 keeps all of it on the disk; fs/1 has no way to say it.

## 1. One `stat` for everything

A request of fs/1, 19: a path, and whether a link at its end is followed. It
answers the kind, the size, the mode, the owner and group, the number of
names, the inode's number, and the three dates (seconds since 1970, a float:
i386's integers have 31 bits). Request 20: the same of an open file.

`stat` today is three requests (open, seek to the end, close). It becomes
one: `ls -l` of a large directory goes three times faster, and the trick of
the locks (the flag 128) is not needed by who has the new request.

A service that does not know it (a package's, another machine's of an older
MyNOS) answers "unknown request": libmynos goes back to the old way, once
for each service, and says what it said until today.

## 2. What is changed: `set`

Request 21: a path or an open file, and which of mode, owner, dates.
`chmod`, `chown`, `utimensat` and their kin are this. A new file's mode is
not in `open`: libmynos asks for it after, only when it is not the usual
(0644 for a file, 0755 for a folder), so that who does not care pays
nothing.

**Permissions are kept and shown, not enforced**, as the epic says: MyNOS has
no users. (Since 2026-12-26 it has, and on the system's disk they are enforced:
`users.md`, step 5. On any other ext2 drive it is still so.) What holds a program is its namespace
and Fsguard, and stays so. A file of mode 0400 can be written. Two exceptions I would not make: "read only
means read only" and "no x, not run": each would be half a rule.

**The date of the last reading is not kept up** (`noatime`, as most Linux
machines are set today): it would make each read a write.

**FIFOs and devices are not made on ext2** (nor on FAT): `mkfifo` and `mknod` there answer
EPERM; those that a disk of another machine's has are shown and not opened. A FIFO is a
pipe with a name, and pipes are tmpfs's: in `/tmp` `mkfifo` works. A program of another Unix's
that wants one beside its files (in its home, in `/var/run`) has to be told `/tmp`; pjdfstest
counts it against us some hundreds of times. MyNOS's `/dev` is libmynos's, not nodes on a disk.

## 3. Links

`link` (22) gives a file a second name, in the same service. `symlink` (23)
makes a link, `readlink` (24) reads it.

**Who follows a symbolic link: libmynos, not the service.** A service that
meets a link on the way of a path, in any request, answers the error `link`,
with how much of the path it had walked and what the link says. libmynos
puts the two together, resolves the result in **the caller's** namespace, as
any path, and asks again, wherever it leads: another service, another
folder. After 40 links: `ELOOP`.

Why not inside the service, which would be one request:

- a link of the disk to `/tmp/x` or to `/usr/local/bin` is in another
  service, which this one knows nothing of;
- the fence. A confined program (`ns -p task`) reaches the folders of its
  table only, and each service checks it at each request by the path asked.
  A service that followed a link by itself would open a file outside the
  fence for a path inside it: mynos-ih0t again, by another road. Asked again
  by libmynos, the second path is checked as the first was, and refused.
  pagerd maps what the program has open, so nothing changes there; for its
  requests by path it follows no link when it opens (it would have, by its own
  libmynos: found while this was written), asks where the path leads, checks
  that for the caller, and opens that.
- `set` on an open file has no path to check: a confined program must have the
  file open to write.

**`..` after a link** is taken by text, as MyNOS takes every path today
(`clean_path`, `Mount.clean`): `a/link/..` is `a`, not the folder above
where the link leads, as on Unix. The mount table and Fsguard look at the
clean path, and the service must be asked for the same one they saw: walked
step by step it would be a path that nobody has checked. A shell's `cd ..`
does the same, and Plan 9 chose it for all. A `..` inside the link's own
text starts from the folder the link is in, whose path has no link left in
it: there the two ways agree.

**Programs built before** (a package, static, with its older libmynos) do
not know the error `link` and do not follow: to them it is an error like
any that is not in their list, `EINVAL`. A link on the way of a path they
use is a file they cannot open, until they are built again; no wrong file
is opened. The system makes no links of its own, so that who does not make
any meets none. A check asks with the request an old program sends.

`lstat`, `readlink`, `unlink`, `rename` look at the link itself; `open`
follows it, and makes the file it names if asked to create.

**Where may a link lead?** The owner chose A (2026-12-24).

- **A. Anywhere the program could go by itself.** It is what Unix
  does, and what ported programs expect.
- **B. Only inside its own volume**, unless it is the system's disk. A
  stranger's USB stick may hold a link `photos -> /home/user/private`: who
  copies the stick's folder to somebody copies that too. On Unix it is so,
  and programs that care use `O_NOFOLLOW` or `lstat`.

With A, `cp -r`, Files and `httpd` do not follow a link they
meet inside a folder: copied as a link, or shown with an arrow. It keeps the
danger away where it is, in what goes through folders by itself.

## 4. The other services

| | dates | mode, owner | second names | symbolic links |
|---|---|---|---|---|
| ext2 | yes | yes | yes | yes |
| tmpfs | yes | yes | yes | yes |
| fatfs | the last change, by two seconds | write or not (FAT's own bit); the rest is said, not kept: 0755, or 0555 | no (`EPERM`) | no (`EPERM`) |
| memrofs | the RAM disk's making | 0555 | no | no |
| sshfs | what the other side says | the same | no | later |

Files on FAT and on the RAM disk have an x (the owner's change, 2026-12-24,
mynos-7wqy.1; they were 0644 and 0444): a Unix shell (BusyBox's ash, dash,
bash) runs a program it finds in PATH only if `stat` says one, and so found
none in `/bin` or `/usr/local/bin`. Linux mounts a FAT the same way, 0755.

FAT writes local time and does not say which: MyNOS's has no time zone, and
its clock is taken for UTC, as today when it writes them.

## 5. Who shows it

`ls -l`: mode, names, size, date, `name -> where`. Files: a column for the
date, and sorting by it (mynos-0bvw.5 waits for it). `stat`, `touch -d`,
`chmod`, `ln` in the utils package. httpd's `Last-Modified`.

## What it costs, and the order

Six requests at fs/1's end, and an error. In libmynos the walk of a path has
one more turn when it meets a link, nothing else for who meets none. In this
order, each checked by itself: `stat` and `set` in ext2fs, tmpfs, fatfs and
libmynos; links; then the programs that show them.

The checks: what Linux's tools see on the disk (`debugfs`, `e2fsck`) after
MyNOS has set it, and the other way; tests/posix for each call; a link out
of a confined program's folders refused, to read, to write, to create, by
name and through pagerd (`tests/ext2/run.sh fence`); the cuts of step 2 with links among the
operations.

## Not here

Enforcing permissions (it wants users first); extended attributes and ACLs
(kept on the disk, not told); device files and sockets on the disk; dates
under a second (ext2's own inodes have room, later).

Pipes with a name (FIFOs) neither, for now: `mkfifo` on ext2 is refused
(`EPERM`), as on FAT; they are tmpfs's, in `/tmp`. An inode would keep only
the name, and ext2fs would need tmpfs's whole pipe beside it (who waits,
who left, `poll`). A FIFO Linux left on the disk is listed and can be
removed, not opened (`EINVAL`). If a program needs one in a home:
mynos-8byl's issue for it.
