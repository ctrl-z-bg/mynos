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
 * The external pager (mynos-vzp; doc/manual/appendix-b-memory.md, B.14).
 *
 * A process with the io privilege may become the pager. It gives regions
 * of other processes' memory pages that are not there yet: entries not
 * present, marked PF_PAGER, with a token (bits 12-31) that names the page
 * for the pager. A thread that touches one waits; the pager is told (its
 * semaphore, as a driver is told of its IRQ), asks which page with
 * pager_next, and answers with pager_supply: one of its own pages,
 * moved (not copied) to the waiting process, or none (the thread's
 * process ends, as for an invalid access). The kernel decides nothing
 * about the pages: what they hold, and when, is the pager's.
 *
 * Every page the kernel manages today stays as it is: only the regions
 * given to the pager wait for it, and the pager's own memory, the file
 * system's and the disk driver's are never among them.
 */

#include "mem.h"
#include "externalmem.h"
#include "physicalmem.h"
#include "regions.h"
#include "../process.h"
#include "../linux_syscalls.h"
#include "../sem.h"
#include "../trace.h"
#include "../video.h"
#include "../kutils.h"
#include "mynos.h"

#define PAGER_WAITS 64             /* pages waited for at once */
#define PAGER_TOKENS (1 << 20)     /* bits 12-31 of an entry */

typedef struct {
  int used;
  pid_t pid;                       /* the process that waits */
  uint32_t page;                   /* the linear page */
  uint32_t token;
  int write;                       /* the first fault was a write */
  int delivered;                   /* the pager has read it (pager_next) */
  int done;                        /* answered: the waiters are woken */
  int failed;                      /* answered with no page */
  int waiters;                     /* threads waiting on sem */
  int sem;
} pager_wait_t;

static pager_wait_t waits[PAGER_WAITS];
static pid_t pagerPid = 0;         /* 0: no pager */
static int pagerSem = -1;          /* V once for each page waited for */
#define TOKEN_OF(e) ((uint32_t)((e) >> 12) & (PAGER_TOKENS - 1))

static int slotsSem = -1;          /* the free entries of waits */

static int pagerAlive(void) {
  process_descriptor_t * p = pagerPid ? proc(pagerPid) : NULL;
  return p && p->isAlive && p->pid == pagerPid;
}

static pager_wait_t * findWait(pid_t pid, uint32_t page) {
  int i;
  for (i = 0; i < PAGER_WAITS; i++)
    if (waits[i].used && !waits[i].done && waits[i].pid == pid && waits[i].page == page)
      return &waits[i];
  return NULL;
}

static void release(pager_wait_t * w) {
  __OS_sem_freeSemaphore(w->sem);
  w->used = 0;
  __OS_sem_V(slotsSem);
}

/* answered: wake whoever waits; the last of them frees the entry */
static void wake(pager_wait_t * w, int failed) {
  int i, n = w->waiters;
  w->failed = failed;
  w->done = 1;
  if (n == 0) { release(w); return; }
  for (i = 0; i < n; i++) __OS_sem_V(w->sem);
}

void __pager_fault(pte_t entry, vaddr_t addr, uint32_t errcode) {
  pid_t pid = CURRPID;
  uint32_t page = addr >> 12;
  pager_wait_t * w;
  int failed, i;

  /* a write to a region the pager gave read-only, or nobody to ask */
  if (((errcode & 2) && !(entry & PF_READWRITE)) || !pagerAlive())
    __mem_userSegfault(addr);

  w = findWait(pid, page);
  if (w == NULL) {
    __OS_sem_P(slotsSem);              /* a free entry (may wait) */
    w = findWait(pid, page);           /* another thread asked meanwhile */
    if (w != NULL) __OS_sem_V(slotsSem);
    else {
      for (i = 0; i < PAGER_WAITS && waits[i].used; i++) ;
      w = &waits[i];
      w->used = 1;
      w->pid = pid;
      w->page = page;
      w->token = TOKEN_OF(entry);
      w->write = (errcode & 2) != 0;
      w->delivered = w->done = w->failed = 0;
      w->waiters = 0;
      w->sem = __OS_sem_allocateSemaphore(0);
      TRACE(TRACE_FAULT, pid, pagerPid, -1, 0, page, NULL, 0);
      if (!pagerAlive()) { wake(w, 1); __mem_userSegfault(addr); }
      __OS_sem_V(pagerSem);
    }
  }
  w->waiters++;
  __OS_sem_P(w->sem);
  failed = w->failed;
  if (--w->waiters == 0 && w->done) release(w);
  if (failed) __mem_userSegfault(addr);
  /* the page is there: the instruction runs again */
}

/* the pager, or a process that waited, has ended */
void __pager_processEnded(pid_t pid) {
  int i;
  if (pid == pagerPid) {
    /* nobody will answer: every waiting thread's process ends */
    pagerPid = 0;
    pagerSem = -1;                     /* freed with the pager's semaphores */
    for (i = 0; i < PAGER_WAITS; i++)
      if (waits[i].used && !waits[i].done) wake(&waits[i], 1);
  }
  /* its own waits: its threads are gone, nobody will decrement them */
  for (i = 0; i < PAGER_WAITS; i++)
    if (waits[i].used && waits[i].pid == pid) release(&waits[i]);
}

/* ---- the pager's system call (native 37) ---- */

static int pagerRegister(void) {
  if (!(processTable[currProcess]->privileges & MYNOS_PRIV_IO))
    return MYNOS_ERR_DENY;
  if (pagerAlive() && pagerPid != CURRPID) return MYNOS_ERR_BUSY;
  if (slotsSem < 0) slotsSem = __OS_sem_allocateSemaphore(PAGER_WAITS);
  if (pagerSem < 0 || pagerPid != CURRPID) {
    pagerSem = __OS_sem_allocateSemaphore(0);
    __OS_sem_setOwner(pagerSem, CURRPID);   /* the pager waits on it */
  }
  pagerPid = CURRPID;
  return pagerSem;
}

/* npages of pid's linear space, from token on: the first page's number. how:
   MYNOS_PAGER_WRITE, MYNOS_PAGER_EXEC, and the page it must begin at, all of
   it free, or all of it reserved, which becomes the region at once
   (MYNOS_PAGER_AT: a library's segments. A range set free first was another
   thread's by then: its malloc's, mynos-7wqy.51), or anywhere */
static int pagerRegion(pid_t pid, uint32_t npages, uint32_t token, unsigned long how) {
  const int writable = (how & MYNOS_PAGER_WRITE) != 0;
  const int prot = RG_READ | (writable ? RG_WRITE : 0) | ((how & MYNOS_PAGER_EXEC) ? RG_EXEC : 0);
  const uint32_t flags = RG_MAPPED | (writable ? 0 : RG_NOWRITE), at = (uint32_t)(how >> 3);
  process_descriptor_t * p = proc(pid);
  uint32_t first, i, had, states;
  if (pagerPid != CURRPID) return MYNOS_ERR_DENY;
  if (!p || !p->isAlive || p->pid != pid || npages == 0 ||
      token >= PAGER_TOKENS || npages > PAGER_TOKENS - token)
    return MYNOS_ERR_INVALID;
  if (at) {
    if (at < (USER_AREA_START >> 12) || at >= (USER_AREA_END >> 12) ||
        npages > (USER_AREA_END >> 12) - at) return MYNOS_ERR_INVALID;
    if (rg_covered(&p->regions, at, npages, &had, &states) && states == (1u << RG_RESERVED) &&
        !(had & (RG_KERNEL | RG_MAPPED)) && rg_cut(&p->regions, at, npages) < 0) return MYNOS_ERR_FULL;
    if (rg_insert(&p->regions, at, npages, RG_COMMITTED, prot, flags) < 0) return MYNOS_ERR_BUSY;
    first = at;
  } else first = rg_alloc(&p->regions, npages, RG_COMMITTED, prot, flags);
  if (first < USERMINPAGE) return MYNOS_ERR_FULL;
  for (i = 0; i < npages; i++)
    __mem_setExternalPTE(pid, (vaddr_t)(first + i) << 12,
                         ((token + i) << 12) | PF_PAGER | PF_USER |
                         (writable ? PF_READWRITE : 0));
  return (int)first;
}

/* the next page waited for, not told yet: 1, or 0 for none */
static int pagerNext(vaddr_t buf) {
  uint32_t e[4];
  int i;
  if (pagerPid != CURRPID) return MYNOS_ERR_DENY;
  for (i = 0; i < PAGER_WAITS; i++) {
    pager_wait_t * w = &waits[i];
    if (!w->used || w->delivered || w->done) continue;
    e[0] = w->pid;
    e[1] = w->page;                /* (its number: its address may not fit in 32 bits) */
    e[2] = w->token;
    e[3] = w->write;
    if (copy_to_user((void *)buf, e, sizeof e)) return MYNOS_ERR_INVALID;
    w->delivered = 1;
    return 1;
  }
  return 0;
}

/* the answer: the pager's page at src moves to pid at addr (src 0: no
   page, the waiting process ends) */
static int pagerSupply(pid_t pid, vaddr_t addr, vaddr_t src) {
  pager_wait_t * w;
  process_descriptor_t * p = proc(pid);
  pte_t * pte, * target;
  paddr_t frame;

  if (pagerPid != CURRPID) return MYNOS_ERR_DENY;
  w = findWait(pid, addr >> 12);
  /* (not one it was told of: that one's process has become another program
     meanwhile, exec, and this is the new one's own) */
  if (w == NULL || !w->delivered) return MYNOS_ERR_INVALID;
  if (!p || !p->isAlive || p->pid != pid) { release(w); return MYNOS_ERR_INVALID; }
  if (src == 0) { wake(w, 1); return 0; }

  /* the pager's page: its own, writable, present, not shared with anyone */
  if ((src & 0xFFF) || !__mem_userArea((void *)src, PAGE_SIZE) ||
      !__mem_sendablePage(src >> 12, 1))
    return MYNOS_ERR_INVALID;
  if ((pte = __mem_userPage(src)) == NULL) return MYNOS_ERR_INVALID;
  if (*pte & PF_LOGICAL_PRESENT) __mem_allocateOnUse(src);
  else if (*pte & PF_COW) __mem_cowManager(src);
  if (!(*pte & PF_PRESENT) || (*pte & PF_SHARED) || pmem_countref(PTE_FRAME(*pte) >> 12) != 1)
    return MYNOS_ERR_INVALID;
  frame = PTE_FRAME(*pte) >> 12;

  target = __mem_externalPTE(pid, addr);
  if (target == NULL || !IS_PAGER_ENTRY(*target) || TOKEN_OF(*target) != w->token) {
    /* not that page of the pager's any more (unmapped meanwhile): the thread
       tries again, and finds what is there now */
    wake(w, 0);
    return MYNOS_ERR_INVALID;
  }
  /* its region's protection now (mprotect may have changed it while the
     thread waited; none: the frame kept, no access) */
  {
    region_t * r = rg_find(&p->regions, (uint32_t)(addr >> 12));
    int prot = r ? r->prot : RG_READ;
    pte_set(target, prot ? ((paddr_t)frame << 12) | PF_PRESENT | mem_protFlags(prot)
            : ((paddr_t)frame << 12) | PF_USER | PF_NOACCESS);
  }

  /* the pager's address gets a fresh page at its next use */
  pte_set(pte, mem_protFlags(RG_READ | RG_WRITE) | PF_LOGICAL_PRESENT);
  INVALIDATE_THE_CACHE(src);

  TRACE(TRACE_PAGE, CURRPID, pid, -1, PAGE_SIZE, addr >> 12, NULL, 0);
  wake(w, 0);
  return 0;
}

/* ---- the pages given, seen and taken back (phases 4 and 5) ---- */

/* a page the pager gave, in pid at addr: its entry, if it is a page of
   that process's own (present, user, not shared with another process:
   not copy-on-write, not PF_SHARED, one reference) */
static pte_t * givenPage(pid_t pid, vaddr_t addr) {
  process_descriptor_t * p = proc(pid);
  region_t * r;
  pte_t * e;
  if (!p || !p->isAlive || p->pid != pid || pid == CURRPID) return NULL;
  /* (another program by now, exec: the page there is not the pager's) */
  r = rg_find(&p->regions, (uint32_t)(addr >> 12));
  if (r == NULL || !(r->flags & RG_MAPPED)) return NULL;
  e = __mem_externalPTE(pid, addr);
  if (e == NULL) return NULL;
  if ((*e & (PF_PRESENT | PF_USER)) != (PF_PRESENT | PF_USER)) return NULL;
  if (*e & (PF_COW | PF_SHARED)) return NULL;
  if (pmem_countref(PTE_FRAME(*e) >> 12) != 1) return NULL;
  return e;
}

/* the processors running pid's threads forget their translation of addr
   (SMP: the pager changed pid's entry, and pid may be running on another
   processor, its old entry cached there: writes past an eviction lost,
   or past a copy without the dirty bit, mynos-m1hr) */
static void flushIn(pid_t pid, vaddr_t addr) {
  arch_flush_page_in(THREAD_SPACE(proc(pid)->tss), addr);
}

/* whether a page is there, used since the last query, written since the
   last copy: bits 0, 1, 2; its use forgotten (the clock's second chance),
   and the processors running pid told (their next use sets it again) */
static int pagerQuery(pid_t pid, vaddr_t addr) {
  pte_t * e;
  int r;
  if (pagerPid != CURRPID) return MYNOS_ERR_DENY;
  e = givenPage(pid, addr);
  if (e == NULL) return 0;
  r = 1 | ((*e & PF_ACCESSED) ? 2 : 0) | ((*e & PF_DIRTY) ? 4 : 0);
  pte_mark_old(e);
  flushIn(pid, addr);
  return r;
}

/* the pager's page at dst: its own, writable, present, its frame to
   replace */
static pte_t * pagerOwnPage(vaddr_t dst) {
  pte_t * pte;
  if ((dst & 0xFFF) || !__mem_userArea((void *)dst, PAGE_SIZE) ||
      !__mem_sendablePage(dst >> 12, 1))
    return NULL;
  if ((pte = __mem_userPage(dst)) == NULL) return NULL;
  if (*pte & PF_LOGICAL_PRESENT) __mem_allocateOnUse(dst);
  else if (*pte & PF_COW) __mem_cowManager(dst);
  if (!(*pte & PF_PRESENT) || (*pte & PF_SHARED)) return NULL;
  return pte;
}

/* the page at pid's addr taken back: its frame moves to the pager at dst
   (the frame there freed), and pid's entry is the pager's again, with
   token and writable: its next use faults to the pager */
static int pagerEvict(pid_t pid, vaddr_t addr, vaddr_t dst, uint32_t tokenw) {
  pte_t * e, * mine;
  paddr_t frame;
  uint32_t token = tokenw >> 1;
  if (pagerPid != CURRPID) return MYNOS_ERR_DENY;
  if (token >= PAGER_TOKENS) return MYNOS_ERR_INVALID;
  if ((mine = pagerOwnPage(dst)) == NULL) return MYNOS_ERR_INVALID;
  if ((e = givenPage(pid, addr)) == NULL) return MYNOS_ERR_INVALID;
  frame = PTE_FRAME(*e) >> 12;
  /* (writable: as the pager says, if its region is now) */
  {
    region_t * r = rg_find(&proc(pid)->regions, (uint32_t)(addr >> 12));
    int w = (tokenw & 1) && r && (r->prot & RG_WRITE);
    pte_set(e, (token << 12) | PF_PAGER | PF_USER | (w ? PF_READWRITE : 0));
  }
  /* (no processor writes the frame through pid's old entry any more,
     before the frame is the pager's) */
  flushIn(pid, addr);
  /* (pid's own entry is read again through the window: mine is ours) */
  pmem_unset(PTE_FRAME(*mine) >> 12);
  pte_set(mine, ((paddr_t)frame << 12) | PF_PRESENT | mem_protFlags(RG_READ | RG_WRITE));
  INVALIDATE_THE_CACHE(dst);
  TRACE(TRACE_PAGE, CURRPID, pid, -1, 0, addr >> 12, NULL, 0);
  return 0;
}

/* a copy of the page at pid's addr into the pager's page at dst, and its
   writes forgotten (written back to its file: clean again) */
static int pagerCopy(pid_t pid, vaddr_t addr, vaddr_t dst) {
  pte_t * e, * mine;
  uint32_t saved, * from;
  if (pagerPid != CURRPID) return MYNOS_ERR_DENY;
  if ((mine = pagerOwnPage(dst)) == NULL) return MYNOS_ERR_INVALID;
  if ((e = givenPage(pid, addr)) == NULL) return MYNOS_ERR_INVALID;
  pte_mark_clean(e);
  /* (a write from now on sets the dirty bit again: no processor writes
     through an entry cached dirty; the writes before are in the copy) */
  flushIn(pid, addr);
  from = __mem_mapFrame(PTE_FRAME(*e) >> 12, &saved);
  kmemcpy((void *)dst, from, PAGE_SIZE);
  __mem_unmapFrame(saved);
  return 0;
}

/* ---- pages that stay the pager's, and are mapped by many (pager.md,
   "Pages shared between processes"): its cache of files' pages ---- */

/* the pager's frame at src, to be mapped by others too: its page number, or
   0 */
static uint32_t cacheFrame(vaddr_t src) {
  pte_t * mine = pagerOwnPage(src);
  return mine ? (uint32_t)(PTE_FRAME(*mine) >> 12) : 0;
}

/* pid's pages from page on, those the pager's still (waited for or not),
   mapped to the pager's own at src[0..n): with their region's protection,
   writable for all (shared) or copied at the first write; how many. A
   thread that waited for one of them goes on */
static int pagerShare(vaddr_t buf) {
  mynos_pager_share_t s;
  process_descriptor_t * p;
  uint32_t i, done = 0;
  if (pagerPid != CURRPID) return MYNOS_ERR_DENY;
  if (copy_from_user(&s, (void *)buf, sizeof s)) return MYNOS_ERR_INVALID;
  p = proc(s.pid);
  if (!p || !p->isAlive || s.pid == CURRPID || s.n > MYNOS_PAGER_SHARE_MAX) return MYNOS_ERR_INVALID;
  for (i = 0; i < s.n; i++) {
    vaddr_t addr = (vaddr_t)(s.page + i) << 12;
    region_t * r = rg_find(&p->regions, s.page + i);
    pager_wait_t * w = findWait(s.pid, s.page + i);
    uint32_t frame = cacheFrame((vaddr_t)s.src[i] << 12);
    pte_t * e, n;
    int prot;
    if (frame == 0) return done ? (int)done : MYNOS_ERR_INVALID;
    e = r ? __mem_externalPTE(s.pid, addr) : NULL;
    if (e != NULL && IS_PAGER_ENTRY(*e) && TOKEN_OF(*e) == s.token + i) {
      prot = r->prot;
      n = ((paddr_t)frame << 12) | (s.shared ? PF_SHARED : 0);
      if (!prot) n |= PF_USER | PF_NOACCESS;
      else {
        n |= PF_PRESENT | mem_protFlags(prot & ~RG_WRITE);
        if (prot & RG_WRITE) n |= s.shared ? PF_READWRITE : PF_COW;
        if (prot & RG_EXEC) arch_sync_icache_frame((paddr_t)frame << 12);
      }
      pmem_set(frame);
      pte_set(e, n);
      done++;
      TRACE(TRACE_PAGE, CURRPID, s.pid, -1, PAGE_SIZE, s.page + i, NULL, 0);
    }
    if (w != NULL) wake(w, 0);         /* (or it tries again, and finds what is there) */
  }
  return (int)done;
}

/* pid's entry at addr, if it maps the pager's frame at src */
static pte_t * sharedPage(pid_t pid, vaddr_t addr, vaddr_t src) {
  process_descriptor_t * p = proc(pid);
  uint32_t frame = cacheFrame(src);
  pte_t * e;
  if (!p || !p->isAlive || pid == CURRPID || frame == 0) return NULL;
  e = __mem_externalPTE(pid, addr);
  if (e == NULL || !HAS_FRAME(*e) || PTE_FRAME(*e) >> 12 != frame) return NULL;
  return e;
}

static int seenBits(pte_t e) {
  return 1 | ((e & PF_ACCESSED) ? 2 : 0) | ((e & PF_DIRTY) ? 4 : 0);
}

/* as pagerQuery, of a page shared: also whether it was written, forgotten */
static int pagerSeen(pid_t pid, vaddr_t addr, vaddr_t src) {
  pte_t * e;
  int r;
  if (pagerPid != CURRPID) return MYNOS_ERR_DENY;
  if ((e = sharedPage(pid, addr, src)) == NULL) return 0;
  r = seenBits(*e);
  pte_mark_old(e);
  if (r & 4) pte_mark_clean(e);
  flushIn(pid, addr);
  return r;
}

/* pid's page at addr the pager's again, with token: bits as pagerSeen's, 0
   if it does not map that frame (unmapped, or its own copy by now) */
static int pagerRevoke(pid_t pid, vaddr_t addr, vaddr_t src, uint32_t token) {
  region_t * r;
  pte_t * e;
  int bits;
  if (pagerPid != CURRPID) return MYNOS_ERR_DENY;
  if (token >= PAGER_TOKENS) return MYNOS_ERR_INVALID;
  if ((e = sharedPage(pid, addr, src)) == NULL) return 0;
  bits = seenBits(*e);
  {
    uint32_t frame = (uint32_t)(PTE_FRAME(*e) >> 12);
    r = rg_find(&proc(pid)->regions, (uint32_t)(addr >> 12));
    pte_set(e, (token << 12) | PF_PAGER | PF_USER | (r && (r->prot & RG_WRITE) ? PF_READWRITE : 0));
    flushIn(pid, addr);
    pmem_unset(frame);
  }
  futexPageGone(pid, addr);
  return bits;
}

/* how many map the pager's frame at src, the pager among them */
static int pagerRefs(vaddr_t src) {
  uint32_t frame;
  if (pagerPid != CURRPID) return MYNOS_ERR_DENY;
  return (frame = cacheFrame(src)) == 0 ? MYNOS_ERR_INVALID : pmem_countref(frame);
}

int _mynos_syscall_pager(uint32_t op, unsigned long a, unsigned long b, unsigned long c, unsigned long d) {
  switch (op) {
  case MYNOS_PAGER_REGISTER: return pagerRegister();
  case MYNOS_PAGER_REGION:   return pagerRegion((pid_t)a, b, c, d);
  case MYNOS_PAGER_NEXT:     return pagerNext(a);
  case MYNOS_PAGER_SUPPLY:   return pagerSupply((pid_t)a, b, c);
  case MYNOS_PAGER_QUERY:    return pagerQuery((pid_t)a, b);
  case MYNOS_PAGER_EVICT:    return pagerEvict((pid_t)a, b, c, d);
  case MYNOS_PAGER_COPY:     return pagerCopy((pid_t)a, b, c);
  case MYNOS_PAGER_SHARE:    return pagerShare(a);
  case MYNOS_PAGER_SEEN:     return pagerSeen((pid_t)a, b, c);
  case MYNOS_PAGER_REVOKE:   return pagerRevoke((pid_t)a, b, c, d);
  case MYNOS_PAGER_REFS:     return pagerRefs(a);
  }
  return MYNOS_ERR_INVALID;
}
