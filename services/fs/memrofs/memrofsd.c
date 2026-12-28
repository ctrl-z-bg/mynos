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

#include <mynos.h>
#include <sys/types.h>
#include <unistd.h>
#include <fcntl.h>
#include "memrofs.h"
#include <mynos_wire.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/*
 * memrofs: read-only filesystem on the RAM disk that GRUB loads as a module
 * (".RAMDISK" image, see tool/createDisk.c), which the kernel maps here,
 * read-only, when asked (mynos_ramdisk: a driver's call; no other process
 * has it). Protocol: mynos-lib/include/mynos_fs.h.
 */

char * MAGIC = ".RAMDISK";

filedescriptor_t filedesc[MAXOPENFILES];

/* the open files' positions: one for the descriptors a fork shares (fs/1's
   share), in use as long as one of them is */
static struct { uint32_t pos; int users; } positions[MAXOPENFILES];

static int new_place(uint32_t pos)
{
  int i;
  for (i = 0; positions[i].users; i++) ;      /* (as many as descriptors) */
  positions[i].pos = pos;
  positions[i].users = 1;
  return i;
}

static void close_file(filedescriptor_t * f)
{
  f->pid = 0;
  positions[f->place].users--;
}
fileentry_t * filesystem;
char *ramdisk;

#define MIN(a, b) (((a)<(b))?(a):(b))

static int find_file(const char * name)
{
  int i;
  for (i = 0; i < MAXFILES && filesystem[i].filename[0]; i++)
    if (!strncmp(filesystem[i].filename, name, FILENAMEMAXLEN))
      return i;
  return -1;
}

/* Folders (mynos-ewyy.1: /etc/fstab): a file's name may have folders,
   "etc/fstab"; a folder is there when a file's name starts with it and a
   "/". The name of the n-th file inside folder dir ("": the root), as
   that folder has it: up to the next "/" (its length in *len, *is_dir if
   it is a folder), or NULL if the file is not in dir. */
static const char * in_folder(int n, const char * dir, int * len, int * is_dir)
{
  const char * f = filesystem[n].filename, * slash;
  size_t d = strlen(dir);
  if (d) {
    if (strncmp(f, dir, d) || f[d] != '/') return NULL;
    f += d + 1;
  }
  slash = strchr(f, '/');
  *len = slash ? (int)(slash - f) : (int)strlen(f);
  *is_dir = slash != NULL;
  return f;
}

static int is_folder(const char * dir)
{
  int i, len, is_dir;
  for (i = 0; i < MAXFILES && filesystem[i].filename[0]; i++)
    if (in_folder(i, dir, &len, &is_dir)) return 1;
  return 0;
}

/* the open file `fd` of `client`, or NULL with *status set */
static filedescriptor_t * owned(int fd, int client, int * status)
{
  if (fd < 3 || fd >= MAXOPENFILES) { *status = FS_INVALID; return NULL; }
  if (!filedesc[fd].pid) { *status = FS_NOT_OPEN; return NULL; }
  if (filedesc[fd].pid != client) { *status = FS_DENIED; return NULL; }
  *status = FS_OK;
  return &filedesc[fd];
}

/* ---- fs/1 (mynos_fs.h): typed IPC, its replies ---- */

static const char * const error_names[] = FS_ERROR_NAMES;

static void send_reply(int channel, wire_writer * w)
{
  if (!w->error) mynos_send(channel, w->buf, w->len, 0);
  wire_writer_free(w);
}

static void reply_error(int channel, int status)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, error_names[status < FS_NERRORS ? status : FS_INVALID]);
  send_reply(channel, &w);
}

static void reply_int(int channel, long long v)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, v);
  send_reply(channel, &w);
}

static void reply_unit(int channel)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  send_reply(channel, &w);
}

#define FILE_INFO "((mode:I,uid:I,gid:I),(size:F,links:I,inode:I),(atime:F,mtime:F,ctime:F))"
static const wire_request_doc requests[] = {
  { 0, "open", "(path:S,flags:I)", "I",
    "Open a file: its descriptor. flags: 1 write, 2 create, 4 truncate, 8 append "
    "(0: read)." },
  { 1, "close", "fd:I", "U", "Close a descriptor." },
  { 1, "read", "(fd:I,max:I)", "S",
    "Up to max bytes (16384 at most) from the position: \"\" at the end." },
  { 0, "write", "(fd:I,data:S)", "I",
    "Write data (16384 bytes at most) at the position: how many." },
  { 1, "seek", "(fd:I,offset:I,whence:I)", "I",
    "Move the position: whence 0 from the start, 1 from here, 2 from the end. "
    "The new position." },
  { 1, "list", "path:S", "L<(name:S,size:I)>",
    "A directory's entries: names and sizes (-1: a directory)." },
  { 0, "remove", "path:S", "U", "Remove a file." },
  { 0, "mkdir", "path:S", "U", "Make a directory." },
  { 0, "rmdir", "path:S", "U", "Remove an empty directory." },
  { 0, "rename", "(from:S,to:S)", "U", "Rename a file (one of the new name is replaced)." },
  { 1, "space", "U", "(size_kb:I,free_kb:I)",
    "The file system's size and the space free in it, in KB (a read-only one: none free)." },
  { 0, "truncate", "(fd:I,size:I)", "U",
    "Make an open file this long: cut, or longer with zeros." },
  { 1, "ready", "fd:I", "I",
    "What would be answered at once: 1 a read, 2 a write; 4: nobody at a pipe's "
    "other end." },
  { 0, "share", "(fd:I,own:B)", "I",
    "Another descriptor of the same open file: its position the same (for a "
    "child to take), or its own." },
  { 0, "take", "(fd:I,pid:I)", "U",
    "A descriptor of the caller's parent becomes the caller's (pid 0), or the "
    "caller's its child's." },
  { 0, "lock", "(fd:I,how:I,bytes:(first:F,last:F))", "(pid:I,how:I,bytes:(first:F,last:F))",
    "Put a lock on an open file's bytes (how: 1 shared, 2 exclusive, 0 remove "
    "it; with 4 only ask; 8 the process's, not the open file's; 16 flock's). At "
    "once: pid 0, done; else what is in the way (tmpfs, fatfs)." },
  { 1, "identity", "fd:I", "(file:I,version:I)",
    "Which file an open one is, and its version, another after each write: "
    "neither number is used again while the service runs. For who keeps a "
    "file's contents (pagerd)." },
  { 0, "lend", "fd:I", "I",
    "Another descriptor of the open file, the pager's (pagerd): for it to "
    "map the file, or read and write it, as the caller may." },
  { 0, "lent", "(fd:I,hold:B)", "(pid:I,writable:B)",
    "The pager's: who lent it this descriptor (0: nobody, it opened it), "
    "and whether it may write. With hold, while it is open the file is "
    "mapped by who shares it: who opened it with flag 256 gets the error "
    "mapped from a read, a write or a truncation, and asks the pager for "
    "it." },
  { 1, "stat", "(path:S,follow:B)", FILE_INFO,
    "What a file or folder is (not this service: ext2, tmpfs, FAT)." },
  { 1, "fstat", "fd:I", FILE_INFO, "The same of an open file (not this service)." },
  { 0, "set", "((fd:I,path:S,follow:B),((mode:I,uid:I,gid:I),(atime:F,mtime:F)))", "U",
    "Change the mode, the owner, the dates (not this service)." },
  { 0, "link", "(from:S,to:S)", "U", "Give a file another name (not this service)." },
  { 0, "symlink", "(text:S,path:S)", "U", "Make a symbolic link (not this service)." },
  { 1, "readlink", "path:S", "S", "What a symbolic link says (not this service)." },
  { 0, "finish", "U", "U",
    "init's alone, before the power goes: all is written (not this service: "
    "nothing is)." },
  { 1, "access", "(path:S,what:I,pid:I)", "U",
    "Whether the caller may, as open would say (not this service: all is read)." },
  { 1, "wait", "(fds:L<(fd:I,want:I)>,block:B)", "L<I>",
    "Ready for each of the caller's descriptors in one request, waiting with "
    "block (poll; tmpfs's pipes: not this service)." }
};

static void describe(int channel)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, FS_PROTOCOL,
    "Files: open, read, write, list and change the files of a file service "
    "(memrofs: /, read-only; tmpfs: /tmp; fatfs: the disk, /mnt/disk0 and its "
    "folders /etc, /home, /var, /usr/local). This one is memrofs, "
    "the RAM disk (C, 2002), read-only; its folders are in its files' names "
    "(etc/fstab).",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(channel, &w);
}

static void memrofs_open(int channel, int client, const char * name, int flags)
{
  int idx, fd;
  if (flags & (FS_O_WRITE | FS_O_CREAT | FS_O_TRUNC | FS_O_APPEND)) {
    reply_error(channel, FS_READONLY);
    return;
  }
  if (!name[0]) { reply_error(channel, FS_IS_DIR); return; }
  /* accept an optional leading slash */
  if (name[0] == '/') name++;
  idx = find_file(name);
  if (idx < 0) { reply_error(channel, is_folder(name) ? FS_IS_DIR : FS_NOT_FOUND); return; }
  for (fd = 3; fd < MAXOPENFILES && filedesc[fd].pid; fd++)
    ;
  if (fd >= MAXOPENFILES) { reply_error(channel, FS_TOO_MANY); return; }
  filedesc[fd].pid = client;
  filedesc[fd].fileidx = idx;
  filedesc[fd].place = new_place(0);
  reply_int(channel, fd);
}

static void memrofs_share(int channel, filedescriptor_t * f, int own)
{
  int fd;
  for (fd = 3; fd < MAXOPENFILES && filedesc[fd].pid; fd++) ;
  if (fd >= MAXOPENFILES) { reply_error(channel, FS_TOO_MANY); return; }
  filedesc[fd] = *f;
  if (own) filedesc[fd].place = new_place(positions[f->place].pos);
  else positions[f->place].users++;
  reply_int(channel, fd);
}

/* whether pid is a child of parent */
static int child_of(int pid, int parent)
{
  static mynos_process_t ps[1000];
  int i, n = mynos_processes(ps, 1000);
  for (i = 0; i < n; i++) if (ps[i].pid == pid) return ps[i].ppid == parent;
  return 0;
}

static void memrofs_read(int channel, filedescriptor_t * f, int max)
{
  fileentry_t * fe = &filesystem[f->fileidx];
  uint32_t * pos = &positions[f->place].pos;
  int n = *pos < fe->size ? fe->size - *pos : 0;
  wire_writer w;
  n = MIN(n, MIN(max, FS_IOMAX));
  if (n < 0) n = 0;
  /* the bytes are copied into the reply: sending straight from the RAM disk
     would map its frames into the client, which may free them */
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_string(&w, ramdisk + (uint32_t)fe->start + *pos, n);
  *pos += n;
  send_reply(channel, &w);
}

static void memrofs_seek(int channel, filedescriptor_t * f, long long offset, long long whence)
{
  long long pos;
  switch (whence) {
  case 0: pos = offset; break;
  case 1: pos = (long long)positions[f->place].pos + offset; break;
  case 2: pos = (long long)filesystem[f->fileidx].size + offset; break;
  default: reply_error(channel, FS_INVALID); return;
  }
  if (pos < 0) { reply_error(channel, FS_INVALID); return; }
  positions[f->place].pos = (uint32_t)pos;
  reply_int(channel, pos);
}

/* a folder's entries: its files, and its folders once each */
static void memrofs_list(int channel, const char * name)
{
  wire_writer w;
  static int shown[MAXFILES];
  int i, j, n = 0, len, is_dir, jlen, jdir;
  const char * e, * f;
  if (name[0] == '/') name++;
  for (i = 0; i < MAXFILES && filesystem[i].filename[0]; i++) {
    shown[i] = 0;
    if ((e = in_folder(i, name, &len, &is_dir)) == NULL) continue;
    for (j = 0; j < i; j++)            /* a folder already shown */
      if (shown[j] && (f = in_folder(j, name, &jlen, &jdir)) && jdir == is_dir &&
          jlen == len && !memcmp(e, f, len)) break;
    if (j == i) { shown[i] = 1; n++; }
  }
  if (name[0] && n == 0) { reply_error(channel, FS_NOT_FOUND); return; }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, n);
  for (i = 0; i < MAXFILES && filesystem[i].filename[0]; i++)
    if (shown[i]) {
      e = in_folder(i, name, &len, &is_dir);
      wire_put_string(&w, e, len);
      wire_put_int(&w, is_dir ? -1 : (long long)filesystem[i].size);
    }
  send_reply(channel, &w);
}

/* a request: the protocol, its case, its arguments */
static void handle(int channel, int client, const char * msg, unsigned int len)
{
  wire_reader r;
  unsigned int n;
  const char * id;
  char name[FS_NAMEMAX];
  int status;
  long long kind, fd, a, b;
  filedescriptor_t * f;

  wire_reader_init(&r, msg, len);
  id = wire_get_string(&r, &n);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n)) {
    describe(channel);
    return;
  }
  if (r.error || n != strlen(FS_PROTOCOL) || memcmp(id, FS_PROTOCOL, n)) {
    wire_writer w;
    wire_writer_init(&w);
    wire_reply_error(&w, "invalid: memrofs speaks " FS_PROTOCOL);
    send_reply(channel, &w);
    return;
  }
  kind = wire_get_int(&r);
  switch (kind) {
  case FS_OPEN:
    wire_get_cstring(&r, name, sizeof name);
    a = wire_get_int(&r);
    if (r.error) break;
    memrofs_open(channel, client, name, (int)a);
    return;
  case FS_CLOSE: case FS_READ: case FS_SEEK:
    fd = wire_get_int(&r);
    a = kind == FS_CLOSE ? 0 : wire_get_int(&r);
    b = kind == FS_SEEK ? wire_get_int(&r) : 0;
    if (r.error) break;
    if ((f = owned((int)fd, client, &status)) == NULL) { reply_error(channel, status); return; }
    if (kind == FS_CLOSE) { close_file(f); reply_unit(channel); }
    else if (kind == FS_READ) memrofs_read(channel, f, (int)a);
    else memrofs_seek(channel, f, a, b);
    return;
  case FS_LIST:
    wire_get_cstring(&r, name, sizeof name);
    if (r.error) break;
    memrofs_list(channel, name);
    return;
  case FS_WRITE: case FS_REMOVE: case FS_MKDIR: case FS_RMDIR: case FS_RENAME:
  case FS_TRUNCATE:
    reply_error(channel, FS_READONLY);   /* read-only */
    return;
  case FS_SHARE:
    fd = wire_get_int(&r);
    a = wire_get_bool(&r);
    if (r.error) break;
    if ((f = owned((int)fd, client, &status)) == NULL) { reply_error(channel, status); return; }
    memrofs_share(channel, f, (int)a);
    return;
  case FS_TAKE:
    fd = wire_get_int(&r);
    a = wire_get_int(&r);
    if (r.error) break;
    if (fd < 3 || fd >= MAXOPENFILES || !filedesc[fd].pid) { reply_error(channel, FS_NOT_OPEN); return; }
    if ((a && filedesc[fd].pid != client) || !child_of(a ? (int)a : client, filedesc[fd].pid)) {
      reply_error(channel, FS_DENIED);
      return;
    }
    filedesc[fd].pid = a ? (int)a : client;
    reply_unit(channel);
    return;
  case FS_IDENTITY: {                    /* (its files never change) */
    wire_writer w;
    fd = wire_get_int(&r);
    if (r.error) break;
    if ((f = owned((int)fd, client, &status)) == NULL) { reply_error(channel, status); return; }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, f->fileidx + 1);
    wire_put_int(&w, 1);
    send_reply(channel, &w);
    return;
  }
  case FS_READY: {
    wire_writer w;
    fd = wire_get_int(&r);
    if (r.error) break;
    if (owned((int)fd, client, &status) == NULL) { reply_error(channel, status); return; }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, FS_CAN_READ);
    send_reply(channel, &w);
    return;
  }
  case FS_SPACE: {                       /* its files' bytes; none free */
    wire_writer w;
    long long total = 0;
    int i;
    for (i = 0; i < MAXFILES && filesystem[i].filename[0]; i++) total += filesystem[i].size;
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, (total + 1023) / 1024);
    wire_put_int(&w, 0);
    send_reply(channel, &w);
    return;
  }
  }
  reply_error(channel, FS_INVALID);      /* malformed */
}

/* self test, in a child process: read a file through the file functions of
   libmynos (open/read/close), which talk to this service */
static void self_test(void)
{
  char buf[200];
  int fd, n;

  mynos_log("%s", "Opening a text file...");
  /* the system's RAM disk has it in share (its folders: mynos-ewyy.9),
     the tests' RAM disks at the root */
  fd = open("share/AUTOEXEC.BAT", O_RDONLY);
  if (fd < 0) fd = open("AUTOEXEC.BAT", O_RDONLY);
  if (fd < 0) {                          /* a RAM disk without it */
    mynos_log("%s", "memrofs: no AUTOEXEC.BAT, self test skipped");
    exit(0);
  }
  mynos_log("%s", "Reading the file content...");
  n = read(fd, buf, sizeof(buf) - 1);
  close(fd);
  if (n <= 0) { mynos_log("%s", n == 0 ? "EOF" : "Some error."); exit(-1); }
  buf[n] = 0;
  mynos_log("%s", "Show the content:");
  mynos_log("%s", buf);
  exit(0);
}

int main() {
  int port;

  /* the RAM disk, mapped here when asked (no other process has it) */
  ramdisk = mynos_ramdisk(NULL);
  if (ramdisk == NULL) { mynos_log("memrofs: no RAM disk\n"); exit(-1); }
  filesystem = (fileentry_t *)(ramdisk + strlen(MAGIC));

  port = mynos_registryRegister(MEMROFS_SERVICE);
  mynos_log("memrofs service port: %d\n", port);
  if (port < 0) exit(-1);

  if (fork() == 0)
    self_test();

  while (1) {
    mynos_msg_t * msg;
    int channel = mynos_listenPort(port);

    if (channel < 0) {
      mynos_log("%s", "Error receiving request");
      exit(-1);
    }
    /* the client: the process at the other end, as the kernel says */
    if (mynos_recv(channel, &msg, 0, 1000) == 0) {
      handle(channel, mynos_channelPeer(channel), msg->start, msg->size);
      mynos_freeMsg(&msg);
    }
    mynos_freeChannel(channel);
  }

  return 0;
}
