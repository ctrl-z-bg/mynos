/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

/*
 * Signals (doc/decisions/signals.md, phase 1): those that come from outside
 * the program. The kernel keeps, for each process, which it handles and
 * which wait (native 48); all the rest is here.
 *
 * While the main thread waits in poll, select, epoll, nanosleep, pause or a
 * read of the console that Ctrl-C ends, it runs the handler itself, and the
 * wait returns EINTR: the handler may longjmp out, as a shell's does at its
 * prompt. At any other time a handler runs in a thread of its own, the
 * signal thread, made with the first handler, while the program's go on:
 * not in the middle of one of them, as POSIX has it. So a handler may call
 * what it likes, and shares data with the program as threads do; there it
 * must not longjmp out. raise, and kill of oneself, run it in the caller.
 * Other calls go on.
 *
 * Signals blocked (sigprocmask) are held: the main thread's mask is the
 * process's, the others keep theirs for themselves only. While a handler
 * runs, its sa_mask and its signal are held too: in the main thread by its
 * mask, in another by a count of its own (the main thread's mask is the
 * program's, which goes on meanwhile). sigwait and signalfd take what is
 * held.
 *
 * What the processor finds (SIGSEGV, SIGFPE, SIGILL, SIGBUS, SIGTRAP) is
 * handled by the thread that did it, there and then: faults.c. Process groups there are not:
 * kill(-pid) is for pid and all it started.
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/signalfd.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <sys/time.h>
#include <mynos.h>
#include "fdhooks.h"
#include "syscall.h"
#include "inside.h"
#include "own_alloc.h"

#define NSIG_ 32
#define BIT(s) (1u << (s))
#define SYNC (BIT(SIGSEGV) | BIT(SIGFPE) | BIT(SIGILL) | BIT(SIGBUS) | BIT(SIGTRAP))
#define NEVER (BIT(SIGKILL) | BIT(SIGSTOP))

static struct sigaction acts[NSIG_];
static uint32_t handlers, ignored;      /* which have a handler, SIG_IGN */
static uint32_t blocked, held;          /* the process's mask; come meanwhile */
static int during[NSIG_];               /* handlers in other threads that block each */
static uint32_t during_mask;            /* those with one or more */
static int from[NSIG_], code[NSIG_];    /* the held ones' */
static union sigval value[NSIG_];
static __thread uint32_t own_mask;      /* a thread's, but the main one's */
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;   /* held, or a handler run */
static uint32_t told_handled, told_ignored;
static int started, sem = -1;
static unsigned int children;             /* the SIGCHLD that came (waitpid) */
static unsigned int cutting;              /* the handlers run without SA_RESTART: they end a wait */

static uint32_t of_set(const sigset_t * s)
{
  uint32_t m = 0;
  int i;
  for (i = 1; i < NSIG_; i++) if (sigismember(s, i) == 1) m |= BIT(i);
  return m & ~NEVER;
}

static void to_set(uint32_t m, sigset_t * s)
{
  int i;
  sigemptyset(s);
  for (i = 1; i < NSIG_; i++) if (m & BIT(i)) sigaddset(s, i);
}

/* the kernel told which are ours: those with a handler, and those blocked
   (they must wait, not end us) (the lock held) */
/* what holds a signal now: the main thread's mask, and what the handlers
   that run in other threads block (the lock held) */
static uint32_t holding(void) { return blocked | during_mask; }

static void tell(void)
{
  uint32_t h = (handlers | holding()) & ~SYNC, i = ignored & ~holding() & ~SYNC;
  /* (a child's end too, handler or not: waitpid waits for it, below) */
  if (started && !(i & BIT(SIGCHLD))) h |= BIT(SIGCHLD);
  if (h == told_handled && i == told_ignored) return;
  if (sem < 0 && h) sem = (int)__mynos_syscall(48, 0, 0, 0, 0, 0);
  told_handled = h;
  told_ignored = i;
  __mynos_syscall(48, 1, (long)h, (long)i, 0, 0);
}

/* a signal's handler, or its default, in the calling thread */
static void release(void);

/* Who runs held signals in a loop (release, __mynos_thread_signals_run) is
   not entered again from the handlers it runs: their own calls end in it
   (a handler's last unlock, its mask put back), and run inside its frame
   the next held one, whose calls do the same; under a steady flood that
   never unwinds, and the stack runs out (mynos-m3mx.9's third round,
   mynos-ao2r). The inner one leaves it to the loop further up. Not a flag,
   which a handler that jumps out would leave set (Cesare's 218c824f): the
   loop's frame. One above the caller, on the same stack, is alive; one at
   or below it is gone (a longjmp past it); siglongjmp's landing forgets
   one below it (__sigsetjmp_tail). Another stack's (a handler on the
   alternate one) is kept for when the inner one is done */
#define LOOP_STACK (8UL << 20)
static int loop_alive(char * loop, char * here)          /* further up this stack */
{
  return loop && (uintptr_t)loop > (uintptr_t)here && (uintptr_t)loop - (uintptr_t)here < LOOP_STACK;
}
static char * loop_kept(char * loop, char * here)         /* the one to put back after */
{
  return loop && (uintptr_t)loop <= (uintptr_t)here && (uintptr_t)here - (uintptr_t)loop < LOOP_STACK ? NULL : loop;
}
static __thread char * releasing;         /* release's loop, if one runs in this thread */
static __thread int release_again;        /* one came while it ran: another round */
static __thread char * running_at;        /* __mynos_thread_signals_run's */

/* the main thread's mask set (a handler that runs in it): what it was */
static uint32_t process_mask(uint32_t to)
{
  uint32_t was;
  pthread_mutex_lock(&lock);
  was = blocked;
  blocked = to;
  if (blocked != was) tell();
  pthread_mutex_unlock(&lock);
  return was;
}

/* a handler in another thread (the signal thread's, a timer's) blocks m
   while it runs, add 1, or no more, add -1: counted, the main thread's mask
   left alone (it goes on meanwhile, and may change or read it; two such
   handlers end in any order); whether one is held no more */
static int during_change(uint32_t m, int add)       /* (the lock held) */
{
  uint32_t was = during_mask;
  int sig;
  for (sig = 1; sig < NSIG_; sig++)
    if (m & BIT(sig)) {
      during[sig] += add;
      if (during[sig] > 0) during_mask |= BIT(sig); else { during[sig] = 0; during_mask &= ~BIT(sig); }
    }
  if (during_mask != was) tell();
  return (was & ~during_mask) != 0;
}

static int during_add(uint32_t m, int add)
{
  int freed;
  pthread_mutex_lock(&lock);
  freed = during_change(m, add);
  pthread_mutex_unlock(&lock);
  return freed;
}

/* given: the context a handler with SA_SIGINFO sees (a signal sent to this
   thread: its registers, faults.c); NULL: none (zeros) */
static void act_in(int sig, int pid, int how, union sigval v, ucontext_t * given, int to_thread)
{
  struct sigaction a;
  uint32_t more, was;
  int e = errno, main, restart;
  pthread_mutex_lock(&lock);
  a = acts[sig];
  if ((handlers & BIT(sig)) && (a.sa_flags & SA_RESETHAND)) {
    memset(&acts[sig], 0, sizeof acts[sig]);
    handlers &= ~BIT(sig);
    tell();
  }
  pthread_mutex_unlock(&lock);
  if (a.sa_handler == SIG_IGN) return;
  if (a.sa_handler == SIG_DFL) {
    /* the kernel's: not ours for a moment, if it was only blocked */
    if (sig == SIGCHLD || sig == SIGWINCH || sig == SIGURG || sig == SIGCONT) return;
    __mynos_syscall(48, 1, (long)(told_handled & ~BIT(sig)), (long)told_ignored, 0, 0);
    mynos_signal(getpid(), sig);
    __mynos_syscall(48, 1, (long)told_handled, (long)told_ignored, 0, 0);   /* (SIGTSTP: back after SIGCONT) */
    return;
  }
  /* while the handler runs, its sa_mask and the signal itself blocked
     (not with SA_NODEFER or SA_RESETHAND), as POSIX has it; on its return
     the mask of before, and what came meanwhile. In the main thread, its
     mask (the process's: saved and put back, as a handler's return does;
     it nests, and siglongjmp puts it back); in another, counted, and that
     thread's own mask says so (sigprocmask in the handler) */
  more = of_set(&a.sa_mask);
  if (!(a.sa_flags & (SA_NODEFER | SA_RESETHAND))) more |= BIT(sig) & ~NEVER;
  main = gettid() == getpid();
  if (main) {
    pthread_mutex_lock(&lock);
    was = blocked;
    pthread_mutex_unlock(&lock);
    if (more & ~was) process_mask(was | more);
  } else {
    was = own_mask;
    own_mask |= more;
    /* (a signal sent to the process: the others' count too; one sent to this
       thread is this thread's, and its handler may jump out) */
    if (more && !to_thread) during_add(more, 1);
  }
  /* (sent to this thread: its mask set, another record may come on top: the
     kernel hands one at a time until then, mynos-m3mx.9) */
  if (to_thread) mynos_faultCall(MYNOS_FAULTS_ACCEPT, 0, 0);
  /* (a call it cut short starts again only with SA_RESTART: inside.h; the
     handler's own calls set it, so what it was is kept) */
  restart = __mynos_restart;
  if (a.sa_flags & SA_SIGINFO) {
    siginfo_t si;
    ucontext_t uc;
    memset(&si, 0, sizeof si);
    memset(&uc, 0, sizeof uc);
    si.si_signo = sig;
    si.si_code = how;
    si.si_pid = pid;
    if (pid == getpid()) si.si_uid = getuid();
    si.si_value = v;
    /* none: zeros, but the segments as they are (Wine reads ss, faults.c) */
#if defined(__x86_64__)
    {
      unsigned short cs, ss;
      __asm__ ("movw %%cs, %0\n movw %%ss, %1" : "=r"(cs), "=r"(ss));
      uc.uc_mcontext.gregs[REG_CSGSFS] = (greg_t)(cs | (unsigned long)ss << 48);
    }
#elif defined(__i386__)
    {
      unsigned short cs, ss;
      __asm__ ("movw %%cs, %0\n movw %%ss, %1" : "=r"(cs), "=r"(ss));
      uc.uc_mcontext.gregs[REG_CS] = cs; uc.uc_mcontext.gregs[REG_SS] = ss;
    }
#endif
    a.sa_sigaction(sig, &si, given ? given : &uc);
  } else a.sa_handler(sig);
  __mynos_restart = restart && (a.sa_flags & SA_RESTART);
  /* one sent to this thread: from here to its record's end (faults.c's
     resume, or __mynos_thread_signals_run's next round) the thread counts as
     inside libmynos, so that the next ones are held, not handed on top of
     this record the moment its mask is back: under a flood those piled up
     until the stack ran out (Linux's sigreturn puts the mask back as it
     takes the frame away). Raised once the handler is done: one that jumps
     out leaves nothing raised */
  if (to_thread) __mynos_inside_begin();
  if (main) { if (process_mask(was) & ~was) release(); }
  else {
    own_mask = was;
    if (more && !to_thread && during_add(more, -1)) release();
  }
  pthread_mutex_lock(&lock);
  if (!(a.sa_flags & SA_RESTART)) __atomic_fetch_add(&cutting, 1, __ATOMIC_RELEASE);
  /* (one sent to this thread ran on it: its own waits end, not the
     others' threads', as on Linux: mynos-m3mx.11) */
  if (to_thread) __mynos_own_runs++;
  else __atomic_fetch_add(&__mynos_signals_run, 1, __ATOMIC_RELEASE);
  pthread_cond_broadcast(&changed);
  pthread_mutex_unlock(&lock);
  if (__mynos_event_ops) __mynos_events_moved();        /* (poll's wait) */
  errno = e;
}

static void act(int sig, int pid, int how, union sigval v) { act_in(sig, pid, how, v, NULL, 0); }

/* ---- signals sent to a thread (tgkill, pthread_kill: doc/decisions/
   signals.md, "A signal to a given thread", mynos-m3mx.9) ----

   The kernel hands one to the thread as a fault record (faults.c). Run
   there and then, unless the thread blocks it, or is inside libmynos
   (inside.h: it holds one of its locks); then held for the thread, and run
   when it unblocks it or leaves libmynos. */

volatile int __mynos_thread_signals;
__thread volatile int __mynos_inside;
__thread volatile unsigned int __mynos_thread_held;
__thread volatile int __mynos_intr_next, __mynos_intr_window;   /* inside.h */
__thread volatile int __mynos_restart = 1;
static __thread int thread_from[NSIG_];

static uint32_t thread_mask(void) { return gettid() == getpid() ? blocked : own_mask; }

/* those sigtimedwait waits for in this thread: held for it, as blocked */
static __thread uint32_t thread_waits;

/* inside.h's __mynos_thread_due */
int __mynos_thread_due_slow(void)
{
  return (__mynos_thread_held & ~(thread_mask() | thread_waits)) != 0;
}

/* faults.c, a record of a signal sent to this thread: 1, run it now
   (__mynos_thread_act); 0, held */
int __mynos_thread_now(int sig, int from)
{
  if (sig < 1 || sig >= NSIG_) return 0;
  if (__mynos_inside > 0 || ((thread_mask() | thread_waits) & BIT(sig))) {
    thread_from[sig] = from;
    __atomic_fetch_or(&__mynos_thread_held, BIT(sig), __ATOMIC_RELAXED);
    __mynos_held_new = 1;
    if (__mynos_waits_on) __atomic_fetch_add(__mynos_waits_on, 1, __ATOMIC_SEQ_CST);
    /* on its way to a wait a signal may end (a pipe's read, inside.h): that
       wait must not begin over it, so the kernel is told */
    if (__mynos_intr_window && !((thread_mask() | thread_waits) & BIT(sig)))
      mynos_faultCall(MYNOS_FAULTS_HELD, 0, 0);
    return 0;
  }
  return 1;
}

/* a record's handler done (act_in raised the count): lowered, the held ones
   not run here (faults.c runs them before it resumes; the loop, next round) */
void __mynos_thread_done(void)
{
  __atomic_signal_fence(__ATOMIC_SEQ_CST);
  if (__mynos_thread_signals && __mynos_inside > 0) __mynos_inside--;
}

/* faults.c, a record's handler done: the count lowered, and what is held for
   this thread and not blocked run here, before the record's resume */
void __mynos_thread_record_done(void)
{
  __mynos_thread_done();
  if (__mynos_inside == 0 && __mynos_thread_held) __mynos_thread_signals_run();
}

void __mynos_thread_act(int sig, int from, void * uc)
{
  union sigval v = { 0 };
  act_in(sig, from, SI_TKILL, v, (ucontext_t *)uc, 1);
}

/* the registers here, roughly, for a handler run after the thread left
   libmynos: where it is, not where the signal found it (on Linux too, a
   thread in a call is seen "in the call"). Its stack pointer is set where
   the handler is called (run_held): below it nothing of the thread's is
   live, as below a Linux handler's interrupted stack pointer once it runs
   on its alternate stack (Wine's SIGUSR1 handler keeps a CONTEXT there:
   with the frame address of here, it wrote over libmynos's own frames,
   mynos-m3mx.21) */
static __attribute__((noinline)) void here(ucontext_t * uc)
{
  memset(uc, 0, sizeof *uc);
#if defined(__x86_64__)
  {
    unsigned short cs, ss;
    __asm__ ("movw %%cs, %0\n movw %%ss, %1" : "=r"(cs), "=r"(ss));
    uc->uc_mcontext.gregs[REG_CSGSFS] = (greg_t)(cs | (unsigned long)ss << 48);
  }
  uc->uc_mcontext.gregs[REG_RBP] = (greg_t)__builtin_frame_address(0);
  uc->uc_mcontext.gregs[REG_RIP] = (greg_t)__builtin_return_address(0);
#elif defined(__aarch64__)
  uc->uc_mcontext.regs[29] = (unsigned long)__builtin_frame_address(0);
  uc->uc_mcontext.pc = (unsigned long)__builtin_return_address(0);
#elif defined(__i386__)
  uc->uc_mcontext.gregs[REG_EBP] = (greg_t)__builtin_frame_address(0);
  uc->uc_mcontext.gregs[REG_EIP] = (greg_t)__builtin_return_address(0);
#endif
  to_set(thread_mask(), &uc->uc_sigmask);
}

void * __mynos_other_top(stack_t * u);                 /* faults.c */

struct held_run { int sig, from; ucontext_t * uc; };
static void held_act(struct held_run * h) { __mynos_thread_act(h->sig, h->from, h->uc); }

#if defined(__x86_64__) || defined(__aarch64__) || defined(__i386__)
/* f(arg) on the stack whose top is top (NULL: this one), the stack pointer
   at the call written at *sp first: f's handler may use what is below it */
void __mynos_on_stack(void (*f)(struct held_run *), struct held_run * arg, void * top, void * sp)
  __attribute__((visibility("hidden")));
#endif
#if defined(__x86_64__)
__asm__ (".pushsection .text\n.hidden __mynos_on_stack\n.globl __mynos_on_stack\n"
         "__mynos_on_stack:\n"
         "  movq %rsp, (%rcx)\n"          /* (its return address there, the caller's above) */
         "  pushq %rbp\n"
         "  movq %rsp, %rbp\n"
         "  testq %rdx, %rdx\n"
         "  jz 1f\n"
         "  movq %rdx, %rsp\n"
         "1:\n"
         "  andq $-16, %rsp\n"
         "  movq %rdi, %rax\n"
         "  movq %rsi, %rdi\n"
         "  callq *%rax\n"
         "  movq %rbp, %rsp\n"
         "  popq %rbp\n"
         "  retq\n.popsection");
#elif defined(__aarch64__)
/* (the same: x0 f, x1 arg, x2 top, x3 sp; mynos-m3mx.12) */
__asm__ (".pushsection .text\n.hidden __mynos_on_stack\n.globl __mynos_on_stack\n"
         ".type __mynos_on_stack, %function\n"
         "__mynos_on_stack:\n"
         "  mov x9, sp\n"
         "  str x9, [x3]\n"
         "  stp x29, x30, [sp, #-16]!\n"
         "  mov x29, sp\n"
         "  cbz x2, 1f\n"
         "  mov x9, x2\n"
         "  b 2f\n"
         "1:\n"
         "  mov x9, sp\n"
         "2:\n"
         "  and x9, x9, #-16\n"
         "  mov sp, x9\n"
         "  mov x9, x0\n"
         "  mov x0, x1\n"
         "  blr x9\n"
         "  mov sp, x29\n"
         "  ldp x29, x30, [sp], #16\n"
         "  ret\n.popsection");
#elif defined(__i386__)
/* (the same, its arguments on the stack: f, arg, top, sp; mynos-m3mx.12) */
__asm__ (".pushsection .text\n.hidden __mynos_on_stack\n.globl __mynos_on_stack\n"
         "__mynos_on_stack:\n"
         "  movl 16(%esp), %ecx\n"
         "  movl %esp, (%ecx)\n"
         "  pushl %ebp\n"
         "  movl %esp, %ebp\n"
         "  movl 16(%ebp), %eax\n"
         "  testl %eax, %eax\n"
         "  jz 1f\n"
         "  movl %eax, %esp\n"
         "1:\n"
         "  andl $-16, %esp\n"
         "  subl $12, %esp\n"
         "  pushl 12(%ebp)\n"
         "  call *8(%ebp)\n"
         "  movl %ebp, %esp\n"
         "  popl %ebp\n"
         "  ret\n.popsection");
#endif

/* one held signal's handler: on the thread's alternate stack if it has one,
   as a record's handler (faults.c: SA_ONSTACK or not) */
static void run_held(int sig, int from)
{
  ucontext_t uc;
  struct held_run h;
  void * top;
  here(&uc);
  top = __mynos_other_top(&uc.uc_stack);
  h.sig = sig; h.from = from; h.uc = &uc;
#if defined(__x86_64__)
  __mynos_on_stack(held_act, &h, top, &uc.uc_mcontext.gregs[REG_RSP]);
#elif defined(__aarch64__)
  __mynos_on_stack(held_act, &h, top, &uc.uc_mcontext.sp);
#elif defined(__i386__)
  __mynos_on_stack(held_act, &h, top, &uc.uc_mcontext.gregs[REG_ESP]);
#else
  (void)top;
  held_act(&h);
#endif
}

/* inside.h, the thread's last lock of libmynos let go; pthread_sigmask: the
   held ones it does not block, run */
void __mynos_thread_signals_run(void)
{
  char frame, * was = running_at;
  /* (the loop's frame, not a mark that it runs: a handler may jump out; see
     loop_alive. A held one run within another's handler is one that this
     does not block) */
  if (loop_alive(was, &frame)) return;   /* (the loop up there takes it next) */
  running_at = &frame;
  while (__mynos_inside == 0) {
    uint32_t m = __mynos_thread_held & ~thread_mask();
    int sig;
    if (!m) break;
    for (sig = 1; !(m & BIT(sig)); sig++) ;
    __atomic_fetch_and(&__mynos_thread_held, ~BIT(sig), __ATOMIC_RELAXED);
    run_held(sig, thread_from[sig]);
    __mynos_thread_done();              /* (act_in's raise: the next round here) */
  }
  running_at = loop_kept(was, &frame);
}

/* the thread pointer of t (musl's pthread_t: on x86-64 it is that thread's
   FS base itself; as far from it as ours is from pthread_self, elsewhere) */
static uintptr_t thread_pointer(pthread_t t)
{
  uintptr_t mine;
#if defined(__x86_64__)
  __asm__ ("movq %%fs:0, %0" : "=r"(mine));
#elif defined(__aarch64__)
  __asm__ ("mrs %0, tpidr_el0" : "=r"(mine));
#elif defined(__i386__)
  __asm__ ("movl %%gs:0, %0" : "=r"(mine));       /* (its TLS segment's base, mynos-m3mx.12) */
#else
  return 0;
#endif
  return (uintptr_t)t + (mine - (uintptr_t)pthread_self());
}

/* ---- the main thread's wait ----
   it says that it waits; a handler is offered to it, and is the offering
   thread's again if it does not come for it in time (its call does not
   look: a read of the console that this signal does not end) */

#define OFFER_MS 100                    /* poll looks every 50 at most */
#define INT_MS 1000                     /* the console's: SIGINT ends the read */
#define BUSY_MS 1000                    /* a handler at work there, or gone (longjmp) */

static int waiting, busy;               /* 1, 2 the console's read; a handler runs there */
static struct { int sig, pid, how; union sigval v; } offer;
static pthread_mutex_t offering = PTHREAD_MUTEX_INITIALIZER;   /* one at a time */

static struct timespec in_ms(int ms)
{
  struct timespec t;
  clock_gettime(CLOCK_REALTIME, &t);
  t.tv_nsec += ms * 1000000LL % 1000000000;
  t.tv_sec += ms / 1000 + t.tv_nsec / 1000000000;
  t.tv_nsec %= 1000000000;
  return t;
}

/* whether the main thread took it */
static int offered(int sig, int pid, int how, union sigval v)
{
  struct timespec end;
  int late = 0, taken = 0;
  pthread_mutex_lock(&offering);
  pthread_mutex_lock(&lock);
  end = in_ms(BUSY_MS);
  while (busy && !late) late = pthread_cond_timedwait(&changed, &lock, &end) != 0;
  if (waiting && (handlers & BIT(sig))) {
    offer.sig = sig; offer.pid = pid; offer.how = how; offer.v = v;
    pthread_cond_broadcast(&changed);
    end = in_ms(waiting == 2 && sig == SIGINT ? INT_MS : OFFER_MS);
    pthread_mutex_unlock(&lock);
    if (__mynos_event_ops) __mynos_events_moved();      /* (poll's wait) */
    pthread_mutex_lock(&lock);
    for (late = 0; offer.sig && waiting && !late; )
      late = pthread_cond_timedwait(&changed, &lock, &end) != 0;
    taken = !offer.sig;
    offer.sig = 0;
  }
  pthread_mutex_unlock(&lock);
  pthread_mutex_unlock(&offering);
  return taken;
}

/* the one offered, run here */
void __mynos_wait_look(void)
{
  int sig, pid, how;
  union sigval v;
  if (!__atomic_load_n(&offer.sig, __ATOMIC_ACQUIRE) || gettid() != getpid()) return;
  pthread_mutex_lock(&lock);
  if ((sig = waiting ? offer.sig : 0) != 0) {
    pid = offer.pid; how = offer.how; v = offer.v;
    offer.sig = waiting = 0;
    busy = 1;
    pthread_cond_broadcast(&changed);
  }
  pthread_mutex_unlock(&lock);
  if (!sig) return;
  act(sig, pid, how, v);                /* (it may not return) */
  pthread_mutex_lock(&lock);
  busy = 0;
  pthread_cond_broadcast(&changed);
  pthread_mutex_unlock(&lock);
}

/* the wait begins (how: 1, 2 the console's read); ends */
void __mynos_wait_begin(int how)
{
  if (!__mynos_signals_on || gettid() != getpid()) return;
  pthread_mutex_lock(&lock);
  waiting = how;
  if (busy) { busy = 0; pthread_cond_broadcast(&changed); }     /* (it jumped out) */
  pthread_mutex_unlock(&lock);
}

void __mynos_wait_end(void)
{
  int e = errno;
  if (!__mynos_signals_on || gettid() != getpid()) return;
  __mynos_wait_look();
  pthread_mutex_lock(&lock);
  waiting = 0;
  pthread_cond_broadcast(&changed);     /* (one offered since: not taken) */
  pthread_mutex_unlock(&lock);
  errno = e;
}

/* one that has come: held if it is blocked, else done with; hand: by a
   thread of ours, which offers it to the main one */
static void arrive(int sig, int pid, int how, union sigval v, int hand)
{
  int keep;
  pthread_mutex_lock(&lock);
  if (sig == SIGCHLD) { children++; pthread_cond_broadcast(&changed); }
  if ((keep = (holding() & BIT(sig)) != 0)) {
    held |= BIT(sig);
    from[sig] = pid;
    code[sig] = how;
    value[sig] = v;
    pthread_cond_broadcast(&changed);
  }
  pthread_mutex_unlock(&lock);
  if (!keep && sig == SIGCHLD && !(handlers & BIT(sig))) return;      /* (counted, no more) */
  if (!keep) { if (!hand || !offered(sig, pid, how, v)) act(sig, pid, how, v); }
  else if (__mynos_event_ops) __mynos_events_moved();   /* (a signalfd's) */
}

/* those that wait in the kernel, taken */
static void take_all(int hand)
{
  union sigval none = { 0 };
  int sig, pid = 0;
  while ((sig = (int)__mynos_syscall(48, 2, (long)&pid, 0, 0, 0)) > 0) arrive(sig, pid, SI_USER, none, hand);
}

static void * signal_thread(void * arg)
{
  for (;;) { mynos_P(sem); take_all(1); }
  return arg;
}

static void forked(void);

/* the signal thread, there from the first handler (or wait) on */
static void start(void)
{
  static int fork_told;
  pthread_attr_t a;
  pthread_t t;
  int go;
  pthread_mutex_lock(&lock);
  if (sem < 0) sem = (int)__mynos_syscall(48, 0, 0, 0, 0, 0);
  go = !started && sem >= 0;
  if (go) { started = 1; tell(); }
  __mynos_signals_on = 1;
  if (!fork_told) { fork_told = 1; pthread_atfork(NULL, NULL, forked); }
  pthread_mutex_unlock(&lock);
  if (!go) return;
  pthread_attr_init(&a);
  pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
  pthread_attr_setstacksize(&a, 256 * 1024);
  if (pthread_create(&t, &a, signal_thread, NULL) != 0) started = 0;
  pthread_attr_destroy(&a);
}

/* a fork's child: the handlers are its too, the thread is not, nor what
   was held */
static void forked(void)
{
  static const pthread_mutex_t fresh = PTHREAD_MUTEX_INITIALIZER;
  static const pthread_cond_t none = PTHREAD_COND_INITIALIZER;
  int again = started;
  lock = fresh;
  changed = none;
  offering = fresh;
  offer.sig = waiting = busy = 0;
  held = told_handled = told_ignored = 0;
  memset(during, 0, sizeof during);     /* (their threads are not the child's) */
  during_mask = 0;
  sem = -1;
  started = 0;
  tell();
  if (again && handlers) start();
}

/* ---- dispositions ---- */

/* a program that execve started: what its process ignored it ignores (the
   kernel's word: 0 for one spawned) */
__attribute__((constructor)) static void inherited(void)
{
  long m = __mynos_syscall(48, 3, 0, 0, 0, 0);
  int sig;
  if (m <= 0) return;                   /* (a kernel from before: an error) */
  for (sig = 1; sig < NSIG_; sig++) if (m & BIT(sig)) acts[sig].sa_handler = SIG_IGN;
  ignored = told_ignored = (uint32_t)m;
}

int sigaction(int sig, const struct sigaction * restrict a, struct sigaction * restrict old)
{
  if (sig < 1 || sig >= _NSIG || (sig >= 32 && sig <= 34)) { errno = EINVAL; return -1; }
  if (sig >= NSIG_) {                     /* real-time ones: none is ever sent */
    if (old) memset(old, 0, sizeof *old);
    return 0;
  }
  if (a && (BIT(sig) & NEVER)) { errno = EINVAL; return -1; }
  if (a && a->sa_handler != SIG_DFL && a->sa_handler != SIG_IGN && !(BIT(sig) & SYNC)) start();
  pthread_mutex_lock(&lock);
  if (old) *old = acts[sig];
  if (a) {
    acts[sig] = *a;
    handlers &= ~BIT(sig);
    ignored &= ~BIT(sig);
    if (a->sa_handler == SIG_IGN) { ignored |= BIT(sig); held &= ~BIT(sig); }
    else if (a->sa_handler != SIG_DFL) handlers |= BIT(sig);
    tell();
    __mynos_faults_handled((handlers & SYNC) != 0, (handlers & ~SYNC) != 0);
  }
  pthread_mutex_unlock(&lock);
  return 0;
}

void (*signal(int sig, void (*f)(int)))(int)
{
  struct sigaction a, old;
  memset(&a, 0, sizeof a);
  a.sa_handler = f;
  a.sa_flags = SA_RESTART;
  return sigaction(sig, &a, &old) < 0 ? SIG_ERR : old.sa_handler;
}

/* musl's other names of signal, in the same object as its signal: a
   program that names one (GNU make's bsd_signal) took musl's object, and
   its signal with it, twice defined (mynos-7wqy.4) */
void (*bsd_signal(int sig, void (*f)(int)))(int) { return signal(sig, f); }
void (*__sysv_signal(int sig, void (*f)(int)))(int) { return signal(sig, f); }

/* ---- masks ---- */

/* what was held and is blocked no more, done with */
static void release(void)
{
  char frame, * was = releasing;
  int sig;
  if (loop_alive(was, &frame)) { release_again = 1; return; }   /* (the loop up there: another round) */
  releasing = &frame;
  do {
    release_again = 0;
    take_all(0);
    for (sig = 1; sig < NSIG_; sig++) {
      int pid, how, go;
      union sigval v;
      pthread_mutex_lock(&lock);
      if ((go = (held & ~holding() & BIT(sig)) != 0)) held &= ~BIT(sig);
      pid = from[sig]; how = code[sig]; v = value[sig];
      pthread_mutex_unlock(&lock);
      if (go) act(sig, pid, how, v);
    }
  } while (release_again);
  releasing = loop_kept(was, &frame);
}

int pthread_sigmask(int how, const sigset_t * restrict set, sigset_t * restrict old)
{
  int main = gettid() == getpid();
  uint32_t * mask = main ? &blocked : &own_mask, m = set ? of_set(set) : 0, was;
  if (set && how != SIG_BLOCK && how != SIG_UNBLOCK && how != SIG_SETMASK) return EINVAL;
  pthread_mutex_lock(&lock);
  was = *mask;
  if (set) *mask = how == SIG_BLOCK ? was | m : how == SIG_UNBLOCK ? was & ~m : m;
  if (main && *mask != was) tell();
  m = *mask;
  pthread_mutex_unlock(&lock);
  if (old) to_set(was, old);
  if (main && (was & ~m)) release();
  return 0;
}

/* sigsetjmp's second half (musl's makes Linux's call): the mask kept, ret 0,
   or put back, after siglongjmp */
__attribute__((visibility("hidden"))) int __sigsetjmp_tail(sigjmp_buf jb, int ret)
{
  sigset_t * p = (void *)jb->__ss;
  if (ret) {                            /* (landed: the loops below here are gone) */
    char * at = __builtin_frame_address(0);
    if (releasing && !loop_alive(releasing, at)) releasing = loop_kept(releasing, at);
    if (running_at && !loop_alive(running_at, at)) running_at = loop_kept(running_at, at);
  }
  pthread_sigmask(SIG_SETMASK, ret ? p : NULL, ret ? NULL : p);
  return ret;
}

/* for faults.c, in the thread that faulted: the handler of sig in *a, the
   thread's mask in *mask, what the handler is to have blocked blocked, 1;
   or 0: none, ignored, or blocked in this thread, which ends the program */
int __mynos_fault_action(int sig, struct sigaction * a, sigset_t * mask)
{
  sigset_t more;
  int ok;
  pthread_sigmask(SIG_SETMASK, NULL, mask);
  pthread_mutex_lock(&lock);
  *a = acts[sig];
  ok = (handlers & BIT(sig)) && !(of_set(mask) & BIT(sig));
  if (ok && (a->sa_flags & SA_RESETHAND)) {
    memset(&acts[sig], 0, sizeof acts[sig]);
    handlers &= ~BIT(sig);
  }
  pthread_mutex_unlock(&lock);
  if (!ok) return 0;
  more = a->sa_mask;
  if (!(a->sa_flags & SA_NODEFER)) sigaddset(&more, sig);
  pthread_sigmask(SIG_BLOCK, &more, NULL);
  return 1;
}

void __mynos_mask_set(const sigset_t * set, sigset_t * old)
{
  int e = errno;
  pthread_sigmask(SIG_SETMASK, set, old);
  errno = e;
}

int sigprocmask(int how, const sigset_t * restrict set, sigset_t * restrict old)
{
  int e = pthread_sigmask(how, set, old);
  if (e) { errno = e; return -1; }
  return 0;
}

int sigpending(sigset_t * set)
{
  take_all(0);
  pthread_mutex_lock(&lock);
  to_set(held, set);
  pthread_mutex_unlock(&lock);
  return 0;
}

/* ---- waiting ---- */

/* until a handler has run */
static int wait_run(unsigned int run)
{
  __mynos_wait_begin(1);
  pthread_mutex_lock(&lock);
  while (__mynos_runs() == run && !__mynos_thread_due()) {   /* (one for this thread: run at the unlock) */
    if (offer.sig && waiting && gettid() == getpid()) {
      pthread_mutex_unlock(&lock);
      __mynos_wait_look();
      pthread_mutex_lock(&lock);
    } else pthread_cond_wait(&changed, &lock);
  }
  pthread_mutex_unlock(&lock);
  __mynos_wait_end();
  errno = EINTR;
  return -1;
}

/* the handlers that ran without SA_RESTART: read before a wait, compared after */
unsigned int __mynos_handlers_cut(void) { return __atomic_load_n(&cutting, __ATOMIC_ACQUIRE); }

/* waitpid, and what is made of it (wait, wait4, system): the kernel's wait
   for a child ends with a child's end only. In the main thread of a program
   that has handlers it is this one, which a handler ends too (EINTR, or it
   goes on with SA_RESTART), as Linux's: Perl's alarm around system waited
   the whole time (mynos-7wqy.58). The signal thread has SIGCHLD whether it
   is handled or not, and counts them; who waits looks again at each. Another
   thread's wait is the kernel's: a signal to the process does not end it */
pid_t waitpid(pid_t pid, int * st, int options)
{
  pthread_testcancel();
  if (!(options & WNOHANG) && handlers && !started) start();
  if ((options & WNOHANG) || !handlers || !started || gettid() != getpid() || (ignored & BIT(SIGCHLD)))
    return (pid_t)syscall(SYS_wait4, (long)pid, st, (long)options, NULL);
  for (;;) {
    unsigned int seen, run, cut;
    pid_t r;
    pthread_mutex_lock(&lock);
    seen = children;
    run = __mynos_runs();
    cut = cutting;
    pthread_mutex_unlock(&lock);
    if ((r = (pid_t)syscall(SYS_wait4, (long)pid, st, (long)(options | WNOHANG), NULL)) != 0) return r;
    __mynos_wait_begin(1);
    pthread_mutex_lock(&lock);
    while (children == seen && __mynos_runs() == run && !__mynos_thread_due()) {
      if (offer.sig && waiting) {
        pthread_mutex_unlock(&lock);
        __mynos_wait_look();
        pthread_mutex_lock(&lock);
      } else pthread_cond_wait(&changed, &lock);
    }
    pthread_mutex_unlock(&lock);
    __mynos_wait_end();
    /* (counted, not the last one's flag: of two that ran, one without
       SA_RESTART is enough) */
    if (__mynos_handlers_cut() != cut) {
      /* (a child that ended meanwhile comes first, as Linux's) */
      if ((r = (pid_t)syscall(SYS_wait4, (long)pid, st, (long)(options | WNOHANG), NULL)) != 0) return r;
      errno = EINTR;
      return -1;
    }
  }
}

/* whether a signal's handler may run here, in this thread, while it waits
   (the main one, of a program that has any): for the waits of others'
   (socket.c) */
int __mynos_handlers_here(void) { return handlers && gettid() == getpid(); }

int pause(void)
{
  unsigned int run = __mynos_runs();
  start();
  return wait_run(run);
}

int sigsuspend(const sigset_t * set)
{
  unsigned int run = __mynos_runs();
  sigset_t old;
  start();
  pthread_sigmask(SIG_SETMASK, set, &old);
  wait_run(run);
  pthread_sigmask(SIG_SETMASK, &old, NULL);
  errno = EINTR;
  return -1;
}

/* one of the held ones of m, taken: its number, 0 if there is none */
static int take_held(uint32_t m, siginfo_t * si)
{
  int sig;
  uint32_t mine = __mynos_thread_signals ? __mynos_thread_held & m : 0;
  if (mine) {                           /* sent to this thread (tgkill, pthread_kill) */
    for (sig = 1; !(mine & BIT(sig)); sig++) ;
    __atomic_fetch_and(&__mynos_thread_held, ~BIT(sig), __ATOMIC_RELAXED);
    if (si) {
      memset(si, 0, sizeof *si);
      si->si_signo = sig;
      si->si_code = SI_TKILL;
      si->si_pid = thread_from[sig];
    }
    return sig;
  }
  for (sig = 1; sig < NSIG_ && !(held & m & BIT(sig)); sig++) ;
  if (sig == NSIG_) return 0;
  held &= ~BIT(sig);
  if (si) {
    memset(si, 0, sizeof *si);
    si->si_signo = sig;
    si->si_code = code[sig];
    si->si_pid = from[sig];
    si->si_value = value[sig];
  }
  return sig;
}

/* (a signal waited for and not blocked is not held: held here, counted as
   a handler's in another thread, the main thread's mask left alone: it may
   be another thread that waits, and the main one changes its mask) */
int sigtimedwait(const sigset_t * restrict set, siginfo_t * restrict si,
                 const struct timespec * restrict timeout)
{
  uint32_t m = of_set(set), was_waits = thread_waits;
  struct timespec end;
  int sig, late = 0, freed, intr = 0;
  if (timeout) {
    clock_gettime(CLOCK_REALTIME, &end);
    end.tv_sec += timeout->tv_sec;
    if ((end.tv_nsec += timeout->tv_nsec) >= 1000000000) { end.tv_nsec -= 1000000000; end.tv_sec++; }
  }
  start();
  pthread_mutex_lock(&lock);
  during_change(m, 1);
  thread_waits = was_waits | m;
  /* (another signal sent to this thread, which it does not block: the wait
     ends, EINTR, and its handler runs at the unlock) */
  while (!(sig = take_held(m, si)) && !late && !(intr = __mynos_thread_due()))
    if (!timeout) pthread_cond_wait(&changed, &lock);
    else late = pthread_cond_timedwait(&changed, &lock, &end) != 0;
  thread_waits = was_waits;
  freed = during_change(m, -1);
  pthread_mutex_unlock(&lock);
  if (freed) release();                 /* (another of them, come meanwhile) */
  if (sig) return sig;
  errno = intr ? EINTR : EAGAIN;
  return -1;
}

int sigwaitinfo(const sigset_t * restrict set, siginfo_t * restrict si)
{
  return sigtimedwait(set, si, NULL);
}

int sigwait(const sigset_t * restrict set, int * restrict sig)
{
  int s = sigtimedwait(set, NULL, NULL);
  if (s < 0) return errno;
  *sig = s;
  return 0;
}

/* nanosleep, which a handler ends (sleep and usleep are over it) */
int nanosleep(const struct timespec * t, struct timespec * left)
{
  unsigned int run = __mynos_runs();
  struct timespec now, end;
  if (!__mynos_signals_on) return clock_nanosleep(CLOCK_REALTIME, 0, t, left) ? -1 : 0;
  if (t->tv_nsec < 0 || t->tv_nsec >= 1000000000 || t->tv_sec < 0) { errno = EINVAL; return -1; }
  clock_gettime(CLOCK_MONOTONIC, &end);
  end.tv_sec += t->tv_sec;
  if ((end.tv_nsec += t->tv_nsec) >= 1000000000) { end.tv_nsec -= 1000000000; end.tv_sec++; }
  __mynos_wait_begin(1);
  for (;;) {
    long long ns;
    __mynos_wait_look();
    clock_gettime(CLOCK_MONOTONIC, &now);
    ns = (end.tv_sec - now.tv_sec) * 1000000000LL + end.tv_nsec - now.tv_nsec;
    if (ns <= 0) { __mynos_wait_end(); return 0; }
    if (__mynos_runs() != run) {
      if (left) { left->tv_sec = ns / 1000000000; left->tv_nsec = ns % 1000000000; }
      __mynos_wait_end();
      errno = EINTR;
      return -1;
    }
    if (ns > 30000000) {                /* an offer, a handler run, wake it */
      struct timespec soon = in_ms(ns > 1020000000 ? 1000 : (int)(ns / 1000000) - 20);
      pthread_mutex_lock(&lock);
      if (!(offer.sig && waiting) && __mynos_runs() == run && !__mynos_thread_due())
        pthread_cond_timedwait(&changed, &lock, &soon);
      pthread_mutex_unlock(&lock);
    } else mynos_sleep(ns > 20000000 ? 20000 : (int)((ns + 999) / 1000));
  }
}

/* ---- sending ---- */

static int sent(int r)
{
  if (r >= 0) return 0;
  errno = r == MYNOS_ERR_DENY ? EPERM : ESRCH;
  return -1;
}

/* to oneself: a handler runs before it returns */
static int to_self(int sig, int how, union sigval v)
{
  if (BIT(sig) & NEVER) return sent(mynos_signal(getpid(), sig));
  if ((BIT(sig) & SYNC) && acts[sig].sa_handler == SIG_DFL) return sent(mynos_signal(getpid(), sig));
  arrive(sig, getpid(), how, v, 0);
  return 0;
}

int kill(pid_t pid, int sig)
{
  union sigval none = { 0 };
  if (sig < 0 || sig >= _NSIG) { errno = EINVAL; return -1; }
  if (sig == 0) {
    int f;
    if (pid < -1) {                     /* a group: whether it has any */
      mynos_process_t ps[256];
      int n = mynos_processes(ps, 256), i;
      for (i = 0; i < n; i++) if (mynos_group(MYNOS_GROUP_OF, ps[i].pid, 0) == -pid) return 0;
      errno = ESRCH;
      return -1;
    }
    f = mynos_processInfo(pid > 0 ? pid : getpid());
    if (f >= 0 && (f & MYNOS_PROC_ALIVE)) return 0;
    errno = ESRCH;
    return -1;
  }
  if (sig >= NSIG_) { errno = EINVAL; return -1; }
  if (pid == getpid()) return to_self(sig, SI_USER, none);
  if (pid == -1) { errno = EPERM; return -1; }
  if (pid > 0) return sent(mynos_signal(pid, sig));
  /* a group: ours last, as a program signals itself. One never put in a
     group is alone (its group is the system's: groups.md, 4) */
  if (pid == 0 && getpgrp() == MYNOS_GROUP_SYSTEM) return to_self(sig, SI_USER, none);
  {
    mynos_process_t ps[256];
    int g = pid ? -pid : getpgrp(), n = mynos_processes(ps, 256), i, us = 0, some = 0, r = MYNOS_ERR_INVALID;
    if (g == MYNOS_GROUP_SYSTEM) { errno = EPERM; return -1; }
    for (i = 0; i < n; i++) {
      if (mynos_group(MYNOS_GROUP_OF, ps[i].pid, 0) != g) continue;
      if (ps[i].pid == getpid()) { us = 1; continue; }
      if ((r = mynos_signal(ps[i].pid, sig)) >= 0) some = 1;
    }
    if (us) return to_self(sig, SI_USER, none);
    return some ? 0 : sent(r);
  }
}

int raise(int sig)
{
  return kill(getpid(), sig);
}

int sigqueue(pid_t pid, int sig, const union sigval v)
{
  if (pid == getpid() && sig > 0 && sig < NSIG_) return to_self(sig, SI_QUEUE, v);
  return kill(pid, sig);                  /* (the value does not go to another) */
}

/* to a thread: its process's, whose signal thread runs the handler; musl's
   pthread_cancel (signal 33) has none to run: ESRCH, and the thread goes on */
int pthread_kill(pthread_t t, int sig)
{
  if (sig == 0) return 0;
  if (sig < 0 || sig >= _NSIG) return EINVAL;
  if (sig >= NSIG_) return ESRCH;
  if (pthread_equal(t, pthread_self())) return raise(sig) < 0 ? errno : 0;
  /* to that thread, there (a kernel that cannot: as before). One that has
     ended: ESRCH, as Linux's tgkill; never the process's, where another
     thread would run the handler (mynos-m3mx.27: a sender's last one, as
     its target ended, ran on libmynos's signal thread) */
  if ((handlers & BIT(sig)) && !(ignored & BIT(sig))) {
    uintptr_t tp = thread_pointer(t);
    long r = tp ? mynos_faultCall(MYNOS_FAULTS_KILL, tp, (unsigned long)sig) : MYNOS_ERR_INVALID;
    if (r == 0) return 0;
    if (r == MYNOS_ERR_BROKEN) return ESRCH;
  }
  if (!(handlers & BIT(sig)) && !(holding() & BIT(sig)) && !(ignored & BIT(sig)))
    return mynos_signal(getpid(), sig) < 0 ? EINVAL : 0;
  {
    int r = mynos_signal(getpid(), sig);
    return r < 0 ? ESRCH : 0;
  }
}

/* ---- signalfd ---- */

struct sfd { uint32_t mask; };

static short sfd_ready(void * of)
{
  short ev;
  pthread_mutex_lock(&lock);
  ev = held & ((struct sfd *)of)->mask ? 0x041 : 0;     /* POLLIN | POLLRDNORM */
  pthread_mutex_unlock(&lock);
  return ev;
}

static ssize_t sfd_read(void * of, void * buf, size_t n, int nonblock)
{
  size_t k = 0;
  if (n < sizeof(struct signalfd_siginfo)) { errno = EINVAL; return -1; }
  pthread_mutex_lock(&lock);
  while (n - k >= sizeof(struct signalfd_siginfo)) {
    struct signalfd_siginfo s;
    siginfo_t si;
    if (!take_held(((struct sfd *)of)->mask, &si)) break;
    memset(&s, 0, sizeof s);
    s.ssi_signo = si.si_signo;
    s.ssi_code = si.si_code;
    s.ssi_pid = si.si_pid;
    s.ssi_int = si.si_value.sival_int;
    s.ssi_ptr = (uintptr_t)si.si_value.sival_ptr;
    memcpy((char *)buf + k, &s, sizeof s);
    k += sizeof s;
  }
  pthread_mutex_unlock(&lock);
  if (k) return k;
  errno = EAGAIN;
  return -1;
}

static const struct mynos_source sfd_source = { sfd_ready, sfd_read, __mynos_free, NULL, NULL };

int signalfd(int fd, const sigset_t * set, int flags)
{
  struct sfd * s;
  if (flags & ~(SFD_NONBLOCK | SFD_CLOEXEC)) { errno = EINVAL; return -1; }
  if (fd != -1) {
    if ((s = __mynos_source_of(fd, &sfd_source)) == NULL) return -1;
    s->mask = of_set(set);
    return fd;
  }
  if ((s = malloc(sizeof *s)) == NULL) return -1;
  s->mask = of_set(set);
  start();
  if ((fd = __mynos_source_fd(&sfd_source, s, (flags & SFD_NONBLOCK) != 0)) < 0) free(s);
  return fd;
}

/* ---- timers: alarm, setitimer (ITIMER_REAL), timer_create ----
   one thread, made with the first, sleeps until the next one ends */

#define TIMERS 33                       /* 0: alarm's and setitimer's */

static struct timer {
  int used, clock, notify, sig, over;
  union sigval value;
  void (*call)(union sigval);
  long long end, every;                 /* ns, on the clock; end 0: not set */
} timers[TIMERS] = { { .used = 1, .clock = CLOCK_MONOTONIC, .sig = SIGALRM } };
static pthread_mutex_t timers_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t timers_changed;
static int timers_started;

static long long ns_of(int clock)
{
  struct timespec t;
  clock_gettime(clock, &t);
  return t.tv_sec * 1000000000LL + t.tv_nsec;
}

struct ended { void (*call)(union sigval); union sigval value; };

static void * call_it(void * arg)
{
  struct ended e = *(struct ended *)arg;
  free(arg);
  e.call(e.value);
  return NULL;
}

static void * timer_thread(void * arg)
{
  pthread_mutex_lock(&timers_lock);
  for (;;) {
    long long next = -1;
    int i;
    for (i = 0; i < TIMERS; i++) {
      struct timer * t = &timers[i], was;
      long long left;
      if (!t->used || !t->end) continue;
      if ((left = t->end - ns_of(t->clock)) > 0) {
        if (next < 0 || left < next) next = left;
        continue;
      }
      t->over = 0;
      if (t->every) {
        t->over = (int)(-left / t->every);
        t->end += (t->over + 1LL) * t->every;
        next = 0;
      } else t->end = 0;
      was = *t;
      pthread_mutex_unlock(&timers_lock);
      if (was.notify == SIGEV_SIGNAL) arrive(was.sig, getpid(), i ? SI_TIMER : SI_KERNEL, was.value, 1);
      else if (was.notify == SIGEV_THREAD) {
        struct ended * e = malloc(sizeof *e);
        pthread_t th;
        if (e) {
          e->call = was.call;
          e->value = was.value;
          if (pthread_create(&th, NULL, call_it, e) == 0) pthread_detach(th); else free(e);
        }
      }
      pthread_mutex_lock(&timers_lock);
      next = 0;                         /* one set meanwhile (this one again): looked at */
    }
    if (next < 0) pthread_cond_wait(&timers_changed, &timers_lock);
    else if (next > 0) {
      struct timespec t;
      long long end = ns_of(CLOCK_MONOTONIC) + next;
      t.tv_sec = end / 1000000000;
      t.tv_nsec = end % 1000000000;
      pthread_cond_timedwait(&timers_changed, &timers_lock, &t);
    }
  }
  return arg;
}

/* POSIX: a fork's child has none of its parent's timers */
static void timers_forked(void)
{
  static const pthread_mutex_t fresh = PTHREAD_MUTEX_INITIALIZER;
  int i;
  timers_lock = fresh;
  timers_started = 0;
  timers[0].end = 0;
  for (i = 1; i < TIMERS; i++) timers[i].used = 0;
}

static void timers_start(void)          /* (timers_lock held) */
{
  static int fork_told;
  pthread_condattr_t c;
  pthread_attr_t a;
  pthread_t t;
  if (timers_started) { pthread_cond_signal(&timers_changed); return; }
  timers_started = 1;
  if (!fork_told) { fork_told = 1; pthread_atfork(NULL, NULL, timers_forked); }
  pthread_condattr_init(&c);
  pthread_condattr_setclock(&c, CLOCK_MONOTONIC);
  pthread_cond_init(&timers_changed, &c);
  pthread_attr_init(&a);
  pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
  pthread_attr_setstacksize(&a, 256 * 1024);
  if (pthread_create(&t, &a, timer_thread, NULL) != 0) timers_started = 0;
}

static void timer_state(const struct timer * t, struct itimerspec * o)
{
  long long left = t->end ? t->end - ns_of(t->clock) : 0;
  if (t->end && left <= 0) left = 1;
  o->it_value.tv_sec = left / 1000000000;
  o->it_value.tv_nsec = left % 1000000000;
  o->it_interval.tv_sec = t->every / 1000000000;
  o->it_interval.tv_nsec = t->every % 1000000000;
}

static int set_timer(int i, int flags, const struct itimerspec * v, struct itimerspec * old)
{
  long long first = v->it_value.tv_sec * 1000000000LL + v->it_value.tv_nsec;
  struct timer * t = &timers[i];
  if (v->it_value.tv_sec < 0 || v->it_value.tv_nsec < 0 || v->it_value.tv_nsec >= 1000000000 ||
      v->it_interval.tv_sec < 0 || v->it_interval.tv_nsec < 0 || v->it_interval.tv_nsec >= 1000000000) {
    errno = EINVAL;
    return -1;
  }
  pthread_mutex_lock(&timers_lock);
  if (!t->used) { pthread_mutex_unlock(&timers_lock); errno = EINVAL; return -1; }
  if (old) timer_state(t, old);
  t->every = v->it_interval.tv_sec * 1000000000LL + v->it_interval.tv_nsec;
  t->end = !first ? 0 : flags & TIMER_ABSTIME ? first : ns_of(t->clock) + first;
  if (t->end || timers_started) timers_start();
  pthread_mutex_unlock(&timers_lock);
  return 0;
}

int setitimer(int which, const struct itimerval * restrict v, struct itimerval * restrict old)
{
  struct itimerspec n, o;
  if (which != ITIMER_REAL) { errno = EINVAL; return -1; }      /* (no processor time's) */
  n.it_value.tv_sec = v->it_value.tv_sec;
  n.it_value.tv_nsec = v->it_value.tv_usec * 1000;
  n.it_interval.tv_sec = v->it_interval.tv_sec;
  n.it_interval.tv_nsec = v->it_interval.tv_usec * 1000;
  if (set_timer(0, 0, &n, &o) < 0) return -1;
  if (old) {
    old->it_value.tv_sec = o.it_value.tv_sec;
    old->it_value.tv_usec = o.it_value.tv_nsec / 1000;
    old->it_interval.tv_sec = o.it_interval.tv_sec;
    old->it_interval.tv_usec = o.it_interval.tv_nsec / 1000;
  }
  return 0;
}

int getitimer(int which, struct itimerval * v)
{
  struct itimerspec o;
  if (which != ITIMER_REAL) { errno = EINVAL; return -1; }
  pthread_mutex_lock(&timers_lock);
  timer_state(&timers[0], &o);
  pthread_mutex_unlock(&timers_lock);
  v->it_value.tv_sec = o.it_value.tv_sec;
  v->it_value.tv_usec = o.it_value.tv_nsec / 1000;
  v->it_interval.tv_sec = o.it_interval.tv_sec;
  v->it_interval.tv_usec = o.it_interval.tv_nsec / 1000;
  return 0;
}

unsigned int alarm(unsigned int seconds)
{
  struct itimerval v = { .it_value.tv_sec = seconds }, old = { 0 };
  setitimer(ITIMER_REAL, &v, &old);
  return old.it_value.tv_sec + (old.it_value.tv_usec != 0);
}

int timer_create(clockid_t clock, struct sigevent * restrict e, timer_t * restrict id)
{
  int i;
  if (clock != CLOCK_REALTIME && clock != CLOCK_MONOTONIC && clock != CLOCK_BOOTTIME) { errno = EINVAL; return -1; }
  if (e && e->sigev_notify == SIGEV_SIGNAL && (e->sigev_signo < 1 || e->sigev_signo >= NSIG_)) { errno = EINVAL; return -1; }
  pthread_mutex_lock(&timers_lock);
  for (i = 1; i < TIMERS && timers[i].used; i++) ;
  if (i < TIMERS) {
    struct timer * t = &timers[i];
    memset(t, 0, sizeof *t);
    t->used = 1;
    t->clock = clock == CLOCK_REALTIME ? clock : CLOCK_MONOTONIC;
    t->notify = e ? e->sigev_notify : SIGEV_SIGNAL;
    t->sig = e ? e->sigev_signo : SIGALRM;
    if (e) { t->value = e->sigev_value; t->call = e->sigev_notify_function; }
    else t->value.sival_int = i;
  }
  pthread_mutex_unlock(&timers_lock);
  if (i == TIMERS) { errno = EAGAIN; return -1; }
  *id = (timer_t)(intptr_t)i;
  return 0;
}

static int timer_number(timer_t id)
{
  intptr_t i = (intptr_t)id;
  if (i < 1 || i >= TIMERS || !timers[i].used) { errno = EINVAL; return -1; }
  return (int)i;
}

int timer_settime(timer_t id, int flags, const struct itimerspec * restrict v,
                  struct itimerspec * restrict old)
{
  int i = timer_number(id);
  return i < 0 ? -1 : set_timer(i, flags, v, old);
}

int timer_gettime(timer_t id, struct itimerspec * v)
{
  int i = timer_number(id);
  if (i < 0) return -1;
  pthread_mutex_lock(&timers_lock);
  timer_state(&timers[i], v);
  pthread_mutex_unlock(&timers_lock);
  return 0;
}

int timer_getoverrun(timer_t id)
{
  int i = timer_number(id);
  return i < 0 ? -1 : timers[i].over;
}

int timer_delete(timer_t id)
{
  int i = timer_number(id);
  if (i < 0) return -1;
  pthread_mutex_lock(&timers_lock);
  timers[i].used = 0;
  pthread_mutex_unlock(&timers_lock);
  return 0;
}
