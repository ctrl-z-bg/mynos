# Pseudo-terminals: a console served by the program

2026-12-23 (mynos-67e9).

## What was there

A terminal in MyNOS is a console service: `consoled`, or the one a Terminal
window, a session of `sshd` or Studio's runner registers and names to its
program in `MYNOS_CONSOLE` (console.md, terminal.md). C programs ask for the
same in POSIX's words: `openpty`, `forkpty`, `posix_openpt`. posix.md left
them out; the owner asked for them.

## The decision

### 1. libmynos's, over the same protocol

No service, nothing in the kernel. `/dev/pts/N` is the console service
`ptsN`, and the program that has the master serves it (`pty.c`): a thread for
each pty, with the lines, the echo, Ctrl-C and Ctrl-Z of `sshd`'s console.
What the slave's programs write is read from the master, what is written to
the master are their keys. N is unique in the system because the registry's
names are, so any program opens `/dev/pts/N` by its path. A program of
MyNOS's own, the shell too, finds there the console it knows.

### 2. The slave is every program's, the master its users'

The slave's side (`pts.c`, about 10 KB with the event descriptors it uses) is
in all C programs, as any may be given such a path. The master's is linked by
those that call one of its functions. A program that opens `/dev/ptmx` by its
name and calls none of them has none: ENOENT.

### 3. A slave on 0, 1 or 2 is the program's console

`execve` and `posix_spawn` say it as they say any console, in
`MYNOS_CONSOLE`, whatever an environment kept from before says. `TIOCSCTTY`
(`login_tty`, `forkpty`) makes it the process's own.

### 4. The end is looked for

console/1 has no word for closing a terminal. The master looks ten times a
second whether the programs that used the slave, and those they started, have
ended; its reads then answer EIO, as on Linux. The master closed, or its
program gone, the slave's reads say the end, and the programs in it get
SIGHUP when it is closed.

## What is not as on Linux

- A program that closes its terminal and goes on (a daemon) keeps the
  master from its end.
- After `fork` the child has the slaves, not the masters: their threads are
  the parent's. A master is not kept over `execve`.
- `setsid` answers yes and does nothing, until there are sessions
  (mynos-tlvd). `tcsetpgrp` is not answered: the program in the foreground is
  the one started in the terminal, or the one MyNOS's shell says.
- `TIOCSWINSZ` is the master's; on a slave, only in the master's program.
- The settings of a program just started are a new terminal's in
  `tcgetattr`, though the terminal has those last set.

## Tried

`tests/posix` (lines, raw keys, Ctrl-C, both ends closed, 300000 bytes read
slower than written, the shell in one), on the three architectures; and the
real QEMU 11.2.0, no patch for it, with `-serial pty -monitor pty`: another
program opened both by the paths QEMU prints, read SeaBIOS's text on one and
gave commands on the other (x86-64).
