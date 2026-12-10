# Step 2: paging

**What you will see.** The same words as step 1, but the kernel now runs
with paging on, and its stack has moved to the top of the 4 GB. The
screen does not show it; the check does, by reading the processor's
`CR0` from QEMU's monitor:

```
ok    Welcome to MyNOS
ok    CR0=80000011
```

**The files.** No new file: step 2 is the block between `@step paging`
and `@end` in `start.asm`.

## The concepts

**Two-level paging (i386, 4 KB pages).** With paging on, every address
the program uses is *linear* and is translated to a physical one. A
32-bit linear address is split into three parts:

| bits 31-22 | bits 21-12 | bits 11-0 |
|---|---|---|
| entry in the **page directory** (1024 entries) | entry in a **page table** (1024 entries) | offset in the 4 KB page |

- `CR3` holds the directory's physical address.
- Each directory entry gives a page table's physical address and flags,
  and covers 4 MB.
- Each table entry gives a page's physical address and flags, and
  covers 4 KB.

The flags:
- bit 0: present;
- bit 1: writable;
- bit 2: reachable by user programs;
- bit 5: accessed, set by the processor.

**Turning it on** is setting bit 31 of `CR0` (PG), once `CR3` is set.
The very next instruction is already fetched through the tables. So the
code that turns paging on must be mapped at the same address it runs
at: here the first 4 MB are mapped onto themselves (*identity mapping*).

**MyNOS's layout.** `start.asm` builds the tables at fixed physical
addresses, just above 1 MB:

| Physical | What |
|---|---|
| `0x100000` | the page directory |
| `0x101000` | the first page table: the first 4 MB, identity-mapped (the kernel, the screen) |
| `0x102000` | the last-but-one table (directory entry 1022): the kernel's stack page |
| `0x103000` | the last table (entry 1023): maps the page tables themselves |
| `0x104000` | the kernel's stack page |

The last table is the trick that lets the kernel edit its own tables
once paging is on. Its entry 0 maps the first page table, its entry 1022
the last-but-one, its entry 1023 itself. Every page table therefore
appears in the last 4 MB of the linear space. `mem/mem.h`'s macros
(`__GET_PAGE_TABLE_ENTRY`...) reach them there.

## The code

In `start.asm`, the block marked `paging`:
1. `clear_page_table` five times: directory and tables, every entry not
   present. (Mind how: [the bug hunt](bugs/page-tables.md) is about
   it.)
2. `NEW_ENTRY_IN_PAGE_DIR`: entries 0, 1022, 1023.
3. Directory entry 1022's table also maps, at its entry 1023, the
   directory itself.
4. The last table: entries 0, 1022, 1023 as above.
5. `.load_pt`: the first table's 1024 entries, page `i` to address
   `i × 4096`, present and writable.
6. Entry 1022 of the last-but-one table: the stack page `0x104000`.
7. The new `esp`: `1023 × 4 MB − 4 KB − 1`, the top of the stack page
   at its linear address.
8. `CR3 ← 0x100000`, then `CR0 |= 0x80000000`.

Mind the stack. `ebx` (the multiboot pointer) is popped from the old
stack and pushed again on the new one, for `mynos_main`.

## Build, boot, check

```sh
tutorial/check-step.sh 2
MON="info mem" BUILD=0 tutorial/check-step.sh 2
```

QEMU's `info mem` shows what is mapped:

```
0000000000000000-0000000000400000 0000000000400000 -rw
00000000ffbfe000-00000000ffc01000 0000000000003000 -rw
00000000ffffe000-0000000100000000 0000000000002000 -rw
```

- The first 4 MB.
- From `0xffbfe000`, through directory entry 1022's table: the stack
  page, then the directory itself, then (entry 1023's table, from
  `0xffc00000`) the first page table.
- The top 8 KB: the last two tables, seen through the last one.

## The tour

```sh
tutorial/tour.sh 2
```

At `mynos_main` it shows:
- `CR0` and `CR3`;
- directory entries 0, 1022 and 1023 (`0x00101023`: table `0x101000`,
  present, writable, accessed);
- the first table's entries mapping pages 0, 1, 2, 3 onto themselves;
- `esp` at `0xffbfef..`;
- QEMU's own view of the mappings.

## In the book

*The MyNOS Reference Manual*, appendix B (`doc/manual/appendix-b-memory.md`):
- B.2, "The linear address space": the map the paging block begins;
- B.3, "How the kernel reaches the page tables": the directory's last
  entry, pointing to itself;
- B.7, "Page table entries and the page fault": the bits of an entry.
