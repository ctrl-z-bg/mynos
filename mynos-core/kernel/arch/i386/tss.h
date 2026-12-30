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

#ifndef __TSS_H__
#define __TSS_H__

#include "global.h"

/* the largest floating-point state a thread keeps: XSAVE's standard form
   with x87, SSE, AVX and AVX-512 (softtaskswitch.c) */
#define FPU_AREA_SIZE 2688

typedef struct {
  /* i80386 TSS */
  
  uint32_t backlink;
  uint32_t esp0;
  uint32_t ss0;
  uint32_t esp1;
  uint32_t ss1;
  uint32_t esp2;
  uint32_t ss2;
  uint32_t **pgdir;
  uint32_t eip;
  uint32_t eflags;
  uint32_t eax;
  uint32_t ecx;
  uint32_t edx;
  uint32_t ebx;
  uint32_t esp;
  uint32_t ebp;
  uint32_t esi;
  uint32_t edi;
  uint32_t es;
  uint32_t cs;
  uint32_t ss;
  uint32_t ds;
  uint32_t fs;
  uint32_t gs;
  uint32_t ldt;
  uint32_t io_bitmap_offset;
  
  /* End of i386 TSS.  */

  pid_t pid;

  uint32_t justForked;

  // SEM
  int privSem;
  // end SEM

  void * next, * prev;

  int32_t lastChannel;  // last channel assigned by connectToPort

  uint32_t timeToWake;

  // in which queue I am
  void * queue;

  // thread-local storage segment, set by set_thread_area (Linux syscall 243)
  // and loaded into the GDT_TLS_INDEX descriptor on every context switch
  uint32_t tls_base;
  uint32_t tls_limit;
  uint32_t tls_pages;   // limit in 4K units

  // kernel stack of a thread made by __OS_threadCreate (0 for the first
  // thread, whose stack is in the process's top area), kept for reuse
  uint32_t kstack;

  // Linux thread id (gettid): the pid for a process's first thread; and
  // the address cleared and woken (futex) when the thread exits
  // (CLONE_CHILD_CLEARTID, set_tid_address)
  int32_t tid;
  int32_t * clearTid;

  /* the floating-point state, saved when the thread is switched out
     (softtaskswitch.c): XSAVE's (x87, SSE, AVX, AVX-512: at most 2688
     bytes in its standard form, mynos-gyzz.18) where the processor has
     it, else FXSAVE's 512 bytes; 64-byte aligned inside the array.
     fpu_valid 0: none saved yet, the thread starts from a clean state */
  uint32_t fpu_valid;
  ubyte_t fpu_area[FPU_AREA_SIZE + 64];

  /* a semaphore's lock handed to this thread by the V that woke it (its
     index + 1; 0: none): the thread takes the semaphore and frees the
     lock when it runs. If it ends before (killed), endProcess frees it
     (__OS_sem_threadEnded). Last: the fields above have offsets that
     assembly knows */
  int semHeld;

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
  /* the program's stack pointer as its last system call came in (entry.c:
     i386 has no frame of every register there; arch_user_sp) */
  vaddr_t userSp;
  /* a receive a signal may end (ipc.c, MYNOS_IPC_INTR): the channel's end it
     waits at (NULL: none) and that channel's id (the end looked at through
     it: freed meanwhile, it is not); 1 once a signal ended that wait; 1 once
     libmynos said it holds one sent to the thread (MYNOS_FAULTS_HELD), till
     such a receive begins */
  void * recvIntrAt;
  int32_t recvIntrCh;
  int recvIntr, sigHeld;
} tss_t;

/* a thread's address space: its page directory, physical */
#define THREAD_SPACE(T)        ((paddr_t)(T)->pgdir)
#define THREAD_SET_SPACE(T, P) ((T)->pgdir = (uint32_t **)(P))

#endif
