# Step 3: memory

**What you will see.**

```
Welcome to MyNOS 1.0.1+... (i386)

DMA area (64 KB, ISA): 0x110000
Alloc 65536 bytes (16 pages) for the GDT, starting from linear page 0x400000
Allocating the first 255 PTs... done
Physical Memory : 31 MB
992 bytes allocated for memory map
```

**The files.**
- `mem/`: `physicalmem.c`, `mem.c`, `pager.c`, `dynalloc.c`,
  `externalmem.c`, `lmemtrack.c`;
- `gdt.c`;
- `list.c`;
- in `main.c`, the blocks marked `memory`: the boot loader's structures
  reserved, `init_memory()`, the two lines on the memory's size.

## The concepts

**Physical memory, page by page.** The kernel keeps one bit per 4 KB
physical page: the *bitmap*, at a fixed physical address. QEMU's 32 MB
count as 31 (`mem_upper` in whole MB, plus the first): 7936 pages, 992
bytes. Its parts:
- `pmem_set` marks a page used;
- `pmem_findAFreePhysicalPage` finds a free one;
- `pmem_createPhyMemManager` builds the faster structures used from then
  on.

At boot the used pages are:
- everything below `_asm_first_free_physical_page_address` (4 MB: the
  kernel, its tables, the screen, the BIOS);
- what the boot loader passed: its multiboot structure and the modules.

`main.c` reserves the latter with `mem_reserveAtBoot` *before*
`init_memory`, because the bitmap could otherwise be built on top of
them.

**Linear memory: asking for pages.** `__OS_askPages(n, ...)` finds `n`
free linear pages in the kernel's gigabyte and gives each a free
physical page, writing the table entries. Directory entries 0 to 254
(the first gigabyte) are the kernel's. `init_memory` makes all their
page tables at once, so that every process can share them later by
copying the directory entries.

**A DMA area.** The ISA DMA controller (the Sound Blaster's, the floppy's)
reaches only the first 16 MB, and cannot cross a 64 KB boundary.
`reserve_dma_area` sets 64 KB aside early, while low memory is still
free.

**The GDT.** In protected mode a segment register holds a *selector*,
an index into the Global Descriptor Table. Each descriptor gives a
segment's base, limit and privilege. MyNOS uses flat segments (base 0,
4 GB):
- `0x08`: kernel code;
- `0x10`: kernel data;
- then the users' code and data at privilege 3;
- a task state segment (TSS), which later tells the processor the
  kernel stack to use on an interrupt.

Until `_init_gdt` the kernel runs on the boot loader's GDT. The JOURNAL
has a bug about that moment (2026-11-19, "Two bugs of 2002"): MyNOS
loaded its own GDT but did not reload the segment registers. That went
unnoticed while QEMU's loader happened to use the same selectors.

**The kernel's heap.** `dynalloc.c`'s `kmalloc`/`kfree` serve small
blocks from pages that `__OS_askPages` gives.

## The code

Follow `init_memory()` (`mem/mem.c`) from the top:
1. the bitmap: all free, then the used pages set;
2. `reserve_dma_area()`;
3. the modules above 4 MB mapped at linear = physical;
4. `_init_gdt()` (`gdt.c`): 16 pages asked, the descriptors written,
   `lgdt`, then the segment registers reloaded with a far jump;
5. the kernel's 255 page tables;
6. two entries of the last-but-one table tagged as taken (for mapping
   another process's directory, and for copy-on-write);
7. `pmem_createPhyMemManager()`.

## Build, boot, check

```sh
tutorial/check-step.sh 3
```

Now 11 stubs, all of later steps: the semaphores, the processes, the
scheduler, the trace.

## The tour

```sh
tutorial/tour.sh 3
```

It stops four times:
1. **At `init_memory`:** the boot loader's GDT, at a BIOS address, and
   the selectors it left in CS and DS.
2. **At `_init_gdt`:** the bitmap, built: its address and size, the free
   pages, and its first bytes. Up to 4 MB every page is taken (`0xff`),
   then all are free. The DMA area is inside the first 4 MB.
3. **After `_init_gdt`:** QEMU's GDTR now points at `0x400000`, 16 pages
   that `__OS_askPages` gave. The four flat descriptors, decoded: base 0,
   a limit of 4 GB counted in pages, DPL 0 for the kernel's and 3 for the
   users', code and data. Then the frames behind the GDT's first two
   pages, read through the window on the page tables (step 2's entry
   1023).
4. **Before `pmem_createPhyMemManager`:** the directory's present
   entries, 0 to 254 and step 2's two; entry 255 empty; and the free
   pages, 16 and 254 fewer.

## In the book

*The MyNOS Reference Manual*:
- appendix B (`doc/manual/appendix-b-memory.md`): B.4, "Physical
  memory: a bitmap and reference counts"; B.5, "Linear space: who gets
  which addresses"; B.6, "The kernel heap: kmalloc and kfree";
- appendix A.3, "The processor's tables" (`doc/manual/appendix-a-microkernel.md`):
  the GDT, and why `_init_gdt` reloads every segment register.

## Then: the bug hunt

[The page tables of 2002](bugs/page-tables.md): a bug that lived in
`start.asm` from 2002 to 2026, invisible under QEMU.
