# Bug hunt: the page tables of 2002

After step 3. Build and boot the kernel with the bug:

```sh
tutorial/build-step.sh 3 page-tables
MON="info mem" BUILD=0 tutorial/check-step.sh 3 page-tables
```

This build also sets the scene of the real bug. Before paging is turned
on, it fills the 16 KB where the page directory and tables go with what
a boot loader may leave in memory: the characters of a compiler's
version, `"14.2"`. QEMU's `-kernel` gives zeroed memory; GRUB does not.

## The symptom

The kernel prints exactly what it prints without the bug. Its
checks pass. But QEMU's `info mem` shows a different memory map from
the clean step 3's:

```
0000000000000000-0000000000400000 0000000000400000 -rw
0000000000400000-0000000000419000 0000000000019000 -r-
00000000007fe000-0000000000819000 000000000001b000 -r-
0000000000bfe000-0000000000c19000 000000000001b000 -r-
0000000000ffe000-0000000001019000 000000000001b000 -r-
...
```

Compare with `MON="info mem" tutorial/check-step.sh 3`. There are two
differences:
- **Regions every 4 MB** that the kernel never mapped.
- **The GDT's pages** (`0x400000`) are now **read-only**. Once a later
  step's `main.c` sets `CR0.WP`, the kernel's own writes there will fault. On
  real hardware with GRUB, the machine reset in a loop.

## A hint

A new region every 4 MB means one **page directory entry** each. The
kernel's `init_memory` makes page tables only for directory entries
that are *free* (`__IS_PAGE_TABLE_FREE`). Who is supposed to make every
entry free before that? Look at what that code actually writes, byte by
byte.

You can watch it with gdb. Break where the directory is cleared, then
look at an entry far from the ones the kernel uses:

```
tutorial/build-step.sh 3 page-tables
# in tour.sh, use step 3's kernel with the bug, or by hand:
#   qemu-system-i386 -kernel tutorial/out/step3-page-tables/mynos-core/kernel/kernel.elf -s -S ...
#   (gdb) break clear_page_table
#   (gdb) x/wx 0x100000 + 300*4
```

---

*Stop here if you want to find it yourself.*

---

## The fix, and its story

`clear_page_table` as it was written in 2002:

```nasm
clear_page_table:
	add	edi, 3		; the entry's last byte
	mov	ecx, 1024
.loop:
	mov	BYTE [edi], 0
	add	edi, 4		; next entry
	loop	.loop
	ret
```

It clears **one byte in four**: the high byte of each entry. The
low byte, which holds the *present* bit, keeps whatever was in memory.
Here that is the `'1'` of `"14.2"`, `0x31`, an odd number: present. So
every entry says "present, page table at `0x2e3000`" (the rest of
`"14.2"`). `init_memory` sees no free entry to fill, and the kernel uses
garbage as page tables.

The fix (2026-11-19) clears each entry whole:

```nasm
clear_page_table:
	mov	ecx, 1024
.loop:
	mov	DWORD [edi], 0
	add	edi, 4		; next entry
	loop	.loop
	ret
```

**Why it hid for 24 years.** QEMU's `-kernel` loader gives zeroed
memory, so clearing the high byte of a zero changed nothing. The bug
showed only when the first ISO was made with GRUB 2. GRUB leaves its
own data in that memory; the page directory held GCC's version string.
The machine reset in a loop at "Booting 'MyNOS'". The hunt that found
it:
- QEMU's `-no-reboot -d int` showed a page fault in `init_memory`;
- a gdb watchpoint on the page directory showed `clear_page_table`
  writing it.

It is told in `doc/JOURNAL.md`, 2026-11-19, "Two bugs of 2002 that only
GRUB could see". The second bug of that entry, the GDT loaded without
reloading the segment registers, is step 3's too.

**The lesson.** "Memory starts at zero" is a property of one loader, not
of the machine. Code that sets up a structure must write all of it.
