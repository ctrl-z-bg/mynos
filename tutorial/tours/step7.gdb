# Step 7's tour: the gate of int 0x80, what the trap finds on the kernel
# stack, every system call of hello as strace would show them, and fork
add-symbol-file tutorial/out/step7/programs/hello
set filename-display basename
define gate
  printf "IDT[0x%02x]: access 0x%04x, handler 0x%08x  ", $arg0, IDT[$arg0].gate.access, (IDT[$arg0].gate.offset_high << 16) | IDT[$arg0].gate.offset_low
  info symbol (IDT[$arg0].gate.offset_high << 16) | IDT[$arg0].gate.offset_low
end

break _linux_syscalls_trap_TRAP
continue
echo \n== 1. hello's first system call. The gate of int 0x80 has DPL 3\n
echo ==    (access 0xee00), so ring 3 may use it:\n
gate 0x80
echo == The trap's first instruction: on the kernel stack, what int 0x80 pushed\n
printf "eip 0x%x, cs 0x%x, eflags 0x%x, esp 0x%x, ss 0x%x\n", ((unsigned *)$esp)[0], ((unsigned *)$esp)[1], ((unsigned *)$esp)[2], ((unsigned *)$esp)[3], ((unsigned *)$esp)[4]
echo == The instruction before the eip, in musl's code:\n
x/i ((unsigned *)$esp)[0] - 2
printf "the call's number, in eax: %d (set_thread_area: musl sets up its TLS)\n", $eax
printf "its arguments, in ebx, ecx, edx, esi, edi, ebp: ebx 0x%x\n", $ebx
delete

echo \n== 2. hello's system calls, from this one to its end: the caller's thread\n
echo ==    id, then the kernel's function and its arguments. (Only the calls\n
echo ==    that come from the trap: writev, for one, calls write itself.)\n
rbreak ^_linux_syscall_
python
for b in gdb.breakpoints():
    b.silent = True
end
# the trap's code ends where writev starts (gcc keeps the source's order)
set $trap = (unsigned)_linux_syscalls_trap_TRAP
set $trapend = (unsigned)_linux_syscall_writev
# until pid 1's exit
set $done = 0
while !$done
  continue
  set $ret = *(unsigned *)($ebp + 4)
  if $ret > $trap && $ret < $trapend
    printf "%-10d ", currThread->tid
    pipe frame 0 | head -1 | sed 's/^#0 *//; s/ at [a-z_]*\.c:[0-9]*$//'
    set $done = currThread->tid == 1 && $pc - (unsigned)_linux_syscall_exit < 32
  end
end
delete

echo \n== 3. At pid 1's exit. fork had given pid 2 a page directory of its own\n
echo ==    over the same frames, read-only in both: each frame one of them\n
echo ==    wrote was copied for it (copy-on-write)\n
printf "pid 1: page directory 0x%x, pages copied on write %u\n", processTable[1]->tss->pgdir, processTable[1]->faultsCow
printf "pid 2: its descriptor %s\n", processTable[2] ? "is still there" : "is gone: wait4 collected its status (7) and freed it"
