/* MyNOS on x86-64: the processors' clock (speed.c; mynos-sx86) */
#ifndef X86_64_SPEED_H
#define X86_64_SPEED_H

#include "global.h"

extern int x86_option_deepidle;   /* "deepidle" on the kernel's line */

/* each processor's own; [first]: processor 0's, which measures and says */
void x86_speed_init(int first);
/* this processor's clock in MHz, working for 10 ms (0: not known); said */
uint32_t x86_speed_mhz(void);
void x86_speed_say(const char * when, uint32_t mhz);
/* interrupts on, the next one waited for */
void x86_idle(void);

#endif
