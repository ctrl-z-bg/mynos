/*
  MyNOS: i2chid (mynos-gx3x.7), a touchpad on I2C, HID over I2C: its
  movements and buttons to displayd's "pointer" service, as usbd gives a
  USB mouse's.

  A laptop's touchpad (the BMAX Y11's: a Hantick HTIX5288) is a HID
  device on one of the chipset's I2C controllers (Intel's LPSS, a
  Synopsys DesignWare core), its interrupt a GPIO pin. What it is and
  where is in the firmware's ACPI tables, read once on a PC and written
  in that machine's /etc/i2chid.conf (none: i2chid ends at once):

    pci 00:17.3       the I2C controller (bus:dev.fn)
    address 0x2c      the touchpad's I2C address
    hid 0x20          its HID descriptor's register (_DSM's function 1)
    gpio GP3A 1       its interrupt's pin: the GPIO community whose base
                      the firmware keeps in GNVS's field GP3A, pad 1

  The driver (polled, no interrupt routing): the controller in D0, out of
  the LPSS's reset, master at 400 kHz (a 133 MHz clock); the HID
  descriptor read, the device powered on and reset, its report descriptor
  read and its mouse report found (relative X, Y; buttons; a wheel), or
  its digitizer's (absolute: the moves of one finger). Then, whenever the
  pin is low (a report waits: active low), the report read and sent.
  What it does goes to /var/hwinfo/i2chid.txt as well, if that folder
  is there (a stick brought back from the machine).
*/

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <unistd.h>
#include <time.h>
#include <sys/stat.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */
void pci_write32(int bus, int dev, int fn, int reg, unsigned int v);

static FILE * trace;

static void say(const char * fmt, ...)
{
  char line[256];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(line, sizeof line, fmt, ap);
  va_end(ap);
  mynos_log("i2chid: %s\n", line);
  if (trace) { fprintf(trace, "%s\n", line); fflush(trace); }
}

/* ---- the configuration ---- */

static int pbus = -1, pdev, pfn, address = -1, hidreg = 0x20, pad = -1;
static char gpio_field[8];

static int read_conf(void)
{
  FILE * f = fopen("/etc/i2chid.conf", "r");
  char line[128], w[32], v[32], x[32];
  if (!f) return -1;
  while (fgets(line, sizeof line, f)) {
    int n = sscanf(line, "%31s %31s %31s", w, v, x);
    if (n < 2 || w[0] == '#') continue;
    if (!strcmp(w, "pci")) sscanf(v, "%x:%x.%x", &pbus, &pdev, &pfn);
    else if (!strcmp(w, "address")) address = (int)strtol(v, NULL, 0);
    else if (!strcmp(w, "hid")) hidreg = (int)strtol(v, NULL, 0);
    else if (!strcmp(w, "gpio") && n == 3) {
      snprintf(gpio_field, sizeof gpio_field, "%.4s", v);
      pad = (int)strtol(x, NULL, 0);
    }
  }
  fclose(f);
  return pbus >= 0 && address >= 0 && pad >= 0 && gpio_field[0] ? 0 : -1;
}

/* ---- the GPIO pin: GNVS's field (DSDT), the community's PADBAR ---- */

static unsigned char dsdt[1 << 18];

/* AML's PkgLength at p: its value, its bytes in *n */
static unsigned int pkglen(const unsigned char * p, int * n)
{
  int extra = p[0] >> 6, i;
  unsigned int v;
  if (!extra) { *n = 1; return p[0] & 0x3F; }
  v = p[0] & 0x0F;
  for (i = 0; i < extra; i++) v |= (unsigned int)p[1 + i] << (4 + 8 * i);
  *n = 1 + extra;
  return v;
}

/* the 32-bit value of GNVS's field name (the firmware's: Intel's reference
   code keeps the GPIO communities' bases there): 0 if not found */
static unsigned int gnvs_field(const char * name)
{
  long len = mynos_acpiTable(-1, dsdt, sizeof dsdt), i;
  unsigned long base = 0;
  if (len <= 36) { say("no DSDT"); return 0; }
  if (len > (long)sizeof dsdt) len = sizeof dsdt;
  /* OperationRegion (GNVS, SystemMemory, DWordConst, ...) */
  for (i = 36; i + 12 < len && !base; i++)
    if (dsdt[i] == 0x5B && dsdt[i + 1] == 0x80 && !memcmp(dsdt + i + 2, "GNVS", 4) && dsdt[i + 6] == 0) {
      if (dsdt[i + 7] == 0x0C) base = dsdt[i + 8] | dsdt[i + 9] << 8 | dsdt[i + 10] << 16 | (unsigned long)dsdt[i + 11] << 24;
    }
  if (!base) { say("no GNVS region in the DSDT"); return 0; }
  /* Field (GNVS, ...) { NAME, bits, ... }: the field's bit offset */
  for (i = 36; i + 8 < len; i++)
    if (dsdt[i] == 0x5B && dsdt[i + 1] == 0x81) {
      int n, k;
      unsigned int plen = pkglen(dsdt + i + 2, &n), bit = 0;
      long p = i + 2 + n, end = i + 2 + plen;
      if (memcmp(dsdt + p, "GNVS", 4)) continue;
      p += 5;                                   /* the name, the flags */
      while (p < end && p < len) {
        if (dsdt[p] == 0x00) { p++; bit += pkglen(dsdt + p, &k); p += k; }          /* reserved */
        else if (dsdt[p] == 0x01) p += 3;                                             /* access */
        else if (dsdt[p] == 0x03) p += 4;                                             /* extended access */
        else if (dsdt[p] == 0x02) { say("GNVS: a connection field: not read"); return 0; }
        else {
          unsigned int size;
          char nm[5];
          memcpy(nm, dsdt + p, 4); nm[4] = 0;
          size = pkglen(dsdt + p + 4, &k);
          if (!strcmp(nm, name)) {
            unsigned long a = base + bit / 8;
            unsigned char * m = mynos_mapPhysical(a & ~0xFFFUL, 2);
            unsigned int v;
            if (!m || (bit & 7) || size != 32) { say("GNVS %s: not readable", name); return 0; }
            memcpy(&v, m + (a & 0xFFF), 4);
            say("GNVS at %lx, %s = %08x", base, name, v);
            return v;
          }
          bit += size;
          p += 4 + k;
        }
      }
    }
  say("no field %s in GNVS", name);
  return 0;
}

static volatile unsigned int * padcfg;          /* the pin's DW0 */

static int pin_low(void) { return !(padcfg[0] & 2); }   /* GPIORXSTATE: the pad's level */

static int gpio_init(void)
{
  unsigned int base = gnvs_field(gpio_field), padbar;
  volatile unsigned char * c;
  if (!base) return -1;
  c = mynos_mapPhysical(base & ~0xFFFu, 4);    /* the community: 16 KB */
  if (!c) { say("GPIO community at %x: not mapped", base); return -1; }
  c += base & 0xFFF;
  padbar = *(volatile unsigned int *)(c + 0x0C);
  if (padbar == 0 || padbar == 0xFFFFFFFF || padbar + 8 * (pad + 1) > 0x4000) {
    say("GPIO community at %x: PADBAR %x, not usable", base, padbar);
    return -1;
  }
  padcfg = (volatile unsigned int *)(c + padbar + 8 * pad);
  say("GPIO community %x, PADBAR %x; pad %d: DW0 %08x DW1 %08x (level %s)", base, padbar, pad,
      padcfg[0], padcfg[1], pin_low() ? "low" : "high");
  {
    char line[200];
    int k, at = 0;
    for (k = 0; k < 12 && padbar + 8 * (k + 1) <= 0x4000; k++)
      at += snprintf(line + at, sizeof line - at, "%08x ", *(volatile unsigned int *)(c + padbar + 8 * k));
    say("pads 0-11 DW0: %s", line);
  }
  return 0;
}

/* ---- the I2C controller: DesignWare, in Intel's LPSS ---- */

#define IC_CON          0x00
#define IC_TAR          0x04
#define IC_DATA_CMD     0x10
#define IC_FS_SCL_HCNT  0x1C
#define IC_FS_SCL_LCNT  0x20
#define IC_INTR_MASK    0x30
#define IC_RAW_INTR     0x34
#define IC_RX_TL        0x38
#define IC_TX_TL        0x3C
#define IC_CLR_INTR     0x40
#define IC_CLR_TX_ABRT  0x54
#define IC_ENABLE       0x6C
#define IC_STATUS       0x70
#define IC_TXFLR        0x74
#define IC_RXFLR        0x78
#define IC_SDA_HOLD     0x7C
#define IC_ABRT_SOURCE  0x80
#define IC_ENABLE_STAT  0x9C
#define IC_COMP_PARAM_1 0xF4
#define IC_COMP_TYPE    0xFC
#define LPSS_RESETS     0x204
#define CMD_READ        0x100
#define CMD_STOP        0x200
#define CMD_RESTART     0x400

static volatile unsigned char * ic;
static int tx_depth, rx_depth;

#define R(o)    (*(volatile unsigned int *)(ic + (o)))

static int i2c_init(void)
{
  unsigned int id = pci_read32(pbus, pdev, pfn, 0), bar, cap, i;
  if ((id & 0xFFFF) != 0x8086) { say("%02x:%02x.%x: %08x, not an Intel LPSS controller", pbus, pdev, pfn, id); return -1; }
  /* in D0 (the PCI power management capability), memory, bus master */
  for (cap = pci_read32(pbus, pdev, pfn, 0x34) & 0xFC; cap; cap = (pci_read32(pbus, pdev, pfn, cap) >> 8) & 0xFC)
    if ((pci_read32(pbus, pdev, pfn, cap) & 0xFF) == 1) {
      unsigned int pm = pci_read32(pbus, pdev, pfn, cap + 4);
      if (pm & 3) {
        pci_write32(pbus, pdev, pfn, cap + 4, pm & ~3u);
        mynos_sleep(10000);
        say("the controller from D%u to D0", pm & 3);
      }
      break;
    }
  pci_write32(pbus, pdev, pfn, 4, pci_read32(pbus, pdev, pfn, 4) | 0x6);
  bar = pci_read32(pbus, pdev, pfn, 0x10) & ~0xFu;
  ic = mynos_mapPhysical(bar, 1);
  if (!ic) { say("the controller at %x: not mapped", bar); return -1; }
  R(LPSS_RESETS) = 0x7;                       /* out of reset: the function, its DMA */
  mynos_sleep(1000);
  if (R(IC_COMP_TYPE) != 0x44570140) { say("not a DesignWare I2C (%08x)", R(IC_COMP_TYPE)); return -1; }
  tx_depth = ((R(IC_COMP_PARAM_1) >> 16) & 0xFF) + 1;
  rx_depth = ((R(IC_COMP_PARAM_1) >> 8) & 0xFF) + 1;
  R(IC_ENABLE) = 0;
  for (i = 0; i < 100 && (R(IC_ENABLE_STAT) & 1); i++) mynos_sleep(1000);
  R(IC_CON) = 0x65;                           /* master, fast (400 kHz), restart, no slave */
  R(IC_FS_SCL_HCNT) = 117;                    /* 133 MHz: 0.6 + 0.3 us high, */
  R(IC_FS_SCL_LCNT) = 212;                    /* 1.3 + 0.3 us low (Linux's) */
  R(IC_SDA_HOLD) = 40;                        /* 300 ns */
  R(IC_TAR) = (unsigned int)address;
  R(IC_INTR_MASK) = 0;                        /* (polled) */
  R(IC_RX_TL) = 0;
  R(IC_TX_TL) = 0;
  (void)R(IC_CLR_INTR);
  R(IC_ENABLE) = 1;
  say("I2C at %x: DesignWare, FIFOs %d/%d, target %02x", bar, tx_depth, rx_depth, address);
  return 0;
}

/* a transfer: wn bytes written, then rn read (a restart between): 0, or
   -1 (no answer: the target's NACK; or a timeout) */
static int xfer(const unsigned char * w, int wn, unsigned char * r, int rn)
{
  int sent = 0, asked = 0, got = 0, spins = 0;
  (void)R(IC_CLR_TX_ABRT);
  while (sent < wn || asked < rn || got < rn) {
    if (R(IC_RAW_INTR) & (1 << 6)) {         /* TX_ABRT */
      unsigned int why = R(IC_ABRT_SOURCE);
      (void)R(IC_CLR_TX_ABRT);
      say("transfer aborted (%08x)", why);
      return -1;
    }
    if (sent < wn && (int)R(IC_TXFLR) < tx_depth) {
      R(IC_DATA_CMD) = w[sent] | (sent == wn - 1 && rn == 0 ? CMD_STOP : 0);
      sent++;
      continue;
    }
    if (sent == wn && asked < rn && (int)R(IC_TXFLR) < tx_depth && asked - got < rx_depth - 1) {
      R(IC_DATA_CMD) = CMD_READ | (asked == 0 && wn ? CMD_RESTART : 0) | (asked == rn - 1 ? CMD_STOP : 0);
      asked++;
      continue;
    }
    if (got < rn && R(IC_RXFLR)) { r[got++] = (unsigned char)R(IC_DATA_CMD); continue; }
    if (++spins > 200000) { say("transfer: timeout"); return -1; }
    if (spins % 1000 == 0) mynos_sleep(100);
  }
  for (spins = 0; spins < 1000 && (R(IC_STATUS) & (1 << 5)); spins++) mynos_sleep(100);   /* the stop */
  return 0;
}

/* ---- HID over I2C ---- */

static unsigned int rd_reg, rd_len, in_reg, in_max, cmd_reg, data_reg;
static unsigned char rdesc[4096], report[512];

static int command(int op, int arg)
{
  unsigned char w[4] = { cmd_reg & 0xFF, cmd_reg >> 8, (unsigned char)arg, (unsigned char)op };
  return xfer(w, 4, NULL, 0);
}

/* the mouse's report: where its buttons, X, Y and wheel are */
static int m_id, m_btn, m_nbtn, m_x, m_xs, m_y, m_ys, m_w, m_ws, m_abs;
static int m_tip, m_tips;                     /* (a digitizer: the finger's tip switch) */
struct lay { int ok, id, btn, nbtn, x, xs, y, ys, w, ws, tip, tips; };
static struct lay mouse, digi;
static void keep(struct lay * l) {
  l->ok = 1; l->id = m_id; l->btn = m_btn; l->nbtn = m_nbtn; l->x = m_x; l->xs = m_xs;
  l->y = m_y; l->ys = m_ys; l->w = m_w; l->ws = m_ws; l->tip = m_tip; l->tips = m_tips;
}
/* a precision touchpad's report (the digitizer's): each finger's tip,
   contact id, X and Y (Microsoft's precision touchpads: up to 5 fingers
   in one report, each in a collection of its own), mynos-gx3x.7 */
#define MAXF 8
static int nf, f_tip[MAXF], f_cid[MAXF], f_cids[MAXF], f_x[MAXF], f_y[MAXF], f_xs, f_ys;
static int f_conf[MAXF];                      /* its Confidence bit (-1: none): 0, a palm (the pad says) */
static int cc_off = -1, cc_size;
static int f_ymax;                             /* Y's largest: the button area its bottom fifth */              /* the report's Contact Count: the fingers in it that count */

static void fingers(const unsigned char * p, int len, int rid)
{
  int page = 0, size = 0, count = 0, id = 0, off = 0, i, umin = 0, umax = -1, nu = 0, conf = -1, lmax = 0;
  int usages[16];
  unsigned int v;
  nf = 0;
  while (len > 0) {
    int b = p[0], sz = (b & 3) == 3 ? 4 : b & 3, type = (b >> 2) & 3, tag = b >> 4;
    if (b == 0xFE) { int n = len > 1 ? p[1] + 3 : len; p += n; len -= n; continue; }
    if (1 + sz > len) break;
    for (v = 0, i = 0; i < sz; i++) v |= (unsigned int)p[1 + i] << (8 * i);
    if (type == 1) {
      if (tag == 0) page = (int)v;
      else if (tag == 7) size = (int)v;
      else if (tag == 9) count = (int)v;
      else if (tag == 8) { id = (int)v; off = 8; }
      else if (tag == 2) lmax = (int)v;         /* (the logical maximum: Y's, the pad's height) */
    } else if (type == 2) {
      if (tag == 0 && nu < 16) usages[nu++] = (int)(sz == 4 ? v & 0xFFFF : v);
      else if (tag == 1) umin = (int)v;
      else if (tag == 2) umax = (int)v;
    } else if (type == 0) {
      if (tag == 8) {                           /* an input */
        for (i = 0; i < count; i++) {
          int u = i < nu ? usages[i] : nu ? usages[nu - 1] : umin + i, at = off + i * size;
          if ((v & 1) || id != rid) continue;
          if (page == 0x0D && u == 0x47) conf = at;  /* (before its tip, or after: below) */
          else if (page == 0x0D && u == 0x54) { cc_off = at; cc_size = size; }
          else if (page == 0x0D && u == 0x42 && nf < MAXF) {
            f_tip[nf] = at; f_cid[nf] = -1; f_x[nf] = f_y[nf] = -1; f_conf[nf] = conf; conf = -1; nf++;
          }
          else if (nf && page == 0x0D && u == 0x51) { f_cid[nf - 1] = at; f_cids[nf - 1] = size; }
          else if (nf && page == 1 && u == 0x30) { f_x[nf - 1] = at; f_xs = size; }
          else if (nf && page == 1 && u == 0x31) { f_y[nf - 1] = at; f_ys = size; if (lmax > 0) f_ymax = lmax; }
        }
        off += count * size;
        if (conf >= 0 && nf && f_conf[nf - 1] < 0) { f_conf[nf - 1] = conf; conf = -1; }
      }
      nu = 0; umin = 0; umax = -1;
    }
    (void)umax;
    p += 1 + sz;
    len -= 1 + sz;
  }
  for (i = 0; i < nf && f_x[i] >= 0 && f_y[i] >= 0; i++) ;
  if (i < nf) nf = i;                           /* (only whole fingers) */
}

/* the Input Mode feature (digitizers, usage 0x52; Microsoft's precision
   touchpads: 0 a mouse, 3 a touchpad): its report id, its byte; -1 none */
static int mode_id = -1, mode_off;

static int bits(const unsigned char * r, int len, int off, int size, int sign)
{
  unsigned int v = 0;
  int i;
  if (size <= 0 || size > 32 || off + size > len * 8) return 0;
  for (i = 0; i < size; i++)
    if (r[(off + i) / 8] & (1 << ((off + i) % 8))) v |= 1u << i;
  if (sign && size < 32 && (v & (1u << (size - 1)))) v |= ~0u << size;
  return (int)v;
}

/* the report descriptor (HID 1.11, 6.2.2): the first report with a
   relative X (a mouse); else the first with an absolute X and a tip
   switch (a touchpad's digitizer: one finger's moves) */
static int layout(const unsigned char * p, int len, int want_abs)
{
  int page = 0, size = 0, count = 0, id = 0, off = 0, i, umin = 0, umax = -1, nu = 0, ok = 0;
  int usages[16];
  unsigned int v;
  m_nbtn = m_ys = m_ws = m_tips = 0;
  while (len > 0) {
    int b = p[0], sz = (b & 3) == 3 ? 4 : b & 3, type = (b >> 2) & 3, tag = b >> 4;
    if (b == 0xFE) { int n = len > 1 ? p[1] + 3 : len; p += n; len -= n; continue; }
    if (1 + sz > len) break;
    for (v = 0, i = 0; i < sz; i++) v |= (unsigned int)p[1 + i] << (8 * i);
    if (type == 1) {
      if (tag == 0) page = (int)v;
      else if (tag == 7) size = (int)v;
      else if (tag == 9) count = (int)v;
      else if (tag == 8) {
        if (ok) break;
        id = (int)v; off = 8;
        m_nbtn = m_ys = m_ws = m_tips = 0;
      }
    } else if (type == 2) {
      if (tag == 0 && nu < 16) usages[nu++] = (int)(sz == 4 ? v & 0xFFFF : v);
      else if (tag == 1) umin = (int)v;
      else if (tag == 2) umax = (int)v;
    } else if (type == 0) {
      if (tag == 11 && page == 0x0D) {          /* a feature: the Input Mode? */
        for (i = 0; i < count; i++) {
          int u = i < nu ? usages[i] : nu ? usages[nu - 1] : umin + i;
          if (u == 0x52 && mode_id < 0) { mode_id = id; mode_off = off + i * size; }
        }
      }
      if (tag == 11) off += 0;                  /* (features: their own reports) */
      if (tag == 8) {                         /* an input */
        int rel = (v & 4) != 0;
        for (i = 0; i < count; i++) {
          int u = i < nu ? usages[i] : nu ? usages[nu - 1] : umin + i, at = off + i * size;
          if (v & 1) continue;
          if (page == 9 && u >= 1 && (umax < 0 || u <= umax)) {
            if (m_nbtn == 0) m_btn = at;
            if (m_nbtn < 3) m_nbtn++;
          } else if (page == 1 && u == 0x30 && rel != want_abs && !ok) { m_x = at; m_xs = size; ok = 1; m_id = id; }
          else if (page == 1 && u == 0x31 && ok && !m_ys) { m_y = at; m_ys = size; }
          else if (page == 1 && u == 0x38) { m_w = at; m_ws = size; }
          else if (page == 0x0D && u == 0x42 && !m_tips) { m_tip = at; m_tips = size; }
        }
        off += count * size;
      }
      nu = 0; umin = 0; umax = -1;
    }
    p += 1 + sz;
    len -= 1 + sz;
  }
  m_abs = want_abs;
  return ok && m_ys && (!want_abs || m_tips) ? 0 : -1;
}

static int pointer_port = -1;

static void send_pointer(int dx, int dy, int b, int wh)
{
  wire_writer w;
  int ch;
  mynos_msg_t * reply;
  if (pointer_port < 0) pointer_port = mynos_registryLookUp("pointer");
  if (pointer_port < 0) return;                 /* no display server (yet) */
  wire_writer_init(&w);
  wire_put_cstring(&w, "pointer/1");
  wire_put_int(&w, 0);
  wire_put_int(&w, dx);
  wire_put_int(&w, dy);
  wire_put_int(&w, b);
  wire_put_int(&w, wh);
  ch = w.error ? -1 : mynos_connectToPort(pointer_port);
  if (ch < 0) pointer_port = -1;
  else {
    if (mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &reply, 0, 1000) >= 0)
      mynos_freeMsg(&reply);
    mynos_freeChannel(ch);
  }
  wire_writer_free(&w);
}

static int last_x = -1, last_y = -1, shown;
static int t_n, t_cid[MAXF], t_x[MAXF], t_y[MAXF];    /* the fingers down, last report */
static int t_zone[MAXF];                               /* (begun in the button area, still there) */
static int acc_x, acc_y, last_b;                       /* (what a move left: 256ths of a pixel) */
static int scroll_acc, scrolling;                      /* (the two fingers' move, not a notch yet) */
static unsigned int st_moves, st_notches, st_palms, st_jumps, st_taps;   /* (said every 10 s, for the trace) */
static int tap_n, tap_max, tap_moved;
static long long tap_start;
enum { DRAG_NONE, DRAG_WAIT, DRAG_ON };
static int drag_state;
static long long drag_until;
static void send_pointer(int dx, int dy, int b, int wh);
/* a tap's button let go when no finger came back in time */
static void tap_timer(long long t)
{
  if (drag_state == DRAG_WAIT && t >= drag_until) { send_pointer(0, 0, 0, 0); drag_state = DRAG_NONE; last_b = 0; }
}
static long long now_ms(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000LL + ts.tv_nsec / 1000000;
}
/* the pointer's speed: pixels a unit of the pad's, in 256ths, from 0.25
   for a slow finger to 2 for a fast one (by its move in one report, about
   10 ms); a notch of the wheel each 50 units (3 mm on the Y11's pad) */
#define GAIN_MIN   64
#define GAIN_SLOPE 6
#define GAIN_MAX   512
#define SCROLL_STEP 50
#define JUMP       350
static unsigned char prev[64];
static int prev_len;
static unsigned int per_id[256];

static void handle(const unsigned char * r, int len)
{
  int x, y, b, wh = 0;
  if (len >= 1) per_id[r[0]]++;
  if (shown < 400 && (len != prev_len || memcmp(r, prev, len < 64 ? len : 64))) {
    char hex[3 * 32 + 1];                       /* those that differ, for the trace */
    int i;
    for (i = 0; i < len && i < 32; i++) sprintf(hex + 3 * i, "%02x ", r[i]);
    hex[3 * i] = 0;
    say("report (%d bytes): %s", len, hex);
    shown++;
    prev_len = len;
    memcpy(prev, r, len < 64 ? len : 64);
  }
  if (mouse.ok && (!mouse.id || (len >= 1 && r[0] == mouse.id))) {
    m_id = mouse.id; m_btn = mouse.btn; m_nbtn = mouse.nbtn; m_x = mouse.x; m_xs = mouse.xs;
    m_y = mouse.y; m_ys = mouse.ys; m_w = mouse.w; m_ws = mouse.ws; m_abs = 0;
  } else if (digi.ok && (!digi.id || (len >= 1 && r[0] == digi.id))) {
    m_id = digi.id; m_btn = digi.btn; m_nbtn = digi.nbtn; m_x = digi.x; m_xs = digi.xs;
    m_y = digi.y; m_ys = digi.ys; m_tip = digi.tip; m_tips = digi.tips; m_ws = 0; m_abs = 1;
  } else return;                                /* another report */
  b = m_nbtn ? bits(r, len, m_btn, m_nbtn, 0) & ((1 << m_nbtn) - 1) : 0;
  if (!m_abs) {
    x = bits(r, len, m_x, m_xs, 1);
    y = bits(r, len, m_y, m_ys, 1);
    if (m_ws) wh = bits(r, len, m_w, m_ws, 1);
    send_pointer(x, y, b, wh);
    return;
  }
  /* a precision touchpad: its fingers, each known by its contact id, a
     palm (Confidence 0) none of them. One finger, or one moving while
     another holds the click: the pointer moves as the finger that moves
     most, never from one finger's place to another's (that jumped: a drag
     that clicks with one finger and moves another sent the pointer to the
     top, mynos-gx3x.7), faster the faster it goes (the pad's 1,400
     units across were a flat quarter: a whole swipe 350 pixels of 1,920).
     Two fingers and no click: the wheel, the page following the fingers
     (as Windows and macOS do). The moves' remainders kept, so that a slow
     one moves too; a jump of more than a quarter of the pad in one report
     (a finger taken for another) not followed. */
  if (nf > 0) {
    int n = 0, i, j, cid[MAXF], fx[MAXF], fy[MAXF], best = -1, bx = 0, by = 0, matched = 0, sy = 0;
    int mdy[MAXF], mdx[MAXF], palms = 0, zone[MAXF];
    int count = cc_off >= 0 ? bits(r, len, cc_off, cc_size, 0) : nf, seen;
    if (count > nf) count = nf;
    for (i = 0; i < count; i++) {               /* (the slots past the count: stale, the Y11's pad
                                                   keeps an old finger there, its tip set: the
                                                   pointer flew between the two) */
      if (!bits(r, len, f_tip[i], 1, 0)) continue;
      if (f_conf[i] >= 0 && !bits(r, len, f_conf[i], 1, 0)) { palms++; continue; }   /* (a palm) */
      cid[n] = f_cid[i] >= 0 ? bits(r, len, f_cid[i], f_cids[i], 0) : i;
      for (seen = 0; seen < n && cid[seen] != cid[n]; seen++) ;
      if (seen < n) continue;                   /* (a contact once) */
      fx[n] = bits(r, len, f_x[i], f_xs, 0);
      fy[n] = bits(r, len, f_y[i], f_ys, 0);
      n++;
    }
    /* the button area (a clickpad's bottom fifth, where the click is
       pressed): a finger that comes down there moves nothing till it
       leaves it (as libinput: the pointer stays put while the button is
       pressed); one that came from above goes on moving it */
    for (i = 0; i < n; i++) {
      int bottom = f_ymax > 0 && fy[i] >= f_ymax * 4 / 5;
      zone[i] = bottom;
      for (j = 0; j < t_n; j++) if (t_cid[j] == cid[i]) zone[i] = t_zone[j] && bottom;
    }
    for (i = 0; i < n; i++)
      for (j = 0; j < t_n; j++)
        if (t_cid[j] == cid[i] && !zone[i]) {
          int dx = fx[i] - t_x[j], dy = fy[i] - t_y[j], m = (dx < 0 ? -dx : dx) + (dy < 0 ? -dy : dy);
          mdx[matched] = dx; mdy[matched] = dy;
          matched++;
          sy += dy;
          if (m > best) { best = m; bx = dx; by = dy; }
        }
    for (i = 0; i < n; i++) { t_cid[i] = cid[i]; t_x[i] = fx[i]; t_y[i] = fy[i]; t_zone[i] = zone[i]; }
    t_n = n;
    if (palms) st_palms++;
    /* a tap: one finger (or two) down and up within 180 ms, hardly moved
       (40 units, 2.5 mm), no click pressed: the left button (two: the
       right one), pressed and let go */
    /* tap and drag: a tap's button kept down 220 ms; a finger down again
       by then drags (the button held till it is lifted), or, a tap
       again, clicks twice; else the button let go (tap_timer) */
    {
      long long t = now_ms();
      int was_drag = drag_state == DRAG_ON;
      if (drag_state == DRAG_WAIT && n > 0 && tap_n == 0) drag_state = DRAG_ON;
      tap_timer(t);
      if (n > 0 && tap_n == 0 && !b) { tap_start = t; tap_moved = 0; }
      if (n > tap_max) tap_max = n;
      if (b) tap_max = 9;                       /* (a real click: no tap) */
      if (n > 0 && matched) tap_moved += best > 0 ? best : 0;
      if (n == 0 && tap_n > 0) {
        int quick = tap_max <= 2 && t - tap_start <= 180 && tap_moved <= 40;
        if (was_drag || drag_state == DRAG_ON) {
          send_pointer(0, 0, 0, 0);             /* the drag's end */
          if (quick && tap_max == 1) { send_pointer(0, 0, 1, 0); send_pointer(0, 0, 0, 0); st_taps++; }   /* a double click */
          drag_state = DRAG_NONE;
        } else if (quick && tap_max == 1) {
          send_pointer(0, 0, 1, 0);             /* pressed: let go by tap_timer, or held by a drag */
          drag_state = DRAG_WAIT;
          drag_until = t + 220;
          st_taps++;
        } else if (quick) {
          send_pointer(0, 0, 2, 0);
          send_pointer(0, 0, 0, 0);
          st_taps++;
        }
        tap_max = 0;
      }
      tap_n = n;
    }
    if (drag_state != DRAG_NONE) b |= 1;        /* (the tap's button, while it waits or drags) */
    if (n != 2 || b) { scroll_acc = 0; scrolling = 0; }
    if (!n) acc_x = acc_y = 0;
    /* two fingers: the wheel, once both move the same way up or down (as
       libinput: a thumb resting while a finger moves is the pointer's,
       not a scroll that never comes); a scroll begun goes on till a
       finger is lifted */
    if (n == 2 && !b && matched == 2 && !scrolling) {
      int a0 = mdy[0] < 0 ? -mdy[0] : mdy[0], a1 = mdy[1] < 0 ? -mdy[1] : mdy[1];
      int h0 = mdx[0] < 0 ? -mdx[0] : mdx[0], h1 = mdx[1] < 0 ? -mdx[1] : mdx[1];
      if (a0 >= 2 && a1 >= 2 && (mdy[0] > 0) == (mdy[1] > 0) && a0 >= h0 && a1 >= h1) scrolling = 1;
    }
    if (scrolling) {
      if (matched == 2) {
        scroll_acc += sy / 2;
        wh = scroll_acc / SCROLL_STEP;
        scroll_acc -= wh * SCROLL_STEP;
        if (wh) { send_pointer(0, 0, b, wh); st_notches += wh < 0 ? -wh : wh; }
      }
      acc_x = acc_y = 0;
      last_b = b;
      return;
    }
    if (best > JUMP) { bx = by = 0; st_jumps++; }
    {
      int sp = (bx < 0 ? -bx : bx) + (by < 0 ? -by : by);
      int g = GAIN_MIN + sp * GAIN_SLOPE;        /* pixels a unit, in 256ths */
      if (g > GAIN_MAX) g = GAIN_MAX;
      acc_x += bx * g; acc_y += by * g;
    }
    x = acc_x / 256; y = acc_y / 256;
    acc_x -= x * 256; acc_y -= y * 256;
    if (x || y || b != last_b) { send_pointer(x, y, b, 0); st_moves++; }
    last_b = b;
    return;
  }
  /* a digitizer: one finger's moves, from where it was */
  x = bits(r, len, m_x, m_xs, 0);
  y = bits(r, len, m_y, m_ys, 0);
  if (!bits(r, len, m_tip, m_tips, 0)) { last_x = -1; if (b) send_pointer(0, 0, b, 0); return; }
  if (last_x >= 0) send_pointer((x - last_x) / 4, (y - last_y) / 4, b, 0);
  last_x = x; last_y = y;
}

static int hid_init(void)
{
  unsigned char d[30], w[2] = { hidreg & 0xFF, hidreg >> 8 };
  int i;
  if (xfer(w, 2, d, 30) < 0) { say("no HID descriptor at %02x:%04x", address, hidreg); return -1; }
  if ((d[0] | d[1] << 8) != 30) { say("HID descriptor of %d bytes: not HID over I2C", d[0] | d[1] << 8); return -1; }
  rd_len = d[4] | d[5] << 8; rd_reg = d[6] | d[7] << 8;
  in_reg = d[8] | d[9] << 8; in_max = d[10] | d[11] << 8;
  cmd_reg = d[16] | d[17] << 8;
  data_reg = d[18] | d[19] << 8;
  say("HID %04x:%04x, version %04x; report descriptor %u bytes at %04x, input %u at %04x, commands at %04x",
      d[20] | d[21] << 8, d[22] | d[23] << 8, d[24] | d[25] << 8, rd_len, rd_reg, in_max, in_reg, cmd_reg);
  if (in_max > sizeof report || rd_len > sizeof rdesc || in_max < 3) { say("sizes too large"); return -1; }
  if (command(0x08, 0) < 0) say("power on: no answer");          /* SET_POWER ON */
  mynos_sleep(10000);
  if (command(0x01, 0) < 0) say("reset: no answer");              /* RESET */
  for (i = 0; i < 100 && !pin_low(); i++) mynos_sleep(10000);    /* its answer: the pin low */
  xfer(NULL, 0, report, in_max);                                    /* (its empty report) */
  w[0] = rd_reg & 0xFF; w[1] = rd_reg >> 8;
  if (xfer(w, 2, rdesc, rd_len) < 0) { say("no report descriptor"); return -1; }
  for (i = 0; i < (int)rd_len; i += 32) {          /* all of it, for the trace */
    char hex[3 * 32 + 1];
    int k;
    for (k = 0; k < 32 && i + k < (int)rd_len; k++) sprintf(hex + 3 * k, "%02x ", rdesc[i + k]);
    say("rdesc %03x: %s", i, hex);
  }
  if (layout(rdesc, rd_len, 0) == 0) {
    keep(&mouse);
    say("a mouse: report %d, X at %d (%d bits), %d buttons%s", m_id, m_x, m_xs, m_nbtn, m_ws ? ", a wheel" : "");
  }
  if (layout(rdesc, rd_len, 1) == 0) {
    keep(&digi);
    say("a digitizer: report %d, X at %d (%d bits), Y at %d, the tip at %d, %d buttons",
        m_id, m_x, m_xs, m_y, m_tip, m_nbtn);
    fingers(rdesc, rd_len, digi.id);
    say("its fingers: %d, each its tip, contact id, X and Y%s%s; Y up to %d (the button area from %d)", nf,
      nf && f_conf[0] >= 0 ? ", its confidence (palms told)" : "", cc_off >= 0 ? ", the contact count" : "",
      f_ymax, f_ymax * 4 / 5);
  }
  if (!mouse.ok && !digi.ok) { say("neither a mouse nor a digitizer in its report descriptor"); return -1; }
  /* a precision touchpad: asked to be a mouse (SET_REPORT, the feature
     Input Mode = 0), as before Windows asks it otherwise */
  if (mode_id >= 0 && mouse.ok) {
    unsigned char sr[16];
    int n = 0, len = 2 + 1 + 1;                    /* the length, the id, the mode */
    sr[n++] = cmd_reg & 0xFF; sr[n++] = cmd_reg >> 8;
    if (mode_id < 15) sr[n++] = 0x30 | mode_id;    /* feature, its id */
    else { sr[n++] = 0x3F; }
    sr[n++] = 0x03;                                /* SET_REPORT */
    if (mode_id >= 15) sr[n++] = (unsigned char)mode_id;
    sr[n++] = data_reg & 0xFF; sr[n++] = data_reg >> 8;
    sr[n++] = len & 0xFF; sr[n++] = len >> 8;
    sr[n++] = (unsigned char)mode_id;
    sr[n++] = 0;                                   /* mouse */
    say("Input Mode (report %d, bit %d): set to mouse: %s", mode_id, mode_off,
        xfer(sr, n, NULL, 0) == 0 ? "done" : "no answer");
  }
  return 0;
}

int main(void)
{
  struct stat st;
  int i, n;
  /* /home/user comes some seconds after boot (a USB stick) */
  for (i = 0; i < 60 && stat("/etc/i2chid.conf", &st) != 0; i++) {
    if (stat("/home/user/README.TXT", &st) == 0 || stat("/usr/local/bin", &st) == 0) break;
    sleep(1);
  }
  if (read_conf() < 0) return MYNOS_EXIT_NO_DEVICE;         /* not this machine's */
  {                                              /* (this machine's folder: the N510 wrote over the Y11's) */
    char d[200], f[240];
    if (mynos_hwinfoDir(d, sizeof d) == 0) { snprintf(f, sizeof f, "%s/i2chid.txt", d); trace = fopen(f, "w"); }
    (void)st;
  }
  say("touchpad: I2C %02x:%02x.%x, address %02x, HID at %04x, pin %s %d",
      pbus, pdev, pfn, address, hidreg, gpio_field, pad);
  if (gpio_init() < 0 || i2c_init() < 0 || hid_init() < 0) {
    say("given up");
    return 0;                                       /* (init does not start it again) */
  }
  say("ready");
  {
    unsigned int polls = 0, lows = 0, reads = 0, empty = 0, rounds = 0;
    unsigned long long t0 = 0;
    for (;;) {
      polls++;
      if (!pin_low()) { mynos_sleep(5000); goto tick; }
      lows++;
      if (xfer(NULL, 0, report, in_max) < 0) { mynos_sleep(20000); goto tick; }
      reads++;
      n = report[0] | report[1] << 8;
      if (n <= 2 || n > (int)in_max) { empty++; mynos_sleep(2000); goto tick; }   /* (empty) */
      handle(report + 2, n - 2);
    tick:
      tap_timer(now_ms());
      if (rounds < 60 && polls >= 2000) {            /* about 10 s: what came (10 minutes) */
        char ids[128];
        int k, at = 0;
        for (k = 0; k < 256 && at < 100; k++)
          if (per_id[k]) at += snprintf(ids + at, sizeof ids - at, "%d:%u ", k, per_id[k]);
        ids[at] = 0;
        say("in %u polls: pin low %u, reads %u, empty %u; reports by id: %s; pointer moves %u, wheel notches %u, "
            "reports with a palm %u, jumps not followed %u, taps %u", polls, lows, reads, empty, ids, st_moves, st_notches,
            st_palms, st_jumps, st_taps);
        st_moves = st_notches = st_palms = st_jumps = st_taps = 0;
        polls = lows = reads = empty = 0;
        rounds++;
      }
      (void)t0;
    }
  }
}
