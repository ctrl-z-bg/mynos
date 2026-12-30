/* A dynamic program on the libc alone, as wineserver (mynos-m3mx.3): it
   forks, its first process ends at once (a server gone to the background),
   and the second, alone, maps memory of a file, shared, then reads the
   libc's code it has not run yet and compares it with the file. Its pages
   are pagerd's regions of the first process, which ld-mynos mapped: had
   pagerd not known that the child has them, their tokens would have gone
   to the memory mapped just before, and the code read as its zeros. What
   it found goes to /tmp/orphan.txt (nobody waits for it): "pages N wrong
   M". */
#include <fcntl.h>
#include <link.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/auxv.h>
#include <sys/mman.h>

int main(void)
{
  ElfW(Ehdr) * eh;
  ElfW(Phdr) * ph;
  char line[64];
  int i, fd, lib, pages = 0, wrong = 0;
  if (fork() != 0) _exit(0);
  for (i = 0; i < 5000 && getppid() != 1; i++) usleep(1000);    /* (its parent gone: init's) */
  fd = open("/tmp/orphan-mem", O_RDWR | O_CREAT | O_TRUNC, 0600);
  if (fd < 0 || ftruncate(fd, 4 * 4096) < 0) return 1;
  for (i = 0; i < 120; i++)
    if (mmap(NULL, 4 * 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0) == MAP_FAILED) return 2;
  eh = (ElfW(Ehdr) *)getauxval(AT_BASE);
  if (!eh || (lib = open("/lib/libc.mynos.2.so", O_RDONLY)) < 0) return 3;
  ph = (ElfW(Phdr) *)((char *)eh + eh->e_phoff);
  for (i = 0; i < eh->e_phnum; i++) {
    unsigned long off;
    if (ph[i].p_type != PT_LOAD || !(ph[i].p_flags & PF_X)) continue;
    for (off = (ph[i].p_offset + 4095) & ~4095UL; off + 64 <= ph[i].p_offset + ph[i].p_filesz; off += 4096) {
      char b[64];
      if (pread(lib, b, sizeof b, off) != sizeof b) return 4;
      if (memcmp((char *)eh + ph[i].p_vaddr + (off - ph[i].p_offset), b, sizeof b)) wrong++;
      pages++;
    }
  }
  snprintf(line, sizeof line, "pages %d wrong %d\n", pages, wrong);
  fd = open("/tmp/orphan.new", O_WRONLY | O_CREAT | O_TRUNC, 0600);
  if (fd < 0 || write(fd, line, strlen(line)) < 0 || close(fd) < 0) return 5;
  rename("/tmp/orphan.new", "/tmp/orphan.txt");
  unlink("/tmp/orphan-mem");
  return 0;
}
