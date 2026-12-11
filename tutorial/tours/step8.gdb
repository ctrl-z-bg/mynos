# Step 8's tour: the native trap, a port and a channel in the kernel's
# tables, and a long message: one frame in two address spaces
set filename-display basename
define gate
  printf "IDT[0x%02x]: access 0x%04x, handler 0x%08x  ", $arg0, IDT[$arg0].gate.access, (IDT[$arg0].gate.offset_high << 16) | IDT[$arg0].gate.offset_low
  info symbol (IDT[$arg0].gate.offset_high << 16) | IDT[$arg0].gate.offset_low
end
# the physical frame of linear address $arg1 in process slot $arg0: its
# page directory, then a page table, read in physical memory with QEMU's
# monitor (xp): another process's tables are not mapped in this one
python
import gdb, re
def xp(addr):
    out = gdb.execute("monitor xp /wx 0x%x" % addr, to_string=True)
    return int(re.search(r":\s*(0x[0-9a-f]+)", out).group(1), 16)
class FrameOf(gdb.Command):
    def __init__(self): super().__init__("frame_of", gdb.COMMAND_USER)
    def invoke(self, arg, from_tty):
        slot, va = [int(gdb.parse_and_eval(a)) for a in gdb.string_to_argv(arg)]
        pd = int(gdb.parse_and_eval("(unsigned)processTable[%d]->tss->pgdir" % slot))
        pt = xp(pd + (va >> 22) * 4) & ~0xfff
        pte = xp(pt + ((va >> 12) & 0x3ff) * 4)
        print("pid %d, 0x%08x: frame 0x%x, %s" % (slot, va, pte & ~0xfff,
              "writable" if pte & 2 else "read-only"))
FrameOf()
end

break _mynos_syscalls_trap_TRAP
continue
echo \n== 1. The first native call: echo asks for port 5, with int $0x90\n
gate 0x90
printf "pid %d: eax %d (allocPortP), ebx %d (the port)\n", currThread->pid, $eax, $ebx
delete

break __OS_ipc_send
continue
echo \n== 2. The client's first send. Before it, connect and listen made a\n
echo ==    channel; in the kernel's tables:\n
set $p = 'port.c'::pTable.table[5]
printf "port 5: id %d, owner pid %d, requests waiting %d\n", $p->id, $p->owner, $p->wrP - $p->rdP
set $chan = 'channel.c'::cTable.table[0]
printf "channel slot 0: id %d; end %d (c1) is read by pid %d, end %d (c2) by pid %d\n", $chan->id, $chan->id, $chan->c1->receiver, $chan->id + 1, $chan->c2->receiver
printf "send(%d, \"%s\", %d): from end %d, so to the queue that pid %d reads\n", c, (char *)start, size, c, $chan->c1->receiver
delete

# ipc.c:80, the TRACE after the pages are mapped into the receiver
break ipc.c:80 if size > 8
continue
echo \n== 3. The long message, 12288 bytes from the client's buffer, now also\n
echo ==    mapped into echo, at an address of echo's (__OS_mapPagesTo):\n
set $buf = (unsigned)start
set $echo = destpageaddr + ($buf & 0xfff)
frame_of 2 $buf
frame_of 1 $echo
frame_of 2 $buf+4096
frame_of 1 $echo+4096
echo == The same frames in both, read-only: copy-on-write\n
continue
echo \n== 4. echo's reply, the same 12288 bytes in capitals: echo wrote them\n
echo ==    over the message, and each page it wrote was copied for it\n
printf "send(%d, 0x%x, %d) from pid %d\n", c, start, size, currThread->pid
frame_of 1 $echo
frame_of 2 $buf
echo == echo's page is a new frame, its copy (read-only again: this reply\n
echo ==    shares it with the client in turn); the client's is the old one\n
printf "pages echo got copied on write: %u\n", processTable[1]->faultsCow
