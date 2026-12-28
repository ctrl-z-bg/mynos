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
 * A thread on AArch64 (doc/decisions/aarch64.md), as on x86-64: the name
 * stays tss_t, which generic code knows; the registers live on the
 * thread's kernel stack, and the context switch keeps only its stack
 * pointer here. cr3 is its TTBR0 (MyNOS's physical address of its top
 * table), fs_base its TLS (TPIDR_EL0), the FPU area its 32 SIMD registers
 * and FPCR/FPSR.
 */

#ifndef __TSS_H__
#define __TSS_H__

#include "global.h"

typedef struct {
  /* the architecture's: offsets known by entry.asm */
  uint64_t rsp;          /* 0: the kernel stack pointer when switched out */
  uint64_t rsp0;         /* 8: the top of its kernel stack */
  uint64_t cr3;          /* 16: its address space (the top table) */
  uint64_t fs_base;      /* 24: its TLS (arch_prctl) */

  pid_t pid;
  uint32_t justForked;
  int privSem;
  void * next, * prev;
  int32_t lastChannel;
  uint32_t timeToWake;
  void * queue;

  /* kernel stack of a thread made by __OS_threadCreate (0: the first
     thread's, in the process's top area), kept for reuse */
  vaddr_t kstack;

  int32_t tid;
  int32_t * clearTid;

  uint32_t fpu_valid;
  /* the 32 Q registers, FPCR and FPSR (528 bytes), 16-aligned inside */
  ubyte_t fpu_area[512 + 16 + 16];

  int semHeld;

  /* its ways into the kernel when switched out (smp.c's big lock): a
     new thread's first is 1, which trap_return ends */
  uint32_t kdepth;

  /* the counters' (kstat.h, sched.c): when it was made ready, by which
     processor; the processor that ran it last (+ 1; 0: none yet) */
  uint64_t ks_ready;
  uint32_t ks_waker, ks_last_cpu, ks_kind;
  /* its processor time: the timer ticks that found it running, counted
     where its process's are (cpuTicks); and the name it gave itself
     (native call 42), "" if none (mynos-85zk.5) */
  uint32_t cpuTicks;
  char name[16];

  /* its stack for the faults handed to the program, and its size (0: its
     own; fault.c) */
  vaddr_t faultStack, faultStackSize;
  /* signals sent to this thread, to be handed to it as fault records at its
     next way back to the program, and who sent the last (fault.c) */
  uint32_t sigDivert;
  pid_t sigDivertFrom;
  /* 1: its futex wait was ended by one of them (lthreads.c: -EINTR) */
  int futexIntr;
  /* the last signal record handed to it, while it may still be handling it
     (0: none; fault.c, fault_handling), and its stack pointer as its futex
     wait, or a receive a signal may end, began (lthreads.c, ipc.c) */
  vaddr_t sigRecordAt, futexUserSp;
  /* a receive a signal may end (ipc.c, MYNOS_IPC_INTR): the channel's end it
     waits at (NULL: none) and that channel's id (the end looked at through
     it: freed meanwhile, it is not); 1 once a signal ended that wait; 1 once
     libmynos said it holds one sent to the thread (MYNOS_FAULTS_HELD), till
     such a receive begins */
  void * recvIntrAt;
  int32_t recvIntrCh;
  int recvIntr, sigHeld;
} tss_t;

#define THREAD_SPACE(T)        ((paddr_t)(T)->cr3)
#define THREAD_SET_SPACE(T, P) ((T)->cr3 = (P))

#endif
