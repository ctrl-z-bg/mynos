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

#ifndef __PROCESS_H__
#define __PROCESS_H__

#include "tss.h"
#include "mem/regions.h"
#include "global.h"
#include "list.h"

#define MAXPROCESSES (1000)
#define MAXOPENSERVICES (100)
/* user mode, interrupts on; IOPL 3 (port I/O) for privileged processes
   only (doc/decisions/identity-and-permissions.md) */
#define INITIAL_EFLAGS (0x0200)
#define IOPL3          (0x3000)

/* Pids carry a generation (doc/decisions/identity-and-permissions.md):
   pid = slot + MAXPROCESSES * generation, the slot being the index in
   processTable. A pid names one process for its whole life: when its slot
   is reused, the new process has another pid. Generations wrap at
   PID_GENERATIONS, so that pids stay below 10^9 (thread ids are above). */
#define PID_GENERATIONS (1000000)
#define PSLOT(pid) ((uint32_t)(pid) % MAXPROCESSES)

typedef int servicesTable_t;

/* the process data at the end of the process memory space */
typedef struct {
  /* service descriptor table */
  servicesTable_t servicesTable[MAXOPENSERVICES];
} processData_t;

typedef struct {
  tss_t * tss;

  /* selector of the task's tssd */
  uint32_t isAlive;
  pid_t ppid;
  pid_t pid;

  uint32_t numThreads;

  processData_t * processData;

  /* its linear space's regions (mem/regions.h) */
  rgmap_t regions;

  /* these are the lists of ports and channels of this process */
  list_t channelList[1];
  list_t portList[1];

  /* this is the physical address of the page table using to access
     all process' page tables (the last one...) */
  void * ptsMirror;

  /* termination, for the parent's waitpid: the status in the Linux
     encoding (exit code << 8, or the signal number), whether the parent has
     collected it, and a semaphore V'd once for every child that ends */
  int exitStatus;
  uint32_t reaped;
  int childSem;

  /* ending: the threads that exited (their tss and kernel stacks are
     reused by the next threads), the page directory of the process, and
     the list of ended processes whose memory is still to be freed (it can
     be freed only from another process: see reapZombies) */
  tss_t * deadThreads;
  paddr_t pgdirPhys;
  uint32_t memFreed;
  void * nextZombie;

  /* the program's name, for the event recorder (trace.c) */
  char name[16];
  /* its arguments as spawn or exec gave them, each ended by a NUL, for
     /proc/PID/cmdline (mynos-7wqy.9; MYNOS_EXEC_ARGS): the first
     ARGS_KEPT bytes, shared with the children a fork makes; NULL if there
     was no memory for them (the process is made all the same) */
  struct kept_args * args;
  /* a copy being made for a child of this process (keepArgs): the
     caller's while reading its strings may wait for a page, so that it is
     freed with the caller if the caller ends meanwhile */
  struct kept_args * argsInFlight;
  uint32_t privileges;        /* MYNOS_PRIV_* */
  /* its namespace (mynos-ewyy.1, doc/decisions/filesystem.md): a number
     mountd gives, its mount table there; the parent's, at spawn and fork.
     0: the system's */
  uint32_t ns;
  uint32_t confined;          /* (a fence: process.c, mynos-belk) */
  pid_t group, session;       /* (native 50, doc/decisions/groups.md) */
  /* whose it is (native 52, doc/decisions/users.md): a number, 0 the
     system, and a short list of numbers, the groups that user is in; what
     they mean is userd's. The parent's at spawn and fork, kept by exec */
#define USER_GROUPS 32
  uint32_t user, ngroups, groups[USER_GROUPS];
  uint32_t bytecode;          /* started as ocamlrun: an OCaml program */
  /* CPU time: the timer ticks that found this process running (getrusage,
     times, the CPU-time clocks) */
  uint32_t cpuTicks;
  /* page faults resolved for it (mynos-0ho): fresh pages allocated on
     use, copy-on-write copies (or a last reference made writable) */
  uint32_t faultsAlloc, faultsCow;
  /* stopped (signal, native 46: Ctrl-Z): none of its threads is scheduled
     until it is continued; they stay in the queues they are in, so that a
     wake-up meanwhile is kept. stopTold: its parent's wait has said it */
  uint32_t stopped, stopTold;
  /* its threads waiting in wait4 for a child, each on its own private
     semaphore: a child's end wakes them all (each may wait for another
     child). Beyond CHILD_WAITERS, on childSem, one at a time. */
#define CHILD_WAITERS 16
  void * childWaiting[CHILD_WAITERS];
  /* the signals it handles itself, or ignores (native 48: bit n, signal n),
     those that wait to be taken and who sent them, and the semaphore its
     signal thread waits on (libmynos's signals.c; -1: none) */
#define NSIGNALS 32
  uint32_t sigHandled, sigIgnored, sigPending;
  vaddr_t faultEntry;         /* where its threads' faults go (fault.c; 0: they end it) */
  vaddr_t foreignLo, foreignHi;  /* its code that may make foreign calls; from
                                  elsewhere they are handed to it (fault.c,
                                  doc/decisions/foreign-calls.md; 0, 0: none) */
  uint32_t sigByThread;       /* 1: a signal to one of its threads goes to that
                                 thread, as a fault record (fault.c, native 51's set) */
  /* x86-64: its LDT (arch/x86_64/ldt.c, Linux's modify_ldt: 32-bit code,
     Wine's WoW64, mynos-m3mx.31): 8192 entries, made at its first entry;
     archLdtUsed: one past the highest written. NULL elsewhere */
  void * archLdt;
  uint32_t archLdtUsed;
  pid_t sigFrom[NSIGNALS];
  int sigSem;
  /* exec (native 49): the process made ready, whose program this one is
     about to become (0: none); and how many times it has become another
     (never 0 again: MYNOS_EXEC_COUNT) */
  pid_t execPid;
  uint32_t execs;
} process_descriptor_t;

extern process_descriptor_t * processTable[];
extern uint32_t numProcess;
/* what each processor runs (doc/decisions/smp.md): the current thread and
   process are the processor's own; arch_cpu() is the one running this
   code (percpu.h: one on the i386; on x86-64 found through GS) */
#ifdef __aarch64__
#define MAXCPUS 8                       /* (QEMU's virt with a GICv2; a Pi has four) */
#else
#define MAXCPUS 16                      /* x86-64 (mynos-cdeq); smp.c's masks reach 32 */
#endif
struct cpu {
  struct cpu * self;              /* x86-64: %gs:0 */
  uint64_t rsp0;                  /* x86-64: %gs:8, the thread's kernel stack (syscall) */
  uint64_t user_rsp;              /* x86-64: %gs:16, syscall's scratch */
  tss_t * thread;                 /* the current thread */
  uint32_t process;               /* the current process's slot */
  uint32_t id;                    /* 0: the processor that booted */
  uint32_t apic_id;               /* its local APIC's */
  tss_t * idle;                   /* its idle thread */
  tss_t * wakee;                  /* a thread its thread woke, to run next (sched.c) */
  uint32_t wakee_idle;            /* wakee: an idle processor's at the next tick */
  uint32_t sync_wake;             /* its thread wakes one it will wait for (sched.c) */
  uint32_t depth;                 /* x86-64: its ways into the kernel now (the big lock) */
  volatile uint32_t flush;        /* x86-64: its TLB to flush (another processor asks) */
};
extern struct cpu cpus[MAXCPUS];
extern uint32_t ncpus;
#include "percpu.h"
#define currThread (arch_cpu()->thread)
#define currProcess (arch_cpu()->process)

/* the current process's pid */
#define CURRPID (processTable[currProcess]->pid)

/* out of memory: the largest process (not init, not a driver) ends;
   1 if it is another than the caller (process.c) */
int oomKillLargest(void);
/* ended processes whose memory is yet to be freed (process.c) */
int zombiesPending(void);
/* the RAM disk mapped read-only into the current process (each arch's space.c;
   only memrofsd asks: doc/decisions/program-memory.md): its address, the
   same if it is there already; 0 if it does not fit */
vaddr_t __OS_mapRamdisk(void);

/* the process of a pid (alive, or ended and not collected yet), or NULL:
   no such pid, or its slot holds a later process */
static inline process_descriptor_t * proc(pid_t pid) {
  process_descriptor_t * p;
  if (pid < 0) return NULL;
  p = processTable[PSLOT(pid)];
  return (p && p->pid == pid) ? p : NULL;
}

/* the number of running processes */
extern uint32_t numProcesses;

/* the number of running threads */
extern uint32_t numThreads;

void initStack(uint32_t s, tss_t * tss);

void initProcessTable();

process_descriptor_t * spawnProcess(process_descriptor_t * desc, 
				    uint32_t * test_start, uint32_t test_len,
				    char ** argv, char ** envp, int user);
int createProcess(uint32_t * elf, uint32_t len, char ** argv, char ** envp,
		  pid_t ppid, uint32_t privileges,
		  int user);
void killProcess(int status);

int _mynos_syscall_kill(pid_t pid);
int _mynos_syscall_signal(pid_t pid, int sig);
int _mynos_syscall_signals(uint32_t op, long a, long b);
void initSignals(process_descriptor_t * p);
int _mynos_syscall_namespace(int op, int a, int b);
/* a process's arguments: one more holder (a fork), one less (its end) */
void keptArgsHeld(struct kept_args * a);
void keptArgsDrop(struct kept_args * a);
int _mynos_syscall_group(int op, int pid, int group);
struct mynos_identity;
int _mynos_syscall_user(int op, int a, struct mynos_identity * buf);
int inGroup(process_descriptor_t * p, uint32_t group);
int mayWatch(void);
int _mynos_syscall_exec(uint32_t op, uint32_t * elf, uint32_t len,
			char ** argv, char ** envp);
int allocPid(void);
/* frees the frames of an address space given its page directory's and
   its mirror's frames (an ended process's, or a fork's that failed) */
void __OS_freeSpaceFrames(uint32_t pdFrame, uint32_t mirrorFrame);
/* the frames of an ended process's address space freed (arch/ARCH/space.c) */
void freeAddressSpace(process_descriptor_t * d);
/* fork's copy of the current address space (arch/ARCH/space.c) */
int arch_space_fork(paddr_t * pd, paddr_t * mirror);
void reapZombies(void);
void freeProcessDescriptor(pid_t pid);

/* Linux wait status of a process that called exit(code) / was killed */
#define EXIT_STATUS(code) (((code) & 0xFF) << 8)
#define SIGNAL_STATUS(sig) ((sig) & 0x7F)
#define SIGILL  4
#define SIGFPE  8
#define SIGKILL 9
#define SIGINT 2
#define SIGTERM 15
#define SIGCHLD 17
#define SIGCONT 18
#define SIGSTOP 19
#define SIGTSTP 20
#define SIGTTIN 21
#define SIGTTOU 22
#define SIGURG 23
#define SIGWINCH 28
/* ... and of one stopped (wait4 with WUNTRACED) */
#define STOP_STATUS(sig) (((sig) << 8) | 0x7F)
#define SIGSEGV 11

/* x86-64's LDT (arch/x86_64/ldt.c, mynos-m3mx.31): a fork's child's copy,
   freed at exec and at the end */
#ifdef ARCH_HAS_LDT
void arch_ldt_fork(process_descriptor_t * child, process_descriptor_t * parent);
void arch_ldt_drop(process_descriptor_t * p);
#endif

#endif
