# pjdfstest for MyNOS (mynos-7wqy.28)

pjdfstest (github.com/pjd/pjdfstest, 85a8aea): the POSIX semantics of a file
system, call by call (chmod, chown, link, mkdir, mkfifo, mknod, open, rename,
rmdir, symlink, truncate, unlink, utimensat...), as sh scripts that run its
program and compare each answer. Fetched and its hash checked (BSD licence).

    ports/pjdfstest/build.sh [ARCH]     its program, with MyNOS's compilers
    ports/pjdfstest/test.sh             run in MyNOX x86-64, on ext2 then tmpfs

Two changes to its scripts, by build.sh: `conf` (MyNOX taken for Linux,
whose expectations it follows; the file system named by the run, MyNOS
having no `df -T`), and random names made with `md5sum`: MyNOX has no
`openssl`, and without it the names were empty and one test looped forever.

## The first run (2026-12-26, next 1ae0b141, MyNOX x86-64, KVM)

| | ok | not ok |
|---|---|---|
| ext2 (`/home/user`) | 3,557 | 5,241 |
| tmpfs (`/tmp`), as far as it went (open) | 1,448 | 1,592 |

Of ext2's failures, 1,661 need another user (`-u 65534`: MyNOX's processes
are all user 0, and a file's permissions stop nobody, ext2.md); 556 try
`mkfifo` or `mknod`, which ext2 refuses (EPERM), and most of the rest
follow from those (the name never made: ENOENT after). Left, and opened as
beads: a path through a file (`dir/file/x`) is ENOENT, not ENOTDIR; long
paths within PATH_MAX are ENAMETOOLONG; `mkfifo` of a name that exists is
EPERM, not EEXIST; a bad pointer ends the program instead of EFAULT. On
tmpfs the run stopped giving results after `open` (rename and after: none),
to be looked at.
