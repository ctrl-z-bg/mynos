/*
 * letters: the tutorial's first program (step 6). It writes its letter,
 * the first of its argument (letters A, letters B), on the log port, the
 * second serial port, a few hundred times, then spins for ever.
 *
 * No system calls yet, and no C library: the kernel starts modules with
 * the right to use the I/O ports (MYNOS_PRIV_IO: IOPL 3 in EFLAGS), so
 * the program writes on the port itself, as the kernel's stubs do.
 *
 * build: -ffreestanding -nostdlib
 */

#define COM2 0x2F8

static void put(char c) {
  unsigned char status;
  do __asm__ volatile("inb %1, %0" : "=a"(status) : "Nd"((unsigned short)(COM2 + 5)));
  while (!(status & 0x20));                 /* the transmitter is empty */
  __asm__ volatile("outb %0, %1" : : "a"(c), "Nd"((unsigned short)COM2));
}

/* the stack the kernel built (process.c, buildInitialStack), as Linux
   does: argc, then argv's pointers, then a NULL, then the environment */
void letters(unsigned int * sp) {
  int argc = sp[0];
  char ** argv = (char **)(sp + 1);
  char letter = argc > 1 ? argv[1][0] : '?';
  int i;
  volatile int j;

  for (i = 0; i < 400; i++) {
    put(letter);
    for (j = 0; j < 100000; j++)            /* some work: about 1/3 ms */
      ;
  }
  for (;;)                                  /* no exit without system calls */
    ;
}

/* the entry point: the kernel jumps here with esp on argc */
__asm__(".globl _start\n"
        "_start:\n"
        "  pushl %esp\n"
        "  call letters\n");
