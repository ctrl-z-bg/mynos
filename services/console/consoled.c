/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * consoled: the console service. It owns the keyboard (IRQ 1), edits the
 * line being typed (echo, Backspace and Delete, the cursor moved with Left,
 * Right, Home and End or Ctrl-A and Ctrl-E, Ctrl-D for end of file) and gives
 * complete lines to clients over IPC: it is what a program reads as its
 * standard input (see mynos-lib/src/fileio.c). Output still goes straight
 * to the kernel's screen driver; what that answers a program's questions
 * (ESC [ 6n, ESC [ c) comes back here as its input (native call 44).
 *
 * Protocol (mynos_console.h), port registered as "console", one connection
 * per request: CONSOLE_READ returns up to len bytes of input (0 bytes: end
 * of file); CONSOLE_MODE switches between line editing ("canonical") and
 * raw input, key by key, as termios does: libmynos turns tcsetattr into
 * it. In raw mode Enter is \r, Backspace DEL, the arrows and the editing
 * keys VT100 sequences (ESC [ A...); the raw mode belongs to the process
 * that set it, and a read from another process ends it. With
 * CONSOLE_RELEASES (raw mode, displayd) a key's release follows it, as a
 * sequence of kitty's keyboard protocol: the graphical session's windows
 * know which keys are held. With CONSOLE_SCANCODES every key's scan codes
 * come too (ESC [ > code k), Shift, Ctrl and Alt alone included: the
 * windows that want a keyboard as it is (DOSBox's, mynos-qih6.6).
 *
 * History: the last HIST_MAX lines typed are kept in memory; Up and Down
 * (or Ctrl-P and Ctrl-N) bring them back for editing, as in a Unix shell.
 * When there is a disk (/home/user, fatfs), the history is kept in
 * HISTORY_FILE too, read at the first request and appended to by the main
 * thread, so it survives a reboot.
 *
 * Characters are UTF-8 (doc/decisions/console.md): keyboard layouts (us,
 * it: CONSOLE_KEYMAP, remembered in KEYMAP_FILE) give Unicode characters,
 * and line editing moves over whole characters. Shift + Page Up / Page
 * Down page through the kernel terminal's scrollback.
 *
 * The second serial port (COM2) is a second keyboard: the host's terminal,
 * when QEMU connects it to one (SERIAL=1 tools/run-demo.sh). The kernel
 * writes the screen's output there, so that terminal is a whole console,
 * with the host's copy and paste.
 *
 * Three threads: the keyboard and the serial threads wait for interrupts
 * and build lines (one at a time: input_lock); the main thread serves
 * clients. MyNOS threads share their creator's TLS
 * (mynos-l9h), so the keyboard thread never calls the C library: only
 * MyNOS calls, port I/O and a raw write system call.
 */

#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <unistd.h>
#include <time.h>
#include <sys/stat.h>
#include <mynos.h>
#include <mynos_console.h>
#include <mynos_wire.h>
#include <mynos_virtio.h>
#include <pthread.h>
#include "../keyboard/keymap.h"

#define LINE_MAX 256
#define QUEUE_MAX 4096
#define HIST_MAX 64
#define HISTORY_FILE "/home/user/.history"
#define HISTORY_READ 65536        /* the end of the file that is read */
#define KEYMAP_FILE "/etc/keymap"

/* a Unicode character from a layout (other values: ASCII, control
   characters, or a key's scan code << 8) */
#define UNI 0x1000000
/* an arrow, Home or End with Shift (selecting text: ESC [ 1 ; 2 A...) */
#define SHIFTED 0x2000000
/* End with Ctrl and Alt (ESC [ 1 ; 7 F, as xterm: displayd ends the
   graphical session, for a screen without a mouse) */
#define CTRL_ALT 0x4000000
/* a key with Alt (left, without Ctrl): in raw mode ESC before it, as
   xterm's metaSendsEscape (Meta: Emacs's M-x) */
#define META 0x10000000
/* a function key, F1 to F12 (its number in the low byte), Shift with it
   too (SHIFTED): ESC [ n ~ as a VT220's and xterm's (F1 11, F2 12, ...,
   F5 15, F6 17, ..., F10 21, F11 23, F12 24), ESC [ n ; 2 ~ with Shift */
#define FKEY 0x8000000
/* Ctrl with a symbol the layout gives (its character in the low byte):
   = + - 0, the keys browsers zoom by, which sent nothing (or Ctrl-_) as
   control characters; ESC [ code ; 5 u (with Shift ; 6 u), as fixterms
   and xterm's CSI u, and their releases */
#define CTRL_SYM 0x20000000
/* Alt+Tab (with Shift: SHIFTED), to a reader of releases (displayd):
   ESC [ 9 ; 3 u (; 4 u), as CSI u, which displayd takes for its windows'
   focus (mynos-jiee); to any other reader ESC Tab, as Meta */
#define ALT_TAB 0x40000000
/* an arrow, Home or End with Ctrl (without Alt, Shift): ESC [ 1 ; 5 C...,
   as xterm (sh moves by a word with Ctrl-Left, Ctrl-Right) */
#define CTRLED 0x80000000u
static const unsigned char fkey_num[13] = { 0, 11, 12, 13, 14, 15, 17, 18, 19, 20, 21, 23, 24 };
/* a scan code's function key (set 1: F1..F10 0x3B..0x44, F11 0x57, F12
   0x58), 0 if it is not one */
/* the zoom's symbols with Ctrl: the layout's character of the key
   (the keypad's + and - too), if it is one of = + - 0 */
static unsigned int layout_char(unsigned int key);
static unsigned int ctrl_sym(unsigned int key)
{
  unsigned int ch = key == 0x4E ? '+' : key == 0x4A ? '-' : layout_char(key);
  return (ch == '=' || ch == '+' || ch == '-' || ch == '0') ? ch : 0;
}
static int fkey_of(unsigned int key)
{
  if (key >= 0x3B && key <= 0x44) return key - 0x3B + 1;
  if (key == 0x57) return 11;
  if (key == 0x58) return 12;
  return 0;
}

/* the line being edited (keyboard thread only), and the cursor in it
   (a byte offset, at the start of a character) */
static char line[LINE_MAX];
static int line_len = 0;
static int cur = 0;

/* history: a ring of the last HIST_MAX lines, without their newline,
   protected by hist_lock (the keyboard thread edits it, the main thread
   loads it). hist_pos is the line shown while browsing; hist_count when
   editing a new line, which is kept in scratch meanwhile. */
static char history[HIST_MAX][LINE_MAX];
static int history_len[HIST_MAX];
static int hist_count = 0;       /* lines entered so far (all time) */
static int hist_pos = 0;
static char scratch[LINE_MAX];
static int scratch_len = 0;
static int hist_lock;

/* lines entered and not yet appended to HISTORY_FILE, under hist_lock */
static char pending[QUEUE_MAX];
static int pending_len = 0;

/* the input mode (CONSOLE_MODE) */
static int canon = 1, echo = 1, vmin = 1, vtime = 0, mode_owner = 0;
static int isig = 1;          /* Ctrl-C ends the foreground program */
static int releases = 0;      /* raw mode: key releases too (CONSOLE_RELEASES) */
static int scancodes = 0;     /* raw mode: scan codes too (CONSOLE_SCANCODES) */
/* the raw mode is the system's (user 0): displayd's, while a session is on. The
   keys are then its own until it gives the mode back or ends, whatever a
   user's program asks: at the gate they are another user's password
   (mynos-t6ra.4). What was asked meanwhile is given after */
static int mode_system = 0;
static struct { int on, caller; long long a1, a2, a3; } mode_later;
static int system_holds(void);
static int of_system(int pid);
static int foreground = 0;    /* the program a shell waits for (CONSOLE_FOREGROUND) */

/* Ctrl-Z: the programs stopped, each with the input mode it had, given back
   when its shell names it as the foreground again (fg) */
static struct stopped_job {
  int pid, canon, echo, isig, vmin, vtime, releases, scancodes, mode_owner;
} stopped_jobs[16];

static int proc_flags(int pid)         /* MYNOS_PROC_*; 0: no such process */
{
  int f = mynos_processInfo(pid);
  return f < 0 ? 0 : f;
}

static void keep_mode(int pid)
{
  int i, k = 0;
  for (i = 0; i < 16; i++)
    if (!stopped_jobs[i].pid || stopped_jobs[i].pid == pid ||
        !(proc_flags(stopped_jobs[i].pid) & MYNOS_PROC_ALIVE)) k = i;
  stopped_jobs[k] = (struct stopped_job){ pid, canon, echo, isig, vmin, vtime, releases,
                                          scancodes, mode_owner };
  canon = echo = isig = vmin = 1;
  vtime = releases = scancodes = 0;
}

static void set_canon(int on);

static void give_mode(int pid)         /* under input_lock */
{
  int i;
  for (i = 0; i < 16; i++) {
    struct stopped_job * j = &stopped_jobs[i];
    if (j->pid != pid) continue;
    set_canon(j->canon); echo = j->echo; isig = j->isig;
    vmin = j->vmin; vtime = j->vtime;
    releases = j->releases; scancodes = j->scancodes;
    mode_owner = j->mode_owner;
    mode_system = of_system(mode_owner);
    j->pid = 0;
  }
}

/* keys beyond ASCII (keymap_translate: scan code << 8) */
#define KEY_UP     0x4800
#define KEY_DOWN   0x5000
#define KEY_LEFT   0x4B00
#define KEY_RIGHT  0x4D00
#define KEY_HOME   0x4700
#define KEY_END    0x4F00
#define KEY_PGUP   0x4900
#define KEY_PGDN   0x5100
#define KEY_INSERT 0x5200
#define KEY_DELETE 0x5300
/* Print Screen (E0 37), to a reader of releases only (displayd: a
   screenshot): kitty's CSI 57361 u; for the others it stays the keypad's
   asterisk it always was */
#define KEY_PRTSC  0x3700
/* a laptop's mute and volume keys (Fn + F1, F2, F3 on the BMAX Y11: E0
   20, E0 2E, E0 30), to a reader of releases only (displayd: the
   volume): kitty's CSI 57440, 57438, 57439 u; for the others nothing (not
   the letters their second bytes are) */
#define KEY_MUTE   0xE020
#define KEY_VOLDN  0xE02E
#define KEY_VOLUP  0xE030
/* the other multimedia keys (play, stop, next, previous, the browser's,
   the mail's, the calculator's, power, sleep, wake): nothing */
static int media_key(unsigned int k)
{
  return k == 0x10 || k == 0x19 || k == 0x21 || k == 0x22 || k == 0x24 || k == 0x32 ||
         k == 0x5E || k == 0x5F || k == 0x63 || (k >= 0x65 && k <= 0x6D);
}
#define CTRL_P   0x10
#define CTRL_N   0x0E

/* ---- keyboard layouts: the characters of the keys (by scan code):
   normal, with Shift, with AltGr (0: none). Letters follow Caps Lock. ---- */

struct layout_key { unsigned short code, normal, shift, altgr; };

static const struct layout_key layout_us[] = {
  {0x02,'1','!',0}, {0x03,'2','@',0}, {0x04,'3','#',0}, {0x05,'4','$',0},
  {0x06,'5','%',0}, {0x07,'6','^',0}, {0x08,'7','&',0}, {0x09,'8','*',0},
  {0x0A,'9','(',0}, {0x0B,'0',')',0}, {0x0C,'-','_',0}, {0x0D,'=','+',0},
  {0x1A,'[','{',0}, {0x1B,']','}',0}, {0x27,';',':',0}, {0x28,'\'','"',0},
  {0x29,'`','~',0}, {0x2B,'\\','|',0}, {0x33,',','<',0}, {0x34,'.','>',0},
  {0x35,'/','?',0}, {0x39,' ',' ',0}, {0x56,'\\','|',0}, {0,0,0,0}
};

static const struct layout_key layout_it[] = {
  {0x02,'1','!',0}, {0x03,'2','"',0}, {0x04,'3',0xA3,0}, {0x05,'4','$',0},
  {0x06,'5','%',0x20AC}, {0x07,'6','&',0}, {0x08,'7','/','{'},
  {0x09,'8','(','['}, {0x0A,'9',')',']'}, {0x0B,'0','=','}'},
  {0x0C,'\'','?','`'}, {0x0D,0xEC,'^','~'},
  {0x12,'e','E',0x20AC},
  {0x1A,0xE8,0xE9,'['}, {0x1B,'+','*',']'}, {0x27,0xF2,0xE7,'@'},
  {0x28,0xE0,0xB0,'#'}, {0x29,'\\','|',0xAC}, {0x2B,0xF9,0xA7,0},
  {0x33,',',';',0}, {0x34,'.',':',0}, {0x35,'-','_',0}, {0x39,' ',' ',0},
  {0x56,'<','>',0}, {0,0,0,0}
};

static const struct layout_key * layouts[] = { layout_us, layout_it };
static int layout = CONSOLE_LAYOUT_US;
static int altgr_key = 0;            /* right Alt held */

/* the letters of the US keyboard, by scan code (the same in both layouts) */
static const char letters[0x40] =
  "\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0qwertyuiop\0\0\0\0asdfghjkl\0\0\0\0\0zxcvbnm";

/* the character of a key in the current layout; 0 if it is not a
   character key there */
static unsigned int layout_char(unsigned int key)
{
  const struct layout_key * k;
  int shift = (control_keys & CK_SHIFT) != 0;
  int altgr = altgr_key || (control_keys & (CK_CTRL | CK_ALT)) == (CK_CTRL | CK_ALT);
  for (k = layouts[layout]; k->code; k++)
    if (k->code == key) {
      if (altgr) return k->altgr;
      if (k->normal >= 'a' && k->normal <= 'z') break;   /* a letter: below */
      return shift ? k->shift : k->normal;
    }
  if (key < sizeof letters && letters[key]) {
    int upper = shift ^ ((led_status & LED_CAPS_LOCK) != 0);
    if (altgr) return 0;
    return letters[key] - (upper ? 32 : 0);
  }
  return 0;
}

static int utf8_encode(unsigned int u, char * out)
{
  if (u < 0x80) { out[0] = u; return 1; }
  if (u < 0x800) { out[0] = 0xC0 | (u >> 6); out[1] = 0x80 | (u & 0x3F); return 2; }
  out[0] = 0xE0 | (u >> 12);
  out[1] = 0x80 | ((u >> 6) & 0x3F);
  out[2] = 0x80 | (u & 0x3F);
  return 3;
}

/* the cells of a line: its characters, not its bytes */
static int cells(const char * s, int n)
{
  int i, c = 0;
  for (i = 0; i < n; i++) if ((s[i] & 0xC0) != 0x80) c++;
  return c;
}

/* completed input waiting for readers, protected by `lock` */
static char queue[QUEUE_MAX];
static int queue_len = 0;
static int eof_pending = 0;

static int lock;        /* mutex for queue/eof_pending */
static int available;   /* V'd when input (or an end of file) is queued */

/* write to the screen through the kernel, without the C library */
static void raw_write(const char * s, int n)
{
#if defined(__aarch64__)
  register long x8 __asm__("x8") = 64;             /* Linux write */
  register long x0 __asm__("x0") = 1;
  register long x1 __asm__("x1") = (long)s;
  register long x2 __asm__("x2") = n;
  __asm__ volatile ("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2) : "memory");
#elif defined(__x86_64__)
  long ret;
  __asm__ volatile ("syscall" : "=a"(ret) : "a"(1L), "D"(1L), "S"(s), "d"((long)n)
		    : "rcx", "r11", "memory");
#else
  int ret = 4;  /* Linux write */
  __asm__ volatile ("int $0x80"
		    : "+a"(ret) : "b"(1), "c"(s), "d"(n) : "memory");
#endif
}

/* the line editor's drawing: nothing when echo is off (a password typed
   in line mode, termios's ICANON without ECHO, is edited unseen) */
static void ed_write(const char * s, int n)
{
  if (echo) raw_write(s, n);
}

static void queue_input(const char * s, int n, int eof)
{
  mynos_P(lock);
  if (queue_len + n > QUEUE_MAX) n = QUEUE_MAX - queue_len;
  memcpy(queue + queue_len, s, n);   /* memcpy uses no TLS: safe here */
  queue_len += n;
  if (eof) eof_pending = 1;
  mynos_V(lock);
  mynos_V(available);
}

/* the kernel console's answers to a program's questions (ESC [ 6n, the
   cursor's place; ESC [ c, what terminal this is): the program asked by
   writing to the screen, and waits for them on its input, as typed keys.
   Taken when it reads, or asks whether it may (select): it asked before.
   In line mode they would be typed into the line: dropped */
static void take_answers(void)
{
  char b[64];
  int n = mynos_answers(b, sizeof b);
  if (n > 0 && !canon) queue_input(b, n, 0);
}

/* the cursor back over n cells (Backspace moves it, erasing nothing) */
static void cursor_back(int n)
{
  static char back[LINE_MAX + 1];
  if (n <= 0) return;
  memset(back, '\b', n);
  ed_write(back, n);
}

/* the line from the cursor on drawn again, with `blank` cells cleared
   after it (what a deletion left), and the cursor back in its place */
static void redraw_tail(int blank)
{
  ed_write(line + cur, line_len - cur);
  ed_write("  ", blank);
  cursor_back(cells(line + cur, line_len - cur) + blank);
}

/* the character before or after the cursor: its first byte */
static int char_before(int i)
{
  if (i > 0) i--;
  while (i > 0 && (line[i] & 0xC0) == 0x80) i--;
  return i;
}
static int char_after(int i)
{
  if (i < line_len) i++;
  while (i < line_len && (line[i] & 0xC0) == 0x80) i++;
  return i;
}

/* text typed at the cursor: inserted, the rest of the line moved on */
static void insert(const char * s, int n)
{
  if (line_len + n >= LINE_MAX - 1) return;
  memmove(line + cur + n, line + cur, line_len - cur);
  memcpy(line + cur, s, n);
  line_len += n;
  ed_write(s, n);
  cur += n;
  if (cur < line_len) redraw_tail(0);
}

/* the bytes from..to taken out of the line, the cursor at `from` (on
   screen it is there already) */
static void delete_range(int from, int to)
{
  if (to <= from) return;
  memmove(line + from, line + to, line_len - to);
  line_len -= to - from;
  cur = from;
  redraw_tail(1);
}

/* replace the line on screen and in the buffer */
static void show_line(const char * s, int n)
{
  static char erase[3 * LINE_MAX];
  int i, shown = cells(line, line_len);
  ed_write(line + cur, line_len - cur);      /* to the line's end first */
  for (i = 0; i < shown; i++) {
    erase[3 * i] = '\b';
    erase[3 * i + 1] = ' ';
    erase[3 * i + 2] = '\b';
  }
  ed_write(erase, 3 * shown);
  memcpy(line, s, n);
  line_len = n;
  cur = n;
  ed_write(line, line_len);
}

/* add a line to the ring (under hist_lock); 0 if it repeats the last */
static int history_push(const char * s, int n)
{
  int last = (hist_count - 1) % HIST_MAX;
  if (n == 0 || n > LINE_MAX - 1) return 0;
  if (hist_count > 0 && history_len[last] == n &&
      !memcmp(history[last], s, n))
    return 0;                          /* same as the previous one */
  memcpy(history[hist_count % HIST_MAX], s, n);
  history_len[hist_count % HIST_MAX] = n;
  hist_count++;
  return 1;
}

static void history_add(void)
{
  mynos_P(hist_lock);
  if (history_push(line, line_len) &&
      pending_len + line_len + 1 <= QUEUE_MAX) {
    memcpy(pending + pending_len, line, line_len);
    pending[pending_len + line_len] = '\n';
    pending_len += line_len + 1;
  }
  mynos_V(hist_lock);
}

/* move in the history: -1 older, +1 newer */
static void history_move(int dir)
{
  int oldest = hist_count > HIST_MAX ? hist_count - HIST_MAX : 0;
  int pos = hist_pos + dir;
  if (pos < oldest || pos > hist_count) return;
  mynos_P(hist_lock);
  if (hist_pos == hist_count) {        /* leaving the new line: keep it */
    memcpy(scratch, line, line_len);
    scratch_len = line_len;
  }
  hist_pos = pos;
  if (pos == hist_count)
    show_line(scratch, scratch_len);
  else
    show_line(history[pos % HIST_MAX], history_len[pos % HIST_MAX]);
  mynos_V(hist_lock);
}

/* ---- the history file (main thread only: it uses the C library) ---- */

static int history_loaded = 0;

/* the last HIST_MAX lines of HISTORY_FILE into the ring; a file grown past
   twice that is rewritten with them only */
static void history_load(void)
{
  static char data[HISTORY_READ];
  int fd, n = 0, i, start, nlines = 0;
  long size;
  int begin[HIST_MAX];

  if ((fd = open(HISTORY_FILE, O_RDONLY)) < 0) return;
  size = lseek(fd, 0, SEEK_END);
  lseek(fd, size > HISTORY_READ ? size - HISTORY_READ : 0, SEEK_SET);
  n = read(fd, data, sizeof(data));
  close(fd);
  if (n <= 0) return;

  /* the start of each whole line; keep the last HIST_MAX */
  start = size > HISTORY_READ ? -1 : 0;      /* a cut first line is dropped */
  for (i = 0; i < n; i++)
    if (data[i] == '\n') {
      if (start >= 0 && i > start) {
	begin[nlines % HIST_MAX] = start;
	nlines++;
      }
      start = i + 1;
    }
  mynos_P(hist_lock);
  for (i = nlines > HIST_MAX ? nlines - HIST_MAX : 0; i < nlines; i++) {
    int b = begin[i % HIST_MAX], e = b;
    while (data[e] != '\n') e++;
    history_push(data + b, e - b);
  }
  hist_pos = hist_count;
  mynos_V(hist_lock);

  if (nlines > 2 * HIST_MAX &&
      (fd = open(HISTORY_FILE, O_WRONLY | O_TRUNC)) >= 0) {
    int b = begin[(nlines - HIST_MAX) % HIST_MAX];
    write(fd, data + b, n - b);
    close(fd);
  }
}

/* load the history once a disk is there, then append the new lines */
static void history_sync(void)
{
  static char out[QUEUE_MAX];
  struct stat st;
  int n, fd;

  if (!history_loaded) {
    if (stat("/home/user", &st) != 0) return;     /* no disk (yet) */
    history_load();
    history_loaded = 1;
  }
  mynos_P(hist_lock);
  n = pending_len;
  memcpy(out, pending, n);
  pending_len = 0;
  mynos_V(hist_lock);
  if (n > 0 &&
      (fd = open(HISTORY_FILE, O_WRONLY | O_CREAT | O_APPEND, 0644)) >= 0) {
    write(fd, out, n);
    close(fd);
  }
}

/* the layout: read from KEYMAP_FILE once there is a disk, written there
   when a client changes it (main thread) */
static int keymap_loaded = 0, keymap_saved = 1;

static void keymap_sync(void)
{
  struct stat st;
  int fd;
  if (!keymap_loaded) {
    char name[4] = { 0 };
    if (stat("/home/user", &st) != 0) return;
    keymap_loaded = 1;
    if (keymap_saved && (fd = open(KEYMAP_FILE, O_RDONLY)) >= 0) {
      read(fd, name, 2);
      close(fd);
      if (!strcmp(name, "it")) layout = CONSOLE_LAYOUT_IT;
      else if (!strcmp(name, "us")) layout = CONSOLE_LAYOUT_US;
    }
  }
  if (!keymap_saved && (fd = open(KEYMAP_FILE, O_WRONLY | O_CREAT | O_TRUNC, 0644)) >= 0) {
    write(fd, layout == CONSOLE_LAYOUT_IT ? "it\n" : "us\n", 3);
    close(fd);
    keymap_saved = 1;
  }
}

/* raw mode: the key goes to the program at once, as a terminal sends it */
static void raw_key(unsigned int c)
{
  const char * seq = NULL;
  char b;
  if (c & META) {
    queue_input("\033", 1, 0);
    c &= ~META;
  }
  if (c & ALT_TAB) {
    queue_input((c & SHIFTED) ? "\033[9;4u" : "\033[9;3u", 6, 0);
    return;
  }
  if (c & CTRL_SYM) {
    char s[16];
    unsigned int ch = c & 0x7F;
    int n = 0;
    s[n++] = '\033';
    s[n++] = '[';
    if (ch >= 100) s[n++] = '0' + ch / 100;
    s[n++] = '0' + ch / 10 % 10;
    s[n++] = '0' + ch % 10;
    s[n++] = ';';
    s[n++] = (c & SHIFTED) ? '6' : '5';
    s[n++] = 'u';
    queue_input(s, n, 0);
    return;
  }
  if (c & FKEY) {                     /* (no C library: the keyboard thread) */
    char s[12];
    unsigned int num = fkey_num[c & 0x0F];
    int n = 0;
    s[n++] = '\033';
    s[n++] = '[';
    s[n++] = '0' + num / 10;
    s[n++] = '0' + num % 10;
    if (c & SHIFTED) { s[n++] = ';'; s[n++] = '2'; }
    s[n++] = '~';
    queue_input(s, n, 0);
    return;
  }
  if (c & CTRL_ALT) {                 /* as xterm: the modifier 7 (8 with Shift) */
    unsigned int k = c & ~(CTRL_ALT | SHIFTED);
    char a = k == KEY_UP ? 'A' : k == KEY_DOWN ? 'B' : k == KEY_RIGHT ? 'C' : k == KEY_LEFT ? 'D' : 0;
    if (a) {
      char s[7] = { '\033', '[', '1', ';', (c & SHIFTED) ? '8' : '7', a, 0 };
      queue_input(s, 6, 0);
      return;
    }
    if ((c & ~CTRL_ALT) == KEY_END) queue_input("\033[1;7F", 6, 0);
    if ((c & ~CTRL_ALT) == KEY_HOME) queue_input("\033[1;7H", 6, 0);     /* who is at the screen: displayd (mynos-t6ra.4) */
    /* Page Up / Down: a window's zoom in displayd (mynos-1jx1) */
    if ((c & ~CTRL_ALT) == KEY_PGUP) queue_input("\033[5;7~", 6, 0);
    if ((c & ~CTRL_ALT) == KEY_PGDN) queue_input("\033[6;7~", 6, 0);
    /* Esc (CSI u): the keys and the pointer taken from a window (mynos-ep9e) */
    if ((c & ~CTRL_ALT) == 27) queue_input("\033[27;7u", 7, 0);
    return;
  }
  if (c & CTRLED) {                    /* as xterm: the modifier 5 */
    switch (c & ~CTRLED) {
    case KEY_UP:    seq = "\033[1;5A"; break;
    case KEY_DOWN:  seq = "\033[1;5B"; break;
    case KEY_RIGHT: seq = "\033[1;5C"; break;
    case KEY_LEFT:  seq = "\033[1;5D"; break;
    case KEY_HOME:  seq = "\033[1;5H"; break;
    case KEY_END:   seq = "\033[1;5F"; break;
    }
    if (seq) queue_input(seq, strlen(seq), 0);
    return;
  }
  if (c & SHIFTED) {                   /* as xterm: the modifier 2 */
    switch (c & ~SHIFTED) {
    case KEY_UP:    seq = "\033[1;2A"; break;
    case KEY_DOWN:  seq = "\033[1;2B"; break;
    case KEY_RIGHT: seq = "\033[1;2C"; break;
    case KEY_LEFT:  seq = "\033[1;2D"; break;
    case KEY_HOME:  seq = "\033[1;2H"; break;
    case KEY_END:   seq = "\033[1;2F"; break;
    }
    if (seq) queue_input(seq, strlen(seq), 0);
    return;
  }
  switch (c) {
  case KEY_UP:     seq = "\033[A"; break;
  case KEY_DOWN:   seq = "\033[B"; break;
  case KEY_RIGHT:  seq = "\033[C"; break;
  case KEY_LEFT:   seq = "\033[D"; break;
  case KEY_HOME:   seq = "\033[H"; break;
  case KEY_END:    seq = "\033[F"; break;
  case KEY_PGUP:   seq = "\033[5~"; break;
  case KEY_PGDN:   seq = "\033[6~"; break;
  case KEY_INSERT: seq = "\033[2~"; break;
  case 0x0F00: seq = "\033[Z"; break;    /* Shift-Tab, as xterm's */
  case KEY_DELETE: seq = "\033[3~"; break;
  case KEY_PRTSC:  seq = "\033[57361u"; break;
  case KEY_MUTE:   seq = "\033[57440u"; break;
  case KEY_VOLDN:  seq = "\033[57438u"; break;
  case KEY_VOLUP:  seq = "\033[57439u"; break;
  }
  if (seq) {
    queue_input(seq, strlen(seq), 0);
    return;
  }
  if (c & UNI) {
    char u[4];
    int n = utf8_encode(c & ~UNI, u);
    queue_input(u, n, 0);
    if (echo) raw_write(u, n);
    return;
  }
  if (c > 0xFF) return;
  b = (char)c;
  if (b == '\n') b = '\r';
  /* Backspace sends DEL, as terminals do; Ctrl-H stays itself (help, in
     Emacs's) */
  else if (b == 0x08 && !(control_keys & CK_CTRL)) b = 0x7F;
  queue_input(&b, 1, 0);
  if (echo && b >= ' ' && b < 0x7F) raw_write(&b, 1);
}

/* ---- key releases (CONSOLE_RELEASES), queued under input_lock ---- */

/* ESC [ num ; mod:3 final, without the C library (the keyboard thread) */
static void queue_release_mod(unsigned int num, int mod, char final)
{
  char s[24], digits[12];
  int n = 0, d = 0;
  s[n++] = '\033';
  s[n++] = '[';
  do { digits[d++] = '0' + num % 10; num /= 10; } while (num > 0);
  while (d > 0) s[n++] = digits[--d];
  s[n++] = ';';
  s[n++] = '0' + mod;
  s[n++] = ':';
  s[n++] = '3';
  s[n++] = final;
  queue_input(s, n, 0);
}

static void queue_release(unsigned int num, char final)
{
  queue_release_mod(num, 1, final);
}

/* the release of a key whose press was c (as raw_key got it) */
static void release_key(unsigned int c)
{
  if (canon || !releases) return;
  c &= ~META;                          /* (its ESC came with the press) */
  if (c & FKEY) {
    queue_release_mod(fkey_num[c & 0x0F], (c & SHIFTED) ? 2 : 1, '~');
    return;
  }
  if (c & ALT_TAB) {
    queue_release_mod(9, (c & SHIFTED) ? 4 : 3, 'u');
    return;
  }
  if (c & CTRL_SYM) {
    queue_release_mod(c & 0x7F, (c & SHIFTED) ? 6 : 5, 'u');
    return;
  }
  if (c & CTRL_ALT) {
    unsigned int k = c & ~(CTRL_ALT | SHIFTED);
    char a = k == KEY_UP ? 'A' : k == KEY_DOWN ? 'B' : k == KEY_RIGHT ? 'C' : k == KEY_LEFT ? 'D' : 0;
    if (a) queue_release_mod(1, (c & SHIFTED) ? 8 : 7, a);
    else if ((c & ~CTRL_ALT) == KEY_END) queue_release_mod(1, 7, 'F');
    else if ((c & ~CTRL_ALT) == KEY_HOME) queue_release_mod(1, 7, 'H');
    return;
  }
  if (c & CTRLED) {
    switch (c & ~CTRLED) {
    case KEY_UP:    queue_release_mod(1, 5, 'A'); return;
    case KEY_DOWN:  queue_release_mod(1, 5, 'B'); return;
    case KEY_RIGHT: queue_release_mod(1, 5, 'C'); return;
    case KEY_LEFT:  queue_release_mod(1, 5, 'D'); return;
    case KEY_HOME:  queue_release_mod(1, 5, 'H'); return;
    case KEY_END:   queue_release_mod(1, 5, 'F'); return;
    }
    return;
  }
  if (c & SHIFTED) {
    switch (c & ~SHIFTED) {
    case KEY_UP:    queue_release_mod(1, 2, 'A'); return;
    case KEY_DOWN:  queue_release_mod(1, 2, 'B'); return;
    case KEY_RIGHT: queue_release_mod(1, 2, 'C'); return;
    case KEY_LEFT:  queue_release_mod(1, 2, 'D'); return;
    case KEY_HOME:  queue_release_mod(1, 2, 'H'); return;
    case KEY_END:   queue_release_mod(1, 2, 'F'); return;
    }
    return;
  }
  switch (c) {
  case KEY_UP:     queue_release(1, 'A'); return;
  case KEY_DOWN:   queue_release(1, 'B'); return;
  case KEY_RIGHT:  queue_release(1, 'C'); return;
  case KEY_LEFT:   queue_release(1, 'D'); return;
  case KEY_HOME:   queue_release(1, 'H'); return;
  case KEY_END:    queue_release(1, 'F'); return;
  case KEY_PGUP:   queue_release(5, '~'); return;
  case KEY_PGDN:   queue_release(6, '~'); return;
  case KEY_INSERT: queue_release(2, '~'); return;
  case KEY_DELETE: queue_release(3, '~'); return;
  }
  if (c & UNI) queue_release(c & ~UNI, 'u');
  else if (c <= 0xFF)
    queue_release(c == '\n' ? '\r' : c == 0x08 ? 0x7F : c, 'u');
}

/* the serial port's keys in raw mode come as bytes: a key is whole at
   the end of a character (UTF-8) or of a sequence (ESC [ ... final),
   and a terminal sends no releases: each key is released at once */
static void serial_release(unsigned char b)
{
  static char seq[16];
  static int seq_len = 0, utf_left = 0;
  static unsigned int code = 0;
  if (canon || !releases) { seq_len = utf_left = 0; return; }
  if (seq_len > 0) {
    if (seq_len < (int)sizeof seq) seq[seq_len++] = b;
    if (seq_len == 2 && b != '[') {              /* ESC and a key: Alt */
      seq_len = 0;
      return;
    }
    if (seq_len > 2 && b >= 0x40 && b <= 0x7E) { /* the final byte */
      int num = 0, i;
      for (i = 2; i < seq_len - 1 && seq[i] >= '0' && seq[i] <= '9'; i++)
        num = num * 10 + seq[i] - '0';
      if (b == '~') queue_release(num, '~');
      else if (seq_len == 3 && b >= 'A' && b <= 'H') queue_release(1, b);
      seq_len = 0;
    }
    return;
  }
  if (utf_left > 0) {
    code = (code << 6) | (b & 0x3F);
    if (--utf_left == 0) queue_release(code, 'u');
    return;
  }
  if (b == 0x1B) { seq[0] = b; seq_len = 1; }
  else if ((b & 0xE0) == 0xC0) { code = b & 0x1F; utf_left = 1; }
  else if ((b & 0xF0) == 0xE0) { code = b & 0x0F; utf_left = 2; }
  else if ((b & 0xF8) == 0xF0) { code = b & 0x07; utf_left = 3; }
  else if (b < 0x80) queue_release(b, 'u');
}

static void key_typed(unsigned int c)
{
  if (!canon) {
    raw_key(c);
    return;
  }
  c &= ~(SHIFTED | CTRL_ALT | META | CTRLED);   /* line editing: an arrow is an arrow */
  if (c == KEY_UP || c == CTRL_P) {
    if (echo) history_move(-1);        /* (unseen, no history: a password) */
  } else if (c == KEY_DOWN || c == CTRL_N) {
    if (echo) history_move(+1);
  } else if (c == KEY_LEFT) {         /* the cursor along the line */
    if (cur > 0) { cur = char_before(cur); ed_write("\b", 1); }
  } else if (c == KEY_RIGHT) {
    int to = char_after(cur);
    ed_write(line + cur, to - cur);
    cur = to;
  } else if (c == KEY_HOME || c == 0x01) {   /* Home, Ctrl-A */
    cursor_back(cells(line, cur));
    cur = 0;
  } else if (c == KEY_END || c == 0x05) {    /* End, Ctrl-E */
    ed_write(line + cur, line_len - cur);
    cur = line_len;
  } else if (c == '\n' || c == '\r') {
    ed_write("\n", 1);
    if (echo) {                        /* an unseen line stays out of the history */
      history_add();
      hist_pos = hist_count;
    }
    line[line_len++] = '\n';
    queue_input(line, line_len, 0);
    line_len = cur = 0;
  } else if (c == 0x08) {              /* backspace: a whole character */
    if (cur > 0) {
      int from = char_before(cur);
      ed_write("\b", 1);
      delete_range(from, cur);
    }
  } else if (c == KEY_DELETE) {        /* the character under the cursor */
    delete_range(cur, char_after(cur));
  } else if (c & UNI) {
    char u[4];
    insert(u, utf8_encode(c & ~UNI, u));
  } else if (c == 0x04) {              /* Ctrl-D */
    if (line_len == 0)
      queue_input("", 0, 1);           /* end of file */
    else {
      queue_input(line, line_len, 0);  /* flush the partial line */
      line_len = cur = 0;
    }
  } else if (c >= 0x20 && c < 0x7F) {
    char ch = (char)c;
    insert(&ch, 1);
  }
}

/* keys from the keyboard and the serial port, one at a time */
static int input_lock;
static int reader = 0;               /* whose read is served (take_input), */
static volatile int interrupted = 0; /* and must end: Ctrl-C, which it handles */
static long long mono_ms(void);
static int looking_back = 0;         /* the screen shows the scrollback */

/* a change of mode (under input_lock: no key comes meanwhile). To raw mode,
   what was typed of a line not ended yet is input, as on a Unix terminal:
   a command typed while a program runs is found by the shell's editor at
   its next prompt (it stayed here, and the next line mode cleared it:
   mynos-8nx6). A line typed unseen (a password) is not handed on */
static void set_canon(int on)
{
  if (!on && canon) {
    if (echo && line_len > 0) queue_input(line, line_len, 0);
    line_len = cur = 0;
    hist_pos = hist_count;
  }
  canon = on;
}

static void input(unsigned int c)
{
  mynos_P(input_lock);
  if (looking_back) {                 /* any other key: the live screen */
    raw_write("\033[?0v", 5);
    looking_back = 0;
  }
  if ((c == 0x03 || c == 0x1A || c == 0x1C) && isig && foreground < 0) {
    /* a process group (tcsetpgrp): it stays in front, its shell does the
       rest; a read of one that handles SIGINT ends (EINTR) */
    int group = -foreground, pid = reader;
    if (c != 0x1C) raw_write(c == 0x03 ? "^C\n" : "^Z\n", 3);
    line_len = cur = 0;
    mynos_P(lock);
    queue_len = 0;
    mynos_V(lock);
    if (c == 0x03 && pid > 0 && mynos_group(MYNOS_GROUP_OF, pid, 0) == group &&
        (proc_flags(pid) & MYNOS_PROC_SIGINT)) interrupted = pid;
    mynos_signalTree(-group, c == 0x03 ? SIGINT : c == 0x1A ? SIGTSTP : SIGQUIT);
    mynos_V(available);
  } else if ((c == 0x03 || c == 0x1A) && isig && foreground > 0) {
    /* Ctrl-C, Ctrl-Z: the program the shell waits for, and all it started
       (a script's programs), end or stop; what was typed for it is
       dropped. Everything here first: its shell goes on at once */
    int pid = foreground, own = c == 0x03 && (proc_flags(pid) & MYNOS_PROC_SIGINT);
    /* a program that handles SIGINT goes on (its read ends, EINTR), still
       the one in front; a second Ctrl-C within a second ends it whatever
       it does with the first */
    static int last_pid;
    static long long last_ms;
    int again = own && pid == last_pid && mono_ms() - last_ms < 1000;
    if (own) { last_pid = pid; last_ms = mono_ms(); }
    if (!own || again) foreground = 0;
    raw_write(c == 0x03 ? "^C\n" : "^Z\n", 3);
    line_len = cur = 0;
    mynos_P(lock);
    queue_len = 0;
    mynos_V(lock);
    if (c == 0x1A) keep_mode(pid);
    if (own && !again && reader == pid) interrupted = pid;
    mynos_signalTree(pid, c != 0x03 ? SIGSTOP : again ? SIGKILL : SIGINT);
    mynos_V(available);                /* a read it was waiting in ends, or is put aside */
  } else
    key_typed(c);
  mynos_V(input_lock);
}

/* whether a process may read: not one behind the group in front (the
   system's group, nobody put there, always); nor one of another session,
   whose terminal this is not, as Unix's controlling terminal (a tmux
   server, given the console by its client: SCM_RIGHTS) */
static int in_front(int pid)
{
  if (mode_system && system_holds()) return 1;      /* (nobody puts it behind) */
  int f = foreground, g, s;
  if (f >= 0 || pid <= 0) return 1;
  g = mynos_group(MYNOS_GROUP_OF, pid, 0);
  if (g <= MYNOS_GROUP_SYSTEM || g == -f) return 1;
  s = mynos_group(MYNOS_SESSION_OF, -f, 0);
  return s >= 0 && mynos_group(MYNOS_SESSION_OF, pid, 0) != s;
}

/* a group a caller may put in front: there is one, in its session */
static int group_of_session(int group, int caller)
{
  static mynos_process_t ps[256];      /* (the main thread's) */
  int n = mynos_processes(ps, 256), s = mynos_group(MYNOS_SESSION_OF, caller, 0), i;
  if (group <= MYNOS_GROUP_SYSTEM) return 0;
  for (i = 0; i < n; i++)
    if (mynos_group(MYNOS_GROUP_OF, ps[i].pid, 0) == group &&
        mynos_group(MYNOS_SESSION_OF, ps[i].pid, 0) == s) return 1;
  return 0;
}

/* a pid a caller may name as its foreground program: its child */
static int child_of(int pid, int parent)
{
  mynos_process_t ps[128];
  int n = mynos_processes(ps, 128), i;
  for (i = 0; i < n; i++)
    if (ps[i].pid == pid) return ps[i].ppid == parent;
  return 0;
}

/* what each key's press sent, by scan code (grey keys apart), for its
   release (keyboard thread only) */
static unsigned int pressed[2][128];

/* a key's scan code as it is (CONSOLE_SCANCODES): ESC [ > code k, code
   0xE000 + byte for a grey key; without the C library (the keyboard
   thread) */
static void queue_scancode(unsigned int code)
{
  char s[16], digits[12];
  int n = 0, d = 0;
  s[n++] = '\033';
  s[n++] = '[';
  s[n++] = '>';
  do { digits[d++] = '0' + code % 10; code /= 10; } while (code > 0);
  while (d > 0) s[n++] = digits[--d];
  s[n++] = 'k';
  mynos_P(input_lock);
  queue_input(s, n, 0);
  mynos_V(input_lock);
}

/* one byte of scan code set 1, from the PC's keyboard or translated from
   a virtio keyboard's key codes (both threads, one at a time: kb_lock) */
static int kb_lock;
static void scancode(unsigned int key)
{
  static int extended = 0;
  unsigned int c = 0;
  int ext;
  if (key == 0xE0) {                   /* prefix of the grey keys */
    extended = 1;
    return;
  }
  /* the key as it is, for those who asked (not the keyboard's "fake
     shifts" around the grey keys) */
  if (!canon && scancodes &&
      !(extended && (key == 0x2A || key == 0xAA || key == 0x36 || key == 0xB6)))
    queue_scancode((extended ? 0xE000 : 0) | key);
  if (extended && (key == 0x2A || key == 0xAA || key == 0x36 || key == 0xB6)) {
    /* the keyboard's "fake shifts" around the grey keys: not the user's */
  } else if (extended && (key == 0x38 || key == 0xB8))
    altgr_key = key == 0x38;           /* right Alt: AltGr */
  else if (extended && (key & 0x7F) == 0x37 && releases)
    c = KEY_PRTSC;
  else if (extended && ((key & 0x7F) == 0x20 || (key & 0x7F) == 0x2E || (key & 0x7F) == 0x30))
    c = releases ? 0xE000 | (key & 0x7F) : 0;
  else if (extended && media_key(key & 0x7F))
    c = 0;
  /* the grey keys are themselves even with Num Lock on (the keypad
     shares their scan codes) */
  else if (extended && (key == 0x48 || key == 0x50 || key == 0x4B ||
			key == 0x4D || key == 0x47 || key == 0x4F ||
			key == 0x49 || key == 0x51 || key == 0x52 || key == 0x53))
    c = key << 8;
  else if (!extended && fkey_of(key & 0x7F))
    c = FKEY | fkey_of(key & 0x7F);
  else if (!extended && (key & 0x7F) == 0x0F && !canon && releases &&
           (control_keys & (CK_CTRL | CK_ALT)) == CK_ALT && !altgr_key)
    c = ALT_TAB | ((control_keys & CK_SHIFT) ? SHIFTED : 0);
  /* Ctrl-Alt-Backspace: Ctrl-Alt-End's twin (the graphical session ends),
     for keyboards whose End is not to be had with Ctrl and Alt held (a
     Pi 500's, behind its Fn key) */
  else if (!extended && (key & 0x7F) == 0x0E && !altgr_key &&
           (control_keys & (CK_CTRL | CK_ALT)) == (CK_CTRL | CK_ALT))
    c = KEY_END;
  else if (!extended && (key & 0x7F) == 0x01 && !canon && releases && !altgr_key &&
           (control_keys & (CK_CTRL | CK_ALT)) == (CK_CTRL | CK_ALT))
    c = CTRL_ALT | 27;
  else if (!extended && key < 0x80 && (control_keys & (CK_CTRL | CK_ALT)) == CK_CTRL && !altgr_key &&
           ctrl_sym(key))
    c = CTRL_SYM | ctrl_sym(key) | ((control_keys & CK_SHIFT) ? SHIFTED : 0);
  else if (!extended && key < 0x80 &&
	   ((control_keys & (CK_CTRL | CK_ALT)) == 0 ||
	    (control_keys & (CK_CTRL | CK_ALT)) == (CK_CTRL | CK_ALT)) &&
	   key != 0x53 && (c = layout_char(key)) != 0)
    /* Ctrl + Alt is AltGr too, for keyboards without it (key 0x53, Delete,
       is left to Ctrl + Alt + Delete) */
    c = c >= 0x80 ? (UNI | c) : c;
  else if (!extended && key < 0x80 && (control_keys & (CK_CTRL | CK_ALT)) == CK_ALT &&
           !altgr_key && (c = layout_char(key)) != 0) {
    keymap_translate(key);             /* (its state: the locks) */
    c = META | (c >= 0x80 ? (UNI | c) : c);
  } else
    c = keymap_translate(key);
  ext = extended;
  extended = 0;
  /* Ctrl+Alt+arrows, with Shift or not (xterm's modifiers 7 and 8):
     displayd's workspaces, a laptop's backlight (mynos-3ko8) */
  if ((control_keys & (CK_CTRL | CK_ALT)) == (CK_CTRL | CK_ALT) &&
      (c == KEY_UP || c == KEY_DOWN || c == KEY_LEFT || c == KEY_RIGHT))
    c |= CTRL_ALT | ((control_keys & CK_SHIFT) ? SHIFTED : 0);
  else if ((control_keys & CK_SHIFT) && (c == KEY_UP || c == KEY_DOWN || c == KEY_LEFT ||
				    c == KEY_RIGHT || c == KEY_HOME || c == KEY_END || (c & FKEY)))
    c |= SHIFTED;
  else if ((control_keys & (CK_CTRL | CK_ALT | CK_SHIFT)) == CK_CTRL &&
           (c == KEY_UP || c == KEY_DOWN || c == KEY_LEFT || c == KEY_RIGHT || c == KEY_HOME || c == KEY_END))
    c |= CTRLED;
  else if ((control_keys & (CK_CTRL | CK_ALT)) == (CK_CTRL | CK_ALT) &&
           (c == KEY_END || c == KEY_HOME || c == KEY_PGUP || c == KEY_PGDN))
    c |= CTRL_ALT;
  /* a key let go: its release, if its press sent something */
  if (key & 0x80) {
    unsigned int was = pressed[ext][key & 0x7F];
    pressed[ext][key & 0x7F] = 0;
    if (was) {
      mynos_P(input_lock);
      release_key(was);
      mynos_V(input_lock);
    }
    return;
  }
  /* Shift + Page Up / Page Down: the scrollback, in every mode */
  if ((c == KEY_PGUP || c == KEY_PGDN) && (control_keys & CK_SHIFT)) {
    mynos_P(input_lock);
    raw_write(c == KEY_PGUP ? "\033[?1v" : "\033[?2v", 5);
    looking_back = 1;
    mynos_V(input_lock);
    return;
  }
  if (c != 0) {
    /* held, the key repeats; if it now sends something else (Shift
       pressed meanwhile), what it sent before is released */
    unsigned int was = pressed[ext][key];
    if (was && was != c) {
      mynos_P(input_lock);
      release_key(was);
      mynos_V(input_lock);
    }
    pressed[ext][key] = c;
    input(c);
  }
}

/* the PC's keyboard (IRQ 1) */
static void * keyboard_thread(void * arg)
{
  int irq = (int)arg;
  while (1) {
    unsigned int key;
    mynos_P(irq);
    key = inportb(0x60);
    outportb(0x20, 0x20);
    mynos_P(kb_lock);
    scancode(key);
    mynos_V(kb_lock);
  }
  return NULL;
}

/* ---- a virtio keyboard (doc/decisions/virtio.md) ---- */

/* Linux's key codes (virtio-input's): those below 89 are the scan codes
   of set 1; the grey keys are set 1's with the 0xE0 prefix */
static int linux_to_set1(unsigned int code, int * extended)
{
  static const struct { unsigned short code, sc; } grey[] = {
    {96, 0x1C}, {97, 0x1D}, {98, 0x35}, {100, 0x38}, {102, 0x47}, {103, 0x48},
    {104, 0x49}, {105, 0x4B}, {106, 0x4D}, {107, 0x4F}, {108, 0x50}, {109, 0x51},
    {110, 0x52}, {111, 0x53}, {125, 0x5B}, {126, 0x5C}, {0, 0} };
  int i;
  *extended = 0;
  if (code > 0 && code < 89) return code;
  for (i = 0; grey[i].code; i++)
    if (grey[i].code == code) { *extended = 1; return grey[i].sc; }
  return -1;
}

static virtio_dev_t vkbd;
static virtq_t vkbd_q;

#define VEV_KEY 1
#define VIRTIO_INPUT_CFG_EV_BITS 0x11
#define VEV_REL 2
#define VEV_ABS 3

/* does this input device report events of [type]? (its configuration:
   select EV_BITS, subsel type, then size) */
static int vinput_has(virtio_dev_t * d, int type)
{
  *(volatile unsigned char *)(d->device + 0) = VIRTIO_INPUT_CFG_EV_BITS;
  *(volatile unsigned char *)(d->device + 1) = type;
  return virtio_config8(d, 2) != 0;
}

/* the first virtio input device that has keys and no pointer: 0, or -1 */
static int vkbd_find(void)
{
  int i;
  for (i = 0; i < 8; i++) {
    if (virtio_find(VIRTIO_INPUT, i, &vkbd) < 0) return -1;
    if (vinput_has(&vkbd, VEV_KEY) && !vinput_has(&vkbd, VEV_REL) &&
        !vinput_has(&vkbd, VEV_ABS))
      return 0;
  }
  return -1;
}

#define VKBD_EVENTS 64
static void * vkbd_thread(void * arg)
{
  struct ev { unsigned short type, code; unsigned int value; } * ev;
  unsigned long phys;
  int irq = (int)arg, i, id;
  ev = virtio_dma(1, &phys);
  for (i = 0; i < VKBD_EVENTS && i < vkbd_q.size; i++) {
    virtq_buf_t b = { phys + i * sizeof *ev, sizeof *ev, 1 };
    virtq_add(&vkbd_q, &b, 1);
  }
  virtio_ready(&vkbd);
  virtq_kick(&vkbd_q);
  while (1) {
    while ((id = virtq_get(&vkbd_q, NULL)) >= 0) {
      /* one descriptor per event: the id is its buffer */
      struct ev e = ev[id];
      virtq_buf_t b = { phys + id * sizeof *ev, sizeof *ev, 1 };
      virtq_add(&vkbd_q, &b, 1);
      if (e.type == VEV_KEY) {
        int extended, sc = linux_to_set1(e.code, &extended);
        if (sc >= 0) {
          mynos_P(kb_lock);
          if (extended) scancode(0xE0);
          scancode(sc | (e.value == 0 ? 0x80 : 0));    /* 0: released */
          mynos_V(kb_lock);
        }
      }
    }
    virtq_kick(&vkbd_q);
    if (irq >= 0) {
      mynos_P(irq);
      virtio_isr(&vkbd);
      mynos_enableIrq(vkbd.irq);
    } else
      mynos_sleep(10000);
  }
  return NULL;
}

/* ---- the second serial port: a terminal's bytes ---- */

#define COM2 0x2F8
/* its interrupt line: the PC's IRQ 3. On AArch64 the kernel answers
   COM2's ports with the UART (a PL011, its line 1), whose interrupt is
   level-triggered: registered as such (masked by the kernel at each
   interrupt, unmasked here once the bytes are read) */
#ifdef __aarch64__
#define COM2_IRQ 1
#define COM2_REG (COM2_IRQ | MYNOS_IRQ_PCI)
#else
#define COM2_IRQ 3
#define COM2_REG COM2_IRQ
#endif

/* is there a UART at COM2? its scratch register keeps what is written */
static int serial_present(void)
{
  if (inportb(COM2 + 5) == 0xFF) return 0;
  outportb(COM2 + 7, 0x5A);
  if (inportb(COM2 + 7) != 0x5A) return 0;
  outportb(COM2 + 7, 0xA5);
  return inportb(COM2 + 7) == 0xA5;
}

static void * serial_thread(void * arg)
{
  int irq = (int)arg;
  int esc = 0, param = 0, last_cr = 0;
  unsigned int u = 0;
  int u_left = 0;
  while (1) {
    int budget = 4096;                 /* never spin on a port gone wrong */
    mynos_P(irq);
    while (budget-- > 0 && inportb(COM2 + 5) != 0xFF && (inportb(COM2 + 5) & 1)) {
      unsigned char b = inportb(COM2);
      if (!canon) {                    /* raw: as the terminal sends them */
	char ch = (char)b;
	if (isig && (foreground > 0 ? b == 0x03 || b == 0x1A       /* Ctrl-C, Ctrl-Z */
		     : foreground < 0 && (b == 0x03 || b == 0x1A || b == 0x1C))) {
	  input(b);
	  continue;
	}
	mynos_P(input_lock);
	queue_input(&ch, 1, 0);
	if (echo && (b >= ' ' && b != 0x7F)) raw_write(&ch, 1);
	serial_release(b);
	mynos_V(input_lock);
	continue;
      }
      /* line editing: escape sequences, UTF-8, Enter, Backspace */
      if (esc == 1) { esc = (b == '[' || b == 'O') ? 2 : 0; param = 0; continue; }
      if (esc == 2) {
	if (b >= '0' && b <= '9') { param = param * 10 + b - '0'; continue; }
	esc = 0;
	if (b == 'A') input(KEY_UP);
	else if (b == 'B') input(KEY_DOWN);
	else if (b == 'C') input(KEY_RIGHT);
	else if (b == 'D') input(KEY_LEFT);
	else if (b == 'H' || (b == '~' && (param == 1 || param == 7))) input(KEY_HOME);
	else if (b == 'F' || (b == '~' && (param == 4 || param == 8))) input(KEY_END);
	else if (b == '~' && param == 3) input(KEY_DELETE);
	continue;                      /* others: not for line editing */
      }
      if (u_left > 0) {
	if ((b & 0xC0) == 0x80) {
	  u = (u << 6) | (b & 0x3F);
	  if (--u_left == 0 && u >= 0x80) input(UNI | u);
	  continue;
	}
	u_left = 0;
      }
      if (b == 0x1B) esc = 1;
      else if ((b & 0xE0) == 0xC0) { u = b & 0x1F; u_left = 1; }
      else if ((b & 0xF0) == 0xE0) { u = b & 0x0F; u_left = 2; }
      else if (b >= 0x80) ;            /* longer or broken: dropped */
      else if (b == '\r') input('\n');
      else if (b == '\n') { if (!last_cr) input('\n'); }
      else if (b == 0x7F || b == 0x08) input(0x08);
      else input(b);
      last_cr = b == '\r';
    }
#ifdef __aarch64__
    mynos_enableIrq(COM2_IRQ);         /* read: the line again */
#else
    outportb(0x20, 0x20);
#endif
  }
  return NULL;
}

/* take up to n bytes of queued input; 0 = end of file, or no input
   within timeout_ms (if > 0) */
/* the process whose read take_input is serving: if it ends meanwhile
   (Ctrl-C kills it), the read is given up, and the next line is not
   swallowed by a dead reader; if it is stopped (Ctrl-Z), the read is put
   aside until it goes on */
#define READER_GONE (-1)
#define READER_STOPPED (-2)
/* a read of the program that has the raw mode (mode_owner: displayd for a
   session, kilo) waits while another program's is served: that one is put
   aside (mynos-tp8e) */
#define READER_ASIDE (-3)
/* its program handles the Ctrl-C that has just been typed: the read ends,
   an error (interrupted) that libmynos makes EINTR */
#define READER_INTERRUPTED (-4)
static volatile int owner_waits = 0;

static int reader_state(int pid)
{
  int f;
  if (pid <= 0) return 0;
  f = proc_flags(pid);
  return !(f & MYNOS_PROC_ALIVE) ? READER_GONE
         : (f & MYNOS_PROC_STOPPED) || !in_front(pid) ? READER_STOPPED : 0;
}

/* the read being served: go on (0), or why not */
static int serving_state(void)
{
  if (reader && interrupted == reader) return READER_INTERRUPTED;
  return owner_waits ? READER_ASIDE : reader_state(reader);
}

static int take_input(char * buf, int n, int timeout_ms)
{
  int got, waited = 0, state;
 again:
  if (timeout_ms > 0) {
    while (mynos_tryP(available) != 0) {
      if (waited >= timeout_ms) return 0;
      mynos_sleep(10000);
      waited += 10;
    }
  } else
    mynos_P(available);
  mynos_P(lock);
  if ((state = serving_state()) < 0) {   /* ended, stopped or put aside meanwhile: */
    mynos_V(lock);                     /* the input stays for the next one */
    mynos_V(available);
    return state;
  }
  /* every piece of input V'd `available`, and a read takes them all at
     once: the V's of what an earlier read took wake us to an empty queue
     (a burst of bytes from the serial port, a paste). Not an end of file:
     wait again */
  if (queue_len == 0 && !eof_pending) {
    mynos_V(lock);
    if ((state = serving_state()) < 0) return state;  /* woken by Ctrl-C, Ctrl-Z */
    goto again;
  }
  if (queue_len == 0 && eof_pending) {
    eof_pending = 0;
    mynos_V(lock);
    return 0;
  }
  got = queue_len < n ? queue_len : n;
  memcpy(buf, queue, got);
  memmove(queue, queue + got, queue_len - got);
  queue_len -= got;
  if (queue_len > 0 || eof_pending)
    mynos_V(available);   /* more for the next reader */
  mynos_V(lock);
  return got;
}

/* input a read took back at the queue's head: its reader ended before
   the answer reached it */
static void give_back(const char * buf, int n)
{
  if (n <= 0) return;
  mynos_P(lock);
  if (queue_len + n > QUEUE_MAX) n = QUEUE_MAX - queue_len;
  memmove(queue + n, queue, queue_len);
  memcpy(queue, buf, n);
  queue_len += n;
  mynos_V(lock);
  mynos_V(available);
}

/* Reads wait in a queue, served one at a time by their own thread: the
   main loop goes on answering the other requests meanwhile. (It used to
   wait for the input itself: a program whose thread was reading could
   not change the mode back, nor end, until a key came, and that key went
   to it, lost to the shell.) A read whose program has ended gets
   nothing: the input stays for the next one. One whose program is stopped
   is held: passed over until that program is in the foreground again.

   The program that has set the raw mode comes first, whatever was queued
   before: a session started with the shell not waiting for it (gui &,
   or gui through ssh) has displayd read the keys while sh's own read,
   with no time limit, is there already. Served in order, displayd's
   timed reads never ended until a key came for sh: the session could not
   end, every request to displayd waited after it, and a reboot too
   (mynos-tp8e). sh's read goes on when that program gives the mode back,
   ends, or has read nothing for OWNER_MS. */
#define OWNER_MS 1000
static long long owner_read_ms;        /* its last read, asked or answered */

static long long mono_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

/* a program has the raw mode and is reading: its reads, one after the other */
static int system_holds(void)
{
  return mode_system && !canon && mode_owner > 0 && (proc_flags(mode_owner) & MYNOS_PROC_ALIVE);
}

static int of_system(int pid)
{
  struct mynos_identity id;
  return mynos_user(MYNOS_USER_OF, pid, &id) == 0 && id.user == 0;
}

static int owner_reading(void)
{
  if (system_holds()) return 1;          /* (reading or not) */
  return !canon && mode_owner > 0 && mono_ms() - owner_read_ms < OWNER_MS
         && (proc_flags(mode_owner) & MYNOS_PROC_ALIVE);
}

struct pending_read {
  int channel, caller, len, timeout_ms, held;
  struct pending_read * next;
};
static struct pending_read * reads_head, ** reads_tail = &reads_head;
static int reads_lock;                 /* mutex for the queue of reads */
static int reads_waiting;              /* V'd for each read queued, or no longer held */

static void queue_read(struct pending_read * p)
{
  int wake = 0;
  p->next = NULL;
  mynos_P(reads_lock);
  *reads_tail = p;
  reads_tail = &p->next;
  if (!canon && p->caller == mode_owner) {
    owner_read_ms = mono_ms();
    if (reader && reader != p->caller) wake = owner_waits = 1;
  }
  mynos_V(reads_lock);
  mynos_V(reads_waiting);
  if (wake) mynos_V(available);        /* the read served now: put aside */
}

/* a read put aside: the first again, before those that came after it */
static void requeue_first(struct pending_read * p)
{
  mynos_P(reads_lock);
  if ((p->next = reads_head) == NULL) reads_tail = &p->next;
  reads_head = p;
  mynos_V(reads_lock);
  mynos_V(reads_waiting);
}

/* the next read to serve, taken out, its program the reader (NULL: none
   but the held ones; or, *later set, others' while the raw mode's program
   is between two reads of its own, or one waits for its program, put in
   front, to be continued: tcsetpgrp comes before the SIGCONT); those of
   programs that ended while stopped go */
static struct pending_read * next_read(int * later)
{
  struct pending_read ** pp = &reads_head, * p, * found = NULL, * pick = NULL;
  *later = 0;
  mynos_P(reads_lock);
  if (foreground < 0)
    for (p = reads_head; p; p = p->next)
      if (p->held && in_front(p->caller)) {
        int state = reader_state(p->caller);
        if (state == 0) { p->held = 0; mynos_V(reads_waiting); }
        else if (state == READER_STOPPED) *later = 20;
      }
  for (p = reads_head; p && !pick; p = p->next)
    if (!canon && !p->held && p->caller == mode_owner) pick = p;
  if (!pick) {
    for (p = reads_head; p && !pick; p = p->next)
      if (!p->held) pick = p;
    if (pick && owner_reading()) { pick = NULL; *later = 1; }
    if (pick) *later = 0;
  }
  while ((p = *pp) != NULL) {
    int gone = p->held && reader_state(p->caller) == READER_GONE;
    if (!gone && p != pick) { pp = &p->next; continue; }
    *pp = p->next;
    if (gone) { mynos_freeChannel(p->channel); free(p); }
    else found = p;
  }
  reads_tail = pp;
  owner_waits = 0;
  reader = found ? found->caller : 0;
  mynos_V(reads_lock);
  return found;
}

/* a program in the foreground again: its reads, held while it was stopped */
static void release_reads(void)
{
  struct pending_read * p;
  mynos_P(reads_lock);
  for (p = reads_head; p; p = p->next)
    if (p->held && reader_state(p->caller) == 0) {
      p->held = 0;
      mynos_V(reads_waiting);
    }
  mynos_V(reads_lock);
}

static void * reader_thread(void * arg)
{
  static char rbuf[QUEUE_MAX];
  (void)arg;
  while (1) {
    struct pending_read * p;
    wire_writer w;
    int n, later;
    mynos_P(reads_waiting);
    if ((p = next_read(&later)) == NULL) {
      if (later) {                     /* looked at again in so many ms */
        mynos_sleep(later * 1000);
        mynos_V(reads_waiting);
      }
      continue;
    }
    n = reader_state(reader) == READER_STOPPED ? READER_STOPPED
        : take_input(rbuf, p->len, p->timeout_ms);
    reader = 0;
    if (n == READER_ASIDE) { requeue_first(p); continue; }
    if (n == READER_INTERRUPTED) {
      interrupted = 0;
      wire_writer_init(&w);
      wire_reply_error(&w, "interrupted");
      if (!w.error) mynos_send(p->channel, w.buf, w.len, 0);
      wire_writer_free(&w);
    }
    if (!canon && p->caller == mode_owner) owner_read_ms = mono_ms();
    if (n == READER_STOPPED) {
      p->held = 1;
      queue_read(p);
      if (reader_state(p->caller) == 0) release_reads();   /* continued in between */
      continue;
    }
    if (n >= 0) {                      /* (else its reader has ended) */
      wire_writer_init(&w);
      wire_reply_ok(&w);
      wire_put_string(&w, rbuf, n);
      if (!w.error && mynos_send(p->channel, w.buf, w.len, 0) < 0)
        give_back(rbuf, n);            /* its reader ended in between */
      wire_writer_free(&w);
    }
    mynos_freeChannel(p->channel);
    free(p);
  }
  return NULL;
}

/* console/1 (mynos_console.h): its description, as module Console says it */
static const wire_request_doc requests[] = {
  { 0, "read", "max:I", "S",
    "Up to max bytes of input: a line in line mode, keys in raw mode; \"\" at the "
    "end of the input (Ctrl-D, a hang-up) or when VTIME passes." },
  { 0, "mode", "(mode:I,vmin:I,vtime:I)", "U",
    "The input mode: 1 line editing, 2 echo, 4 Ctrl-C and Ctrl-Z are keys (not an interrupt), "
    "8 key releases too (raw mode: ESC [ code ; 1:3 u, or the key's own final), "
    "16 scan codes too (raw mode: ESC [ > code k, set 1, 0xE000 + the grey keys'); "
    "vmin and vtime as termios VMIN and VTIME (raw mode)." },
  { 0, "keymap", "layout:I", "I",
    "The keyboard layout: 0 us, 1 it (-1: unchanged); the one in use." },
  { 0, "write", "data:S", "U", "Output, to the screen." },
  { 0, "foreground", "pid:I", "U",
    "The program the caller waits for (one of its children; 0: none): Ctrl-C ends "
    "it and all it started, Ctrl-Z stops them; a stopped one goes on. -N: "
    "process group N of its session, in front until another is named; the "
    "reads of a group behind it wait, and it is stopped (SIGTTIN)." },
  { 1, "size", "U", "(cols:I,rows:I)",
    "The screen: its columns and rows (a terminal window's, as it is now)." },
  { 1, "ready", "U", "B",
    "Whether a read would answer at once: input, or its end, is waiting." },
  { 1, "front", "U", "I",
    "Who is in front, as foreground was told: a program's pid, -N for process "
    "group N, 0 for nobody." },
};

static void describe(wire_writer * w)
{
  wire_reply_description(w, CONSOLE_PROTOCOL,
    "A console: the keyboard and the screen of programs (consoled, the text console; "
    "a terminal window's console). Line editing or keys one by one, echo, Ctrl-C.",
    requests, sizeof requests / sizeof requests[0]);
}

/* ---- keys from another driver: the service "keys" (keys/1) ----
   A keyboard whose driver is not consoled's own (USB's: usbd, whose
   controller has the mouse too) sends its keys here, as a PC keyboard's
   scan codes (set 1, E0 before the grey keys), which go where the PS/2
   keyboard's go. A service of its own, on a thread of its own: the main
   thread may be waiting in a read for these very keys. Its requests use
   the C library (wire's buffers): a POSIX thread, its own TLS (consoled's
   other threads share main's, and keep away from it) */

#define KEYS_SERVICE  "keys"
#define KEYS_PROTOCOL "keys/1"

static const wire_request_doc keys_requests[] = {
  { 0, "keys", "codes:S", "U",
    "Keys pressed and released, as a PC keyboard sends them (scan codes, set 1, "
    "E0 before the grey keys). The io privilege only (a keyboard's driver)." },
};

static void * keys_service(void * arg)
{
  int port = mynos_registryRegister(KEYS_SERVICE);
  (void)arg;
  if (port < 0) {
    mynos_log("consoled: cannot register " KEYS_SERVICE " (%d)\n", port);
    return NULL;
  }
  for (;;) {
    int channel = mynos_listenPort(port), caller, info;
    mynos_msg_t * msg;
    wire_reader r;
    wire_writer w;
    const char * id, * codes;
    unsigned int idlen, n, i;
    if (channel < 0) continue;
    if (mynos_recv(channel, &msg, 0, 1000) < 0) { mynos_freeChannel(channel); continue; }
    caller = mynos_channelPeer(channel);
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    id = wire_get_string(&r, &idlen);
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen)
        && wire_at_end(&r))
      wire_reply_description(&w, KEYS_PROTOCOL,
                             "Keys from a keyboard's driver into the console (consoled).",
                             keys_requests, sizeof keys_requests / sizeof keys_requests[0]);
    else if (!r.error && idlen == strlen(KEYS_PROTOCOL) && !memcmp(id, KEYS_PROTOCOL, idlen)
             && wire_get_int(&r) == 0 && (codes = wire_get_string(&r, &n), !r.error)
             && wire_at_end(&r)) {
      info = caller > 0 ? mynos_processInfo(caller) : -1;
      if (info < 0 || !(info & MYNOS_PRIV_IO))
        wire_reply_error(&w, "denied: a keyboard's driver only (the io privilege)");
      else {
        mynos_P(kb_lock);
        for (i = 0; i < n; i++) scancode((unsigned char)codes[i]);
        mynos_V(kb_lock);
        wire_reply_ok(&w);
      }
    } else
      wire_reply_error(&w, "invalid: " KEYS_SERVICE " speaks " KEYS_PROTOCOL);
    if (!w.error) mynos_send(channel, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
    mynos_freeChannel(channel);
  }
  return NULL;
}

/* the console is of who sits at it: the first user, and who that user became
   there (su): a program with one of the first user's among those that
   started it. Another's, come by ssh, neither reads the keys nor writes here
   (doc/decisions/users.md) */
static int another_users(int caller)
{
  static int first = -1, known[2];              /* (the last one looked at) */
  static mynos_process_t ps[1024];
  struct mynos_identity id;
  int n, i, depth, pid = caller, no = 1;
  if (mynos_user(MYNOS_USER_OF, caller, &id) < 0 || id.user == 0) return 0;
  if (known[0] == caller) return known[1];
  /* what the console's shell started, and itself: the process that init's
     login became (nobody asked: userd may be slow, or not there yet) */
  n = mynos_processes(ps, 1024);
  for (depth = 0; depth < 64 && pid > 1; depth++) {
    int child = pid;
    for (i = 0; i < n && ps[i].pid != pid; i++) ;
    if (i == n) break;
    pid = ps[i].ppid;
    if (pid == 1) {
      struct mynos_identity shell;
      if (mynos_execs(child) >= 1 && mynos_user(MYNOS_USER_OF, child, &shell) == 0 && shell.user != 0) {
        known[0] = caller; known[1] = 0;
        return 0;
      }
    }
  }
  pid = caller;
  if (first < 0) first = mynos_firstUser();
  if (first >= 0 && id.user == (unsigned int)first) return 0;
  for (depth = 0; depth < 64 && pid > 1 && no; depth++) {
    for (i = 0; i < n && ps[i].pid != pid; i++) ;
    if (i == n) break;
    pid = ps[i].ppid;
    if (pid > 1 && mynos_user(MYNOS_USER_OF, pid, &id) == 0 && first >= 0 && id.user == (unsigned int)first) no = 0;
  }
  if (first >= 0) { known[0] = caller; known[1] = no; }
  return no;
}

int main()
{
  int irq, port;
  char * stack;
  pthread_t keys_thread;

  lock = mynos_initSem(1);
  hist_lock = mynos_initSem(1);
  input_lock = mynos_initSem(1);
  available = mynos_initSem(0);
  kb_lock = mynos_initSem(1);
  reads_lock = mynos_initSem(1);
  reads_waiting = mynos_initSem(0);
  {
    pthread_t t;
    pthread_create(&t, NULL, reader_thread, NULL);
  }

  i8042_present = inportb(0x64) != 0xFF;
  if (i8042_present) {
    irq = mynos_driverRegister("keyboard", 1, NULL, NULL);
    if (irq < 0) {
      mynos_log("consoled: cannot get the keyboard (%d)\n", irq);
      return 1;
    }
    led_status = 0;
    setleds();
    mynos_enableIrq(1);
    stack = malloc(0x4000);
    mynos_threadCreate(keyboard_thread, (void *)irq, stack + 0x4000, 0);
  } else
    mynos_log("consoled: no PC keyboard controller\n");

  /* a virtio keyboard too, if there is one (QEMU's virtio-keyboard-pci) */
  if (vkbd_find() == 0 && virtio_start(&vkbd, 0) == 0 &&
      virtq_setup(&vkbd, 0, VKBD_EVENTS, &vkbd_q) == 0) {
    int sem = mynos_driverRegister("vkbd", vkbd.irq | MYNOS_IRQ_PCI, NULL, NULL);
    if (sem >= 0) mynos_enableIrq(vkbd.irq);
    mynos_log("consoled: virtio keyboard, IRQ %d\n", vkbd.irq);
    stack = malloc(0x4000);
    mynos_threadCreate(vkbd_thread, (void *)sem, stack + 0x4000, 0);
  }

  /* COM2: interrupts when a byte comes (the kernel writes to it, polling).
     Only if there is one: a missing port reads 0xFF, "a byte waiting"
     forever (QEMU with its window has COM1 only) */
  irq = serial_present() ? mynos_driverRegister("serial2", COM2_REG, NULL, NULL)
                         : MYNOS_ERR_INVALID;
  if (irq >= 0) {
    int i;
    for (i = 0; i < 64 && (inportb(COM2 + 5) & 1); i++) inportb(COM2);
    outportb(COM2 + 1, 0x01);          /* receive interrupts */
    outportb(COM2 + 4, 0x0B);          /* DTR, RTS, OUT2 (the IRQ line) */
    mynos_enableIrq(COM2_IRQ);
    stack = malloc(0x4000);
    mynos_threadCreate(serial_thread, (void *)irq, stack + 0x4000, 0);
  } else
    mynos_log("consoled: no serial input (%d)\n", irq);

  pthread_create(&keys_thread, NULL, keys_service, NULL);

  port = mynos_registryRegister(CONSOLE_SERVICE);
  if (port < 0) {
    mynos_log("consoled: cannot register (%d)\n", port);
    return 1;
  }
  mynos_log("consoled: console service on port %d\n", port);

  while (1) {
    int channel = mynos_listenPort(port);
    mynos_msg_t * msg;
    static char buf[QUEUE_MAX];
    wire_reader r;
    wire_writer w;
    const char * id;
    unsigned int idlen;
    long long kind, a1 = 0, a2 = 0, a3 = 0;
    const char * data = NULL;
    unsigned int dlen = 0;
    int caller;

    if (channel < 0) continue;
    if (mynos_recv(channel, &msg, 0, 0) < 0) {
      mynos_freeChannel(channel);
      continue;
    }
    caller = mynos_channelPeer(channel);
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    id = wire_get_string(&r, &idlen);
    kind = -1;
    if (another_users(caller)) {
      wire_reply_error(&w, "denied: the console is another user's");
      goto reply;
    }
    if (mode_later.on && mode_system && !system_holds()) {      /* (it ended without giving it back) */
      mode_later.on = 0;
      if (proc_flags(mode_later.caller) & MYNOS_PROC_ALIVE) {
        mynos_P(input_lock);
        set_canon((mode_later.a1 & CONSOLE_CANON) != 0);
        echo = (mode_later.a1 & CONSOLE_ECHO) != 0;
        isig = !(mode_later.a1 & CONSOLE_NOSIG);
        releases = scancodes = 0;
        vmin = mode_later.a2; vtime = mode_later.a3;
        mode_owner = mode_later.caller;
        mode_system = 0;
        mynos_V(input_lock);
      }
    }
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen)
        && wire_at_end(&r)) {
      describe(&w);
      goto reply;
    }
    if (!r.error && idlen == strlen(CONSOLE_PROTOCOL) && !memcmp(id, CONSOLE_PROTOCOL, idlen)) {
      kind = wire_get_int(&r);
      if (kind == CONSOLE_WRITE) data = wire_get_string(&r, &dlen);
      else if (kind == CONSOLE_MODE) {
        a1 = wire_get_int(&r); a2 = wire_get_int(&r); a3 = wire_get_int(&r);
      } else if (kind != CONSOLE_SIZE && kind != CONSOLE_READY && kind != CONSOLE_FRONT) a1 = wire_get_int(&r);
      if (r.error || !wire_at_end(&r) || kind < CONSOLE_READ || kind > CONSOLE_FRONT)
        kind = -1;
    }
    if (kind < 0) {
      wire_reply_error(&w, "invalid: the console speaks " CONSOLE_PROTOCOL);
    } else if (kind == CONSOLE_READ) {
      int len = a1 < 0 ? 0 : a1 > (long long)sizeof(buf) ? (int)sizeof(buf) : (int)a1;
      if (!canon && caller != mode_owner && !(system_holds() && !of_system(caller)) &&
          (!owner_reading() || child_of(caller, mode_owner))) {
        canon = echo = 1;        /* its program is gone (or did not restore) */
        releases = 0;
        scancodes = 0;
        vmin = 1;
        vtime = 0;
        isig = 1;
      }
      take_answers();
      history_sync();            /* a program is about to read: a good time */
      keymap_sync();
      {                          /* queued: the reader thread answers it */
        struct pending_read * p = malloc(sizeof *p);
        if (p) {
          p->channel = channel;
          p->caller = caller;
          p->len = len;
          p->timeout_ms = (!canon && caller == mode_owner && vmin == 0 && vtime > 0)
                          ? vtime * 100 : 0;
          p->held = !in_front(caller);
          /* from behind: stopped, its read goes on when it is in front (fg) */
          if (p->held) mynos_signalTree(-mynos_group(MYNOS_GROUP_OF, caller, 0), SIGTTIN);
          queue_read(p);
          wire_writer_free(&w);
          mynos_freeMsg(&msg);
          continue;
        }
        wire_reply_error(&w, "full: no memory for the read");
      }
    } else if (kind == CONSOLE_KEYMAP) {
      if (a1 == CONSOLE_LAYOUT_US || a1 == CONSOLE_LAYOUT_IT) {
        layout = a1;
        keymap_saved = 0;
      }
      wire_reply_ok(&w);
      wire_put_int(&w, layout);
      keymap_sync();
    } else if (kind == CONSOLE_SIZE) {
      wire_reply_ok(&w);
      wire_put_int(&w, CONSOLE_COLS);
      wire_put_int(&w, CONSOLE_ROWS);
    } else if (kind == CONSOLE_READY) {
      int ready;
      take_answers();
      mynos_P(lock);
      ready = (queue_len > 0 || eof_pending) && !(system_holds() && !of_system(caller));
      mynos_V(lock);
      wire_reply_ok(&w);
      wire_put_bool(&w, ready);
    } else if (kind == CONSOLE_FRONT) {
      wire_reply_ok(&w);
      wire_put_int(&w, foreground);
    } else if (kind == CONSOLE_FOREGROUND) {
      if (a1 < 0 && !group_of_session(-a1, caller)) {
        wire_reply_error(&w, "no such group");
        goto reply;
      }
      if (a1 <= 0) {
        int groups = foreground < 0 || a1 < 0;
        foreground = a1;
        if (groups) {
          release_reads();
          mynos_V(reads_waiting);  /* (one still stopped: next_read) */
          mynos_V(available);    /* a read being served: is it in front still? */
        }
      } else if (child_of(a1, caller)) {
        mynos_P(input_lock);
        if (!system_holds()) give_mode(a1);           /* stopped by Ctrl-Z: it goes on (fg) */
        mynos_V(input_lock);
        foreground = a1;
        mynos_signalTree(a1, SIGCONT);
        release_reads();
      }
      wire_reply_ok(&w);
    } else if (kind == CONSOLE_MODE && system_holds() && caller != mode_owner && !of_system(caller)) {
      mode_later.on = 1;         /* (the last one asked; a shell's, as the session ends) */
      mode_later.caller = caller;
      mode_later.a1 = a1; mode_later.a2 = a2; mode_later.a3 = a3;
      wire_reply_ok(&w);
    } else if (kind == CONSOLE_MODE) {
     again:
      mynos_P(input_lock);
      set_canon((a1 & CONSOLE_CANON) != 0);
      echo = (a1 & CONSOLE_ECHO) != 0;
      if (canon) line_len = cur = 0;
      isig = !(a1 & CONSOLE_NOSIG);
      releases = !canon && (a1 & CONSOLE_RELEASES) != 0;
      scancodes = !canon && (a1 & CONSOLE_SCANCODES) != 0;
      vmin = a2;
      vtime = a3;
      mode_owner = caller;
      mode_system = of_system(caller);
      mynos_V(input_lock);
      if (mode_later.on && !system_holds()) {      /* given back: who asked meanwhile */
        mode_later.on = 0;
        if (proc_flags(mode_later.caller) & MYNOS_PROC_ALIVE) {
          caller = mode_later.caller;
          a1 = mode_later.a1; a2 = mode_later.a2; a3 = mode_later.a3;
          goto again;
        }
      }
      wire_reply_ok(&w);
    } else {                     /* CONSOLE_WRITE: to the screen */
      if (dlen) write(1, data, dlen);
      wire_reply_ok(&w);
    }
  reply:
    if (!w.error) mynos_send(channel, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
    mynos_freeChannel(channel);
  }
  return 0;
}
