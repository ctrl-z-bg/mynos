# Bug hunt: a backward copy over the GDT

After step 7. Build and boot the kernel with the bug:

```sh
tutorial/check-step.sh 7 direction-flag
```

## The symptom

`hello` starts, its thread speaks, then the kernel stops:

```
hello: pid 1, 2 arguments, 1796985668 seconds since 1970
hello: a thread of pid 1 says hi
int13: General Protection in the kernel at 0x20C11F (process 2)
```

Boot it a few times (`BUILD=0` boots the same kernel again): the fault
comes in one of two places, at the same two addresses each time, and
sometimes after the child's first line. The addresses may differ in
your build.

## Where to look

**Where?** Name both addresses:

```sh
addr2line -f -e tutorial/out/step7-direction-flag/mynos-core/kernel/kernel.elf 0x20C11F
objdump -d tutorial/out/step7-direction-flag/mynos-core/kernel/kernel.elf | grep -B2 '20c11f:'
```

Which instructions are they, and what do they load? (Step 6's "Into
ring 3, and back" says what an `iret` to ring 3 takes from the stack.)
The selectors they load are `0x1b` and `0x23`, both right. So what can
make a right selector fault?

**The GDT.** Step 3 put it at linear address `0x400000`; each entry is
8 bytes. Look at entries 4 (`0x20`, the user data segment) and 5 (`0x28`,
the TLS segment) after the fault, and compare with the kernel without
the bug:

```sh
MON="x /4wx 0x400020" BUILD=0 tutorial/check-step.sh 7 direction-flag
MON="x /4wx 0x400020" tutorial/check-step.sh 7
```

**Who writes there?** Catch the writer with a watchpoint, in gdb:

```sh
tutorial/tour.sh 7 direction-flag
```

The entry's high word changes twice in a normal boot: the kernel
writes `0x00cff200` into it, and the processor sets the descriptor's
*accessed* bit (`0x00cff300`) the first time it loads it. Skip those:

```
(gdb) watch *(unsigned *)0x400024 if *(unsigned *)0x400024 != 0x00cff200 && *(unsigned *)0x400024 != 0x00cff300
(gdb) continue
(gdb) bt
(gdb) p/x $eflags
```

Look at `kmemcpy`'s `dst` and at what it wrote over. Then at bit 10 of
EFLAGS, the *direction flag*. Whose flag is it? Who set it? The
comment at the top of `hello.c` says what the program does between
its prints.

---

*Stop here if you want to find it yourself.*

---

## The fix, and its story

`kmemcpy` is `rep movsl` (`kutils.c`). The string instructions read the
direction flag (DF, bit 10 of EFLAGS): with DF clear they go up in
memory, with DF set, down. The C ABI says DF is clear when a function
is called, and the kernel's C counts on it.

But DF belongs to whatever code runs. musl's `memmove`, copying a
buffer onto itself one byte up, must copy from the end, and does
`std; rep movsb; cld`. `hello`'s `work` spends most of its time inside
that `rep movsb`, with DF set. An interrupt does not clear DF: the
timer's handler, `sched`, `switchTo` and `tls_load` all ran with the
program's DF. `tls_load` wrote the next thread's TLS descriptor into
entry 5 with `kmemcpy`, and `rep movsl` went *down* from entry 5, over
entry 4. The next `iret` to ring 3 loaded SS from that entry, and found
garbage.

The fix is one instruction, first thing in the handler (`pit.c`):

```c
	 "pit_ISR:               \n"\
	 "   cld                 \n"     /* the interrupted code may have DF = 1 */\
	 "   pushal              \n"\
```

Every way into the kernel has it: the other interrupts' wrappers
(`idt.h`), the page fault (`mem/mem.c`), both system call traps, and
the exceptions. This hunt's patch removes only the timer's.

**The real story.** For 22 years it did not matter: `kmemcpy` was a
loop of bytes, which no flag reverses. On 2026-11-23 it became
`rep movsl`, to make page faults three times faster. A day later,
opening Slashdot in NetSurf froze MyNOS about one time in four: a
General Protection in `switchTo`, at `popw %fs`, switching to a thread
of another process each time. The selector was right, so the GDT
was wrong. A trap on the GDT's frame never fired. A hardware watchpoint
through QEMU's gdb server, the one above, caught `kmemcpy` in
`tls_load`, with DF set. `doc/JOURNAL.md`, 2026-11-24, "A backward copy
over the GDT: the direction flag", tells it. tests/abi has checked it
since: two threads switched by the timer with DF set, then a fork.

**The lesson.** A faster primitive brings the contract of the
instructions it uses: `rep movs` reads a flag that the caller owns, and
the caller of an interrupt handler is whatever was running. And a table
corrupted far from its writer is a case for a watchpoint, not for
guessing.
