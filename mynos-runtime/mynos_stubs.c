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
 * C primitives behind the OCaml library Mynos (mynos-lib/ocaml/mynos.ml):
 * thin wrappers around libmynos. Errors (negative MYNOS_ERR_* codes) raise
 * Mynos.Error (function name, code). Blocking calls release the runtime.
 *
 * Every "CAMLprim value caml_mynos_..." here is added to the runtime's
 * primitive table by gen_prims.sh.
 */

#include <sys/utsname.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <sys/wait.h>
#include <errno.h>
#include <time.h>

#define CAML_NAME_SPACE
#include <caml/mlvalues.h>
#include <caml/memory.h>
#include <caml/alloc.h>
#include <caml/fail.h>
#include <caml/callback.h>
#include <caml/signals.h>

#include <caml/bigarray.h>
#include <mynos.h>
#include <sys/mman.h>

static void mynos_error(const char * fn, int code)
{
  static const value * exn = NULL;
  value args[2];
  if (exn == NULL) exn = caml_named_value("Mynos.Error");
  if (exn == NULL) caml_failwith(fn);
  args[0] = caml_copy_string(fn);
  args[1] = Val_int(code);
  caml_raise_with_args(*exn, 2, args);
}

static value check(const char * fn, int ret)
{
  if (ret < 0) mynos_error(fn, ret);
  return Val_int(ret);
}

/* ---- processes and time ---- */

CAMLprim value caml_mynos_getpid(value unit)
{
  return Val_int(getpid());
}

CAMLprim value caml_mynos_sleep_us(value usec)
{
  caml_enter_blocking_section();
  mynos_sleep(Long_val(usec));
  caml_leave_blocking_section();
  return Val_unit;
}

CAMLprim value caml_mynos_stats(value unit)
{
  CAMLparam1(unit);
  CAMLlocal1(r);
  mynos_stats_t st;
  mynos_stats(&st);
  r = caml_alloc_tuple(5);
  Store_field(r, 0, Val_int(st.numProcesses));
  Store_field(r, 1, Val_int(st.numThreads));
  Store_field(r, 2, Val_int(st.pid));
  Store_field(r, 3, Val_int(st.ppid));
  Store_field(r, 4, Val_int(st.freeppages));
  CAMLreturn(r);
}

/* ---- IPC ---- */

/* the message is copied out of the OCaml heap: the kernel maps the sender's
   pages into the receiver, and the GC may move or reuse OCaml memory */
CAMLprim value caml_mynos_send(value channel, value msg)
{
  CAMLparam2(channel, msg);
  int ret;
  size_t len = caml_string_length(msg);
  char * buf = malloc(len ? len : 1);
  if (buf == NULL) caml_raise_out_of_memory();
  memcpy(buf, String_val(msg), len);
  caml_enter_blocking_section();
  ret = mynos_send(Int_val(channel), buf, len, 0);
  caml_leave_blocking_section();
  free(buf);
  check("send", ret);
  CAMLreturn(Val_unit);
}

/* timeout in milliseconds, 0 = wait forever */
CAMLprim value caml_mynos_recv(value channel, value timeout_ms)
{
  CAMLparam2(channel, timeout_ms);
  CAMLlocal1(r);
  mynos_msg_t * msg = NULL;
  int ret;
  caml_enter_blocking_section();
  ret = mynos_recv(Int_val(channel), &msg, 0, Int_val(timeout_ms));
  caml_leave_blocking_section();
  if (ret < 0) mynos_error("recv", ret);   /* mynos_recv freed msg */
  r = caml_alloc_initialized_string(msg->size, msg->start ? msg->start : "");
  mynos_freeMsg(&msg);
  CAMLreturn(r);
}

CAMLprim value caml_mynos_free_channel(value channel)
{
  return check("free_channel", mynos_freeChannel(Int_val(channel)));
}

/* ---- ports ---- */

CAMLprim value caml_mynos_alloc_port(value unit)
{
  return check("alloc_port", mynos_allocPort());
}

CAMLprim value caml_mynos_connect(value port)
{
  int ret;
  caml_enter_blocking_section();
  ret = mynos_connectToPort(Int_val(port));
  caml_leave_blocking_section();
  return check("connect", ret);
}

CAMLprim value caml_mynos_listen(value port)
{
  int ret;
  caml_enter_blocking_section();
  ret = mynos_listenPort(Int_val(port));
  caml_leave_blocking_section();
  return check("listen", ret);
}

CAMLprim value caml_mynos_free_port(value port)
{
  return check("free_port", mynos_freePort(Int_val(port)));
}

CAMLprim value caml_mynos_change_port_owner(value port, value pid)
{
  return check("change_port_owner",
               mynos_changePortOwner(Int_val(port), Int_val(pid)));
}

/* ---- semaphores ---- */

CAMLprim value caml_mynos_sem_create(value n)
{
  return check("sem_create", mynos_initSem(Int_val(n)));
}

CAMLprim value caml_mynos_sem_p(value sem)
{
  int ret;
  caml_enter_blocking_section();
  ret = mynos_P(Int_val(sem));
  caml_leave_blocking_section();
  return check("sem_p", ret);
}

/* the kernel returns 0 if it took the semaphore, 1 if it would block */
CAMLprim value caml_mynos_sem_try_p(value sem)
{
  int ret = mynos_tryP(Int_val(sem));
  if (ret < 0) mynos_error("sem_try_p", ret);
  return Val_bool(ret == 0);
}

CAMLprim value caml_mynos_sem_v(value sem)
{
  return check("sem_v", mynos_V(Int_val(sem)));
}

CAMLprim value caml_mynos_sem_free(value sem)
{
  return check("sem_free", mynos_freeSem(Int_val(sem)));
}

/* ---- registry ---- */

CAMLprim value caml_mynos_registry_register(value name)
{
  int ret;
  char * n = caml_stat_strdup(String_val(name));
  caml_enter_blocking_section();
  ret = mynos_registryRegister(n);
  caml_leave_blocking_section();
  caml_stat_free(n);
  return check("registry_register", ret);
}

CAMLprim value caml_mynos_registry_lookup(value name)
{
  int ret;
  char * n = caml_stat_strdup(String_val(name));
  caml_enter_blocking_section();
  ret = mynos_registryLookUp(n);
  caml_leave_blocking_section();
  caml_stat_free(n);
  return check("registry_lookup", ret);
}

/* the registry's names: (name, port, owner) array */
CAMLprim value caml_mynos_registry_list(value unit)
{
  CAMLparam1(unit);
  CAMLlocal2(r, t);
  /* 128 entries of 72 bytes: not on a thread's stack */
  mynos_reg_entry_t * es = malloc(128 * sizeof *es);
  int n, i;
  if (es == NULL) caml_raise_out_of_memory();
  caml_enter_blocking_section();
  n = mynos_registryList(es, 128);
  caml_leave_blocking_section();
  if (n < 0) { free(es); mynos_error("registry_list", n); }
  r = caml_alloc(n, 0);
  for (i = 0; i < n; i++) {
    es[i].name[sizeof es[i].name - 1] = 0;
    t = caml_alloc_tuple(3);
    Store_field(t, 0, caml_copy_string(es[i].name));
    Store_field(t, 1, Val_int(es[i].port));
    Store_field(t, 2, Val_int(es[i].owner));
    Store_field(r, i, t);
  }
  free(es);
  CAMLreturn(r);
}

/* ---- processes ---- */

static char ** c_strings(value arr)
{
  mlsize_t i, n = Wosize_val(arr);
  char ** v = caml_stat_alloc((n + 1) * sizeof(char *));
  for (i = 0; i < n; i++) v[i] = caml_stat_strdup(String_val(Field(arr, i)));
  v[n] = NULL;
  return v;
}

static void free_strings(char ** v)
{
  char ** p;
  for (p = v; *p; p++) caml_stat_free(*p);
  caml_stat_free(v);
}

CAMLprim value caml_mynos_channel_peer(value channel)
{
  return check("channel_peer", mynos_channelPeer(Int_val(channel)));
}

CAMLprim value caml_mynos_process_info(value pid)
{
  return Val_int(mynos_processInfo(Int_val(pid)));
}

/* the times a process became another program (execve), or an error code */
CAMLprim value caml_mynos_execs(value pid)
{
  return Val_int(mynos_execs(Int_val(pid)));
}

/* mynos_args: a process's arguments as it was started (each ended by a
   NUL), for /proc/PID/cmdline (mynos-7wqy.9; procfs) */
CAMLprim value caml_mynos_args(value pid)
{
  CAMLparam1(pid);
  CAMLlocal1(r);
  char buf[4096];
  int n = Int_val(pid) <= 0 ? MYNOS_ERR_INVALID : mynos_args(Int_val(pid), buf, sizeof buf);
  if (n < 0) mynos_error("args", n);
  if (n > (int)sizeof buf) n = sizeof buf;
  r = caml_alloc_initialized_string(n, buf);
  CAMLreturn(r);
}

/* the bytes the kernel keeps for all the processes' arguments */
CAMLprim value caml_mynos_args_kept(value unit)
{
  (void)unit;
  return Val_int(mynos_args(0, NULL, 0));
}

/* mynos_notPersons: None, a person's; Some who, not */
CAMLprim value caml_mynos_not_persons(value pid, value programs)
{
  CAMLparam2(pid, programs);
  CAMLlocal2(s, r);
  char who[80];
  char ** names = c_strings(programs);
  int no = mynos_notPersons(Int_val(pid), (const char * const *)names, who, sizeof who);
  free_strings(names);
  if (!no) CAMLreturn(Val_int(0));
  s = caml_copy_string(who);
  r = caml_alloc_small(1, 0);
  Field(r, 0) = s;
  CAMLreturn(r);
}

/* env: None, the child gets ours; Some array, exactly that one (even
   empty). privs: MYNOS_PRIV_* (a bool until mynos-ewyy.1: true was 1,
   MYNOS_PRIV_IO, as it is now) */
CAMLprim value caml_mynos_spawn(value path, value argv, value env, value privs)
{
  int ret;
  char * p = caml_stat_strdup(String_val(path));
  char ** a = c_strings(argv);
  char ** e = Is_block(env) ? c_strings(Field(env, 0)) : NULL;
  caml_enter_blocking_section();
  ret = mynos_spawnPriv(p, a, e, Long_val(privs) & (MYNOS_PRIV_IO | MYNOS_PRIV_NS | MYNOS_PRIV_USERS));
  caml_leave_blocking_section();
  caml_stat_free(p);
  free_strings(a);
  if (e) free_strings(e);
  return check("spawn", ret);
}

/* the system's version, as uname tells it (Mynos.version) */
CAMLprim value caml_mynos_version(value unit)
{
  struct utsname u;
  if (uname(&u) != 0) return caml_copy_string("unknown");
  return caml_copy_string(u.release);
}

/* the processor it runs on, as uname tells it: "i386", "x86_64"
   (Mynos.machine) */
CAMLprim value caml_mynos_machine(value unit)
{
  struct utsname u;
  if (uname(&u) != 0) return caml_copy_string("unknown");
  return caml_copy_string(u.machine);
}

/* the wall clock set, in seconds since 1970 (timed only: it declares it
   itself, so that no other program needs this primitive) */
CAMLprim value caml_mynos_set_time(value t)
{
  double d = Double_val(t);
  unsigned int sec = (unsigned int)d;
  int ret = mynos_setTime(sec, (unsigned int)((d - sec) * 1e9));
  if (ret < 0) mynos_error("set_time", ret);
  return Val_unit;
}

/* the kernel's log: the position now (Mynos.log_position) */
CAMLprim value caml_mynos_klog_position(value unit)
{
  return Val_int(mynos_klog(0, NULL, 0));
}

/* a PC's ACPI table (Mynos.acpi_table): number i in the XSDT's order,
   -1 the DSDT; "" where there is none (native call 107: x86-64's, the io
   privilege; elsewhere none) */
CAMLprim value caml_mynos_acpi_table(value i)
{
  CAMLparam1(i);
  CAMLlocal1(r);
  long n = mynos_acpiTable(Int_val(i), NULL, 0);
  char * buf;
  if (n <= 0 || n > (16 << 20)) CAMLreturn(caml_alloc_string(0));
  buf = malloc(n);
  if (buf == NULL) caml_raise_out_of_memory();
  if (mynos_acpiTable(Int_val(i), buf, n) != n) { free(buf); CAMLreturn(caml_alloc_string(0)); }
  r = caml_alloc_initialized_string(n, buf);
  free(buf);
  CAMLreturn(r);
}

/* the kernel's log from a position, at most max bytes (Mynos.log_read) */
CAMLprim value caml_mynos_klog_read(value from, value max)
{
  CAMLparam2(from, max);
  CAMLlocal1(r);
  int m = Int_val(max), n;
  char * buf;
  if (m < 1) m = 1;
  if (m > 65536) m = 65536;
  buf = malloc(m);
  if (buf == NULL) caml_raise_out_of_memory();
  n = mynos_klog(Int_val(from), buf, m);
  if (n < 0) { free(buf); check("klog", n); }
  r = caml_alloc_initialized_string(n, buf);
  free(buf);
  CAMLreturn(r);
}

/* (pid, Linux wait status) of a child that ended: pid > 0 for that child,
   -1 for any */
CAMLprim value caml_mynos_wait(value pid)
{
  CAMLparam1(pid);
  CAMLlocal1(r);
  int status = 0, ret;
  caml_enter_blocking_section();
  ret = waitpid(Int_val(pid), &status, 0);
  caml_leave_blocking_section();
  /* not a child of ours (ECHILD), a bad pid (EINVAL); anything else the
     kernel failed at */
  if (ret < 0)
    mynos_error("wait", errno == ECHILD || errno == EINVAL
                ? MYNOS_ERR_INVALID : MYNOS_ERR_BROKEN);
  r = caml_alloc_tuple(2);
  Store_field(r, 0, Val_int(ret));
  Store_field(r, 1, Val_int(status));
  CAMLreturn(r);
}

/* ---- log ---- */

CAMLprim value caml_mynos_log(value msg)
{
  mynos_log("%s", String_val(msg));
  return Val_unit;
}

/* seconds since boot (CLOCK_MONOTONIC) */
CAMLprim value caml_mynos_uptime(value unit)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return caml_copy_double(ts.tv_sec + ts.tv_nsec / 1e9);
}

/* ---- drivers: port I/O and interrupts ----
   Processes with the io privilege (drivers) run with IOPL 3: in and out
   work in their user space; in any other process they end the program. */

#ifdef __aarch64__
/* no I/O ports on ARM (doc/decisions/aarch64.md): libmynos's inportb and
   outportb ask the kernel, which answers the few its machine has (COM2 on
   the UART) and reads 0xFF for the rest, as an empty bus on the PC: the
   PC's drivers in OCaml (ata) find no device and end; 16-bit ports the
   same way (init's ACPI power off) */
CAMLprim value caml_mynos_inb(value port)
{
  return Val_int(inportb((unsigned short)Int_val(port)));
}
CAMLprim value caml_mynos_outb(value port, value v)
{
  outportb((unsigned short)Int_val(port), (unsigned char)Int_val(v));
  return Val_unit;
}
#include "../mynos-lib/src/syscall.h"
CAMLprim value caml_mynos_inw(value port)
{
  return Val_int(__mynos_syscall(102, 3, Int_val(port), 0, 0, 0) & 0xFFFF);
}
CAMLprim value caml_mynos_outw(value port, value v)
{
  __mynos_syscall(102, 2, Int_val(port), Int_val(v), 0, 0);
  return Val_unit;
}
CAMLprim value caml_mynos_insw(value port, value n)
{
  CAMLparam2(port, n);
  CAMLlocal1(s);
  int words = Int_val(n);
  if (words < 0) caml_invalid_argument("Mynos.insw");
  s = caml_alloc_string(2 * words);
  memset(Bytes_val(s), 0xFF, 2 * words);
  CAMLreturn(s);
}
CAMLprim value caml_mynos_outsw(value port, value s) { return Val_unit; }
#else
CAMLprim value caml_mynos_inb(value port)
{
  unsigned char v;
  __asm__ volatile ("inb %w1, %0" : "=a"(v) : "Nd"((unsigned short)Int_val(port)));
  return Val_int(v);
}

CAMLprim value caml_mynos_outb(value port, value v)
{
  __asm__ volatile ("outb %b0, %w1"
		    : : "a"((unsigned char)Int_val(v)),
		        "Nd"((unsigned short)Int_val(port)));
  return Val_unit;
}

CAMLprim value caml_mynos_inw(value port)
{
  unsigned short v;
  __asm__ volatile ("inw %w1, %0" : "=a"(v) : "Nd"((unsigned short)Int_val(port)));
  return Val_int(v);
}

CAMLprim value caml_mynos_outw(value port, value v)
{
  __asm__ volatile ("outw %w0, %w1"
		    : : "a"((unsigned short)Int_val(v)),
		        "Nd"((unsigned short)Int_val(port)));
  return Val_unit;
}

/* n 16-bit words from a port (rep insw), as a string of 2n bytes */
CAMLprim value caml_mynos_insw(value port, value n)
{
  CAMLparam2(port, n);
  CAMLlocal1(s);
  int words = Int_val(n);
  void * buf;
  if (words < 0) caml_invalid_argument("Mynos.insw");
  s = caml_alloc_string(2 * words);
  buf = Bytes_val(s);
  __asm__ volatile ("cld; rep insw"
		    : "+D"(buf), "+c"(words)
		    : "d"((unsigned short)Int_val(port)) : "memory");
  CAMLreturn(s);
}

/* the bytes of a string (even length) to a port, 16 bits at a time */
CAMLprim value caml_mynos_outsw(value port, value s)
{
  const void * buf = String_val(s);
  int words = caml_string_length(s) / 2;
  __asm__ volatile ("cld; rep outsw"
		    : "+S"(buf), "+c"(words)
		    : "d"((unsigned short)Int_val(port)) : "memory");
  return Val_unit;
}

#endif

/* register as the driver of an IRQ: returns the semaphore the kernel V's
   at each interrupt */
CAMLprim value caml_mynos_driver_register(value name, value irq)
{
  int ret;
  char * n = caml_stat_strdup(String_val(name));
  ret = mynos_driverRegister(n, Int_val(irq), NULL, NULL);
  caml_stat_free(n);
  return check("driver_register", ret);
}

CAMLprim value caml_mynos_enable_irq(value irq)
{
  return check("enable_irq", mynos_enableIrq(Int_val(irq)));
}

/* seconds since 1970 (CLOCK_REALTIME: the CMOS clock read at boot) */
CAMLprim value caml_mynos_time(value unit)
{
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  return caml_copy_double(ts.tv_sec + ts.tv_nsec / 1e9);
}

/* ---- console ---- */

/* (a request to the console service: other threads run meanwhile) */
/* isig: 1 Ctrl-C an interrupt, 0 a key, -1 unchanged */
CAMLprim value caml_mynos_console_mode(value canon, value echo, value isig,
				       value vmin, value vtime)
{
  int c = Bool_val(canon), e = Bool_val(echo), s = Int_val(isig),
      m = Int_val(vmin), t = Int_val(vtime), ret;
  caml_enter_blocking_section();
  ret = mynos_consoleModeSig(c, e, s, m, t);
  caml_leave_blocking_section();
  /* no console service, or it refused the mode */
  if (ret < 0) mynos_error("console_mode", MYNOS_ERR_BROKEN);
  return Val_unit;
}

CAMLprim value caml_mynos_console_foreground(value pid)
{
  int p = Int_val(pid);
  caml_enter_blocking_section();
  mynos_consoleForeground(p);
  caml_leave_blocking_section();
  return Val_unit;
}

/* ---- environment ---- */

extern char ** environ;

/* our environment, as "NAME=value" strings */
CAMLprim value caml_mynos_environment(value unit)
{
  CAMLparam1(unit);
  CAMLlocal1(r);
  int n = 0, i;
  while (environ && environ[n]) n++;
  r = caml_alloc(n, 0);
  for (i = 0; i < n; i++) Store_field(r, i, caml_copy_string(environ[i]));
  CAMLreturn(r);
}

/* ---- the event recorder ---- */

/* start, stop, free the buffer; 16 N + start: user N's programs only */
CAMLprim value caml_mynos_trace_control(value op)
{
  return check("trace", mynos_trace(Int_val(op) & 15, NULL, Int_val(op) >> 4));
}

/* the events recorded so far, at most max of them (96 bytes each) */
CAMLprim value caml_mynos_trace_read(value max)
{
  CAMLparam1(max);
  CAMLlocal1(r);
  int n = Int_val(max);
  char * buf;
  if (n < 1) n = 1;
  buf = malloc(n * MYNOS_TRACE_EVENT_SIZE);
  if (buf == NULL) caml_raise_out_of_memory();
  n = mynos_trace(MYNOS_TRACE_READ, buf, n);
  if (n < 0) { free(buf); mynos_error("trace", n); }
  r = caml_alloc_initialized_string(n * MYNOS_TRACE_EVENT_SIZE, buf);
  free(buf);
  CAMLreturn(r);
}

/* a label in the recording (an event Mark), if one is on */
CAMLprim value caml_mynos_trace_mark(value label)
{
  return check("trace", mynos_trace(MYNOS_TRACE_MARK, (void *)String_val(label),
                                    caml_string_length(label)));
}

/* end a process */
CAMLprim value caml_mynos_kill(value pid)
{
  check("kill", mynos_kill(Int_val(pid)));
  return Val_unit;
}

/* module Jobs: a signal's default action, to a process or to it and all it
   started */
CAMLprim value caml_mynos_signal(value pid, value sig, value tree)
{
  check("signal", Bool_val(tree) ? mynos_signalTree(Int_val(pid), Int_val(sig))
                                 : mynos_signal(Int_val(pid), Int_val(sig)));
  return Val_unit;
}

/* whose a process is (native 52, Identity): what the kernel answers, 0 or
   negative; caml_mynos_identity: (pid, user, flags, groups) of a pid, or of
   who is at the other end of a channel, None if it is not there */
CAMLprim value caml_mynos_identity(value op, value a)
{
  CAMLparam0();
  CAMLlocal3(r, t, g);
  struct mynos_identity id;
  unsigned int i;
  if (mynos_user(Int_val(op), Int_val(a), &id) < 0) CAMLreturn(Val_none);
  g = id.ngroups ? caml_alloc(id.ngroups, 0) : Atom(0);
  for (i = 0; i < id.ngroups; i++) Store_field(g, i, Val_long(id.groups[i]));
  t = caml_alloc_tuple(4);
  Store_field(t, 0, Val_int(id.pid));
  Store_field(t, 1, Val_long(id.user));
  Store_field(t, 2, Val_int(id.flags));
  Store_field(t, 3, g);
  r = caml_alloc_some(t);
  CAMLreturn(r);
}

/* (musl's crypt.h, which its compiler's wrapper does not find everywhere) */
struct crypt_data { int initialized; char buf[256]; };
extern char * crypt_r(const char *, const char *, struct crypt_data *);

/* a password's hash (musl's crypt): with a salt, or with the hash itself,
   which begins with its own; "" if it cannot be */
CAMLprim value caml_mynos_crypt(value password, value salt)
{
  CAMLparam2(password, salt);
  struct crypt_data * d = caml_stat_calloc_noexc(1, sizeof *d);
  char * p = caml_stat_strdup(String_val(password)), * s = caml_stat_strdup(String_val(salt)), * h = NULL;
  char out[256] = "";
  caml_enter_blocking_section();
  if (d && (h = crypt_r(p, s, d)) != NULL && h[0] != '*') snprintf(out, sizeof out, "%s", h);
  caml_leave_blocking_section();
  memset(p, 0, strlen(p));
  caml_stat_free(p); caml_stat_free(s); caml_stat_free(d);
  CAMLreturn(caml_copy_string(out));
}

CAMLprim value caml_mynos_user(value op, value a, value user, value groups)
{
  struct mynos_identity id = { 0 };
  unsigned int i, n = Wosize_val(groups);
  if (Int_val(op) == MYNOS_USER_REVOKE) return Val_int(mynos_revokeGroup(Int_val(a), Long_val(user)));
  if (Int_val(op) == MYNOS_USER_OPEN) return Val_int(mynos_openPort(Int_val(a), Int_val(user)));
  if (n > MYNOS_GROUPS_MAX) return Val_int(MYNOS_ERR_INVALID);
  id.user = Long_val(user);
  id.ngroups = n;
  for (i = 0; i < n; i++) id.groups[i] = Long_val(Field(groups, i));
  return Val_int(mynos_user(Int_val(op), Int_val(a), &id));
}

/* a process's group and session (native 50): a number, negative an error */
CAMLprim value caml_mynos_group(value op, value pid, value group)
{
  return Val_int(mynos_group(Int_val(op), Int_val(pid), Int_val(group)));
}

/* as caml_mynos_wait, a child's stop told too (WUNTRACED) */
CAMLprim value caml_mynos_wait_job(value pid)
{
  int status = 0, ret;
  caml_enter_blocking_section();
  ret = waitpid(Int_val(pid), &status, WUNTRACED);
  caml_leave_blocking_section();
  if (ret < 0)
    mynos_error("wait", errno == ECHILD || errno == EINVAL
                ? MYNOS_ERR_INVALID : MYNOS_ERR_BROKEN);
  return Val_int(status);
}

/* the live processes: (pid, parent, privileges, threads, name) array */
CAMLprim value caml_mynos_processes(value unit)
{
  CAMLparam1(unit);
  CAMLlocal2(r, t);
  mynos_process_t ps[256];
  int n = mynos_processes(ps, 256), i;
  if (n < 0) mynos_error("processes", n);
  r = caml_alloc(n, 0);
  for (i = 0; i < n; i++) {
    char name[17];
    memcpy(name, ps[i].name, 16);
    name[16] = 0;
    t = caml_alloc_tuple(5);
    Store_field(t, 0, Val_int(ps[i].pid));
    Store_field(t, 1, Val_int(ps[i].ppid));
    Store_field(t, 2, Val_int(ps[i].privileges));
    Store_field(t, 3, Val_int(ps[i].threads));
    Store_field(t, 4, caml_copy_string(name));
    Store_field(r, i, t);
  }
  CAMLreturn(r);
}

/* the page faults resolved: a process's, or the system's (pid 0) */
CAMLprim value caml_mynos_faults(value pid)
{
  CAMLparam1(pid);
  CAMLlocal1(r);
  unsigned int out[2];
  int e = mynos_faults(Int_val(pid), out);
  if (e < 0) mynos_error("faults", e);
  r = caml_alloc_tuple(2);
  Store_field(r, 0, Val_long(out[0]));
  Store_field(r, 1, Val_long(out[1]));
  CAMLreturn(r);
}

/* a process's statistics (native 38): a tuple of 6 ints */
CAMLprim value caml_mynos_procstat(value pid)
{
  CAMLparam1(pid);
  CAMLlocal1(r);
  unsigned int out[6];
  int e = mynos_procstat(Int_val(pid), out), i;
  if (e < 0) mynos_error("procstat", e);
  r = caml_alloc_tuple(6);
  for (i = 0; i < 6; i++) Store_field(r, i, Val_long(out[i]));
  CAMLreturn(r);
}

/* a process's threads (native 41): (tid, ms, name) array (mynos-85zk.5) */
CAMLprim value caml_mynos_threads(value pid)
{
  CAMLparam1(pid);
  CAMLlocal2(r, t);
  mynos_thread_t ts[256];
  int n = mynos_threads(Int_val(pid), ts, 256), i;
  if (n < 0) mynos_error("threads", n);
  r = caml_alloc(n, 0);
  for (i = 0; i < n; i++) {
    char name[17];
    memcpy(name, ts[i].name, 16);
    name[16] = 0;
    t = caml_alloc_tuple(3);
    Store_field(t, 0, Val_int(ts[i].tid));
    Store_field(t, 1, Val_long(ts[i].ms));
    Store_field(t, 2, caml_copy_string(name));
    Store_field(r, i, t);
  }
  CAMLreturn(r);
}

/* the calling thread's name (native 42): the C thread that runs this
   OCaml thread (systhreads: one each) */
CAMLprim value caml_mynos_set_thread_name(value name)
{
  check("set_thread_name", mynos_threadName(String_val(name)));
  return Val_unit;
}

/* ---- the external pager (native 37, module Pager) ---- */

CAMLprim value caml_mynos_pager_register(value unit)
{
  int r = mynos_pagerRegister();
  if (r < 0) mynos_error("pager_register", r);
  return Val_int(r);
}

/* a region of pid's memory: its first page's number (addresses do not fit
   in OCaml's 31-bit ints) */
CAMLprim value caml_mynos_pager_region(value pid, value npages, value token, value writable)
{
  void * a = mynos_pagerRegion(Int_val(pid), Long_val(npages), Long_val(token),
                               Bool_val(writable));
  if (a == NULL) mynos_error("pager_region", MYNOS_ERR_INVALID);
  return Val_long((unsigned long)a >> 12);
}

/* the next page waited for: (pid, page, token, write); waits on the
   pager's semaphore, letting other threads run */
CAMLprim value caml_mynos_pager_wait(value sem)
{
  CAMLparam1(sem);
  CAMLlocal1(r);
  mynos_pager_fault_t f;
  while (mynos_pagerNext(&f) != 1) {
    caml_enter_blocking_section();
    mynos_P(Int_val(sem));
    caml_leave_blocking_section();
  }
  r = caml_alloc_tuple(4);
  Store_field(r, 0, Val_int(f.pid));
  Store_field(r, 1, Val_long(f.addr >> 12));
  Store_field(r, 2, Val_long(f.token));
  Store_field(r, 3, Val_bool(f.write));
  CAMLreturn(r);
}

/* a page for pid at page: the bytes of data (at most 4096, then zeros),
   moved through a page of ours that the kernel gives away (and makes
   fresh again); data None: no page, that process ends */
static char * pager_page;
static char * pager_buffer(void)
{
  if (pager_page == NULL &&
      (pager_page = mmap(NULL, 4096, PROT_READ | PROT_WRITE,
                         MAP_PRIVATE | MAP_ANONYMOUS, -1, 0)) == MAP_FAILED) {
    pager_page = NULL;
    caml_raise_out_of_memory();
  }
  return pager_page;
}

CAMLprim value caml_mynos_pager_supply(value pid, value page, value data)
{
  int r;
  void * at = (void *)((unsigned long)Long_val(page) << 12);
  if (Is_none(data)) r = mynos_pagerSupply(Int_val(pid), at, NULL);
  else {
    value s = Some_val(data);
    size_t n = caml_string_length(s);
    if (n > 4096) n = 4096;
    pager_buffer();
    memcpy(pager_page, String_val(s), n);
    memset(pager_page + n, 0, 4096 - n);
    r = mynos_pagerSupply(Int_val(pid), at, pager_page);
  }
  if (r < 0) mynos_error("pager_supply", r);
  return Val_unit;
}

/* a page given: 0 (not there), else 1 | 2 (used) | 4 (written) */
CAMLprim value caml_mynos_pager_query(value pid, value page)
{
  return Val_int(mynos_pagerQuery(Int_val(pid), (void *)((unsigned long)Long_val(page) << 12)));
}

/* a page given, taken back (its next use faults to us again, with token):
   its bytes */
CAMLprim value caml_mynos_pager_evict(value pid, value page, value token, value writable)
{
  int r;
  pager_buffer();
  r = mynos_pagerEvict(Int_val(pid), (void *)((unsigned long)Long_val(page) << 12),
                       pager_page, Long_val(token), Bool_val(writable));
  if (r < 0) mynos_error("pager_evict", r);
  return caml_alloc_initialized_string(4096, pager_page);
}

/* a page given, copied (its writes forgotten): its bytes */
CAMLprim value caml_mynos_pager_copy(value pid, value page)
{
  int r;
  pager_buffer();
  r = mynos_pagerCopy(Int_val(pid), (void *)((unsigned long)Long_val(page) << 12), pager_page);
  if (r < 0) mynos_error("pager_copy", r);
  return caml_alloc_initialized_string(4096, pager_page);
}

/* ---- pages that stay the pager's and others map too (pagerd's cache of
   files' pages: services/pager/cache.ml) ---- */

/* npages of memory of ours for them: the first page's number */
CAMLprim value caml_mynos_cache_alloc(value npages)
{
  void * p = mmap(NULL, Long_val(npages) * 4096, PROT_READ | PROT_WRITE,
                  MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (p == MAP_FAILED) mynos_error("cache_alloc", MYNOS_ERR_FULL);
  return Val_long((unsigned long)p >> 12);
}

/* a region of pid's memory waiting for us, at a page of its (0: anywhere):
   its first page */
CAMLprim value caml_mynos_cache_region(value pid, value npages, value token, value how, value at)
{
  long r = mynos_pagerRegionAt(Int_val(pid), Long_val(npages), Long_val(token),
                               Long_val(how) | MYNOS_PAGER_AT(Long_val(at)));
  if (r < 0) mynos_error("cache_region", r);
  return Val_long(r);
}

/* our page at src, its frame given up (others may go on with it): another,
   of zeros */
CAMLprim value caml_mynos_cache_fresh(value src)
{
  if (madvise((void *)((unsigned long)Long_val(src) << 12), 4096, MADV_DONTNEED) != 0)
    mynos_error("cache_fresh", MYNOS_ERR_INVALID);
  return Val_unit;
}

/* ours at srcs mapped in pid from page on: how many */
CAMLprim value caml_mynos_cache_share(value pid, value page, value token, value srcs, value shared)
{
  mynos_pager_share_t s;
  unsigned int i;
  int r;
  s.pid = Int_val(pid);
  s.page = Long_val(page);
  s.token = Long_val(token);
  s.shared = Bool_val(shared);
  s.n = Wosize_val(srcs) < MYNOS_PAGER_SHARE_MAX ? Wosize_val(srcs) : MYNOS_PAGER_SHARE_MAX;
  for (i = 0; i < s.n; i++) s.src[i] = Long_val(Field(srcs, i));
  if ((r = mynos_pagerShare(&s)) < 0) mynos_error("cache_share", r);
  return Val_int(r);
}

#define AT(p) ((void *)((unsigned long)Long_val(p) << 12))

/* a page of ours, copied */
CAMLprim value caml_mynos_cache_copy(value src)
{
  return caml_alloc_initialized_string(4096, AT(src));
}

/* data's n bytes from off, in our page src from at on */
CAMLprim value caml_mynos_cache_blit(value data, value off, value src, value at, value n)
{
  memcpy((char *)AT(src) + Long_val(at), String_val(data) + Long_val(off), Long_val(n));
  return Val_unit;
}

/* files lent to the pager (fs/1's lend and lent; mynos-lib/src/fileio.c) */
int __mynos_adopt(const char * service, int fd);
int __mynos_lent(int fd, int hold, int * writable);

CAMLprim value caml_mynos_cache_adopt(value service, value n, value unused)
{
  int fd = __mynos_adopt(String_val(service), Int_val(n));
  (void)unused;
  if (fd < 0) caml_failwith("too_many");
  return Val_int(fd);
}

CAMLprim value caml_mynos_cache_lent(value fd, value hold)
{
  value t;
  int writable = 0, pid = __mynos_lent(Int_val(fd), Bool_val(hold), &writable);
  if (pid < 0) caml_failwith("denied");
  t = caml_alloc_tuple(2);
  Field(t, 0) = Val_int(pid);
  Field(t, 1) = Val_bool(writable);
  return t;
}

CAMLprim value caml_mynos_cache_seen(value pid, value page, value src)
{
  int r = mynos_pagerSeen(Int_val(pid), AT(page), AT(src));
  return Val_int(r < 0 ? 0 : r);
}

CAMLprim value caml_mynos_cache_revoke(value pid, value page, value src, value token)
{
  int r = mynos_pagerRevoke(Int_val(pid), AT(page), AT(src), Long_val(token));
  return Val_int(r < 0 ? 0 : r);
}

CAMLprim value caml_mynos_cache_refs(value src)
{
  int r = mynos_pagerRefs(AT(src));
  if (r < 0) mynos_error("cache_refs", r);
  return Val_int(r);
}

/* an open file's service, which file, its version: None if it does not say */
int __mynos_identity(int fd, char * service, int size, long long id[2]);
CAMLprim value caml_mynos_cache_identity(value fd)
{
  CAMLparam0();
  CAMLlocal2(t, r);
  char service[64];
  long long id[2];
  if (__mynos_identity(Int_val(fd), service, sizeof service, id) < 0) CAMLreturn(Val_none);
  t = caml_alloc_tuple(3);
  Store_field(t, 0, caml_copy_string(service));
  Store_field(t, 1, Val_long(id[0]));
  Store_field(t, 2, Val_long(id[1]));
  r = caml_alloc_some(t);
  CAMLreturn(r);
}

/* npages of our memory from page on, as bytes (a region the pager gives) */
CAMLprim value caml_mynos_pager_bytes(value page, value npages)
{
  return caml_ba_alloc_dims(CAML_BA_UINT8 | CAML_BA_C_LAYOUT | CAML_BA_EXTERNAL, 1,
                            (void *)((unsigned long)Long_val(page) << 12),
                            (intnat)Long_val(npages) * 4096);
}

CAMLprim value caml_mynos_pager_unmap(value page, value npages)
{
  if (munmap((void *)((unsigned long)Long_val(page) << 12), Long_val(npages) * 4096) != 0)
    mynos_error("munmap", MYNOS_ERR_INVALID);
  return Val_unit;
}

/* the recorder's state: 10 words, as a 40-byte string */
CAMLprim value caml_mynos_trace_info(value unit)
{
  unsigned int w[10] = { 0 };   /* (the tenth stays 0 with a kernel of before) */
  int ret = mynos_trace(MYNOS_TRACE_INFO, w, 10);
  if (ret < 0) mynos_error("trace", ret);
  return caml_alloc_initialized_string(sizeof w, (char *)w);
}

/* each processor's idle time (Cpus.times, mynos-vva4): the kernel's
   counters (mynos-core/kernel/kstat.h, read whole by MYNOS_TRACE_COUNTERS),
   of which the cycles now and each processor's cycles in its idle thread,
   as floats (exact to 2^53: a 32-bit OCaml's ints are too small). Only
   the counters' head and the processors' part are read: as kstat.h. */
#define KSTAT_CPUS 16
struct kstat_head {
  uint64_t size, ncpus, cycles, ticks;
  uint64_t wakes, wake_local, wake_local_cycles, wake_remote, wake_remote_cycles;
  uint64_t shoot_kernel, shoot_user, shoot_cycles;
  struct {
    uint64_t lock_enter, lock_wait, lock_cycles;
    uint64_t ipi_sent, ipi_tlb, ipi_recv;
    uint64_t switches, to_idle, idle_cycles, migrated, wakee, idle_since, kind;
  } cpu[KSTAT_CPUS];
};

CAMLprim value caml_mynos_cpu_times(value unit)
{
  CAMLparam1(unit);
  CAMLlocal2(r, idle);
  struct kstat_head k;
  int n = mynos_trace(MYNOS_TRACE_COUNTERS, &k, sizeof k), i, cpus;
  if (n < 0) mynos_error("cpu_times", n);
  if (n < (int)sizeof k) mynos_error("cpu_times", MYNOS_ERR_INVALID);
  cpus = k.ncpus < 1 ? 1 : k.ncpus > KSTAT_CPUS ? KSTAT_CPUS : (int)k.ncpus;
  idle = caml_alloc_float_array(cpus);
  for (i = 0; i < cpus; i++) Store_double_flat_field(idle, i, (double)k.cpu[i].idle_cycles);
  r = caml_alloc_tuple(2);
  Store_field(r, 0, caml_copy_double((double)k.cycles));
  Store_field(r, 1, idle);
  CAMLreturn(r);
}

/* a process's namespace (native 47; mynos-ewyy.1, Mount.namespace):
   mynos_namespace(op, a, b), its number or an error code */
CAMLprim value caml_mynos_namespace(value op, value a, value b)
{
  return Val_int(mynos_namespace(Int_val(op), Int_val(a), Int_val(b)));
}

/* ---- the runtime's capabilities ----
   A program asks the runtime it runs on whether it has a primitive of
   MyNOS's, and calls it by name: so code linked for a release's
   primitives (a package) may use later ones where they are, and do
   without them elsewhere. The table: caps.c (gen_caps.sh), MyNOS's own
   primitives, in ocamlrun and in libmynosrt.a alike. Up to four
   arguments (a primitive of more is called through one of its own). */

struct mynos_cap { const char * name; void * fn; };
extern const struct mynos_cap mynos_caps[];

static void * cap_find(value name)
{
  const struct mynos_cap * c;
  for (c = mynos_caps; c->name; c++)
    if (!strcmp(c->name, String_val(name))) return c->fn;
  return NULL;
}

static void * cap_need(value name)
{
  void * f = cap_find(name);
  if (!f) caml_failwith("no such primitive in this MyNOS");
  return f;
}

CAMLprim value caml_mynos_has_primitive(value name) { return Val_bool(cap_find(name) != NULL); }

CAMLprim value caml_mynos_call_primitive1(value name, value a)
{
  return ((value (*)(value))cap_need(name))(a);
}

CAMLprim value caml_mynos_call_primitive2(value name, value a, value b)
{
  return ((value (*)(value, value))cap_need(name))(a, b);
}

CAMLprim value caml_mynos_call_primitive3(value name, value a, value b, value c)
{
  return ((value (*)(value, value, value))cap_need(name))(a, b, c);
}

CAMLprim value caml_mynos_call_primitive4(value name, value a, value b, value c, value d)
{
  return ((value (*)(value, value, value, value))cap_need(name))(a, b, c, d);
}

/* ---- floats shared with a service (soundd's duplex rings, sound.md's 9):
   a float32 Bigarray in whole pages, sent as a shared message, and its
   first words read and written as counters (acquire, release). Called by
   name (Caps), so packages linked for an older release start without them */

CAMLprim value caml_mynos_floats_shared(value vn)
{
  long n = Long_val(vn);
  size_t bytes = ((size_t)n * 4 + 4095) / 4096 * 4096;
  void * p;
  if (n <= 0 || !(p = aligned_alloc(4096, bytes))) caml_failwith("floats_shared: no memory");
  memset(p, 0, bytes);
  return caml_ba_alloc_dims(CAML_BA_FLOAT32 | CAML_BA_C_LAYOUT | CAML_BA_MANAGED, 1, p, (intnat)n);
}

CAMLprim value caml_mynos_floats_send_shared(value ch, value ba)
{
  CAMLparam2(ch, ba);
  size_t bytes = ((size_t)Caml_ba_array_val(ba)->dim[0] * 4 + 4095) / 4096 * 4096;
  void * p = Caml_ba_data_val(ba);     /* (read before the runtime is released:
                                          a collection meanwhile may move ba's header) */
  int ret;
  caml_enter_blocking_section();
  ret = mynos_send(Int_val(ch), p, (unsigned int)bytes, MYNOS_IPC_SHARED);
  caml_leave_blocking_section();
  CAMLreturn(Val_int(ret));
}

CAMLprim value caml_mynos_floats_load32(value ba, value i)
{
  uint32_t * w = (uint32_t *)Caml_ba_data_val(ba);
  return Val_long((long)__atomic_load_n(&w[Long_val(i)], __ATOMIC_ACQUIRE));
}

CAMLprim value caml_mynos_floats_store32(value ba, value i, value v)
{
  uint32_t * w = (uint32_t *)Caml_ba_data_val(ba);
  __atomic_store_n(&w[Long_val(i)], (uint32_t)Long_val(v), __ATOMIC_RELEASE);
  return Val_unit;
}
