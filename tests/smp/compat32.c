/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* compat32: 32-bit code in a 64-bit program on x86-64 (mynos-m3mx.31: Wine's
   32-bit Windows programs, WoW64). The process's LDT through Linux's
   modify_ldt (154): a 32-bit code segment and data segments of its own;
   32-bit code entered and left by far returns, reading its block through
   %fs; more threads than processors in 32-bit loops, each with its own %fs,
   switched and preempted all along; a fault in 32-bit code handed to a
   handler that can use its TLS, the context's cs and fs the 32-bit ones,
   resumed in 32-bit code or sent to 64-bit code (as Wine's handlers do); a
   code segment taken away under a running 32-bit thread: that program's
   fault, not the kernel's; a fork's child has the LDT; arch_prctl's FS
   clears %fs. Lines "compat32: ... ok" or "FAIL". Not on the other
   processors. */

#define _GNU_SOURCE                     /* (REG_RIP, REG_CSGSFS) */
#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ucontext.h>
#include <unistd.h>
#include <sys/wait.h>

#ifdef __x86_64__
#define ARCH_SET_FS 0x1002
#define ARCH_GET_FS 0x1003
#define THREADS 8
#define LOOPS 400000000u

struct user_desc {
  unsigned int entry_number, base_addr, limit;
  unsigned int seg_32bit:1, contents:2, read_exec_only:1, limit_in_pages:1,
               seg_not_present:1, useable:1, lm:1;
};

static int failed;
static void check(const char * what, int ok)
{
  printf("compat32: %-60s %s\n", what, ok ? "ok" : "FAIL");
  fflush(stdout);
  if (!ok) failed++;
}

/* the kernel's calls, straight (-errno back) */
static long sys3(long n, long a, long b, long c)
{
  long r;
  __asm__ volatile ("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c) : "rcx", "r11", "memory");
  return r;
}
static long modify_ldt(long func, void * p, long n) { return sys3(154, func, (long)p, n); }
static long prctl(long code, long addr) { return sys3(158, code, addr, 0); }

static int set_entry(unsigned n, unsigned base, unsigned limit, int code, int pages, int present)
{
  struct user_desc d;
  memset(&d, 0, sizeof d);
  d.entry_number = n; d.base_addr = base; d.limit = limit;
  d.seg_32bit = 1; d.contents = code ? 2 : 0; d.limit_in_pages = pages;
  d.seg_not_present = !present; d.useable = 1;
  return (int)modify_ldt(0x11, &d, sizeof d);
}
#define LDT_SEL(n) (((n) << 3) | 7)

/* the blocks %fs points at in 32-bit code; the 32-bit stacks (all below 4 GB:
   a static program's data, from 0x40000000) */
struct block { uint32_t magic, seen; };
static struct block blocks[THREADS + 2];
static uint32_t stack32[THREADS + 2][2048] __attribute__((aligned(16)));

/* call32(cs32, fs, esp32, entry32, ecx, edx): into 32-bit code at entry32
   with %fs and %ds, %es loaded, esp below esp32 (where the way back is kept:
   [esp32-16] the 64-bit rsp, [esp32-8] back64, [esp32-4] the 64-bit cs; ebp
   points at it), ecx and edx as given; the 32-bit code ends with a jump to
   exit32; back: eax and esi (high, low) */
extern unsigned long call32(long cs32, long fs, long esp32, long entry32, long ecx, long edx);
extern char exit32[], c32_add[], c32_loop[], c32_ud2[], c32_spin[];
__asm__ (
  ".text\n"
  ".globl call32\n"
  "call32:\n"
  "  pushq %rbx; pushq %rbp; pushq %r12; pushq %r13; pushq %r14; pushq %r15\n"
  "  movl %edx, %eax\n"
  "  movq %rsp, -16(%rax)\n"
  "  leaq back64(%rip), %r10\n"
  "  movl %r10d, -8(%rax)\n"
  "  movw %cs, %r10w\n"
  "  movzwl %r10w, %r10d\n"
  "  movl %r10d, -4(%rax)\n"
  "  movw %ss, %r10w\n"
  "  movw %r10w, %ds\n"
  "  movw %r10w, %es\n"
  "  movw %si, %fs\n"
  "  leaq -16(%rax), %rsp\n"
  "  movl %esp, %ebp\n"
  "  movq %rcx, %r11\n"
  "  movl %r8d, %ecx\n"
  "  movl %r9d, %edx\n"
  "  xorl %esi, %esi\n"
  "  pushq %rdi\n"
  "  pushq %r11\n"
  "  lretq\n"
  "back64:\n"
  "  movl %esp, %r10d\n"
  "  movq -16(%r10), %rsp\n"
  "  movl %eax, %eax\n"
  "  shlq $32, %rax\n"
  "  movl %esi, %esi\n"
  "  orq %rsi, %rax\n"
  "  popq %r15; popq %r14; popq %r13; popq %r12; popq %rbp; popq %rbx\n"
  "  ret\n"
  ".code32\n"
  ".globl exit32\n"
  "exit32:\n"
  "  leal 8(%ebp), %esp\n"
  "  lret\n"
  /* fs:0 + ecx into fs:4; eax = that */
  ".globl c32_add\n"
  "c32_add:\n"
  "  movl %fs:0, %eax\n"
  "  addl %ecx, %eax\n"
  "  movl %eax, %fs:4\n"
  "  jmp exit32\n"
  /* ecx rounds, each reading fs:0 and comparing it to edx; esi the wrong
     reads; eax ecx's count left (0) */
  ".globl c32_loop\n"
  "c32_loop:\n"
  "1: movl %fs:0, %eax\n"
  "  cmpl %edx, %eax\n"
  "  je 2f\n"
  "  incl %esi\n"
  "2: decl %ecx\n"
  "  jnz 1b\n"
  "  movl %ecx, %eax\n"
  "  jmp exit32\n"
  /* an undefined instruction, then (resumed after it) fs:0 in eax */
  ".globl c32_ud2\n"
  "c32_ud2:\n"
  "  ud2\n"
  "  movl %fs:0, %eax\n"
  "  jmp exit32\n"
  /* spins until fs:4 is not 0 (the victim of the code segment taken away) */
  ".globl c32_spin\n"
  "c32_spin:\n"
  "3: cmpl $0, %fs:4\n"
  "  je 3b\n"
  "  movl $77, %eax\n"
  "  jmp exit32\n"
  ".code64\n"
);

static unsigned cs32;
static long tls;                        /* the main thread's FS base */

static long run32(int slot, unsigned entry, unsigned ecx, unsigned edx, unsigned csel)
{
  unsigned long r = call32(csel ? csel : cs32, LDT_SEL(1 + slot), (long)&stack32[slot][2048],
                           entry, ecx, edx);
  return (long)r;
}

/* back to 64-bit: FS's base set again (as Wine does), %fs cleared by it */
static void fs_back(long base) { prctl(ARCH_SET_FS, base); }
static unsigned fs_sel(void) { unsigned short s; __asm__ volatile ("movw %%fs, %0" : "=r"(s)); return s; }

/* ---- threads in 32-bit loops ---- */
static long bad[THREADS], left[THREADS];
static volatile long usr1[THREADS];
static volatile int flooding;
static __thread long me = -1;
static void on_usr1(int s)
{
  (void)s;
  if (me >= 0) usr1[me]++;              /* (its TLS: FS the 64-bit one in here) */
}
static char alts[THREADS][128 * 1024] __attribute__((aligned(16)));
static void * thread(void * a)
{
  long i = (long)a, base = 0;
  unsigned long r;
  stack_t ss = { .ss_sp = alts[i], .ss_size = sizeof alts[i], .ss_flags = 0 };
  sigaltstack(&ss, NULL);
  me = i;
  prctl(ARCH_GET_FS, (long)&base);
  r = (unsigned long)run32(1 + (int)i, (unsigned)(uintptr_t)c32_loop, LOOPS, blocks[1 + i].magic, 0);
  fs_back(base);
  bad[i] = (long)(r & 0xFFFFFFFF);
  left[i] = (long)(r >> 32);
  return NULL;
}

/* ---- a fault in 32-bit code ---- */
static volatile int sig_seen, sig_cs, sig_fs, sig_tls_ok, sig_mode;
static void * back_to_64;
static void on_ill(int s, siginfo_t * si, void * uc_)
{
  ucontext_t * uc = uc_;
  unsigned long w = (unsigned long)uc->uc_mcontext.gregs[REG_CSGSFS];
  char buf[32];
  (void)s; (void)si;
  sig_seen++;
  sig_cs = (int)(w & 0xFFFF);
  sig_fs = (int)((w >> 32) & 0xFFFF);
  /* the handler's own thread data (errno, snprintf): FS the 64-bit TLS */
  errno = 0;
  sig_tls_ok = snprintf(buf, sizeof buf, "%d", 1234) == 4 && errno == 0 && fs_sel() == 0;
  if (sig_mode == 0) {
    uc->uc_mcontext.gregs[REG_RIP] += 2;                  /* past ud2: 32-bit again */
  } else {
    /* as Wine's: into 64-bit code (cs64), on a 64-bit stack */
    unsigned short cs64;
    __asm__ volatile ("movw %%cs, %0" : "=r"(cs64));
    uc->uc_mcontext.gregs[REG_RIP] = (greg_t)back_to_64;
    uc->uc_mcontext.gregs[REG_RSP] = (greg_t)(((unsigned long)&stack32[0][1024]) & ~15UL) - 8;
    uc->uc_mcontext.gregs[REG_CSGSFS] = (greg_t)((w & ~0x0000FFFF0000FFFFUL) | cs64);
  }
}
static volatile int landed;
static ucontext_t main_uc;
static void landing(void)
{
  landed = 1;
  prctl(ARCH_SET_FS, tls);
  setcontext(&main_uc);
}

/* ---- the code segment taken away ---- */
static volatile int victim_fault, victim_done;
static long victim_ret;
static void on_segv(int s, siginfo_t * si, void * uc_)
{
  ucontext_t * uc = uc_;
  unsigned short cs64;
  (void)s; (void)si;
  victim_fault++;
  __asm__ volatile ("movw %%cs, %0" : "=r"(cs64));
  uc->uc_mcontext.gregs[REG_RIP] = (greg_t)back_to_64;
  uc->uc_mcontext.gregs[REG_RSP] = (greg_t)(((unsigned long)&stack32[THREADS + 1][1024]) & ~15UL) - 8;
  uc->uc_mcontext.gregs[REG_CSGSFS] = (greg_t)(((unsigned long)uc->uc_mcontext.gregs[REG_CSGSFS] & ~0x0000FFFF0000FFFFUL) | cs64);
}
static ucontext_t victim_uc;
static void * victim(void * a)
{
  long base = 0;
  static char alt[256 * 1024] __attribute__((aligned(16)));
  stack_t ss = { .ss_sp = alt, .ss_size = sizeof alt, .ss_flags = 0 };
  (void)a;
  sigaltstack(&ss, NULL);
  prctl(ARCH_GET_FS, (long)&base);
  getcontext(&victim_uc);
  if (!victim_done) {
    victim_done = 1;
    victim_ret = run32(THREADS + 1, (unsigned)(uintptr_t)c32_spin, 0, 0, LDT_SEL(12));
  }
  prctl(ARCH_SET_FS, base);
  return NULL;
}
static void victim_landing(void)
{
  prctl(ARCH_SET_FS, tls);
  setcontext(&victim_uc);
}

int main(void)
{
  struct user_desc rd[16];
  pthread_t t[THREADS], v;
  struct sigaction sa;
  long i, sum = 0, l = 0, r;
  int st, pid;

  setvbuf(stdout, NULL, _IONBF, 0);
  prctl(ARCH_GET_FS, (long)&tls);
  check("its data below 4 GB (32-bit code reaches it)",
        (uintptr_t)stack32 < 0x100000000UL && (uintptr_t)c32_add < 0x100000000UL);

  /* the LDT: a 32-bit code segment (0), a block's data segment for each
     thread (1..THREADS+1), a second code segment (12) for the victim */
  r = set_entry(0, 0, 0xFFFFF, 1, 1, 1);
  check("modify_ldt writes a 32-bit code segment", r == 0);
  if (r != 0) {
    printf("compat32: (modify_ldt: %ld) the rest needs it\n", r);
    printf("compat32: %d checks FAILED\n", failed);
    return 1;
  }
  cs32 = LDT_SEL(0);
  for (i = 0; i < THREADS + 2; i++) {
    blocks[i].magic = 0x5a000000u + (uint32_t)i;
    set_entry((unsigned)(1 + i), (unsigned)(uintptr_t)&blocks[i], sizeof blocks[i] - 1, 0, 0, 1);
  }
  set_entry(12, 0, 0xFFFFF, 1, 1, 1);
  memset(rd, 0, sizeof rd);
  r = modify_ldt(0, rd, sizeof rd);
  {
    uint64_t d0;
    memcpy(&d0, rd, sizeof d0);
    check("modify_ldt reads the entries back", r == 13 * 8 && d0 != 0 &&
          ((d0 >> 40) & 0xFF) == 0xFB &&            /* present, DPL 3, code, read, accessed */
          ((d0 >> 52) & 0xF) == 0xD);               /* 4 KB pages, 32-bit, avl */
  }
  {
    struct user_desc d;
    memset(&d, 0, sizeof d);
    d.entry_number = 8192;
    check("an entry past 8191 refused", modify_ldt(0x11, &d, sizeof d) == -EINVAL);
    d.entry_number = 20; d.contents = 3;
    check("a conforming code segment refused", modify_ldt(0x11, &d, sizeof d) == -EINVAL);
    check("a wrong size refused", modify_ldt(0x11, &d, 8) == -EINVAL);
    check("a bad address refused", modify_ldt(0x11, (void *)0xffff800000000000UL, 16) == -EFAULT);
  }

  /* in and out of 32-bit code */
  blocks[0].magic = 1000;
  r = run32(0, (unsigned)(uintptr_t)c32_add, 234, 0, 0);
  check("32-bit code at the LDT's selector, back by a far return", (r >> 32) == 1234 && blocks[0].seen == 1234);
  check("%fs still the 32-bit block's in 64-bit code, until arch_prctl", fs_sel() == LDT_SEL(1));
  fs_back(tls);
  check("arch_prctl's FS: %fs cleared, the TLS back", fs_sel() == 0 && printf("%s", "") == 0);

  /* threads: each its own %fs, all switched and preempted in 32-bit code,
     and signals sent to them there all along (Wine's SuspendThread's way):
     each handled in 64-bit code, resumed in 32-bit code */
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = on_usr1;
  sa.sa_flags = SA_ONSTACK | SA_RESTART;
  sigaction(SIGUSR1, &sa, NULL);
  for (i = 0; i < THREADS; i++) pthread_create(&t[i], NULL, thread, (void *)i);
  {
    long n = 0, k, sent = 0;
    usleep(100000);
    for (n = 0; n < 400; n++) {
      for (k = 0; k < THREADS; k++) if (pthread_kill(t[k], SIGUSR1) == 0) sent++;
      usleep(2000);
    }
    printf("compat32: %ld signals sent to the threads in 32-bit code\n", sent);
  }
  for (i = 0; i < THREADS; i++) { pthread_join(t[i], NULL); sum += bad[i]; l += left[i]; }
  {
    long got = 0;
    for (i = 0; i < THREADS; i++) got += usr1[i];
    printf("compat32: %d threads in 32-bit loops of %u rounds: %ld reads wrong, %ld signals handled\n",
           THREADS, LOOPS, sum, got);
    check("each thread's %fs its own, kept across switches on all processors", sum == 0 && l == 0);
    check("signals in 32-bit code handled, the loops resumed right", got > 0);
  }

  /* a fault in 32-bit code: the handler's context, then 32-bit again */
  /* (handlers on a stack of their own, as Wine's: the 32-bit code's is
     small) */
  {
    static char alt[256 * 1024] __attribute__((aligned(16)));
    stack_t ss = { .ss_sp = alt, .ss_size = sizeof alt, .ss_flags = 0 };
    sigaltstack(&ss, NULL);
  }
  memset(&sa, 0, sizeof sa);
  sa.sa_sigaction = on_ill;
  sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigaction(SIGILL, &sa, NULL);
  blocks[0].magic = 4321;
  r = run32(0, (unsigned)(uintptr_t)c32_ud2, 0, 0, 0);
  fs_back(tls);
  check("ud2 in 32-bit code: a handler", sig_seen == 1);
  check("its context's cs the 32-bit code's", sig_cs == (int)cs32);
  check("its context's fs the 32-bit block's", sig_fs == LDT_SEL(1));
  check("the handler's TLS usable (FS the thread's 64-bit one)", sig_tls_ok);
  check("resumed in 32-bit code, %fs the block's again", (r >> 32) == 4321);

  /* the same, the handler sending it to 64-bit code (Wine's way) */
  sig_mode = 1;
  back_to_64 = (void *)landing;
  getcontext(&main_uc);
  if (!landed) {
    run32(0, (unsigned)(uintptr_t)c32_ud2, 0, 0, 0);
    check("(the handler's change of cs not taken)", 0);
  }
  check("a handler's context to 64-bit code: there", landed == 1 && sig_seen == 2);

  /* a code segment taken away under a running 32-bit thread */
  memset(&sa, 0, sizeof sa);
  sa.sa_sigaction = on_segv;
  sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigaction(SIGSEGV, &sa, NULL);
  back_to_64 = (void *)victim_landing;
  pthread_create(&v, NULL, victim, NULL);
  usleep(300000);
  {
    struct user_desc d;
    memset(&d, 0, sizeof d);
    d.entry_number = 12; d.read_exec_only = 1; d.seg_not_present = 1;     /* Linux's empty entry */
    check("its code segment cleared while it runs", modify_ldt(0x11, &d, sizeof d) == 0);
  }
  for (i = 0; i < 50 && !victim_fault; i++) usleep(20000);
  pthread_join(v, NULL);
  check("that thread's own fault (the kernel going on), handled", victim_fault >= 1);

  /* a fork's child: the same LDT */
  pid = fork();
  if (pid == 0) {
    blocks[0].magic = 50;
    r = run32(0, (unsigned)(uintptr_t)c32_add, 7, 0, 0);
    fs_back(tls);
    _exit((r >> 32) == 57 ? 7 : 8);
  }
  check("a fork's child has the LDT", pid > 0 && waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 7);

  printf(failed ? "compat32: %d checks FAILED\n" : "compat32: all checks passed\n", failed);
  return failed != 0;
}
#else
int main(void) { printf("compat32: x86-64 only\n"); return 0; }
#endif
