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

//#include <memrofs.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <stdlib.h>
#include <stdint.h>
#include <unistd.h>
#include "../memrofs.h"

/* the file a NAME=FILE argument (or a bare FILE) reads */
static const char * source(const char * arg)
{
  const char * eq = strchr(arg, '=');
  return eq ? eq + 1 : arg;
}

/* an earlier argument with the same file, or -1: two names of one file
   (BusyBox's applets, bin/ls=busybox, bin/cat=busybox), or of two hard
   links to one (git's commands), share its contents on the disk */
static int same_file(char ** argv, int i)
{
  struct stat a, b;
  int j;
  if (stat(source(argv[i]), &a) < 0) return -1;
  for (j = 1; j < i; j++)
    if (strcmp(source(argv[j]), source(argv[i])) == 0 ||
        (stat(source(argv[j]), &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino))
      return j;
  return -1;
}

int main(int argc, char ** argv) {
  int i;
  int size;
  int fd;
  FILE * diskFILE;
  char * disk;
  fileentry_t * header;
  int headerlen;
  char * index;
  int sumlen = 0;
  char * MAGIC = ".RAMDISK";
  int MAGIC_len;
  int disksize;

  MAGIC_len = strlen(MAGIC);

  headerlen = MAXFILES * sizeof(fileentry_t);
  header = (fileentry_t*)calloc(1, headerlen);  /* unused entries: no name */

  if (argc - 1 > MAXFILES) {
    fprintf(stderr, "At most %d files\n", MAXFILES);
    exit(-1);
  }
  for (i = 1; i < argc; i++) {
    /* a file is named by its base name, at the root; NAME=FILE names it
       NAME, which may have folders (etc/fstab=fstab) */
    const char * eq = strchr(argv[i], '=');
    const char * name = eq ? argv[i] : strrchr(argv[i], '/') ? strrchr(argv[i], '/') + 1
                                                            : argv[i];
    const char * file = eq ? eq + 1 : argv[i];
    if ((fd = open(file, O_RDONLY)) == -1) {
      fprintf(stderr, "Unable to open file %s\n", argv[i]);
      exit(-1);
    }
    if ((eq ? (size_t)(eq - name) : strlen(name)) >= FILENAMEMAXLEN) {
      fprintf(stderr, "File name too long: %s\n", name);
      exit(-1);
    }
    size = lseek(fd, 0, SEEK_END);
    if (eq) { memcpy(header[i-1].filename, name, eq - name); header[i-1].filename[eq - name] = 0; }
    else strcpy(header[i-1].filename, name);
    header[i-1].start = 0;
    header[i-1].size = size;
    if (same_file(argv, i) < 0) sumlen += size;
    close(fd);
  }

  disksize = MAGIC_len + headerlen + sumlen;
  disk = (char*)malloc(disksize);

  index = disk + MAGIC_len + headerlen;

  /* copy the files */
  for (i = 1; i < argc; i++) {
    int j = same_file(argv, i);
    if (j > 0) { header[i-1].start = header[j-1].start; continue; }
    fd = open(source(argv[i]), O_RDONLY);
    read(fd, index, header[i-1].size);
    header[i-1].start = (uint32_t)(index - disk);
    index += header[i-1].size;
    close(fd);
  }

  /* copy the MAGIC */
  memcpy(disk, MAGIC, MAGIC_len);
  /* copy the header */
  memcpy(disk + MAGIC_len, header, headerlen);

  if ((diskFILE = fopen("ramdisk.dsk", "w")) == NULL) {
    fprintf(stderr, "Unable to create the disk file\n");
    exit(-1);
  }
  //printf("scritti %d bytes\n",
  write(fileno(diskFILE), disk, disksize);
  fclose(diskFILE);

  free(header);
  printf("header size: %d\n", headerlen);
  header = (fileentry_t*)disk;
  for (i = 0; i < argc-1; i++) {
    printf("file %s:\t size %d start from offset %d\n", header[i].filename, 
	   header[i].size,
	   (int)header[i].start);
  }

  free(disk);

  return 0;
}
