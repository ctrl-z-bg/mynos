# Writing MyNOS's microkernel again: a tutorial

You build MyNOS's microkernel (the 32-bit one, of the book) one piece at
a time. At the end of every step you have a kernel that boots in QEMU
and does a little more than the step before: first it only says
`Welcome to MyNOS`, then it turns paging on, then it knows its memory,
and so on.

You should know C and a Linux shell. Each step takes an hour or two.

**Status: a prototype.** Steps 0 to 4 are written, with two bug hunts.

## Start here

```sh
git clone https://github.com/ctrl-z-bg/mynos.git
cd mynos
git checkout tutorial
tutorial/check-env.sh
```

`check-env.sh` is step 0: it checks that your machine has what the
tutorial needs, and builds and boots the whole kernel once. When it says
`ok    the environment is ready`, open
[step 1](01-boot.md). If it fails, [step 0](00-environment.md) says
what to install and what to do.

## How a step goes

Every chapter has the same parts:
1. **What you will see** when the step works.
2. **The concepts**: the hardware and the ideas the step needs.
3. **The code**: the step's files, explained piece by piece. They are in
   `mynos-core/kernel`, the kernel's sources.
4. **Build, boot, check**: one command, `tutorial/check-step.sh N`.
5. **The tour**: `tutorial/tour.sh N` runs the step's kernel in gdb,
   stopping at its key points to show registers and memory.
6. **In the book**: where *The MyNOS Reference Manual* tells more.
7. Sometimes **a bug hunt**: a real bug of MyNOS's history, put back
   into the step's code, with a hint and, at the end, the fix.

You can do the code part in two ways.

**Read and follow.** Read the step's files in `mynos-core/kernel`
alongside the chapter, then run

```sh
tutorial/check-step.sh 1
```

It builds the kernel of steps 1 to N from the kernel's own files, boots
it in QEMU, shows what it printed and checks it:

```
Welcome to MyNOS 1.0.1+... (i386)

ok    Welcome to MyNOS
```

**Write it yourself.** Your files go in the folder `tutorial/mine/`.
When `check-step.sh` builds a step, for each file of the step it takes
yours, if there is one in `tutorial/mine/`, and the kernel's otherwise.
An example, step 1, writing `video.c` (the screen):

```sh
tutorial/mine.sh -n video.c
```

This makes `tutorial/mine/video.c` with only the `#include` lines, and a
comment listing what the file must define: `clear_screen()`,
`printk(char * s)`, and so on. Build and boot it as it is:

```sh
tutorial/check-step.sh 1
```

```
  yours: tutorial/mine/video.c

tutorial: clear_screen is not written yet (step 1, video.c)
FAIL  Welcome to MyNOS
```

The kernel boots, reaches the first function you have not written yet,
and stops there, naming it. Write `clear_screen` in your file, run
`check-step.sh 1` again: the kernel goes further and names the next
one. When every check says `ok`, your `video.c` works.

- `tutorial/mine.sh video.c` (without `-n`) starts from a copy of the
  kernel's file instead, to change it.
- `diff -u mynos-core/kernel/video.c tutorial/mine/video.c` compares
  yours with the kernel's.
- `MINE=0 tutorial/check-step.sh 1` builds without your files.
- The files in `tutorial/mine/` keep their path in `mynos-core/kernel`:
  `tutorial/mine/mem/dynalloc.c` for `mem/dynalloc.c`. Git ignores the
  folder.

## The steps

| Step | Chapter | What the kernel does at its end |
|---|---|---|
| 0 | [The environment](00-environment.md) | the whole kernel, built and booted once |
| 1 | [Booting and writing on the screen](01-boot.md) | says "Welcome to MyNOS" on the screen and on the log port |
| 2 | [Paging](02-paging.md) | the same, with paging on and its stack at the top of the 4 GB |
| 3 | [Memory](03-memory.md) | knows its physical memory page by page; MyNOS's GDT; the kernel's page tables |
| | [Bug hunt: the page tables of 2002](bugs/page-tables.md) | |
| 4 | [Interrupts](04-interrupts.md) | remaps the PICs, loads the IDT, takes its first timer ticks to calibrate a delay loop |
| | [Bug hunt: the timer's handler in `.bss`](bugs/timer-bss.md) | |
| 5 | [Time](05-time.md) | starts the timer at 1000 Hz, reads the date from the CMOS clock, seeds the random pool |
| 6 | [Processes and the scheduler](06-processes.md) | starts two programs, which take turns every 10 ms |
| 7 | [System calls](07-syscalls.md) | runs a C program built for Linux: `printf`, a thread, `fork`, `wait`, `exit` |
| | [Bug hunt: a backward copy over the GDT](bugs/direction-flag.md) | |
| 8 | [Messages between processes](08-ipc.md) | carries messages between a server and a client, and records them: the kernel is whole |
| 9 | [The system](09-system.md) | boots MyNOS's own programs, the registry, `init`, the services, up to the shell |

## The commands

| Command | What it does |
|---|---|
| `tutorial/check-env.sh` | step 0: checks the machine, builds and boots the whole kernel |
| `tutorial/check-step.sh N` | builds the kernel of steps 1 to N, boots it, checks what it says |
| `tutorial/tour.sh N` | the guided tour of step N, in gdb (`STAY=1`: gdb stays open at the end) |
| `tutorial/mine.sh [-n] FILE` | starts your own FILE in `tutorial/mine/` (`-n`: empty) |
| `tutorial/check-step.sh N BUG` | step N with a bug hunt's bug (`tutorial/bugs/BUG.md`) |
| `tutorial/tour.sh N BUG` | gdb on the bug hunt's kernel, waiting for your commands |
| `MON="info mem" tutorial/check-step.sh N` | also shows QEMU's monitor commands, after the boot |
| `tutorial/build-step.sh N` | only builds (`check-step.sh` does it too) |

The builds go in `tutorial/out/`, which git ignores.

The book, *The MyNOS Reference Manual* (`doc/manual`, printed from the
commit tagged `v1.0-book`), describes this same kernel as a finished
whole; the tutorial builds it piece by piece.

## For the tutorial's authors: how it works

The tutorial is not a copy of the kernel: every step is cut out of the
real kernel's sources (`mynos-core/kernel`).

- `tutorial/steps` lists the steps: a number, a tag, the files the step
  adds.
- In a file that several steps share (`start.asm`, `main.c`), a step's
  code sits between `@step TAG` and `@end` markers in comments. The
  same markers keep a few lines out of a step's own file until the step
  that needs them (in `pit.c`, the call to the scheduler, until step 6).
  `build-step.sh N` removes the blocks of the steps after N.
- For everything the later steps write, `compile-step.sh` (run by
  `build-step.sh` in the dev container) generates **stubs**:
  - a function stub stops the kernel, saying which step writes it;
  - a variable stub is zeroed memory of the variable's size.

  The step and the size come from the whole kernel, built first as the
  reference. The stubs write their message by themselves, on the log
  port and the screen's last line, since `printk` may be missing too.
- `tutorial/expect` holds the lines each step's check looks for.
- `tutorial/modules` lists the programs a step boots, from step 6:
  their sources are in `tutorial/programs`, built with the step, and
  given to QEMU as multiboot modules (`-initrd`). Step 9 boots MyNOS's
  own, built by `tools/build-all.sh`; the file also takes QEMU's options
  and how long a check lets the system run.
- `tutorial/tours/stepN.gdb` are the tours' gdb scripts.
- `tutorial/bugs/BUG.patch` puts a bug back; `BUG.md` is its hunt.

The kernel's trace (`trace.c`) records IPC: messages, connections,
processes born and ended. It comes with the IPC step, and its tours
will read it as timelines. Step 6's tour makes its timeline of the
scheduler with a breakpoint on `switchTo`.

Open points:
- `video.c` comes whole in step 1, but most of it is a VT100 terminal
  for programs. Markers in `video.c` would leave only `printk`'s path in
  step 1 and the terminal for later.
- A file not yet in any step is named in its stubs as "not in the
  tutorial yet".
