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
 * Starting programs: mynos_spawn reads an ELF program from a file (through
 * the file functions of fileio.c, so from memrofs) and asks the kernel to
 * start it as a child process (native call 30). The parent collects its
 * exit status with the usual waitpid.
 */

#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <mynos.h>
#include "syscall.h"

int mynos_spawnImage(void * elf, unsigned int len, char ** argv, char ** envp)
{
  return __mynos_syscall(30, (long)elf, (long)len, (long)argv, (long)envp, 0);
}

/* mapPhysical (28): the address, or an error (a small negative number) */
/* the same, write-combining where the processor has it: a framebuffer
   (mapPhysical's npages, its top bit) */
void * mynos_mapFramebuffer(unsigned long phys, int npages) {
  return mynos_mapPhysical(phys, (int)((unsigned int)npages | 0x80000000u));
}

void * mynos_mapPhysical(unsigned long phys, int npages) {
  unsigned long r = (unsigned long)__mynos_syscall(28, phys, npages, 0, 0, 0);
  return r >= (unsigned long)-4096 ? NULL : (void *)r;
}

/* piScreen (104): mynos.h */
int mynos_piScreen(int op, int w, int h, unsigned long * out) {
  return (int)__mynos_syscall(104, op, w, h, (long)out, 0);
}

/* acpiTable (107): mynos.h. The x86-64's kernel copies every table; the
   i386's gives the root pointer alone (-2: the BIOS's areas, which only
   it can read), and the tables, past the RAM it counts, are mapped here
   (mapPhysical), each page once: mynos-gx3x.14.5 */
#if defined(__i386__)
static const unsigned char * acpi_at(unsigned long phys, unsigned long len) {
  static struct { unsigned long base, end; unsigned char * va; } maps[32];
  static int nmaps;
  unsigned long base = phys & ~0xFFFUL, end = (phys + len + 0xFFF) & ~0xFFFUL;
  unsigned char * va;
  int k;
  if (!len || end <= base) return NULL;
  for (k = 0; k < nmaps; k++)
    if (maps[k].base <= base && end <= maps[k].end) return maps[k].va + (phys - maps[k].base);
  if (nmaps == 32 || !(va = mynos_mapPhysical(base, (int)((end - base) >> 12)))) return NULL;
  maps[nmaps].base = base;
  maps[nmaps].end = end;
  maps[nmaps].va = va;
  nmaps++;
  return va + (phys - base);
}

/* the table at phys: its header read, then all of it; NULL if not mapped */
static const unsigned char * acpi_table(unsigned long phys, unsigned long * len) {
  const unsigned char * t = phys ? acpi_at(phys, 36) : NULL;
  unsigned long l;
  if (!t) return NULL;
  memcpy(&l, t + 4, 4);
  if (l < 36 || l > (16UL << 20)) return NULL;
  *len = l;
  return acpi_at(phys, l);
}

static unsigned long acpi_u32(const unsigned char * p) {
  unsigned int v;
  memcpy(&v, p, 4);
  return v;
}

/* a 64-bit address the i386 can map (below 4 GB), else 0 */
static unsigned long acpi_u64(const unsigned char * p) {
  unsigned int v[2];
  memcpy(v, p, 8);
  return v[1] ? 0 : v[0];
}

long mynos_acpiTable(int i, void * buf, unsigned long max) {
  unsigned char rsdp[36];
  const unsigned char * sdt, * t = NULL;
  unsigned long sdt_len, len = 0, n, k, entry;
  long r = __mynos_syscall(107, -2, (long)rsdp, (long)sizeof rsdp, 0, 0);
  if (i == -2 || r < 0) {
    if (r < 0) return r;
    if (max) memcpy(buf, rsdp, (unsigned long)r < max ? (unsigned long)r : max);
    return r;
  }
  if (i < -1) return MYNOS_ERR_INVALID;
  /* ACPI 2: the XSDT (64-bit entries), if the i386 can reach it; else the RSDT */
  sdt = NULL;
  entry = 4;
  if (r >= 36 && rsdp[15] >= 2 && acpi_u64(rsdp + 24) && (sdt = acpi_table(acpi_u64(rsdp + 24), &sdt_len)))
    entry = 8;
  if (!sdt && !(sdt = acpi_table(acpi_u32(rsdp + 16), &sdt_len))) return MYNOS_ERR_INVALID;
  n = (sdt_len - 36) / entry;
  if (i >= 0) {
    if ((unsigned long)i >= n) return MYNOS_ERR_INVALID;
    t = acpi_table(entry == 8 ? acpi_u64(sdt + 36 + 8 * i) : acpi_u32(sdt + 36 + 4 * i), &len);
  } else {                                      /* -1: the DSDT, which the FADT names */
    for (k = 0; k < n && !t; k++) {
      unsigned long fl;
      const unsigned char * f = acpi_table(entry == 8 ? acpi_u64(sdt + 36 + 8 * k) : acpi_u32(sdt + 36 + 4 * k), &fl);
      if (f && !memcmp(f, "FACP", 4)) {
        unsigned long d = fl >= 148 ? acpi_u64(f + 140) : 0;
        if (!d) d = acpi_u32(f + 40);
        t = acpi_table(d, &len);
        if (!t) return MYNOS_ERR_INVALID;
      }
    }
  }
  if (!t) return MYNOS_ERR_INVALID;
  if (max) memcpy(buf, t, len < max ? len : max);
  return (long)len;
}
#else
long mynos_acpiTable(int i, void * buf, unsigned long max) {
  return __mynos_syscall(107, i, (long)buf, (long)max, 0, 0);
}
#endif

/* piFirmware (105): mynos.h */
int mynos_piFirmware(unsigned int * buf, int len) {
  return (int)__mynos_syscall(105, (long)buf, len, 0, 0, 0);
}

/* piDevices (106): mynos.h */
int mynos_piDevices(void) {
  long r = __mynos_syscall(106, 0, 0, 0, 0, 0);
  return r < 0 ? 0 : (int)r;          /* (an error, elsewhere: no device) */
}

/* dmaArea (29): the DMA area mapped here, its physical address in *phys;
   NULL without one (or without the io privilege) */
void * mynos_dmaArea(unsigned long * phys) {
  long p = __mynos_syscall(29, 1, 0, 0, 0, 0);
  unsigned long r;
  if (p < 0 && p > -4096) return NULL;
  r = (unsigned long)__mynos_syscall(29, 0, 0, 0, 0, 0);
  if (r >= (unsigned long)-4096) return NULL;
  if (phys) *phys = (unsigned long)p;
  return (void *)r;
}

/* ramdisk (40): mynos.h */
void * mynos_ramdisk(unsigned long * len) {
  long n = __mynos_syscall(40, 1, 0, 0, 0, 0);
  unsigned long r;
  if (n < 0 && n > -4096) return NULL;
  r = (unsigned long)__mynos_syscall(40, 0, 0, 0, 0, 0);
  if (r >= (unsigned long)-4096) return NULL;
  if (len) *len = (unsigned long)n;
  return (void *)r;
}

/* dmaAlloc (39): npages of RAM in one physical piece, mapped here, its
   physical address in *phys; NULL if there is none (or without the io
   privilege). Freed when the process ends. */
void * mynos_dmaAlloc(int npages, unsigned long * phys) {
  unsigned long p = 0;
  unsigned long r = (unsigned long)__mynos_syscall(39, npages, (long)&p, 0, 0, 0);
  if (r >= (unsigned long)-4096) return NULL;
  if (phys) *phys = p;
  return (void *)r;
}

/* processInfo (27): MYNOS_PROC_ALIVE | privileges, or an error */
int mynos_processInfo(int pid)
{
  return __mynos_syscall(27, pid, 0, 0, 0, 0);
}

const char * mynos_cwd(void);   /* fileio.c */
extern char ** environ;

/* the environment of a child: the caller's, with PWD set to our current
   directory (the child starts there) */
static char ** child_env(char ** envp, char * pwd_var)
{
  int n = 0, i, k = 0;
  char ** env;
  for (i = 0; envp && envp[i]; i++) n++;
  if ((env = malloc((n + 2) * sizeof(char *))) == NULL) return NULL;
  for (i = 0; envp && envp[i]; i++)
    if (strncmp(envp[i], "PWD=", 4)) env[k++] = envp[i];
  strcpy(pwd_var, "PWD=");
  strncat(pwd_var, mynos_cwd(), 250);
  env[k++] = pwd_var;
  env[k] = NULL;
  return env;
}

static int spawn_file(const char * path, char ** argv, char ** envp,
		      int privileges);

int mynos_spawn(const char * path, char ** argv, char ** envp)
{
  return spawn_file(path, argv, envp, 0);
}

int mynos_spawnPriv(const char * path, char ** argv, char ** envp,
		    int privileges)
{
  return spawn_file(path, argv, envp, privileges);
}

static int spawn_file(const char * path, char ** argv, char ** envp,
		      int privileges)
{
  struct stat st;
  char * image;
  char ** env;
  char pwd_var[256];
  int fd, pid;
  unsigned int done = 0;

  /* a bare name is a system program: the RAM disk's /sbin, /bin (Unix's
     folders, mynos-ewyy.9), its root (a test's RAM disk), else a file of
     the current directory */
  fd = -1;
  if (!strchr(path, '/')) {
    static const char * const dirs[] = { "/sbin/", "/bin/", "/" };
    unsigned int d;
    for (d = 0; fd < 0 && d < sizeof dirs / sizeof dirs[0]; d++) {
      char sys[256];
      strcpy(sys, dirs[d]);
      strncat(sys, path, sizeof(sys) - strlen(sys) - 1);
      fd = open(sys, O_RDONLY);
    }
  }
  if (fd < 0 && (fd = open(path, O_RDONLY)) < 0) return MYNOS_ERR_INVALID;
  if (fstat(fd, &st) < 0 || st.st_size <= 0 ||
      (image = malloc(st.st_size)) == NULL) {
    close(fd);
    return MYNOS_ERR_FULL;
  }
  while (done < (unsigned int)st.st_size) {
    int n = read(fd, image + done, st.st_size - done);
    if (n <= 0) break;
    done += n;
  }
  close(fd);
  if (done != (unsigned int)st.st_size) {
    free(image);
    return MYNOS_ERR_INVALID;
  }
  if (!envp) envp = environ;      /* by default, our own environment */
  env = child_env(envp, pwd_var);
  pid = __mynos_syscall(30, (long)image, (long)done, (long)argv,
                        (long)(env ? env : envp), privileges);
  free(env);
  free(image);
  return pid;
}

/* system(3): MyNOS has no execve, so musl's (posix_spawn of /bin/sh) cannot
   work; the command is run by MyNOS's shell (sh -c), as a child, and
   waited for: its status as waitpid gives it, -1 if it did not start.
   (OCaml's Sys.command; ocamlopt runs its assembler and linker so.) */
#include <sys/wait.h>

int system(const char * cmd)
{
  char * argv[5];
  int pid, st;
  if (!cmd) return 1;                   /* a shell there is */
  argv[0] = "ocamlrun";
  argv[1] = "/bin/sh.byte";
  argv[2] = "-c";
  argv[3] = (char *)cmd;
  argv[4] = NULL;
  pid = mynos_spawn("ocamlrun", argv, NULL);
  if (pid < 0) return -1;
  if (waitpid(pid, &st, 0) < 0) return -1;
  return st;
}
