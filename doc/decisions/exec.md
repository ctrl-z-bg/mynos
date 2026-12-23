# execve: a process becomes another program

2026-12-23 (mynos-tlvd, first part). Built, on the three architectures.

## What was asked

MyNOS had `fork` and `spawn`, and no `execve`: a program that forks and
executes failed there. `posix_spawn`, `popen` and `system` stand for it in
most programs; QuickJS-ng's own test asked for the thing itself.

## The decision

### 1. The kernel exchanges two bodies

`exec` (native 49) makes a whole new process of the image, as `spawn` does
and with the same code, one that does not run and that nobody sees. The
caller and it then exchange what is a program's: threads and memory. The
caller keeps its pid, its parent, its children, its namespace, its
privileges, its processor time and the signals it ignores. Its old threads
and memory are left to the other pid, which nobody has known, and go as an
ended process's do. What the old program had of the kernel's (channels,
ports, semaphores, IRQs, what it waited for from the pager) goes first,
still under its own pid.

So there is no code of `exec`'s own for each architecture, and an image that
cannot be loaded, or no memory for it, leaves the caller as it was.

### 2. In two calls

*Prepare* may fail; *become* cannot, and does not return. Between the two
the library closes the descriptors marked close-on-exec. Closed before, they
would be lost to a program whose `execve` fails, and it is through one of
them that such a program tells its parent; closed after, by the new program,
they would stay open in one built before this. *Drop* takes a prepared one
back, and so does the caller's end.

### 3. Descriptors: nothing is asked of the services

A descriptor is its process's by the pid (identity-and-permissions.md), and
the pid stays. The new program is only told which it has, in its environment,
as `posix_spawn`'s child is (posix.md, 10): `MYNOS_FDS`, and `MYNOS_STDIN`
and its kin for programs built before that. Added for `execve`, and passed
over by an older program: a number that stands for the console's or a
socket's, a number closed, one of `/dev`'s. Sockets are told in
`MYNOS_SOCKS`, with the pid they are of.

The console is one of them: a terminal window's is named in
`MYNOS_CONSOLE`, and a program given an environment that does not name it
gets it too, from `posix_spawn` as well (its output went to the system's
console before).

`O_CLOEXEC` and its kin, until now taken and forgotten, are kept for each
number. `F_GETFD` says it.

### 4. A program chooses its own name, so its parent's is not proof

`secretsd` knows a program by its name and by who started it: `llmd@init`,
`sh@terminal`. A process that becomes another chooses the name and keeps the
parent, so any program of `init`'s could have made itself `llmd`. The kernel
counts the times a process became another program and says it of any pid
(`exec`, *count*; `mynos_execs`), and to `secretsd` such a process has no known parent,
nor has a child of its: only the rules that name no parent are for it.

### 5. The pager is not told, and finds out

`pagerd` keeps what it mapped by pid. Before it maps anything for anyone it
looks at the count above, and forgets the regions of a program that is no
more. Until then the kernel refuses it: a page that is not in a region the
pager gave is not the pager's to take, and an answer to a fault it has not
been told of is not an answer.

### 6. The count is asked for, not listed

It was first in `processes`, in spare bits of the privileges. Two services
need it, each of a few pids it already holds, so it is a question of its own
and `processes` stays as it was. OCaml's `Mynos` has no word for it: a
package linked for an earlier release's primitives uses that module.

## What is not kept

- Eventfds, epolls, timerfds, signalfds: they are the old program's memory.
- A `connect` under way, and what `MSG_PEEK` had read.
- The mask of blocked signals, and those that waited: libmynos's too.
- A port, and so a name in the registry: a service that becomes another
  program registers again.

The privileges are kept, not dropped as `spawn` drops them: it is the same
process, which had them already.

## What it costs

A start is `spawn`'s: the program read, its image copied. `fork` before it
copies the page tables for nothing; `posix_spawn` does not, and stays the
better way.
