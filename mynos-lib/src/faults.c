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
 * The signals for what a thread does wrong: SIGSEGV, SIGBUS, SIGILL,
 * SIGFPE, SIGTRAP (doc/decisions/signals.md). The kernel lets the thread go
 * on at __mynos_fault_entry with a record of its registers (native 51); here
 * it becomes what a program written for Linux has, siginfo_t and ucontext_t,
 * the handler runs, in the thread itself, and what it changed of the
 * registers is put back. It may jump out. Without a handler the thread does
 * it again, with no address set: the kernel ends the program, as ever.
 *
 * With a sigaltstack the handler runs there, SA_ONSTACK or not. The
 * signal is blocked in the thread while its handler runs, so a fault within
 * it ends the program (not with SA_NODEFER); siglongjmp puts the mask back. An access that the pager answers with an error ends it too.
 */

#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <ucontext.h>
#include <mynos.h>
#include "fdhooks.h"
#include "syscall.h"

extern volatile int __mynos_thread_signals;         /* inside.h */

int __mynos_fault_action(int sig, struct sigaction * a, sigset_t * mask);

long mynos_faultCall(int op, unsigned long a, unsigned long b)
{
  return __mynos_syscall(51, op, (long)a, (long)b, 0, 0);
}

/* the C code before the floating point registers are kept, and after they are
   put back, must not use them */
#define ENTRY __attribute__((used, noinline, target("general-regs-only")))
#define INSIDE static inline __attribute__((always_inline, target("general-regs-only")))

void __mynos_fault_entry(void) __attribute__((visibility("hidden")));

#if defined(__x86_64__)
__asm__ (".pushsection .text\n.hidden __mynos_fault_entry\n.globl __mynos_fault_entry\n"
         "__mynos_fault_entry:\n"
         "  xorl %ebp, %ebp\n"
         "  call __mynos_fault_begin\n"
         "  ud2\n.popsection");
#elif defined(__aarch64__)
__asm__ (".pushsection .text\n.hidden __mynos_fault_entry\n.globl __mynos_fault_entry\n"
         ".type __mynos_fault_entry, %function\n"
         "__mynos_fault_entry:\n"
         "  mov x29, #0\n  mov x30, #0\n"
         "  bl __mynos_fault_begin\n"
         "  udf #0\n.popsection");
#else
__asm__ (".pushsection .text\n.hidden __mynos_fault_entry\n.globl __mynos_fault_entry\n"
         "__mynos_fault_entry:\n"
         "  xorl %ebp, %ebp\n"
         "  subl $12, %esp\n"
         "  pushl %eax\n"
         "  call __mynos_fault_begin\n"
         "  ud2\n.popsection");
#endif

/* ---- the floating point registers ---- */

#if defined(__aarch64__)
#define FP_SIZE() sizeof(struct fpsimd_context)

INSIDE void fp_keep(char * a)
{
  struct fpsimd_context * c = (struct fpsimd_context *)a;
  unsigned long v;
  __asm__ volatile (".arch_extension fp\n .arch_extension simd\n"
    "stp q0, q1, [%0]\n stp q2, q3, [%0, #32]\n stp q4, q5, [%0, #64]\n stp q6, q7, [%0, #96]\n"
    "stp q8, q9, [%0, #128]\n stp q10, q11, [%0, #160]\n stp q12, q13, [%0, #192]\n stp q14, q15, [%0, #224]\n"
    "stp q16, q17, [%0, #256]\n stp q18, q19, [%0, #288]\n stp q20, q21, [%0, #320]\n stp q22, q23, [%0, #352]\n"
    "stp q24, q25, [%0, #384]\n stp q26, q27, [%0, #416]\n stp q28, q29, [%0, #448]\n stp q30, q31, [%0, #480]"
    : : "r"(c->vregs) : "memory");
  __asm__ volatile ("mrs %0, fpsr" : "=r"(v)); c->fpsr = v;
  __asm__ volatile ("mrs %0, fpcr" : "=r"(v)); c->fpcr = v;
  c->head.magic = FPSIMD_MAGIC;
  c->head.size = sizeof *c;
}

INSIDE void fp_back(const char * a)
{
  const struct fpsimd_context * c = (const struct fpsimd_context *)a;
  __asm__ volatile ("msr fpsr, %0" : : "r"((unsigned long)c->fpsr));
  __asm__ volatile ("msr fpcr, %0" : : "r"((unsigned long)c->fpcr));
  __asm__ volatile (".arch_extension fp\n .arch_extension simd\n"
    "ldp q0, q1, [%0]\n ldp q2, q3, [%0, #32]\n ldp q4, q5, [%0, #64]\n ldp q6, q7, [%0, #96]\n"
    "ldp q8, q9, [%0, #128]\n ldp q10, q11, [%0, #160]\n ldp q12, q13, [%0, #192]\n ldp q14, q15, [%0, #224]\n"
    "ldp q16, q17, [%0, #256]\n ldp q18, q19, [%0, #288]\n ldp q20, q21, [%0, #320]\n ldp q22, q23, [%0, #352]\n"
    "ldp q24, q25, [%0, #384]\n ldp q26, q27, [%0, #416]\n ldp q28, q29, [%0, #448]\n ldp q30, q31, [%0, #480]"
    : : "r"(c->vregs) : "memory");
}
#else
/* XSAVE's area where the system has it (AVX's registers too), else FXSAVE's
   512 bytes; asked of the processor once, by sigaction's side: the
   question is slow in a virtual machine */
static unsigned int fp_area;            /* 0: FXSAVE */

static void fp_ask(void)
{
  unsigned int a = 1, b, c = 0, d;
  __asm__ volatile ("cpuid" : "+a"(a), "=b"(b), "+c"(c), "=d"(d));
  if (!(c & 1u << 27)) return;          /* OSXSAVE */
  a = 13; c = 0;
  __asm__ volatile ("cpuid" : "+a"(a), "=b"(b), "+c"(c), "=d"(d));
  fp_area = b;
}

#define FP_SIZE() (fp_area ? fp_area : 512)

INSIDE void fp_keep(char * a)
{
  static const unsigned int mxcsr = 0x1F80;
  unsigned int i;
  for (i = 512; i < 576 && fp_area; i++) a[i] = 0;      /* (XSAVE's header) */
  if (fp_area) __asm__ volatile ("xsave (%0)" : : "r"(a), "a"(-1), "d"(-1) : "memory");
  else __asm__ volatile ("fxsave (%0)" : : "r"(a) : "memory");
  /* the handler's own: nothing pending, the usual modes */
  __asm__ volatile ("fninit\n ldmxcsr %0" : : "m"(mxcsr));
}

INSIDE void fp_back(const char * a)
{
  if (fp_area) __asm__ volatile ("xrstor (%0)" : : "r"(a), "a"(-1), "d"(-1) : "memory");
  else __asm__ volatile ("fxrstor (%0)" : : "r"(a) : "memory");
}
#endif

/* ---- the registers, as Linux names them ---- */

static void to_context(const struct mynos_fault * r, ucontext_t * u, char * fp)
{
#if defined(__x86_64__)
  greg_t * g = u->uc_mcontext.gregs;
  g[REG_R8] = r->r8; g[REG_R9] = r->r9; g[REG_R10] = r->r10; g[REG_R11] = r->r11;
  g[REG_R12] = r->r12; g[REG_R13] = r->r13; g[REG_R14] = r->r14; g[REG_R15] = r->r15;
  g[REG_RDI] = r->rdi; g[REG_RSI] = r->rsi; g[REG_RBP] = r->rbp; g[REG_RBX] = r->rbx;
  g[REG_RDX] = r->rdx; g[REG_RAX] = r->rax; g[REG_RCX] = r->rcx; g[REG_RSP] = r->rsp;
  g[REG_RIP] = r->rip; g[REG_EFL] = r->rflags;
  /* Linux's word: cs, gs, fs, ss, 16 bits each; Wine tells 64-bit code by
     ss (is_16bit: ss not its own, a WOW64 thread's), mynos-m3mx.19. fs:
     the record's cs word's bits 32-47 (32-bit code's, an LDT's: Wine's
     WoW64, mynos-m3mx.31) */
  g[REG_CSGSFS] = (greg_t)((r->cs & 0xFFFF) | (r->cs & 0xFFFF00000000UL) | (r->ss & 0xFFFF) << 48);
  g[REG_ERR] = r->error; g[REG_TRAPNO] = r->number; g[REG_CR2] = r->addr;
  u->uc_mcontext.fpregs = (fpregset_t)fp;
#elif defined(__aarch64__)
  mcontext_t * m = &u->uc_mcontext;
  (void)fp;                             /* (in it already, fpsimd_context) */
  m->fault_address = r->addr;
  memcpy(m->regs, r->x, sizeof m->regs);
  m->sp = r->sp; m->pc = r->pc; m->pstate = r->pstate;
#else
  greg_t * g = u->uc_mcontext.gregs;
  (void)fp;                             /* (not in FSAVE's layout: not told) */
  g[REG_EDI] = r->edi; g[REG_ESI] = r->esi; g[REG_EBP] = r->ebp; g[REG_EBX] = r->ebx;
  g[REG_EDX] = r->edx; g[REG_ECX] = r->ecx; g[REG_EAX] = r->eax; g[REG_EIP] = r->eip;
  g[REG_ESP] = g[REG_UESP] = r->esp; g[REG_EFL] = r->eflags; g[REG_CS] = r->cs; g[REG_SS] = r->ss;
  g[REG_ERR] = r->error; g[REG_TRAPNO] = r->number;
  u->uc_mcontext.cr2 = r->addr;
#endif
}

static void of_context(struct mynos_fault * r, const ucontext_t * u)
{
#if defined(__x86_64__)
  const greg_t * g = u->uc_mcontext.gregs;
  r->r8 = g[REG_R8]; r->r9 = g[REG_R9]; r->r10 = g[REG_R10]; r->r11 = g[REG_R11];
  r->r12 = g[REG_R12]; r->r13 = g[REG_R13]; r->r14 = g[REG_R14]; r->r15 = g[REG_R15];
  r->rdi = g[REG_RDI]; r->rsi = g[REG_RSI]; r->rbp = g[REG_RBP]; r->rbx = g[REG_RBX];
  r->rdx = g[REG_RDX]; r->rax = g[REG_RAX]; r->rcx = g[REG_RCX]; r->rsp = g[REG_RSP];
  r->rip = g[REG_RIP]; r->rflags = g[REG_EFL];
  /* cs, fs, ss as the handler left them (Wine's send a 32-bit thread to its
     64-bit code, and back: mynos-m3mx.31); the kernel checks them */
  r->cs = (unsigned long)g[REG_CSGSFS] & 0x0000FFFF0000FFFFUL;   /* cs, fs */
  r->ss = ((unsigned long)g[REG_CSGSFS] >> 48) & 0xFFFF;
#elif defined(__aarch64__)
  const mcontext_t * m = &u->uc_mcontext;
  memcpy(r->x, m->regs, sizeof m->regs);
  r->sp = m->sp; r->pc = m->pc; r->pstate = m->pstate;
#else
  const greg_t * g = u->uc_mcontext.gregs;
  r->edi = g[REG_EDI]; r->esi = g[REG_ESI]; r->ebp = g[REG_EBP]; r->ebx = g[REG_EBX];
  r->edx = g[REG_EDX]; r->ecx = g[REG_ECX]; r->eax = g[REG_EAX]; r->eip = g[REG_EIP];
  r->esp = g[REG_UESP]; r->eflags = g[REG_EFL];
#endif
}

#if defined(__x86_64__)
#define SP(r) ((r)->rsp)
#define PC(r) ((r)->rip)
#elif defined(__aarch64__)
#define SP(r) ((r)->sp)
#define PC(r) ((r)->pc)
#else
#define SP(r) ((r)->esp)
#define PC(r) ((r)->eip)
#endif

/* ---- the handler ---- */

static __thread stack_t other;          /* sigaltstack's */
static int on_other(unsigned long sp)
{
  unsigned long base = (unsigned long)other.ss_sp;
  return base && sp > base && sp <= base + other.ss_size;
}

/* signals.c, a held signal's handler about to run: the thread's alternate
   stack, as a record's handler has it (u), and its top if the thread is not
   on it already (NULL: run where it is) */
void * __mynos_other_top(stack_t * u)
{
  unsigned long sp = (unsigned long)__builtin_frame_address(0);
  *u = other;
  if (!other.ss_sp || on_other(sp)) return NULL;
  return (char *)other.ss_sp + other.ss_size;
}

static void what_signal(const struct mynos_fault * r, siginfo_t * si)
{
  int sig = SIGSEGV, code = SI_KERNEL;
  void * addr = (void *)PC(r);
  switch (r->what) {
  case MYNOS_FAULT_NOTHING_THERE: code = SEGV_MAPERR; addr = (void *)r->addr; break;
  case MYNOS_FAULT_NOT_ALLOWED:   code = SEGV_ACCERR; addr = (void *)r->addr; break;
  case MYNOS_FAULT_INSTRUCTION:   sig = SIGILL; code = ILL_ILLOPN; break;
  case MYNOS_FAULT_ARITHMETIC:    sig = SIGFPE; code = r->number == 0 ? FPE_INTDIV : FPE_FLTINV; break;
  case MYNOS_FAULT_TRAP:          sig = SIGTRAP; code = TRAP_BRKPT; break;
  case MYNOS_FAULT_ALIGNMENT:     sig = SIGBUS; code = BUS_ADRALN; addr = (void *)r->addr; break;
  default: addr = NULL;                 /* (PROTECTION: no address told) */
  }
  si->si_signo = sig;
  si->si_code = code;
  si->si_addr = addr;
}

long __mynos_foreign_call(long n, long a, long b, long c, long d, long e, long f);  /* foreign.c */

#if defined(__x86_64__)
/* The emulator on a stack of its own, each thread's (mynos-n1kt.5): Linux's
   kernel answers a call on its own stack, so a program may make one on a
   stack of very little room. Its record comes on the sigaltstack if the
   thread has one (fault_hand), where the record and fault_begin's context
   (about 4 KB) were all that fitted: Bun's has 8 KB with a guard page under
   it, the emulator's openat takes 50 KB, and Claude Code stalled in its
   own fault handler at its first open. 256 KB, made at a thread's first
   foreign call, freed as it ends (the key's destructor). A call made while
   on it already (a handler's, in a call that waits) goes on below. */
#define FOREIGN_STACK (256 * 1024)
static __thread char * foreign_top;
static __thread int foreign_ended;      /* (its stack freed: the thread is ending) */
static pthread_key_t foreign_key;
static pthread_once_t foreign_once = PTHREAD_ONCE_INIT;
/* the key's destructor, on the ending thread. Calls may still come after it
   (Bun's and JavaScriptCore's thread-local destructors, made later): they
   run on the thread's own stack, as before there was this one; foreign_top
   kept pointing at the freed stack, and the next call's switch faulted at
   its top (mynos-n1kt.5: Claude Code's Bash tool, its screen) */
static void foreign_stack_free(void * top)
{
  foreign_top = NULL;
  foreign_ended = 1;
  munmap((char *)top - FOREIGN_STACK - 4096, FOREIGN_STACK + 4096);
}
static void foreign_key_make(void) { pthread_key_create(&foreign_key, foreign_stack_free); }

long __mynos_foreign_stack_call(void * arg, long (*fn)(void *), void * top);
__asm__(".text\n"
        ".hidden __mynos_foreign_stack_call\n"
        ".globl __mynos_foreign_stack_call\n"
        "__mynos_foreign_stack_call:\n"
        "  push %rbp\n"
        "  mov %rsp, %rbp\n"
        "  mov %rdx, %rsp\n"          /* (top: 16-aligned, as at a call) */
        "  call *%rsi\n"              /* (arg still in rdi) */
        "  mov %rbp, %rsp\n"
        "  pop %rbp\n"
        "  ret\n");

static long foreign_run(void * p)
{
  struct mynos_fault * r = p;
  return __mynos_foreign_call((long)r->rax, (long)r->rdi, (long)r->rsi, (long)r->rdx,
                              (long)r->r10, (long)r->r8, (long)r->r9);
}

/* the thread's (0: none, no memory) */
static int foreign_stack(void)
{
  if (foreign_ended) return 0;
  if (!foreign_top) {
    char * m = mmap(NULL, FOREIGN_STACK + 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (m == MAP_FAILED) return 0;
    mprotect(m, 4096, PROT_NONE);                   /* (a guard under it) */
    foreign_top = m + 4096 + FOREIGN_STACK;
    pthread_once(&foreign_once, foreign_key_make);
    pthread_setspecific(foreign_key, foreign_top);
  }
  return 1;
}

static long foreign_call(struct mynos_fault * r)
{
  unsigned long sp = (unsigned long)__builtin_frame_address(0);
  if (!foreign_stack()) return foreign_run(r);     /* (here, then, as before) */
  if (sp > (unsigned long)foreign_top - FOREIGN_STACK && sp <= (unsigned long)foreign_top) return foreign_run(r);
  return __mynos_foreign_stack_call(r, foreign_run, foreign_top);
}
#endif

/* 0: no handler will have it; 2: a signal sent to this thread run, the
   count raised by act_in till the record's end (signals.c) */
static __attribute__((noinline)) int handle(struct mynos_fault * r, ucontext_t * u, char * fp)
{
  struct sigaction a;
  siginfo_t si;
  int e = errno;
#if defined(__x86_64__)
  if (r->what == MYNOS_FAULT_FOREIGN_CALL) {
    /* not a fault: a call of the program's own, for another system's kernel
       (doc/decisions/foreign-calls.md): answered by the emulator (foreign.c)
       as that kernel would, the answer where its caller looks; the thread
       goes on after the instruction */
    r->rax = (unsigned long)foreign_call(r);
    errno = e;
    return 1;
  }
#endif
  if (r->what == MYNOS_FAULT_SIGNAL) {
    /* not a fault: a signal sent to this thread (mynos-m3mx.9), run here
       with these registers, or held for it (signals.c); the thread goes on
       as the handler left them */
    int ran = __mynos_thread_now((int)r->number, (int)r->error);
    if (ran) {
      to_context(r, u, fp);
      u->uc_stack = other;
      pthread_sigmask(SIG_SETMASK, NULL, &u->uc_sigmask);
      __mynos_thread_act((int)r->number, (int)r->error, u);
      of_context(r, u);
    }
    errno = e;
    return ran ? 2 : 1;
  }
  memset(&si, 0, sizeof si);
  what_signal(r, &si);
  if (!__mynos_fault_action(si.si_signo, &a, &u->uc_sigmask)) return 0;
  to_context(r, u, fp);
  u->uc_stack = other;
  if (a.sa_flags & SA_SIGINFO) a.sa_sigaction(si.si_signo, &si, u);
  else a.sa_handler(si.si_signo);
  pthread_sigmask(SIG_SETMASK, &u->uc_sigmask, NULL);
  of_context(r, u);
  errno = e;
  return 1;
}

/* the record handled, the thread back where it said (or in its handler) */
static ENTRY __attribute__((noreturn)) void fault_end(struct mynos_fault * r, ucontext_t * u, char * fp)
{
  unsigned int i = (unsigned int)handle(r, u, fp);
  if (!i) {
    mynos_faultCall(MYNOS_FAULTS_SET, 0, 0);
#if !defined(__aarch64__)
    if (r->number == 3) PC(r)--;        /* (int3 again, not what follows it) */
#endif
  }
  /* a signal sent to this thread run: what came meanwhile, held, runs now,
     one after the other on this record (inside.h's last unlock), before the
     interrupted code's floating point comes back */
  if (i == 2) __mynos_thread_record_done();
  fp_back(fp);
  __mynos_syscall(51, MYNOS_FAULTS_RESUME, (long)r, 0, 0, 0);
  /* an address no program has: it faults here instead, with nobody to ask */
  __mynos_syscall(51, MYNOS_FAULTS_SET, 0, 0, 0, 0);
  __builtin_trap();
}

#if defined(__x86_64__)
/* a foreign call's record on the sigaltstack, the program not on it: the
   record and the floating point kept go on the emulator's stack, and all
   runs there. A signal while the call waits (its record then at the
   sigaltstack's top: the thread is not on it) finds nothing of the call
   there. (From a handler on the sigaltstack the call stays there, under
   it, as Linux nests the next signal there) */
struct foreign_moved { struct mynos_fault * r; char * fp; };
static long foreign_moved(void * p)
{
  struct foreign_moved * m = p;
  struct mynos_fault c = *m->r;
  ucontext_t u;
  char * fp = (char *)(((uintptr_t)__builtin_alloca(FP_SIZE() + 64) + 63) & ~(uintptr_t)63);
  memset(&u, 0, sizeof u);
  memcpy(fp, m->fp, FP_SIZE());
  fault_end(&c, &u, fp);
}
#endif

ENTRY void __mynos_fault_begin(struct mynos_fault * r)
{
  ucontext_t u;
  char * fp;
  unsigned int i;
#if defined(__aarch64__)
  for (i = 0; i < offsetof(ucontext_t, uc_mcontext.__reserved) / sizeof(long); i++) ((volatile long *)&u)[i] = 0;
  fp = (char *)u.uc_mcontext.__reserved;
  fp_keep(fp);
  ((volatile long *)(fp + FP_SIZE()))[0] = 0;          /* (the records' end) */
#else
  for (i = 0; i < sizeof u / sizeof(long); i++) ((volatile long *)&u)[i] = 0;
  fp = (char *)(((uintptr_t)__builtin_alloca(FP_SIZE() + 64) + 63) & ~(uintptr_t)63);
  fp_keep(fp);
#if defined(__x86_64__)
  if (r->what == MYNOS_FAULT_FOREIGN_CALL && on_other((unsigned long)r) && !on_other(r->rsp) && foreign_stack()) {
    struct foreign_moved m = { r, fp };
    __mynos_foreign_stack_call(&m, foreign_moved, foreign_top);
  }
#endif
#endif
  fault_end(r, &u, fp);
}

/* the emulator's (foreign.c): records are wanted whatever the handlers, for
   the program's foreign calls */
static int foreign;

int __mynos_foreign_is_on(void) { return foreign; }

void __mynos_foreign_on(void)
{
  foreign = 1;
  __mynos_faults_handled(0, __mynos_thread_signals);
}

/* sigaction's: whether any of the five has a handler, and any other: the
   address for both, and for the others signals sent to a thread go to it */
void __mynos_faults_handled(int faults, int others)
{
  static int set = 0;
  int now;
  now = (faults || foreign ? 1 : 0) | (others ? 2 : 0);
  if (now == set) return;
#if !defined(__aarch64__)
  if (now && !set) fp_ask();
#endif
  set = now;
  if (others) __mynos_thread_signals = 1;           /* (inside.h: counted from now on) */
  mynos_faultCall(MYNOS_FAULTS_SET, now ? (unsigned long)__mynos_fault_entry : 0,
                  others ? MYNOS_FAULTS_THREADS : 0);
}

int sigaltstack(const stack_t * restrict s, stack_t * restrict old)
{
  int in = on_other((unsigned long)__builtin_frame_address(0));
  if (s && in) { errno = EPERM; return -1; }
  if (s && (s->ss_flags & ~SS_DISABLE)) { errno = EINVAL; return -1; }
  if (s && !(s->ss_flags & SS_DISABLE) && s->ss_size < MINSIGSTKSZ) { errno = ENOMEM; return -1; }
  if (old) {
    *old = other;
    old->ss_flags = in ? SS_ONSTACK : other.ss_sp ? 0 : SS_DISABLE;
  }
  if (s) {
    static int without;                 /* a kernel from before native call 51 */
    stack_t now;
    memset(&now, 0, sizeof now);
    if (!(s->ss_flags & SS_DISABLE)) { now = *s; now.ss_flags = 0; }
    /* refused: the stack is not ours to use, or the kernel has no such call
       ("none", refused too). That one tells no program of its faults, so the
       stack is only remembered: each of OCaml 5's domains asks for one as it
       starts, and ends the program if refused (mynos-8v7f) */
    if (!without && mynos_faultCall(MYNOS_FAULTS_STACK, (unsigned long)now.ss_sp, now.ss_size) < 0) {
      if (mynos_faultCall(MYNOS_FAULTS_STACK, 0, 0) == 0) {
        mynos_faultCall(MYNOS_FAULTS_STACK, (unsigned long)other.ss_sp, other.ss_size);
        errno = EFAULT;
        return -1;
      }
      without = 1;
    }
    other = now;
  }
  return 0;
}
