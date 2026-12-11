/*
 * igfx (mynos-gx3x.10): Intel's Gen9 display engine, beside the
 * firmware's framebuffer (displayd's "firmware's framebuffer" back end).
 *
 * The commonest, cheapest Intel graphics share it: Skylake, Kaby Lake,
 * Coffee, Whiskey and Comet Lake (HD/UHD 620/630), Apollo Lake (HD
 * 500/505), Gemini Lake (UHD 600/605: the BMAX Y11's, 8086:3185). From
 * Intel's public documentation (the graphics Programmer's Reference
 * Manuals: Volume 2c, the registers; Volume 12, the display). Nothing of
 * the mode is touched: the pipe, its transcoder, the panel's link, its
 * plane stay as the firmware set them.
 *
 * What it adds:
 *  - a hardware cursor: plane "cursor" of the pipe that shows the
 *    picture, 64 x 64 ARGB, its image in the global GTT (its last four
 *    entries), moved by its position register: no copy. Gen9's planes
 *    need their share of the display buffer (the DDB) and a watermark:
 *    the firmware gives the cursor none, so it gets the last blocks of
 *    the primary plane's share (as i915 does), the primary's
 *    watermarks that no longer fit turned off.
 *  - the backlight: the panel's PWM, two layouts (Apollo and Gemini
 *    Lake's: frequency and duty registers apart; the PCH's, Skylake to
 *    Comet Lake: both in one).
 *  - a trace: what the engine was left as, and what was done, to
 *    /var/hwinfo/igfx.txt if that folder exists.
 *
 * Checked on the machine itself (no Intel GPU in QEMU): at its first
 * showing the cursor must be live (the engine's live surface register is
 * its image's) and the picture whole (no underrun latched since the
 * display buffer was shared); then it is the pointer (displayd draws its
 * own no more: a move is a register, not a redraw), else all goes back as
 * the firmware left it and displayd draws the pointer. A file
 * /home/user/noigfx turns all of it off.
 */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <mynos.h>
#include "igfx.h"

#if defined __x86_64__

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */

/* ---- registers (offsets in the MMIO half of BAR0) ---- */

#define PIPE(p, a)          ((a) + (p) * 0x1000)
#define PIPECONF(p)         PIPE(p, 0x70008)
#define PIPESRC(p)          PIPE(p, 0x6001C)       /* (w - 1) << 16 | (h - 1) */
#define PIPE_FRMCOUNT(p)    PIPE(p, 0x70040)
#define CURCNTR(p)          PIPE(p, 0x70080)
#define CURBASE(p)          PIPE(p, 0x70084)       /* writing it arms the cursor's */
#define CURPOS(p)           PIPE(p, 0x70088)
#define CUR_WM(p, l)        PIPE(p, 0x70140 + (l) * 4)
#define CUR_WM_TRANS(p)     PIPE(p, 0x70168)
#define CUR_BUF_CFG(p)      PIPE(p, 0x7017C)
#define PLANE_CTL(p)        PIPE(p, 0x70180)       /* plane 1, the primary */
#define PLANE_STRIDE(p)     PIPE(p, 0x70188)
#define PLANE_POS(p)        PIPE(p, 0x7018C)
#define PLANE_SIZE(p)       PIPE(p, 0x70190)
#define PLANE_SURF(p)       PIPE(p, 0x7019C)       /* writing it arms the plane's */
#define PLANE_OFFSET(p)     PIPE(p, 0x701A4)
#define PLANE_WM(p, l)      PIPE(p, 0x70240 + (l) * 4)
#define PLANE_WM_TRANS(p)   PIPE(p, 0x70268)
#define PLANE_BUF_CFG(p)    PIPE(p, 0x7027C)       /* start | end << 16, blocks, inclusive */
#define WM_ENABLE           0x80000000u
#define WM_BLOCKS(v)        ((v) & 0x7FF)
#define GFX_FLSH_CNTL       0x101008
#define CURSURFLIVE(p)      PIPE(p, 0x700AC)       /* the cursor's surface being shown */
#define DE_PIPE_IMR(p)      (0x44404 + (p) * 0x10)
#define DE_PIPE_IIR(p)      (0x44408 + (p) * 0x10)  /* latched where IMR lets: no interrupt (IER) */
#define UNDERRUN            0x80000000u             /* the pipe's FIFO ran dry: a picture lost */
#define CURSOR_ARGB_64      0x27                    /* 64 x 64, 32 bpp, alpha */

/* the backlight's PWM */
#define BXT_BLC_PWM_CTL(c)  (0xC8250 + (c) * 0x100)
#define BXT_BLC_PWM_FREQ(c) (0xC8254 + (c) * 0x100)
#define BXT_BLC_PWM_DUTY(c) (0xC8258 + (c) * 0x100)
#define BLC_PWM_PCH_CTL1    0xC8250
#define BLC_PWM_PCH_CTL2    0xC8254                 /* frequency << 16 | duty */
#define PWM_ENABLE          0x80000000u

static volatile unsigned int * mmio;          /* BAR0's first 2 MB */
static volatile unsigned long * gtt_end;      /* the GTT's last page: its last 512 entries */
static unsigned int gtt_entries;
static int pipe = -1, lp;                     /* lp: Apollo or Gemini Lake */
static int edp_pipe = -1;                     /* the pipe the eDP transcoder takes, if on */
static unsigned short device;
static FILE * trace;
static char early[8192];                      /* the lines before the file */
static int trace_off;                         /* (no Intel GPU: none at all) */

static unsigned int rd(unsigned int r) { return mmio[r / 4]; }
static void wr(unsigned int r, unsigned int v) { mmio[r / 4] = v; }

static void say(const char * fmt, ...) __attribute__((format(printf, 1, 2)));
static void say(const char * fmt, ...)
{
  va_list a;
  char line[512];
  va_start(a, fmt);
  vsnprintf(line, sizeof line, fmt, a);
  va_end(a);
  /* the log too; and the file in this machine's folder, made at the
     first line /home/user is there for (displayd starts before it: the Y11's
     cursor check, at gui's first showing, was in no file, 12-10), with
     the lines before it kept until then */
  mynos_log("igfx: %s", line);
  if (!trace && !trace_off) {
    char d[200], f[240];
    if (mynos_hwinfoDir(d, sizeof d) == 0) {
      snprintf(f, sizeof f, "%s/igfx.txt", d);
      if ((trace = fopen(f, "w"))) fputs(early, trace);
    }
  }
  if (trace) { fputs(line, trace); fflush(trace); }
  else if (strlen(early) + strlen(line) < sizeof early) strcat(early, line);
}

/* Gen9's: Skylake 19xx, Kaby Lake 59xx, Coffee/Whiskey 3Exx, Comet 9Bxx,
   Amber 87Cx; Apollo Lake 5A84/5A85/1A84/1A85/0A84, Gemini Lake 3184/3185 */
static int gen9(unsigned short id, int * is_lp)
{
  unsigned short f = id & 0xFF00, g = id & 0xFFF0;
  *is_lp = g == 0x3180 || id == 0x5A84 || id == 0x5A85 || id == 0x1A84 || id == 0x1A85 || id == 0x0A84;
  if (*is_lp) return 1;
  return f == 0x1900 || f == 0x5900 || f == 0x3E00 || f == 0x9B00 || g == 0x87C0;
}

/* a frame shown (the pipe's frame counter moves; 100 ms at most) */
static void next_frame(void)
{
  unsigned int f = rd(PIPE_FRMCOUNT(pipe));
  int i;
  for (i = 0; i < 100 && rd(PIPE_FRMCOUNT(pipe)) == f; i++) mynos_sleep(1000);
}

/* ---- the cursor ---- */

static unsigned int * cur_img;                /* 64 x 64 ARGB, 16 KB */
static unsigned int cur_gtt;                  /* its address in the GTT */
static int cur_ok, cur_shown, cur_kind = -1;
static int cur_checked, cur_live;             /* checked at its first showing; live: the pointer */
static unsigned int imr_was;                  /* the pipe's IMR as the firmware left it */
/* the display buffer's shares and watermarks as the firmware left them:
   put back if the cursor does not show, or the picture suffers */
static unsigned int sv_buf, sv_wm[8], sv_wmt, sv_cbuf, sv_cwm[8], sv_cwmt, sv_taken;

static void cursor_undo(void)
{
  int l;
  wr(CURCNTR(pipe), 0);
  wr(CURBASE(pipe), cur_gtt);
  if (!sv_taken) return;
  wr(CUR_BUF_CFG(pipe), sv_cbuf);
  for (l = 0; l < 8; l++) wr(CUR_WM(pipe, l), sv_cwm[l]);
  wr(CUR_WM_TRANS(pipe), sv_cwmt);
  for (l = 0; l < 8; l++) wr(PLANE_WM(pipe, l), sv_wm[l]);
  wr(PLANE_WM_TRANS(pipe), sv_wmt);
  wr(PLANE_BUF_CFG(pipe), sv_buf);
  wr(PLANE_SURF(pipe), rd(PLANE_SURF(pipe)));  /* (armed: at the next frame) */
}

/* the cursor's share of the display buffer, taken from the primary's:
   0, or -1 (none to spare) */
static int cursor_ddb(void)
{
  unsigned int buf = rd(PLANE_BUF_CFG(pipe)), s = buf & 0x7FF, e = (buf >> 16) & 0x7FF;
  unsigned int size = e >= s ? e - s + 1 : 0, wm0 = WM_BLOCKS(rd(PLANE_WM(pipe, 0)));
  unsigned int take, l, cur = rd(CUR_BUF_CFG(pipe));
  if (cur & 0x7FF0000) {                      /* the firmware gave it one */
    say("cursor: its buffer already %u-%u\n", cur & 0x7FF, (cur >> 16) & 0x7FF);
    return 0;
  }
  if (!size || size <= wm0 + 8) { say("cursor: no buffer to spare (primary %u-%u, its watermark %u)\n", s, e, wm0); return -1; }
  sv_buf = buf; sv_wmt = rd(PLANE_WM_TRANS(pipe)); sv_cbuf = cur; sv_cwmt = rd(CUR_WM_TRANS(pipe));
  for (l = 0; l < 8; l++) { sv_wm[l] = rd(PLANE_WM(pipe, l)); sv_cwm[l] = rd(CUR_WM(pipe, l)); }
  sv_taken = 1;
  take = size - wm0 - 1;
  if (take > 32) take = 32;
  /* the primary's watermarks past its new share: off (level 0 fits) */
  for (l = 1; l < 8; l++) {
    unsigned int v = rd(PLANE_WM(pipe, l));
    if ((v & WM_ENABLE) && WM_BLOCKS(v) > size - take) { wr(PLANE_WM(pipe, l), v & ~WM_ENABLE); say("primary: watermark %u off (%u blocks)\n", l, WM_BLOCKS(v)); }
  }
  if ((rd(PLANE_WM_TRANS(pipe)) & WM_ENABLE) && WM_BLOCKS(rd(PLANE_WM_TRANS(pipe))) > size - take)
    wr(PLANE_WM_TRANS(pipe), rd(PLANE_WM_TRANS(pipe)) & ~WM_ENABLE);
  wr(PLANE_BUF_CFG(pipe), s | (e - take) << 16);
  wr(PLANE_SURF(pipe), rd(PLANE_SURF(pipe)));  /* (armed: at the next frame) */
  next_frame();
  wr(CUR_BUF_CFG(pipe), (e - take + 1) | e << 16);
  wr(CUR_WM(pipe, 0), WM_ENABLE | 4u << 14 | (take / 2));
  for (l = 1; l < 8; l++) wr(CUR_WM(pipe, l), 0);
  wr(CUR_WM_TRANS(pipe), 0);
  say("cursor: buffer %u-%u (primary now %u-%u), watermark 0: %u blocks, 4 lines\n",
      e - take + 1, e, s, e - take, take / 2);
  return 0;
}

static int cursor_init(void)
{
  unsigned long phys;
  int i;
  if (!(cur_img = mynos_dmaAlloc(4, &phys))) { say("cursor: no memory\n"); return -1; }
  /* the GTT's last four entries: its image */
  for (i = 0; i < 4; i++) say("gtt[%u] was %016lx\n", gtt_entries - 4 + i, gtt_end[508 + i]);
  for (i = 0; i < 4; i++) gtt_end[508 + i] = (phys + (unsigned long)i * 4096) | 1;
  (void)gtt_end[511];
  wr(GFX_FLSH_CNTL, 1);
  (void)rd(GFX_FLSH_CNTL);
  cur_gtt = (gtt_entries - 4) * 4096u;
  say("cursor: image at %lx, in the GTT at %x\n", phys, cur_gtt);
  /* the pipe's underruns latched from now on (its IMR's bit open, its
     interrupt not: IER untouched), for the check at the first showing */
  imr_was = rd(DE_PIPE_IMR(pipe));
  wr(DE_PIPE_IMR(pipe), imr_was & ~UNDERRUN);
  wr(DE_PIPE_IIR(pipe), UNDERRUN);
  say("cursor: pipe IMR %08x, IIR %08x (underruns latched from now)\n", imr_was, rd(DE_PIPE_IIR(pipe)));
  if (cursor_ddb() < 0) { wr(DE_PIPE_IMR(pipe), imr_was); return -1; }
  cur_ok = 1;
  return 0;
}

void igfx_cursor(int x, int y, int kind, const char * const * rows, int pw, int ph)
{
  unsigned int pos;
  if (!cur_ok) return;
  if (kind != cur_kind) {                     /* its image: red outline, white inside */
    int r, c;
    memset(cur_img, 0, 64 * 64 * 4);
    for (r = 0; r < ph && r < 64; r++)
      for (c = 0; c < pw && c < 64; c++) {
        char k = rows[r][c];
        if (k != ' ') cur_img[r * 64 + c] = k == 'X' ? 0xFF000000 : 0xFFFFFFFF;
      }
    for (r = 0; r < 64 * 64 * 4; r += 64) __builtin_ia32_clflush((char *)cur_img + r);
    __builtin_ia32_mfence();
    cur_kind = kind;
  }
  pos = (x < 0 ? 0x8000u | (unsigned int)(-x) : (unsigned int)x) |
        (y < 0 ? 0x8000u | (unsigned int)(-y) : (unsigned int)y) << 16;
  wr(CURPOS(pipe), pos);
  if (!cur_shown) {
    wr(CURCNTR(pipe), CURSOR_ARGB_64);
    cur_shown = 1;
    say("cursor: shown at %d,%d\n", x, y);
  }
  wr(CURBASE(pipe), cur_gtt);
  /* its first showing: shown (the engine's live surface is the cursor's)
     and the picture whole (no underrun since the display buffer was
     shared): then it is the pointer; else all as the firmware left it */
  if (!cur_checked) {
    unsigned int live, iir;
    cur_checked = 1;
    next_frame();
    next_frame();
    live = rd(CURSURFLIVE(pipe));
    iir = rd(DE_PIPE_IIR(pipe));
    wr(DE_PIPE_IMR(pipe), imr_was);
    if ((live & ~0xFFFu) == cur_gtt && !(iir & UNDERRUN)) {
      cur_live = 1;
      say("cursor: live (its surface %08x shown, no underrun): the pointer from now on\n", live);
      mynos_log("displayd: Intel's hardware cursor is the pointer\n");
    } else {
      say("cursor: not live (surface shown %08x, ours %08x; pipe IIR %08x%s): off, the display buffer as it was\n",
          live, cur_gtt, iir, iir & UNDERRUN ? ", an underrun" : "");
      mynos_log("displayd: Intel's hardware cursor did not show right: displayd's pointer kept\n");
      cursor_undo();
      cur_ok = cur_shown = 0;
    }
  }
}

int igfx_cursor_live(void) { return cur_live && cur_ok; }

void igfx_cursor_hide(void)
{
  if (!cur_ok || !cur_shown) return;
  wr(CURCNTR(pipe), 0);
  wr(CURBASE(pipe), cur_gtt);
  cur_shown = 0;
}

/* ---- the backlight ---- */

static int bl_ctl = -1;                       /* Apollo/Gemini Lake: its controller */
static int bl_pch;                            /* the PCH's layout */

static void backlight_init(void)
{
  int c;
  if (lp) {
    for (c = 0; c < 2; c++)
      if (rd(BXT_BLC_PWM_CTL(c)) & PWM_ENABLE) { bl_ctl = c; break; }
    if (bl_ctl >= 0)
      say("backlight: controller %d, frequency %u, duty %u\n", bl_ctl, rd(BXT_BLC_PWM_FREQ(bl_ctl)), rd(BXT_BLC_PWM_DUTY(bl_ctl)));
  } else if (rd(BLC_PWM_PCH_CTL1) & PWM_ENABLE) {
    bl_pch = 1;
    say("backlight: PCH's, maximum %u, duty %u\n", rd(BLC_PWM_PCH_CTL2) >> 16, rd(BLC_PWM_PCH_CTL2) & 0xFFFF);
  }
  if (bl_ctl < 0 && !bl_pch) say("backlight: no PWM on\n");
}

int igfx_backlight(int step)
{
  unsigned int max, duty;
  int pc;
  if (bl_ctl >= 0) { max = rd(BXT_BLC_PWM_FREQ(bl_ctl)); duty = rd(BXT_BLC_PWM_DUTY(bl_ctl)); }
  else if (bl_pch) { max = rd(BLC_PWM_PCH_CTL2) >> 16; duty = rd(BLC_PWM_PCH_CTL2) & 0xFFFF; }
  else return -1;
  if (!max) return -1;
  pc = (int)(((unsigned long)duty * 100 + max / 2) / max) + step * 10;
  if (pc < 5) pc = 5;                         /* (never dark: the screen stays readable) */
  if (pc > 100) pc = 100;
  duty = (unsigned int)((unsigned long)max * (unsigned int)pc / 100);
  if (bl_ctl >= 0) wr(BXT_BLC_PWM_DUTY(bl_ctl), duty);
  else wr(BLC_PWM_PCH_CTL2, (rd(BLC_PWM_PCH_CTL2) & 0xFFFF0000u) | duty);
  say("backlight: %d%% (duty %u of %u)\n", pc, duty, max);
  return pc;
}

/* ---- found ---- */

int igfx_init(int w, int h)
{
  unsigned int id = pci_read32(0, 2, 0, 0), class = pci_read32(0, 2, 0, 8) >> 16;
  unsigned int ggc, gms, l;
  unsigned long bar0;
  struct stat st;
  int p;
  trace_off = 1;                                /* (until it is an Intel Gen9) */
  if ((id & 0xFFFF) != 0x8086 || class != 0x0300) return -1;
  if (stat("/home/user/noigfx", &st) == 0) {              /* (the way back, if it shows wrong) */
    mynos_log("displayd: Intel graphics: off (/home/user/noigfx)\n");
    return -1;
  }
  device = id >> 16;
  if (!gen9(device, &lp)) {
    mynos_log("displayd: Intel graphics %04x: not Gen9's display engine, the firmware's framebuffer only\n", device);
    return -1;
  }
  trace_off = 0;
  bar0 = (pci_read32(0, 2, 0, 0x10) & ~0xFul) | (unsigned long)pci_read32(0, 2, 0, 0x14) << 32;
  ggc = pci_read32(0, 2, 0, 0x50) & 0xFFFF;
  l = (ggc >> 6) & 3;                                 /* the GTT: 0, 2, 4, 8 MB */
  gtt_entries = l ? (1u << l) * (1u << 20) / 8 : 0;
  gms = ggc >> 8;
  say("igfx: 8086:%04x (%s), BAR0 %lx, aperture %08x, GGC %04x: GTT %u entries, stolen %u MB\n",
      device, lp ? "Apollo/Gemini Lake" : "Skylake to Comet Lake", bar0, pci_read32(0, 2, 0, 0x18),
      ggc, gtt_entries, gms < 0xF0 ? gms * 32 : (gms - 0xF0 + 1) * 4);
  if (!bar0 || !gtt_entries || !(mmio = mynos_mapPhysical(bar0, 512)) ||
      !(gtt_end = mynos_mapPhysical(bar0 + (8ul << 20) + (unsigned long)gtt_entries * 8 - 4096, 1))) {
    say("igfx: cannot map its registers\n");
    mynos_log("displayd: Intel graphics %04x: cannot map its registers\n", device);
    if (trace) fclose(trace);
    trace = NULL;
    return -1;
  }
  /* the laptop's panel (eDP) has a transcoder of its own: on, it is fed by
     the pipe its DDI function says (bits 14:12: 0 or 4 A, 5 B, 6 C), whose
     own PIPECONF (transcoder A's, B's, C's) is then off: the Y11's "no
     pipe shows 1920x1080" (12-10) */
  {
    unsigned int sel = (rd(0x6F400) >> 12) & 7;
    edp_pipe = !(rd(0x7F008) & 0x80000000u) ? -1 : sel == 5 ? 1 : sel == 6 ? 2 : 0;
  }
  /* what the firmware left */
  for (p = 0; p < 3; p++) {
    unsigned int src = rd(PIPESRC(p)), ctl = rd(PLANE_CTL(p));
    say("pipe %c: PIPECONF %08x, %ux%u; plane 1: CTL %08x STRIDE %08x POS %08x SIZE %08x SURF %08x OFFSET %08x BUF %08x WM %08x %08x %08x; "
        "cursor: CNTR %08x BASE %08x POS %08x BUF %08x WM0 %08x\n",
        'A' + p, rd(PIPECONF(p)), (src >> 16) + 1, (src & 0xFFFF) + 1,
        ctl, rd(PLANE_STRIDE(p)), rd(PLANE_POS(p)), rd(PLANE_SIZE(p)), rd(PLANE_SURF(p)), rd(PLANE_OFFSET(p)),
        rd(PLANE_BUF_CFG(p)), rd(PLANE_WM(p, 0)), rd(PLANE_WM(p, 1)), rd(PLANE_WM_TRANS(p)),
        rd(CURCNTR(p)), rd(CURBASE(p)), rd(CURPOS(p)), rd(CUR_BUF_CFG(p)), rd(CUR_WM(p, 0)));
    if (pipe < 0 && ((rd(PIPECONF(p)) & 0x80000000u) || p == edp_pipe) && (ctl & 0x80000000u) &&
        (int)(src >> 16) + 1 == w && (int)(src & 0xFFFF) + 1 == h) pipe = p;
  }
  say("eDP transcoder: PIPECONF %08x, DDI %08x (pipe %d); power wells %08x, DC states %08x; panel power %08x/%08x\n",
      rd(0x7F008), rd(0x6F400), edp_pipe, rd(0x45404), rd(0x45504), rd(0xC7200), rd(0xC7204));
  say("PWM: %08x %08x %08x | %08x %08x %08x; CPU's %08x %08x; UTIL_PIN %08x\n",
      rd(0xC8250), rd(0xC8254), rd(0xC8258), rd(0xC8350), rd(0xC8354), rd(0xC8358),
      rd(0x48250), rd(0x48254), rd(0x48400));
  backlight_init();
  if (pipe < 0) {
    say("igfx: no pipe shows %dx%d\n", w, h);
    mynos_log("displayd: Intel graphics %04x: no pipe shows %dx%d: no hardware cursor\n", device, w, h);
    return 0;
  }
  cursor_init();
  mynos_log("displayd: Intel Gen9 graphics %04x, pipe %c: hardware cursor %s, backlight %s\n",
            device, 'A' + pipe, cur_ok ? "ready (checked at its first showing)" : "not",
            bl_ctl >= 0 || bl_pch ? "Ctrl-Alt-Up/Down" : "not");
  return 0;
}

#else   /* no Intel graphics but on a PC */

int igfx_init(int w, int h) { (void)w; (void)h; return -1; }
int igfx_cursor_live(void) { return 0; }
void igfx_cursor(int x, int y, int kind, const char * const * rows, int pw, int ph)
{ (void)x; (void)y; (void)kind; (void)rows; (void)pw; (void)ph; }
void igfx_cursor_hide(void) { }
int igfx_backlight(int step) { (void)step; return -1; }

#endif
