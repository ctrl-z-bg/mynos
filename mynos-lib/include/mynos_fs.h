/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

/*
 * fs/1, the protocol of the file services: memrofs, the read-only RAM disk
 * (services/fs/memrofs, C); tmpfs, files in memory (services/tmpfs, OCaml),
 * mounted at /tmp; fatfs, the FAT file system of the disk (services/fatfs,
 * OCaml), mounted at /home/user: where each one is, the mount table says
 * (mountd, /etc/fstab: mynos_mount.h). Programs use them through the file functions of
 * libmynos (mynos-lib/src/fileio.c); OCaml programs can also speak it typed
 * (module Fs, mynos-lib/ocaml/fs.mli, which defines it).
 *
 * Typed IPC (doc/decisions/typed-ipc.md, mynos_wire.h): a request is the
 * protocol id "fs/1", the request's case number and its arguments; the
 * reply is Ok and the value, or Error and a message that starts with one
 * of the error names below ("not_found: ..."). A service describes the
 * protocol itself (a request "describe"). The client is the process at
 * the other end of the channel (the kernel says who: channelPeer); its
 * descriptors are its own.
 *
 * Names are paths inside the service ("dir/file", no leading slash; "" is
 * its root). tmpfs is flat: only its root exists; memrofs's folders are in
 * its files' names (etc/fstab).
 */

#ifndef __MYNOS_FS_H__
#define __MYNOS_FS_H__

#define FS_PROTOCOL      "fs/1"

#define MEMROFS_SERVICE  "memrofs"
#define TMPFS_SERVICE    "tmpfs"
#define FATFS_SERVICE    "fatfs"
/* (where each is mounted: the mount table, mountd's: mynos_mount.h) */

#define FS_NAMEMAX  1024     /* a path inside a service, including the final
                                0. (256 until 2026-12-24: a name may have 255
                                characters, and its folders come before it) */
#define FS_IOMAX    16384    /* the largest Read or Write */

/* the requests (case numbers), their arguments and replies (shapes in the
   notation of mynos_wire.h) */
#define FS_OPEN    0   /* (path:S,flags:I)          -> I: a descriptor  */
#define FS_CLOSE   1   /* (fd:I)                    -> U                */
#define FS_READ    2   /* (fd:I,max:I)              -> S: the bytes     */
#define FS_WRITE   3   /* (fd:I,data:S)             -> I: written       */
#define FS_SEEK    4   /* (fd:I,offset:I,whence:I)  -> I: the position  */
#define FS_LIST    5   /* (path:S) -> L<(name:S,size:I)>: a directory's
                          entries; size -1 for a directory              */
#define FS_REMOVE  6   /* (path:S): a file          -> U                */
#define FS_MKDIR   7   /* (path:S)                  -> U                */
#define FS_RMDIR   8   /* (path:S): an empty directory -> U             */
#define FS_RENAME  9   /* (from:S,to:S): an existing file of the new
                          name is replaced          -> U                */
#define FS_SPACE  10   /* () -> (size_kb:I,free_kb:I): the file system's
                          size and the space free in it, in KB          */
#define FS_TRUNCATE 11 /* (fd:I,size:I): the file that long, cut or
                          longer (zeros); the position stays -> U        */
#define FS_READY  12   /* (fd:I) -> I: what would be answered at once:
                          FS_CAN_READ, FS_CAN_WRITE, FS_HUNG_UP (poll)   */
#define FS_SHARE  13   /* (fd:I,own:B) -> I: another descriptor of the same
                          open file, with the same position (for a child
                          to take), or with one of its own (pread)       */
#define FS_TAKE   14   /* (fd:I,pid:I): pid 0: a descriptor of the
                          caller's parent is the caller's from now on
                          (fork); else the caller's is its child pid's
                          (posix_spawn)                         -> U     */
#define FS_LOCK   15   /* (fd:I,how:I,bytes:(first:F,last:F)) -> the same
                          but fd, a process: (pid:I,how:I,bytes:...). A
                          lock put, removed or asked about, at once: pid 0,
                          done; else what is in the way (pid -1: an open
                          file's, not a process's). last: infinity, to the
                          end. tmpfs, fatfs                              */
#define FS_IDENTITY 16 /* (fd:I) -> (file:I,version:I): which file it is,
                          and a number that is another after each write,
                          truncation or emptying. Neither is used again
                          while the service runs (one started again counts
                          anew). A service that does not answer it: its
                          files are not to be kept once closed            */
#define FS_LEND     17 /* (fd:I) -> I: another descriptor of the open file,
                          the pager's, to map it or read and write it for us */
#define FS_LENT     18 /* the pager's: (fd:I,hold:B) -> (pid:I,writable:B):
                          who lent it; hold: the file is mapped (FS_MAPPED)
                          while it is open. tmpfs, fatfs */
#define FS_STAT     19 /* (path:S,follow:B) -> ((mode:I,uid:I,gid:I),
                          (size:F,links:I,inode:I),(atime:F,mtime:F,ctime:F)) */
#define FS_FSTAT    20 /* (fd:I) -> the same */
#define FS_SET      21 /* ((fd:I,path:S,follow:B),((mode:I,uid:I,gid:I),
                          (atime:F,mtime:F))): -1 as it is, a date -2 now */
#define FS_LINK_    22 /* (from:S,to:S): another name of a file */
#define FS_SYMLINK  23 /* (text:S,path:S) */
#define FS_READLINK 24 /* (path:S) -> S. 19 to 24: ext2, tmpfs; FAT 19 to 21 */
#define FS_FINISH   25 /* () -> (): init's, before the power goes (ext2, FAT) */
#define FS_WAIT     27 /* (fds:L<(fd:I,want:I)>,block:B) -> L<I>: Ready of each, in
                           one request (poll); with block, answered once one has
                           some of its want, the caller giving up by freeing the
                           channel. tmpfs's pipes; the others: invalid (mynos-m3mx.26) */
#define FS_ACCESS   26 /* (path:S,what:I,pid:I) -> U: whether the caller may
                          (FS_A_*; 0: is it there), as open would say. pid: for
                          the system's programs, whether that process may */
#define FS_A_EXEC  1
#define FS_A_WRITE 2
#define FS_A_READ  4

/* how: FS_LK_SHARED or FS_LK_EXCLUSIVE, neither: removed; and */
#define FS_LK_SHARED    1
#define FS_LK_EXCLUSIVE 2
#define FS_LK_TEST      4  /* only asked: nothing is put */
#define FS_LK_PROCESS   8  /* the process's (F_SETLK), not the open file's */
#define FS_LK_FLOCK    16  /* flock's: a world of its own */

#define FS_CAN_READ  1
#define FS_CAN_WRITE 2
#define FS_HUNG_UP   4 /* a pipe: nobody at its other end */

/* Open flags */
#define FS_O_WRITE   1   /* open for writing (and reading) */
#define FS_O_CREAT   2   /* create it if missing */
#define FS_O_TRUNC   4   /* empty it */
#define FS_O_APPEND  8   /* every write at the end */
#define FS_O_EXCL   16   /* with FS_O_CREAT: fail (exists) if it is there */
#define FS_O_PIPE   32   /* tmpfs: the caller knows pipes (below) */
#define FS_O_MKPIPE 64   /* tmpfs, with FS_O_CREAT: make a pipe, not a file */
#define FS_O_LOOK  128   /* the library's, for a moment: its close leaves the process's locks */
#define FS_O_MAPPED 256  /* the caller understands "mapped" (FS_MAPPED) */
#define FS_O_KEEP   512  /* tmpfs, with FS_O_MKPIPE: a pipe that stays, and is listed, until it
                            is removed (mkfifo), not one that goes with its maker */
#define FS_O_NOREAD 1024 /* to write only: a file one may write and not read */
#define FS_O_BOTH   2048 /* tmpfs: a pipe open both ways (O_RDWR), its own other end */
/* with FS_O_CREAT, a new file's mode (0: 0644), for a service that knows
   FS_ACCESS */
#define FS_O_MODE(m)    ((((m) & 07777) | 010000) << 16)
#define FS_O_MODE_OF(f) ((f) >> 16)
/* A pipe (tmpfs): what is written waits there until it is read, by whoever
   reads; a Read waits for some (and answers "" once nobody has it open for
   writing), a Write while it holds FS_PIPE_MAX (and fails, broken_pipe,
   once nobody has it open for reading). Its descriptors are from
   FS_PIPE_FD on for a caller that knows pipes: a Read answers what there
   is; a Seek back (whence 1) gives back the last bytes read. Another
   caller (a program built before pipes) takes it for a file: a Read waits
   for all it asks for, or the end */
#define FS_PIPE_FD  100000
#define FS_PIPE_MAX 65536

/* errors: an Error reply's message starts with the name */
#define FS_OK         0
#define FS_NOT_FOUND  1
#define FS_TOO_MANY   2
#define FS_DENIED     3   /* the descriptor belongs to another client */
#define FS_NOT_OPEN   4
#define FS_INVALID    5
#define FS_READONLY   6   /* writing on a read-only file or service */
#define FS_NO_SPACE   7
#define FS_IS_DIR     8   /* opening or unlinking a directory */
#define FS_NOT_EMPTY  9
#define FS_EXISTS    10
#define FS_NOT_DIR   11
#define FS_BROKEN_PIPE 12 /* writing on a pipe nobody reads */
#define FS_LINK      14   /* a symbolic link on the way: "link: N TEXT", the first N
                             bytes of the path are a link that says TEXT */
#define FS_MAPPED    13   /* shared in processes' memory: ask the pager (FS_O_MAPPED) */

#define FS_IO        15   /* the disk did not answer, or said that it could not */

#define FS_NOT_OWNER 16   /* only a file's owner changes its mode, group, dates; only the
                             system its owner: EPERM */
#define FS_ERROR_NAMES { "ok", "not_found", "too_many", "denied", "not_open", \
                         "invalid", "read_only", "no_space", "is_dir",        \
                         "not_empty", "exists", "not_dir", "broken_pipe",     \
                         "mapped", "link", "io", "not_owner" }
#define FS_NERRORS 17

#endif
