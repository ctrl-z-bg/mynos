# Step 9: the system

**What you will see.** Your kernel boots MyNOS, as `tools/run-demo.sh`
does, up to the shell:

![Step 9: MyNOS's shell, on the tutorial's kernel](images/step9.png)

Above the dashed line, the kernel you wrote, step by step. Below it,
MyNOS's own programs: the registry, a file system, `init`, the
services, the shell. They run on your kernel unchanged.

**What you need.** MyNOS's programs, built:

```sh
tools/build-all.sh
```

It builds the whole system in the dev container: the kernel again,
`libmynos`, the OCaml runtime, the services, the programs, and the RAM
disk `system/ramdisk.dsk`. It takes several minutes.

**The files.** No new ones: the kernel is whole since step 8. In
`main.c`, the blocks marked `system`:
- the message about the RAM disk;
- the dashed line, then `kernel_on_screen = 0`: from there the screen
  belongs to the programs, and the kernel writes on the log port only,
  unless the kernel's command line says `verbose`;
- two leftovers of 2002: `bytecode`, the module that `ocamlrun` reads
  when there is no RAM disk, and a loop that marks every process dead
  before there are any.

Your kernel now has every source file of `mynos-core/kernel`, line for
line, but one: `3parts/vga.c`, a VGA mode switcher from 1998, which
`main.c` calls only with `TRY_VGA`.

**The modules** (`tutorial/modules`): four files of the repository,
in this order, and 256 MB of memory:
1. `mynos-runtime/ocamlrun`, the OCaml runtime;
2. `services/registry/registry`;
3. `services/fs/memrofs/memrofsd`;
4. `system/ramdisk.dsk`.

## The concepts

**A microkernel's system is its programs.** The kernel knows processes,
memory, time and messages. Files, the console, the screen, the disk and
the network are services. This step boots them, in a chain where each
link needs the one before.

**1. The kernel.** It starts the three ELF modules as processes 1, 2
and 3. The fourth starts with `.RAMDISK`: it is not a program but a
disk image. `main.c` noticed it at step 3 (`ramdisk_present`).
`spawnProcess` maps it, read-only, into every process it makes. The
page tables of the mapping are built once (`buildRamdiskPTs`) and
shared, so a 29 MB disk costs each process a few page directory
entries.

**2. The registry** (pid 2, `services/registry/registry.c`) takes
well-known port 0 and keeps a table of names and their ports. A service
asks it for a port with its name; a client asks it which port a name
has, and connects there. Step 8's `echo` used a well-known port number;
the system's services use names.

**3. memrofsd** (pid 3) is a file system on the RAM disk, read-only. It
registers as `memrofs`, and tests itself by reading one of its files:
that is the "Hello from memrofs!" in the log.

**4. ocamlrun** (pid 1), with no arguments, looks for `init.byte` and
runs it (`mynos-runtime/main.c`). Its `stat` is not a system call: in
MyNOS files are services. libmynos's file functions ask the registry for
the file system, and send it a message. This is init: an OCaml program.

**5. init** (`init/init.ml`, 137 lines) reads `init.rc` and starts what
it lists: `driver` with the `io` privilege, `start` without, and
`respawn` for the shell, which comes back whenever it ends. A program
is started with the native `spawn` (call 30). init reads the file from
the file service, and hands the kernel its bytes: the kernel cannot
open a file. Then init waits for its children, and restarts a service
that crashes (five times a minute at most).

**6. The services.** Each looks for its hardware and registers its
name. Here QEMU has no disk, no network card and no sound card. So
`ata`, `netd`, `soundd`, `fatfs` and `httpd` say so and end with
status 0, and init leaves them. `consoled` takes the screen and the
keyboard; `displayd` would take the screen for windows.

**7. The shell** asks consoled for a line, and waits.

The kernel's log port (`tutorial/out/step9.log`) shows the whole chain:
the registry, memrofs, each `init: started`, each service's first
words.

## Build, boot, check

```sh
MON="screendump tutorial/out/step9.ppm" tutorial/check-step.sh 9
```

It lets the system run 15 seconds (`wait 15` in `tutorial/modules`).
The checks look for the registry, `init: started consoled`, `init:
started sh.byte`, and the shell's prompt, `mynos:/$`: consoled writes it
on the log port too, which is the second console of MyNOS. The
`screendump` saves the screen: `convert tutorial/out/step9.ppm
step9.png` (ImageMagick) makes a picture of it.

Two lines say `Linux syscall ... not implemented`. They are 45 (`brk`)
and 85 (`readlink`), asked by musl and by the OCaml runtime at their
start. Both fall back on something else, and the kernel says each only
once.

**The whole MyNOS on your kernel.** `tools/run-demo.sh` boots the
standard system with QEMU's window, a disk, the network and sound;
`KERNEL` says which kernel:

```sh
KERNEL=tutorial/out/step9/mynos-core/kernel/kernel.elf tools/run-demo.sh
```

Type `help` in the shell, `ls /disk`, `ocaml`; `gui` starts the
graphical session (the manual's chapter 10).

## The tour

```sh
tutorial/tour.sh 9
```

This step's kernel is not stopped at its first instruction: `tour.sh`
lets the system boot for 15 seconds, then gdb attaches, and that stops
it. The tour reads the kernel's tables:
1. **Where the processor is:** in the idle thread's `hlt`. Every process
   waits for something: a message, a child, a key.
2. **The processes:** pid, program, threads, CPU time. Process 0, the
   idle thread, has most of the ticks: in 15 seconds the system worked
   less than one. `llmd` has 10 threads; the pids missing are the
   services that ended.
3. **The ports:** port 0 is the registry's; every service has one,
   handed out from 16 up. init's (17) is for its `power/1` service:
   shutdown and reboot.
4. **The channels open:** one, between the shell and consoled. The shell
   is waiting for a line. Its id is large: the channels' generations
   (step 8) have grown with every exchange of the boot.

## In the book

*The MyNOS Reference Manual*:
- appendix A, A.2: the boot, from the kernel to init;
- appendix E (`appendix-e-services.md`): the services, the registry,
  typed IPC;
- appendix F (`appendix-f-ocaml-runtime.md`): the OCaml runtime on
  MyNOS;
- the manual's chapters, from 6, "First steps", and the guides
  (`doc/guides/`): using the system.

## The end

You have written MyNOS's kernel again:
- the boot and the screen;
- paging and memory;
- interrupts and time;
- processes and the scheduler;
- the system calls;
- the messages.

Nine steps, about 9,700 lines of C and assembly. The same lines run
in `tools/run-demo.sh` every day.

From here, the code is yours to change: `tutorial/mine/` takes your
files at every step.
