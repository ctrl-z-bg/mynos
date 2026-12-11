# Step 4: interrupts

**What you will see.** Three more lines, between step 3's:

```
Initializing the 8259 Programmable Interrupt Controller... done.
Loading Interrupt Descriptor Table... done.
Calibrating delay loop... [389939]
```

The number is how many turns of an empty loop take one millisecond on
your machine. It changes from one boot to the next. To measure it, the
kernel receives its first interrupts: 100 timer ticks a second.

**The files.**
- `pic.c`: the two interrupt controllers;
- `idt.c`: the interrupt descriptor table, and the processor's exceptions;
- `irq.c`: the gates of the hardware interrupts;
- `pit.c`: the timer chip (only `init_pit` for now);
- `3parts/delay.c`: the delay loop, and its calibration;
- in `main.c`, the block marked `interrupts`.

## The concepts

**Interrupts and exceptions.** The processor stops what it is doing
in three cases:
- a device asks for attention: a key, the timer, a disk (an *interrupt*,
  or IRQ);
- an instruction fails, such as a division by zero or a page that is not
  there (an *exception*);
- a program asks for one with `int N` (a *software interrupt*). System
  calls work this way, in a later step.

In each case the processor gets a number from 0 to 255, the *vector*,
and runs the handler the IDT gives for it. Vectors 0 to 31 are the
processor's exceptions; the others are free.

**The IDT** (Interrupt Descriptor Table) has 256 entries, the *gates*,
of 8 bytes each:
- the handler's address, split into two 16-bit halves;
- the code segment selector it runs in (`0x08`, the kernel's);
- an access word: present, privilege, kind.

`lidt` tells the processor where the table is, through a 6-byte
structure: limit, then base. MyNOS's gates are all *interrupt gates*
(`0x8e00`): on entry the processor clears IF, so no other interrupt
arrives until the handler is done. The gate's privilege (DPL) says who
may reach it with `int N`. It is 0 for the kernel's gates, and 3 for
`0x80` and `0x90`, the system calls, so that programs may use them.

**What the processor does at an interrupt:**
1. pushes EFLAGS, CS and EIP on the stack (for some exceptions also an
   *error code*);
2. clears IF, for an interrupt gate;
3. jumps to the gate's handler.

The handler saves the registers it uses, does its work, restores them,
and returns with `iret`, which pops EIP, CS and EFLAGS. The interrupted
code goes on as if nothing had happened.

**The 8259 PICs.** A PC has two Programmable Interrupt Controllers, of
8 lines each. The second is chained to line 2 of the first: 15 usable
IRQs. When a line rises, the PIC sends the processor a vector: its base
plus the line's number. The BIOS sets the first PIC's base to 8, which
collides with the processor's exceptions 8 to 15: is vector 8 a double
fault, or the timer? So every protected-mode kernel first *remaps* the
PICs. `init_pics` sends each one four initialization words (ICW1-4):
- ICW1 starts the sequence;
- ICW2 is the new base: `0x20` for the first, `0x28` for the second;
- ICW3 says how they are chained;
- ICW4 sets 8086 mode.

Then it masks every line (`0xff` on both mask registers). A line is
unmasked only when someone wants it: the calibration below, or a driver
in a later step.

**The EOI.** While the PIC waits for the handler to finish, the line is
*in service*, and the PIC sends nothing more of the same or lower
priority. The handler ends it by writing `0x20` (End Of Interrupt) to
port `0x20`, and also to `0xA0` for a line of the second PIC. A handler
that forgets the EOI gets one interrupt, and never another.

**The 8253 PIT** (Programmable Interval Timer) counts down from a value
at 1,193,181 Hz. Each time it reaches zero it raises IRQ 0. `init_pit(freq,
0)` sets channel 0's divisor to 1193181 / freq: 11931 for 100 Hz.

**The delay loop.** Some drivers must wait a few milliseconds without a
clock to ask, for example between two commands to a device. MyNOS
counts: `delay(ms)` runs an empty loop `ms * delay_count` times. To know
`delay_count`, `calibrateDelayLoop` does what Linux used to do at boot
(its "BogoMIPS"):
1. it starts the timer at 100 Hz, with its own small handler,
   `pit_delay_ISR`, which counts `ticks`;
2. it tries loops of 1, 2, 4, 8... turns until one lasts longer than a
   tick (10 ms);
3. it refines the value one bit at a time, 8 bits, the same way;
4. it masks IRQ 0 again and divides by 10: turns per millisecond.

## The code

**`pic.c`.** `init_pics`, then three helpers on the mask registers:
`enable_irq`, `disable_irq` and `enable_all_irqs`. To enable a line of
the second PIC, `enable_irq` also unmasks line 2 of the first, the
cascade.

**`idt.c`**, from the top:
1. `IDT`: 256 zeroed entries (`desc_table`, a macro of `macro_gdt.h`),
   and `loadidt`, the structure `lidt` reads;
2. `init_idt`:
   - every vector from 16 to 255 goes to `int_null`, which is only an
     `iret`;
   - the exceptions go to their handlers: 0 to 16, and 19, the SSE's;
   - `0x80` and `0x90`, the system calls, go to traps of later steps
     (stubs for now);
   - `__OS_initExternalIRQs` (`irq.c`) sets the IRQs' gates;
   - `lidt`; the NT flag cleared, so that `iret` returns normally
     instead of switching task; `sti`.
3. `set_vector` writes a gate.
4. The exceptions. Their handlers are plain C functions, installed with
   no wrapper. The comment before `exception()` explains the trick. On
   entry the stack holds what the processor pushed. A C function takes
   the top word for its return address and the following ones for its
   arguments. So for an exception without an error code, `cs` is the
   first argument, and `eip` is `__builtin_return_address(0)`. With an
   error code, `eip` and `cs` are the first and second arguments. These
   functions never return: `exception()` stops the system, or, in a
   later step, ends the program that faulted.

   Until December 2026 two exceptions had nowhere to go, and this
   tutorial found them. Vector 11 (segment not present) had a handler,
   `_int11`, but no gate: an empty gate is itself a fault, and the
   kernel said "Double fault". Vector 19, the SSE's floating-point
   exception, went to `int_null`. Its `iret` went back to the faulting
   instruction, which faulted again, for ever: a program could stop
   the system. `doc/JOURNAL.md`, 2026-12-10, "Two exceptions with
   nowhere to go", tells how each was made to happen. A table written
   out by hand is worth reading against its list.

**The wrappers** (`idt.h`). A C function cannot be a hardware
interrupt's handler: it must save every register and end with `iret`,
not `ret`. `ISR_WRAPPER(name)` and `TRAP_WRAPPER(name)` write the
assembly around `name_handler`:

```
cld             the C code needs the direction flag clear
pushal          save the general registers
call name_handler
(ISR_WRAPPER only: the EOI to the first PIC)
popal
iret
```

The `cld` is there because of a bug: the JOURNAL, 2026-11-24, "A
backward copy over the GDT: the direction flag". The `.pushsection
.text` around the assembly is there because of another bug, the hunt of
this step.

**`irq.c`.** For now only `__OS_initExternalIRQs`, which sets the gates
of IRQs 1 and 3 to 15 (vectors `0x21` to `0x2f`). Each gate leads to
`irq_dispatch`, which sends the EOI and wakes the driver that asked
for the line. Drivers and their semaphores come in a later step. IRQ 0,
the timer, has its own handler; IRQ 2 is the cascade.

**`3parts/delay.c`.** A file from outside MyNOS (hence `3parts`). Its
long comment explains the calibration in detail. Read
`calibrateDelayLoop` and `pit_delay_ISR`, the assembly at the end of the
file. That handler saves the registers, calls `delayCalibInt`, which
counts the tick, sends the EOI, and returns with `iret`.

**`main.c`.** `init_pics()`, `init_idt()`, then `calibratingDelayLoop()`,
which prints the result.

## Build, boot, check

```sh
tutorial/check-step.sh 4
```

17 stubs: the system calls' traps, the scheduler, the semaphores, the
processes, of later steps.

## The tour

```sh
tutorial/tour.sh 4
```

It stops five times:
1. **Before `init_pics`:** QEMU's `info pic` shows the first PIC's
   `irq_base=08`, as the BIOS left it.
2. **After `init_pics`:** `irq_base=20` and `28`, every line masked
   (`imr=ff`).
3. **At the start of the calibration,** after `init_idt`: some gates,
   decoded. Vector 0 goes to `_int0`, 13 to `_int13`, 14 to the page
   fault's handler (step 3). `0x20` still goes to `int_null`, and `0x80`
   has access `0xee00`, privilege 3. Then the IDTR's base and limit
   (`0x7ff`: 256 × 8 − 1), and IF set.
4. **The first interrupt,** in `delayCalibInt`:
   - gate `0x20` now goes to `pit_delay_ISR`;
   - `info pic` shows `isr=01`: IRQ 0 is in service, not yet ended;
   - on the stack, the EIP, CS and EFLAGS the processor pushed. The EIP
     is in `outportb`: the tick came right after `enable_irq(0)`
     unmasked the line.
5. **An exception made on purpose.** The tour writes `ud2` (`0f 0b`, an
   invalid instruction) where the processor is, in `print_ulong`, and
   lets it run. The processor raises exception 6. Gate 6 leads to
   `_int6`, and `_int6` calls `exception()` with the same EIP that the
   tour wrote `ud2` at.

## In the book

*The MyNOS Reference Manual*, appendix A (`doc/manual/appendix-a-microkernel.md`):
- A.3, "The processor's tables": the IDT's vectors;
- A.7, "Interrupts and drivers": what `irq.c` does for drivers, in
  later steps.

Appendix J.2 lists Intel's manuals: volume 3, chapter 6, "Interrupt and
Exception Handling", is the reference for this step.

## Then: the bug hunt

[The timer's handler in `.bss`](bugs/timer-bss.md): the first bug that
MyNOS's port to today's compiler met, in November 2026.
