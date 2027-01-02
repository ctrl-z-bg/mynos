# Mounting a stick or another machine

**What you get:** a USB stick's files at `/mnt/usb0` as soon as you put
it in; a folder of another computer (any with an SSH server: Linux, a
Mac, another MyNOS) at `/net/NAME`; a NAS's or a Windows machine's shared
folder (SMB) at `/net/NAME`, from Files' Network place; another MyNOS's disk at
`/net/NAME/disk`. Every program reads and writes them as its own files.

**What you need:**

- MyNOS from the branch `fs` of 2026-12-11 or later (the file system's
  mount table, doc/decisions/filesystem.md);
- for another computer: the package `nettools`, 1.12 or later (`pkg
  install nettools`), and an account there with a key or a password;
- for another MyNOS: the two paired as in [Using one MyNOS from
  another](remote-ipc.md), steps 1 to 4.

**How long:** five minutes.

The details are in the manual: 7.10 (mounts, namespaces), 9.9 (SSH),
13 (`mount`, `umount`, `df`). Why it works this way:
`doc/decisions/filesystem.md`.

## 1. A USB stick

Put it in (FAT16 or FAT32, as sticks come). A few seconds later:

```
mynos:/home/user$ mount
memrofs on / (ro)
tmpfs on /tmp
fatfs on /mnt/disk0
...
fatfs-usb0 on /mnt/usb0
mynos:/home/user$ ls /mnt/usb0
photos/
mynos:/home/user$ cp /mnt/usb0/photos/sea.jpg /home/user/
```

A second stick is `/mnt/usb1`. Take it out when nothing writes to it:
`/mnt/usb0` goes by itself.

## 2. A folder of another computer

Once, with a key: make one and put its public half on the other
computer, in `~/.ssh/authorized_keys` (manual 9.9). Or skip it: `sshfs`
asks for the password.

```
mynos:/home/user$ ssh-keygen
mynos:/home/user$ cat /etc/secrets/ssh/id_ed25519.pub
ssh-ed25519 AAAA... mynos
```

Then:

```
mynos:/home/user$ sshfs alice@192.168.1.20:projects work &
sshfs: /home/alice/projects at /net/work
mynos:/home/user$ ls /net/work
mynos:/home/user$ edit /net/work/notes.txt
```

`sshfs` serves the folder while it runs (hence the `&`). Its options are
ssh's: `-P` another port, `-i` another key. Without a folder after the
colon, the account's home.

## 2b. A NAS, or a Windows machine's shared folder

In Files, the place **Network**: the machines that share files on your
network are listed (a NAS, a Windows PC, a Samba server). Click one, then
a folder; give the user and the password if it asks. The folder is at
`/net/MACHINE-FOLDER` from then on, for every program.

From a terminal:

```
mynos:/home/user$ smbfs -l 192.168.1.100
dialect SMB 2.1
photos	disk
home	disk
mynos:/home/user$ smbfs -U alice //192.168.1.100/photos nas &
alice's password on 192.168.1.100:
smbfs: //192.168.1.100/photos (SMB 2.1, as alice) at /net/nas
mynos:/home/user$ ls /net/nas
```

`smbfs -u nas` unmounts it. A NAS that speaks only SMB1 (old ones) is
opened with SMB1, an old protocol with known weaknesses, used only then.

## 3. Unmount it

```
mynos:/home/user$ sshfs -u work
```

`/net/work` goes, and its `sshfs` ends. If the connection drops, the
folder goes by itself.

## 4. Another MyNOS's disk

With the two paired (`ipc trust`) and its `fatfs` exported:

```
mynos:/home/user$ ipc import pi400 fatfs
mynos:/home/user$ ls /net/pi400/disk/home/user
```

A trusted MyNOS that exports its `fatfs` comes there by itself, a few
seconds after its `ipcd` is heard (its announcements say what it
exports). `ipc unimport pi400 fatfs` takes it away; the imports in
`/etc/ipc/imports` come back at each start of `ipcd`. What the other
machine allows (read-only, mostly) is its export's (`/etc/ipc/exports`).
Its `/etc/secrets` is never there.

## 5. Check

- `mount` lists each one, `df -h` their sizes (another computer's is not
  known: 0).
- `ls /mnt`, `ls /net` show what is mounted.

## Trying it in QEMU

A stick, from QEMU's monitor, on a MyNOS with USB (`USB=1`, QEMU's
qemu-xhci); what follows `--` goes to QEMU:

```
you@computer:~/mynos$ USB=1 tools/run-demo.sh -- -monitor unix:/tmp/mon,server,nowait
```

and, in another terminal:

```
you@computer:~$ socat - UNIX-CONNECT:/tmp/mon
(qemu) drive_add 0 if=none,id=stick,file=stick.img,format=raw
(qemu) device_add usb-storage,bus=xhci.0,port=3,drive=stick,id=s
(qemu) device_del s
```

(`stick.img`: any FAT image, `mkfs.vfat -C stick.img 16384`.) Another
computer: the host itself, if it runs an SSH server, at `10.0.2.2`.

`tools/run-tests.sh` runs these steps: a stick put in, read and taken
out (lane j, `sec_usb`, on aarch64); `sshfs` of the machine on itself,
a file written through it and read back, `sshfs -u` (lane b, `sec_ipc`);
`ipc import self fatfs` read at `/net/self/disk` (lane b). If this guide
stops working, the suite says so.

## If something does not work

| You see | What to do |
|---|---|
| no `/mnt/usb0` | `log` says what the drive is: `umsd: usb0: ...`; a stick that is not FAT, exFAT, ext2, NTFS or ext4 is not mounted. NTFS and ext4 are read only. A stick put in before MyNOS started, with no other disk, is MyNOS's disk itself, `/mnt/disk0` |
| `sshfs: no command sshfs` | `pkg install nettools` (1.12) |
| `sshfs: ... Permission denied` | the key is not in the other's `authorized_keys`, or the password is wrong |
| `sshfs: not a folder there` | the path after the colon is a file, or does not exist |
| `ls /net/pi400/disk` says `No such file or directory` | `ipc imports`: is `pi400/fatfs` there? `ipc peers`: is pi400 `trusted, connected`? |
| `read_only` writing to `/net/pi400/disk` | the Pi exports `fatfs read-only` |
| `denied` from a program of an agent's task | a task sees only its folder: see [An agent in its fence](agent-fence.md) |
