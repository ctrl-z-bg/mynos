/*
  MyNOS: acpid, a PC's ACPI through ACPICA (mynos-gx3x.14)

  Copyright (C) 2026 MyNOS's authors.
  SPDX-License-Identifier: GPL-2.0-or-later

  The firmware's tables loaded and its AML run by ACPICA (third_party/
  acpica, its OS layer in osmynos.c). The namespace built and its objects
  initialized (_INI, _STA); what was found in the log: the tables, the
  devices, \_S5's values (power-off, mynos-gx3x.14.4).

  Events (mynos-gx3x.14.3): the machine in ACPI's mode, ACPICA's SCI
  handler run every 100 ms (osmynos.c), the EC's queries (_Qxx) run when
  its status says one waits (SCI_EVT, through its GPE). The power button
  (the fixed event, or a PNP0C0C's Notify 0x80): init asked to shut down
  (power/1). The lid (PNP0C0D's Notify 0x80, its _LID): closed, the
  screen off (display/1's screen_off); open, on again (screen_on). A
  battery's or the adapter's Notify: measured again at once. The
  brightness keys (a display output's Notify 0x86, 0x87): displayd's
  backlight a step (display/1's brightness). The lid's
  _LID read every half second too, in case its event is lost. In the log:
  the first 3 of each GPE (a minute's counts, the first 10 minutes), the
  EC's queries, the Notifies.

  The machine off (mynos-gx3x.14.4): "acpi", protocol acpi/1, its
  power_off (case 0) asked by init: _PTS, every GPE disabled and its
  status cleared, then S5, ACPICA's (AcpiEnterSleepState).

  The batteries (mynos-gx3x.14.2): their methods read the embedded
  controller (a laptop's: the Y11's _BST its fields B1RC, B1ST...), so
  the EC's address space is ours to serve (its two ports, from its _CRS
  or the ECDT: ACPI's protocol, read 0x80 and write 0x81). Each battery's
  _BIX (or _BIF) and _BST, the AC adapter's _PSR, every 15 s, served as
  "battery" (protocol battery/1) for the top bar:

    status   (batteries, percent, state, ac, remaining, full, rate, unit)

  state: _BST's bits (1 discharging, 2 charging, 4 critical); ac: 1 on
  the mains, 0 not, -1 unknown; remaining, full, rate in unit's (0 mWh
  and mW, 1 mAh and mA); percent -1 when not known. Without a battery
  nothing is served and acpid ends; without ACPI (a Raspberry Pi, a PC
  whose tables the kernel does not give) at once.
*/

#include <stdio.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>

#include "acpi.h"

#define SERVICE "battery"
#define PROTOCOL "battery/1"

static int devices, shown;

/* ---- what was found ---- */

/* a device of the namespace: counted; its path and _HID logged, the
   first 40 */
static ACPI_STATUS one_device(ACPI_HANDLE h, UINT32 level, void * ctx, void ** ret)
{
  ACPI_DEVICE_INFO * info;
  char path[128];
  ACPI_BUFFER b = { sizeof path, path };
  (void)level; (void)ctx; (void)ret;
  devices++;
  if (AcpiGetName(h, ACPI_FULL_PATHNAME, &b) != AE_OK) strcpy(path, "?");
  if (AcpiGetObjectInfo(h, &info) != AE_OK) return AE_OK;
  if ((info->Valid & ACPI_VALID_HID) && shown < 40) {
    ACPI_OBJECT sta;
    ACPI_BUFFER sb = { sizeof sta, &sta };
    int absent = AcpiEvaluateObjectTyped(h, "_STA", NULL, &sb, ACPI_TYPE_INTEGER) == AE_OK &&
                 !(sta.Integer.Value & ACPI_STA_DEVICE_PRESENT);
    shown++;
    mynos_log("acpid:   %s %s%s\n", path, info->HardwareId.String, absent ? " (not present)" : "");
  }
  ACPI_FREE(info);
  return AE_OK;
}

/* ---- the embedded controller: ACPI's EC protocol on its two ports ---- */

#define EC_OBF 0x01                              /* (status: output full) */
#define EC_IBF 0x02                              /* (input full) */
static unsigned int ec_data, ec_cmd;              /* 0: none */
static pthread_mutex_t ec_mx = PTHREAD_MUTEX_INITIALIZER;
static int ec_errors;

static UINT32 ec_status(void) { UINT32 v = 0xFF; AcpiOsReadPort(ec_cmd, &v, 8); return v; }

/* until the status bit is as asked (set or clear), 100 ms at most */
static int ec_wait(UINT32 bit, int set)
{
  int i;
  for (i = 0; i < 2000; i++) {
    if (!!(ec_status() & bit) == set) return 0;
    if (i < 100) AcpiOsStall(10); else mynos_sleep(50);
  }
  return -1;
}

static int ec_read(UINT8 addr, UINT8 * out)
{
  UINT32 v;
  if (ec_wait(EC_IBF, 0)) return -1;
  AcpiOsWritePort(ec_cmd, 0x80, 8);
  if (ec_wait(EC_IBF, 0)) return -1;
  AcpiOsWritePort(ec_data, addr, 8);
  if (ec_wait(EC_OBF, 1)) return -1;
  AcpiOsReadPort(ec_data, &v, 8);
  *out = (UINT8)v;
  return 0;
}

static int ec_write(UINT8 addr, UINT8 value)
{
  if (ec_wait(EC_IBF, 0)) return -1;
  AcpiOsWritePort(ec_cmd, 0x81, 8);
  if (ec_wait(EC_IBF, 0)) return -1;
  AcpiOsWritePort(ec_data, addr, 8);
  if (ec_wait(EC_IBF, 0)) return -1;
  AcpiOsWritePort(ec_data, value, 8);
  return ec_wait(EC_IBF, 0);
}

/* AML's access to an EC field: a byte at a time, as wide as asked */
static ACPI_STATUS ec_space(UINT32 function, ACPI_PHYSICAL_ADDRESS address, UINT32 bits, UINT64 * value,
                            void * handler_ctx, void * region_ctx)
{
  UINT32 i, n = bits / 8;
  int bad = 0;
  (void)handler_ctx; (void)region_ctx;
  if (!n || n > 8 || address + n > 0x100) return AE_BAD_PARAMETER;
  pthread_mutex_lock(&ec_mx);
  if ((function & ACPI_IO_MASK) == ACPI_READ) {
    *value = 0;
    for (i = 0; i < n && !bad; i++) {
      UINT8 b;
      if (ec_read((UINT8)(address + i), &b)) bad = 1;
      else *value |= (UINT64)b << (8 * i);
    }
  } else
    for (i = 0; i < n && !bad; i++)
      if (ec_write((UINT8)(address + i), (UINT8)(*value >> (8 * i)))) bad = 1;
  pthread_mutex_unlock(&ec_mx);
  if (bad && ec_errors++ < 5)
    mynos_log("acpid: the embedded controller did not answer (%s at %02llx, status %02x)\n",
              (function & ACPI_IO_MASK) == ACPI_READ ? "read" : "write", (unsigned long long)address, ec_status());
  return bad ? AE_TIME : AE_OK;
}

static ACPI_STATUS ec_setup(ACPI_HANDLE function, UINT32 op, void * handler_ctx, void ** region_ctx)
{
  (void)function; (void)handler_ctx;
  *region_ctx = op == ACPI_REGION_DEACTIVATE ? NULL : handler_ctx;
  return AE_OK;
}

/* the EC's ports: its _CRS's two I/O ranges, data then command */
static int ec_ports_n;
static ACPI_STATUS ec_resource(ACPI_RESOURCE * r, void * ctx)
{
  unsigned int port = 0;
  (void)ctx;
  if (r->Type == ACPI_RESOURCE_TYPE_IO) port = r->Data.Io.Minimum;
  else if (r->Type == ACPI_RESOURCE_TYPE_FIXED_IO) port = r->Data.FixedIo.Address;
  else return AE_OK;
  if (ec_ports_n == 0) ec_data = port;
  else if (ec_ports_n == 1) ec_cmd = port;
  ec_ports_n++;
  return AE_OK;
}

static ACPI_HANDLE ec_dev;
static int ec_served;                            /* its address space ours (acpi/1's parts) */
static ACPI_STATUS found_ec(ACPI_HANDLE h, UINT32 level, void * ctx, void ** ret)
{
  (void)level; (void)ctx; (void)ret;
  if (!ec_dev) ec_dev = h;
  return AE_OK;
}

static void ec_start(void)
{
  ACPI_TABLE_ECDT * ecdt;
  ACPI_STATUS s;
  char path[128];
  ACPI_BUFFER b = { sizeof path, path };
  AcpiGetDevices("PNP0C09", found_ec, NULL, NULL);
  if (ec_dev) AcpiWalkResources(ec_dev, METHOD_NAME__CRS, ec_resource, NULL);
  if ((!ec_data || !ec_cmd) && AcpiGetTable(ACPI_SIG_ECDT, 1, (ACPI_TABLE_HEADER **)&ecdt) == AE_OK) {
    ec_cmd = (unsigned int)ecdt->Control.Address;
    ec_data = (unsigned int)ecdt->Data.Address;
    if (!ec_dev) AcpiGetHandle(NULL, (const char *)ecdt->Id, &ec_dev);
  }
  if (!ec_dev || !ec_data || !ec_cmd) {
    if (ec_dev) mynos_log("acpid: an embedded controller without its ports\n");
    return;
  }
  if (AcpiGetName(ec_dev, ACPI_FULL_PATHNAME, &b) != AE_OK) strcpy(path, "?");
  /* (its _REG run here: the firmware told the EC is ours, ECAV on the Y11) */
  s = AcpiInstallAddressSpaceHandler(ec_dev, ACPI_ADR_SPACE_EC, ec_space, ec_setup, NULL);
  ec_served = s == AE_OK;
  mynos_log("acpid: the embedded controller %s, ports %x (data) and %x (command), status %02x: %s\n", path,
            ec_data, ec_cmd, ec_status(), s == AE_OK ? "served" : AcpiFormatException(s));
}

/* the EC's events: while its status says one waits (SCI_EVT), query
   it (0x84) for its number, run its _Qxx. On a thread of ACPICA's
   (AcpiOsExecute), never in the GPE's handler */
#define EC_SCI_EVT 0x20
static int ec_querying;
static int queries_logged, notifies_logged, fixed_logged;

static void ec_queries(void * ctx)
{
  int k;
  (void)ctx;
  for (k = 0; k < 16; k++) {
    UINT32 q = 0;
    char name[8];
    int got;
    pthread_mutex_lock(&ec_mx);
    got = (ec_status() & EC_SCI_EVT) && !ec_wait(EC_IBF, 0);
    if (got) {
      AcpiOsWritePort(ec_cmd, 0x84, 8);
      got = !ec_wait(EC_OBF, 1);
      if (got) AcpiOsReadPort(ec_data, &q, 8);
    }
    pthread_mutex_unlock(&ec_mx);
    if (!got || !(q & 0xFF)) {
      if (k == 0 && queries_logged < 200) {
        queries_logged++;
        mynos_log("acpid: the EC's query: %s (status %02x)\n", got ? "none waiting (0)" : "no answer", ec_status());
      }
      break;
    }
    snprintf(name, sizeof name, "_Q%02X", q & 0xFF);
    {
      ACPI_STATUS s = AcpiEvaluateObject(ec_dev, name, NULL, NULL);
      if (queries_logged < 200) {
        queries_logged++;
        mynos_log("acpid: the EC's query %s: %s\n", name, s == AE_OK ? "run" : AcpiFormatException(s));
      }
    }
  }
  __sync_lock_release(&ec_querying);
}

static int quiet_gpes;
static UINT32 ec_gpe_handler(ACPI_HANDLE dev, UINT32 gpe, void * ctx)
{
  UINT32 st = ec_status();
  (void)dev; (void)gpe; (void)ctx;
  if (!(st & EC_SCI_EVT) && quiet_gpes < 5) {
    quiet_gpes++;
    mynos_log("acpid: the EC's GPE, no event waiting (status %02x)\n", st);
  }
  if ((st & EC_SCI_EVT) && !__sync_lock_test_and_set(&ec_querying, 1))
    if (AcpiOsExecute(OSL_NOTIFY_HANDLER, ec_queries, NULL) != AE_OK) __sync_lock_release(&ec_querying);
  return ACPI_REENABLE_GPE;
}

/* the EC's GPE (its _GPE): its handler ours */
static void ec_events(void)
{
  ACPI_OBJECT o;
  ACPI_BUFFER b = { sizeof o, &o };
  ACPI_STATUS s;
  if (!ec_dev || !ec_cmd) return;
  if (AcpiEvaluateObjectTyped(ec_dev, "_GPE", NULL, &b, ACPI_TYPE_INTEGER) != AE_OK) {
    mynos_log("acpid: the EC has no _GPE: its events not served\n");
    return;
  }
  s = AcpiInstallGpeHandler(NULL, (UINT32)o.Integer.Value, ACPI_GPE_EDGE_TRIGGERED, ec_gpe_handler, NULL);
  if (s == AE_OK) s = AcpiEnableGpe(NULL, (UINT32)o.Integer.Value);
  mynos_log("acpid: the EC's events on GPE %llu: %s\n", (unsigned long long)o.Integer.Value,
            s == AE_OK ? "served" : AcpiFormatException(s));
  ec_gpe_handler(NULL, 0, NULL);                 /* (one waiting already) */
}

/* ---- the batteries and the AC adapter ---- */

#define MAXBAT 4
static ACPI_HANDLE bats[MAXBAT], acs[2];
static int nbats, nacs;

static ACPI_STATUS found(ACPI_HANDLE h, UINT32 level, void * ctx, void ** ret)
{
  char path[128];
  ACPI_BUFFER b = { sizeof path, path };
  int ac = ctx != NULL;
  (void)level; (void)ret;
  if (ac ? nacs >= 2 : nbats >= MAXBAT) return AE_OK;
  if (ac) acs[nacs++] = h; else bats[nbats++] = h;
  if (AcpiGetName(h, ACPI_FULL_PATHNAME, &b) != AE_OK) strcpy(path, "?");
  mynos_log("acpid: %s at %s\n", ac ? "an AC adapter" : "a battery", path);
  return AE_OK;
}

struct status { int batteries, percent, state, ac, remaining, full, rate, unit; };
static struct status st = { 0, -1, 0, -1, -1, -1, -1, -1 };
static pthread_mutex_t st_mx = PTHREAD_MUTEX_INITIALIZER;

static long long integer(ACPI_OBJECT * p, UINT32 i)
{
  if (i >= p->Package.Count || p->Package.Elements[i].Type != ACPI_TYPE_INTEGER) return -1;
  if (p->Package.Elements[i].Integer.Value >= 0xFFFFFFFFULL) return -1;       /* (unknown) */
  return (long long)p->Package.Elements[i].Integer.Value;
}

static int evaluate(ACPI_HANDLE h, const char * name, ACPI_BUFFER * b)
{
  b->Length = ACPI_ALLOCATE_BUFFER;
  b->Pointer = NULL;
  if (AcpiEvaluateObject(h, (char *)name, NULL, b) != AE_OK) return -1;
  if (((ACPI_OBJECT *)b->Pointer)->Type != ACPI_TYPE_PACKAGE) { ACPI_FREE(b->Pointer); return -1; }
  return 0;
}

static void critical(const struct status * n, long long low);

/* each battery's figures now (the full charge once: _BIX/_BIF, and the
   firmware's low capacity, its "design capacity of low") */
static void measure(void)
{
  static long long full[MAXBAT], unit[MAXBAT] = { -1, -1, -1, -1 }, lowcap[MAXBAT];
  struct status n = { 0, -1, 0, -1, 0, 0, 0, -1 };
  long long low = 0;
  int i, known = 0;
  for (i = 0; i < nbats; i++) {
    ACPI_OBJECT o;
    ACPI_BUFFER sb = { sizeof o, &o }, b;
    if (AcpiEvaluateObjectTyped(bats[i], "_STA", NULL, &sb, ACPI_TYPE_INTEGER) == AE_OK && !(o.Integer.Value & 0x10))
      continue;                                  /* (bit 4: a battery is in) */
    n.batteries++;
    if (unit[i] < 0 || full[i] <= 0) {
      if (evaluate(bats[i], "_BIX", &b) == 0) {  /* ACPI 4: revision first */
        unit[i] = integer(b.Pointer, 1);
        full[i] = integer(b.Pointer, 3);
        if (full[i] <= 0) full[i] = integer(b.Pointer, 2);
        lowcap[i] = integer(b.Pointer, 7);
        ACPI_FREE(b.Pointer);
      } else if (evaluate(bats[i], "_BIF", &b) == 0) {
        unit[i] = integer(b.Pointer, 0);
        full[i] = integer(b.Pointer, 2);
        if (full[i] <= 0) full[i] = integer(b.Pointer, 1);
        lowcap[i] = integer(b.Pointer, 6);
        ACPI_FREE(b.Pointer);
      }
    }
    if (evaluate(bats[i], "_BST", &b) == 0) {
      long long state = integer(b.Pointer, 0), rate = integer(b.Pointer, 1), left = integer(b.Pointer, 2);
      ACPI_FREE(b.Pointer);
      /* a rate as a signed 16-bit number (the TravelMate P253-M's: 64092,
         i.e. -1444 mA charging; 65535, -1): its size, as Linux's
         acpi_battery_get_state ("(dis)charge rate invalid") */
      if (rate > 0x7FFF && rate <= 0xFFFF) rate = 0x10000 - rate;
      if (state >= 0) n.state |= (int)state;
      if (left >= 0 && full[i] > 0) {
        n.remaining += (int)left;
        n.full += (int)full[i];
        if (lowcap[i] > 0 && lowcap[i] * 10 <= full[i]) low += lowcap[i];   /* (at most 10%) */
        known = 1;
      }
      if (rate > 0) n.rate += (int)rate;
      n.unit = (int)unit[i];
    }
  }
  if (known && n.full > 0) {
    n.percent = (int)(100LL * n.remaining / n.full);
    if (n.percent > 100) n.percent = 100;
  } else
    n.remaining = n.full = -1;
  for (i = 0; i < nacs; i++) {
    ACPI_OBJECT o;
    ACPI_BUFFER b = { sizeof o, &o };
    if (AcpiEvaluateObjectTyped(acs[i], "_PSR", NULL, &b, ACPI_TYPE_INTEGER) == AE_OK)
      n.ac = n.ac == 1 || o.Integer.Value ? 1 : 0;
  }
  pthread_mutex_lock(&st_mx);
  if (n.batteries != st.batteries || n.ac != st.ac || (n.state & 3) != (st.state & 3) || (n.state & 4) != (st.state & 4) ||
      (n.percent >= 0) != (st.percent >= 0))
    mynos_log("acpid: battery %d%%, %s%s; %s (%d of %d %s, rate %d)\n", n.percent,
              n.state & 2 ? "charging" : n.state & 1 ? "discharging" : "neither charging nor discharging",
              n.state & 4 ? ", critical" : "", n.ac == 1 ? "on the mains" : n.ac == 0 ? "not on the mains" : "the mains not known",
              n.remaining, n.full, n.unit == 1 ? "mAh" : n.unit == 0 ? "mWh" : "units", n.rate);
  st = n;
  pthread_mutex_unlock(&st_mx);
  critical(&n, low);
}

static void * poll_thread(void * arg)
{
  (void)arg;
  for (;;) {
    mynos_sleep(15000000);
    measure();
  }
  return NULL;
}

/* ---- the power button, the lid ---- */

/* a request of a service: protocol, case, no argument; 0 if answered */
/* the same with one int argument (nargs 1), an int reply kept (out) */
static int ask_int(const char * service, const char * protocol, int kind, int nargs, long arg, long * out)
{
  wire_writer w;
  mynos_msg_t * m;
  int port = mynos_registryLookUp((char *)service), ch, res = -1;
  if (port < 0) return -1;
  wire_writer_init(&w);
  wire_put_cstring(&w, protocol);
  wire_put_int(&w, kind);
  if (nargs) wire_put_int(&w, arg);
  if (w.error || (ch = mynos_connectToPort(port)) < 0) { wire_writer_free(&w); return -1; }
  mynos_send(ch, w.buf, w.len, 0);
  wire_writer_free(&w);
  if (mynos_recv(ch, &m, 0, 2000) == 0) {
    wire_reader r;
    wire_reader_init(&r, m->start, m->size);
    res = wire_get_int(&r) == 0 && !r.error ? 0 : -1;
    if (res == 0 && out) {
      *out = (long)wire_get_int(&r);
      if (r.error) res = -1;
    }
    mynos_freeMsg(&m);
  }
  mynos_freeChannel(ch);
  return res;
}

static int ask(const char * service, const char * protocol, int kind)
{
  return ask_int(service, protocol, kind, 0, 0, NULL);
}

static int shutting_down;
static void power_off(void * ctx)
{
  mynos_log("acpid: %s: shutting down\n", ctx ? (const char *)ctx : "the power button");
  if (ask("power", "power/1", 0) < 0) {
    mynos_log("acpid: init did not answer power/1\n");
    shutting_down = 0;
  }
}

static void power_button(void)
{
  if (__sync_lock_test_and_set(&shutting_down, 1)) return;     /* (once) */
  AcpiOsExecute(OSL_NOTIFY_HANDLER, power_off, NULL);
}

/* the batteries nearly empty, not on the mains: the machine off, as the
   power button would (init's shutdown: the disks written first). Critical
   when _BST says so, at 3% or under, or at the firmware's low capacity
   (when it is at most a tenth of the full one); still so 10 s later (one
   reading is not trusted) */
#define CRITICAL_PERCENT 3
static void critical(const struct status * n, long long low)
{
  static time_t since;
  int crit = n->batteries > 0 && n->ac != 1 && !(n->state & 2) && (n->state & 1) &&
             ((n->state & 4) || (n->percent >= 0 && n->percent <= CRITICAL_PERCENT) ||
              (low > 0 && n->remaining >= 0 && n->remaining <= low));
  if (!crit) { since = 0; return; }
  if (!since) {
    since = time(NULL);
    mynos_log("acpid: the battery critical (%d%%, %d left, the firmware's low %lld): off if still so in 10 s\n",
              n->percent, n->remaining, low);
    return;
  }
  if (time(NULL) - since < 10 || __sync_lock_test_and_set(&shutting_down, 1)) return;
  AcpiOsExecute(OSL_NOTIFY_HANDLER, power_off, (void *)"the battery nearly empty");
}

static UINT32 power_event(void * ctx)
{
  (void)ctx;
  power_button();
  return ACPI_INTERRUPT_HANDLED;
}

static ACPI_HANDLE lid, pbuttons[2];
static int npbuttons;
static ACPI_STATUS found_lid(ACPI_HANDLE h, UINT32 level, void * ctx, void ** ret)
{
  (void)level; (void)ctx; (void)ret;
  if (!lid) lid = h;
  return AE_OK;
}
static ACPI_STATUS found_button(ACPI_HANDLE h, UINT32 level, void * ctx, void ** ret)
{
  (void)level; (void)ctx; (void)ret;
  if (npbuttons < 2) pbuttons[npbuttons++] = h;
  return AE_OK;
}

/* the lid: open (1) or closed (0), its _LID's; -1 unknown */
static int lid_open(void)
{
  ACPI_OBJECT o;
  ACPI_BUFFER b = { sizeof o, &o };
  if (!lid || AcpiEvaluateObjectTyped(lid, "_LID", NULL, &b, ACPI_TYPE_INTEGER) != AE_OK) return -1;
  return o.Integer.Value != 0;
}

/* the lid as it is now (its event, or _LID read): on a change, the
   screen off (closed) or on (open) */
static int lid_state = -1;
static pthread_mutex_t lid_mx = PTHREAD_MUTEX_INITIALIZER;
static void lid_changed(int open, const char * how)
{
  int was;
  pthread_mutex_lock(&lid_mx);
  was = lid_state;
  lid_state = open;
  pthread_mutex_unlock(&lid_mx);
  if (was == open) return;
  mynos_log("acpid: the lid %s (%s): the screen %s\n", open ? "opened" : "closed", how, open ? "on" : "off");
  if (ask("display", "display/1", open ? 36 : 30) < 0) mynos_log("acpid: displayd did not answer\n");
}

static void measure(void);

/* a display output (ACPI's video extension, its appendix B): its own
   brightness methods, or its parent the display adapter (_DOS, _DOD) */
static int display_output(ACPI_HANDLE h)
{
  ACPI_HANDLE t, parent;
  if (AcpiGetHandle(h, "_BCM", &t) == AE_OK || AcpiGetHandle(h, "_BCL", &t) == AE_OK) return 1;
  if (AcpiGetParent(h, &parent) != AE_OK) return 0;
  return AcpiGetHandle(parent, "_DOS", &t) == AE_OK || AcpiGetHandle(parent, "_DOD", &t) == AE_OK;
}

/* the brightness keys (a display output's Notify 0x86 brighter, 0x87
   dimmer: the TravelMate P253-M's Fn+Right/Left, its EC's _Q12/_Q11):
   displayd's backlight a step (display/1's brightness, 37) */
static int brightness_logged;
static void brightness(int step)
{
  long level = -1;
  int r = ask_int("display", "display/1", 37, 1, step, &level);
  if (brightness_logged < 40) {
    brightness_logged++;
    if (r == 0) mynos_log("acpid: the brightness key (%s): %ld%%\n", step > 0 ? "brighter" : "dimmer", level);
    else mynos_log("acpid: the brightness key (%s): displayd drives no backlight, or did not answer\n",
                   step > 0 ? "brighter" : "dimmer");
  }
}

/* every device's Notify (ACPICA's thread): the lid, a button, a battery */
static void notified(ACPI_HANDLE h, UINT32 value, void * ctx)
{
  int i;
  (void)ctx;
  if (notifies_logged < 200) {
    char path[128];
    ACPI_BUFFER b = { sizeof path, path };
    if (AcpiGetName(h, ACPI_FULL_PATHNAME, &b) != AE_OK) strcpy(path, "?");
    notifies_logged++;
    mynos_log("acpid: Notify(%s, 0x%x)\n", path, value);
  }
  if ((value == 0x86 || value == 0x87) && display_output(h)) {
    brightness(value == 0x86 ? 1 : -1);
    return;
  }
  if (h == lid && value == 0x80) {
    int open = lid_open();
    if (open >= 0) lid_changed(open, "its event");
    else mynos_log("acpid: the lid's event, its _LID not read\n");
    return;
  }
  for (i = 0; i < npbuttons; i++)
    if (h == pbuttons[i] && value == 0x80) { power_button(); return; }
  for (i = 0; i < nbats; i++)
    if (h == bats[i]) { measure(); return; }
  for (i = 0; i < nacs; i++)
    if (h == acs[i]) { measure(); return; }
}

/* every GPE and fixed event: the first 3 of each GPE in the log, their
   counts each minute (events_thread) */
static unsigned int gpe_count[256], gpe_logged[256];
static void any_event(UINT32 type, ACPI_HANDLE dev, UINT32 number, void * ctx)
{
  (void)dev; (void)ctx;
  if (type == ACPI_EVENT_TYPE_GPE) {
    number &= 0xFF;
    __sync_fetch_and_add(&gpe_count[number], 1);
    if (gpe_logged[number] < 3) { gpe_logged[number]++; mynos_log("acpid: GPE %u\n", number); }
  } else if (fixed_logged < 50) {
    fixed_logged++;
    mynos_log("acpid: fixed event %u\n", number);
  }
}

/* the lid: _LID read every half second, in case its event is lost; the
   GPEs' counts in the log each minute, the first 10 */
static void * events_thread(void * arg)
{
  static unsigned int last[256];
  int n;
  (void)arg;
  for (n = 1;; n++) {
    mynos_sleep(500000);
    if (lid) {
      int open = lid_open();
      if (open >= 0) lid_changed(open, "seen by its _LID");
    }
    if (n % 120 == 0 && n <= 1200) {
      char line[256];
      int i, len = 0;
      for (i = 0; i < 256; i++) {
        unsigned int c = gpe_count[i];
        if (c != last[i] && len < (int)sizeof line - 24)
          len += snprintf(line + len, sizeof line - len, " %d:%u", i, c - last[i]);
        last[i] = c;
      }
      if (len) mynos_log("acpid: GPEs in the last minute (number:times):%s\n", line);
    }
  }
  return NULL;
}

static int fixed_button;                        /* the fixed power button served */
static void events(void)
{
  ACPI_STATUS s;
  AcpiInstallGlobalEventHandler(any_event, NULL);
  s = AcpiInstallFixedEventHandler(ACPI_EVENT_POWER_BUTTON, power_event, NULL);
  fixed_button = s == AE_OK;
  mynos_log("acpid: the power button (fixed): %s\n", s == AE_OK ? "served" : AcpiFormatException(s));
  AcpiGetDevices("PNP0C0C", found_button, NULL, NULL);
  AcpiGetDevices("PNP0C0D", found_lid, NULL, NULL);
  if (npbuttons) mynos_log("acpid: %d power button device(s)\n", npbuttons);
  if (lid) {
    lid_state = lid_open();
    mynos_log("acpid: a lid, %s\n", lid_state == 1 ? "open" : lid_state == 0 ? "closed" : "its state unknown");
  }
  s = AcpiInstallNotifyHandler(ACPI_ROOT_OBJECT, ACPI_ALL_NOTIFY, notified, NULL);
  if (s != AE_OK) mynos_log("acpid: notifies not served (%s)\n", AcpiFormatException(s));
  ec_events();
  AcpiUpdateAllGpes();                           /* (the GPEs with methods: _Lxx, _Exx) */
  {
    pthread_t t;
    pthread_create(&t, NULL, events_thread, NULL);
  }
}

/* ---- the service ---- */

static const wire_request_doc docs[] = {
  { 1, "status", "U",
    "(batteries:I,percent:I,state:I,ac:I,remaining:I,full:I,rate:I,unit:I)",
    "The batteries in, the charge (percent, -1 unknown), the state (bits: 1 discharging, 2 "
    "charging, 4 critical), on the mains (1, 0 not, -1 unknown); the charge left and full, the "
    "rate, in unit's (0 mWh and mW, 1 mAh and mA): -1 unknown. From the firmware's ACPI, "
    "every 15 s." },
};

static void serve(int port)
{
  for (;;) {
    int ch = mynos_listenPort(port);
    mynos_msg_t * msg;
    wire_reader r;
    wire_writer w;
    const char * id;
    unsigned int idlen;
    if (ch < 0) continue;
    if (mynos_recv(ch, &msg, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    id = wire_get_string(&r, &idlen);
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen) && wire_at_end(&r))
      wire_reply_description(&w, PROTOCOL, "A laptop's batteries and its AC adapter (acpid, ACPI).",
                             docs, sizeof docs / sizeof docs[0]);
    else if (!r.error && idlen == strlen(PROTOCOL) && !memcmp(id, PROTOCOL, idlen) &&
             wire_get_int(&r) == 0 && wire_at_end(&r) && !r.error) {
      struct status s;
      pthread_mutex_lock(&st_mx);
      s = st;
      pthread_mutex_unlock(&st_mx);
      wire_reply_ok(&w);
      wire_put_int(&w, s.batteries);
      wire_put_int(&w, s.percent);
      wire_put_int(&w, s.state);
      wire_put_int(&w, s.ac);
      wire_put_int(&w, s.remaining);
      wire_put_int(&w, s.full);
      wire_put_int(&w, s.rate);
      wire_put_int(&w, s.unit);
    } else
      wire_reply_error(&w, "invalid: " SERVICE " speaks " PROTOCOL);
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
    mynos_freeChannel(ch);
  }
}

/* ---- the machine off (mynos-gx3x.14.4): "acpi", protocol acpi/1 ---- */

static const wire_request_doc acpi_docs[] = {
  { 0, "power_off", "U", "U",
    "Turn the machine off: the firmware's _PTS, every GPE disabled and cleared, then sleep "
    "state 5. Answered first, then done." },
  { 1, "parts", "U", "L<(kind:S,path:S,(hid:S,state:S))>",
    "What acpid found and serves (hwsupport): each battery (PNP0C0A), AC adapter (ACPI0003), "
    "lid (PNP0C0D), power button (PNP0C0C, or the fixed one: hid \"fixed\") and embedded "
    "controller (PNP0C09): its kind (battery, ac, lid, button, ec), its path in the namespace, "
    "its _HID, and its state in a few words." },
};

/* one of parts's: kind, h's path, hid, state */
static void part(wire_writer * w, const char * kind, ACPI_HANDLE h, const char * hid, const char * state)
{
  char path[128];
  ACPI_BUFFER b = { sizeof path, path };
  if (!h || AcpiGetName(h, ACPI_FULL_PATHNAME, &b) != AE_OK) strcpy(path, "");
  wire_put_cstring(w, kind);
  wire_put_cstring(w, path);
  wire_put_cstring(w, hid);
  wire_put_cstring(w, state);
}

static void parts(wire_writer * w)
{
  struct status s;
  char line[64];
  int i, open;
  pthread_mutex_lock(&st_mx);
  s = st;
  pthread_mutex_unlock(&st_mx);
  pthread_mutex_lock(&lid_mx);
  open = lid_state;
  pthread_mutex_unlock(&lid_mx);
  wire_put_int(w, nbats + nacs + (lid != NULL) + npbuttons + fixed_button + (ec_dev != NULL));
  for (i = 0; i < nbats; i++) {
    if (s.percent >= 0) snprintf(line, sizeof line, "%d%%%s", s.percent,
                                 s.state & 2 ? ", charging" : s.state & 1 ? ", discharging" : "");
    else snprintf(line, sizeof line, "its charge not known");
    part(w, "battery", bats[i], "PNP0C0A", line);
  }
  for (i = 0; i < nacs; i++)
    part(w, "ac", acs[i], "ACPI0003", s.ac == 1 ? "on the mains" : s.ac == 0 ? "not on the mains" : "not known");
  if (lid) part(w, "lid", lid, "PNP0C0D", open == 1 ? "open" : open == 0 ? "closed" : "its state not known");
  if (fixed_button) part(w, "button", NULL, "fixed", "served");
  for (i = 0; i < npbuttons; i++) part(w, "button", pbuttons[i], "PNP0C0C", "served");
  if (ec_dev) part(w, "ec", ec_dev, "PNP0C09", ec_served ? "served" : ec_cmd ? "not served" : "without its ports");
}

/* sleep state 5 as ACPICA's (Linux's acpi_power_off): _PTS(5), then
   every GPE off and every status cleared (an event pending woke the Y11
   at once), SLP_TYP and SLP_EN */
static void * soft_off(void * arg)
{
  ACPI_STATUS s;
  (void)arg;
  mynos_sleep(100000);                           /* (the reply on its way) */
  mynos_log("acpid: the machine off (S5)\n");
  if ((s = AcpiEnterSleepStatePrep(ACPI_STATE_S5)) != AE_OK)
    mynos_log("acpid: S5's preparation: %s\n", AcpiFormatException(s));
  s = AcpiEnterSleepState(ACPI_STATE_S5);
  mynos_log("acpid: still on after S5 (%s)\n", AcpiFormatException(s));
  return NULL;
}

static void * serve_acpi(void * arg)
{
  int port = (int)(long)arg;
  for (;;) {
    int ch = mynos_listenPort(port);
    mynos_msg_t * msg;
    wire_reader r;
    wire_writer w;
    const char * id;
    unsigned int idlen;
    int off = 0;
    if (ch < 0) continue;
    if (mynos_recv(ch, &msg, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    id = wire_get_string(&r, &idlen);
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen) && wire_at_end(&r))
      wire_reply_description(&w, "acpi/1", "A PC's ACPI (acpid, ACPICA): the machine turned off as its firmware says.",
                             acpi_docs, sizeof acpi_docs / sizeof acpi_docs[0]);
    else if (!r.error && idlen == strlen("acpi/1") && !memcmp(id, "acpi/1", idlen)) {
      long long op = wire_get_int(&r);
      if (op == 0 && wire_at_end(&r) && !r.error) {
        wire_reply_ok(&w);
        off = 1;
      } else if (op == 1 && wire_at_end(&r) && !r.error) {
        wire_reply_ok(&w);
        parts(&w);
      } else
        wire_reply_error(&w, "invalid: acpi speaks acpi/1");
    } else
      wire_reply_error(&w, "invalid: acpi speaks acpi/1");
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
    mynos_freeChannel(ch);
    if (off) {
      pthread_t t;
      pthread_create(&t, NULL, soft_off, NULL);
    }
  }
  return NULL;
}

int main(void)
{
  ACPI_STATUS s;
  ACPI_BUFFER b = { ACPI_ALLOCATE_BUFFER, NULL };
  UINT32 i, sci = 0;
  int port;
  pthread_t t;
#if !defined __x86_64__ && !defined __i386__
  return MYNOS_EXIT_NO_DEVICE;                  /* (no ACPI here) */
#endif
  if ((s = AcpiInitializeSubsystem()) != AE_OK) {
    mynos_log("acpid: ACPICA not started (%s)\n", AcpiFormatException(s));
    return 1;
  }
  if ((s = AcpiInitializeTables(NULL, 32, FALSE)) != AE_OK) {
    mynos_log("acpid: no ACPI tables (%s)\n", AcpiFormatException(s));
    return MYNOS_EXIT_NO_DEVICE;
  }
  for (i = 0;; i++) {
    ACPI_TABLE_HEADER * h;
    if (AcpiGetTableByIndex(i, &h) != AE_OK) break;
    mynos_log("acpid: table %.4s, %u bytes, revision %u, %.6s %.8s\n", h->Signature, h->Length, h->Revision,
              h->OemId, h->OemTableId);
  }
  if ((s = AcpiLoadTables()) != AE_OK) {
    mynos_log("acpid: the tables not loaded (%s)\n", AcpiFormatException(s));
    return 1;
  }
  /* the machine in the mode the firmware left it: no SCI, no events yet
     (mynos-gx3x.14.3) */
  if ((s = AcpiEnableSubsystem(ACPI_FULL_INITIALIZATION)) != AE_OK)
    mynos_log("acpid: AcpiEnableSubsystem: %s\n", AcpiFormatException(s));
  AcpiReadBitRegister(ACPI_BITREG_SCI_ENABLE, &sci);
  mynos_log("acpid: the firmware's mode: %s\n", sci ? "ACPI (SCI_EN set)" : "legacy (SCI_EN clear: the firmware's SMM may use the EC too)");
  ec_start();
  if ((s = AcpiInitializeObjects(ACPI_FULL_INITIALIZATION)) != AE_OK)
    mynos_log("acpid: AcpiInitializeObjects: %s\n", AcpiFormatException(s));
  AcpiWalkNamespace(ACPI_TYPE_DEVICE, ACPI_ROOT_OBJECT, ACPI_UINT32_MAX, one_device, NULL, NULL, NULL);
  mynos_log("acpid: %d devices in the namespace (%d with a _HID shown)\n", devices, shown);
  if ((s = AcpiEvaluateObject(NULL, "\\_S5", NULL, &b)) == AE_OK) {
    ACPI_OBJECT * o = b.Pointer;
    if (o->Type == ACPI_TYPE_PACKAGE && o->Package.Count >= 2 && o->Package.Elements[0].Type == ACPI_TYPE_INTEGER &&
        o->Package.Elements[1].Type == ACPI_TYPE_INTEGER)
      mynos_log("acpid: \\_S5: SLP_TYPa %llu, SLP_TYPb %llu\n",
                (unsigned long long)o->Package.Elements[0].Integer.Value,
                (unsigned long long)o->Package.Elements[1].Integer.Value);
    ACPI_FREE(b.Pointer);
  } else
    mynos_log("acpid: \\_S5: %s\n", AcpiFormatException(s));
  AcpiGetDevices("PNP0C0A", found, NULL, NULL);
  AcpiGetDevices("ACPI0003", found, "ac", NULL);
  if (nbats) measure();
  events();
  port = mynos_registryRegister("acpi");
  if (port < 0) mynos_log("acpid: cannot register acpi (%d)\n", port);
  else pthread_create(&t, NULL, serve_acpi, (void *)(long)port);
  if (!nbats)                                    /* (the events, the power) */
    for (;;) mynos_sleep(3600000000UL);
  port = mynos_registryRegister(SERVICE);
  if (port < 0) { mynos_log("acpid: cannot register (%d)\n", port); return 1; }
  pthread_create(&t, NULL, poll_thread, NULL);
  serve(port);
  return 0;
}
