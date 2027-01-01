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

#include <errno.h>
#include <elf.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <mynos.h>
#include "fdhooks.h"
#include "syscall.h"
#include "own_alloc.h"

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
   physical address in *phys (MYNOS_DMA_SCATTERED: each page's in phys[]); NULL if there is none (or without the io
   privilege). Freed when the process ends. */
void * mynos_dmaAlloc(int npages, unsigned long * phys) {
  unsigned long p = 0;
  int all = (npages & MYNOS_DMA_SCATTERED) != 0;             /* (phys: an array) */
  unsigned long r;
  if (all && !phys) return NULL;
  r = (unsigned long)__mynos_syscall(39, npages, (long)(all ? phys : &p), 0, 0, 0);
  if (r >= (unsigned long)-4096) return NULL;
  if (phys && !all) *phys = p;
  return (void *)r;
}

/* processInfo (27): MYNOS_PROC_ALIVE | privileges, or an error */
int mynos_execs(int pid)
{
  return (int)__mynos_syscall(49, MYNOS_EXEC_COUNT, pid, 0, 0, 0);
}

int mynos_args(int pid, char * buf, unsigned int len)
{
  return (int)__mynos_syscall(49, MYNOS_EXEC_ARGS, pid, len, (long)buf, 0);
}

int mynos_processInfo(int pid)
{
  return __mynos_syscall(27, pid, 0, 0, 0, 0);
}

const char * mynos_cwd(void);   /* fileio.c */
extern char ** environ;

/* a dynamic program (its ELF names an interpreter) is started by ld-mynos,
   a static one, whose image the kernel gets in its place; which file to load
   is in this variable, which ld-mynos takes away. The arguments, and so the
   name the kernel gives the process, stay the program's
   (doc/decisions/loader.md) */
#define EXEC "MYNOS_EXEC="
#define LOADER "/lib/ld-mynos"
/* a static program is told its own file in this one, which libmynos takes
   away at its start (names.c: /proc/self/exe, mynos-7wqy.9) */
#define SELF "MYNOS_SELF="

#if __SIZEOF_POINTER__ == 8
typedef Elf64_Ehdr Ehdr;
typedef Elf64_Phdr Phdr;
#else
typedef Elf32_Ehdr Ehdr;
typedef Elf32_Phdr Phdr;
#endif

/* n bytes from the file's beginning: does it name an interpreter? */
static int is_dynamic(const char * head, size_t n)
{
  const Ehdr * h = (const Ehdr *)head;
  const Phdr * p;
  int i;
  if (n < sizeof *h || memcmp(head, ELFMAG, SELFMAG) || h->e_phentsize != sizeof *p ||
      h->e_phoff > n || h->e_phnum * sizeof *p > n - h->e_phoff) return 0;
  p = (const Phdr *)(head + h->e_phoff);
  for (i = 0; i < h->e_phnum; i++) if (p[i].p_type == PT_INTERP) return 1;
  return 0;
}

/* a whole file in memory (malloc), its length in *len; NULL: *error */
static char * read_file(int fd, unsigned int * len, int * error)
{
  struct stat st;
  char * image;
  unsigned int done = 0;
  if (fstat(fd, &st) < 0 || st.st_size <= 0 || (image = malloc(st.st_size)) == NULL) {
    *error = MYNOS_ERR_FULL;
    return NULL;
  }
  while (done < (unsigned int)st.st_size) {
    int n = read(fd, image + done, st.st_size - done);
    if (n <= 0) break;
    done += n;
  }
  if (done != (unsigned int)st.st_size) {
    free(image);
    *error = MYNOS_ERR_INVALID;
    return NULL;
  }
  *len = done;
  return image;
}

/* the environment of a child: the caller's, with PWD set to our current
   directory (the child starts there) */
static char ** child_env(char ** envp, char * pwd_var, const char * cwd, char * exec_var)
{
  int n = 0, i, k = 0;
  char ** env;
  /* (and our umask, if it is not 022: names.c. In the array's own memory, after it) */
  char um[24];
  const char * mask = __mynos_umask_var(um);
  for (i = 0; envp && envp[i]; i++) n++;
  if ((env = malloc((n + 4) * sizeof(char *) + sizeof um)) == NULL) return NULL;
  for (i = 0; envp && envp[i]; i++)
    if (strncmp(envp[i], "PWD=", 4) && strncmp(envp[i], EXEC, strlen(EXEC))
        && strncmp(envp[i], SELF, strlen(SELF)) && strncmp(envp[i], "MYNOS_UMASK=", 12)) env[k++] = envp[i];
  if (mask) env[k++] = strcpy((char *)(env + n + 4), mask);
  strcpy(pwd_var, "PWD=");
  strncat(pwd_var, cwd ? cwd : mynos_cwd(), 250);
  env[k++] = pwd_var;
  if (exec_var) env[k++] = exec_var;
  env[k] = NULL;
  return env;
}

static int spawn_file(const char * path, char ** argv, char ** envp,
		      int privileges, const char * cwd);

int mynos_spawn(const char * path, char ** argv, char ** envp)
{
  if (!path) { errno = EFAULT; return -1; }   /* (a NULL path, as Linux: EFAULT) */
  return spawn_file(path, argv, envp, 0, NULL);
}

int mynos_spawnPriv(const char * path, char ** argv, char ** envp,
		    int privileges)
{
  return spawn_file(path, argv, envp, privileges, NULL);
}

/* the child starts in cwd (NULL: ours) */
int __mynos_spawn_in(const char * path, char ** argv, char ** envp, const char * cwd)
{
  return spawn_file(path, argv, envp, 0, cwd);
}

/* "NAME=" and path made absolute, malloc's; NULL: no memory */
static char * path_var(const char * name, const char * path)
{
  const char * from = path[0] == '/' ? "" : mynos_cwd();
  char * v = malloc(strlen(name) + strlen(from) + 1 + strlen(path) + 1);
  if (v == NULL) return NULL;
  strcpy(v, name);
  strcat(v, from);
  if (*from) strcat(v, "/");
  strcat(v, path);
  return v;
}

/* the image of path's program, or of ld-mynos if it is dynamic (*exec_var
   says then of what program, malloc's; of a static one, MYNOS_SELF says
   its file to itself); NULL: *error */
static char * load(const char * path, unsigned int * len, char ** exec_var, int * error)
{
  /* (the program headers where ld-mynos looks for them too: in the first
     page. Claude Code's 21 end at byte 1904: with 1024 bytes read its
     interpreter was not seen, and the kernel was given it as a static
     program, which it refused: "cannot start (invalid)", mynos-n1kt.5) */
  union { Ehdr align; char bytes[4096]; } head;
  char * image;
  char sys[256];
  int fd, n;

  *error = MYNOS_ERR_INVALID;
  *exec_var = NULL;
  /* a bare name is a system program: the RAM disk's /sbin, /bin (Unix's
     folders, mynos-ewyy.9), its root (a test's RAM disk), else a file of
     the current directory */
  fd = -1;
  if (!strchr(path, '/')) {
    static const char * const dirs[] = { "/sbin/", "/bin/", "/" };
    unsigned int d;
    for (d = 0; fd < 0 && d < sizeof dirs / sizeof dirs[0]; d++) {
      strcpy(sys, dirs[d]);
      strncat(sys, path, sizeof(sys) - strlen(sys) - 1);
      if ((fd = open(sys, O_RDONLY)) >= 0) path = sys;
    }
  }
  if (fd < 0 && (fd = open(path, O_RDONLY)) < 0) return NULL;
  n = read(fd, head.bytes, sizeof head.bytes);
  if (n > 0 && is_dynamic(head.bytes, n)) {
    close(fd);
    if ((*exec_var = path_var(EXEC, path)) == NULL) {
      *error = MYNOS_ERR_FULL;
      return NULL;
    }
    if ((fd = open(LOADER, O_RDONLY)) < 0) { free(*exec_var); return NULL; }
  } else if (n < 0 || lseek(fd, 0, SEEK_SET) < 0) {
    close(fd);
    return NULL;
  } else
    *exec_var = path_var(SELF, path);     /* (none, without memory: no exe) */
  image = read_file(fd, len, error);
  close(fd);
  if (!image) free(*exec_var);
  return image;
}

static int spawn_file(const char * path, char ** argv, char ** envp,
		      int privileges, const char * cwd)
{
  char * image, * exec_var;
  char ** env;
  char pwd_var[256];
  int pid, error;
  unsigned int len = 0;

  if ((image = load(path, &len, &exec_var, &error)) == NULL) return error;
  if (!envp) envp = environ;      /* by default, our own environment */
  env = child_env(envp, pwd_var, cwd, exec_var);
  /* (without memory for it: a static program goes with the caller's) */
  pid = !env && exec_var ? MYNOS_ERR_FULL :
    __mynos_syscall(30, (long)image, (long)len, (long)argv, (long)(env ? env : envp), privileges);
  free(env);
  free(exec_var);
  free(image);
  return pid;
}

/* what the kernel takes of arguments and variables (its initstack.h) */
#define ARGS_BYTES (256 * 1024)

static unsigned long bytes_of(char ** v)
{
  unsigned long n = sizeof *v;
  for (; v && *v; v++) n += strlen(*v) + 1 + sizeof *v;
  return n;
}

/* this program becomes path's (execve's, exec.c) */
int __mynos_become(const char * path, char ** argv, char ** envp, void (*last)(void))
{
  char * image, * exec_var, ** env;
  char pwd_var[256];
  int r, error;
  unsigned int len = 0;

  if ((image = load(path, &len, &exec_var, &error)) == NULL)
    return error == MYNOS_ERR_FULL ? ENOMEM : errno == EISDIR ? EACCES : errno ? errno : ENOEXEC;
  if ((env = child_env(envp, pwd_var, NULL, exec_var)) == NULL) error = ENOMEM;
  else if (len < SELFMAG || memcmp(image, ELFMAG, SELFMAG)) error = ENOEXEC;
  else if (bytes_of(argv) + bytes_of(env) > ARGS_BYTES - 1024) error = E2BIG;
  else {
    r = (int)__mynos_syscall(49, MYNOS_EXEC_PREPARE, (long)image, (long)len, (long)argv, (long)env);
    if (r == 0) {
      last();
      __mynos_syscall(49, MYNOS_EXEC_BECOME, 0, 0, 0, 0);
    }
    /* (an image the kernel refuses, or no memory for it: it says one for
       both; no process free; another thread at it) */
    error = r == MYNOS_ERR_INVALID ? ENOEXEC : r == MYNOS_ERR_FULL ? ENOMEM : EAGAIN;
  }
  free(env);
  free(exec_var);
  free(image);
  return error;
}
