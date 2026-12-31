/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

/*
 * The Linux emulator (doc/decisions/foreign-calls.md, mynos-n1kt.2): a
 * program built for Linux that enters the kernel itself (Bun, Claude Code's
 * runtime: its own syscall instructions) has those calls handed back to it
 * by the kernel, not run; here they become this library's own functions,
 * as Linux's kernel would have answered them: the result, or -errno.
 *
 * On at the start of a program ld-mynos loaded for Linux (MYNOS_FOREIGN,
 * which it puts in the environment and which goes at once): the code that
 * may call the kernel itself is this library's (its calls to the kernel are
 * MyNOS's own, or the few of Linux's the kernel answers); from anywhere
 * else a call is a record (faults.c's handle), answered here.
 *
 * A call that waits (a read on a pipe, epoll_pwait2, a nanosleep) waits as
 * this library's does: a signal for the thread cuts it (EINTR), its handler
 * runs at the end, the call is begun again where the handler asked it
 * (SA_RESTART), as the library's functions do for every program. A record
 * handed for a foreign call is not a signal's: nothing waits for it.
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <link.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include "mynos.h"

long mynos_faultCall(int op, unsigned long a, unsigned long b);   /* faults.c */
void __mynos_foreign_on(void);                                    /* faults.c */
long __mynos_raw_syscall(long n, long a, long b, long c, long d, long e, long f);  /* linux.c */

/* a libc function's answer as Linux's kernel gives it */
static long linux_answer(long r)
{
  return r == -1 ? -(long)errno : r;
}

#if defined(__x86_64__)
/* openat2's struct open_how (Linux 5.6): flags, mode, resolve */
struct open_how_ { unsigned long long flags, mode, resolve; };

long __mynos_foreign_call(long n, long a, long b, long c, long d, long e, long f)
{
  int saved = errno;
  long r;
  switch (n) {
  case SYS_read: r = linux_answer(read((int)a, (void *)b, (size_t)c)); break;
  case SYS_write: r = linux_answer(write((int)a, (const void *)b, (size_t)c)); break;
  case SYS_close: r = linux_answer(close((int)a)); break;
  case SYS_fstat: r = linux_answer(fstat((int)a, (struct stat *)b)); break;
  case SYS_stat: r = linux_answer(stat((const char *)a, (struct stat *)b)); break;
  case SYS_lstat: r = linux_answer(lstat((const char *)a, (struct stat *)b)); break;
  case SYS_newfstatat: r = linux_answer(fstatat((int)a, (const char *)b, (struct stat *)c, (int)d)); break;
  case SYS_lseek: r = linux_answer(lseek((int)a, (off_t)b, (int)c)); break;
  case SYS_pread64: r = linux_answer(pread((int)a, (void *)b, (size_t)c, (off_t)d)); break;
  case SYS_pwrite64: r = linux_answer(pwrite((int)a, (const void *)b, (size_t)c, (off_t)d)); break;
  case SYS_readv: r = linux_answer(readv((int)a, (const struct iovec *)b, (int)c)); break;
  case SYS_writev: r = linux_answer(writev((int)a, (const struct iovec *)b, (int)c)); break;
  case SYS_open: r = linux_answer(open((const char *)a, (int)b, (mode_t)c)); break;
  case SYS_openat: r = linux_answer(openat((int)a, (const char *)b, (int)c, (mode_t)d)); break;
  case SYS_openat2: {
    const struct open_how_ * how = (const struct open_how_ *)c;
    /* (RESOLVE_* asked: not ours to promise) */
    r = how->resolve ? -ENOSYS : linux_answer(openat((int)a, (const char *)b, (int)how->flags, (mode_t)how->mode));
    break;
  }
  case SYS_access: r = linux_answer(access((const char *)a, (int)b)); break;
  case SYS_faccessat: r = linux_answer(faccessat((int)a, (const char *)b, (int)c, 0)); break;
  case SYS_faccessat2: r = linux_answer(faccessat((int)a, (const char *)b, (int)c, (int)d)); break;
  case SYS_readlink: r = linux_answer(readlink((const char *)a, (char *)b, (size_t)c)); break;
  case SYS_readlinkat: r = linux_answer(readlinkat((int)a, (const char *)b, (char *)c, (size_t)d)); break;
  case SYS_getcwd: r = getcwd((char *)a, (size_t)b) ? (long)strlen((char *)a) + 1 : -(long)errno; break;
  case SYS_chdir: r = linux_answer(chdir((const char *)a)); break;
  case SYS_mkdirat: r = linux_answer(mkdirat((int)a, (const char *)b, (mode_t)c)); break;
  case SYS_unlinkat: r = linux_answer(unlinkat((int)a, (const char *)b, (int)c)); break;
  case SYS_renameat: r = linux_answer(renameat((int)a, (const char *)b, (int)c, (const char *)d)); break;
  case SYS_ioctl: r = linux_answer(ioctl((int)a, (int)b, (void *)c)); break;
  case SYS_fcntl: r = linux_answer(fcntl((int)a, (int)b, c)); break;
  case SYS_dup: r = linux_answer(dup((int)a)); break;
  case SYS_dup2: r = linux_answer(dup2((int)a, (int)b)); break;
  case SYS_dup3: r = linux_answer(dup3((int)a, (int)b, (int)c)); break;
  case SYS_pipe: r = linux_answer(pipe((int *)a)); break;
  case SYS_pipe2: r = linux_answer(pipe2((int *)a, (int)b)); break;
  case SYS_poll: r = linux_answer(poll((struct pollfd *)a, (nfds_t)b, (int)c)); break;
  case SYS_ppoll: r = linux_answer(ppoll((struct pollfd *)a, (nfds_t)b, (const struct timespec *)c,
                                         (const sigset_t *)d)); break;
  case SYS_epoll_create1: r = linux_answer(epoll_create1((int)a)); break;
  case SYS_epoll_ctl: r = linux_answer(epoll_ctl((int)a, (int)b, (int)c, (struct epoll_event *)d)); break;
  case SYS_epoll_wait: r = linux_answer(epoll_wait((int)a, (struct epoll_event *)b, (int)c, (int)d)); break;
  case SYS_epoll_pwait: r = linux_answer(epoll_pwait((int)a, (struct epoll_event *)b, (int)c, (int)d,
                                                     (const sigset_t *)e)); break;
  case SYS_epoll_pwait2: {
    /* (a timeout in a timespec: to milliseconds, rounded up, as Linux's
       own epoll_pwait does with its) */
    const struct timespec * t = (const struct timespec *)d;
    int ms = !t ? -1 : (int)(t->tv_sec * 1000 + (t->tv_nsec + 999999) / 1000000);
    r = linux_answer(epoll_pwait((int)a, (struct epoll_event *)b, (int)c, ms, (const sigset_t *)e));
    break;
  }
  case SYS_eventfd2: r = linux_answer(eventfd((unsigned int)a, (int)b)); break;
  case SYS_mmap: {
    void * p = mmap((void *)a, (size_t)b, (int)c, (int)d, (int)e, (off_t)f);
    r = p == MAP_FAILED ? -(long)errno : (long)p;
    break;
  }
  case SYS_munmap: r = linux_answer(munmap((void *)a, (size_t)b)); break;
  case SYS_mprotect: r = linux_answer(mprotect((void *)a, (size_t)b, (int)c)); break;
  case SYS_madvise: r = linux_answer(madvise((void *)a, (size_t)b, (int)c)); break;
  case SYS_socket: r = linux_answer(socket((int)a, (int)b, (int)c)); break;
  case SYS_connect: r = linux_answer(connect((int)a, (const struct sockaddr *)b, (socklen_t)c)); break;
  case SYS_accept4: r = linux_answer(accept4((int)a, (struct sockaddr *)b, (socklen_t *)c, (int)d)); break;
  case SYS_sendto: r = linux_answer(sendto((int)a, (const void *)b, (size_t)c, (int)d,
                                           (const struct sockaddr *)e, (socklen_t)f)); break;
  case SYS_recvfrom: r = linux_answer(recvfrom((int)a, (void *)b, (size_t)c, (int)d,
                                               (struct sockaddr *)e, (socklen_t *)f)); break;
  case SYS_shutdown: r = linux_answer(shutdown((int)a, (int)b)); break;
  case SYS_nanosleep: r = linux_answer(nanosleep((const struct timespec *)a, (struct timespec *)b)); break;
  case SYS_clock_nanosleep:
    r = -clock_nanosleep((clockid_t)a, (int)b, (const struct timespec *)c, (struct timespec *)d);
    break;
  case SYS_clone3:
  case SYS_pidfd_open:
    /* (a thread or a process by the program's own hand, a process by a
       descriptor: not yet; programs fall back, as on an older Linux) */
    r = -ENOSYS;
    break;
  default:
    /* the kernel's own (futex, clock_gettime, getrandom, gettid, exit...):
       made from here, inside the range, it runs as the library's calls do */
    r = __mynos_raw_syscall(n, a, b, c, d, e, f);
  }
  errno = saved;
  return r;
}

/* this library's own code: the PT_LOAD segment with execution that holds
   this function (dl_iterate_phdr: the library as the loader mapped it) */
static int own_code(struct dl_phdr_info * info, size_t size, void * out)
{
  unsigned long * range = out, me = (unsigned long)&__mynos_foreign_call;
  int i;
  (void)size;
  for (i = 0; i < info->dlpi_phnum; i++) {
    const ElfW(Phdr) * p = &info->dlpi_phdr[i];
    unsigned long lo = info->dlpi_addr + p->p_vaddr, hi = lo + p->p_memsz;
    if (p->p_type == PT_LOAD && (p->p_flags & PF_X) && me >= lo && me < hi) {
      range[0] = lo & ~4095UL;
      range[1] = (hi + 4095) & ~4095UL;
      return 1;
    }
  }
  return 0;
}

/* a program ld-mynos loaded for Linux: the emulator on, before its own code
   runs (a constructor of the library's: before the program's) */
__attribute__((constructor)) static void foreign_start(void)
{
  unsigned long range[2] = { 0, 0 };
  const char * v = getenv("MYNOS_FOREIGN");
  if (!v) return;
  unsetenv("MYNOS_FOREIGN");
  if (strcmp(v, "linux")) return;
  long r;
  dl_iterate_phdr(own_code, range);
  if (!range[1]) {
    static const char m[] = "libmynos: a Linux program, but our libc's code not found: its own calls unanswered\n";
    write(2, m, sizeof m - 1);
    return;
  }
  __mynos_foreign_on();
  r = mynos_faultCall(MYNOS_FAULTS_FOREIGN, range[0], range[1]);
  if (r != 0 || getenv("MYNOS_FOREIGN_SAY")) {
    char m[160];
    int n = snprintf(m, sizeof m, "libmynos: foreign calls from outside %#lx-%#lx: %s (%ld)\n",
                     range[0], range[1], r ? "refused by the kernel" : "on", r);
    write(2, m, (size_t)n);
  }
}
#else
long __mynos_foreign_call(long n, long a, long b, long c, long d, long e, long f)
{
  (void)n; (void)a; (void)b; (void)c; (void)d; (void)e; (void)f;
  return -ENOSYS;
}
#endif
