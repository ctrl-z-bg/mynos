# Bug hunt: the timer's handler in `.bss`

After step 4. Build and boot the kernel with the bug:

```sh
tutorial/check-step.sh 4 timer-bss
```

## The symptom

The kernel stops in the middle of a line:

```
Loading Interrupt Descriptor Table... done.
Calibrating delay loop... [
```

and the check fails at `Physical Memory`. It does not crash or reset;
it just goes no further.

## Where to look

Three questions, each answered by a tool of QEMU.

**Where is the processor?** `check-step.sh` asks QEMU's monitor for the
registers at the end, and keeps the answer in a file. Name the address
in `EIP`:

```sh
grep EIP tutorial/out/step4-timer-bss.monitor
addr2line -f -e tutorial/out/step4-timer-bss/mynos-core/kernel/kernel.elf 0xADDRESS
```

Which line of `delay.c` is it, and what is it waiting for?

**How many interrupts arrived?** `-d int` makes QEMU log every
interrupt and exception:

```sh
timeout 5 qemu-system-i386 -kernel tutorial/out/step4-timer-bss/mynos-core/kernel/kernel.elf \
    -m 32 -display none -serial null -serial null -d int -D int.log
grep 'v=' int.log
```

The calibration needs dozens of ticks. How many does the log show?

**What does the PIC think?**

```sh
MON="info pic" BUILD=0 tutorial/check-step.sh 4 timer-bss
```

Look at `isr` on `pic0`, and remember this step's chapter: what makes a
line leave the *in service* state? Who should have done it here?

A last hint: the JOURNAL's diagnosis of this bug used `nm`, which also
prints the *section* of each symbol (`T` for code, `D` for data, `B` for
`.bss`, zeroed at boot).

---

*Stop here if you want to find it yourself.*

---

## The fix, and its story

The handler of the calibration's ticks is assembly in a C file
(`3parts/delay.c`), a top-level `asm` block:

```c
asm (".pushsection .bss\n"
   ".globl pit_delay_ISR   \n"
   "pit_delay_ISR:         \n"
   "   pusha               \n"
   ...
```

`nm` says `B pit_delay_ISR`: the handler is in `.bss`. That section
takes no room in the file, and `start.asm` zeroes it at boot (step 1).
So the first tick jumps into zeros, and the handler's instructions,
the EOI among them, never run. The PIC keeps IRQ 0 in service
(`isr=01`) and sends no other tick. The calibration waits for the next
tick forever, in `while(prevtick==ticks);`.

The fix puts the code where code goes:

```c
asm (".pushsection .text\n"
   ".globl pit_delay_ISR   \n"
   ...
   "   iret                \n"
".popsection\n");
```

**The real story.** In 2002 these blocks had no section directive
at all. An `asm` block outside any function lands in whatever section
the compiler happens to be emitting at that point. When MyNOS was first
built again, in November 2026, with gcc 4.3, that section was `.bss`,
after a variable. The timer's real handler, `pit_ISR` (`pit.c`, the
scheduler's step), was there, and `int7_TRAP` was in `.data`. The
kernel printed its whole initialization, then `int6: Invalid opcode`
as soon as the timer was enabled. `qemu -d int` placed the invalid
instruction inside `readyQueue`, a variable, and `nm` showed the
handlers' sections. The fix was the same: `.pushsection .text` and
`.popsection` around every top-level block.

Today's gcc 14 happens to leave such a block in `.text`, so removing
the directive would hide the bug again. This hunt's patch writes
`.bss` explicitly, to put the handler where gcc 4.3 put it.

It is told in `doc/JOURNAL.md`, 2026-11-16, "Bug 1: the timer handler
lived in `.bss`".

**The lesson.** Code that works by luck of placement is waiting for
another compiler. Say where your code goes.
