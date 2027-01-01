/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program; if not, write to the Free Software
  Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.
*/

#include "initstack.h"
#include "irq.h"
#include "trace.h"
#include "global.h"
#include "mem/mem.h"
#include "gdt.h"
#include "tss.h"
#include "sem.h"
#include "kutils.h"
#include "elf.h"
#include "process.h"

#include "video.h"
#include "mem/dynalloc.h"
#include "sched.h"
#include "ipc/port.h"
#include "ipc/channel.h"
#include "mynos.h"
#include "mem/externalmem.h"
#include "linux_syscalls.h"
#include "mem/physicalmem.h"

/* the arguments of a process started without any (GRUB modules) */

process_descriptor_t * processTable[MAXPROCESSES];
uint32_t numProcess = 1;
/* the processors (process.h); the first runs process 0's thread at boot */
struct cpu cpus[MAXCPUS];
uint32_t ncpus = 1;

uint32_t numProcesses = 0;
uint32_t numThreads = 0;


extern modinfo_t bytecode;

void initProcessTable() {
  int i;
  for (i = 0; i < MAXPROCESSES; i++)
    processTable[i] = NULL;
}

/* the generation of each slot: incremented when its process is freed */
static uint32_t generation[MAXPROCESSES];

/* a new pid: a free slot (taken in a cycle), with its generation */
/* a pid that a group or a session still has as its name is not free: its
   slot gets the next one */
static int namesGroup(int pid) {
  uint32_t i;
  for (i = 1; i < numProcess; i++)
    if (processTable[i] && (processTable[i]->group == pid || processTable[i]->session == pid)) return 1;
  return 0;
}

int allocPid(void) {
  static uint32_t last = 0;
  uint32_t i, p;
  for (i = 0; i < MAXPROCESSES - 1; i++) {
    p = (last + i) % (MAXPROCESSES - 1) + 1;          /* 1 .. MAX-1 */
    if (processTable[p] == NULL) {
      last = p;
      if (p >= numProcess) numProcess = p + 1;
      while (namesGroup(p + MAXPROCESSES * generation[p]))
	generation[p] = (generation[p] + 1) % PID_GENERATIONS;
      return p + MAXPROCESSES * generation[p];
    }
  }
  {
    static int said = 0;
    ktableFull("process", &said);
  }
  return -1;
}

/*
 * Starts a new process from an ELF image (a GRUB module, or a file a
 * process read: mynos_spawn). user: argv and envp are a process's, not the
 * kernel's (initstack.h). Returns its pid, or a MYNOS_ERR_* code.
 */
/* ---- the arguments kept (mynos-7wqy.9) ----
   What a program was started with, for /proc/PID/cmdline: Linux reads it
   in the process's memory, which here is the process's to change and to
   unmap; so a copy, made at spawn and exec when the kernel has the
   arguments anyway, bounded (ARGS_KEPT bytes a process, as many as Linux's
   ps shows of most), counted (argsKeptBytes, MYNOS_EXEC_ARGS of pid 0),
   shared by the processes a fork makes, freed with the last of them. Who
   may read it: MYNOS_EXEC_ARGS. */
#define ARGS_KEPT 4096
struct kept_args { uint32_t holders, size, len; char bytes[]; };
static uint32_t argsKeptBytes;

void keptArgsHeld(struct kept_args * a) { if (a) a->holders++; }

void keptArgsDrop(struct kept_args * a) {
  if (a == NULL || --a->holders > 0) return;
  argsKeptBytes -= sizeof *a + a->size;
  kfree(a);
}

/* a copy of argv's strings, at most ARGS_KEPT bytes; NULL if there are
   none, or no memory, or the caller makes another at the same time (a
   thread of its): never a reason for the spawn to fail. Reading the
   caller's strings may wait for a page (the pager's): meanwhile the block
   is the caller's (argsInFlight), freed with it if it ends there */
static struct kept_args * keepArgs(char ** argv, int user) {
  process_descriptor_t * self = processTable[currProcess];
  struct kept_args * a;
  uint32_t total = 0, n, i;
  const char * s;
  if (self == NULL || self->argsInFlight) return NULL;
  for (i = 0; argv && total < ARGS_KEPT && (s = vectorString(argv, i, user, &n)) != NULL; i++)
    total += n;
  if (total == 0) return NULL;
  if (total > ARGS_KEPT) total = ARGS_KEPT;
  if ((a = kmalloc(sizeof *a + total)) == NULL) return NULL;
  a->holders = 1;
  a->size = total;
  a->len = 0;
  argsKeptBytes += sizeof *a + total;
  self->argsInFlight = a;
  /* (again: the strings are the caller's, and may have changed since) */
  for (i = 0; a->len < total && (s = vectorString(argv, i, user, &n)) != NULL; i++) {
    if (n > total - a->len) n = total - a->len;
    kmemcpy(a->bytes + a->len, (void *)s, n);
    a->len += n;
    a->bytes[a->len - 1] = 0;
  }
  self->argsInFlight = NULL;
  if (a->len == 0) { keptArgsDrop(a); return NULL; }
  return a;
}

static int makeProcess(uint32_t * elf, uint32_t len, char ** argv, char ** envp,
		       pid_t ppid, uint32_t privileges, int user) {
  /* the first two arguments, for the name: the kernel's own copies (one
     process is made at a time, under the big lock) */
  static char first[2][256];
  char * names[3] = { NULL, NULL, NULL };
  process_descriptor_t * desc;
  int pid, i;

  for (i = 0; argv && i < 2; i++) {
    uint32_t n;
    const char * a = vectorString(argv, i, user, &n);
    if (a == NULL) break;
    if (n > sizeof first[i]) n = sizeof first[i];
    kmemcpy(first[i], a, n);
    first[i][n - 1] = 0;
    names[i] = first[i];
  }

  if ((pid = allocPid()) < 0) return MYNOS_ERR_FULL;
  desc = (process_descriptor_t*)kmalloc(sizeof(process_descriptor_t));
  if (desc == NULL) return MYNOS_ERR_FULL;
  desc->pid = pid;
  desc->ppid = ppid;
  desc->privileges = privileges;
  desc->archLdt = NULL;                /* (x86-64's LDT: none, ldt.c) */
  desc->archLdtUsed = 0;
  {                                    /* the parent's namespace */
    process_descriptor_t * parent = proc(ppid);
    desc->ns = parent ? parent->ns : 0;
    desc->confined = parent ? parent->confined : 0;
    desc->group = parent && parent->group ? parent->group : 1;
    desc->session = parent && parent->session ? parent->session : 1;
    desc->user = parent ? parent->user : 0;
    desc->ngroups = parent ? parent->ngroups : 0;
    if (parent) kmemcpy(desc->groups, parent->groups, sizeof desc->groups);
  }
  trace_setName(desc->name, names);
  {                                    /* OCaml bytecode, on ocamlrun? */
    const char * a = names[0] ? names[0] : "", * base = a;
    for (; *a; a++) if (*a == '/') base = a + 1;
    desc->bytecode = !kmemcmp((char *)base, "ocamlrun", 9);
  }
  desc->argsInFlight = NULL;
  desc->args = keepArgs(argv, user);
  if (spawnProcess(desc, elf, len, argv, envp, user) == NULL) {
    /* a bad image fails before allocating; out of memory, after: the
       64-bit kernels give back what they took (program-memory.md, step
       4), the i386 checks the free frames first */
    keptArgsDrop(desc->args);
    kfree(desc);
    return MYNOS_ERR_INVALID;
  }
  desc->tss->pid = pid;
  desc->tss->tid = pid;
  desc->execPid = 0;
  desc->execs = 0;
  processTable[PSLOT(pid)] = desc;
  return pid;
}

int createProcess(uint32_t * elf, uint32_t len, char ** argv, char ** envp,
		  pid_t ppid, uint32_t privileges, int user) {
  int pid = makeProcess(elf, len, argv, envp, ppid, privileges, user);
  if (pid >= 0) {
    char * name = processTable[PSLOT(pid)]->name;
    TRACE(TRACE_SPAWN, ppid, pid, -1, 0, 0, name, kstrlen(name));
  }
  return pid;
}


/* processes that ended, whose memory is still to be freed */
static process_descriptor_t * zombies = NULL;

/* a process ended, or stopped: its parent's threads that wait (wait4) look
   again */
static int postSignal(process_descriptor_t * p, int sig, pid_t from);

static void tellParent(process_descriptor_t * self) {
  process_descriptor_t * parent = proc(self->ppid);
  if (self->ppid != 0 && parent && parent->isAlive) {
    postSignal(parent, SIGCHLD, self->pid);
    /* every thread of the parent that waits, not one: woken alone, a
       thread waiting for another child went back to sleep with the
       wakeup, and the one waiting for this child slept on (JOURNAL
       2026-11-23). One V each on its own semaphore: two V on one
       semaphore make the second wait for the first's thread to run, and
       an ending process is not run again. */
    int k;
    for (k = 0; k < CHILD_WAITERS; k++) {
      tss_t * t = parent->childWaiting[k];
      if (t == NULL) continue;
      parent->childWaiting[k] = NULL;
      __OS_sem_V(t->privSem);
    }
    __OS_sem_V(parent->childSem);
  }
}

/*
 * What a process's program had that others can see, given back: its
 * threads out of every queue (ready, timers, semaphores: on one processor,
 * a process that is not the current one has all its threads in some queue,
 * as the other threads of a process that calls exit do), its ports,
 * channels, semaphores, IRQs. For its end, and for exec. Its descriptor
 * and its memory stay.
 */
static void releaseProgram(process_descriptor_t * self) {
  uint32_t saved;
  tss_t * tss;
  process_queue_t * q;
  int port, channel;
  int i, n;

  arch_smp_kick_process(self->pid);  /* its threads on other processors: off them */
  numThreads -= self->numThreads;
  numProcesses--;
  
  tss = self->tss;
  while (tss) {
    timerQueueExtractThread(tss);
    q = tss->queue;
    if (q) pqExtractThread(q, tss);
    __OS_sem_threadEnded(tss);      /* a semaphore's lock a V handed it */
    tss = tss->next;
  }

  /* ports and channels check that the caller owns them: for another
     process (kill), the kernel acts as the one ending while it frees them
     (system calls run with interrupts off: nothing else runs meanwhile).
     Without it, a killed service's port stayed open, and a client that
     connected to it waited for ever. */
  saved = currProcess;
  currProcess = PSLOT(self->pid);

  // free process ports
  n = listNElem(self->portList);
  for (i = 0; i < n; i++) {
    port = (int)(long)listExtract(self->portList);
    __OS_port_freeDead(port);
  }

  // free process channels
  n = listNElem(self->channelList);
  for (i = 0; i < n; i++) {
    channel = (int)(long)listExtract(self->channelList);
    __OS_ipc_freeChannel(channel);
  }


  currProcess = saved;

  /* threads waiting on futexes */
  futexForget(self->pid);

  /* semaphores: the threads' private ones and the children's */
  for (tss = self->tss; tss; tss = tss->next)
    __OS_sem_freeSemaphore(tss->privSem);
  __OS_sem_freeSemaphore(self->childSem);
  __OS_sem_freeProcessSemaphores(self->pid);
  __OS_irq_processEnded(self->pid);
  __pager_processEnded(self->pid);
}

/* its memory freed later, from elsewhere (reapZombies) */
static void queueZombie(process_descriptor_t * p, paddr_t pgdir) {
  p->pgdirPhys = pgdir;
  p->memFreed = 0;
  p->nextZombie = zombies;
  zombies = p;
}

/* the process an exec made ready and did not become: it never ran */
static void dropPrepared(process_descriptor_t * self) {
  process_descriptor_t * p = self->execPid ? proc(self->execPid) : NULL;
  self->execPid = 0;
  if (p == NULL) return;
  releaseProgram(p);
  queueZombie(p, THREAD_SPACE(p->tss));
}

/* ---- fences (mynos-belk, doc/decisions/fence-services.md) ----
   A confined process (an agent's task: mountd, MYNOS_NS_CONFINE; its
   children too, and for ever) connects only to the ports of
   - the processes of its own namespace;
   - those granted to that namespace (MYNOS_NS_GRANT: the registry, when it
     answers with the port of a service that the profile names);
   - the registry itself (a well-known port).
   To it the others are ports that do not exist: a number that was guessed
   is no way in. A process granted by one name is reached by that port and by
   those of its that have no name (soundd hands out one for each stream), not
   by the port of another name of its (the registry says which have one:
   MYNOS_NS_NAMED). It signals only its own, and does not use the
   recorder, which has everybody's messages. */
#define FENCES 32                   /* (mountd has no more namespaces; port.h: a bit each) */
typedef struct {
  uint32_t ns;                      /* 0: free */
  uint32_t reached[(MAXPROCESSES + 31) / 32];     /* by the process's slot */
} fence_t;
static fence_t fences[FENCES];

static fence_t * fenceOf(uint32_t ns, int make) {
  fence_t * f = NULL;
  uint32_t i, k;
  for (k = 0; k < FENCES; k++)
    if (fences[k].ns == ns) return &fences[k];
  if (!make) return NULL;
  for (k = 0; k < FENCES && f == NULL; k++) {
    int lived = 0;                  /* (one nobody is in any more is free) */
    for (i = 1; fences[k].ns && i < numProcess && !lived; i++)
      lived = processTable[i] && processTable[i]->isAlive && processTable[i]->ns == fences[k].ns;
    if (!lived) f = &fences[k];
  }
  if (f == NULL) return NULL;
  if (f->ns) __OS_port_fenceGone(f - fences);
  kbzero(f, sizeof *f);
  f->ns = ns;
  return f;
}

/* a process ended: its slot is another's, later */
static void fenceForget(pid_t pid) {
  uint32_t k;
  for (k = 0; k < FENCES; k++)
    fences[k].reached[PSLOT(pid) / 32] &= ~(1u << PSLOT(pid) % 32);
}

/* the system's processes, and those of the same user (native 52, below) */
static int sameUser(process_descriptor_t * self, process_descriptor_t * p) {
  return self->user == 0 || self->user == p->user;
}

/* did the user whose it is open this port to the others? Not if its process
   became another user's since, or is in a fence */
static int openPort(port_t * port, process_descriptor_t * owner) {
  return port->open >= 0 && (uint32_t)port->open == owner->user && !owner->confined;
}

/* may the current process connect to this port? */
int fenceReaches(port_t * port) {
  process_descriptor_t * self = processTable[currProcess], * p;
  fence_t * f;
  /* (another user's program: only the system's are for everybody, and the
     ports it opened) */
  if ((p = proc(port->owner)) != NULL && !sameUser(self, p) && p->user != 0 && !openPort(port, p)) return 0;
  if (!self->confined) return 1;
  if (p != NULL && p->ns == self->ns) return 1;
  if ((f = fenceOf(self->ns, 0)) == NULL) return 0;
  if (port->named) return (port->fences >> (f - fences)) & 1;
  return (f->reached[PSLOT(port->owner) / 32] >> PSLOT(port->owner) % 32) & 1;
}

/* is p one of self's: of its namespace, or come from it (a child that made
   a namespace of its own)? */
static int ofFence(process_descriptor_t * self, process_descriptor_t * p) {
  int n = 0;
  for (; p != NULL && n < MAXPROCESSES; p = p->ppid > 0 ? proc(p->ppid) : NULL, n++)
    if (p == self || p->ns == self->ns) return 1;
  return 0;
}

/*
 * Ends a process: the current one (killProcess), or another (kill, native
 * call 34). It releases only what other processes can see (above) and
 * queues the process: its memory is freed by reapZombies, from another
 * process, after the next switch. The descriptor stays until the parent
 * collects the status (wait4), or goes at once if nobody can.
 */
static void endProcess(process_descriptor_t * self, int status, paddr_t pgdir) {
  int i;

  TRACE(TRACE_EXIT, self->pid, -1, -1, 0, status, NULL, 0);
  self->isAlive = 0;
  fenceForget(self->pid);
  dropPrepared(self);
  releaseProgram(self);

  /* the children become orphans: nobody will wait for them */
  for (i = 1; i < (int)numProcess; i++) {
    process_descriptor_t * c = processTable[i];
    if (!c || c == self || c->ppid != self->pid) continue;
    c->ppid = 0;
    if (!c->isAlive && c->memFreed)
      freeProcessDescriptor(c->pid);
  }

  /* tell the parent, which may be waiting for it */
  self->exitStatus = status;
  tellParent(self);

  /* the memory: later, from elsewhere */
  queueZombie(self, pgdir);
}

/*
 * exec (49): the caller becomes another program (doc/decisions/exec.md).
 * In two steps, so that a program that cannot be loaded leaves the caller
 * as it was, and so that between the two, when nothing can fail any more,
 * the caller closes what the new program is not to have.
 *   MYNOS_EXEC_PREPARE elf len argv envp: a process made of the image, as
 *     spawn's; it does not run, nobody sees it. 0 or an error
 *   MYNOS_EXEC_BECOME: its program the caller's, from its start: does not
 *     return
 *   MYNOS_EXEC_DROP: none of it
 *   MYNOS_EXEC_COUNT pid: how many times that process has become another
 *     program, for who knows processes by their pid; an error if there is
 *     none
 * The two processes exchange what is a program's: threads, memory. The
 * caller keeps its pid, parent, children, namespace, privileges, time and
 * the signals it ignores; what its old program had of the kernel's
 * (threads, channels, ports, semaphores, IRQs) goes as at a process's end,
 * and its memory with the other pid, which nobody has known.
 */
static int execPrepare(process_descriptor_t * self, uint32_t * elf, uint32_t len,
		       char ** argv, char ** envp) {
  process_descriptor_t * p;
  int pid;
  if (self->execPid) return MYNOS_ERR_BUSY;      /* another thread's */
  if (!__mem_userArea(elf, len)) return MYNOS_ERR_INVALID;
  pid = makeProcess(elf, len, argv, envp, CURRPID, self->privileges, 1);
  if (pid < 0) return pid;
  p = proc(pid);
  readyQueueExtractThread(p->tss);
  p->isAlive = 0;
  p->ppid = 0;
  self->execPid = pid;
  return 0;
}

static int execBecome(process_descriptor_t * self) {
  process_descriptor_t * p = self->execPid ? proc(self->execPid) : NULL;
  paddr_t pgdir = THREAD_SPACE(currThread);
  pid_t pid = self->pid, other;
  uint32_t i;
  tss_t * t;
  if (p == NULL) return MYNOS_ERR_INVALID;
  other = p->pid;
  self->execPid = 0;
  releaseProgram(self);

  /* the old program's threads, on this processor and on others: the other
     pid's from now on, one that has ended (smp_leave_if_dead) */
  for (t = self->tss; t; t = t->next) t->pid = other;
  for (i = 0; i < ncpus; i++)
    if (cpus[i].process == PSLOT(pid)) cpus[i].process = PSLOT(other);

#define EXCHANGE(TYPE, F) { TYPE was = self->F; self->F = p->F; p->F = was; }
  EXCHANGE(tss_t *, tss);
  EXCHANGE(uint32_t, numThreads);
  EXCHANGE(tss_t *, deadThreads);
  EXCHANGE(processData_t *, processData);
  EXCHANGE(rgmap_t, regions);
  EXCHANGE(void *, ptsMirror);
  EXCHANGE(int, childSem);             /* (the old one's is freed) */
  EXCHANGE(struct kept_args *, args);  /* (the old ones go with p) */
#undef EXCHANGE
  self->tss->pid = self->tss->tid = pid;
  kmemcpy(self->name, p->name, sizeof self->name);
  self->bytecode = p->bytecode;
  self->execs = self->execs == 0x7fffffff ? 1 : self->execs + 1;
  kbzero(self->childWaiting, sizeof self->childWaiting);
  self->sigHandled = self->sigPending = 0;
  self->faultEntry = 0;
  self->foreignLo = self->foreignHi = 0;   /* (a new program: its own foreign calls none) */
#ifdef ARCH_HAS_LDT
  arch_ldt_drop(self);                     /* (nor the old one's LDT, x86-64) */
#endif
  self->sigByThread = 0;
  self->sigSem = -1;
  TRACE(TRACE_SPAWN, self->ppid, pid, -1, 0, 0, self->name, kstrlen(self->name));

  queueZombie(p, pgdir);
  readyQueueInsert(self->tss);
  sched();                             /* never returns: its thread is p's */
  return 0;
}

int _mynos_syscall_exec(uint32_t op, uint32_t * elf, uint32_t len,
			char ** argv, char ** envp) {
  process_descriptor_t * self = processTable[currProcess];
  switch (op) {
  case MYNOS_EXEC_PREPARE: return execPrepare(self, elf, len, argv, envp);
  case MYNOS_EXEC_BECOME:  return execBecome(self);
  case MYNOS_EXEC_DROP:    dropPrepared(self); return 0;
  case MYNOS_EXEC_COUNT: {
    process_descriptor_t * p = proc((pid_t)(long)elf);
    return p && p->isAlive ? (int)p->execs : MYNOS_ERR_INVALID;
  }
  case MYNOS_EXEC_ARGS: {
    /* pid len buf: that process's arguments (as they were given to it,
       each ended by a NUL; the first ARGS_KEPT bytes), len bytes at most
       copied to buf; their length. Every process's, as on Unix, but for a
       confined caller (an agent's task, mynos-belk): its own namespace's
       only. pid 0: the bytes the kernel keeps for all */
    /* (in pieces, each on the kernel's stack, then to the caller: a copy
       to its memory may wait for a page, while that process ends or
       becomes another program and its arguments are freed; so, before
       each piece, the process looked up again, its execs and who may
       read it checked again: nothing of it is held across a wait. A
       buffer the caller may not write is an error, the caller goes on) */
    pid_t pid = (pid_t)(long)elf;
    char * buf = (char *)argv, piece[256];
    process_descriptor_t * p;
    uint32_t done = 0, n, total, execs;
    if (pid == 0) return (int)argsKeptBytes;
    if ((p = proc(pid)) == NULL || !p->isAlive) return MYNOS_ERR_INVALID;
    if (self->confined && p->ns != self->ns) return MYNOS_ERR_DENY;
    if (p->args == NULL) return 0;
    total = p->args->len;
    execs = p->execs;
    if (len > total) len = total;
    while (done < len) {
      self = processTable[currProcess];
      if ((p = proc(pid)) == NULL || !p->isAlive || p->execs != execs || p->args == NULL)
        return MYNOS_ERR_INVALID;               /* it ended, or became another program */
      if (self->confined && p->ns != self->ns) return MYNOS_ERR_DENY;
      n = len - done < sizeof piece ? len - done : sizeof piece;
      kmemcpy(piece, p->args->bytes + done, n);
      if (copy_to_user(buf + done, piece, n)) return MYNOS_ERR_INVALID;
      done += n;
    }
    return (int)total;
  }
  }
  return MYNOS_ERR_INVALID;
}

void killProcess(int status) {
  endProcess(processTable[currProcess], status, THREAD_SPACE(currThread));
}

/* kill (34): end another process, as if it had been killed (SIGKILL).
   Not init, not the idle process, not a process with privileges the
   caller lacks (drivers: only a driver ends a driver), and not another
   user's, but for the system (user 0). A process may end itself. */
int _mynos_syscall_kill(pid_t pid) {
  return _mynos_syscall_signal(pid, SIGKILL);
}

/* ---- signals (doc/decisions/signals.md) ----
   A process that handles some says which (signals, native 48) and has a
   thread wait for them on a semaphore, as a driver waits for its IRQ and
   the pager for a fault: a signal sent is a bit and a V, nothing is
   allocated, and the thread then asks which (one of each kind waits at
   most, as POSIX's). What a handler is, and when it runs, is libmynos's. */

void initSignals(process_descriptor_t * p) {
  p->sigHandled = p->sigIgnored = p->sigPending = 0;
  p->faultEntry = 0;
  p->foreignLo = p->foreignHi = 0;
  p->sigByThread = 0;
  p->sigSem = -1;                 /* (freed with the process's semaphores) */
}

/* a signal for a process that handles it: 1 if it does (or ignores it) */
static int postSignal(process_descriptor_t * p, int sig, pid_t from) {
  uint32_t bit = 1u << sig;
  if (p->sigIgnored & bit) return 1;
  if (!(p->sigHandled & bit) || p->sigSem < 0) return 0;
  p->sigFrom[sig] = from;
  if (!(p->sigPending & bit)) {
    p->sigPending |= bit;
    __OS_sem_V(p->sigSem);
  }
  return 1;
}

/* may the caller signal p? kill's rules (_mynos_syscall_signal's, for
   fault.c's signal to a thread) */
int signalAllowed(process_descriptor_t * p) {
  process_descriptor_t * self = processTable[currProcess];
  if (p == self) return 1;
  if (PSLOT(p->pid) == 0 || p->pid == 1) return 0;
  if (p->privileges & ~self->privileges) return 0;
  if (!sameUser(self, p)) return 0;
  if (self->confined && !ofFence(self, p)) return 0;
  return 1;
}

/* signals (48), the caller's own. 0: the semaphore its signal thread waits
   on. 1: the signals it handles, and those it ignores (never SIGKILL and
   SIGSTOP). 2: the next one that waits, its sender's pid in *a; 0: none.
   3: those it ignores (a program started by exec: its process's before) */
int _mynos_syscall_signals(uint32_t op, long a, long b) {
  process_descriptor_t * p = processTable[currProcess];
  int sig;
  switch (op) {
  case 0:
    if (p->sigSem < 0) {
      if ((p->sigSem = __OS_sem_allocateSemaphore(0)) < 0) return MYNOS_ERR_FULL;
      __OS_sem_setOwner(p->sigSem, CURRPID);
    }
    return p->sigSem;
  case 1:
    p->sigHandled = (uint32_t)a & ~(1u | 1u << SIGKILL | 1u << SIGSTOP);
    p->sigIgnored = (uint32_t)b & ~(1u | 1u << SIGKILL | 1u << SIGSTOP);
    p->sigPending &= p->sigHandled;
    return 0;
  case 2:
    for (sig = 1; sig < NSIGNALS && !(p->sigPending & (1u << sig)); sig++) ;
    if (sig == NSIGNALS) return 0;
    if (a && copy_to_user((void *)a, &p->sigFrom[sig], sizeof p->sigFrom[sig]) < 0)
      return MYNOS_ERR_INVALID;
    p->sigPending &= ~(1u << sig);
    return sig;
  case 3:
    return (int)(p->sigIgnored & 0x7fffffff);
  }
  return MYNOS_ERR_INVALID;
}

/* signal (46): a signal to a process, which handles it (above), or ignores
   it, or has done what it does by default: SIGCHLD, SIGURG and SIGWINCH
   nothing; SIGSTOP, SIGTSTP, SIGTTIN and SIGTTOU stop it, none of its
   threads runs until SIGCONT; the others end it, each with its status.
   kill's rules; a process may stop itself (stopSelf). Which processes to
   stop together (a program and those it started) is the caller's business
   (libmynos). */

/* a process that stops itself (raise(SIGSTOP), a program's Ctrl-Z:
   kill(0, SIGTSTP); mynos-7wqy.42): the stop is the whole process's,
   whichever of its threads called; the calling thread leaves the
   processor here and the call answers 0 once SIGCONT has come. It stays
   in the ready queue, which sched() passes over while the mark is set,
   and nothing else of the kernel's is held. A SIGCONT cannot come between
   the mark and the switch: the big kernel lock is this processor's until
   another thread leaves the kernel, and then this one is in the queue. The
   loop: sched() may give back the caller (no other thread ready, no idle
   thread), and a second thread that stops its stopped process waits too,
   as on Linux */
static int stopSelf(process_descriptor_t * p) {
  while (p->isAlive && p->stopped) sched();
  return 0;
}

int _mynos_syscall_signal(pid_t pid, int sig) {
  process_descriptor_t * p = proc(pid);
  process_descriptor_t * self = processTable[currProcess];
  if (p == NULL || !p->isAlive) return MYNOS_ERR_INVALID;
  if (PSLOT(pid) == 0 || pid == 1) return MYNOS_ERR_DENY;
  if (p->privileges & ~self->privileges) return MYNOS_ERR_DENY;
  if (!sameUser(self, p)) return MYNOS_ERR_DENY;
  if (self->confined && !ofFence(self, p)) return MYNOS_ERR_DENY;
  if (sig < 1 || sig >= NSIGNALS) return MYNOS_ERR_INVALID;
  /* (stopped, it takes what is sent once it goes on) */
  if (sig != SIGCONT && postSignal(p, sig, CURRPID)) return 0;
  switch (sig) {
  case SIGCHLD: case SIGURG: case SIGWINCH:
    return 0;
  case SIGSTOP: case SIGTSTP: case SIGTTIN: case SIGTTOU:
    if (p->stopped) return p == self ? stopSelf(p) : 0;
    p->stopped = sig;
    p->stopTold = 0;
    arch_smp_kick_process(pid);   /* its threads on other processors: off them */
    __OS_ipc_receiverStopped(pid);
    tellParent(p);
    return p == self ? stopSelf(p) : 0;
  case SIGCONT:
    if (p->stopped) {
      p->stopped = 0;
      arch_smp_kick();            /* its ready threads: a processor that idles */
    }
    postSignal(p, sig, CURRPID);
    return 0;
  }
  printk("process ");
  print_int(pid);
  printk(" (");
  printk(p->name);
  printk(sig == SIGINT ? ") interrupted by " : ") killed by ");
  print_int(self->pid);
  print_char('\n');
  if (p == self) {
    killProcess(SIGNAL_STATUS(sig));
    sched();                      /* never returns */
  }
  endProcess(p, SIGNAL_STATUS(sig), THREAD_SPACE(p->tss));
  return 0;
}

/* out of memory (mem.c's page fault, from user mode, no free frame): the
   process with the most pages in memory ends, as Linux's OOM killer
   chooses; never init (pid 1) nor a driver (the io privilege: the
   system's own). 1 if another process was killed (its frames come back
   when it is reaped), 0 if the caller is the one to end
   (doc/decisions/program-memory.md, mynos-dbrv.5) */
extern uint32_t __OS_residentPages(process_descriptor_t * p);
/* processes that ended and whose memory is still to be freed (reapZombies,
   at the next switch): their frames are on their way back */
int zombiesPending(void) {
  return zombies != NULL;
}

int oomKillLargest(void) {
  process_descriptor_t * self = processTable[currProcess], * victim = NULL;
  uint32_t best = 0, i, n;
  for (i = 1; i < numProcess; i++) {
    process_descriptor_t * p = processTable[i];
    if (p == NULL || !p->isAlive || p->tss == NULL || p->pid == 1 ||
	(p->privileges & MYNOS_PRIV_IO))
      continue;
    n = __OS_residentPages(p);
    if (n > best) { best = n; victim = p; }
  }
  if (victim == NULL || victim == self) return 0;
  printk("process ");
  print_int(victim->pid);
  printk(" (");
  printk(victim->name);
  printk(") killed: out of memory, the largest (");
  print_uint(best);
  printk(" pages)\n");
  endProcess(victim, SIGNAL_STATUS(SIGKILL), THREAD_SPACE(victim->tss));
  return 1;
}

void freeProcessDescriptor(pid_t pid) {
  uint32_t slot = PSLOT(pid);
  if (slot == 0 || proc(pid) == NULL) return;
  keptArgsDrop(processTable[slot]->args);
  keptArgsDrop(processTable[slot]->argsInFlight);
  kfree(processTable[slot]);
  processTable[slot] = NULL;
  generation[slot] = (generation[slot] + 1) % PID_GENERATIONS;
}

/*
 * Frees the memory of the processes that ended, except the current one
 * (it may be the process that is ending, still on its own stack): called
 * by the scheduler, and by wait4 before it frees a child's descriptor.
 */
void reapZombies(void) {
  process_descriptor_t ** pz = &zombies;
  while (*pz) {
    process_descriptor_t * z = *pz;
    tss_t * t, * next;
    uint32_t i, busy = 0;
    /* a processor still on one of its threads (not yet switched out: its
       kernel stack, its address space): later. By pid: its slot in the
       process table may be free already */
    for (i = 0; i < ncpus; i++)
      if (cpus[i].thread && cpus[i].thread->pid == z->pid) busy = 1;
    if (busy) {
      pz = (process_descriptor_t **)&z->nextZombie;
      continue;
    }
    *pz = z->nextZombie;

    freeAddressSpace(z);
#ifdef ARCH_HAS_LDT
    arch_ldt_drop(z);
#endif
    for (t = z->tss; t; t = next) { next = t->next; kfree(t); }
    for (t = z->deadThreads; t; t = next) { next = t->next; kfree(t); }
    z->tss = z->deadThreads = NULL;
    rg_freeAll(&(z->regions));
    z->memFreed = 1;

    /* nobody will collect its status */
    if (z->ppid == 0 || z->reaped || !proc(z->ppid) ||
	!proc(z->ppid)->isAlive)
      freeProcessDescriptor(z->pid);
  }
}

/* group (50, doc/decisions/groups.md): a process's group and its session
   are numbers, its parent's at spawn and fork, kept by exec. Whom a group's
   signal reaches, and which one a terminal has in front, is not for here.
     MYNOS_GROUP_OF pid (0: the caller)    its group
     MYNOS_SESSION_OF pid                  its session
     MYNOS_GROUP_SET pid group (0: pid)    ours or a child's, to one of our
                                           session, or to a new one, its own
     MYNOS_SESSION_NEW                     the caller leads a new session,
                                           and a group in it */
int _mynos_syscall_group(int op, int pid, int group) {
  process_descriptor_t * self = processTable[currProcess];
  process_descriptor_t * p = pid == 0 ? self : proc(pid);
  uint32_t i;
  if (p == NULL || (!p->isAlive && op != MYNOS_GROUP_OF)) return MYNOS_ERR_INVALID;
  switch (op) {
  case MYNOS_GROUP_OF: return p->group;
  case MYNOS_SESSION_OF: return p->session;
  case MYNOS_GROUP_SET:
    if (group < 0 || (p != self && p->ppid != self->pid)) return MYNOS_ERR_INVALID;
    if (p->session != self->session || p->session == p->pid) return MYNOS_ERR_DENY;
    if (group == 0) group = p->pid;
    if (group != p->pid) {
      for (i = 1; i < numProcess; i++) {
	process_descriptor_t * q = processTable[i];
	if (q && q->group == group && q->session == self->session) break;
      }
      if (i == numProcess) return MYNOS_ERR_DENY;
    }
    p->group = group;
    return 0;
  case MYNOS_SESSION_NEW:
    for (i = 1; i < numProcess; i++)       /* (not a group's leader) */
      if (processTable[i] && processTable[i]->group == self->pid) return MYNOS_ERR_DENY;
    return self->group = self->session = self->pid;
  }
  return MYNOS_ERR_INVALID;
}

/* user (52, doc/decisions/users.md): whose a process is, a number, and the
   groups that user is in, at most USER_GROUPS numbers. The kernel keeps them,
   says them, and holds kill, the ports and the recorder to them; names,
   passwords, what a group is for, who is an administrator: userd's, and
   the services'. User 0 is the system.
     MYNOS_USER_OF pid buf (0: the caller)  its identity, in one call
     MYNOS_USER_CALLER channel buf          that of the process at the other
                                            end of the caller's channel
     MYNOS_USER_SET pid buf                 the user and groups in buf are
                                            that process's from now on; its
                                            privileges go (MYNOS_PRIV_USERS)
     MYNOS_USER_DROP buf                    the caller's groups are those in
                                            buf, all among those it has
     MYNOS_USER_REVOKE user group           no process of that user is in
                                            that group (MYNOS_PRIV_USERS)
     MYNOS_USER_WATCHERS group              who is in it may use the recorder
                                            and read the kernel's log, which
                                            have everybody's (MYNOS_PRIV_USERS;
                                            0: the system only)
     MYNOS_USER_OPEN port 1 (0)             the caller's port is for the other
                                            users too (no more); not for who
                                            is in a fence. 2: whether it is,
                                            for anybody */
static uint32_t watchers;
extern int _mynos_syscall_channelPeer(int32_t c);

int inGroup(process_descriptor_t * p, uint32_t group) {
  uint32_t i;
  for (i = 0; i < p->ngroups; i++) if (p->groups[i] == group) return 1;
  return 0;
}

/* may the current process see what everybody does? */
int mayWatch(void) {
  process_descriptor_t * self = processTable[currProcess];
  if (self->confined) return 0;        /* (an agent's task is no administrator) */
  return self->user == 0 || (watchers != 0 && inGroup(self, watchers));
}

int _mynos_syscall_user(int op, int a, struct mynos_identity * buf) {
  process_descriptor_t * self = processTable[currProcess], * p;
  int priv = self->privileges & MYNOS_PRIV_USERS;
  struct mynos_identity id;
  uint32_t i, k;
  switch (op) {
  case MYNOS_USER_CALLER:
    a = _mynos_syscall_channelPeer(a);
    if (a < 0) return a;
    /* fall through */
  case MYNOS_USER_OF:
    p = a == 0 ? self : proc(a);
    if (p == NULL || !p->isAlive) return MYNOS_ERR_INVALID;
    kbzero(&id, sizeof id);
    id.pid = p->pid;
    id.user = p->user;
    id.flags = (p->privileges & 0xFF) | (p->confined ? MYNOS_IDENTITY_CONFINED : 0);
    id.ngroups = p->ngroups;
    kmemcpy(id.groups, p->groups, p->ngroups * sizeof id.groups[0]);
    return copy_to_user(buf, &id, sizeof id) < 0 ? MYNOS_ERR_INVALID : 0;
  case MYNOS_USER_SET:
    if (!priv) return MYNOS_ERR_DENY;
    if (copy_from_user(&id, buf, sizeof id) < 0 || id.ngroups > USER_GROUPS) return MYNOS_ERR_INVALID;
    /* (looked up after the copy, which may wait for a page) */
    if (a <= 1 || (p = proc(a)) == NULL || !p->isAlive) return MYNOS_ERR_INVALID;
    p->user = id.user;
    p->ngroups = id.ngroups;
    kbzero(p->groups, sizeof p->groups);
    kmemcpy(p->groups, id.groups, id.ngroups * sizeof id.groups[0]);
    p->privileges = 0;
    return 0;
  case MYNOS_USER_DROP:
    if (copy_from_user(&id, buf, sizeof id) < 0 || id.ngroups > USER_GROUPS) return MYNOS_ERR_INVALID;
    for (i = 0; i < id.ngroups; i++) if (!inGroup(self, id.groups[i])) return MYNOS_ERR_DENY;
    self->ngroups = id.ngroups;
    kmemcpy(self->groups, id.groups, id.ngroups * sizeof id.groups[0]);
    return 0;
  case MYNOS_USER_REVOKE:
    if (!priv) return MYNOS_ERR_DENY;
    for (i = 1; i < numProcess; i++) {
      if ((p = processTable[i]) == NULL || p->user != (uint32_t)a) continue;
      for (k = 0; k < p->ngroups; )
        if (p->groups[k] == (uint32_t)(unsigned long)buf) p->groups[k] = p->groups[--p->ngroups];
        else k++;
    }
    return 0;
  case MYNOS_USER_WATCHERS:
    if (!priv) return MYNOS_ERR_DENY;
    watchers = (uint32_t)a;
    return 0;
  case MYNOS_USER_OPEN: {
    port_t * port = getPort(a);
    long how = (long)buf;
    if (how < 0 || how > 2) return MYNOS_ERR_INVALID;
    /* (closed and not there: the same answer, as to who connects) */
    if (how == 2) return port != NULL && (p = proc(port->owner)) != NULL && openPort(port, p);
    if (port == NULL) return MYNOS_ERR_INVALID;
    if (port->owner != self->pid || self->confined) return MYNOS_ERR_DENY;
    port->open = how ? (int32_t)self->user : -1;
    return 0;
  }
  }
  return MYNOS_ERR_INVALID;
}

/* namespace (47, mynos-ewyy.1, doc/decisions/filesystem.md): a process's
   namespace is a number, its parent's at spawn and fork; mountd keeps the
   mount table of each. A generation counts the changes to a namespace's
   table: a process keeps its own table and asks for it again when the
   generation of its namespace, or its namespace, is not the one it read
   it at. NS_GENERATIONS counters, a namespace's the one of its number
   modulo that: two namespaces that share one make a process read its
   table again for nothing, never keep an old one.
     MYNOS_NS_OF pid (0: the caller)       its namespace
     MYNOS_NS_SET pid ns                   gives it another (MYNOS_PRIV_NS)
     MYNOS_NS_GENERATION                   our namespace's generation
     MYNOS_NS_GENERATION ns 1              namespace ns's (a service's
                                           cache of what a caller sees)
     MYNOS_NS_CHANGED ns                   one more for ns (MYNOS_PRIV_NS)
     MYNOS_NS_CONFINE pid ns               as SET, and in a fence (below)
     MYNOS_NS_CONFINED pid (0: the caller) whether it is in one
     MYNOS_NS_NAMED port                   it has a name (MYNOS_PRIV_NS)
     MYNOS_NS_GRANT ns port                who is in ns may connect to it, and
                                           to its process's ports that have no
                                           name (MYNOS_PRIV_NS) */
#define NS_GENERATIONS 64
static uint32_t ns_generation[NS_GENERATIONS];

int _mynos_syscall_namespace(int op, int a, int b) {
  process_descriptor_t * p;
  int priv = processTable[currProcess]->privileges & MYNOS_PRIV_NS;
  switch (op) {
  case MYNOS_NS_OF:
    p = a == 0 ? processTable[currProcess] : proc(a);
    if (p == NULL || !p->isAlive) return MYNOS_ERR_INVALID;
    return (int)(p->ns & 0x7fffffff);
  case MYNOS_NS_SET:
    if (!priv) return MYNOS_ERR_DENY;
    if (b < 0 || (p = proc(a)) == NULL || !p->isAlive) return MYNOS_ERR_INVALID;
    p->ns = (uint32_t)b;
    return 0;
  case MYNOS_NS_CONFINE:
    if (!priv) return MYNOS_ERR_DENY;
    if (b <= 0 || (p = proc(a)) == NULL || !p->isAlive) return MYNOS_ERR_INVALID;
    if (fenceOf((uint32_t)b, 1) == NULL) return MYNOS_ERR_FULL;
    p->ns = (uint32_t)b;
    p->confined = 1;
    return 0;
  case MYNOS_NS_CONFINED:
    p = a == 0 ? processTable[currProcess] : proc(a);
    if (p == NULL || !p->isAlive) return MYNOS_ERR_INVALID;
    return (int)p->confined;
  case MYNOS_NS_NAMED: {
    port_t * port = getPort(a);
    if (!priv) return MYNOS_ERR_DENY;
    if (port == NULL) return MYNOS_ERR_INVALID;
    port->named = 1;
    return 0;
  }
  case MYNOS_NS_GRANT: {
    fence_t * f;
    port_t * port = getPort(b);
    if (!priv) return MYNOS_ERR_DENY;
    if (a <= 0 || port == NULL || (f = fenceOf((uint32_t)a, 1)) == NULL) return MYNOS_ERR_INVALID;
    port->fences |= 1u << (f - fences);
    f->reached[PSLOT(port->owner) / 32] |= 1u << PSLOT(port->owner) % 32;
    return 0;
  }
  case MYNOS_NS_GENERATION:
    if (b == 1) {
      if (a < 0) return MYNOS_ERR_INVALID;
      return (int)(ns_generation[(uint32_t)a % NS_GENERATIONS] & 0x7fffffff);
    }
    return (int)(ns_generation[processTable[currProcess]->ns % NS_GENERATIONS] & 0x7fffffff);
  case MYNOS_NS_CHANGED:
    if (!priv) return MYNOS_ERR_DENY;
    if (a < 0) return MYNOS_ERR_INVALID;
    return (int)(++ns_generation[(uint32_t)a % NS_GENERATIONS] & 0x7fffffff);
  }
  return MYNOS_ERR_INVALID;
}
