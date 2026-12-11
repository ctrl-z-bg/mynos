# Step 6's tour: the kernel becomes process 0, two processes are made,
# the first switch to ring 3, a tick that interrupts a program, and the
# switches of the first rounds
add-symbol-file tutorial/out/step6/programs/letters

break tsksw
continue
finish
echo \n== 1. tsksw: the kernel is now process 0, the idle thread, the only one\n
echo ==    in the ready queue; the processor's task register points at THEtss\n
printf "processTable[0]: \"%s\", pid %d; ready threads: %u\n", processTable[0]->name, processTable[0]->pid, readyQueueNElem()
pipe monitor info registers | grep '^TR '

break createProcess
continue
finish
echo \n== 2. createProcess made "letters A" (its pid, above): its own page\n
echo ==    directory, and a tss to start it the first time from startThread\n
set $p = processTable[1]
printf "pid %d, page directory at 0x%x (physical), alive %d\n", $p->pid, $p->tss->pgdir, $p->isAlive
printf "tss: eip 0x%x ", $p->tss->eip
info symbol $p->tss->eip
printf "     esp 0x%x, on its kernel stack, where initStack wrote the frame\n", $p->tss->esp
echo ==    that startThread pops: gs fs es ds, then eip cs eflags esp ss for iret\n
printf "ready threads: %u (the idle thread and letters A)\n", readyQueueNElem()
delete

break switchTo
continue
echo \n== 3. The first tick has called sched(), and sched the switch:\n
printf "from pid %d (%s) to pid %d\n", old->pid, processTable[old->pid]->name, new->pid
delete
break letters
continue
echo == In the program now, in ring 3:\n
printf "cs = 0x%x: privilege level %d; eflags 0x%x: IOPL %d, IF %d\n", $cs, $cs & 3, $eflags, ($eflags >> 12) & 3, ($eflags >> 9) & 1
printf "argc %d, argv[0] \"%s\", argv[1] \"%s\"; esp 0x%x, the top of its stack\n", sp[0], ((char **)(sp + 1))[0], ((char **)(sp + 1))[1], $esp
delete

break pit_handler
continue
echo \n== 4. A tick interrupts the program. From ring 3 the processor also\n
echo ==    switched stack (to the tss's esp0) and pushed ss and esp:\n
printf "eip 0x%x, cs 0x%x, eflags 0x%x, esp 0x%x, ss 0x%x\n", *(unsigned *)($ebp + 40), *(unsigned *)($ebp + 44), *(unsigned *)($ebp + 48), *(unsigned *)($ebp + 52), *(unsigned *)($ebp + 56)
info symbol *(unsigned *)($ebp + 40)
printf "the handler runs on the kernel stack: esp 0x%x (THEtss.esp0 0x%x)\n", $esp, THEtss.esp0
delete

echo \n== 5. The first switches, a timeline: the tick, and who goes to whom\n
break switchTo
commands
  silent
end
set $i = 0
while $i < 8
  continue
  printf "tick %5u: pid %d -> pid %d\n", timerTicks, old->pid, new->pid
  set $i = $i + 1
end
