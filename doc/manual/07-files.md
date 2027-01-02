# 7. Files and disks

MyNOS keeps files in three places: the RAM disk, a disk in memory, and
the hard disk. They look like one tree of directories, Unix's, but each
is served by a different program and behaves differently. This chapter
explains what each is for, how to name files and move among them, how
`sh` sends a program's output to a file or to another program, and what
is still there after the machine restarts.

## 7.1 Three places

```
  /                  the RAM disk         memrofs   read-only
  ├── edit.byte
  ├── sh.byte
  ├── ...
  ├── tmp/           in memory            tmpfs     writable, lost at shutdown
  │   └── notes.txt
  ├── home/user/     your files     ┐
  │   └── notes/todo.txt            │
  ├── etc/           configuration  │
  │   └── secrets/   keys, passwords│     the hard disk   fatfs   writable, kept
  ├── var/           programs' state│
  ├── usr/local/     what pkg installs
  └── mnt/disk0/     the whole disk ┘
```

| | `/` | `/tmp` | `/home/user`, `/etc`, `/var`, `/usr/local` |
|---|---|---|---|
| What it is | the system RAM disk | a disk in memory | folders of the hard disk (`system/disk.img`) |
| Served by | `memrofs` (C) | `tmpfs` (OCaml) | `fatfs` (OCaml), over `ata` (OCaml) |
| Writable | no | yes | yes |
| Directories | a few (`/etc`) | yes | yes |
| After a restart | the same (it is the system) | empty | as you left it |
| Size | the system's files | as much as memory allows | the disk's, 256 MB |

The disk's folders are the Unix names: `/home/user` is yours, `/etc`
holds the configuration (`/etc/secrets` its keys and passwords),
`/var` what programs keep for themselves (traces, the hardware's
description, the swap file), `/usr/local` what `pkg` installs. The
whole disk is `/mnt/disk0`; which folder goes where is written in
`/etc/fstab` (7.10).

## 7.2 `/`: the RAM disk

The RAM disk holds the system: `init` and its list `init.rc`, the
services, the shells, the programs, the OCaml compiler with its
libraries, fonts and certificates. It is loaded with the kernel at every
start, and nobody can change it while MyNOS runs:

```
  mynos:/home/user$ echo hi > /x.txt
  sh: /x.txt: Read-only file system
```

`ls /` lists its files, its folder `etc/`, and the places where the
other services are mounted: `tmp/`, `home/`, `var/`, `usr/`, `mnt/`. One file is older
than the rest: `AUTOEXEC.BAT`, the test file of the RAM disk in 2002.

## 7.3 `/tmp`: a disk in memory

`/tmp` is for files you need only for a while: what a program writes
before another reads it, a test, a copy. It is fast, and it is emptied
when the machine stops or restarts. It has folders, as the disk has.
`sh` itself uses it for pipes (7.8).

## 7.4 `/home/user` and the hard disk

`/home/user` is the place for your work (`/home/NAME`, if you gave a name at the
first start: 6.14). It is a folder of the hard
disk, a FAT32 file system, the kind used by memory cards and by MS-DOS
and Windows, on the disk image of chapter 5; so are `/etc`, `/var` and
`/usr/local`. It has directories, and long names with spaces and lower
case:

```
  mynos:/home/user$ echo fine > "A rather long file name.txt"
  mynos:/home/user$ ls
  A rather long file name.txt
  README.TXT
```

As on any FAT disk, names are compared without regard to case:
`readme.txt` and `README.TXT` are the same file.

MyNOS keeps a few files of yours there, with names starting with a
dot, which `ls` does not show: `.sh_history` and `.history` (6.7),
`.display`. The machine's own are in `/etc`: the keyboard layout
(`/etc/keymap`, 6.5), the network's addresses, and in `/etc/secrets`
the language model's key (`llm.env`, 5.7). `/home/user` is your **home
directory**: `cd` without a directory goes there. MyNOS's
web server, `httpd`, shows the files of `/var/www` to a browser
(chapter 9).

**The drivers' switches** are files of `/etc/drivers`: a name turns something
of a driver on or off, for a machine that needs it (`noradeon`, the
firmware's picture kept on a Radeon; `igfxwindows`; `athnoht`...). They are
the machine's, so an administrator makes them: `mkdir /etc/drivers`, then
`touch /etc/drivers/noradeon`, and `rm` to go back; the Settings window
has the display's. They are read when the driver, the graphical session or
the network starts. On a disk from before they may be in the first user's
home: they still count there, if `/etc/drivers` has none of that name, and
the log says where to move them.

One switch guards a disk: **a PC's own SATA disk** (`ahci0`, often another
system's) is read only, unless `/etc/drivers/ahciwrite` names it by its
serial number, a line of the file for each disk that may be written. The
same holds for a SATA disk in IDE mode, or an old IDE disk (`ata0`): its
driver reads the same file. The
serial is in the log (`log | grep ahcid`, or `log | grep ata:`):

```
echo S4EWNX0R123456 > /etc/drivers/ahciwrite
```

Only `/etc/drivers` counts for this one, and `rm` makes the disk read only
again at once. An installer stick made for one machine does not write
another's disk: its serial is not in the file.

## 7.5 Paths and the current directory

A file is named by its **path**. A path that starts with `/` is
**absolute**: it starts at the root. Any other path is **relative**: it
starts at the current directory, which the prompt shows.

```
  mynos:/home/user$ cd /home/user
  mynos:/home/user$ mkdir notes
  mynos:/home/user$ cd notes
  mynos:/home/user/notes$ pwd
  /home/user/notes
  mynos:/home/user/notes$ cd ..
  mynos:/home/user$ cd
  mynos:/home/user$
```

`.` is the current directory and `..` the one above it. Every program
starts in the directory `sh` is in, and gets it in its environment
(`PWD`).

Inside `/tmp` or `/home/user`, a path may be at most 255 characters long,
counted from the service's own root: `/home/user/notes/todo.txt` counts
`home/user/notes/todo.txt`, the path on the disk. A longer one is refused with `Filename too long`.

## 7.6 Working with files

A short session, step by step, in `/home/user`:

```
  mynos:/home/user$ cd notes
  mynos:/home/user/notes$ echo first line > todo.txt
  mynos:/home/user/notes$ echo second line >> todo.txt
  mynos:/home/user/notes$ cat todo.txt
  first line
  second line
  mynos:/home/user/notes$ ls -l
-rw-r--r--  1      23 2026-12-24 09:30  todo.txt
  mynos:/home/user/notes$ cp todo.txt /tmp
  mynos:/home/user/notes$ mv /tmp/todo.txt /home/user/notes/copy.txt
  mynos:/home/user/notes$ rm copy.txt
```

| Command | What it does |
|---|---|
| `ls [-l] [-a] [PATH...]` | list a directory (`-l`: permissions, how many names, size (`dir` for a directory, `24K` for 24 kilobytes), the date of the last change (UTC), and where a symbolic link leads; `-a`: hidden files too, such as `.sh_history`; on the terminal, directories in blue and programs in green) |
| `cat FILE...` | print files, one after the other |
| `cp [-r] FROM TO` | copy a file; with `-r` a directory and what is in it; `TO` may be a directory |
| `mv FROM TO` | rename or move a file; `TO` may be a directory |
| `rm FILE...` | remove files |
| `mkdir DIR...`, `rmdir DIR...` | make, remove directories (`rmdir`: only empty ones) |
| `touch [-d DATE] FILE...` | make an empty file, or give one that is there the date of now, or `DATE` (`2026-12-24 09:30`) |

`cp` and `mv` take one file or directory at a time. `mv` from one place to another, from `/tmp` to `/home/user`
for example, copies the file and removes the original, since the two
places are two different services.

**Links.** On an ext2 drive and in `/tmp` a file can have a second name,
and a name can be a *symbolic link*, which says where to go on: `ln FILE
NAME` and `ln -s PLACE NAME`, in the package `utils`, with `chmod` and
`stat`. FAT, the system's disk, has neither.

```
  mynos:/tmp$ ln -s /home/user/notes n
  mynos:/tmp$ ls -l
lrwxrwxrwx  1      16 2026-12-24 09:31  n -> /home/user/notes
  mynos:/tmp$ cat n/todo.txt
```

What goes through whole directories (`cp -r`, `find`, `du`, `grep -r`,
Files when it copies or deletes) does not follow a link it meets: it copies
or removes the link, and leaves the place it leads to. The web server does
not follow one either.

**Permissions** (`chmod`) count where MyNOS's own disk is ext2: a file is read and
changed by who its owner, group and mode say, as on Unix. Your home is private, 0700;
`chmod 711 ~` and a `chmod 644` on a file let another user read that one. An
administrator changes what is the system's without `sudo`. A program runs without its x
too. On a FAT disk, and in `/tmp`, what keeps people apart is where a file is: each
home is its user's (6.14); on other ext2 drives permissions are shown and stop nobody.
FAT keeps one of them, whether a file may be written. **Dates**: ext2 and
`/tmp` keep the last change and the last reading that a program sets; FAT
the last change, by two seconds, and the day of the last reading; exFAT
both, and, as FAT, whether a file may be written.

**Changing only the case of a name.** `mv Notes.txt notes.txt` on
`/home/user` renames the file: the names are the same file to FAT, and the
new spelling replaces the old one. (Until November 2026 this lost the
file: mynos-qaw.)

**Patterns.** In a word without quotes, `*` stands for any characters
and `?` for one, and the word is replaced by the names that match, in
order:

```
  mynos:/home/user/notes$ ls *.txt
  todo.txt
  mynos:/home/user/notes$ cat t*
  first line
  second line
```

A pattern that matches nothing stays as it is (`echo *.ml` prints
`*.ml`). Patterns match the names of one directory: `/home/user/*/x` is not
expanded. Names starting with a dot match only a pattern that starts
with a dot.

## 7.7 Redirections

A command normally reads the keyboard and writes on the screen. `sh` can
connect it to files instead:

| Form | Effect |
|---|---|
| `COMMAND > FILE` | its output goes to FILE, which is made empty first |
| `COMMAND >> FILE` | its output is added at the end of FILE |
| `COMMAND < FILE` | it reads FILE instead of the keyboard |

They work for built-in commands and for programs alike:

```
  mynos:/home/user$ hello > /tmp/h.txt
  mynos:/home/user$ cat < /home/user/notes/todo.txt
  first line
  second line
  mynos:/home/user$ echo "1 + 2;;" > /tmp/s.ml
  mynos:/home/user$ ocaml < /tmp/s.ml
  ...
  # - : int = 3
```

To write a file by typing it, use `cat` with only an output, type the
lines, and end with **Ctrl-D** at the start of a line:

```
  mynos:/home/user$ cat > /tmp/typed.txt
  line one
  line two
  (Ctrl-D)
  mynos:/home/user$
```

`2> FILE` is for the error messages, `2>&1` sends them where the output
goes, and what goes to `/dev/null` is lost (chapter 13, 13.2).

**How it works.** A MyNOS program does not inherit open files from the
program that started it, as a Unix program does. `sh` puts the names of
the files in the program's environment instead (`MYNOS_STDIN`,
`MYNOS_STDOUT`), and the MyNOS library in the program opens them the
first time the program reads its input or writes its output.

## 7.8 Pipes

A **pipe**, `|`, sends the output of one command to the input of the
next:

```
  mynos:/home/user$ ls / | cat > /tmp/list.txt
  mynos:/home/user$ cat /tmp/list.txt | cat | cat
```

The commands of a pipe run **at the same time**, each taking what the one
before it writes as it comes:

```
  mynos:/home/user$ log -f | grep netd
```

shows each new message of `netd`'s until Ctrl-C (`grep` is in the package
`utils`). When a command has read enough, those before it end: `cat
/home/user/big.txt | head -n 1` does not read the whole file. `$?` is the last
command's status. Ctrl-Z stops them all, and `&` after a pipe leaves them
all in the background.

**How it works.** Between two commands there is a *pipe* of `tmpfs`'s, the
service behind `/tmp`: a name that holds up to 64 KB, whose reads wait for
its writes. `sh` gives its name to the two programs as it gives a file's,
and closes each end when the program that uses it has ended. Nothing in
the kernel knows about pipes (appendix E, E.7).

## 7.9 What survives a restart

| What | After `shutdown -r`, or a new `tools/run-demo.sh` |
|---|---|
| files in `/home/user`, `/etc`, `/var`, `/usr/local` | kept (the disk's) |
| `sh`'s history, the console's history, the keyboard layout | kept (in `/home/user` and `/etc`) |
| files in `/tmp` | gone |
| variables set with `export`, the current directory | gone (they live in the running `sh`) |
| programs left running with `&` | gone |
| the files of `/` | the same as before: they are the system |

To see it for yourself:

```
  mynos:/home/user$ echo tmp > /tmp/keep.txt; echo disk > /home/user/keep.txt
  mynos:/home/user$ shutdown -r
  ...
  mynos:/home/user$ cat /tmp/keep.txt /home/user/keep.txt
  sh: cat: /tmp/keep.txt: No such file or directory
  disk
```

`fatfs` writes every change to the disk at once, so a file is safe on
`/home/user` as soon as the command that wrote it has ended.

> **THE MyNOS FACTOR — A file is whatever a process gives you over IPC.**
> The kernel of MyNOS knows nothing about files. When a program opens
> `/home/user/notes/todo.txt`, the MyNOS library inside it looks at the path
> in its mount table (7.10), finds `/home` there, the disk's folder
> `home`, and sends a message, "open `home/user/notes/todo.txt`", to the
> process registered as `fatfs`; `fatfs` asks the service `ata0` for the
> disk's sectors, and `ata` reads them from the controller. For `/tmp`
> the message goes to `tmpfs`, which keeps files in an OCaml hash table;
> for anything else, to `memrofs`. Three programs, written in two
> languages, store files in three different ways, and `cat` cannot tell
> them apart: to it, a file is whatever answers the file protocol. Kill
> `fatfs` and `init` starts it again; the next `ls /home/user` finds the new
> one by its name.
>
> ```
>   cat ──"open home/user/notes/todo.txt"──► fatfs ──"read sectors"──► ata ──► disk
>    │                                        (OCaml)                  (OCaml)
>    └──"open notes.txt"────────────────────► tmpfs   (for /tmp/notes.txt)
> ```

## 7.10 Mounts: what is where

Which service holds a path is not written into the programs: it is a
**mount table**, kept by the service `mountd`, which `init` starts
before anything else. At boot `mountd` reads `/etc/fstab`, on the RAM
disk:

```
  memrofs  /           ro
  tmpfs    /tmp
  fatfs    /mnt/disk0
  bind /mnt/disk0/etc    /etc
  bind /mnt/disk0/home   /home
  bind /mnt/disk0/var    /var
  bind /mnt/disk0/local  /usr/local
```

Once read, the disk's `etc` takes `/etc`'s place, so the file is no
longer there; to read it, mount the RAM disk somewhere else:
`mount -r memrofs /system; cat /system/etc/fstab`.

Each line is a file service and where it goes, `ro` if read-only; a line
`bind FROM TO` makes `TO` what `FROM` is. Any service that speaks the
file protocol can be mounted, while MyNOS runs:

```
  mynos:/home/user$ mount
  memrofs on / (ro)
  tmpfs on /tmp
  fatfs on /mnt/disk0
  fatfs:etc on /etc
  fatfs:home on /home
  fatfs:var on /var
  fatfs:local on /usr/local
  mynos:/home/user$ mount -r memrofs /system
  mynos:/home/user$ ls /system/etc
  fstab
  mynos:/home/user$ umount /system
  mynos:/home/user$ bind /home/user/notes /n
  mynos:/home/user$ cat /n/todo.txt
  mynos:/home/user$ df -h
  Service         Size      Used      Free  Use%  Mounted on
  memrofs        54.1M     54.1M         0  100%  /
  ...
```

| Command | What it does |
|---|---|
| `mount` | the table |
| `mount [-r] SERVICE PATH` | the service's files at `PATH` (`-r`: read-only) |
| `umount PATH` | no longer there |
| `eject [DRIVE]` | a stick written, unmounted and let go, to be taken out |
| `bind [-r] FROM TO` | `TO` shows what `FROM` is: a folder at another path |
| `df [-h]` | each mounted service: size, used, free |
| `ns` | this shell's namespace: its number and its table |
| `ns new [COMMAND]` | a namespace of its own for `COMMAND` (a shell without one) |

**Namespaces.** Every process has a namespace, its parent's; the
system's is number 0. `mount`, `umount` and `bind` change the table of
the namespace they run in, for every process in it. `ns new` gives a
command a copy of its own: what is mounted or bound in it stays there,
and so do the services registered in it, which programs outside it do
not see:

```
  mynos:/home/user$ ns new
  ns: namespace 1 (exit: back to the one before)
  mynos:/home/user$ bind /home/user/notes /tmp
  mynos:/home/user$ ls /tmp                   (the notes: only in here)
  mynos:/home/user$ exit
  mynos:/home/user$ ls /tmp                   (the memory disk again)
```

This is how an agent will get only the folders it needs
(`doc/decisions/filesystem.md`).

**Confined.** `ns -p PROFILE NAME=VALUE... COMMAND` runs a command in a
namespace made from a profile (`/etc/profiles`), a fence the file
services keep too: a program that asks fatfs for a file by name, not by
path, gets only what the namespace shows. agentd's tasks run so
(profile `task`: their folder `~/agents/task-N` read-write, the
system and `/etc` read-only); a `mount` or a `bind` there is asked of
you (`approve`, the Approvals window, Telegram). The other services too
are only those the profile names (`service NAME`): the clipboard, the
power, the display are not there, and the kernel refuses their ports. A
line of `/etc/fences`, `task clipboard`, adds one; the profile
`task-offline` is `task` without the network.

```
  mynos:/home/user$ ns -p task PROJECT=/home/user/proj cat /home/user/notes.txt
  sh: cat: /home/user/notes.txt: No such file or directory
```

**Keys and passwords** are in `/etc/secrets`, kept by `secretsd`: each
file goes to the programs its rules name (`llm.env` to `llmd`, `ssh/` to
`ssh` and `sshd`...) and the console's shell; to a confined program,
only if you say yes. `/etc/secrets/rules` changes the rules.

**Every service a folder.** `/svc` shows the typed services: each its
description, `schema.json`, and a file for each question it answers
without arguments (`cat /svc/pistat/status`). The question is asked when
the file is read, not by `ls -l` or `find` (as `/proc` on Unix: its size
is 0 until then).

**Every process a folder.** `/proc` is Unix's, for the programs that read
it (BusyBox's `ps`, `top`, `pidof`, `free`): `/proc/PID/stat`, `status`,
`comm` and `cmdline` (the arguments it was started with), `/proc/self`,
and `uptime`, `meminfo`, `stat`, `loadavg`, `mounts`. Any program may
read any other's arguments, as on Unix, so a password is not to be
given as one. A confined program sees the arguments of its own
namespace's processes only (`doc/decisions/proc.md`).

**Mounted while running.** A USB stick (or a second card) put in while
MyNOS runs is mounted at `/mnt/usb0` (`usb1`... for the next ones) by a
`fatfs` of its own, which the disk's `fatfs` starts when it sees the
drive; taken out, it is unmounted. Sticks and disks formatted as FAT, as
exFAT (most of those over 32 GB) and as ext2 are read and written. One formatted
as NTFS (Windows' external disks) or ext4 (Linux's) is read only: copy your files off it. Before you take it out, `eject usb0`
(or the Eject button in Files): everything is written, the folder goes, and
the drive is let go; it comes back when it is plugged in again. While a
program has a file open there it is refused, and says which program.
`eject` alone lists the drives. Another machine's folder comes at
`/net/NAME` with `sshfs` (package `nettools`), and a shared folder of a
NAS or of a Windows machine (SMB) with `smbfs`, which Files' Network
place starts for you (10.9):

```
  mynos:/home/user$ ls /mnt/usb0
  photos/
  mynos:/home/user$ eject usb0
  usb0 can be taken out
  mynos:/home/user$ sshfs alice@example.org:projects work &
  mynos:/home/user$ cat /net/work/notes.txt
  mynos:/home/user$ smbfs -l 192.168.1.100
  mynos:/home/user$ smbfs -U alice //192.168.1.100/photos nas &
  mynos:/home/user$ ls /net/nas
```

`smbfs -l HOST` lists a machine's shared folders; `smbfs -u NAME`
unmounts one. The password: asked on the terminal, or the one Files
kept (`/etc/secrets/smb/`).

