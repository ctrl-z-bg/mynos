# Step 0: the environment

**What you will see.** The whole MyNOS kernel of `v1.x`, built on your
machine and booted in QEMU. It says `Welcome to MyNOS` and goes on until
it finds no programs to start, because it gets none. That is where the
tutorial's steps arrive, one piece at a time.

**What you should know.** C, and how to use a Linux shell. Some x86
assembly helps, but step 1 explains the little the kernel has. Each
step takes an hour or two: reading the chapter, writing the code, the
tour.

## What you need

A Linux PC, x86-64, and these programs on it:

| Program | What for |
|---|---|
| `git` | the sources |
| `podman` | the build, in a container |
| `qemu-system-i386` | runs the kernels of the steps |
| `gdb` | the guided tours |
| `patch` | the bug hunts |

All of them are in every distribution's packages (`apt install podman
qemu-system-x86 gdb patch git`, or the like).

**Why a container.** MyNOS is a 32-bit system, built with gcc 14 and
nasm for i386. A 64-bit distribution has other compilers, or other
versions. So the kernel is never built with the host's compilers. It is
built in one container image, `mynos-dev`: Debian i386 with the whole
toolchain. On any host the result is the same. QEMU and gdb run on the
host, outside the container.

## The steps

**1. The sources.**

```sh
git clone https://github.com/ctrl-z-bg/mynos.git
cd mynos
git checkout tutorial
```

The `tutorial` branch is the 32-bit MyNOS (`v1.x`), plus this tutorial
in `tutorial/`. The kernel is in `mynos-core/kernel`.

**2. The check.**

```sh
tutorial/check-env.sh
```

In order, it:
- checks the programs above;
- builds the container image if it is missing, once: a few minutes,
  and it downloads Debian's packages and OCaml's sources;
- builds the whole kernel in the container;
- boots it in QEMU for five seconds and shows what it wrote on its log
  port.

At the end:

```
Welcome to MyNOS 1.0.1+...-tutorial-... (i386)
...
No RAMDISK found
...
ok    the environment is ready: go on with step 1 (tutorial/01-boot.md)
```

## When it fails

- **A program is missing:** install it, and run the check again.
- **The image does not build:** podman must run rootless with your
  user (`podman run --rm hello-world`). The image needs the network.
- **No `Welcome` line:** look at `tutorial/out/step0.log`. If it is
  empty, QEMU did not start the kernel: run it by hand to see the error.

  ```sh
  qemu-system-i386 -kernel mynos-core/kernel/kernel.elf -m 32
  ```

## The tools of the next steps

Every step uses the same three commands:

```sh
tutorial/build-step.sh N        # build the kernel of steps 1 to N
tutorial/check-step.sh N        # build it, boot it, check what it says
tutorial/tour.sh N              # the guided tour, in gdb
```

**Your own code.** To rewrite a file of the kernel, put your version in
`tutorial/mine/`, at the same path as in `mynos-core/kernel`. The
steps' builds use it in place of the kernel's, and say so (`yours:
tutorial/mine/video.c`).

```sh
tutorial/mine.sh -n video.c     # start video.c from nothing
tutorial/mine.sh video.c        # or from a copy of the kernel's
```

With `-n` the file holds only the kernel's `#include` lines and, in a
comment, what it must define: the functions with their declarations,
and the variables. Write them in the order the step needs them. A
function you have not written yet becomes a stub, like the ones of the
later steps. When the kernel reaches it, it stops and tells you, on
the log port and in white on red on the screen's last line:

```
tutorial: clear_screen is not written yet (step 1, video.c)
```

Write `clear_screen`, build again, and the kernel names the next one.

A variable you have not written yet becomes zeroed memory, silently.

To compare your file with the kernel's:

```sh
diff -u mynos-core/kernel/video.c tutorial/mine/video.c
```

`MINE=0 tutorial/check-step.sh N` builds the step with the kernel's
files only. The bug hunts always use the kernel's files, with the bug
put back. Git ignores `tutorial/mine/`: your files are yours.

**gdb**, for the tours and for your own looking around. The commands
the tours use:

| Command | What it does |
|---|---|
| `break mynos_main` | stop when the processor gets there |
| `continue` | run until the next stop |
| `stepi`, `nexti` | one instruction (`nexti` steps over calls) |
| `info registers` | the registers (`p/x $cr0` for one) |
| `x/8wx 0x100000` | eight 32-bit words of memory, in hex |
| `p variable` | a variable of the kernel, by its C name |
| `monitor info mem` | QEMU's monitor from gdb: the mapped memory |

## In the book

*The MyNOS Reference Manual*: appendix H.1, "One toolchain: the `dev`
container" (in the sources, `doc/manual/appendix-h-building.md`), and
H.10, "Debugging", with QEMU's options the JOURNAL's diagnoses use.
