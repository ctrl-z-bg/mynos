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
 * Linux's calls as library functions (man 3, not man 2): MyNOS is a
 * microkernel, its kernel the mechanism only; what a Linux program asks
 * of a Linux kernel and MyNOS's can answer with what it already offers is
 * answered here, in the program, over MyNOS's native calls (mynos-85zk.2.2).
 *
 * These replace musl's functions of the same names at link time, as
 * stdio.c's do: the programs' link names __mynos_linux_calls with -u
 * (mynos.mk), so the linker takes this object from libmynos, which comes
 * before the C library, and musl's own (which would make the Linux call)
 * are never linked. musl itself is unchanged.
 */

#define _GNU_SOURCE
#include <stdarg.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>
#include <unistd.h>
#include <sys/syscall.h>
#include <sys/ioctl.h>
#include <pthread.h>
#include <sched.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <sys/sendfile.h>
#include <sys/sysinfo.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <grp.h>
#include <elf.h>
#include <limits.h>
#include <stddef.h>
#include <stdint.h>
#include <mynos.h>
#include "syscall.h"
#include "own_alloc.h"

/* (the symbol the programs' link names: this object, whole) */
/* (its value: the native generation the program is built for, which
   tools/pkg-build-native.sh looks for in each native package's programs;
   pkg/pkgdb.ml's, tools/pkg-generation.sh. Named by the link's -u, it is in
   every program, whatever --gc-sections and strip take away. 2.1: the
   hierarchy without /disk, and libmynos's mount table, mynos-ewyy.10) */
const char __mynos_linux_calls[] = "MyNOS native generation 2.1";

/* Calls that functions of musl's make for the program: realpath a readlink,
   wordexp an execve. libmynos has been searched by the time the linker meets
   them in the C library, and a program that names none of them itself got
   musl's own, Linux's calls that nobody answers. Named here, the objects
   that have them are taken with this one; what a program does not reach is
   left out again (--gc-sections: nothing names this table). Not socket: its
   object has a constructor, which nothing leaves out, 21 KB in each program;
   syslog and getpwnam find nobody here either way (mynos-hrgj);
   if_nametoindex and its kind are socket's, netd's interfaces
   (mynos-m3mx.22) */
static const void * const for_the_c_library[] __attribute__((used)) = {
  (const void *)readlink, (const void *)execve, (const void *)setuid,
};

/* ---- a file in memory, for musl: time zones, locales, catalogs ---- */

/* (musl's opens and closes it with Linux's calls themselves, not with
   functions that could be ours: TZ=:/a/file was UTC. Read into memory of its
   own: they are small, and a mapped file wants the pager's service. musl
   gives it back with munmap) */
const unsigned char * __map_file(const char * path, size_t * size)
{
  struct stat st;
  unsigned char * p = MAP_FAILED;
  size_t n = 0;
  ssize_t r = 0;
  int fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
  if (fd < 0) return NULL;
  if (fstat(fd, &st) == 0 && st.st_size > 0)
    p = mmap(NULL, st.st_size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (p != MAP_FAILED) {
    while (n < (size_t)st.st_size && (r = read(fd, p + n, st.st_size - n)) > 0) n += r;
    if (n < (size_t)st.st_size) { munmap(p, st.st_size); p = MAP_FAILED; }
  }
  close(fd);
  if (p == MAP_FAILED) return NULL;
  *size = n;
  return p;
}

/* ---- sysinfo: the memory, the processes, the time since boot ---- */

#define MAXPROC 256

/* the RAM's pages (the kernel's statistics, pid 0), those the processes
   hold (each one's in memory), the processes, the seconds since boot.
   Free memory is the RAM less the processes' pages: the kernel's own (its
   heap, the page tables) are not counted, so it is a little more than the
   kernel would say. No load averages, no swap (the external pager's disk
   is a file's, not swap), no high memory; mem_unit: a page. musl's
   sysconf reads it (_SC_PHYS_PAGES, _SC_AVPHYS_PAGES) through __lsysinfo */
int __lsysinfo(struct sysinfo * info)
{
  static mynos_process_t procs[MAXPROC];
  unsigned int st[6], used = 0;
  int n, i;
  if (mynos_procstat(0, st) < 0) { errno = EINVAL; return -1; }
  n = mynos_processes(procs, MAXPROC);
  if (n < 0) n = 0;
  for (i = 0; i < n; i++) {
    unsigned int p[6];
    if (procs[i].pid > 0 && mynos_procstat(procs[i].pid, p) == 0) used += p[3];
  }
  memset(info, 0, sizeof *info);
  info->uptime = st[5] / 100;            /* (ticks of 10 ms) */
  info->totalram = st[3];
  info->freeram = used < st[3] ? st[3] - used : 0;
  info->procs = (unsigned short)n;
  info->mem_unit = 4096;
  return 0;
}

int sysinfo(struct sysinfo * info)
{
  return __lsysinfo(info);
}

/* ---- prctl: a thread's name (MyNOS's, native 42's: what threads and ps
   show; 15 bytes); any other option EINVAL ---- */

int prctl(int option, ...)
{
  va_list ap;
  unsigned long arg2;
  va_start(ap, option);
  arg2 = va_arg(ap, unsigned long);
  va_end(ap);
  if (option == PR_SET_NAME) {
    if (mynos_threadName((const char *)arg2) < 0) { errno = EFAULT; return -1; }
    return 0;
  }
  if (option == PR_GET_NAME) {
    static mynos_thread_t ts[256];
    int n = mynos_threads(getpid(), ts, 256), i, me = gettid();
    for (i = 0; i < n; i++)
      if (ts[i].tid == me) {
        memcpy((char *)arg2, ts[i].name, 16);
        ((char *)arg2)[15] = 0;
        return 0;
      }
    ((char *)arg2)[0] = 0;
    return 0;
  }
  errno = EINVAL;
  return -1;
}

/* ---- priorities and scheduling: MyNOS has no nice levels and one
   policy; every thread runs alike ---- */

/* setpriority: accepted, nothing changes (Linux lets a process lower its
   own priority, which is what programs ask: V8's background threads) */
int setpriority(int which, id_t who, int prio)
{
  (void)who; (void)prio;
  if (which != PRIO_PROCESS && which != PRIO_PGRP && which != PRIO_USER) { errno = EINVAL; return -1; }
  return 0;
}

/* getpriority: nice 0 */
int getpriority(int which, id_t who)
{
  (void)who;
  if (which != PRIO_PROCESS && which != PRIO_PGRP && which != PRIO_USER) { errno = EINVAL; return -1; }
  return 0;
}

/* sched_getscheduler, sched_getparam: SCHED_OTHER, priority 0 */
int sched_getscheduler(pid_t pid)
{
  if (pid < 0) { errno = EINVAL; return -1; }
  return SCHED_OTHER;
}

int sched_getparam(pid_t pid, struct sched_param * param)
{
  if (pid < 0) { errno = EINVAL; return -1; }
  memset(param, 0, sizeof *param);
  return 0;
}

/* pthread_getschedparam (musl's makes the Linux calls itself; abseil's
   mutexes ask): the same answer */
int pthread_getschedparam(pthread_t t, int * policy, struct sched_param * param)
{
  (void)t;
  *policy = SCHED_OTHER;
  memset(param, 0, sizeof *param);
  return 0;
}

/* ---- memory: Linux's calls over the regions (native call 43; the
   kernel's mechanism: doc/decisions/address-space-regions.md, the
   revision, mynos-85zk.2.3). Linux's meanings are these functions':
   PROT_NONE reserves (addresses, no access, no memory), a protection
   commits (zeroed pages at their first touch); the address a hint;
   MAP_FIXED replaces what is there, MAP_FIXED_NOREPLACE refuses (EEXIST);
   mprotect gives a reservation access; munmap lets free pages be. A
   file's mapping is fileio.c's (mmap, munmap: through pagerd), which
   calls these for anonymous memory. Each also under musl's internal name
   (__mmap...), which its malloc and pthread_create call ---- */

#define REGION(op, a, b, c) __mynos_syscall(43, (op), (long)(a), (long)(b), (long)(c), 0)

/* musl's lock between munmap and a thread's robust mutexes (vmlock.c):
   a weak reference, as musl's own (its mmap.c's dummy): there only if the
   program has such mutexes (no member of the C library pulled for it) */
extern void __vm_wait(void) __attribute__((weak));
#define vm_wait() do { if (__vm_wait) __vm_wait(); } while (0)

/* a native error as errno: FULL ENOMEM (no room, or pages not mapped),
   BUSY EEXIST, DENY EACCES, the rest EINVAL */
static int region_errno(long r)
{
  return r == MYNOS_ERR_FULL ? ENOMEM : r == MYNOS_ERR_BUSY ? EEXIST :
    r == MYNOS_ERR_DENY ? EACCES : EINVAL;
}

void * mmap(void *, size_t, int, int, int, off_t);     /* (fileio.c's) */

void * __mmap(void * addr, size_t len, int prot, int flags, int fd, off_t off)
{
  long page;
  int how = 0;
  /* (a file: fileio.c's, through pagerd; musl maps its time zones so) */
  if (!(flags & MAP_ANONYMOUS) && fd >= 0) return mmap(addr, len, prot, flags, fd, off);
  if (len == 0 || len >= PTRDIFF_MAX || (prot & ~(PROT_READ | PROT_WRITE | PROT_EXEC))) {
    errno = EINVAL;
    return MAP_FAILED;
  }
  if (flags & MAP_FIXED_NOREPLACE) how = MYNOS_REGION_FIXED;
  else if (flags & MAP_FIXED) { vm_wait(); how = MYNOS_REGION_REPLACE; }
  /* (reserved, and with access committed, in one call) */
  page = REGION(MYNOS_REGION_RESERVE, addr, len, how | MYNOS_REGION_COMMITTED(prot));
  if (page <= 0) { errno = region_errno(page); return MAP_FAILED; }
  return (void *)((unsigned long)page << 12);
}

int __munmap(void * addr, size_t len)
{
  long r;
  vm_wait();
  r = REGION(MYNOS_REGION_RELEASE, addr, len, MYNOS_REGION_ANY);
  if (r < 0) { errno = EINVAL; return -1; }
  return 0;
}

int __mprotect(void * addr, size_t len, int prot)
{
  long r;
  if (((uintptr_t)addr & 4095) || (prot & ~(PROT_READ | PROT_WRITE | PROT_EXEC))) { errno = EINVAL; return -1; }
  if (len == 0) return 0;
  /* access: the pages committed (a reservation made usable); none: the
     committed keep their contents, the reserved stay reserved */
  r = REGION(prot ? MYNOS_REGION_COMMIT : MYNOS_REGION_PROTECT, addr, len, prot);
  if (r < 0) { errno = region_errno(r); return -1; }
  return 0;
}
/* (a file's mapping: fileio.c's to know) */
extern void __mynos_mapping_changed(const void *, size_t) __attribute__((weak));
int mprotect(void * addr, size_t len, int prot)
{
  if ((prot & PROT_WRITE) && __mynos_mapping_changed) __mynos_mapping_changed(addr, len);
  return __mprotect(addr, len, prot);
}

/* madvise: DONTNEED and FREE drop the pages' contents (zeros at the next
   touch, their frames freed now), DONTFORK and DOFORK say whether a child
   gets them; the other advice a hint, for mapped pages (ENOMEM if one is
   not); an advice Linux does not know EINVAL */
int __madvise(void * addr, size_t len, int advice)
{
  long r;
  if ((uintptr_t)addr & 4095) { errno = EINVAL; return -1; }
  if (advice < 0 || advice > 23 || (advice > 4 && advice < 8) || advice == 9) { errno = EINVAL; return -1; }
  if (len == 0) return 0;
  switch (advice) {
  case MADV_DONTNEED: case MADV_FREE: r = REGION(MYNOS_REGION_DISCARD, addr, len, 0); break;
  case MADV_DONTFORK: r = REGION(MYNOS_REGION_INHERIT, addr, len, 0); break;
  case MADV_DOFORK:   r = REGION(MYNOS_REGION_INHERIT, addr, len, 1); break;
  default:            r = REGION(MYNOS_REGION_QUERY, addr, len, 0); break;
  }
  if (r < 0) { errno = region_errno(r); return -1; }
  return 0;
}
int madvise(void * addr, size_t len, int advice) { return __madvise(addr, len, advice); }

/* posix_madvise: the error, not errno; POSIX_MADV_DONTNEED a hint, the
   contents kept (as musl's) */
int posix_madvise(void * addr, size_t len, int advice)
{
  if (advice == POSIX_MADV_DONTNEED) return 0;
  return __madvise(addr, len, advice) < 0 ? errno : 0;
}

/* mremap: a mapping shrunk in place (its tail given back); never grown
   or moved: ENOMEM, and musl's realloc allocates anew and copies, as on
   Linux when a mapping cannot grow. EFAULT if the old range is not all
   mapped, as Linux: musl's pthread_getattr_np walks down the main
   thread's stack with mremap until it fails so */
void * __mremap(void * old, size_t old_len, size_t new_len, int flags, ...)
{
  long r;
  if (((uintptr_t)old & 4095) || new_len == 0 || new_len >= PTRDIFF_MAX ||
      (flags & ~(MREMAP_MAYMOVE | MREMAP_FIXED))) {
    errno = EINVAL;
    return MAP_FAILED;
  }
  if (flags & MREMAP_FIXED) vm_wait();
  r = old_len ? REGION(MYNOS_REGION_QUERY, old, old_len, 0) : MYNOS_ERR_FULL;
  if (r < 0) { errno = r == MYNOS_ERR_FULL ? EFAULT : EINVAL; return MAP_FAILED; }
  if (!(flags & MREMAP_FIXED)) {
    size_t keep = (new_len + 4095) & ~(size_t)4095, had = (old_len + 4095) & ~(size_t)4095;
    if (keep == had) return old;
    if (keep < had) {
      vm_wait();
      if (REGION(MYNOS_REGION_RELEASE, (char *)old + keep, had - keep, MYNOS_REGION_ANY) < 0) {
        errno = EINVAL;
        return MAP_FAILED;
      }
      return old;
    }
  }
  errno = ENOMEM;
  return MAP_FAILED;
}
void * mremap(void * old, size_t old_len, size_t new_len, int flags, ...)
{
  return __mremap(old, old_len, new_len, flags);
}

/* ---- musl's two raw memory calls (system call instructions, not
   functions this library could replace otherwise): a thread that ends
   unmapping its own stack (__unmapself), and the main thread's TLS when
   it does not fit a static buffer (__init_tls). Both here, on native
   call 43: the kernel has no Linux memory call (the owner's choice,
   2026-12-07) ---- */

/* __unmapself(base, size): the stack released (MYNOS_REGION_RELEASE, the
   free pages let be), then the thread's exit: nothing on the stack
   touched between them (it is gone) */
#if defined(__x86_64__)
__asm__(".text\n.global __unmapself\n.type __unmapself,@function\n__unmapself:\n"
        "\tmovq %rsi, %rdx\n"         /* size */
        "\tmovq %rdi, %rsi\n"         /* base */
        "\tmovl $5, %edi\n"           /* MYNOS_REGION_RELEASE */
        "\tmovl $1, %r10d\n"          /* MYNOS_REGION_ANY */
        "\txorl %r8d, %r8d\n"
        "\tmovl $43, %eax\n"
        "\tint $0x90\n"
        "\txorl %edi, %edi\n"
        "\tmovl $60, %eax\n"          /* exit: the thread's */
        "\tsyscall\n");
#elif defined(__aarch64__)
__asm__(".text\n.global __unmapself\n.type __unmapself,%function\n__unmapself:\n"
        "\tmov x2, x1\n"              /* size */
        "\tmov x1, x0\n"              /* base */
        "\tmov x0, #5\n"              /* MYNOS_REGION_RELEASE */
        "\tmov x3, #1\n"              /* MYNOS_REGION_ANY */
        "\tmov x4, #0\n"
        "\tmov x8, #43\n"
        "\tsvc #0x90\n"
        "\tmov x0, #0\n"
        "\tmov x8, #93\n"             /* exit: the thread's */
        "\tsvc #0\n");
#else
__asm__(".text\n.global __unmapself\n.type __unmapself,@function\n__unmapself:\n"
        "\tmovl 4(%esp), %ecx\n"      /* base */
        "\tmovl 8(%esp), %edx\n"      /* size */
        "\tmovl $5, %ebx\n"           /* MYNOS_REGION_RELEASE */
        "\tmovl $1, %esi\n"           /* MYNOS_REGION_ANY */
        "\txorl %edi, %edi\n"
        "\tmovl $43, %eax\n"
        "\tint $0x90\n"
        "\txorl %ebx, %ebx\n"
        "\tmovl $1, %eax\n"           /* exit: the thread's */
        "\tint $0x80\n");
#endif

/* __init_tls(aux): musl's static_init_tls (src/env/__init_tls.c, musl
   1.2.5, MIT licence), its one mmap made native: the main thread's TLS
   laid out from the program's PT_TLS, in a static buffer if it fits, else
   in pages of a region; musl's own __copy_tls and __init_tp then copy the
   image and set the thread pointer. What musl keeps private is not
   copied: its struct pthread's size has a bound here (TLS_PTHREAD_MAX),
   and the TLS area is that much larger than musl's own would be, never
   smaller. musl's struct __libc, up to the fields used, and struct
   tls_module are copied, field for field: they must follow the musl the
   container builds with (tests/abi checks a big TLS) */
struct mynos_tls_module {
  struct mynos_tls_module * next;
  void * image;
  size_t len, size, align, offset;
};
struct mynos_libc {                     /* (musl 1.2.5's struct __libc, its start) */
  char can_do_threads, threaded, secure;
  volatile signed char need_locks;
  int threads_minus_1;
  size_t * auxv;
  struct mynos_tls_module * tls_head;
  size_t tls_size, tls_align, tls_cnt;
  size_t page_size;
};
extern struct mynos_libc __libc;
extern void * __copy_tls(unsigned char *);
extern int __init_tp(void *);
extern unsigned __default_stacksize;
extern const size_t _DYNAMIC[] __attribute__((weak, visibility("hidden")));

#define TLS_PTHREAD_MAX 512             /* > musl 1.2.5's sizeof(struct pthread) */
#define TLS_MIN_ALIGN 16                /* >= its alignment */
#define TLS_STACK_MAX (8 << 20)         /* musl's DEFAULT_STACK_MAX */
#if defined(__aarch64__)
#define TLS_ABOVE_TP
#define TLS_GAP_ABOVE_TP 16
#endif
#if ULONG_MAX == 0xffffffff
typedef Elf32_Phdr Phdr;
#else
typedef Elf64_Phdr Phdr;
#endif

#ifndef MYNOS_SHARED                    /* (in the shared libc, musl's loader's) */
static struct mynos_tls_module main_tls;
static unsigned char tls_buffer[2048] __attribute__((aligned(64)));

void __init_tls(size_t * aux)
{
  unsigned char * p, * mem;
  size_t n, base = 0;
  Phdr * ph, * tls_ph = 0;
  for (p = (void *)aux[AT_PHDR], n = aux[AT_PHNUM]; n; n--, p += aux[AT_PHENT]) {
    ph = (void *)p;
    if (ph->p_type == PT_PHDR) base = aux[AT_PHDR] - ph->p_vaddr;
    if (ph->p_type == PT_DYNAMIC && _DYNAMIC) base = (size_t)_DYNAMIC - ph->p_vaddr;
    if (ph->p_type == PT_TLS) tls_ph = ph;
    if (ph->p_type == PT_GNU_STACK && ph->p_memsz > __default_stacksize)
      __default_stacksize = ph->p_memsz < TLS_STACK_MAX ? ph->p_memsz : TLS_STACK_MAX;
  }
  if (tls_ph) {
    main_tls.image = (void *)(base + tls_ph->p_vaddr);
    main_tls.len = tls_ph->p_filesz;
    main_tls.size = tls_ph->p_memsz;
    main_tls.align = tls_ph->p_align;
    __libc.tls_cnt = 1;
    __libc.tls_head = &main_tls;
  }
  main_tls.size += (-main_tls.size - (uintptr_t)main_tls.image) & (main_tls.align - 1);
#ifdef TLS_ABOVE_TP
  main_tls.offset = TLS_GAP_ABOVE_TP;
  main_tls.offset += (-TLS_GAP_ABOVE_TP + (uintptr_t)main_tls.image) & (main_tls.align - 1);
#else
  main_tls.offset = main_tls.size;
#endif
  if (main_tls.align < TLS_MIN_ALIGN) main_tls.align = TLS_MIN_ALIGN;
  __libc.tls_align = main_tls.align;
  __libc.tls_size = (2 * sizeof(void *) + TLS_PTHREAD_MAX
#ifdef TLS_ABOVE_TP
                     + main_tls.offset
#endif
                     + main_tls.size + main_tls.align + TLS_MIN_ALIGN - 1) & -(size_t)TLS_MIN_ALIGN;
  if (__libc.tls_size > sizeof tls_buffer) {
    long page = REGION(MYNOS_REGION_RESERVE, 0, __libc.tls_size,
                       MYNOS_REGION_COMMITTED(PROT_READ | PROT_WRITE));
    if (page <= 0) __builtin_trap();
    mem = (unsigned char *)((unsigned long)page << 12);
  } else mem = tls_buffer;
  /* (the thread pointer: always fatal if not set) */
  if (__init_tp(__copy_tls(mem)) < 0) __builtin_trap();
}
#else

/* musl's loader, giving a library's thread-local data to the threads that
   run already (dlopen), writes their new tables, asks every processor for a
   barrier, then puts each table's address in its thread. Without Linux's
   membarrier musl interrupts each thread with a signal of its own, which
   ended the program here. The barrier of who writes is enough: a thread
   reaches a table only through the address written after it, and none of
   our processors reads through an address before having read it. */
int __membarrier(int cmd, int flags)
{
  (void)cmd; (void)flags;
  __sync_synchronize();
  return 0;
}
/* (__membarrier_init: the empty one of musl's pthread_create.c) */

/* the public one is Linux's, for every thread: not here */
int membarrier(int cmd, int flags)
{
  (void)cmd; (void)flags;
  errno = ENOSYS;
  return -1;
}
#endif

/* ---- small calls of Linux's, answered here (mynos-7wqy.8) ---- */

/* sendfile: read and written here (BusyBox's cat, copies): from the
   file's position, or from *offset without moving it */
ssize_t sendfile(int out, int in, off_t * offset, size_t count)
{
  char buf[16384];
  size_t done = 0;
  off_t at = offset ? *offset : 0;
  while (done < count) {
    size_t want = count - done < sizeof buf ? count - done : sizeof buf;
    ssize_t n = offset ? pread(in, buf, want, at) : read(in, buf, want), w = 0;
    if (n < 0) { if (done) break; return -1; }
    if (n == 0) break;
    while (w < n) {
      ssize_t k = write(out, buf + w, n - w);
      if (k < 0) {
        if (offset) *offset = at + w;
        if (done + w) return done + w;
        return -1;
      }
      w += k;
    }
    done += n;
    at += n;
  }
  if (offset) *offset = at;
  return done;
}
ssize_t sendfile64(int out, int in, off_t * offset, size_t count) __attribute__((alias("sendfile")));

/* posix_fadvise: advice, which MyNOS's file servers take none of; what it
   checks is Linux's (wineserver's for each file it maps, mynos-m3mx.6).
   Returns the error, errno left as it was */
int posix_fadvise(int fd, off_t off, off_t len, int advice)
{
  struct stat st;
  int was = errno, e = 0;
  (void)off;
  if (fstat(fd, &st) < 0) e = EBADF;
  else if (S_ISFIFO(st.st_mode) || S_ISSOCK(st.st_mode)) e = ESPIPE;
  else if (len < 0 || advice < POSIX_FADV_NORMAL || advice > POSIX_FADV_NOREUSE) e = EINVAL;
  errno = was;
  return e;
}

/* posix_fallocate: the file's blocks from off to off + len made, so that
   writing there does not find the disk full. Without Linux's call, as
   glibc's own where the file system has none: where the file was, one byte
   of each block read, and a zero written over a zero (a hole, ext2's, gets
   its block; a block written already is left as it was); past its end,
   zeros written, which make it longer. As glibc's, not atomic: a byte
   another program writes at that moment, in a block of zeros, may be lost.
   Wine's SetFileValidData (mynos-m3mx.6). Returns the error */
static int allocate(int fd, off_t off, off_t len)
{
  struct stat st;
  off_t end, at, step;
  int fl;
  if (off < 0 || len <= 0) return EINVAL;
  if ((fl = fcntl(fd, F_GETFL)) < 0 || fstat(fd, &st) < 0) return EBADF;
  if ((fl & O_ACCMODE) == O_RDONLY) return EBADF;
  if (S_ISFIFO(st.st_mode) || S_ISSOCK(st.st_mode)) return ESPIPE;
  if (S_ISDIR(st.st_mode)) return EISDIR;
  if (!S_ISREG(st.st_mode)) return ENODEV;
  if (off > (off_t)(((uint64_t)1 << 63) - 1) - len) return EFBIG;
  end = off + len;
  step = st.st_blksize >= 512 && st.st_blksize <= 65536 ? st.st_blksize : 4096;
  /* (O_APPEND: every write goes to the end, a probe's too; only the end's) */
  for (at = off; !(fl & O_APPEND) && at < end && at < st.st_size; at = (at / step + 1) * step) {
    unsigned char c;
    ssize_t n = pread(fd, &c, 1, at);
    if (n < 0) return errno;
    if (n == 1 && c != 0) continue;
    if (pwrite(fd, "", 1, at) != 1) return errno ? errno : EIO;
  }
  if (end > st.st_size) {
    size_t room = 65536;
    char * zeros = calloc(1, room);
    if (!zeros) return ENOMEM;
    for (at = st.st_size; at < end; ) {
      size_t want = end - at < (off_t)room ? (size_t)(end - at) : room;
      ssize_t w = pwrite(fd, zeros, want, at);
      if (w <= 0) { int e = w < 0 ? errno : EIO; free(zeros); return e; }
      at += w;
    }
    free(zeros);
  }
  return 0;
}
int posix_fallocate(int fd, off_t off, off_t len)
{
  int was = errno, e = allocate(fd, off, len);
  errno = was;
  return e;
}
/* fallocate, Linux's: mode 0 is posix_fallocate; the others (keeping the
   size, punching holes) EOPNOTSUPP, as a file system that has them not */
int fallocate(int fd, int mode, off_t off, off_t len)
{
  int e = mode ? EOPNOTSUPP : allocate(fd, off, len);
  if (e) { errno = e; return -1; }
  return 0;
}

/* getrusage: this process's processor time, the kernel's (its clock's
   ticks of 10 ms that found it running: native 38), all as user time;
   its children's not kept (0), nor the rest. RUSAGE_THREAD: the calling
   thread's own (native 41), and nothing else: not procstat, which counts
   the process's pages in memory through all its page tables, under the
   kernel's lock. Wine's NtYieldExecution asks twice at each sched_yield,
   and wined3d's thread yielding in a loop for its command thread kept
   every other processor waiting for the lock: Direct3D 0-1 frames a
   second, 24-32 now (mynos-5xe5) */
int getrusage(int who, struct rusage * ru)
{
  unsigned int st[6];
  if (!ru) { errno = EFAULT; return -1; }
  memset(ru, 0, sizeof *ru);
  if (who == RUSAGE_THREAD) {
    mynos_thread_t th[256];
    int n = mynos_threads(getpid(), th, 256), i, me = gettid();
    for (i = 0; i < n; i++)
      if (th[i].tid == me) {
        ru->ru_utime.tv_sec = th[i].ms / 1000;
        ru->ru_utime.tv_usec = (th[i].ms % 1000) * 1000;
      }
    return 0;
  }
  if (who == RUSAGE_SELF) {
    if (mynos_procstat(getpid(), st) == 0) {
      ru->ru_utime.tv_sec = st[0] / 100;
      ru->ru_utime.tv_usec = (st[0] % 100) * 10000;
      ru->ru_minflt = st[1] + st[2];
      ru->ru_maxrss = (long)st[3] * 4;
    }
    return 0;
  }
  if (who == RUSAGE_CHILDREN) return 0;
  errno = EINVAL;
  return -1;
}

/* wait4 (wait3 is musl's over it): waitpid's, the child's use not kept by
   the kernel: 0, not what the stack held (BusyBox's time printed
   hundreds of thousands of hours) */
pid_t wait4(pid_t pid, int * status, int options, struct rusage * ru)
{
  pid_t r;
  if (ru) memset(ru, 0, sizeof *ru);
  r = waitpid(pid, status, options);
  return r;
}

/* mlock and its kin: MyNOS keeps no page on a disk, every page is in
   memory already, so locking them does nothing (POSIX's, 0); mlockall's
   flags are checked (Open POSIX's mlockall_13, mynos-7wqy.34) */
int mlock(const void * addr, size_t len) { (void)addr; (void)len; return 0; }
int munlock(const void * addr, size_t len) { (void)addr; (void)len; return 0; }
#ifndef MCL_ONFAULT
#define MCL_ONFAULT 4
#endif
int mlockall(int flags)
{
  if (!flags || (flags & ~(MCL_CURRENT | MCL_FUTURE | MCL_ONFAULT))) { errno = EINVAL; return -1; }
  return 0;
}
int munlockall(void) { return 0; }

/* ---- syscall(2) ---- */

/* (also the Linux emulator's, foreign.c: the kernel's own calls, from inside
   the library's code) */
__attribute__((visibility("hidden"))) long __mynos_raw_syscall(long n, long a, long b, long c, long d, long e, long f);
static long raw_syscall(long n, long a, long b, long c, long d, long e, long f)
{
#if defined(__x86_64__)
  register long r10 __asm__("r10") = d, r8 __asm__("r8") = e, r9 __asm__("r9") = f;
  long r;
  __asm__ volatile ("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8), "r"(r9) : "rcx", "r11", "memory");
  return r;
#elif defined(__aarch64__)
  register long x8 __asm__("x8") = n, x0 __asm__("x0") = a, x1 __asm__("x1") = b, x2 __asm__("x2") = c,
    x3 __asm__("x3") = d, x4 __asm__("x4") = e, x5 __asm__("x5") = f;
  __asm__ volatile ("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5) : "memory");
  return x0;
#else
  /* (ebx may hold the GOT, ebp the frame: both from memory, put back) */
  long af[2] = { a, f }, r;
  __asm__ volatile ("pushl %1; pushl %%ebx; pushl %%ebp; movl 8(%%esp), %%ebx; movl 4(%%ebx), %%ebp; movl (%%ebx), %%ebx; "
                    "int $128; popl %%ebp; popl %%ebx; addl $4, %%esp"
                    : "=a"(r) : "g"(&af), "a"(n), "c"(b), "d"(c), "S"(d), "D"(e) : "memory");
  return r;
#endif
}

long __mynos_raw_syscall(long n, long a, long b, long c, long d, long e, long f)
{
  return raw_syscall(n, a, b, c, d, e, f);
}

/* a call made by its number, past the C library: what is about descriptors
   and files is ours, the kernel has none of them. (libuv closes so, that a
   thread be not cancelled there: the pipe stayed open and its reader, waiting
   for the end, waited for ever: CMake, mynos-7wqy.56.) The rest to the kernel */
long syscall(long n, ...)
{
  va_list ap;
  long a, b, c, d, e, f, r;
  va_start(ap, n);
  a = va_arg(ap, long); b = va_arg(ap, long); c = va_arg(ap, long);
  d = va_arg(ap, long); e = va_arg(ap, long); f = va_arg(ap, long);
  va_end(ap);
#if defined(__x86_64__)
  /* a program built for Linux (foreign.c's emulator on): the same answers
     as its own syscall instructions get (Bun calls close_range so). A
     MyNOS program's stay as they were: its raw calls are the kernel's to
     judge (an old program's mmap ends it, a bad pointer is refused) */
  {
    int __mynos_foreign_is_on(void);
    long __mynos_foreign_call(long, long, long, long, long, long, long);
    if (__mynos_foreign_is_on()) {
      r = __mynos_foreign_call(n, a, b, c, d, e, f);
      if (r < 0 && r > -4096) { errno = (int)-r; return -1; }
      return r;
    }
  }
#endif
  switch (n) {
  case SYS_close: return close((int)a);
  case SYS_read: return read((int)a, (void *)b, (size_t)c);
  case SYS_write: return write((int)a, (const void *)b, (size_t)c);
  case SYS_openat: return openat((int)a, (const char *)b, (int)c, (mode_t)d);
  case SYS_dup: return dup((int)a);
  case SYS_dup3: return dup3((int)a, (int)b, (int)c);
  case SYS_pipe2: return pipe2((int *)a, (int)b);
  case SYS_ioctl: return ioctl((int)a, (int)b, (void *)c);
#ifdef SYS_fcntl
  case SYS_fcntl:
#endif
#ifdef SYS_fcntl64
  case SYS_fcntl64:
#endif
    return fcntl((int)a, (int)b, c);
#ifdef SYS_open
  case SYS_open: return open((const char *)a, (int)b, (mode_t)c);
#endif
#ifdef SYS_dup2
  case SYS_dup2: return dup2((int)a, (int)b);
#endif
#ifdef SYS_pipe
  case SYS_pipe: return pipe((int *)a);
#endif
  }
  r = raw_syscall(n, a, b, c, d, e, f);
  if (r < 0 && r > -4096) { errno = (int)-r; return -1; }
  return r;
}
