#ifndef __FAULT_H__
#define __FAULT_H__

/* faults handed to the program (fault.c) */

#include "global.h"
#include "idt.h"

/* what happened (mynos.h's MYNOS_FAULT_...) */
#define FAULT_NOTHING_THERE 1
#define FAULT_NOT_ALLOWED   2
#define FAULT_PROTECTION    3
#define FAULT_INSTRUCTION   4
#define FAULT_ARITHMETIC    5
#define FAULT_TRAP          6
#define FAULT_ALIGNMENT     7
#define FAULT_SIGNAL        8   /* not a fault: a signal sent to the thread
                                   (number), by error's pid */

/* the program's side of it: mynos.h's struct mynos_fault */
struct fault_record {
  uint32_t what, number, error, pad;
  vaddr_t addr;
  vaddr_t pad2;
  struct frame regs;
};

vaddr_t fault_hand(struct frame * f, uint32_t what, uint32_t number, uint32_t error, vaddr_t addr);
long fault_call(struct frame * f, uint32_t op, vaddr_t a, vaddr_t b);

/* a signal to one thread of a process (tgkill): -errno as Linux's */
long fault_signal_thread(pid_t pid, pid_t tid, int sig);
/* the way back to the program (f a process's frame): a signal sent to this
   thread handed to it there */
void fault_divert(struct frame * f);
#endif
