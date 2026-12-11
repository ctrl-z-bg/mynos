# Step 5's tour: the PIT at 1000 Hz, the CMOS clock, the random pool,
# and the ticks (which the kernel itself starts only with the scheduler)
define gate
  printf "IDT[0x%02x]: handler 0x%08x  ", $arg0, (IDT[$arg0].gate.offset_high << 16) | IDT[$arg0].gate.offset_low
  info symbol (IDT[$arg0].gate.offset_high << 16) | IDT[$arg0].gate.offset_low
end

break init_pit if freq == 1000
continue
echo \n== 1. main calls init_pit (the calibration called it too, at 100 Hz).\n
echo ==    The calibration left its own handler on the timer's vector, and\n
echo ==    IRQ 0 masked again (bit 0 of imr):\n
gate 0x20
monitor info pic
printf "init_pit(%d, %d): divisor %d = 1193181 / %d\n", freq, channel, 1193181 / freq, freq

break time.c:95
continue
echo \n== 2. set_vector has given the vector to pit_ISR, the kernel's handler:\n
gate 0x20
echo == time_init has read the CMOS clock (register 0x0B's bit 2 is 0: BCD,\n
echo ==    so 0x59 means 59) and turned it into seconds since 1970:\n
printf "regb = 0x%02x (binary %d, 12-hour %d)\n", regb, binary != 0, h12 != 0
printf "%u-%02u-%02u %02u:%02u:%02u UTC = boot_epoch %u\n", year, mon, day, hour, min, sec, boot_epoch

break random.c:155
continue
echo \n== 3. random_init has stirred the pool: the time stamp counter, the clock,\n
echo ==    the processor's generator if it has one. The first words of the pool\n
echo ==    (they started as SHA-256's initial values, 0x6a09e667 0xbb67ae85):\n
printf "pool: 0x%08x 0x%08x ...; %u events waiting to be compressed\n", pool[0], pool[1], nevents
delete
finish

echo \n== 4. The kernel unmasks IRQ 0 only just before the first thread runs (a\n
echo ==    later step): pit_handler calls the scheduler. We do it by hand,\n
echo ==    with interrupts off (cli), and write an idle loop where main goes on\n
echo ==    (sti; hlt; jmp back to hlt):\n
set $eflags &= ~0x200
call enable_irq(0)
set {unsigned int} $pc = 0xfdebf4fb
x/3i $pc
break pit_handler
continue
printf "the first tick: timerTicks = %u (pit_handler has not counted it yet)\n", timerTicks
echo == What the processor pushed (eip, cs, eflags), above pit_handler's frame\n
echo ==    (ebp, return address: 8 bytes) and pit_ISR's pushal (32 bytes):\n
x/3wx $ebp + 40
info symbol *(unsigned *)($ebp + 40)
echo == (the instruction after the hlt: the processor slept until the tick)\n

ignore $bpnum 999
continue
echo \n== 5. A thousand ticks later: one second of the machine's time\n
printf "timerTicks = %u: %u s and %u ms since IRQ 0 was unmasked\n", timerTicks, timerTicks / 1000, timerTicks % 1000
printf "time_now(CLOCK_REALTIME) would say %u s since 1970:\n", 'time.c'::boot_epoch + timerTicks / 1000
eval "shell date -u -d @%u", 'time.c'::boot_epoch + timerTicks / 1000
printf "each tick added an event to the random pool: %u waiting now (16 make a compression)\n", 'random.c'::nevents
