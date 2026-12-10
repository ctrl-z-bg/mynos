# Writing MyNOS's microkernel again: a tutorial

This tutorial walks through MyNOS's microkernel (the 32-bit one, branch
`v1.x`) one piece at a time. At every step you write, or read and
retype, a part of the kernel. Then you build the kernel of the steps so
far, boot it in QEMU and look at the machine.

**Status: a prototype.** Only steps 1 to 3 are written, with one bug
hunt. They are enough to try the method before going on.

## How it works

The tutorial is not a copy of the kernel: every step is cut out of the
real kernel's sources (`mynos-core/kernel`).

- `tutorial/steps` lists the steps: a number, a tag, the files the step
  adds.
- In a file that several steps share (`start.asm`, `main.c`), a step's
  code sits between `@step TAG` and `@end` markers in comments.
- `tutorial/build-step.sh N` builds the kernel of steps 1 to N. It takes
  the files of those steps and removes the later steps' marked blocks.
  For everything the later steps write it generates **stubs**:
  - a function stub stops the kernel and says which step writes the
    function:

    ```
    tutorial: kmalloc is not written yet (step 3, mem/dynalloc.c)
    ```
  - a variable stub is zeroed memory of the variable's size.

  So every step links and boots. When your code reaches something not
  written yet, the kernel tells you where it is.
- `tutorial/check-step.sh N` boots step N in QEMU for a few seconds. It
  shows what the kernel printed on its log port (the second serial
  port), then checks the lines `tutorial/expect` gives for the step.
- `tutorial/tour.sh N` is the step's **guided tour**. QEMU starts the
  kernel stopped and gdb follows `tutorial/tours/stepN.gdb`: it stops at
  the step's key points and shows registers, memory and tables there.
  With `STAY=1`, gdb stays open at the last stop.
- `tutorial/bugs/` holds the **bug hunts**. Each is a real bug of
  MyNOS's history (`doc/JOURNAL.md`), put back into the step's code.
  You get:
  - the symptom;
  - a hint of where or what to look for;
  - at the end, the fix that was made and the story behind it.

  To build a step with a bug: `tutorial/build-step.sh N BUG`.

The steps' kernels are built in `tutorial/out/`, which git ignores.

## What you need

- **podman**, with the `dev` container: MyNOS's own toolchain, gcc 14
  and nasm (`tools/in-container.sh`).
- **qemu-system-i386** and **gdb** on the host.

```sh
tutorial/build-step.sh 1        # build step 1's kernel
tutorial/check-step.sh 1        # boot it, check what it printed
tutorial/tour.sh 1              # its guided tour
MON="info mem" tutorial/check-step.sh 3   # also QEMU's monitor commands
```

## The steps

| Step | Chapter | What the kernel does at its end |
|---|---|---|
| 1 | [Booting and writing on the screen](01-boot.md) | says "Welcome to MyNOS" on the screen and on the log port |
| 2 | [Paging](02-paging.md) | the same, with paging on and its stack at the top of the 4 GB |
| 3 | [Memory](03-memory.md) | knows its physical memory page by page; MyNOS's GDT; the kernel's page tables |
| | [Bug hunt: the page tables of 2002](bugs/page-tables.md) | |

Planned, following `mynos_main`'s order:
- interrupts (the PIC, the IDT, exceptions);
- the timer and time;
- threads, processes and the scheduler;
- system calls;
- IPC (ports, messages, channels);
- the services' registry and the first service;
- `init`.

From the scheduler on, the guided tours can also read the kernel's own
trace (`trace.c`) as timelines.

## Open points (from the prototype)

- `video.c` comes whole in step 1, but most of it is a VT100 terminal
  for programs. Markers in `video.c` would leave only `printk`'s path in
  step 1 and the terminal for later.
- A file not yet in any step is named in its stubs as "not in the
  tutorial yet".
