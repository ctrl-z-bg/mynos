# Process groups and sessions: two numbers in the kernel

2026-12-23 (mynos-tlvd, part 3). Status: being implemented, branch `groups`.

## What was there

MyNOS's own job control has no groups: a job is a program and its
descendants (console.md, 4). It is enough for its shell, not for a Unix one
(bash, dash with `-m`, what QEmacs or a terminal multiplexer start), which
asks for `setpgid`, `setsid`, `tcsetpgrp`, `kill(-group)`, `waitpid(-group)`.
And descendants are not always enough: a program whose parent has ended is
nobody's descendant any more, and Ctrl-C misses it.

## The decision

### 1. The kernel keeps two numbers and has no policy

A process has a group and a session, as it has a namespace: numbers that
`fork`, spawn and `exec` carry along. Only the kernel can: whoever kept them
outside would learn of a new process after it runs. One native call, `group`
(50), reads them and changes them by POSIX's rules (its own or a child's, in
one session, not a session's leader's). `wait4` takes a group. A pid that
still names a group or a session is not given again.

It sends no signal to a group, and knows of no terminal and no foreground.

### 2. A signal to a group is libmynos's

As to a program and its descendants already: the processes are listed and
each is sent the signal (call 46, with its rules). `mynos_signalTree` takes
`-group`, so whoever signals a job signals either kind.

### 3. The foreground is the console's

The console keeps it already. `foreground` of console/1 takes `-group`
beside a pid: `tcsetpgrp`. A new request, `front`, says who it is:
`tcgetpgrp`, which bash asks before anything else (of a program that MyNOS's
shell put in front, its group). A console from before has no `front`, and
both say ENOTTY.

A group stays in front when its keys' signals are sent, Ctrl-Z's too: its
shell takes the terminal back. A read by a program behind it is held, and its
group sent SIGTTIN: brought in front (`fg`) the read goes on, nothing to ask
again. One that ignores SIGTTIN waits, where Linux says EIO.

### 4. The system's group

What nobody put in a group is in the first one, 1, init's. A signal to it is
refused by libmynos: `kill(0, ...)` in such a program would reach the whole
system. MyNOS's shell makes no groups: it could number a job only after the
program has started, which might have asked already, and a Unix shell makes
its own. Its job control stays as it is.

## Tried

dash 0.5.12, not a line changed, in a pseudo-terminal: Ctrl-Z, `jobs`, `bg`,
`fg`, Ctrl-C (one program, a pipeline), a job behind that reads, `wait`
(x86-64, 2026-12-23).

The same on the text console and in a Terminal window. In the suite:
`posix --x-shell` (tests/posix), a small shell of its own, in a
pseudo-terminal and on the text console.

## Left out

- Ctrl-C at such a shell's own prompt, when its handler jumps out
  (`longjmp`), as dash's does: a handler runs in the signal thread
  (signals.md), and dash ends there. mynos-84sp.
- sshd's console: its package runs on MyNOS 2.0 too, whose runtime has no
  call for groups. `tcsetpgrp` says ENOTTY there, and a shell goes on
  without job control.
- Orphaned groups (SIGHUP and SIGCONT to a stopped group whose shell ended).
- `EACCES` for a child that has already become another program: a program
  spawned is another from its start.
