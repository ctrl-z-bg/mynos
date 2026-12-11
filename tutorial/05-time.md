# Step 5: time

**What you will see.** Three more lines, after step 4's:

```
Initializing the Intel 8253 Programmable Interval Timer... done.
Real-time clock: 2026-12-11 09:58 UTC
Random numbers: time stamps (no RDRAND in this processor)
```

The date is your computer's, in UTC: QEMU gives the virtual machine
the host's clock.

**The files.**
- `time.c`: the clocks, and sleeping;
- `random.c`: the kernel's random numbers;
- in `main.c`, the block marked `time`;
- in `pit.c`, `pit_ISR` and `pit_handler`, which step 4 compiled but
  did not use. The handler's last lines, which call the scheduler, are
  marked `processes`: they come in step 6.

## The concepts

**Two clocks.** A PC has two:
- the *real-time clock* (RTC) knows the date. It is a chip with a
  battery, part of the CMOS memory, and keeps counting when the computer
  is off. It counts in seconds, and reading it is slow: a few port
  accesses for each field.
- the *PIT* knows nothing of dates, but ticks: step 4 met it. Here it
  ticks 1000 times a second.

MyNOS reads the RTC once, at boot, and turns it into seconds since 1970
(`boot_epoch`). After that the time is `boot_epoch` plus the ticks
counted since. Linux does the same, with finer clocks. The *monotonic*
clock is the ticks alone: it never goes back, and it is what a program
uses to measure how long something lasted.

**The tick.** Since November 2026 the PIT runs at 1000 Hz (`PIT_FREQ`,
`pit.h`); it was 100 Hz. A sleep lasts whole ticks, so a sleep of 1 ms
lasted 10 to 20. `doc/STATUS.md`, 2026-11-23, tells what changed. The
scheduler did not change its pace: it still starts a new round every
10 ticks (`SCHED_TICKS`), every 10 ms.

**The CMOS clock.** It is read through two ports: `0x70` selects a
register, `0x71` reads it. Registers `0x00`–`0x09` hold the seconds,
minutes, hours, day, month and year. Three details:
- the clock updates itself once a second, and reading during an update
  can give, say, 09:59 with the minutes of 10:00. Register `0x0A`'s
  bit 7 says an update is in progress, so `time_init` waits for it to
  clear;
- the fields are usually in BCD: `0x59` means 59. Register `0x0B`'s
  bit 2 says whether they are binary instead;
- the year has two digits. A century register exists, but not on every
  machine, so MyNOS adds 2000.

**Random numbers.** Programs need unpredictable numbers: TLS keys above
all. A computer is predictable, except *when* things happen: the
time-stamp counter, which counts the processor's cycles, read at each
interrupt has low bits nobody can guess. `random.c` keeps a *pool* of
256 bits and stirs into it the time-stamp counter of every timer tick
and every device interrupt, plus at boot the clock and the processor's
own generator (RDRAND, RDSEED) when it has one. Mixing is SHA-256's
compression function. A program's request gets the compression of the
pool with a counter, and then the pool is compressed again, so that what
it got cannot be computed back from a later state. The JOURNAL,
2026-11-17, "TLS: an old port, a new mbedTLS, and where the randomness
comes from", tells why this replaced a simpler generator.

**Why the timer stays masked.** This step starts the PIT at 1000 Hz and
gives vector `0x20` its real handler, but IRQ 0 stays masked: the step
4 calibration masked it again when it finished, and `main.c` unmasks it
(`enable_irq(0)`) only just before the first thread runs. The handler
calls the scheduler, and the scheduler needs threads. So this step's
kernel gets no ticks. The tour below unmasks the line by hand, to watch
them.

## The code

**`pit.c`.** `init_pit` (step 4), then the timer's own handler. It does
not use `ISR_WRAPPER` (step 4), because the EOI must come before the
scheduler: a switch to another thread does not come back to the end of
the handler for a while, and the timer would wait for its EOI all that
time. `pit_handler`:
1. counts the tick (`timerTicks`), and charges it to the process that was
   running (`cpuTicks`, the time `sysmonitor` shows);
2. gives the random pool an event;
3. sends the EOI;
4. calls the scheduler every 10 ticks, or sooner when a sleeping thread
   is due (the part marked `processes`, step 6).

**`time.c`:**
1. `cmos_read`, `bcd` and `days_from_civil`. The last counts the days from
   1970-01-01 to a date with only integer divisions: the year is made to
   start in March, so that February, the odd month, is the last.
2. `time_init` reads the clock and prints it.
3. `time_now` gives a clock's seconds and nanoseconds: the realtime one,
   the monotonic one, or a process's CPU time. Only 32-bit divisions:
   a 64-bit one would need libgcc, which the kernel does not link.
4. `time_toTicks`, `time_sleepTicks`, `time_sleepUsec`: sleeping. A
   sleeping thread goes into the scheduler's timer queue, so these come
   alive in a later step.

**`random.c`:**
1. `compress`: SHA-256's compression function, as FIPS 180-4 gives it;
2. `tsc`, `save_cli`/`restore`, `cpuid`, `rdrand`, `rdseed`: a few
   instructions each. RDRAND and RDSEED are written as bytes, because
   old assemblers do not know them;
3. `add` puts an event in the buffer of 16, and compresses the buffer into
   the pool when it is full;
4. `random_event`, called by every interrupt;
5. `random_init`, at boot;
6. `random_get`, which the `getrandom` system call uses (a later step),
   and the kernel itself for the random bytes a new process finds on
   its stack (`process.c`).

`save_cli` and `restore` are there because an interrupt may arrive in
the middle of `add`, and call `add` itself.

**`main.c`.** `init_pit(PIT_FREQ, 0)`, `set_vector(pit_ISR, M_VEC, ...)`,
`time_init()`, `random_init()`.

## Build, boot, check

```sh
tutorial/check-step.sh 5
```

15 stubs, as in step 4, but not the same: `random_event` is written
now, and `time.c`'s sleeping needs `timerQueueInsert`. The scheduler's
part of `pit_handler` is not compiled yet.

Under QEMU's default processor the third line says "no RDRAND":
`qemu32` does not announce it. MyNOS itself runs with
`-cpu qemu32,+rdrand,+rdseed` (`tools/run-qemu.sh`).

## The tour

```sh
tutorial/tour.sh 5
```

It stops five times:
1. **At `init_pit(1000, 0)`:** vector `0x20` still goes to the
   calibration's `pit_delay_ISR`, and IRQ 0 is masked (`imr=ff`). The
   divisor is 1193: 1000.15 ticks a second, not exactly 1000.
2. **In `time_init`, before the print:** vector `0x20` now goes to
   `pit_ISR`. Then what the CMOS clock said, and `boot_epoch`.
3. **At the end of `random_init`:** the pool's first words, which started
   as SHA-256's initial values, and the events waiting.
4. **The first tick.** The tour clears IF, unmasks IRQ 0 by calling
   `enable_irq(0)` itself, and writes `sti; hlt; jmp` (back to `hlt`)
   where `main` would go on. At the first tick, `timerTicks` is still 0,
   and the EIP the processor pushed is right after the `hlt`: the
   processor slept until the tick woke it.
5. **A thousand ticks later:** `timerTicks` is 1000. The date
   `boot_epoch + timerTicks / 1000` gives, which is what `time_now`
   would say. And the events waiting in the random pool: one per tick,
   compressed 16 at a time.

## In the book

*The MyNOS Reference Manual*, appendix A (`doc/manual/appendix-a-microkernel.md`):
- A.2, "The boot", points 5 and 6: the timer, the clock and the pool;
- A.5, "The scheduler": the 10-tick quantum, and the timer queue that
  the sleeping functions use;
- A.10, "Limits": the timer's frequency.
