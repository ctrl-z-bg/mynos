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
 * ld-mynos: starts a dynamic program (doc/decisions/loader.md). Static, and
 * loaded by the kernel as any other: mynos_spawn gives the kernel this image
 * in place of a program that names an interpreter (PT_INTERP), with the
 * program's own arguments, and its path in MYNOS_EXEC.
 *
 * It maps the program and the libc (musl's, whose loader is in it) through
 * pagerd, makes the start of the stack again as Linux's kernel would have
 * left it for them (the auxiliary vector says where they are; MYNOS_EXEC
 * gone), and jumps to the libc's start, which loads the other libraries.
 *
 * The libc is /lib's, on the RAM disk, whatever the program's PT_INTERP says:
 * its file name alone is looked at. LD_PRELOAD and LD_LIBRARY_PATH are taken
 * away: whose code a program runs is not its spawner's to say.
 */

#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/mman.h>

#define PAGE 4096UL
#define DOWN(x) ((x) & ~(PAGE - 1))
#define UP(x) DOWN((x) + PAGE - 1)

#if __SIZEOF_POINTER__ == 8
typedef Elf64_Ehdr Ehdr;
typedef Elf64_Phdr Phdr;
#define CLASS ELFCLASS64
#else
typedef Elf32_Ehdr Ehdr;
typedef Elf32_Phdr Phdr;
#define CLASS ELFCLASS32
#endif
#if defined(__x86_64__)
#define MACHINE EM_X86_64
#elif defined(__aarch64__)
#define MACHINE EM_AARCH64
#else
#define MACHINE EM_386
#endif

#define VAR "MYNOS_EXEC="
#define AUX 64                            /* the auxiliary vector's words */

static const char * program = "?";

static void die(const char * path, const char * why)
{
  fprintf(stderr, "%s: %s: %s\n", program, path, why);
  _exit(127);
}

struct image {
  unsigned long base, entry, phdr;
  int phnum;
  char interp[256];
};

/* an ELF file, mapped: position-independent code's segments where the
   system finds room for all of them together; a program's built for fixed
   addresses (ET_EXEC: a Linux program built without -pie, as most are;
   mynos-n1kt.1) at its own, which a 64-bit MyNOS gives from 64 KB
   (doc/decisions/higher-half.md) */
static void load(const char * path, struct image * im)
{
  union { Ehdr h; char bytes[PAGE]; } head;
  Phdr * ph;
  unsigned long low = -1UL, high = 0;
  int fd = open(path, O_RDONLY), i;
  char * at;
  ssize_t n;
  if (fd < 0) die(path, strerror(errno));
  n = read(fd, head.bytes, sizeof head.bytes);
  if (n < (ssize_t)sizeof(Ehdr) || memcmp(head.h.e_ident, ELFMAG, SELFMAG) ||
      head.h.e_ident[EI_CLASS] != CLASS || head.h.e_machine != MACHINE)
    die(path, "not a program of this machine's");
  if (head.h.e_type != ET_DYN && head.h.e_type != ET_EXEC) die(path, "not a program nor a library");
  if (head.h.e_phentsize != sizeof(Phdr) || head.h.e_phoff > (unsigned long)n ||
      head.h.e_phnum * sizeof(Phdr) > (unsigned long)n - head.h.e_phoff)
    die(path, "its program headers are not in its first page");
  ph = (Phdr *)(head.bytes + head.h.e_phoff);
  im->interp[0] = 0;
  for (i = 0; i < head.h.e_phnum; i++) {
    if (ph[i].p_type == PT_INTERP && ph[i].p_filesz < sizeof im->interp &&
        pread(fd, im->interp, ph[i].p_filesz, ph[i].p_offset) != (ssize_t)ph[i].p_filesz)
      die(path, "cut short");
    if (ph[i].p_type != PT_LOAD || !ph[i].p_memsz) continue;
    if (ph[i].p_filesz > ph[i].p_memsz || (ph[i].p_offset ^ ph[i].p_vaddr) & (PAGE - 1))
      die(path, "a segment out of place");
    if (DOWN(ph[i].p_vaddr) < low) low = DOWN(ph[i].p_vaddr);
    if (UP(ph[i].p_vaddr + ph[i].p_memsz) > high) high = UP(ph[i].p_vaddr + ph[i].p_memsz);
  }
  if (high <= low) die(path, "nothing to load");

  /* the whole range as the first segment's part of the file goes on (most
     often it is where the others are too: libmynos's mmap then has only
     their protection to change); then each segment in its place */
  for (i = 0; i < head.h.e_phnum && !(ph[i].p_type == PT_LOAD && ph[i].p_memsz && DOWN(ph[i].p_vaddr) == low); i++) ;
  /* (fixed addresses: there or not at all, never over what is there, this
     loader and its stack among them: MAP_FIXED_NOREPLACE, which a file's
     mapping through pagerd keeps, a mere hint not) */
  at = mmap(head.h.e_type == ET_EXEC ? (void *)low : NULL, high - low, PROT_READ,
            MAP_PRIVATE | (head.h.e_type == ET_EXEC ? MAP_FIXED_NOREPLACE : 0), fd,
            DOWN(ph[i].p_offset));
  if (at == MAP_FAILED) die(path, "no room in memory");
  if (head.h.e_type == ET_EXEC && at != (char *)low) {
    munmap(at, high - low);
    die(path, "its fixed addresses are not free (a MyNOS before 2.1's higher half, or 32 bits?)");
  }
  im->base = (unsigned long)at - low;
  im->entry = im->base + head.h.e_entry;
  im->phnum = head.h.e_phnum;
  im->phdr = 0;
  for (i = 0; i < head.h.e_phnum; i++) {
    unsigned long start = im->base + DOWN(ph[i].p_vaddr), file, end;
    int prot = (ph[i].p_flags & PF_R ? PROT_READ : 0) | (ph[i].p_flags & PF_W ? PROT_WRITE : 0) |
      (ph[i].p_flags & PF_X ? PROT_EXEC : 0);
    if (ph[i].p_type != PT_LOAD || !ph[i].p_memsz) continue;
    file = im->base + ph[i].p_vaddr + ph[i].p_filesz;
    end = UP(im->base + ph[i].p_vaddr + ph[i].p_memsz);
    if (ph[i].p_filesz &&
        mmap((void *)start, file - start, prot, MAP_PRIVATE | MAP_FIXED, fd, DOWN(ph[i].p_offset)) == MAP_FAILED)
      die(path, "a segment not mapped");
    /* the bss: the rest of the last page, then pages of zeros */
    if (ph[i].p_memsz > ph[i].p_filesz) {
      unsigned long zero = ph[i].p_filesz ? UP(file) : start;
      if (ph[i].p_filesz && (ph[i].p_flags & PF_W)) memset((void *)file, 0, UP(file) - file);
      if (end > zero && mmap((void *)zero, end - zero, prot, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0) == MAP_FAILED)
        die(path, "no room in memory");
    }
    if (ph[i].p_offset <= head.h.e_phoff &&
        head.h.e_phoff + head.h.e_phnum * sizeof(Phdr) <= ph[i].p_offset + ph[i].p_filesz)
      im->phdr = im->base + ph[i].p_vaddr + (head.h.e_phoff - ph[i].p_offset);
  }
  close(fd);
  if (!im->phdr) die(path, "its program headers are not loaded");
}

/* sp, and there: nothing goes back */
static void _Noreturn go(unsigned long * sp, unsigned long entry)
{
#if defined(__x86_64__)
  __asm__ volatile ("mov %0, %%rsp\n xor %%edx, %%edx\n xor %%ebp, %%ebp\n jmp *%1" : : "r"(sp), "r"(entry) : "rdx", "memory");
#elif defined(__aarch64__)
  __asm__ volatile ("mov sp, %0\n mov x0, #0\n mov x29, #0\n mov x30, #0\n br %1" : : "r"(sp), "r"(entry) : "x0", "x30", "memory");
#else
  __asm__ volatile ("movl %0, %%esp\n xorl %%edx, %%edx\n xorl %%ebp, %%ebp\n jmp *%1" : : "a"(sp), "c"(entry) : "edx", "memory");
#endif
  __builtin_unreachable();
}

static int drop(const char * v)
{
  return !strncmp(v, VAR, strlen(VAR)) || !strncmp(v, "MYNOS_FOREIGN=", 14) || !strncmp(v, "LD_PRELOAD=", 11) || !strncmp(v, "LD_LIBRARY_PATH=", 16);
}

int main(int argc, char ** argv, char ** envp)
{
  static struct image prog, libc;
  const char * path = getenv("MYNOS_EXEC"), * name;
  char lib[300];
  unsigned long * aux, * start, * w, had[AUX];
  int envc, i, n = 0, for_linux = 0;
  if (argc > 0) program = argv[0];
  if (!path) { fprintf(stderr, "ld-mynos: starts dynamic programs, for mynos_spawn\n"); return 127; }
  for (envc = 0; envp[envc]; envc++) ;
  for (aux = (unsigned long *)(envp + envc + 1); aux[0] && n < AUX - 24; aux += 2)
    if (aux[0] == AT_PHDR || aux[0] == AT_PHENT || aux[0] == AT_PHNUM || aux[0] == AT_BASE ||
        aux[0] == AT_ENTRY || aux[0] == AT_EXECFN || (aux[0] >= AT_UID && aux[0] <= AT_EGID)) continue;
    else { had[n++] = aux[0]; had[n++] = aux[1]; }

  load(path, &prog);
  if (!prog.interp[0]) die(path, "it names no interpreter");
  name = strrchr(prog.interp, '/');
  name = name ? name + 1 : prog.interp;
  /* a Linux musl program's interpreter, ld-musl-ARCH.so.1: ours is the
     same musl's loader, in our libc (its libc.musl-ARCH.so.1 too: musl
     takes any libc.* for itself) */
  if (!strncmp(name, "ld-musl-", 8)) { name = "libc.mynos.2.so"; for_linux = 1; }
  snprintf(lib, sizeof lib, "/lib/%s", name);
  load(lib, &libc);

  had[n++] = AT_PHDR;  had[n++] = prog.phdr;
  had[n++] = AT_PHENT; had[n++] = sizeof(Phdr);
  had[n++] = AT_PHNUM; had[n++] = prog.phnum;
  had[n++] = AT_BASE;  had[n++] = libc.base;
  had[n++] = AT_ENTRY; had[n++] = prog.entry;
  /* (without them musl takes the program for a privileged one, and does not
     look for libraries beside it) */
  had[n++] = AT_UID;   had[n++] = getuid();
  had[n++] = AT_EUID;  had[n++] = geteuid();
  had[n++] = AT_GID;   had[n++] = getgid();
  had[n++] = AT_EGID;  had[n++] = getegid();
  /* (/proc/self/exe, and so a program's $ORIGIN: names.c) */
  had[n++] = AT_EXECFN; had[n++] = (unsigned long)path;

  /* argc, argv, envp, the auxiliary vector: below what the kernel put,
     whose strings stay where they are */
  start = __builtin_alloca((1 + argc + 1 + envc + 2 + n + 2) * sizeof *start + 16);
  start = (unsigned long *)(((unsigned long)start + 15) & ~15UL);
  w = start;
  *w++ = argc;
  for (i = 0; i < argc; i++) *w++ = (unsigned long)argv[i];
  *w++ = 0;
  for (i = 0; i < envc; i++) if (!drop(envp[i])) *w++ = (unsigned long)envp[i];
  /* a program built for Linux: its own calls to Linux's kernel answered by
     our libc's emulator (foreign.c; doc/decisions/foreign-calls.md), which
     takes this away */
  if (for_linux) *w++ = (unsigned long)"MYNOS_FOREIGN=linux";
  *w++ = 0;
  for (i = 0; i < n; i++) *w++ = had[i];
  *w++ = 0;
  *w++ = 0;
  go(start, libc.entry);
}
