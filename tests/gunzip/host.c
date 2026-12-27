/* host.c: mynos-runtime/inflate.c on the host: a gzip file to the output, by
   pieces of N bytes (default 65536), from its descriptor or (MEM=1) from
   memory; 1 and what is wrong, if something is. gcc host.c inflate.c */
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include "../../mynos-runtime/inflate.h"
int main(int argc, char ** argv)
{
  size_t n = argc > 2 ? (size_t)atol(argv[2]) : 65536, size = 0;
  unsigned char * buf = malloc(n), * mem = NULL;
  int fd = open(argv[1], O_RDONLY);
  struct inflate * s;
  long got;
  if (getenv("MEM")) {
    size = (size_t)lseek(fd, 0, SEEK_END); lseek(fd, 0, SEEK_SET);
    mem = malloc(size + 1);
    if (read(fd, mem, size) != (ssize_t)size) return 2;
  }
  s = inflate_new(mem, size, fd);
  while ((got = inflate_read(s, buf, n)) > 0) if (fwrite(buf, 1, (size_t)got, stdout) != (size_t)got) return 2;
  if (got < 0) fprintf(stderr, "%s\n", inflate_why(s));
  inflate_free(s); free(buf); free(mem);
  return got < 0;
}
