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
 * getcontext, setcontext, makecontext, swapcontext: musl declares them
 * (ucontext.h) and has none (QEMU's coroutines were patched for it,
 * mynos-og8d). A switch of stack and registers in the program, no call of
 * the kernel's: those a function keeps for its caller, those makecontext's
 * function gets its arguments in, and the floating point's modes. The
 * signals' mask is not switched. The offsets are of musl's ucontext_t,
 * checked below.
 */

#define _GNU_SOURCE
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <ucontext.h>

#define AT(field, offset) \
  _Static_assert(offsetof(ucontext_t, field) == offset, #field)

/* where a context's function returns to: uc_link's context, or the end
   (global: as a local one, AArch64's assembler named it by the section and
   an offset, which the linker dropped from its GOT) */
void __mynos_context_end(void);

/* C's part of it */
__attribute__((used, noreturn, visibility("hidden")))
void __mynos_context_over(ucontext_t * link)
{
  if (link) setcontext(link);
  exit(0);
}

#if defined(__x86_64__)

AT(uc_mcontext, 40);
AT(__fpregs_mem, 424);
/* gregs, from 40: r8 r9 r10 r11 r12 r13 r14 r15 rdi rsi rbp rbx rdx rax rcx
   rsp rip */
__asm__(
  ".text\n"
  ".global getcontext\n.type getcontext,@function\ngetcontext:\n"
  "  call 1f\n  xor %eax,%eax\n  ret\n"
  /* rdi: where to save; the caller's caller is who asked */
  "1: mov %r12,72(%rdi)\n  mov %r13,80(%rdi)\n  mov %r14,88(%rdi)\n  mov %r15,96(%rdi)\n"
  "  mov %rbp,120(%rdi)\n  mov %rbx,128(%rdi)\n"
  "  lea 16(%rsp),%rax\n  mov %rax,160(%rdi)\n"
  "  mov 8(%rsp),%rax\n  mov %rax,168(%rdi)\n"
  "  fnstcw 424(%rdi)\n  stmxcsr 428(%rdi)\n  ret\n"
  ".size getcontext,.-getcontext\n"
  ".global swapcontext\n.type swapcontext,@function\nswapcontext:\n"
  "  call 1b\n  mov %rsi,%rdi\n"            /* and on into setcontext */
  ".global setcontext\n.type setcontext,@function\nsetcontext:\n"
  "  fldcw 424(%rdi)\n  ldmxcsr 428(%rdi)\n"
  "  mov 72(%rdi),%r12\n  mov 80(%rdi),%r13\n  mov 88(%rdi),%r14\n  mov 96(%rdi),%r15\n"
  "  mov 120(%rdi),%rbp\n  mov 128(%rdi),%rbx\n  mov 160(%rdi),%rsp\n"
  "  mov 168(%rdi),%r11\n"
  "  mov 40(%rdi),%r8\n  mov 48(%rdi),%r9\n  mov 112(%rdi),%rsi\n"
  "  mov 136(%rdi),%rdx\n  mov 152(%rdi),%rcx\n  mov 104(%rdi),%rdi\n"
  "  xor %eax,%eax\n  jmp *%r11\n"
  ".size setcontext,.-setcontext\n"
  ".global __mynos_context_end\n.hidden __mynos_context_end\n__mynos_context_end:\n"
  "  mov %rbx,%rdi\n  and $-16,%rsp\n  call __mynos_context_over\n  hlt\n");

void makecontext(ucontext_t * u, void (*f)(void), int argc, ...)
{
  static const int in[6] = { 8, 9, 12, 14, 0, 1 };      /* rdi rsi rdx rcx r8 r9 */
  int i, more = argc > 6 ? argc - 6 : 0;
  uintptr_t * sp = (uintptr_t *)(((uintptr_t)u->uc_stack.ss_sp + u->uc_stack.ss_size
                                  - more * sizeof(uintptr_t)) & ~(uintptr_t)15);
  va_list ap;
  va_start(ap, argc);
  for (i = 0; i < argc; i++) {
    uintptr_t v = va_arg(ap, uintptr_t);
    if (i < 6) u->uc_mcontext.gregs[in[i]] = v;
    else sp[i - 6] = v;
  }
  va_end(ap);
  *--sp = (uintptr_t)__mynos_context_end;
  u->uc_mcontext.gregs[11] = (uintptr_t)u->uc_link;     /* rbx */
  u->uc_mcontext.gregs[10] = 0;                         /* rbp: a trace ends */
  u->uc_mcontext.gregs[15] = (uintptr_t)sp;
  u->uc_mcontext.gregs[16] = (uintptr_t)f;
}

#elif defined(__i386__)

AT(uc_mcontext, 20);
AT(__fpregs_mem, 236);
/* gregs, from 20: gs fs es ds edi esi ebp esp ebx edx ecx eax trapno err eip */
__asm__(
  ".text\n"
  ".global getcontext\n.type getcontext,@function\ngetcontext:\n"
  "  mov 4(%esp),%eax\n  call 1f\n  xor %eax,%eax\n  ret\n"
  "1: mov %edi,36(%eax)\n  mov %esi,40(%eax)\n  mov %ebp,44(%eax)\n  mov %ebx,52(%eax)\n"
  "  lea 8(%esp),%ecx\n  mov %ecx,48(%eax)\n"
  "  mov 4(%esp),%ecx\n  mov %ecx,76(%eax)\n"
  "  fnstcw 236(%eax)\n  ret\n"
  ".size getcontext,.-getcontext\n"
  ".global swapcontext\n.type swapcontext,@function\nswapcontext:\n"
  "  mov 4(%esp),%eax\n  call 1b\n  mov 8(%esp),%eax\n  jmp 2f\n"
  ".size swapcontext,.-swapcontext\n"
  ".global setcontext\n.type setcontext,@function\nsetcontext:\n"
  "  mov 4(%esp),%eax\n"
  "2: fldcw 236(%eax)\n"
  "  mov 36(%eax),%edi\n  mov 40(%eax),%esi\n  mov 44(%eax),%ebp\n  mov 52(%eax),%ebx\n"
  "  mov 48(%eax),%esp\n  mov 76(%eax),%ecx\n  xor %eax,%eax\n  jmp *%ecx\n"
  ".size setcontext,.-setcontext\n"
  ".global __mynos_context_end\n.hidden __mynos_context_end\n__mynos_context_end:\n"
  "  and $-16,%esp\n  sub $12,%esp\n  push %ebx\n  call __mynos_context_over\n  hlt\n");

void makecontext(ucontext_t * u, void (*f)(void), int argc, ...)
{
  int i;
  uintptr_t * sp = (uintptr_t *)(((uintptr_t)u->uc_stack.ss_sp + u->uc_stack.ss_size
                                  - argc * sizeof(uintptr_t)) & ~(uintptr_t)15);
  va_list ap;
  va_start(ap, argc);
  for (i = 0; i < argc; i++) sp[i] = va_arg(ap, uintptr_t);
  va_end(ap);
  *--sp = (uintptr_t)__mynos_context_end;
  u->uc_mcontext.gregs[8] = (uintptr_t)u->uc_link;      /* ebx */
  u->uc_mcontext.gregs[6] = 0;                          /* ebp */
  u->uc_mcontext.gregs[7] = (uintptr_t)sp;
  u->uc_mcontext.gregs[14] = (uintptr_t)f;
}

#elif defined(__aarch64__)

AT(uc_mcontext, 176);
AT(uc_mcontext.regs, 184);
AT(uc_mcontext.sp, 432);
AT(uc_mcontext.pc, 440);
AT(uc_mcontext.__reserved, 464);
/* d8-d15, fpcr: in __reserved, 464 on */
__asm__(
  ".text\n"
  ".global getcontext\n.type getcontext,%function\ngetcontext:\n"
  "  mov x9, x30\n  bl 1f\n  mov x30, x9\n  mov x0, #0\n  ret\n"
  /* x0: where to save; x9: who asked, its return address */
  "1: add x10, x0, #184\n  str xzr, [x10]\n"      /* (x0: 0 when it is come back to) */
  "  stp x19, x20, [x10, #152]\n  stp x21, x22, [x10, #168]\n  stp x23, x24, [x10, #184]\n"
  "  stp x25, x26, [x10, #200]\n  stp x27, x28, [x10, #216]\n  stp x29, x9, [x10, #232]\n"
  "  mov x11, sp\n  str x11, [x0, #432]\n  str x9, [x0, #440]\n"
  "  add x10, x0, #464\n"
  "  stp d8, d9, [x10]\n  stp d10, d11, [x10, #16]\n  stp d12, d13, [x10, #32]\n"
  "  stp d14, d15, [x10, #48]\n  mrs x11, fpcr\n  str x11, [x10, #64]\n  ret\n"
  ".size getcontext,.-getcontext\n"
  ".global swapcontext\n.type swapcontext,%function\nswapcontext:\n"
  "  mov x9, x30\n  bl 1b\n  mov x0, x1\n"
  ".global setcontext\n.type setcontext,%function\nsetcontext:\n"
  "  add x10, x0, #464\n"
  "  ldp d8, d9, [x10]\n  ldp d10, d11, [x10, #16]\n  ldp d12, d13, [x10, #32]\n"
  "  ldp d14, d15, [x10, #48]\n  ldr x11, [x10, #64]\n  msr fpcr, x11\n"
  "  add x10, x0, #184\n"
  "  ldp x19, x20, [x10, #152]\n  ldp x21, x22, [x10, #168]\n  ldp x23, x24, [x10, #184]\n"
  "  ldp x25, x26, [x10, #200]\n  ldp x27, x28, [x10, #216]\n  ldp x29, x30, [x10, #232]\n"
  "  ldr x11, [x0, #432]\n  mov sp, x11\n  ldr x16, [x0, #440]\n"
  "  ldp x2, x3, [x10, #16]\n  ldp x4, x5, [x10, #32]\n  ldp x6, x7, [x10, #48]\n"
  "  ldp x0, x1, [x10]\n  br x16\n"
  ".size setcontext,.-setcontext\n"
  ".global __mynos_context_end\n.hidden __mynos_context_end\n__mynos_context_end:\n"
  "  mov x0, x19\n  bl __mynos_context_over\n  brk #0\n");

void makecontext(ucontext_t * u, void (*f)(void), int argc, ...)
{
  int i, more = argc > 8 ? argc - 8 : 0;
  uintptr_t * sp = (uintptr_t *)(((uintptr_t)u->uc_stack.ss_sp + u->uc_stack.ss_size
                                  - more * sizeof(uintptr_t)) & ~(uintptr_t)15);
  va_list ap;
  va_start(ap, argc);
  for (i = 0; i < argc; i++) {
    uintptr_t v = va_arg(ap, uintptr_t);
    if (i < 8) u->uc_mcontext.regs[i] = v;
    else sp[i - 8] = v;
  }
  va_end(ap);
  u->uc_mcontext.regs[19] = (uintptr_t)u->uc_link;
  u->uc_mcontext.regs[29] = 0;
  u->uc_mcontext.regs[30] = (uintptr_t)__mynos_context_end;
  u->uc_mcontext.sp = (uintptr_t)sp;
  u->uc_mcontext.pc = (uintptr_t)f;
}

#endif
