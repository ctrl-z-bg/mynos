# Pantheon, first experiment (mynos-6qs2.1)

A PDP-11/45 with Unix V7 (1979) as a typed service: a command and a text in,
what the command printed out.

```
$ echo ken and dennis wrote this | pantheon unix-v7 'pr -h MyNOS'
$ echo the quick brwn fox | pantheon unix-v7 spell
brwn
```

An experiment, not a package yet: nothing here is built or published by the
system's builds.

| File | |
|---|---|
| `pantheon.mli`, `pantheon.ml` | pantheon/1: `machines`, `run {machine; command; input; limit}` -> `{status; output; errors; seconds}`. It describes itself, as every typed service |
| `pantheond.ml` | the service |
| `pantheon_main.ml` | the command `pantheon` |
| `job.c` | V7's side, compiled by V7's own `cc` |
| `prepare.simh` | makes the machine ready, by simh alone: 1 s, V7's start and `cc` included |
| `simh-build.sh` | simh's pdp11 alone |

## What it answers

- **Start, and answer.** V7 starts once, in the preparation (1 s in all). A
  request starts from the machine saved ready: 0.18 s on MyNOS x86-64 under
  KVM, everything included; 0.35 s for a file of 270 KB. On Linux 0.10 s. As it
  comes, simh takes 0.97 s only to start: it measures the host's speed.
- **The end of a command** is not guessed from a prompt: there is no console.
  The machine's second disk is a file with the request; `job`, inside V7,
  reads it, starts `sh`, waits for it (`wait`), and writes the output, the
  errors and the exit status on the same disk, byte by byte. Its last word on
  the console only stops simh. A command that writes that word itself, on
  `/dev/console`, gets an error, not a false answer.
- **A clean machine** each time: simh's `restore` of the saved state (387 KB)
  and a copy of the system's disk (10 MB), both thrown away after. Sixteen at
  once on Linux: 0.38 s. pantheond does one at a time, for now.
- **Limits.** 400 KB for command and text (V7's disk has 594 free); a time
  limit, 10 s unless asked; V7's clock says 22 September 1988, when the
  state was saved. Its `restore` wants the processor's model set before it, and
  `-f`, or the disks are not attached: V7 then panics.
- **Safety.** simh's own prompt reads the host's files (`ls`, `!`): a request must
  never reach it. Here nothing of a request is typed anywhere, simh's
  commands are a file of the service's, and end with `exit`.

## Licences, read at their source (2026-12-30)

- open-simh: MIT-like, `LICENSE.txt` in its source.
- Unix V7: Caldera International's letter of 23 January 2002 (`AncientUnix.pdf`,
  in the kit): use, change and distribution of the 16-bit versions 1 to 7,
  source and binary, with its notice kept.
- The disk: `http://simh.trailing-edge.com/kits/uv7swre.zip`, 3204581 bytes,
  sha256 `849138fba585723dff7c346d4f5ab3eb3b19dfafcd073ce877cbc099349eb8b6`; in it `unix_v7_rl.dsk`,
  sha256 `235426852d2fdc2b7b3432f46bb2174d579a6e730f84d66f1464a2ae564a1c81`. It has files of others
  too (Freie Universitaet Berlin's, for one), so it is to be fetched by who
  uses it, not given by us. No image is in this repository.

## One more machine

- **Multics**, on `dps8m` 3.0.1 (pkgsrc `emulators/dps8m`, ICU licence): needs
  `devel/libuv`, not tried on MyNOS. Multics's sources are under a licence of MIT
  and Bull that lets use, copy and change them, with its notice (read at
  web.mit.edu/multics-history); the ready disk images' own terms are still to be read.
- **MVS 3.8j**, on `hercules` 3.13 (pkgsrc `emulators/hercules`, QPL): needs
  only libiconv, libltdl and threads. pkgsrc's `hercules-images` is OS/MFT, not MVS;
  the terms of an MVS image are still to be read.
- What changes with the machine is only how a job goes in and comes out: MVS
  has it by nature (a card reader's file, a printer's file). Multics has no
  such pair ready: its side is the larger work. Neither is measured.
