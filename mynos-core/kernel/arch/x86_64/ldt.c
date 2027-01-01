/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * x86-64's LDTs (mynos-m3mx.31, doc/decisions/wine.md: Wine's 32-bit
 * Windows programs, WoW64, its 32-bit code segment and each thread's 32-bit
 * thread block in the process's LDT, as on macOS).
 *
 * A process's LDT: 8192 entries (64 KB of kernel pages), made at its first
 * entry, through Linux's modify_ldt (154: write 1 and 0x11, read 0) with
 * Linux's struct user_desc; only segments a program may have (user code and
 * data, DPL 3: no system descriptors, no conforming code). A fork's child a
 * copy; exec and the process's end free it. Each processor's LDT slot in
 * the GDT (gdt.c) has the LDT of the process it runs, loaded when it
 * switches to a thread of another process (arch_ldt_switch).
 *
 * The segment registers 32-bit code uses (FS, DS, ES) are kept per thread
 * (softtaskswitch.c): a selector loaded again in the kernel is checked
 * against the descriptor first (another thread of the program may have
 * changed it meanwhile), else 0. A fault in 32-bit code (fault.c) is
 * handed to 64-bit code, FS the thread's 64-bit TLS, the 32-bit FS kept in
 * the record (its cs word, bits 32-47, where Linux's sigcontext has it);
 * resumed, the record's cs, ss and fs checked first (arch_fault_check).
 */

#include "global.h"
#include "process.h"
#include "threads.h"
#include "kutils.h"
#include "mem/mem.h"
#include "gdt.h"
#include "idt.h"
#include "tss.h"

#define LDT_ENTRIES 8192
#define LDT_PAGES   (LDT_ENTRIES * 8 / PAGE_SIZE)
#define MSR_FS_BASE 0xC0000100

/* each processor's LDT loaded now (gdt.c's slot), 0: none */
static void * ldt_on[MAXCPUS];

static void wrmsr(uint32_t msr, uint64_t v)
{
  __asm__ volatile ("wrmsr" : : "c"(msr), "a"((uint32_t)v), "d"((uint32_t)(v >> 32)));
}

static void ldt_load(void * t)
{
  struct cpu * c = arch_cpu();
  if (ldt_on[c->id] == t) return;
  gdt_load_ldt((uint64_t)t);
  ldt_on[c->id] = t;
}

/* ---- descriptors ---- */

/* sel's descriptor in p's LDT or the GDT's user segments; 0: none */
static uint64_t desc_of(process_descriptor_t * p, uint16_t sel)
{
  uint32_t i = sel >> 3;
  if ((sel & 3) != 3) return 0;
  if (sel & 4) {
    if (!p || !p->archLdt || i >= p->archLdtUsed) return 0;
    return ((volatile uint64_t *)p->archLdt)[i];
  }
  if (sel == (GDT_USER_CODE_SEL | 3)) return 0x00AFFA000000FFFFULL;
  if (sel == (GDT_USER_DATA_SEL | 3)) return 0x00CFF2000000FFFFULL;
  return 0;
}

#define LD_PRESENT(d) (((d) >> 47) & 1)
#define LD_DPL(d)     (((d) >> 45) & 3)
#define LD_USER(d)    (((d) >> 44) & 1)        /* S: code or data, not a system one */
#define LD_CODE(d)    (((d) >> 43) & 1)
#define LD_RW(d)      (((d) >> 41) & 1)        /* data: writable; code: readable */
#define LD_LONG(d)    (((d) >> 53) & 1)
#define LD_SEG_OK(d)  ((d) && LD_PRESENT(d) && LD_USER(d) && LD_DPL(d) == 3)

static uint64_t d_limit(uint64_t d)
{
  uint64_t l = (d & 0xFFFF) | (((d >> 48) & 0xF) << 16);
  return (d >> 55) & 1 ? (l << 12) | 0xFFF : l;
}

/* may sel go in DS, ES, FS: data, or readable code (0: always) */
static int data_ok(process_descriptor_t * p, uint16_t sel)
{
  uint64_t d;
  if (!sel) return 1;
  d = desc_of(p, sel);
  return LD_SEG_OK(d) && (!LD_CODE(d) || LD_RW(d));
}

/* the checks of a record before it is resumed (fault.c): cs user code with
   rip inside it (an iretq to code it does not fit faults in the kernel),
   ss writable data; fs, if not one, 0 at the resume */
int arch_fault_check(const struct frame * r)
{
  process_descriptor_t * p = processTable[currProcess];
  uint64_t c = desc_of(p, (uint16_t)r->cs), s = desc_of(p, (uint16_t)r->ss);
  if ((r->cs & 0xFFFF0000FFFF0000ULL) || (r->ss >> 16)) return 0;
  if (!LD_SEG_OK(c) || !LD_CODE(c) || ((c >> 42) & 1)) return 0;     /* (conforming: no) */
  if (!LD_LONG(c) && (r->rip > 0xFFFFFFFFULL || r->rip > d_limit(c))) return 0;
  if (!LD_SEG_OK(s) || LD_CODE(s) || !LD_RW(s)) return 0;
  return 1;
}

/* FS for user mode: the selector, checked, else 0 and the thread's 64-bit
   base (a 64-bit program's TLS) */
static void fs_set(process_descriptor_t * p, tss_t * t, uint16_t sel)
{
  uint16_t now;
  if (sel && data_ok(p, sel)) {
    __asm__ volatile ("movw %0, %%fs" : : "r"(sel) : "memory");
    return;
  }
  __asm__ volatile ("movw %%fs, %0" : "=r"(now));
  if (now) __asm__ volatile ("movw %0, %%fs" : : "r"((uint16_t)0) : "memory");
  wrmsr(MSR_FS_BASE, t->fs_base);
}

static void ds_es_set(process_descriptor_t * p, uint16_t ds, uint16_t es)
{
  uint16_t nds, nes;
  __asm__ volatile ("movw %%ds, %0; movw %%es, %1" : "=r"(nds), "=r"(nes));
  if (!data_ok(p, ds)) ds = 0;
  if (!data_ok(p, es)) es = 0;
  if (nds != ds) __asm__ volatile ("movw %0, %%ds" : : "r"(ds) : "memory");
  if (nes != es) __asm__ volatile ("movw %0, %%es" : : "r"(es) : "memory");
}

/* switchTo: the old thread's FS, DS, ES kept; the new one's LDT, then its
   segment registers (the base of a 64-bit program's FS, fs_base) */
void arch_segs_switch(tss_t * old, tss_t * new)
{
  process_descriptor_t * p = processTable[PSLOT(new->pid)];
  if (!p || p->pid != new->pid) p = NULL;
  __asm__ volatile ("movw %%fs, %0; movw %%ds, %1; movw %%es, %2"
                    : "=r"(old->fs_sel), "=r"(old->ds_sel), "=r"(old->es_sel));
  ldt_load(p ? p->archLdt : NULL);
  ds_es_set(p, new->ds_sel, new->es_sel);
  fs_set(p, new, new->fs_sel);
}

/* arch_prctl's ARCH_SET_FS: %fs 0, the base the given one (as Linux's) */
void arch_fs_base(uint64_t base)
{
  uint16_t now;
  __asm__ volatile ("movw %%fs, %0" : "=r"(now));
  if (now) __asm__ volatile ("movw %0, %%fs" : : "r"((uint16_t)0) : "memory");
  currThread->fs_sel = 0;
  currThread->fs_base = base;
  wrmsr(MSR_FS_BASE, base);
}

/* a fault's record (fault.c): the 32-bit FS in its cs word */
void arch_fault_record(struct frame * r)
{
  uint16_t fs;
  __asm__ volatile ("movw %%fs, %0" : "=r"(fs));
  r->cs = (r->cs & 0xFFFF) | ((uint64_t)fs << 32);
}

/* the record handed: the handler's FS the thread's 64-bit one */
void arch_fault_enter_fs(void)
{
  uint16_t fs;
  __asm__ volatile ("movw %%fs, %0" : "=r"(fs));
  if (fs) fs_set(processTable[currProcess], currThread, 0);
}

/* a record resumed: FS the record's (checked) */
void arch_fault_fs(const struct frame * r)
{
  fs_set(processTable[currProcess], currThread, (uint16_t)(r->cs >> 32));
}

/* ---- the call ---- */

/* Linux's struct user_desc: entry_number, base_addr, limit, then the bits
   seg_32bit, contents (2), read_exec_only, limit_in_pages, seg_not_present,
   useable, lm */
struct user_desc { uint32_t entry, base, limit, bits; };
#define U_32BIT(u)    ((u)->bits & 1)
#define U_CONTENTS(u) (((u)->bits >> 1) & 3)
#define U_RO(u)       (((u)->bits >> 3) & 1)
#define U_PAGES(u)    (((u)->bits >> 4) & 1)
#define U_ABSENT(u)   (((u)->bits >> 5) & 1)
#define U_USEABLE(u)  (((u)->bits >> 6) & 1)
#define U_LM(u)       (((u)->bits >> 7) & 1)

/* Linux's LDT_empty: an entry cleared */
static int u_empty(const struct user_desc * u)
{
  return u->base == 0 && u->limit == 0 && U_CONTENTS(u) == 0 && U_RO(u) && !U_32BIT(u) &&
         !U_PAGES(u) && U_ABSENT(u) && !U_USEABLE(u);
}

static uint64_t u_desc(const struct user_desc * u)
{
  uint64_t type = ((uint64_t)(U_RO(u) ^ 1) << 1) | ((uint64_t)U_CONTENTS(u) << 2) | 1;  /* accessed */
  return (u->limit & 0xFFFF) | ((uint64_t)(u->base & 0xFFFFFF) << 16) |
         (type << 40) | (1ULL << 44) | (3ULL << 45) | ((uint64_t)(U_ABSENT(u) ^ 1) << 47) |
         ((uint64_t)((u->limit >> 16) & 0xF) << 48) | ((uint64_t)U_USEABLE(u) << 52) |
         ((uint64_t)U_LM(u) << 53) | ((uint64_t)U_32BIT(u) << 54) | ((uint64_t)U_PAGES(u) << 55) |
         ((uint64_t)(u->base >> 24) << 56);
}

static void * ldt_alloc(void)
{
  void * t = __OS_askPages(LDT_PAGES, 1, 0);
  if (t) kbzero(t, LDT_PAGES * PAGE_SIZE);
  return t;
}

/* modify_ldt (154): -errno as Linux's */
long l_modify_ldt(long func, long ptr, long count)
{
  process_descriptor_t * p = processTable[currProcess];
  struct user_desc u;
  int old = func == 1;
  if (func == 0) {                              /* read */
    uint32_t n = p->archLdt ? p->archLdtUsed * 8 : 0;
    if (count < 0) return -22;
    if ((unsigned long)count < n) n = (uint32_t)count;
    if (n && copy_to_user((void *)ptr, p->archLdt, n)) return -14;
    return n;
  }
  if (func == 2) return 0;                      /* (the default LDT: none) */
  if (func != 1 && func != 0x11) return -38;
  if (count != sizeof u) return -22;
  if (copy_from_user(&u, (const void *)ptr, sizeof u)) return -14;
  if (u.entry >= LDT_ENTRIES) return -22;
  if (U_CONTENTS(&u) == 3 && (old || !U_ABSENT(&u))) return -22;
  if (!p->archLdt) {
    if (u_empty(&u)) return 0;
    if (!(p->archLdt = ldt_alloc())) return -12;
    ldt_load(p->archLdt);                       /* (the other processors: at their next switch) */
  }
  if (old) u.bits &= ~(1u << 6);                /* (useable: the old call's has none) */
  __atomic_store_n(&((uint64_t *)p->archLdt)[u.entry],
                   u_empty(&u) || (!old && !u.base && !u.limit && !u.bits) ? 0 : u_desc(&u),
                   __ATOMIC_RELEASE);
  if (u.entry + 1 > p->archLdtUsed) p->archLdtUsed = u.entry + 1;
  return 0;
}

/* a fork's child: its parent's LDT, copied (none if there is no memory:
   its 32-bit code faults) */
void arch_ldt_fork(process_descriptor_t * child, process_descriptor_t * parent)
{
  child->archLdt = NULL;
  child->archLdtUsed = 0;
  if (!parent->archLdt || !(child->archLdt = __OS_askPages(LDT_PAGES, 1, 0))) return;
  kmemcpy(child->archLdt, parent->archLdt, LDT_PAGES * PAGE_SIZE);
  child->archLdtUsed = parent->archLdtUsed;
}

/* exec, the process's end: its LDT freed (none on this processor first) */
void arch_ldt_drop(process_descriptor_t * p)
{
  void * t = p->archLdt;
  if (!t) return;
  p->archLdt = NULL;
  p->archLdtUsed = 0;
  if (ldt_on[arch_cpu()->id] == t) ldt_load(NULL);
  __OS_releasePages(t, LDT_PAGES, 1, 0);
}
