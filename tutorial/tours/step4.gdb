# Step 4's tour: the PICs remapped, the IDT, the first interrupt, an exception
define gate
  printf "IDT[0x%02x]: selector 0x%02x, access 0x%04x, handler 0x%08x  ", $arg0, IDT[$arg0].gate.selector, IDT[$arg0].gate.access, (IDT[$arg0].gate.offset_high << 16) | IDT[$arg0].gate.offset_low
  info symbol (IDT[$arg0].gate.offset_high << 16) | IDT[$arg0].gate.offset_low
end

break init_pics
continue
echo \n== 1. The PICs as the boot loader left them: the master's IRQs on\n
echo ==    vectors 0x08-0x0f (irq_base), the same as the processor's exceptions\n
monitor info pic
finish
echo \n== 2. After init_pics: the master's IRQs on 0x20-0x27, the slave's on\n
echo ==    0x28-0x2f; every line masked (imr=ff)\n
monitor info pic

break calibrateDelayLoop
continue
echo \n== 3. init_idt has filled the IDT and loaded it. A few gates:\n
gate 0
gate 13
gate 14
gate 0x20
gate 0x80
echo == (access 0x8e00: present, DPL 0, 32-bit interrupt gate; 0xee00: DPL 3,\n
echo ==    so a program in ring 3 may use int 0x80)\n
printf "IDTR: base 0x%x, limit 0x%x (256 entries of 8 bytes, minus 1)\n", loadidt.idt, loadidt.limit
printf "eflags = 0x%x: IF (0x200) is %s\n", $eflags, ($eflags & 0x200) ? "set, sti done" : "clear"

break delayCalibInt
continue
echo \n== 4. The first interrupt: the timer (IRQ 0), now on vector 0x20\n
gate 0x20
echo == The PIC has it "in service" (isr=01) until the handler sends the EOI:\n
monitor info pic
echo == What the processor pushed (eip, cs, eflags): on the stack, above\n
echo ==    delayCalibInt's frame (ebp, return address: 8 bytes), the push of ds\n
echo ==    (2 bytes) and the pusha (32) of pit_delay_ISR:\n
x/3wx $ebp + 42
echo == The instruction the interrupt came after:\n
info symbol *(unsigned *)($ebp + 42)
delete

echo \n== (the calibration goes on, 100 ticks a second; then main.c prints its result)\n
break print_ulong
continue
echo \n== 5. An exception: we write ud2 (0f 0b), an invalid instruction,\n
echo ==    where the processor is, and let it run\n
set $where = $pc
printf "ud2 at 0x%x\n", $where
set {unsigned short} $pc = 0x0b0f
break idt.c:exception
continue
echo == Vector 6 took it to _int6, and _int6 to exception():\n
gate 6
printf "what = %s, eip = 0x%x (we wrote ud2 at 0x%x)\n", what, eip, $where
