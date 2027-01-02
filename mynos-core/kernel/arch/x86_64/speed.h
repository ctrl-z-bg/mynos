/* MyNOS on x86-64: the processors' clock (speed.c; mynos-sx86) */
#ifndef X86_64_SPEED_H
#define X86_64_SPEED_H

/* "nohwp", "nodeep" on the kernel's line */
extern int x86_option_nohwp, x86_option_nodeep;

void x86_speed_init(int n);       /* processor n's own, on it */
void x86_speed_say(int n);        /* what it measured, on the line begun */
void x86_idle_say(void);
void x86_idle(int n);             /* its idle loop, one turn; interrupts off after */

#endif
