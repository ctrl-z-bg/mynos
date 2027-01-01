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

#include "trace.h"
#include "mem/mem.h"
#include "global.h"
#include "video.h"
#include "syscalls.h"
#include "pic.h"
#include "pit.h"
#include "irq.h"
#include "services.h"
#include "stats.h"
#include "time.h"
#include "process.h"
#include "mynos.h"
#include "ipc/channel.h"


void _mynos_syscalls_trap_TRAP();
/* the entry, by number: arch/i386/entry.c */



/* unknown native system call: report it and fail the call */
int32_t _mynos_syscall_WRONGSYSCALL(uint32_t syscall_id) {
  printk("MyNOS syscall ");
  print_uint(syscall_id);
  printk(" doesn't exist (process ");
  print_uint(CURRPID);
  printk(")\n");
  return MYNOS_ERR_INVALID;
}

/* sleep for at least usec microseconds (mynos_setTimer / mynos_sleep).
   It used to only store a wake-up time nobody read, in the wrong unit. */
/* spawn (30): start a new process, child of the caller, from an ELF image
   in the caller's memory, with arguments and environment (NULL-terminated
   vectors, either may be NULL), 256 KB of them in all at most
   (initstack.h). Returns the pid or a MYNOS_ERR_* code. */
int _mynos_syscall_spawn(uint32_t * elf, uint32_t len, char ** argv,
			 char ** envp, uint32_t privileges) {
  if (!__mem_userArea(elf, len)) return MYNOS_ERR_INVALID;
  /* a child gets at most its parent's privileges */
  if (privileges & ~processTable[currProcess]->privileges)
    return MYNOS_ERR_DENY;
  return createProcess(elf, len, argv, envp, CURRPID, privileges, 1);
}

/* channelPeer (26): the pid of the process at the other end of one of the
   caller's channels (doc/decisions/identity-and-permissions.md); an error
   if the channel is not the caller's, or the other end freed it */
int _mynos_syscall_channelPeer(int32_t c) {
  unichannel_t * other = getMyWriteChannel(c);
  if (other == NULL || getMyReadChannel(c) == NULL) return MYNOS_ERR_INVALID;
  if (other->receiver < 0) return MYNOS_ERR_BROKEN;
  return other->receiver;
}

/* mapPhysical (28): npages of a device's memory (not RAM: a frame
   buffer) from physical address phys, mapped into the caller: their
   address. Drivers only (the io privilege). npages' top bit: write-
   combining where the processor has it (a framebuffer: x86-64's PAT;
   mynos-gx3x.1), else as without it */
long _mynos_syscall_mapPhysical(paddr_t phys, uint32_t npages) {
  void * a;
  if (!(processTable[currProcess]->privileges & MYNOS_PRIV_IO))
    return MYNOS_ERR_DENY;
  if (npages & 0x80000000u) a = __OS_mapPhysicalWC(phys, npages & 0x7FFFFFFFu);
  else a = __OS_mapPhysical(phys, npages);
  return a ? (long)a : MYNOS_ERR_INVALID;
}

/* dmaArea (29): the DMA area (mem.c: 64 KB below 16 MB, for ISA DMA).
   what 0: mapped into the caller, its address; 1: its physical address,
   which the driver gives the DMA controller. Drivers only (the io
   privilege); MYNOS_ERR_INVALID if the boot found no place for it. */
long _mynos_syscall_dmaArea(uint32_t what) {
  void * a;
  if (!(processTable[currProcess]->privileges & MYNOS_PRIV_IO))
    return MYNOS_ERR_DENY;
  if (__dma_area == 0) return MYNOS_ERR_INVALID;
  if (what == 1) return (long)__dma_area;
  a = __OS_mapDmaArea();
  return a ? (long)a : MYNOS_ERR_FULL;
}

/* ramdisk (40): the RAM disk (the boot's ".RAMDISK" module: memrofs's
   files), mapped read-only into the caller. what 0: its address (asked
   again, the same mapping); 1: its length in bytes. Drivers only (the io
   privilege: memrofsd); MYNOS_ERR_INVALID without one, MYNOS_ERR_FULL if
   the caller has no room for it. No other process has it mapped
   (doc/decisions/program-memory.md). */
#ifdef RAMDISK
extern uint32_t ramdisk_len, ramdisk_present;
#endif
long _mynos_syscall_ramdisk(uint32_t what) {
  if (!(processTable[currProcess]->privileges & MYNOS_PRIV_IO))
    return MYNOS_ERR_DENY;
#ifdef RAMDISK
  if (!ramdisk_present) return MYNOS_ERR_INVALID;
  if (what == 1) return (long)ramdisk_len;
  {
    vaddr_t a = __OS_mapRamdisk();
    return a ? (long)a : MYNOS_ERR_FULL;
  }
#else
  return MYNOS_ERR_INVALID;
#endif
}

/* dmaAlloc (39): npages (1 to 4096, 16 MB) of RAM, physically contiguous and
   zeroed, mapped into the caller, for a device that reads and writes
   memory by itself (virtio's queues and buffers): their address, and in
   *phys their physical address, which the driver gives the device.
   MYNOS_DMA_UNCACHED in npages: mapped non-cacheable (a device that does
   not see the processor's caches and shares structures with it, written
   by both: a Pi's VideoCore); elsewhere than on AArch64, as usual.
   MYNOS_DMA_SCATTERED: not in one piece, up to 16384 pages (64 MB) from
   anywhere, each one's physical address in phys[] (a device with page
   tables of its own, a GPU: memory long in use has pages, not pieces).
   Drivers only (the io privilege). The process's mapping is the pages'
   only reference: they are freed when it ends. */
long _mynos_syscall_dmaAlloc(uint32_t npages, paddr_t * phys) {
  paddr_t p;
  void * a;
  int uncached = (npages & MYNOS_DMA_UNCACHED) != 0, scattered = (npages & MYNOS_DMA_SCATTERED) != 0;
  uint32_t i;
  npages &= ~(uint32_t)(MYNOS_DMA_UNCACHED | MYNOS_DMA_SCATTERED);
  if (!(processTable[currProcess]->privileges & MYNOS_PRIV_IO))
    return MYNOS_ERR_DENY;
  if (npages == 0 || npages > (scattered ? 16384 : 4096) ||
      !__mem_userArea(phys, (scattered ? npages : 1) * sizeof *phys))
    return MYNOS_ERR_INVALID;
  a = __OS_allocDma(npages, uncached, scattered);
  if (a == NULL) return MYNOS_ERR_FULL;
  for (i = 0; i < (scattered ? npages : 1); i++) {
    p = ARCH_BUS_ADDR(PTE_FRAME(*arch_pte((vaddr_t)a + i * PAGE_SIZE)));   /* as the device sees it */
    if (copy_to_user(&phys[i], &p, sizeof p) < 0) {
      __OS_releasePages(a, npages, 1, 0);
      return MYNOS_ERR_INVALID;
    }
  }
  return (long)a;
}

/* processInfo (27): a process's privileges, with MYNOS_PROC_ALIVE while
   it runs (and MYNOS_PROC_STOPPED if it is stopped: signal, 46); MYNOS_ERR_INVALID if there is no such pid (it ended and was
   collected, or never was) */
int _mynos_syscall_processInfo(pid_t pid) {
  process_descriptor_t * p = proc(pid);
  if (p == NULL) return MYNOS_ERR_INVALID;
  return (int)(p->privileges & 0xFF) | (p->isAlive ? MYNOS_PROC_ALIVE : 0) |
    (p->isAlive && p->stopped ? MYNOS_PROC_STOPPED : 0) |
    (p->isAlive && ((p->sigHandled | p->sigIgnored) & (1u << SIGINT)) ? MYNOS_PROC_SIGINT : 0);
}

/* log (31): write a message of a program to the kernel log (the log port,
   and the screen only while kernel messages are shown there) */
int _mynos_syscall_log(const char * s, uint32_t len) {
  uint32_t i;
  if (len > 1024) len = 1024;
  if (!__mem_userArea(s, len)) return MYNOS_ERR_INVALID;
  for (i = 0; i < len; i++)
    print_char(s[i]);
  return 0;
}

int32_t _mynos_syscall_setTimer(ulong32_t usec) {
  time_sleepUsec(usec);
  return 0;
}

/* enableIrq (100), disableIrq (101): the caller's own lines only */
int _mynos_syscall_enableIrq(ushort16_t n) {
  if (!__OS_irq_valid(n)) return MYNOS_ERR_INVALID;
  if (!__OS_irq_owns(n, CURRPID)) return MYNOS_ERR_DENY;
  __OS_irq_enable(n, CURRPID);         /* (a shared line: once all have) */
  return 0;
}

int _mynos_syscall_disableIrq(ushort16_t n) {
  if (!__OS_irq_valid(n)) return MYNOS_ERR_INVALID;
  if (!__OS_irq_owns(n, CURRPID)) return MYNOS_ERR_DENY;
  disable_irq(n);
  return 0;
}

#if defined(__i386__) || defined(__x86_64__)
/* pciConfig (103): a register of PCI's configuration space read (op 0,
   the value) or written (op 1; op 2 one byte, op 3 two, the register's
   others not written again: a firmware's AML writes a byte, as Linux's
   drivers do), at a configuration address (bit 31 set, bus, device,
   function, register: the 0xCF8 port's). Two port accesses,
   the address then the data: done by drivers themselves, another driver
   could put its own address in between. At boot displayd, netd, vblkd
   and consoled all look for their devices: with four processors under
   KVM, displayd found no VGA. Here, in a call (interrupts off, the big
   lock), nobody comes in between. The io privilege only. */
int32_t _mynos_syscall_pciConfig(uint32_t op, uint32_t address, uint32_t value) {
  if (!(processTable[currProcess]->privileges & MYNOS_PRIV_IO))
    return MYNOS_ERR_DENY;
  uint16_t data = (uint16_t)(0xCFC + (address & 3));
  address = 0x80000000u | (address & 0x00FFFFFCu);
  __asm__ volatile ("outl %0, %w1" : : "a"(address), "Nd"((uint16_t)0xCF8));
  if (op == 1) {
    __asm__ volatile ("outl %0, %w1" : : "a"(value), "Nd"((uint16_t)0xCFC));
    return 0;
  }
  if (op == 2) {
    __asm__ volatile ("outb %b0, %w1" : : "a"((uint8_t)value), "Nd"(data));
    return 0;
  }
  if (op == 3) {
    __asm__ volatile ("outw %w0, %w1" : : "a"((uint16_t)value), "Nd"((uint16_t)(data & ~1u)));
    return 0;
  }
  __asm__ volatile ("inl %w1, %0" : "=a"(value) : "Nd"((uint16_t)0xCFC));
  return (int32_t)value;
}
#endif


