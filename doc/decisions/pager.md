# Decision: the external pager

- **Issue:** mynos-vzp (phase 0: mynos-0ho; mynos-4d6 on the way)
- **Date:** 2026-11-23
- **Status:** accepted (2026-11-23: phases 0 to 3 of the plan: measure,
  the kernel's prerequisites, the mechanism, files mapped by `pagerd`;
  then phases 4 and 5: memory that goes to a swap, writable mappings);
  implemented the same day. The kernel asking `pagerd` for frames (a
  swap for all of memory) is left out, by choice.

## The question

Should the memory manager stay in the microkernel, or move out of it?
The processor answers part of it: only ring 0 writes CR3 and the page
tables, and the page fault reaches the kernel. Even L4 and seL4 keep
that. What can move out is the policy: what a page holds, and when.

## Choices

### 1. Mechanism in, policy out, for some regions only

The kernel keeps every page it manages today (programs, heaps, stacks,
copy-on-write) and its speed; a process may hand some regions of memory
to a pager in user space, whose faults wait for it. Moving all of it
out (seL4's untyped memory, an exokernel's library systems) would mean
writing again the kernel of 2002, which needed no correction of its
design, for little gain on one processor and QEMU's ample memory.

A consequence: the pager's own memory, the file system's and the disk
driver's are never paged, since nobody gives them to the pager. L4
needs sigma0 for that, and swap needs care not to deadlock: here both
come for free.

### 2. Measured first (mynos-0ho)

`tests/bench/bench` and the kernel's new fault counters (`ps -f`),
under KVM: a fault the kernel resolves cost 2.9 µs (1 µs after
mynos-4d6), an IPC round trip between processes 5.5 µs, 6.1 µs with a
page; a 4 KB read from a file service about 60 µs. A fault answered by
a pager costs a few microseconds more than one the kernel resolves, and
only in the regions given to it. A boot to the shell resolves about
8,000 faults, compiling a small program 4,700.

### 3. Told like a driver, not over a channel

The kernel tells the pager as it tells a driver of its IRQ: V on a
semaphore the pager waits on; the pager then asks which page
(`next`) and answers (`supply`). No message buffers on the fault's
path, and nothing the kernel must allocate per fault but an entry of a
fixed table (64) and a semaphore.

### 4. A token in the entry

An entry that is not present is ignored by the processor but for its
bit 0: bit 9 marks it the pager's, bits 12-31 hold a token the pager
chose. `fork` copies those entries as they are, and the child's faults
reach the pager with the same tokens: the pager answers whoever asks.

### 5. The kernel never waits in a system call

A call that touches a page not yet given fails as for an invalid
pointer, and a message cannot carry one. Waiting there would let a
pager hold a kernel lock's owner; a review of the locks held during
`copy_user` is the condition for allowing it.

### 6. The page moves, it is not copied

`supply` moves the pager's frame into the waiting process and leaves
the pager a fresh page at that address: no copy in the kernel, and the
pager can reuse one buffer.

### 7. pagerd: files, read-only

The first pager maps files (`Pager.map_file`, `mapcat`), read-only,
each page read from the file when first touched. In OCaml, a mapping is
a Bigarray over the region; addresses go as page numbers, since OCaml's
integers have 31 bits.

### 8. Taking a page back: query, evict, copy

Phases 4 and 5 add three operations, all on a page the pager gave and
the process holds alone: `query` reads and clears the processor's
Accessed bit (and reports Dirty), `evict` moves the frame back to the
pager and makes the entry the pager's again, with a token, `copy`
copies the page and clears Dirty. The policy is all in `pagerd`: a
budget of resident pages, the clock (second chance on Accessed), the
swap in a file of `/disk/swap`, write-back of shared mappings at
`sync`, `unmap` and eviction. A page shared after a `fork` is refused
by the three: the pager leaves it in memory, where the kernel's
copy-on-write handles it.

### 9. Only pagerd's memory goes to the disk

The swap holds the pages of `pagerd`'s regions (`Pager.alloc`, private
mappings), not the kernel's memory: a heap, a stack or a program still
cannot be paged out, and a machine out of frames still stops. Making
the kernel ask the pager for frames would put `pagerd` (and the file
services it reads through) on the path of every allocation: left out,
by choice, for now.

### 10. C's mmap of a file through pagerd

libmynos keeps the path of each open file and maps a file by asking
`pagerd` (pager/1, the same protocol as OCaml): read-only, `MAP_SHARED`
(changes to the file at `msync`, `munmap`) or `MAP_PRIVATE`. Anonymous
memory still comes from the kernel's `mmap`.

## What it does not do

No swap for the kernel's memory, no pages given before they are asked
for, no fault waiting inside a system call, no write-back of a shared
mapping when its program ends without `sync` or `unmap`.

## Pages shared between processes (2026-12-22, mynos-otuj.3)

- **Status:** the owner's mandate of 2026-12-22 (posix.md, phase 2);
  implemented the same day on the branch `posix`, what changed at the end

### What it costs today

`tools/bench-maps.sh`, x86-64 under KVM, a file of 740 KB (a `libc.so` with
libmynos in it: 185 pages) on the RAM disk, tmpfs and the FAT disk:

| | |
|---|---|
| a page of the kernel's own, touched | 0.8 us |
| a page from pagerd | 17 to 25 us |
| the file, by one program | 3 to 4.7 ms |
| the same, the file mapped already | the same |
| 8 programs at once | 25 to 41 ms |
| 8 programs' memory | 1450 to 1900 pages |

Each mapping reads the file again and has frames of its own: nothing is
shared, neither time nor memory.

### A. pagerd keeps the pages, the processes map them

pagerd has a cache: for each file mapped, its pages in frames of pagerd's
own. A fault is answered by mapping the cache's frame in the process, not by
moving one there. The kernel gains one operation, `share`: a frame of the
pager's mapped in a process that waits for it, or that would, several
consecutive pages in a call (the ones after the page asked for, if the cache
has them: a library is read in order, and most of a fault's cost is going
to pagerd and back). A frame already has a count of its uses, and a page a
mark that it is shared, from the IPC that lends pages.

- Read-only, and `MAP_PRIVATE`: mapped copy-on-write. The first write gives
  the process a page of its own, as after a fork: the kernel does that now.
- `MAP_SHARED`: mapped with its protection; all see one frame.

### B. Which file it is: a version from the file service

A page kept is right only while the file is as it was. MyNOS's files have
no dates, and a package upgraded has a new file under an old name. So the
file service says it, in fs/1's request 16, `identity`: (file, version) of
an open file.

- **Neither number is used again while the service runs.** The file's is not
  its place on the disk (a directory entry freed is taken by the next file):
  it is given when the service first opens the file, from a counter, and
  forgotten with the file (removed, renamed over). The version comes from
  one counter too, and is a new one after each write, truncation or opening
  with `o_trunc`.
- A service that ends and is started again counts anew: the two numbers are
  good only with the service's pid, which pagerd keeps beside them.
- **A service that does not answer it** (an older one, a package's: `invalid`,
  or an unknown request) means "not to be kept": each mapping has pages of
  its own, as before this. Never "unchanged".

pagerd asks at each `map`; a changed file is a new object in the cache, and
who had mapped the old one keeps it.
What `write` puts in a file already mapped is not seen by those mappings:
a difference from Linux, as today.

### C. Taking a page back

The clock goes over the cache's pages. One is given up when no process has
used it since the last look: `revoke` makes the entry of each process that
maps it the pager's again (it checks that the entry still has that frame: a
copy made by a write stays the process's). If more count the frame than
pagerd knows, the page is left where it is.

### D. After a fork

The child has its parent's entries: those present are shared already
(`arch_space_fork` leaves a shared page as it is), the others have the same
tokens. What pagerd does not know is that the child exists: libmynos's
handler tells it (`Forked`), while the parent waits, as for the descriptors
(posix.md, 7), and pagerd writes the child down as another user of each
region. So a region lives as long as one of them does, and `MAP_SHARED |
MAP_ANONYMOUS` is memory shared by a family of processes: a region without a
file, whose pages are supplied as any other's.

**The parent tells it too (2026-12-27, mynos-m3mx.3).** The child's word
alone lost a race, found by Wine's wineserver, which goes to the
background: it forks and its first process ends at once. When the child's
`Forked` came, its parent had ended, and its regions had gone with it
(the child's parent is 0 then: nothing to copy), their tokens free while
the child still had them in its entries; the next region took them (the
shared memory wineserver maps next), and the child's code, at its first
touch, was given that memory's pages: zeros where code should be. And a
dynamic program told nothing at all unless it had mapped a file itself:
libmynos knew only the mappings in its own list, not the program and the
libc that ld-mynos had mapped before it started (pagerd has regions of
those). Now: libmynos counts those (`AT_BASE` says ld-mynos started it),
and the parent, in its fork, before it can end, tells pagerd
`Forked_child CHILD`. pagerd takes it only for a child of the caller's
that is not another program yet: the kernel gives a fork's child its
parent's count of `execve`s, so pagerd writes that count down for the
child, and lets the regions go as for any program when it changes. The
child's `Forked` stays (older programs, and a parent that could not tell).
tests/dyn's `orphan` is that program.

### E. shm_open and memfd_create

Files of tmpfs, mapped shared: `shm_open` one of `/tmp/.shm-NAME`,
`memfd_create` one without a name.

A memfd's file (`/tmp/.memfd-...`) goes with its last descriptor, however
its programs ended (mynos-wqxt, 2026-12-23). tmpfs does it, as for a
`pipe`'s: pagerd has a descriptor while the file is mapped, so it stays till
then, and pagerd keeps none of its pages after. Nobody tells a service that
a program was killed: tmpfs looks once a second while there are such files
(`tmpfile`'s too), pagerd while files are mapped shared, whose last writes
so reach them within a second as well.

### F. A system call on a page not there yet

It fails today (5, above). libmynos touches the pages of a buffer that lies
in a mapping before it hands them to the kernel: `read`, `write`, `send`,
`recv` and their kin. Only in programs that have mapped something.

### Left out

Waiting for the pager inside the kernel; swap for a page a process has
written in a private mapping after it was shared (it stays in memory);
coherence between `write` and a mapping (done since: below).

### What it costs now

The same measure, the same day:

| | before | now |
|---|---|---|
| the file, the first time | 3 to 4.7 ms | 1.7 to 3.2 ms (read 16 KB at a time) |
| the same, kept already: a page | 17 to 25 us | 0.9 us |
| the same, whole | 3 to 4.7 ms | 0.16 ms |
| 8 programs at once | 25 to 41 ms | 2.4 to 9.3 ms (their start included) |
| 8 programs' memory | 1450 to 1900 pages | 25 to 125 |

pagerd stays as it is, in OCaml's bytecode: a trip to it, some 14 us, brings
16 pages. They stop at one in the swap (2026-12-28, mynos-m3mx.19): a private
mapping's page written first was the process's own, and taken back it is
in the swap, not the file's any more; mapped with the others from the file,
what the program wrote was lost (Wine's relocations of a DLL's tables).

**More pages a fault does not pay** (2026-12-30, mynos-m3mx.29). Since
mynos-m3mx.20 Wine's DLLs stay mapped through pagerd, so wineboot (a fresh
prefix, x86-64 under KVM, 4 processors) was counted in pagerd. It made 9510
faults:
- 3141 first writes to a private page, each a copy of its own;
- 6369 lends, 2140 of them a single page;
- 1682 reads from the file.

pagerd's CPU over the whole run was about 1 s. Reading 16 pages a time and
mapping up to 64 cut the faults to 7912 (17% fewer) and raised pagerd's
pages from 6033 to 8496 (41% more). wineboot took 32.8, 34.6 and 34.2 s as
it is, and 35.3, 34.7 and 33.3 s with the bigger numbers (alternating runs):
no gain. So pagerd stays at 4 and 16, and its share of a wineboot is small.

### As implemented (2026-12-22)

- **Four small operations in the kernel**, not one: `share`; `seen` (whether
  a process maps this frame, used it, wrote it); `revoke`; `refs` (how many
  map it). About 110 lines, all in `mem/pager.c`, the three architectures
  alike.
- **A file open is not a file kept.** fatfs neither removes nor replaces a
  file that is open. pagerd closes a file with its last mapping and keeps
  its pages; mapped again, the file says by its identity whether they are
  still its own. While it was mapped, it could not be replaced: settled with
  the loader (loader.md, 4), fatfs now keeps a file whose name goes until
  who has it open closes it.
- **A private mapping's page first used by a write** is given away at once,
  as before, and may go to the swap; one read first and written later is
  copied by the kernel, and stays in memory.
- **A file mapped shared twice is one object**, whatever its version, as
  long as somebody has it mapped: `shm_open`'s memory would come apart at a
  `write` on its descriptor.
- **A process that ended may have written** any page it mapped shared: those
  are written to the file, so that a mapping without `msync` loses nothing
  while another process still has the file mapped, or at pagerd's next
  round.
- **F was not needed.** libmynos copies what it sends and receives, in the
  process, where a page not there yet is an ordinary fault.
- Shared memory without a file is not taken back: it counts in the budget,
  and stays.

## One file, written and mapped (2026-12-23, mynos-pfix)

- **Status:** the owner's go of 2026-12-23; written on branch `sqlite`

### The question

A file mapped shared had its pages in pagerd, and `write` went to the file's
service: who had it mapped did not see what the others wrote, and a `read`
did not see what was written in the mapping until `msync`. On Linux one
cache serves both. SQLite's memory-mapped reads (`PRAGMA mmap_size`) need
it: with several processes its databases were corrupted.

### The choice

**While processes share a file in their memory, pagerd reads and writes it
for all**: the pages are there, and one lock orders everything.

1. pagerd tells the file's service that it holds the file (fs/1's `lent`,
   18, with *hold*), for as long as its descriptor is open.
2. The service answers a read, a write, a truncation or a question about the
   version of that file with the error `mapped`. Only to who understands it
   (open flag 256): a program built before goes on as it did.
3. libmynos then asks pagerd (pager/1's `read_at`, `write_at`, `cut`). A
   write goes in the file first and then in the pages that are here; a read
   takes the pages that are here, the rest from the file.
4. When nobody shares it any more pagerd says `not_found`, and libmynos goes
   back to the service.

The other ways, and why not. *The service tells pagerd of each write*: each
waits for the other, and a page written back by the clock in between puts
old bytes over the new. *pagerd asks the version now and then*: a window in
which the data are wrong.

A file that is not mapped pays nothing: no request more, no byte.

### With whose rights

pagerd opened the file to map by its path, with its own rights. A program
now **lends** it the file it has open (fs/1's `lend`, 17): a descriptor of
pagerd's, which may do what the program's may. pagerd asks the service who
lent it, so that nobody uses a number lent by another. So a file open only
to read cannot be mapped to write (`EACCES`, as POSIX has it), and inside a
fence the file mapped is the one the program sees (its `/tmp` is not the
system's). The requests with a path stay for programs built before, held to
the caller's namespace (mynos-ih0t).

### What it does not do

- A native program built before this has the old libmynos in it: its writes
  are seen when the file is next mapped, not at once.
- A program that speaks fs/1 to the service by itself, without flag 256.
- Files whose service does not tell versions (sshfs): as before.
- `MAP_PRIVATE`: POSIX does not say whether another's write is seen.
- A read or a write of a shared position (after a fork) by two processes at
  once, on a mapped file: position and bytes are two steps there.

