# Step 2's tour: the page directory and tables start.asm made
break mynos_main
continue
echo \n== 1. Paging is on: CR3 holds the page directory's physical address\n
printf "CR0 = 0x%x (bit 31: paging), CR3 = 0x%x\n", $cr0, $cr3
echo \n== 2. The directory's entries in use: 0 (the first 4 MB, the kernel),\n
echo ==    1022 (the kernel's stack) and 1023 (the page tables themselves)\n
printf "entry 0    = 0x%08x\n", *(unsigned *)0x100000
printf "entry 1022 = 0x%08x\n", *(unsigned *)(0x100000 + 1022 * 4)
printf "entry 1023 = 0x%08x\n", *(unsigned *)(0x100000 + 1023 * 4)
echo == (an entry: the page table's address, then flags: 0x3 present + writable,\n
echo ==    0x20 "accessed", set by the processor when it used the entry)\n
echo \n== 3. The first page table maps the first 4 MB onto themselves:\n
x/4wx 0x101000
echo \n== 4. The stack: esp is near the top of the 4 GB, in the page the\n
echo ==    last-but-one table maps to 0x104000\n
printf "esp = 0x%x\n", $esp
echo \n== 5. What QEMU sees mapped (its monitor's info mem):\n
monitor info mem
