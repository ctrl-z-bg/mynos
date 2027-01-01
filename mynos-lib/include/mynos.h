/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

#ifndef __MYNOS_H__
#define __MYNOS_H__

#include <mynos_registry.h>

// MYNOS ERRORS
#define MYNOS_ERR_FULL     (-1)
#define MYNOS_ERR_BUSY     (-2)
#define MYNOS_ERR_INVALID  (-3)
#define MYNOS_ERR_DENY     (-4)
#define MYNOS_ERR_BROKEN   (-5)
#define MYNOS_ERR_EXPIRED  (-6)
/* a receive with MYNOS_IPC_INTR ended by a signal sent to the thread: its
   channel freed by the kernel, the request abandoned (the service's answer
   fails: doc/decisions/signals.md, "A thread waiting for a service") */
#define MYNOS_ERR_INTR     (-7)

// IPC FLAGS
#define MYNOS_IPC_SHARED     0x1
#define MYNOS_IPC_NONBLOCK   0x2
/* recv: a signal sent to the receiving thread (tgkill) ends the wait,
   unless the message is there: MYNOS_ERR_INTR, the channel freed */
#define MYNOS_IPC_INTR       0x4
/* send, with MYNOS_IPC_SHARED: uncached memory (MYNOS_DMA_UNCACHED) is
   uncached for the receiver too. Without it the receiver's pages are
   cached, and it writes its caches back by hand (a video decoder reads
   its pictures again: mediad). AArch64's only, as MYNOS_DMA_UNCACHED */
#define MYNOS_IPC_UNCACHED   0x8

/* PREDEFINED PORTS: the ones below MYNOS_FIRST_FREE_PORT are taken by
   number only (allocPortP), by privileged processes */
#define MYNOS_PORT_REGISTRY 0
#define MYNOS_FIRST_FREE_PORT 16

/* privileges of a process (doc/decisions/identity-and-permissions.md):
   given at spawn, at most the parent's own */
#define MYNOS_PRIV_IO 1        /* port I/O and IRQs: drivers */
#define MYNOS_PRIV_USERS 4     /* whose a process is, changed: userd
                                  (mynos_user) */
#define MYNOS_PRIV_NS 2        /* a process's namespace changed: mountd
                                  (mynos_namespace) */
/* with driverRegister's irq: a PCI line, level-triggered, which drivers
   may share; the kernel masks it at each interrupt, and each driver
   acknowledges with enableIrq once it has talked to its device: the line
   is unmasked when all have. So a driver on such a line always waits
   for its interrupts (a thread of its own), even between requests */
#define MYNOS_IRQ_PCI 0x100
/* processInfo's result: the privileges, and this bit while it runs */
#define MYNOS_PROC_ALIVE 0x100
#define MYNOS_PROC_BYTECODE 0x200   /* processes(): an OCaml program, on ocamlrun */
#define MYNOS_PROC_STOPPED 0x400    /* stopped (mynos_signal) */
#define MYNOS_PROC_SIGINT 0x800     /* handles SIGINT, or ignores it (signals.c) */

// under this size (byte) the message is copied if not shared
// (copied twice, to be honest)
#define MYNOS_SHORT_MESSAGE_SIZE 8

typedef struct {
  void * start;
  unsigned int size;
  int isShort;
} mynos_msg_t;

typedef struct {
  unsigned int numProcesses;
  unsigned int numThreads;
  unsigned int pid;
  unsigned int ppid;
  unsigned int freeppages;
} mynos_stats_t;

/* IPC */
int mynos_send(int channel, void * buf, unsigned int size,
	       unsigned int flags);
int mynos_recv(int channel, mynos_msg_t **pmsg, 
	       unsigned int flags, unsigned int timeout);
/* send and receive an empty message */
void mynos_signalSync(int channel);
void mynos_waitSync(int channel);
int mynos_freeChannel(int c);
int mynos_freeMsg(mynos_msg_t ** pmsg);

/* Port */
int mynos_allocPort();
int mynos_allocPortP(int port);
int mynos_connectToPort(int port);
int mynos_listenPort(int port);
int mynos_changePortOwner(int port, int newpid);
/* the pid of the process at the other end of a channel of ours: a
   service's caller (doc/decisions/identity-and-permissions.md) */
int mynos_channelPeer(int channel);
int mynos_freePort(int port);

/* Semaphore */
int mynos_P(int sem);
int mynos_tryP(int sem);   /* 0: taken, 1: would block, <0: error */
int mynos_V(int sem);
int mynos_initSem(unsigned int n);
int mynos_freeSem(int sem);

int mynos_enableIrq(unsigned short n);
int mynos_disableIrq(unsigned short n);

int mynos_driverRegister(char * name, unsigned int irq, 
			 unsigned int * io, unsigned int * mem);

int mynos_serviceRegister(char * name);
int mynos_clientRegister(char * name);

void outportb(unsigned short port,unsigned char value);
unsigned char inportb(unsigned short port);

/* THREADS STUFF */
int mynos_threadCreate(void * (*start_routine)(void *), 
		  void * arg, void * stack, unsigned int flags);
void mynos_threadExit(void * retval);
int mynos_threadSelf();

/* TIMER */
/* block the calling thread for at least usec microseconds (1 ms ticks) */
/* a driver's exit code when the hardware it drives is not there (init:
   "no device", not restarted, not a failure; sysexits' EX_UNAVAILABLE).
   Supervisor.exit_no_device in OCaml */
#define MYNOS_EXIT_NO_DEVICE 69

int mynos_sleep(unsigned long usec);
int mynos_setTimer(unsigned long usec);  /* old name of mynos_sleep */

/* STATS */
void mynos_stats(mynos_stats_t * st);

/* CONSOLE */
/* the console's input mode: canon (line editing) and echo, and for raw
   input VMIN and VTIME as termios (tcsetattr does the same) */
int mynos_consoleMode(int canon, int echo, int vmin, int vtime);
/* the program the caller started and waits for: Ctrl-C on the console
   ends it (0: none); -1 without a console */
int mynos_consoleForeground(int pid);
/* the same, and Ctrl-C an interrupt (isig 1) or a key (0, editors), or
   unchanged (-1) */
int mynos_consoleModeSig(int canon, int echo, int isig, int vmin, int vtime);

/* key releases in raw mode (1) or not (0), reported after the keys as
   CONSOLE_RELEASES says (mynos_console.h): displayd */
int mynos_consoleKeyReleases(int on);
/* the keys' scan codes too, in raw mode (CONSOLE_SCANCODES: ESC [ > code k) */
int mynos_consoleKeyScancodes(int on);

/* LOG */
/* write a line (printf format) to the kernel log: the serial log port, not
   the screen, once the system has started. For services' messages. */
void mynos_log(const char * fmt, ...);
/* a driver's switch (switch.c, mynos-t6ra.14): the path of its file,
   /etc/drivers/NAME, or, on a disk from before, /home/user/NAME (looked at
   second); NULL if there is none. The path is good until this thread's next
   call. word (NULL: not wanted): the file's first word, "" if it is empty */
const char * mynos_switch(const char * name, char * word, int size);

/* EVENT RECORDER (doc/decisions/tracer.md, mynos-core/kernel/trace.h) */
#define MYNOS_TRACE_START 0
#define MYNOS_TRACE_STOP  1
#define MYNOS_TRACE_READ  2   /* arg1: buffer, arg2: events -> how many */
#define MYNOS_TRACE_INFO  3   /* arg1: 9 words; arg2 10: 10 words */
#define MYNOS_TRACE_FREE  4
#define MYNOS_TRACE_MARK  5   /* arg1: a label, arg2: its length */
#define MYNOS_TRACE_COUNTERS 6 /* arg1: a buffer, arg2: its size -> the
                              counters' size (the kernel's kstat.h) */
#define MYNOS_TRACE_EVENT_SIZE 96

/* the live processes (native 33): 32 bytes each, at most max: how many */
typedef struct {
  int pid, ppid;
  unsigned int privileges;    /* MYNOS_PRIV_* */
  unsigned int threads;
  char name[16];              /* the program's base name */
} mynos_process_t;
int mynos_processes(mynos_process_t * buf, int max);
/* whether pid is a child of our own parent: for a service that init
   started, whether pid is another of init's */
int mynos_isSibling(int pid);
/* whether pid is NOT a person's: 0 if it is one of programs (names, NULL
   at the end) and a person started it: every process above it, up to
   init, is a shell, ssh's server or a program of the session that starts
   what its person types or clicks; or if it is init. Else 1, and who it
   is in who (at most size bytes), for the refusal and the log. For a
   service that takes something only from a person: an answer (approvalsd),
   the keyboard and the mouse (displayd, vncd). The names are the
   kernel's, as each one's spawner gave them */
int mynos_notPersons(int pid, const char * const * programs, char * who, unsigned int size);

/* end a process (native 34), as killed (SIGKILL): not init, not one with
   privileges the caller lacks; 0 or an error */
int mynos_kill(int pid);
/* a signal, 1 to 31, to a process (native 46): it handles it, if it has a
   handler (sigaction: signals.c), or ignores it; else what it does by
   default: SIGCHLD, SIGURG, SIGWINCH nothing, SIGSTOP and SIGTSTP (19, 20)
   stop it until SIGCONT (18), the others end it. SIGKILL and SIGSTOP are
   never handled. kill's rules; 0 or an error */
int mynos_signal(int pid, int sig);
/* namespaces (native 47; mynos-ewyy.1, doc/decisions/filesystem.md): a
   process's namespace is a number, its parent's at spawn and fork, and
   mountd keeps a mount table for each. MYNOS_NS_OF: pid's (0: ours);
   MYNOS_NS_SET: pid's set to b (mountd's: MYNOS_PRIV_NS); MYNOS_NS_GENERATION:
   a number that changes with our namespace's mount table (with b = 1,
   namespace a's: a service's cache of what its callers see) (libmynos asks
   mountd for its table again then; a change in another namespace may
   change it too, rarely); MYNOS_NS_CHANGED: namespace a's table changed
   (MYNOS_PRIV_NS). A number, 0 or an error */
#define MYNOS_NS_OF         0
#define MYNOS_NS_SET        1
#define MYNOS_NS_GENERATION 2
#define MYNOS_NS_CHANGED    3
/* a fence (doc/decisions/fence-services.md): MYNOS_NS_CONFINE: as SET, and
   the process and its children are confined for good: they connect only to
   the processes of their namespace and to those granted to it, signal only
   their own, and do not record (MYNOS_PRIV_NS). MYNOS_NS_CONFINED: whether
   a is (0: we are). MYNOS_NS_GRANT: who is confined in namespace a may
   connect to port b, and to its process's ports that have no name;
   MYNOS_NS_NAMED: port a has one (both MYNOS_PRIV_NS: the registry) */
#define MYNOS_NS_CONFINE    4
#define MYNOS_NS_CONFINED   5
#define MYNOS_NS_GRANT      6
#define MYNOS_NS_NAMED      7
int mynos_namespace(int op, int a, int b);
/* whether who called on this channel is of the system's namespace (and has
   not ended): not an agent's task, nor any other confined program. For the
   services that are under the ones with the checks: a disk's sectors
   (block/1) are every file, whatever fatfs refuses (mynos-bn4n) */
int mynos_fromSystem(int channel);
/* the number of the user the console and the screen are for: the first of
   /etc/users (userd); -1 if there is no userd (doc/decisions/users.md) */
int mynos_firstUser(void);
/* whether a process may use the microphone and the camera: the system's, and
   those of the user at the screen (displayd says who; the first where there is
   no graphical session), and, wherever its user is, one of a user in
   MYNOS_GROUP_ROOM, not in a fence: 1, 0, or -1 if displayd does not say */
int mynos_inFront(int pid);
/* the same for a service that keeps many users' at once: who is at the screen (a
   user's number, -1 nobody, -2 not known: keep what was), a process's user (-1:
   gone), the same but 0 for who may from anywhere (ask again now and then: the
   permission may be taken away), and whether that one's are to hear and see
   nothing now */
int mynos_atScreen(void);
/* forkpty for a program of the system's that holds that user's session: other users'
   programs are refused there, but those that descend from us */
int mynos_forkptyFor(int * master, int user);
int mynos_userOf(int pid);
int mynos_roomUser(int pid);
static inline int mynos_isAway(int user, int at) { return user != 0 && (user < 0 || user != at); }
/* whether who calls on this channel may change the machine's settings: the
   system's programs and the administrators', not confined */
int mynos_mayManage(int channel);
/* a process's group and session (native 50, doc/decisions/groups.md):
   numbers, its parent's at spawn and fork, kept by exec. MYNOS_GROUP_OF,
   MYNOS_SESSION_OF: pid's (0: ours); MYNOS_GROUP_SET: ours or a child's (0:
   a group of its own); MYNOS_SESSION_NEW: the caller leads one. A number, 0
   or an error. MYNOS_GROUP_SYSTEM: that of who was never put in another */
#define MYNOS_GROUP_OF     0
#define MYNOS_SESSION_OF   1
#define MYNOS_GROUP_SET    2
#define MYNOS_SESSION_NEW  3
#define MYNOS_GROUP_SYSTEM 1
int mynos_group(int op, int pid, int group);
/* whose a process is (native 52, doc/decisions/users.md): its user, a
   number, 0 the system, and the groups that user is in, all in one call.
   The parent's at spawn and fork, kept by exec. MYNOS_USER_OF: pid a's (0:
   ours); MYNOS_USER_CALLER: that of who is at the other end of channel a: a
   service's caller. MYNOS_USER_SET: process a is id's from now on, without
   privileges; MYNOS_USER_REVOKE: no process of user a is in group g any
   more; MYNOS_USER_WATCHERS: who is in group a may use the recorder and
   read the kernel's log (all three MYNOS_PRIV_USERS: userd's).
   MYNOS_USER_DROP: our own groups are id's, fewer. 0 or an error.
   What follows from it: a user's process signals only that user's, and
   connects only to that user's ports, the system's, and those another user's
   program opened: MYNOS_USER_OPEN, on port a, ours (mynos_openPort) */
#define MYNOS_USER_OF       0
#define MYNOS_USER_CALLER   1
#define MYNOS_USER_SET      2
#define MYNOS_USER_DROP     3
#define MYNOS_USER_REVOKE   4
#define MYNOS_USER_WATCHERS 5
#define MYNOS_USER_OPEN     6
#define MYNOS_GROUPS_MAX    32
#define MYNOS_IDENTITY_CONFINED 0x100   /* in a fence (an agent's task) */
struct mynos_identity {
  int pid;
  unsigned int user;
  unsigned int flags;         /* MYNOS_PRIV_*, MYNOS_IDENTITY_CONFINED */
  unsigned int ngroups, groups[MYNOS_GROUPS_MAX];
};
int mynos_user(int op, int a, struct mynos_identity * id);
int mynos_revokeGroup(int user, unsigned int group);
/* our port is for the other users' programs too (on 1), or no more (0); who
   calls is then in MYNOS_USER_CALLER. It is ours again when the port changes
   owner, or we become another user's; a program in a fence may not. 0 or an
   error */
int mynos_openPort(int port, int on);
/* whether a port is open to all users: 1 or 0 (what is not ours and not open
   is as what is not there) */
int mynos_portOpen(int port);
/* groups with a meaning for the system's services, not for the kernel */
#define MYNOS_GROUP_ADMIN  10           /* the administrators */
#define MYNOS_GROUP_SHARED 100          /* /home/shared */
#define MYNOS_GROUP_ROOM   102          /* the microphone and the camera, from afar too */
/* whether that identity is in the group (the system is in all) */
int mynos_inGroup(const struct mynos_identity * id, unsigned int group);
/* what a thread did wrong, handed to its program (native 51, doc/decisions/
   signals.md): the kernel leaves this on the thread's stack and lets it go
   on at the address set, the record's in the first argument (the i386: eax),
   the floating point registers as they were. MYNOS_FAULTS_SET: address a
   (0: a fault ends the program); MYNOS_FAULTS_STACK: the calling thread's
   records go to the stack at a, of b bytes (0: its own); MYNOS_FAULTS_RESUME:
   the thread goes on with the registers of the record at a. An error, or 0.
   libmynos's signals use it (faults.c): sigaction is what a program wants */
#define MYNOS_FAULTS_SET    0
#define MYNOS_FAULTS_STACK  1
#define MYNOS_FAULTS_RESUME 2
/* MYNOS_FAULTS_SET's b: signals sent to one of the threads (tgkill) go to
   that thread, as records whose what is MYNOS_FAULT_SIGNAL (x86-64 for
   now; elsewhere they stay the process's) */
#define MYNOS_FAULTS_THREADS 1
/* the caller's thread whose thread pointer (x86-64: FS's base) is a given
   signal b, as tgkill would (pthread_kill): 0; no such thread (it has
   ended) MYNOS_ERR_BROKEN; a kernel or process without signals by thread
   MYNOS_ERR_INVALID */
#define MYNOS_FAULTS_KILL   3
/* the caller's handler of a signal sent to it starts (libmynos has set its
   mask): another signal record may come on top from now on; until then, or
   the record's resume, one at a time (the kernel's fault_handling) */
#define MYNOS_FAULTS_ACCEPT 4
/* libmynos holds a signal sent to the caller's thread, which came while the
   thread was on its way to a receive with MYNOS_IPC_INTR: that receive ends
   at once (MYNOS_ERR_INTR) unless its message is there */
#define MYNOS_FAULTS_HELD 5
/* foreign calls (doc/decisions/foreign-calls.md): every way into the kernel
   but its own gate (x86-64: syscall; the native calls are int $0x90),
   taken from outside the caller's code between a and b, is not run but
   handed to the process as a record whose what is MYNOS_FAULT_FOREIGN_CALL,
   for it to answer and resume. a = b = 0: none (as at a program's start;
   a fork keeps them) */
#define MYNOS_FAULTS_FOREIGN 6
#define MYNOS_FAULT_NOTHING_THERE 1     /* an access: no memory at addr */
#define MYNOS_FAULT_NOT_ALLOWED   2     /* memory, but not for this */
#define MYNOS_FAULT_PROTECTION    3     /* no address: a privileged instruction... */
#define MYNOS_FAULT_INSTRUCTION   4
#define MYNOS_FAULT_ARITHMETIC    5
#define MYNOS_FAULT_TRAP          6     /* a breakpoint */
#define MYNOS_FAULT_ALIGNMENT     7
#define MYNOS_FAULT_SIGNAL        8     /* not a fault: a signal sent to the thread
                                         (number), by error's pid (tgkill) */
#define MYNOS_FAULT_FOREIGN_CALL  9     /* not a fault: a foreign call, not run
                                         (MYNOS_FAULTS_FOREIGN): number, how it
                                         came (MYNOS_FOREIGN_*), addr, the
                                         instruction's; resumed, the thread goes
                                         on after it */
#define MYNOS_FOREIGN_SYSCALL     1     /* x86-64's syscall instruction */
struct mynos_fault {
  unsigned int what, number, error, pad;  /* the processor's number and word for it */
  unsigned long addr, pad2;
#if defined(__x86_64__)
  unsigned long r15, r14, r13, r12, r11, r10, r9, r8;
  unsigned long rbp, rdi, rsi, rdx, rcx, rbx, rax;
  unsigned long vector, code;
  unsigned long rip, cs, rflags, rsp, ss;
#elif defined(__aarch64__)
  unsigned long x[31], sp, pc, pstate, esr, far, vector, pad3;
#else
  unsigned long edi, esi, ebp, esp0, ebx, edx, ecx, eax;
  unsigned long code, eip, cs, eflags, esp, ss;
#endif
};
long mynos_faultCall(int op, unsigned long a, unsigned long b);
/* a signal to a process and all it started (a shell's job: a script and the
   program it runs), it first: 0, or the error for pid itself. To -N: to
   group N's processes: 0 if one took it (the system's group: refused) */
int mynos_signalTree(int pid, int sig);
int mynos_trace(int op, void * arg1, unsigned int arg2);
/* the kernel's log (native 35): its messages since boot, the last 64 KB of
   them. buf NULL: the position now (bytes ever logged); otherwise copies
   the bytes from position `from` (the oldest kept, if older): how many */
int mynos_klog(unsigned int from, char * buf, unsigned int max);
/* the kernel console's answers (native 44): what it answered a program's
   questions (ESC [ 6n, the cursor; ESC [ c, the terminal), owed to its
   input, taken: at most max bytes; how many (consoled queues them) */
int mynos_answers(char * buf, unsigned int max);
/* the page faults resolved (native 36): pid's, or the system's since boot
   (pid 0): out[0] pages allocated on use, out[1] copy-on-write; 0 or an
   error */
int mynos_faults(int pid, unsigned int out[2]);
/* a process's statistics (native 38): out[0] its CPU ticks (10 ms), [1]
   and [2] its page faults (allocated on use, copy-on-write), [3] its pages
   in memory, [4] its threads, [5] the clock's ticks since boot; pid 0:
   the kernel, whose ticks are the idle time and whose pages are the
   RAM's; 0 or an error */
int mynos_procstat(int pid, unsigned int out[6]);
/* a process's threads (native 41): 24 bytes each, at most max: how many
   (mynos-85zk.5) */
typedef struct {
  int tid;                    /* gettid's (the first thread's: the pid) */
  unsigned int ms;            /* its processor time, in milliseconds */
  char name[16];              /* the name it gave itself, "" if none */
} mynos_thread_t;
int mynos_threads(int pid, mynos_thread_t * buf, int max);
/* name the calling thread (native 42): its first 15 bytes kept; 0 or an
   error */
int mynos_threadName(const char * name);
/* the wall clock (CLOCK_REALTIME): now is sec and nsec since 1970 UTC. The
   monotonic clock does not move. Drivers only (timed: services/time); 0 or
   an error */
int mynos_setTime(unsigned int sec, unsigned int nsec);

/* THE EXTERNAL PAGER (native 37; doc/manual/appendix-b-memory.md, B.14) */
#define MYNOS_PAGER_REGISTER 0
#define MYNOS_PAGER_REGION   1
#define MYNOS_PAGER_NEXT     2
#define MYNOS_PAGER_SUPPLY   3
#define MYNOS_PAGER_QUERY    4
#define MYNOS_PAGER_EVICT    5
#define MYNOS_PAGER_COPY     6
#define MYNOS_PAGER_SHARE    7
/* region's how: writable, executable, at a page (all free) */
#define MYNOS_PAGER_WRITE    1
#define MYNOS_PAGER_EXEC     2
#define MYNOS_PAGER_AT(page) ((unsigned long)(page) << 3)
#define MYNOS_PAGER_SEEN     8
#define MYNOS_PAGER_REVOKE   9
#define MYNOS_PAGER_REFS     10
/* a page a process waits for */
typedef struct {
  int pid;
  unsigned long addr;      /* the page's address in that process */
  unsigned int token;      /* the region's token, plus the page's index */
  int write;               /* the first access was a write */
} mynos_pager_fault_t;
/* become the pager (the io privilege): a semaphore of ours, V'd once for
   each page waited for; or an error */
int mynos_pagerRegister(void);
/* npages of pid's memory, waiting for us, tokens from token on, writable
   or not: the first page's address, or 0 (no room, or an error) */
void * mynos_pagerRegion(int pid, unsigned int npages, unsigned int token, int writable);
/* the same, how: MYNOS_PAGER_WRITE, _EXEC, _AT(page): the page's number, or
   an error (BUSY: not all free there) */
long mynos_pagerRegionAt(int pid, unsigned int npages, unsigned int token, unsigned long how);
/* the next page waited for: 1, or 0 for none */
int mynos_pagerNext(mynos_pager_fault_t * f);
/* our page at src (page-aligned) moves to pid at addr; src NULL: none,
   that process ends; 0 or an error */
int mynos_pagerSupply(int pid, void * addr, void * src);
/* a page given to pid at addr: 0 if it is not there (or not given), else
   1 | 2 if used since the last query | 4 if written since the last copy;
   its use forgotten */
int mynos_pagerQuery(int pid, void * addr);
/* that page taken back: its frame moves to our page at dst, and pid's
   entry waits for us again, with token (writable or not); 0 or an error */
int mynos_pagerEvict(int pid, void * addr, void * dst, unsigned int token, int writable);
/* that page copied into ours at dst, its writes forgotten; 0 or an error */
int mynos_pagerCopy(int pid, void * addr, void * dst);

/* pages that stay ours and that others map too (a cache of files' pages):
   ours at src[i] (page numbers) mapped in pid at page + i, for each of n
   whose entry waits for us with token + i (else another mapping is there
   by now); shared: writable by all as their region is,
   else copied at a process's first write. How many, or an error */
#define MYNOS_PAGER_SHARE_MAX 32
typedef struct {
  int pid;
  unsigned int page, token, n, shared;
  unsigned int src[MYNOS_PAGER_SHARE_MAX];
} mynos_pager_share_t;
int mynos_pagerShare(const mynos_pager_share_t * s);
/* whether pid maps at addr our page at src, used it, wrote it since we
   last asked (1, 2, 4), or 0; revoke: the same, and its entry waits for us
   again, with token; refs: how many map our page, we among them */
int mynos_pagerSeen(int pid, void * addr, void * src);
int mynos_pagerRevoke(int pid, void * addr, void * src, unsigned int token);
int mynos_pagerRefs(void * src);

/* REGIONS: the process's memory, a range of pages at a time (native 43;
   doc/manual/appendix-b-memory.md, B.5). A range reserved has its
   addresses and nothing else: no access, no memory; committed, its pages
   are usable, each a zeroed frame at its first touch, with its
   protection: read, write, execute, or none (its contents kept until
   access comes back); writable and executable at once if asked for, as
   on Linux. A file's pages opened read-only are never made writable:
   MYNOS_ERR_DENY. The i386 cannot keep a readable page from being run.
   Addresses on a page, sizes rounded up to pages. */
#define MYNOS_REGION_RESERVE  0
#define MYNOS_REGION_COMMIT   1
#define MYNOS_REGION_DECOMMIT 2
#define MYNOS_REGION_PROTECT  3
#define MYNOS_REGION_DISCARD  4
#define MYNOS_REGION_RELEASE  5
#define MYNOS_REGION_INHERIT  6
#define MYNOS_REGION_QUERY    7
#define MYNOS_REGION_FIXED    1      /* reserve: at the hint, or fail */
#define MYNOS_REGION_REPLACE  2      /* reserve: at the hint, what is there released */
/* reserve: and committed, with prot, in the same call */
#define MYNOS_REGION_COMMITTED(prot) ((prot) << 4)
#define MYNOS_REGION_ANY      1      /* release: the free pages among them let be */
#define MYNOS_PROT_NONE       0
#define MYNOS_PROT_READ       1
#define MYNOS_PROT_WRITE      2
#define MYNOS_PROT_EXEC       4
/* size bytes reserved, at hint if it is free (MYNOS_REGION_FIXED: there
   or not at all; MYNOS_REGION_REPLACE: there, what was there released in
   the same call; MYNOS_REGION_COMMITTED(prot): usable at once, as after
   mynos_regionCommit): their address, or NULL */
void * mynos_regionReserve(void * hint, unsigned long size, int flags);
/* pages reserved or committed made usable with prot; 0 or an error */
int mynos_regionCommit(void * addr, unsigned long size, int prot);
/* pages back to reserved, their memory freed; 0 or an error */
int mynos_regionDecommit(void * addr, unsigned long size);
/* committed pages given a protection (reserved ones among them: only
   none, and they stay reserved); 0 or an error */
int mynos_regionProtect(void * addr, unsigned long size, int prot);
/* committed pages' contents dropped: zeros at their next touch, memory
   freed until then; 0 or an error */
int mynos_regionDiscard(void * addr, unsigned long size);
/* pages given back (any part of a region, every page in one; with
   MYNOS_REGION_ANY the free pages among them let be); 0 or an error */
int mynos_regionRelease(void * addr, unsigned long size, int flags);
/* whether a child (fork) gets the pages; 0 or an error */
int mynos_regionInherit(void * addr, unsigned long size, int inherit);
/* whether every page is in a region: 1, 0, or an error */
int mynos_regionMapped(void * addr, unsigned long size);

/* the main thread's stack: 8 MB (the kernel's USER_STACK_NPAGES), its
   pages on first use, a guard page below it; getrlimit(RLIMIT_STACK) */
#define MYNOS_STACK_BYTES (8UL << 20)

/* the RAM disk (the boot's ".RAMDISK" module: memrofs's files), mapped
   read-only here: its address, its length in *len; NULL without one, or
   without the io privilege. memrofsd asks for it: no other process has
   it mapped (doc/decisions/program-memory.md). */
void * mynos_ramdisk(unsigned long * len);

/* PROCESSES */
/* start the ELF program in file path as a child process, with arguments
   and environment (NULL-terminated; argv may be NULL, envp NULL means our
   own environment); returns its pid or a MYNOS_ERR_* code. A bare name is
   looked for in the RAM disk's /sbin and /bin (its root on a test's RAM
   disk), then in the current directory;
   the child starts in our current directory (PWD). Wait for it with
   waitpid. */
int mynos_spawn(const char * path, char ** argv, char ** envp);
/* the same, giving the child privileges (MYNOS_PRIV_*): at most ours */
int mynos_spawnPriv(const char * path, char ** argv, char ** envp,
		    int privileges);
/* exec (native 49; doc/decisions/exec.md): the caller becomes another
   program, an ELF image's, its pid and its place in the system kept: made
   ready first (an error leaves the caller as it was; what a program had is
   closed then, not before), then become, which does not return; or none of
   it. Programs use execve */
#define MYNOS_EXEC_PREPARE 0   /* elf len argv envp */
#define MYNOS_EXEC_BECOME  1
#define MYNOS_EXEC_DROP    2
#define MYNOS_EXEC_COUNT   3   /* pid: mynos_execs */
#define MYNOS_EXEC_ARGS    4   /* pid len buf: mynos_args */
/* how many times a process has become another program (execve), its pid
   kept: for a service that remembers something of a pid's program. An error
   if there is no such process */
int mynos_execs(int pid);
/* process pid's arguments as it was started with them (spawn, exec), each
   ended by a NUL, the first 4 KB: at most len bytes in buf; their length,
   or an error (MYNOS_ERR_DENY: a confined caller, a process outside its
   namespace). pid 0: the bytes the kernel keeps for all
   (/proc/PID/cmdline, mynos-7wqy.9) */
int mynos_args(int pid, char * buf, unsigned int len);
/* a process's privileges, | MYNOS_PROC_ALIVE while it runs; an error if
   there is no such pid (pids are not reused: a slot's next process gets
   another one) */
int mynos_processInfo(int pid);
/* a device's memory (not RAM: a frame buffer), npages from physical
   address phys, mapped here (drivers only): its address, or NULL */
void * mynos_mapPhysical(unsigned long phys, int npages);
/* the same, write-combining where the processor has it (a framebuffer:
   writes gathered, not one bus write a pixel) */
void * mynos_mapFramebuffer(unsigned long phys, int npages);
/* a PC's ACPI table (native call 107; drivers only): number i in
   the XSDT's order, -1 the DSDT, copied into buf (max bytes at most): its
   whole length, or an error past the last */
long mynos_acpiTable(int i, void * buf, unsigned long max);

/* the folder for what a program found about this machine, brought back on
   the USB stick: /var/hwinfo/PROCESSOR (Celeron-N4120, Atom-N270), made
   if /var/hwinfo is there; its path in out: 0, or -1 (not asked) */
int mynos_hwinfoDir(char * out, int max);
/* a Raspberry Pi's screen (native call 104; drivers only: displayd):
   op 0, a framebuffer of w x h x 32 bits for the graphical session, its
   physical address, size and pitch (bytes) in out[0..2], the kernel's
   text console no more drawn; op 1, the screen back to the console;
   op 2, whether there is a screen; op 3, a Pi 5's screen's width, height
   and depth in out[0..2]; op 4, a Pi 5 whose firmware gave no screen:
   the driver's own (it drives HDMI itself) at physical page w, h's top 16
   bits its width, the bottom 16 its height, 32 bits a pixel: the console
   drawn there, the screen ops 0 and 3 give. 0, or an error (elsewhere:
   always) */
int mynos_piScreen(int op, int w, int h, unsigned long * out);
/* a Raspberry Pi's firmware (native call 105; drivers only): a property
   request of len bytes (up to 256: its size, a request code, the tags,
   the end tag; the mailbox's channel 8) sent, its answer in buf. 0 if
   the firmware answered, or an error (elsewhere: always) */
int mynos_piFirmware(unsigned int * buf, int len);
/* a Raspberry Pi's devices, as its firmware's device tree says (native
   call 106): MYNOS_PI_PCIE, MYNOS_PI_GENET, MYNOS_PI_WIFI (the Wi-Fi: a
   Pi 4's on the Arasan SDHCI, which QEMU's raspi4b gives the SD card
   instead; a Pi 5's on the BCM2712's SDIO2), MYNOS_PI_USB_BOOT (the
   firmware started it from a USB drive), MYNOS_PI_RP1 (a Pi 5's
   southbridge, left up by its firmware: its USB controllers at
   0x1C00200000 and 0x1C00300000, its Ethernet at 0x1C00100000),
   MYNOS_PI_BCM2712D0 (a Pi 500's or a later Pi 5's BCM2712, its pin
   multiplexer laid out otherwise than the C0's), MYNOS_PI_TRYBOOT (this
   boot the firmware's tryboot: tryboot.txt, once); 0 elsewhere */
#define MYNOS_PI_PCIE  1
#define MYNOS_PI_GENET 2
#define MYNOS_PI_WIFI  4
#define MYNOS_PI_USB_BOOT 8
#define MYNOS_PI_RP1   16
#define MYNOS_PI_BCM2712D0 32
#define MYNOS_PI_TRYBOOT 64
int mynos_piDevices(void);
/* the DMA area: MYNOS_DMA_AREA_SIZE bytes of RAM below 16 MB, on a 64 KB
   boundary, chosen by the kernel at boot, for ISA DMA (a sound card's),
   mapped here: its address, its physical address in *phys (the DMA
   controller's); NULL without one. Drivers only. */
#define MYNOS_DMA_AREA_SIZE 65536
void * mynos_dmaArea(unsigned long * phys);
/* npages (1 to 4096: 16 MB) of RAM in one physical piece, zeroed, mapped here,
   for a device that reads and writes memory by itself (virtio): its
   address, its physical address in *phys; NULL if there is no such
   piece. Drivers only. Freed when the process ends, or by munmap (once
   the device is done with it). */
void * mynos_dmaAlloc(int npages, unsigned long * phys);
/* in npages: the pages mapped uncached, for a device that does not see the
   processor's caches and writes the same structures as the driver (a
   Pi's VideoCore: VCHIQ's slots); without it, the driver keeps the caches
   right by hand (dc cvac, dc civac). AArch64's only: elsewhere ignored
   (x86's DMA is coherent) */
#define MYNOS_DMA_UNCACHED 0x10000
/* in npages: not in one piece, but any free pages, up to 16384 (64 MB):
   phys is an array, each page's physical address in it. For a device with
   page tables of its own (a GPU): memory long in use has free pages when
   it has no large free piece. All of them, or NULL */
#define MYNOS_DMA_SCATTERED 0x20000
/* the same, from an ELF image in memory */
int mynos_spawnImage(void * elf, unsigned int len, char ** argv, char ** envp);

#endif
