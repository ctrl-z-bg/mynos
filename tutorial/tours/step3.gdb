# Step 3's tour: the bitmap of physical pages, MyNOS's own GDT, the
# kernel's 255 page tables, and the pages behind a linear address
define desc
  set $lo = ((unsigned *)gdt_addr)[2 * $arg0]
  set $hi = ((unsigned *)gdt_addr)[2 * $arg0 + 1]
  printf "GDT[%d], selector 0x%02x: 0x%08x 0x%08x  base 0x%x, limit 0x%x%s, DPL %d, %s\n", $arg0, $arg0 * 8, $hi, $lo, ($lo >> 16) | (($hi & 0xff) << 16) | ($hi & 0xff000000), ($lo & 0xffff) | ($hi & 0xf0000), ($hi & 0x800000) ? " pages" : " bytes", ($hi >> 13) & 3, ($hi & 0x800) ? "code" : "data"
end

break init_memory
continue
echo \n== 1. Before init_memory: the boot loader's GDT, and its selectors\n
pipe monitor info registers | grep '^GDT\|^CS \|^DS '
printf "memory: %u MB, from multiboot's mem_upper (start.asm)\n", _asm_global_mem_size

break _init_gdt
continue
echo \n== 2. The bitmap is built: one bit per physical page, at a fixed address\n
printf "bitmap at 0x%x, %u bytes for %u pages; free pages: %u\n", __memory_bitmap, __memory_bitmap_size, __total_phy_pages, __number_of_free_physical_pages
echo == its first bytes: 0xff, eight pages taken each, up to 4 MB (the kernel,\n
echo ==    its tables, the screen, the BIOS); from byte 128 (4 MB), free\n
x/8bx __memory_bitmap
x/8bx __memory_bitmap + 128
printf "the DMA area: 0x%x, below 16 MB and inside one 64 KB block\n", __dma_area

finish
echo \n== 3. After _init_gdt: MyNOS's own GDT, 16 pages that __OS_askPages gave\n
pipe monitor info registers | grep '^GDT\|^CS \|^DS '
desc 1
desc 2
desc 3
desc 4
echo == (flat segments: base 0, 4 GB; the kernel's at DPL 0, the users' at 3)\n
echo == The GDT's first two pages: linear 0x400000 and 0x401000; the page\n
echo ==    table window (0xffc00000) gives the frames behind them\n
printf "0x%x -> frame 0x%x\n", gdt_addr, *(unsigned *)(0xffc00000 + ((unsigned)gdt_addr >> 12) * 4) & ~0xfff
printf "0x%x -> frame 0x%x\n", (unsigned)gdt_addr + 4096, *(unsigned *)(0xffc00000 + (((unsigned)gdt_addr >> 12) + 1) * 4) & ~0xfff
delete

break pmem_createPhyMemManager
continue
echo \n== 4. The kernel's page tables: directory entries 0 to 254, all present\n
set $i = 0
set $n = 0
while $i < 1024
  if ((unsigned *)0x100000)[$i] & 1
    set $n = $n + 1
  end
  set $i = $i + 1
end
printf "present entries: %d (0-254: the kernel's gigabyte; 1022, 1023: the stack\n", $n
printf "    and the window on the tables); entry 255: 0x%x, empty\n", ((unsigned *)0x100000)[255]
printf "free pages now: %u: the GDT took 16, and 254 new tables one each\n", __number_of_free_physical_pages
echo ==    (entry 0's table, the first 4 MB, was start.asm's)\n
