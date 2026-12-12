# Moving a MyNOS to the new hierarchy

**What you get:** a MyNOS whose files are where Unix keeps them: the
system in `/bin`, `/sbin`, `/lib/ocaml`, `/share`; the configuration in
`/etc`, the keys in `/etc/secrets`, your files in `/home/user`, the
programs' state in `/var`, the packages in `/usr/local`; no more
`/disk`. Your disks and cards keep everything they hold, moved to the
new places, and your packages come again built for them.

**What you need:**

- the tree updated to a commit with the new hierarchy (the branch `next`
  from the file system's merge on, 2026-12-12; `main` after it);
- the dev container (`tools/in-container.sh dev`), as for any build; or,
  for a Raspberry Pi's card, a card reader on a computer whose desktop
  mounts it;
- the disks and cards you used before: the developer's demo disks
  (`system/disk.img`, `build/x86_64/tree/system/disk.img`,
  `build/aarch64/tree/system/disk.img`, in each worktree you run demos
  from) and the Pis' cards.

**How long:** the builds (half an hour for the three), then a minute a
disk.

Why the hierarchy changed and where each old file goes:
`doc/decisions/filesystem.md`, "Step 2: where each file goes" and "The
RAM disk in folders". The manual: 7.1-7.4 (the files), 7.10 (mounts).

## 1. Update and build

```
git pull
tools/build-all.sh
tools/build-x86_64.sh
tools/build-aarch64.sh
```

From here on a MyNOS of this tree does not read an old disk's files
(`/etc` is empty, `pkg` finds no packages): convert each disk before
you use it (step 2), or let the build make a new one (remove
`system/disk.img`: an empty disk is made, with the new folders).

## 2. Convert each disk image

Copy it first, then convert it:

```
cp system/disk.img system/disk.img.before
tools/in-container.sh dev tools/disk-convert.sh system/disk.img
```

It says what it moves:

```
disk-convert.sh: system/disk.img: the old /disk's files to etc, home/user, var, local
  bin -> local/bin
  pkg -> local/pkg
  ssh -> etc/secrets/ssh
  llm.env -> etc/secrets/llm.env
  .history -> home/user/.history
  Music -> home/user/Music
  ...
  local/bin/2048: its /disk paths made the new ones
disk-convert.sh: done (then, on the MyNOS: pkg upgrade)
```

The same for `build/x86_64/tree/system/disk.img` and
`build/aarch64/tree/system/disk.img`, and in each other worktree. Run it
again on a disk: `nothing to do`.

## 3. Convert a Raspberry Pi's card

Put the card in a reader; the desktop mounts its partition (MYNOS) at
`/run/media/$USER/MYNOS`. Convert it there, then bring its kernel up to
date:

```
tools/disk-convert.sh /run/media/$USER/MYNOS
tools/make-sd-raspi.sh /run/media/$USER/MYNOS
```

The Pi's boot files (`bootcode.bin`, `start*.elf`, `fixup*.dat`,
`config.txt`, `kernel8.img`, the `.dtb` files, `overlays`, `mynos.mod`)
stay where the firmware looks for them. Eject the card, put it back in
the Pi.

## 4. On each MyNOS: the packages again

Boot it, then:

```
mynos:/home/user$ pkg upgrade
```

`pkg` reads the index of generation 2.1 (`index-2.1.json`), whose
packages are built for the new places, and installs each of yours again.
A native package of 2.0 (dosbox, scummvm, qemacs, the native ariadne,
msx, zxspectrum, camlboy) cannot run on 2.1 (its programs carry the old
fixed mount table): `pkg upgrade` takes its 2.1 build where there is one;
`pkg list -i` says which stay.

## How to check

```
mynos:/home/user$ ls /
bin/ dev/ etc/ home/ lib/ mnt/ net/ sbin/ share/ svc/ tmp/ usr/ var/
mynos:/home/user$ ls /home/user          # your files
mynos:/home/user$ ls /etc /etc/secrets   # your settings, your keys
mynos:/home/user$ pkg upgrade
pkg: every installed package is the index's
```

`tests/diskconvert/run.sh` runs steps 2 and 3 on made-up disks (an
image, a Pi's card, a mounted card).

## When it does not work

- **`... stays: ... is there already`.** The new place had a file
  already (made by the new MyNOS before the conversion). Both are on the
  disk: move the old one by hand on MyNOS, `mv /mnt/disk0/NAME
  /home/user/NAME`, or remove the one you do not want.
- **MyNOS starts, but `/etc` is empty and `pkg list -i` lists
  nothing.** The disk was not converted: step 2 or 3.
- **A Pi does not start from its card.** Its boot files must be at the
  card's root: look with the card in the reader; `tools/make-sd-raspi.sh
  DIR` puts back the kernel, the modules and any missing firmware.
- **`pkg: NAME ... is native code for MyNOS 2.0, which MyNOS 2.1 and
  later do not run`.** No 2.1 build of it yet: `pkg remove NAME`, or
  wait for its 2.1 build.
- **A program says a file of `/disk/...` is missing.** A package of 2.0
  still installed: `pkg upgrade`; if it stays, it has no 2.1 build yet.
