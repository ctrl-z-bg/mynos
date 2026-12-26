# /proc: the processes as files

Status: done on branch mynox (mynos-7wqy.9), 2026-12-25. Cesare chose the
kernel's copy of the arguments (option A below) through the next session;
the rest is agent2's, for both systems (MyNOS and MyNOX).

## What is wanted

The Unix programs that list processes read `/proc`: BusyBox's `ps`, `top`,
`pidof`, `free`, `start-stop-daemon`, and `/proc/self/exe` for a program
that runs itself again. BusyBox's tests of `pidof` (2) and
`start-stop-daemon` (7) failed for want of it.

## What there is

A file service, `procfs` (`services/procfs/procfs.ml`, OCaml, read-only),
mounted at `/proc` by both fstabs, like `svcfs` over what the kernel
tells:

| file | what |
|---|---|
| `/proc/PID/stat` | Linux's fields (proc(5)): state, parent, group, session, faults, CPU ticks, threads, size, resident pages |
| `/proc/PID/status` | the same as `Name: value` lines |
| `/proc/PID/comm` | the name its main thread gives (`init` names its own) |
| `/proc/PID/cmdline` | its arguments, each ended by a NUL (below) |
| `/proc/self` | a symbolic link to the caller's PID, followed by libmynos |
| `/proc/uptime`, `meminfo`, `stat`, `loadavg`, `mounts` | the system's |
| `/proc/net/dev`, `/proc/net/route` | netd's interfaces and their traffic, its routes (net/1's `interfaces`, mynos-7wqy.16) |

- **The state** is `T` for a stopped process, else `S`: the kernel does not
  say whether one is running right now.
- **The load average** is the processors' busy share, sampled every 5
  seconds and damped over 1, 5 and 15 minutes as Linux's. The kernel keeps
  no queue length, so a processor kept busy counts as one of load.
- **`meminfo`** has one line of ours, `KernelArgs`: the kernel's memory for
  the arguments.
- **`mounts`** is procfs's own table, so a confined caller does not get it.
- **Not there:** `fd/`, `maps`, `environ`, `cwd`, `/proc/PID/exe` of another
  process, and `/proc/sys`.

## The arguments (option A)

Linux reads `cmdline` in the process's own memory. Here that memory is the
process's to change and to unmap, so the kernel keeps a copy:

- **Made** at spawn and exec, from the strings it copies to the new stack
  anyway.
- **Bounded:** at most 4 KB a process.
- **Counted:** MYNOS_EXEC_ARGS of pid 0 gives the total, which `meminfo`
  shows as `KernelArgs`.
- **Shared** with the children a fork makes, as on Linux, and freed with
  the last of them.
- **Never a cause of failure:** a failed allocation leaves the process
  without arguments, and the spawn goes on.

It is read with a new operation of the exec call (49), MYNOS_EXEC_ARGS,
`mynos_args()` in libmynos. No new system call number was needed, so the
three architectures' tables did not change.

**Copying it out** (found by the next session, by reading). A copy into
the caller's memory may wait for a page from the pager, and meanwhile the
process read may end or exec, which frees its arguments. Also, a
read-only buffer must give an error, not end the caller. So the kernel
copies in pieces of 256 bytes: each goes first to the kernel's stack,
then to the caller with copy_to_user. Before each piece it looks the
process up again, checks that it has not exec'd, and checks again that
the caller may read it. Nothing of the process is held across a wait.

**Making the copy** reads the caller's strings, and that may wait for a
page too. Until the copy is done, the block belongs to the caller
(`argsInFlight`), so it is freed with the caller if the caller ends
meanwhile. A second copy made at the same time by another of the
caller's threads is skipped: that child has no arguments. tests/posix checks the read-only
buffer. A buffer on a pager's page, read while the other process ends, is
not checked: there is no way yet to make that race happen every time.

The alternative, B, was in user space: each program registers its own
arguments with procfs at its start. It was not taken. It costs one more
message at every start, and it is wrong after a fork.

**Who may read them.** Every unconfined program may read every process's
arguments, as on Unix. A confined program (an agent's task, mynos-belk)
may read only those of its own namespace's processes:

- **The kernel** refuses the others to a confined caller (MYNOS_ERR_DENY).
- **procfs** is itself unconfined, so it applies the same rule to a
  confined caller on the kernel's behalf.

Lane b (sec_ipc) checks this: confined `fsdirect args 1` is "denied", and `args self`
is allowed.

**So secrets must not go in arguments.** What does it today:

- `wifi connect SSID PASSPHRASE`. In MyNOS's shell it is a builtin, so it
  starts no process, but it is in the shell's history. Run as
  `sh -c '...'`, it is in that shell's arguments for as long as the shell
  runs. Without the passphrase, the command asks for it.
- `net join CODE`: the invitation's code, for as long as the command runs.
  An invitation is for one machine.
- No service is started with a secret: the keys are in `/etc/secrets`,
  behind secretsd.

**pid 1's arguments** are the boot module's command line (the
`ocamlrun` file as the boot loader names it); its name is `init`.

**The cost**, measured on x86-64 under KVM with MyNOX:

| | old kernel | new kernel |
|---|---|---|
| 300 fork, exec and wait from BusyBox's sh | 2.07–2.18 s | 1.92–2.01 s |
| arguments kept, 119 processes | — | 3 kB |

Three runs each. The difference is within the noise. The 3 kB count the
bytes asked of the kernel heap, not its own overhead per block.

## /proc/self/exe

- **Dynamic programs:** ld-mynos already says the program's file
  (AT_EXECFN).
- **Static programs:** spawn now tells a static program its file in
  `MYNOS_SELF`. libmynos takes the variable away at the start, and
  `readlink` answers `/proc/self/exe` and `/proc/<own pid>/exe` with it.
  A program that empties its environment (`env -i`) still gets it, because
  spawn adds the variable itself.

`env -i` also crashed every exec: after `clearenv`, musl's `environ` is
NULL, and execve read it.

Another process's `exe` is not told: it is not found. start-stop-daemon
then matches by name. For a BusyBox applet, the file is the name it was
run by (`/usr/bin/readlink`), not `/bin/busybox`.
