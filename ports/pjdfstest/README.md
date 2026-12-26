# pjdfstest for MyNOS (mynos-7wqy.28)

pjdfstest (github.com/pjd/pjdfstest, 85a8aea): the POSIX semantics of a file
system, call by call (chmod, chown, link, mkdir, mkfifo, mknod, open, rename,
rmdir, symlink, truncate, unlink, utimensat...), as sh scripts that run its
program and compare each answer. Fetched and its hash checked (BSD licence).

    ports/pjdfstest/build.sh [ARCH]     its program, with MyNOS's compilers
    ports/pjdfstest/test.sh             run in MyNOX x86-64, on ext2 then tmpfs

It is typed at MyNOX's console, the first user's: a password first (`user
password`), then the run as the system's by `sudo`, in `/var/pjdw` on ext2
(`/home/user` is its user's alone) and `/tmp/pjdw` on tmpfs.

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

## With users, and four fixes (2026-12-26, mynos-7wqy.29-31)

MyNOX has MyNOS's users now (userd), and the run goes by sudo. Against the
same run without them (mynox 1e3f5a4f):

| | before | after |
|---|---|---|
| ext2 (`/var/pjdw`) | 3,603 ok, 5,195 not | 3,658 ok, 5,140 not |
| tmpfs (`/tmp/pjdw`) | 1,447 ok, 1,593 not | 1,495 ok, 1,545 not |

No test file went down. Long paths (`*/03.t`): `pathconf(_PC_PATH_MAX)` said
musl's 4096, a service takes 1,024 from its own root: now it says what is
left below the folder asked about, and the path's resolution counted a `/`
it did not write after an empty root (tmpfs's). `mkfifo` and `mknod` of a
name that is there: EEXIST before EPERM. ext2fs: a file on the way is
ENOTDIR (the regular file's case passed already, through libmynos). What
`*/01.t` (ENOTDIR) and `mknod/08.t` still fail follows from the fifos and
devices that ext2 does not make.

With the users, `-u 65534` runs as another user: of ext2's failures, 4,203
are a `mkfifo`, `mknod` or `bind` that failed and what follows on that name,
137 timestamp comparisons, 800 the rest: chown and chmod as another user,
mostly, which the perms branch (agent1's: setegid, chown to one's own
group) answers; measured on it, ext2 had 5,210 ok.
