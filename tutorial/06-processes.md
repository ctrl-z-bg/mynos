# Step 6: processes and the scheduler

**What you will see.** After step 5's lines, two programs at work:

```
AAAAAAAAAAAAAABBBBBBBBBBBBBBBBAAAAAAAAAAAAAAAAAAABBBBBBBBBBBBBBBBBBBBAAAA...
```

Each letter is written by a program, `letters`, started twice: with `A`
and with `B`. Neither knows the other is there. Each runs until the
timer takes the processor away, every 10 ms. Each run of letters is a
*quantum*, and this line is a timeline of the scheduler.

**The files.**
- `process.c`: processes, made from an ELF image;
- `softtaskswitch.c`: the switch from one thread to another, and the FPU;
- `sched.c` and `procqueue.c`: the scheduler and its queues;
- `sem.c`: the semaphores, on which a thread waits;
- in `main.c`, the blocks marked `processes`. In `pit.c`, the call to
  the scheduler that step 5 left out.

Two lines stay for later steps. In `softtaskswitch.c`, `tls_load` is
for the system calls; in `process.c`, `trace_setName` is for the trace,
with IPC.

**The programs.** From this step the kernel starts programs.
`tutorial/programs/letters.c` is the first: about forty lines, with no C
library and no system calls, which come in the next step. The boot
loader hands the kernel its programs as *modules*, files it loads into
memory next to the kernel: `tutorial/modules` says which ones each step
boots. The kernel starts modules with the right to use the I/O ports, so
`letters` writes its letter on the log port by itself, as the stubs do.

## The concepts

**Process and thread.** A *process* is an address space (its own page
directory: step 2's tables, one set per process) and what it owns. A
*thread* is a flow of execution in it: registers, a stack, a state.
Every process has at least one thread. In MyNOS a thread is a `tss_t`
(`tss.h`), and a process a `process_descriptor_t` (`process.h`), in a
table of 1000 slots.

**Ring 3.** The processor has four privilege levels; MyNOS uses two. The
kernel runs in ring 0, programs in ring 3. The low two bits of CS say
which: the user code selector is `0x18 + 3 = 0x1b`. In ring 3 a program
cannot touch the kernel's pages (their PTEs lack the user bit), nor run
`cli`, `hlt`, `lgdt`... An `in` or `out` is allowed only if EFLAGS' IOPL
field (bits 12-13) is 3, which is the right that modules get.

**Into ring 3, and back.** A program cannot `call` the kernel, and the
kernel cannot `jmp` into a program: the privilege change needs `iret`
one way and an interrupt the other.
- *Out:* the kernel builds on its stack what an interrupt from ring 3
  would have pushed (SS, ESP, EFLAGS, CS, EIP) and runs `iret`. The
  processor loads them all and lands in ring 3.
- *Back:* an interrupt in ring 3 makes the processor switch stacks
  first. It loads the kernel stack from the TSS (`esp0`, `ss0`), then
  pushes the program's SS and ESP on it, then EFLAGS, CS and EIP as in
  step 4. The program's own stack is never touched by the kernel.

**One TSS.** The TSS (*task state segment*) was Intel's way to switch
tasks in hardware: one per task, and a `jmp` to it saved everything and
loaded everything. MyNOS did that in 2002; since then it switches in
software, and keeps one TSS, `THEtss`, for the one field the processor
still reads in it: the kernel stack of the running thread, `esp0`. At
each switch `switchTo` writes the next thread's there. The `ltr`
instruction tells the processor where the TSS is, through its GDT entry.

**The switch.** A thread that loses the processor is always inside the
kernel, in `sched()`, called from the timer's handler, or from a P on a
semaphore that is not free. `switchTo(old, new)`:
1. saves old's FPU state and loads new's;
2. writes new's kernel stack top into `THEtss.esp0`;
3. pushes the registers C wants preserved (ESI, EDI, EBX, EBP) and the
   segment registers;
4. loads new's page directory into CR3, if new is in another process;
5. saves ESP, and the address of label `1:` as old's EIP; loads new's
   ESP, and jumps to new's EIP.

New was itself stopped at `1:` the last time it ran, with its registers
on its stack: it pops them and returns from `switchTo`, then from
`sched`, then from the interrupt, into its program. Every thread has
its own kernel stack, so its whole chain of calls waits there while
others run.

A thread that never ran has no such stack yet. `initStack` (`process.c`)
writes one by hand: the segment registers and the `iret` frame, with
`startThread` as the EIP. `startThread` pops the segments and does
`iret`. Its first switch lands there, and from there in ring 3.

**The scheduler.** One queue of ready threads, from every process; a
*round robin*: `sched()` takes the queue's head, moves it to the tail,
and switches to it. The timer calls it every 10 ticks. The idle thread
(process 0, the kernel's `main`, from `tsksw()` on) is in the queue too,
but is skipped when another thread is ready: it runs only when nothing
else can, and halts the processor (`hlt`) until the next interrupt.

**Waiting.** A thread that must wait for something leaves the ready queue
and costs nothing until it is woken. MyNOS builds every wait on
*semaphores*, Dijkstra's (1965): a counter, and a queue of threads.
- P (*proberen*, try): if the counter is above 0, decrease it and go on;
  otherwise move the thread from the ready queue to the semaphore's, and
  call `sched()`.
- V (*verhogen*, raise): if a thread waits, move it back to the ready
  queue; otherwise increase the counter.

Each thread has a *private* semaphore, at 0, for waits of its own: to
sleep, a thread goes into the timer queue and does a P on it, and the
scheduler does the V when the time comes (`privP`, `privV`, in `sem.h`).
In this step nobody waits yet: the programs only compute. Waiting comes
with the system calls.

## The code

**`process.c`**, the parts this step uses:
1. `initProcessTable` empties the table.
2. `createProcess` takes a free slot and a pid (`allocPid`: the slot
   plus 1000 × a generation, so that a reused slot gets a new pid), and
   calls `spawnProcess`.
3. `spawnProcess` is the long one. Read its comments in order:
   - it checks the ELF image: the program headers, and segments that start
     at `0x40000000`, where every program lives;
   - a new page directory. Its first entries are copied from the
     kernel's: the kernel is in every address space, so an interrupt
     finds it there;
   - page tables for the top of the address space. From the top down:
     the window on the page tables (step 2's last 4 MB), the process's
     info pages, its kernel stack (4 pages), its user stack (256 pages,
     given on demand);
   - the segments copied in, and the initial stack: `argc`, `argv`, the
     environment, as Linux lays them out, so that the C library finds
     them (`buildInitialStack`);
   - the tss: the page directory, ring 3's selectors, EFLAGS (IF, and
     IOPL 3 for a module), and `initStack`;
   - last, `readyQueueInsert`: from now on the scheduler may pick it.
4. `initStack`, at the end of the file.

The rest of the file is the end of a process (`endProcess`,
`killProcess`, `reapZombies`), with the system calls.

**`softtaskswitch.c`.** The FPU first: `fpu_init` at boot, `fpu_save`.
Then `startThread`, and `switchTo`. Read `switchTo` against the five
steps above. Its trick is the `asm` with `pushl` and `ret`: they jump to
new's EIP, and label `1:`, right after them, is where old will come
back.

**`procqueue.c`.** Queues of threads, over step 3's lists. A thread
knows the queue it is in (`queue`). The timer queue is ordered by time
to wake.

**`sched.c`.** `initScheduler`, the two queues, `timerQueueDue`
(step 5's `pit_handler` asks it), and `sched` at the end:
1. it wakes the sleepers whose time has come;
2. it frees the memory of processes that ended;
3. it takes the next ready thread, skipping the idle one;
4. it switches.

**`sem.c`.** The table of semaphores; a spinlock in each (`__lock`, with
`bts`); `__OS_sem_P` and
`__OS_sem_V`. The rest (owners, user semaphores) comes with the system
calls.

**`main.c`.** Its blocks: `fpu_init`, at the start; `initProcessTable`
and `initScheduler`; `__OS_sem_initSemaphores`; then, after the timer:
- `tsksw()`, at the top of the file: the kernel becomes process 0. It
  gets a descriptor and a tss, enters the ready queue, and loads the
  task register with `THEtss`'s GDT entry;
- the loop over the boot modules: `createProcess` for each ELF;
- `enable_irq(0)`: the first tick will call `sched()`;
- the idle loop: `hlt`, for ever.

## Build, boot, check

```sh
tutorial/check-step.sh 6
```

7 stubs: the system calls' traps, IPC, the trace, the futexes. The
check looks for `AAAAAB` and `BBBBBA`: a switch from A to B and one from
B to A, after a few letters each.

Each program writes 400 letters, then turns in an empty loop, still
taking its turns. It cannot end: ending a process is a system call.

## The tour

```sh
tutorial/tour.sh 6
```

It loads the program's symbols too (`add-symbol-file`), so that gdb can
stop in `letters`. It stops five times:
1. **After `tsksw`:** process 0 is `kernel`, one thread is ready, and
   QEMU shows the task register: a 32-bit TSS, at `THEtss`.
2. **After the first `createProcess`:** letters A has pid 1, a page
   directory of its own, and a tss whose EIP is `startThread`.
3. **The first switch,** from pid 0 to pid 1, at the first tick. Then in
   `letters`, in ring 3: CS `0x1b`, IOPL 3, IF set; argv as the kernel
   built it (`argv[0]` is the module's file name), and ESP near the top
   of the address space.
4. **A tick in the middle of the program:** on the kernel stack, the
   five words the processor pushed (the program's EIP, CS, EFLAGS, ESP
   and SS). The handler runs on the kernel stack that `THEtss.esp0`
   gives.
5. **A timeline:** the first eight switches, with the tick of each.
   They come every 10 ticks, A to B and B to A, never to the idle thread.

## In the book

*The MyNOS Reference Manual*, appendix A (`doc/manual/appendix-a-microkernel.md`):
- A.4, "Processes and threads": the descriptor, the pid's generations,
  `switchTo`, the FPU;
- A.5, "The scheduler";
- A.6, "Semaphores".

Intel's manuals (appendix J.2), volume 3: chapter 5, "Protection" (the
rings, and IOPL), and chapter 7, "Task Management" (the TSS).
