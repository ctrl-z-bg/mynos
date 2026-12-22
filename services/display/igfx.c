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
static unsigned long gtt_base;                /* the GTT's physical address (BAR0 + 8 MB) */
static unsigned int gtt_entries;
static int pipe = -1, lp;                     /* lp: Apollo or Gemini Lake */
/* an Ivy Bridge (Gen7: HD Graphics 2500/4000, 015x/016x): its GTT's
   entries 32 bits, no display buffer to share (the firmware's WM0 gives
   the cursor its FIFO), underruns latched in ERR_INT, the backlight's
   duty in the CPU's PWM register (i915's cpt_* functions) */
static int g7;
#define ERR_INT             0x44040
#define ERR_UNDERRUN(p)     (1u << ((p) * 3))       /* ERR_INT_FIFO_UNDERRUN_A, B, C */
#define BLC_PWM_CPU_CTL     0x48254                 /* Gen7: the duty, its low 16 bits */
#define WM0_PIPE_ILK(p)     ((p) == 2 ? 0x45200 : 0x45100 + (p) * 4)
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
  /* the GTT's last four entries: its image (Gen7's 32 bits: the
     address's 31:12, its 39:32 in 11:4, valid) */
  if (g7) {
    volatile unsigned int * g = (volatile unsigned int *)gtt_end;
    for (i = 0; i < 4; i++) say("gtt[%u] was %08x\n", gtt_entries - 4 + i, g[1020 + i]);
    for (i = 0; i < 4; i++) {
      unsigned long a = phys + (unsigned long)i * 4096;
      g[1020 + i] = (unsigned int)(a & 0xFFFFF000u) | (unsigned int)((a >> 28) & 0xFF0) | 1;
    }
    (void)g[1023];
  } else {
    for (i = 0; i < 4; i++) say("gtt[%u] was %016lx\n", gtt_entries - 4 + i, gtt_end[508 + i]);
    for (i = 0; i < 4; i++) gtt_end[508 + i] = (phys + (unsigned long)i * 4096) | 1;
    (void)gtt_end[511];
  }
  wr(GFX_FLSH_CNTL, 1);
  (void)rd(GFX_FLSH_CNTL);
  cur_gtt = (gtt_entries - 4) * 4096u;
  say("cursor: image at %lx, in the GTT at %x\n", phys, cur_gtt);
  if (g7) {                                   /* (ERR_INT latches by itself) */
    wr(ERR_INT, ERR_UNDERRUN(pipe));
    say("cursor: ERR_INT %08x, its watermark (WM0) %u (underruns latched from now)\n",
        rd(ERR_INT), rd(WM0_PIPE_ILK(pipe)) & 0x3F);
    if (!(rd(WM0_PIPE_ILK(pipe)) & 0x3F)) { say("cursor: no watermark from the firmware\n"); return -1; }
    cur_ok = 1;
    return 0;
  }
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
    if (g7) iir = rd(ERR_INT) & ERR_UNDERRUN(pipe) ? UNDERRUN : 0;
    else {
      iir = rd(DE_PIPE_IIR(pipe));
      wr(DE_PIPE_IMR(pipe), imr_was);
    }
    /* (Gen7: its live register may read 0; then the base it holds) */
    if (g7 && !live) { live = rd(CURBASE(pipe)); say("cursor: no live surface register: its base %08x\n", live); }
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

/* ---- video layers (mynos-ea1p): a video under the desktop, Gemini Lake's ----

   As the Pi's (vlayer.h): the video shown by the display engine, scaled
   there, under the desktop, whose pixels have alpha (displayd writes 0xFF,
   0 in a video's rectangle: a hole). Planes are stacked by number (plane
   1 the lowest), so, while a video shows: plane 1 the video (NV12, a pipe
   scaler to its rectangle), plane 2 the desktop (the firmware's surface as
   it is, its alpha now read: per pixel, straight); the cursor over them.
   Without a video, all as the firmware left it.

   From Linux's i915 (6.12: skl_universal_plane.c, skl_scaler.c,
   skl_watermark.c; Gemini Lake is display version 10): NV12 on planes 1
   and 2, linear, a scaler always (even 1:1); its Y share of the display
   buffer in PLANE_NV12_BUF_CFG, its CbCr's in PLANE_BUF_CFG, the
   watermark the Y plane's; Cb and Cr at PLANE_AUX_DIST from Y (4 KB
   aligned, after it in the GTT), Y on 256 KB; the colour conversion and
   the alpha in PLANE_COLOR_CTL. The pictures' pages put in the GTT below
   the cursor's, saved and given back.

   Gemini Lake on by default (the BMAX Y11). Kaby Lake's class (display
   version 9 with NV12: Kaby, Coffee, Whiskey, Comet, Amber Lake; UHD
   620/630: mynos-ea1p) with "on" in /home/user/igfxvideo, untested yet:
   its colour conversion and alpha in PLANE_CTL (no PLANE_COLOR_CTL), the
   NV12 clock gating workaround (#0827: CLKGATE_DIS_PSL's DUPS1/DUPS2),
   SAGV off through the pcode while a video shows (level 0 watermarks
   only). Skylake and Apollo Lake have no NV12 (i915's
   skl_plane_has_planar). Refused (nothing done) with frame buffer compression or
   panel self refresh on, a tiled screen, plane 2 in use, or no scaler
   free. Checked as the cursor is: two frames after the switch, plane 1's
   live surface the picture's, plane 2's the screen's, no underrun nor
   fault latched; else all undone, and displayd draws the video itself. */

#define PLANE_KEYVAL(p)       PIPE(p, 0x70194)
#define PLANE_KEYMSK(p)       PIPE(p, 0x70198)
#define PLANE_KEYMAX(p)       PIPE(p, 0x701A0)
#define PLANE_SURFLIVE(p)     PIPE(p, 0x701AC)
#define PLANE_AUX_DIST(p)     PIPE(p, 0x701C0)
#define PLANE_AUX_OFFSET(p)   PIPE(p, 0x701C4)
#define PLANE_COLOR_CTL(p)    PIPE(p, 0x701CC)
#define PLANE_NV12_BUF_CFG(p) PIPE(p, 0x70278)
#define P2(r)                 ((r) + 0x100)        /* plane 2's register */
#define BOTTOM_COLOR(p)       PIPE(p, 0x70034)
#define PS(p, id, o)          (0x68100 + (o) + (p) * 0x800 + (id) * 0x100)
#define PS_CTRL               0x80
#define PS_WIN_POS            0x70
#define PS_WIN_SZ             0x74
#define PS_VPHASE             0x88
#define PS_HPHASE             0x94
#define FBC_CTL               0x43208
#define EDP_PSR_CTL           0x6F800
#define FAULT_P1              (1u << 7)
#define FAULT_P2              (1u << 8)
#define VID_SLOTS             8                    /* pictures mapped in the GTT */
#define VID_SLOT_PAGES        1024                 /* 4 MB each: a 1920 x 1088 NV12 */

#include "vlayer.h"

static int vid_ok, vid_on, vid_scaler = -1, vid_glk;
static int vid_v9;                                 /* (Kaby Lake's class: display version 9) */
/* (PROBE, the Y11's underrun: /home/user/igfxvideo's first word: "desktop",
   only the desktop moved to plane 2, plane 1 off; "rgb", plane 1 the
   desktop's own picture through the scaler at the video's rectangle;
   "nv12", the video's switch; "all", the three in turn at one video; each
   checked, told and undone, then no layers. "off": no layers. Else, empty
   or no file: the video) */
static int vid_diag;
static int vid_w, vid_h;                           /* the screen */
static volatile unsigned long * vid_gtt;           /* the GTT's pages of the slots */
static unsigned int vid_gtt_first;                 /* their first entry */
static unsigned long vid_gtt_saved[VID_SLOTS * VID_SLOT_PAGES];
static struct { unsigned long key; unsigned int gtt; unsigned long uv; unsigned int use; } slot[VID_SLOTS];
static unsigned int vid_use;
static struct { int on; struct vl_picture p; int sx, sy, sw, sh, dx, dy, dw, dh; } vl;
static unsigned int vid_cur_surf;
/* plane 1's and 2's registers, the scaler's, the bottom colour, as found */
static struct {
  unsigned int ctl, color, stride, pos, size, offset, surf, aux, auxo, kv, km, kx, wm[8], wmt, buf, nv12;
} sv1, sv2;
static unsigned int sv_bottom, sv_imr;

static void vid_read_plane(unsigned int d, typeof(sv1) * s)
{
  int l;
  s->ctl = rd(PLANE_CTL(pipe) + d); s->color = vid_v9 ? 0 : rd(PLANE_COLOR_CTL(pipe) + d);
  s->stride = rd(PLANE_STRIDE(pipe) + d); s->pos = rd(PLANE_POS(pipe) + d); s->size = rd(PLANE_SIZE(pipe) + d);
  s->offset = rd(PLANE_OFFSET(pipe) + d); s->surf = rd(PLANE_SURF(pipe) + d);
  s->aux = rd(PLANE_AUX_DIST(pipe) + d); s->auxo = rd(PLANE_AUX_OFFSET(pipe) + d);
  s->kv = rd(PLANE_KEYVAL(pipe) + d); s->km = rd(PLANE_KEYMSK(pipe) + d); s->kx = rd(PLANE_KEYMAX(pipe) + d);
  for (l = 0; l < 8; l++) s->wm[l] = rd(PLANE_WM(pipe, l) + d);
  s->wmt = rd(PLANE_WM_TRANS(pipe) + d); s->buf = rd(PLANE_BUF_CFG(pipe) + d); s->nv12 = rd(PLANE_NV12_BUF_CFG(pipe) + d);
}

/* a plane's registers as saved, its surface last (armed at the next frame) */
static void vid_write_plane(unsigned int d, const typeof(sv1) * s)
{
  int l;
  for (l = 0; l < 8; l++) wr(PLANE_WM(pipe, l) + d, s->wm[l]);
  wr(PLANE_WM_TRANS(pipe) + d, s->wmt);
  wr(PLANE_BUF_CFG(pipe) + d, s->buf); wr(PLANE_NV12_BUF_CFG(pipe) + d, s->nv12);
  wr(PLANE_STRIDE(pipe) + d, s->stride); wr(PLANE_POS(pipe) + d, s->pos); wr(PLANE_SIZE(pipe) + d, s->size);
  wr(PLANE_KEYVAL(pipe) + d, s->kv); wr(PLANE_KEYMSK(pipe) + d, s->km); wr(PLANE_KEYMAX(pipe) + d, s->kx);
  wr(PLANE_OFFSET(pipe) + d, s->offset); wr(PLANE_AUX_DIST(pipe) + d, s->aux); wr(PLANE_AUX_OFFSET(pipe) + d, s->auxo);
  if (!vid_v9) wr(PLANE_COLOR_CTL(pipe) + d, s->color);
  wr(PLANE_CTL(pipe) + d, s->ctl);
  wr(PLANE_SURF(pipe) + d, s->surf);
}

/* ---- display version 9 (Kaby Lake's class) ---- */

/* the pcode's mailbox (i915's snb_pcode_rw): 0, or -1 (busy, no answer) */
#define PCODE_MAILBOX  0x138124
#define PCODE_DATA     0x138128
#define PCODE_DATA1    0x13812C
#define PCODE_READY    0x80000000u
#define PCODE_SAGV     0x21                         /* GEN9_PCODE_SAGV_CONTROL */
static int pcode_write(unsigned int mbox, unsigned int val, unsigned int * out)
{
  int t;
  if (rd(PCODE_MAILBOX) & PCODE_READY) return -1;
  wr(PCODE_DATA, val); wr(PCODE_DATA1, 0);
  wr(PCODE_MAILBOX, PCODE_READY | mbox);
  for (t = 0; t < 50 && (rd(PCODE_MAILBOX) & PCODE_READY); t++) mynos_sleep(100);
  if (rd(PCODE_MAILBOX) & PCODE_READY) return -1;
  if (out) *out = rd(PCODE_DATA);
  return 0;
}

/* SAGV off (GEN9_SAGV_DISABLE, until it says GEN9_SAGV_IS_DISABLED; i915's
   skl_pcode_request, 1 ms) or on again (GEN9_SAGV_ENABLE). Off while a
   video shows: its plane's watermarks are level 0 only, the memory's
   frequency change would starve it. 0, or -1 */
static int vid_sagv_off;
static int sagv(int off)
{
  unsigned int v = 0;
  int t;
  if (!off) {
    if (!vid_sagv_off) return 0;
    vid_sagv_off = 0;
    return pcode_write(PCODE_SAGV, 3, NULL);
  }
  for (t = 0; t < 10; t++) {
    if (pcode_write(PCODE_SAGV, 0, &v) == 0 && (v & 1)) { vid_sagv_off = 1; return 0; }
    mynos_sleep(100);
  }
  say("video: SAGV not turned off (the pcode answered %08x)\n", v);
  return -1;
}

/* the NV12 clock gating workaround (#0827: Gen9, while NV12 planes show) */
#define CLKGATE_DIS_PSL(p)  (0x46520 + (p) * 4)
#define DUPS_GATING_DIS     (1u << 15 | 1u << 19)
static unsigned int sv_clkgate;
static void wa0827(int on)
{
  if (on) { sv_clkgate = rd(CLKGATE_DIS_PSL(pipe)); wr(CLKGATE_DIS_PSL(pipe), sv_clkgate | DUPS_GATING_DIS); }
  else wr(CLKGATE_DIS_PSL(pipe), sv_clkgate);
}

/* a scaler's phase (skl_scaler_calc_phase) */
static unsigned int vid_phase(int sub, unsigned int scale, int cosited)
{
  int phase = -0x8000, trip;
  if (cosited) phase += (sub - 1) * 0x8000 / sub;
  phase += (int)(scale / (2u * (unsigned)sub));
  trip = phase >= 0;
  if (phase < 0) phase += 0x10000;
  return (((unsigned)phase >> 2) & 0xFFFE) | (unsigned)trip;
}

/* the picture's pages in the GTT (a slot of 4 MB, 256 KB aligned), Y then
   Cb Cr: its GTT address, or 0 */
static unsigned int vid_map(const struct vl_picture * p)
{
  unsigned long bytes = p->plane[1] - p->plane[0] + (unsigned long)p->pitch[1] * (unsigned long)(p->height / 2);
  unsigned int pages = (unsigned int)((bytes + 4095) / 4096), i, k, best = 0;
  for (k = 0; k < VID_SLOTS; k++)
    if (slot[k].key == p->plane[0] && slot[k].uv == p->plane[1]) { slot[k].use = ++vid_use; return slot[k].gtt; }
  if (pages > VID_SLOT_PAGES || (p->plane[0] & 4095) || (p->plane[1] & 4095)) return 0;
  for (k = 1; k < VID_SLOTS; k++)                  /* the least used, not the one shown */
    if (slot[k].gtt != vid_cur_surf && (slot[best].gtt == vid_cur_surf || slot[k].use < slot[best].use)) best = k;
  for (i = 0; i < pages; i++)
    vid_gtt[best * VID_SLOT_PAGES + i] = (p->plane[0] + (unsigned long)i * 4096) | 1;
  (void)vid_gtt[best * VID_SLOT_PAGES + pages - 1];
  wr(GFX_FLSH_CNTL, 1);
  (void)rd(GFX_FLSH_CNTL);
  slot[best].key = p->plane[0]; slot[best].uv = p->plane[1]; slot[best].use = ++vid_use;
  return slot[best].gtt;
}

/* plane 1 and the scaler as the layer says (its picture in the GTT at y):
   written as one frame's, the surface last */
static void vid_program(unsigned int y)
{
  const struct vl_picture * p = &vl.p;
  unsigned int hs = (unsigned int)(((unsigned long)vl.sw << 16) / (unsigned)vl.dw);
  unsigned int vs = (unsigned int)(((unsigned long)vl.sh << 16) / (unsigned)vl.dh);
  unsigned int csc = (p->colours % 3) == 0 ? 1u << 17 : 2u << 17;   /* BT.601, else 709 */
  wr(PS(pipe, vid_scaler, PS_CTRL), 0x80000000u | 0x20000000u /* planar */ | 1u << 25 /* plane 1: its id 0, + 1 */);
  wr(PS(pipe, vid_scaler, PS_VPHASE), vid_phase(1, vs, 0) << 16 | vid_phase(2, vs, 0));
  wr(PS(pipe, vid_scaler, PS_HPHASE), vid_phase(1, hs, 0) << 16 | vid_phase(2, hs, 1));
  wr(PS(pipe, vid_scaler, PS_WIN_POS), (unsigned)vl.dx << 16 | (unsigned)vl.dy);
  wr(PS(pipe, vid_scaler, PS_WIN_SZ), (unsigned)vl.dw << 16 | (unsigned)vl.dh);
  wr(PLANE_STRIDE(pipe), (unsigned)p->pitch[0] / 64);
  wr(PLANE_POS(pipe), 0);
  wr(PLANE_SIZE(pipe), (unsigned)(vl.sh - 1) << 16 | (unsigned)(vl.sw - 1));
  wr(PLANE_KEYVAL(pipe), 0); wr(PLANE_KEYMSK(pipe), 0); wr(PLANE_KEYMAX(pipe), 0xFF000000u);
  wr(PLANE_OFFSET(pipe), (unsigned)vl.sy << 16 | (unsigned)vl.sx);
  wr(PLANE_AUX_DIST(pipe), (unsigned)(p->plane[1] - p->plane[0]) | (unsigned)p->pitch[1] / 64);
  wr(PLANE_AUX_OFFSET(pipe), (unsigned)(vl.sy / 2) << 16 | (unsigned)(vl.sx / 2));
  if (vid_v9)                                      /* (version 9: all of it in PLANE_CTL) */
    wr(PLANE_CTL(pipe), 0x80000000u | 1u << 24 /* on, NV12, linear */ | (sv1.ctl & (1u << 30 | 1u << 23)) |
                        1u << 13 /* its gamma off */ | ((p->colours % 3) == 0 ? 0 : 1u << 18) /* BT.709 */ |
                        (p->colours >= 3 ? 1u << 14 : 0) /* full range: no range correction */);
  else {
    wr(PLANE_COLOR_CTL(pipe), (sv1.color & (1u << 30 | 1u << 23)) | 1u << 13 /* its gamma off */ | csc |
                              (p->colours >= 3 ? 1u << 28 : 0) /* full range */);
    wr(PLANE_CTL(pipe), 0x80000000u | 1u << 24);  /* on, NV12, linear */
  }
  wr(PLANE_SURF(pipe), y);
  vid_cur_surf = y;
}

/* the display buffer split (plane 1's share as found: [s, e]): the video
   the first quarter (Cb Cr a third of it, then Y), the desktop the rest;
   level 0 watermarks only (the others off: as the cursor's already) */
static void vid_ddb(void)
{
  unsigned int s = sv1.buf & 0x3FF, e = (sv1.buf >> 16) & 0x3FF, total = e - s + 1;
  /* (a third for the video, Cb Cr and Y halves of it: the watermark below
     both shares; with Cb Cr's 39 blocks and a watermark of 40 the Y11
     underran, the hardware likely checking it against PLANE_BUF_CFG's) */
  unsigned int k = total / 3, u = k / 2, l, y0 = s + u, d0 = s + k;
  for (l = 0; l < 8; l++) {                        /* the desktop's levels that fit its share */
    unsigned int v = sv1.wm[l];
    wr(P2(PLANE_WM(pipe, l)), (v & WM_ENABLE) && WM_BLOCKS(v) < e - d0 ? v : 0);
  }
  wr(P2(PLANE_WM_TRANS(pipe)), 0);
  wr(P2(PLANE_BUF_CFG(pipe)), d0 | e << 16);
  wr(P2(PLANE_NV12_BUF_CFG(pipe)), 0);
  wr(PLANE_WM(pipe, 0), WM_ENABLE | 4u << 14 | (u < k - u ? u : k - u) / 2);   /* below both shares */
  for (l = 1; l < 8; l++) wr(PLANE_WM(pipe, l), 0);
  wr(PLANE_WM_TRANS(pipe), 0);
  wr(PLANE_BUF_CFG(pipe), s | (y0 - 1) << 16);    /* Cb Cr */
  wr(PLANE_NV12_BUF_CFG(pipe), y0 | (d0 - 1) << 16);   /* Y */
  say("video: display buffer: Cb Cr %u-%u, Y %u-%u, desktop %u-%u\n", s, y0 - 1, y0, d0 - 1, d0, e);
  say("video: %dx%d at %d,%d from %dx%d (scale %d.%02d x %d.%02d)\n", vl.dw, vl.dh, vl.dx, vl.dy, vl.sw, vl.sh,
      vl.sw / vl.dw, vl.sw * 100 / vl.dw % 100, vl.sh / vl.dh, vl.sh * 100 / vl.dh % 100);
}

/* back as the firmware left it: plane 1 the desktop, plane 2 and the
   scaler off; then the GTT's entries */
static void vid_off(const char * why)
{
  int l, k;
  if (!vid_on) return;
  next_frame();
  wr(PS(pipe, vid_scaler, PS_CTRL), 0);
  wr(PS(pipe, vid_scaler, PS_WIN_POS), 0);
  wr(PS(pipe, vid_scaler, PS_WIN_SZ), 0);
  for (l = 0; l < 8; l++) wr(P2(PLANE_WM(pipe, l)), 0);
  wr(P2(PLANE_WM_TRANS(pipe)), 0);
  wr(P2(PLANE_BUF_CFG(pipe)), 0); wr(P2(PLANE_NV12_BUF_CFG(pipe)), 0);
  wr(P2(PLANE_CTL(pipe)), sv2.ctl); wr(P2(PLANE_SURF(pipe)), sv2.surf);
  vid_write_plane(0, &sv1);
  wr(BOTTOM_COLOR(pipe), sv_bottom);
  next_frame();
  next_frame();
  if (vid_v9) { wa0827(0); sagv(0); }              /* (the NV12 plane gone: as before) */
  for (k = 0; k < VID_SLOTS * VID_SLOT_PAGES; k++) vid_gtt[k] = vid_gtt_saved[k];
  (void)vid_gtt[0];
  wr(GFX_FLSH_CNTL, 1);
  (void)rd(GFX_FLSH_CNTL);
  memset(slot, 0, sizeof slot);
  for (k = 0; k < VID_SLOTS; k++) slot[k].gtt = (vid_gtt_first + (unsigned)k * VID_SLOT_PAGES) * 4096u;
  vid_on = 0;
  igfx_flip_hold(0);                               /* (the screen's two buffers again) */
  vid_cur_surf = 0;
  say("video: off (%s): the planes as the firmware left them\n", why);
}

/* the switch: the desktop to plane 2 (alpha per pixel), the video on plane
   1; checked two frames later. 0, or -1 (undone) */
static void igfx_flip_hold_v(void);
static int vid_try(int mode, unsigned int y)
{
  unsigned int live1, live2, iir;
  igfx_flip_hold_v();                              /* (plane 1 the video's: the firmware's buffer the screen) */
  vid_read_plane(0, &sv1);
  vid_read_plane(0x100, &sv2);
  sv_bottom = rd(BOTTOM_COLOR(pipe));
  sv_imr = rd(DE_PIPE_IMR(pipe));
  wr(DE_PIPE_IMR(pipe), sv_imr & ~(UNDERRUN | FAULT_P1 | FAULT_P2));
  wr(DE_PIPE_IIR(pipe), UNDERRUN | FAULT_P1 | FAULT_P2);
  if (vid_v9 && sagv(1) < 0) {                     /* (version 9: SAGV off, NV12's clock gating) */
    wr(DE_PIPE_IMR(pipe), sv_imr);
    mynos_log("displayd: Intel's SAGV not turned off: no video layers\n");
    vid_ok = 0;
    vl_use(NULL);
    return -1;
  }
  if (vid_v9) wa0827(1);
  next_frame();                                    /* (early in a frame: all in this one) */
  vid_ddb();
  /* plane 2: the desktop, as plane 1 showed it, its alpha straight */
  wr(P2(PLANE_STRIDE(pipe)), sv1.stride); wr(P2(PLANE_POS(pipe)), sv1.pos); wr(P2(PLANE_SIZE(pipe)), sv1.size);
  wr(P2(PLANE_KEYVAL(pipe)), 0); wr(P2(PLANE_KEYMSK(pipe)), 0); wr(P2(PLANE_KEYMAX(pipe)), 0xFF000000u);
  wr(P2(PLANE_OFFSET(pipe)), sv1.offset); wr(P2(PLANE_AUX_DIST(pipe)), 0); wr(P2(PLANE_AUX_OFFSET(pipe)), 0);
  if (vid_v9) wr(P2(PLANE_CTL(pipe)), (sv1.ctl & ~0x30u) | 3u << 4);   /* (version 9: its alpha in PLANE_CTL) */
  else {
    wr(P2(PLANE_COLOR_CTL(pipe)), (sv1.color & ~0x30u) | 3u << 4);
    wr(P2(PLANE_CTL(pipe)), sv1.ctl);
  }
  wr(P2(PLANE_SURF(pipe)), sv1.surf);
  wr(BOTTOM_COLOR(pipe), sv_bottom & 0xC0000000u);  /* black under them */
  if (mode == 1) {                                 /* (PROBE: plane 1 off) */
    int l;
    for (l = 0; l < 8; l++) wr(PLANE_WM(pipe, l), 0);
    wr(PLANE_WM_TRANS(pipe), 0);
    wr(PLANE_BUF_CFG(pipe), 0); wr(PLANE_NV12_BUF_CFG(pipe), 0);
    wr(PLANE_CTL(pipe), 0); wr(PLANE_SURF(pipe), 0);
    y = 0;
  } else if (mode == 2) {                          /* (PROBE: plane 1 RGB, the desktop's, scaled 1:1) */
    unsigned int hs = 1u << 16, vs = 1u << 16;
    wr(PS(pipe, vid_scaler, PS_CTRL), 0x80000000u | 1u << 25);
    wr(PS(pipe, vid_scaler, PS_VPHASE), vid_phase(1, vs, 0) << 16);
    wr(PS(pipe, vid_scaler, PS_HPHASE), vid_phase(1, hs, 0) << 16);
    wr(PS(pipe, vid_scaler, PS_WIN_POS), (unsigned)vl.dx << 16 | (unsigned)vl.dy);
    wr(PS(pipe, vid_scaler, PS_WIN_SZ), (unsigned)vl.dw << 16 | (unsigned)vl.dh);
    wr(PLANE_NV12_BUF_CFG(pipe), 0);
    wr(PLANE_BUF_CFG(pipe), (sv1.buf & 0x3FF) | ((sv1.buf & 0x3FF) + (((sv1.buf >> 16) & 0x3FF) - (sv1.buf & 0x3FF) + 1) / 3 - 1) << 16);
    wr(PLANE_STRIDE(pipe), sv1.stride); wr(PLANE_POS(pipe), 0);
    wr(PLANE_SIZE(pipe), (unsigned)(vl.dh - 1) << 16 | (unsigned)(vl.dw - 1));
    wr(PLANE_OFFSET(pipe), (unsigned)vl.dy << 16 | (unsigned)vl.dx);
    wr(PLANE_AUX_DIST(pipe), 0); wr(PLANE_AUX_OFFSET(pipe), 0);
    if (!vid_v9) wr(PLANE_COLOR_CTL(pipe), sv1.color & ~0x30u);
    wr(PLANE_CTL(pipe), vid_v9 ? sv1.ctl & ~0x30u : sv1.ctl);
    wr(PLANE_SURF(pipe), sv1.surf);
    y = sv1.surf & ~0xFFFu;
  } else
    vid_program(y);
  vid_on = 1;
  /* (the switch's own frame may underrun, the display buffer split while
     plane 1 changes: seen on the Y11, 12-16; what counts is the frames
     after it: the latches cleared once it is past) */
  next_frame();
  {
    unsigned int was = rd(DE_PIPE_IIR(pipe));
    wr(DE_PIPE_IIR(pipe), UNDERRUN | FAULT_P1 | FAULT_P2);
    say("video: switched (pipe IIR at the switch %08x: cleared)\n", was);
  }
  next_frame();
  next_frame();
  next_frame();
  live1 = rd(PLANE_SURFLIVE(pipe)) & ~0xFFFu;
  live2 = rd(P2(PLANE_SURFLIVE(pipe))) & ~0xFFFu;
  iir = rd(DE_PIPE_IIR(pipe));
  wr(DE_PIPE_IMR(pipe), sv_imr);
  if (mode) {                                      /* (PROBE: told, undone) */
    say("video: PROBE %s: plane 1 %08x (expected %08x), plane 2 %08x (the desktop %08x), pipe IIR after the switch %08x: %s\n",
        mode == 1 ? "desktop on plane 2, plane 1 off" : mode == 2 ? "plane 1 RGB through the scaler, the desktop on plane 2"
                  : "plane 1 the video NV12 through the scaler, the desktop on plane 2",
        live1, y, live2, sv1.surf, iir, iir & UNDERRUN ? "AN UNDERRUN" : "no underrun");
    vid_off("the probe's check done");
    return -1;
  }
  if (live1 == y && live2 == (sv1.surf & ~0xFFFu) && !(iir & (UNDERRUN | FAULT_P1 | FAULT_P2))) {
    say("video: plane 1 the video (%08x), plane 2 the desktop (%08x): live, no underrun\n", live1, live2);
    mynos_log("displayd: Intel's planes show a video under the desktop\n");
    return 0;
  }
  say("video: not live (plane 1 %08x, ours %08x; plane 2 %08x, the desktop %08x; pipe IIR %08x): undone\n",
      live1, y, live2, sv1.surf, iir);
  mynos_log("displayd: Intel's planes did not show the video right: undone, no video layers\n");
  vid_off("its check failed");
  vid_ok = 0;
  vl_use(NULL);
  return -1;
}

/* the switch, or (PROBE) its parts tried in turn, each undone; then no
   layers (the video drawn by the window) */
static int vid_start(unsigned int y)
{
  int m;
  if (!vid_diag) return vid_try(0, y);
  for (m = vid_diag == 4 ? 1 : vid_diag; m <= (vid_diag == 4 ? 3 : vid_diag); m++) {
    if (m == 3 && !(y = vid_map(&vl.p))) { say("video: PROBE: its picture not mapped\n"); break; }
    vid_try(m, y);
    next_frame();
  }
  vid_ok = 0;
  vl_use(NULL);
  return -1;
}

static void vid_layer(int i, const struct vl_picture * p, int sx, int sy, int sw, int sh,
                      int dx, int dy, int dw, int dh)
{
  if (i != 0) return;                              /* (one: plane 1) */
  vl.on = 0;
  if (!p || sw < 16 || sh < 16 || dw <= 0 || dh <= 0) return;
  /* clipped to the screen (the scaler's window within the pipe, its left
     edge 4 pixels from the screen's right: Display WA #1175) */
  if (dx < 0) { int c = (int)((long long)-dx * sw / dw); sx += c; sw -= c; dw += dx; dx = 0; }
  if (dy < 0) { int c = (int)((long long)-dy * sh / dh); sy += c; sh -= c; dh += dy; dy = 0; }
  if (dx + dw > vid_w) { int c = (int)((long long)(dx + dw - vid_w) * sw / dw); sw -= c; dw = vid_w - dx; }
  if (dy + dh > vid_h) { int c = (int)((long long)(dy + dh - vid_h) * sh / dh); sh -= c; dh = vid_h - dy; }
  if (dx > vid_w - 4 || dw < 8 || dh < 8) return;
  sx &= ~1; sy &= ~1; sw &= ~1; sh &= ~1;
  if (sw < 16 || sh < 16 || sw > 4096 || sh > 4096 || sw >= 3 * dw || sh >= 3 * dh) return;  /* (downscaled under a third: no) */
  vl.p = *p;
  vl.sx = sx; vl.sy = sy; vl.sw = sw; vl.sh = sh; vl.dx = dx; vl.dy = dy; vl.dw = dw; vl.dh = dh;
  vl.on = 1;
}

static void lift_off(const char * why);
static void vid_commit(void)
{
  unsigned int y;
  if (!vid_ok) return;
  if (vl.on) lift_off("a video");                  /* (its planes 1 and 2) */
  if (!vl.on) { vid_off("no video"); return; }
  if (!(y = vid_map(&vl.p))) { say("video: its picture does not fit a slot\n"); vid_off("a picture too big"); return; }
  if (!vid_on) { vid_start(y); return; }
  vid_program(y);
}

/* ---- windows over the screen (mynos-pw9k): Gemini Lake's planes 2 to 4 ----

   The screen stays on plane 1, composed by displayd without these: the
   topmost windows, each its element buffer (frame, shadow and content,
   its pixels' alpha straight: PLANE_COLOR_CTL's 5:4 = 3, as the desktop's
   over a video) on a plane of its own above it, the cursor over all. A
   move is the plane's position, a fade its alpha as a whole
   (PLANE_KEYMAX's 31:24, PLANE_KEYMSK's 31: i915's skl_plane_keymax and
   keymsk); nothing drawn. Gemini Lake has four planes a pipe (i915:
   display version 10, three sprites). Not while a video shows (its
   planes 1 and 2). The display buffer: plane 1's share split, the screen
   half of it, each window plane a third of the rest, level 0 watermarks.
   Each buffer's pages in a GTT slot of 8 MB (256 KB aligned) below the
   video's slots. Checked at the first lift as the video is (live
   surfaces, no underrun nor fault), else undone, and no more this
   session. */
/* (the screen's two buffers: below, with igfx_flip_init) */
#define FLIP_PAGES 4096                            /* 16 MB: up to 2560 x 1600 */
static int flip_ok, flip_pending, flip_cur, flip_held, flip_full;
static unsigned int flip_surf[2], flip_gtt_first, flip_bytes;
static unsigned int * flip_map[2];
static volatile unsigned long * flip_gtt;

#define LIFT_PLANES     3                          /* at most: Gemini Lake's */
#define LIFT_SLOT_PAGES 4096                       /* 16 MB: a program's buffer or layer, displayd's largest */
#define PL(n)           ((n) * 0x100)              /* plane n + 1's registers from plane 1's */
static int lift_ok, lift_on, lift_failed;
/* (a failed check with a window's parts in it, content or layers: those
   refused from then on, whole windows tried: which one underruns, said) */
static int lift_parts_failed;
#define LIFT_PART(v) ((v)->opaque || ((v)->sw && ((v)->sw != (v)->w || (v)->sh != (v)->h)))
/* (mynos-7aji) the planes over the screen this pipe has: Gemini Lake 3
   (display version 10); Skylake to Comet Lake and Apollo Lake (version
   9) 2 on pipes A and B, 1 on C (i915's num_sprites); and where a plane's
   per-pixel alpha is set: version 9 in PLANE_CTL's 5:4 (no
   PLANE_COLOR_CTL), version 10 in PLANE_COLOR_CTL's */
static int lift_planes = LIFT_PLANES, lift_alpha_ctl;
/* (mynos-tpsh) a lifted layer scaled: a pipe scaler on its plane (one:
   the scaler video uses, free without one), its plane's number (-1:
   none); crisp (the nearest pixel) by programmed coefficients, Gemini
   Lake's (display version 10; i915's glk_program_nearest_filter_coefs),
   else smooth (the medium filter). Not yet seen on a machine */
static int lift_scaler = -1, lift_scaled_k = -1, lift_nearest_ok;
#define PS_COEF_INDEX(id)  (0x68198 + (id) * 0x100)
#define PS_COEF_DATA(id)   (0x6819C + (id) * 0x100)
static volatile unsigned long * lift_gtt;
static unsigned int lift_gtt_first;
/* (two slots a plane: a new buffer mapped into the one the plane does not
   read, the plane switched to it at the frame's start: never a slot
   mapped again under the scan, mynos-tpsh) */
#define LIFT_SLOTS      (LIFT_PLANES * 2)
static unsigned long lift_gtt_saved[LIFT_SLOTS * LIFT_SLOT_PAGES];
static unsigned long lift_mapped[LIFT_SLOTS];      /* the buffer each slot maps */
static int lift_cur[LIFT_PLANES];                  /* the slot (0, 1) each plane reads */
static unsigned int lift_surf[LIFT_PLANES];        /* the surface each plane was given (0: off) */
#define LIFT_SLOT_GTT(k, c) ((lift_gtt_first + (unsigned)((k) * 2 + (c)) * LIFT_SLOT_PAGES) * 4096u)
static typeof(sv1) svl[LIFT_PLANES + 1];           /* planes 1 to 4 as found */
static struct vl_window lift_was[LIFT_PLANES];
static int lift_n_was = -1;

/* the scaler's coefficient set 0 the nearest pixel: 17 phases of 7 taps,
   1.0 (0x0800) on the middle one, 0 (0x3000) on the others */
static void lift_nearest_coefs(int id)
{
  int i;
  wr(pipe * 0x800 + PS_COEF_INDEX(id), 1u << 10);   /* (from 0, its index going up by itself) */
  for (i = 0; i < 17 * 7; i += 2)
    wr(pipe * 0x800 + PS_COEF_DATA(id), (i % 7 == 3 ? 0x0800u : 0x3000u) | (((i + 1) % 7 == 3 ? 0x0800u : 0x3000u) << 16));
  wr(pipe * 0x800 + PS_COEF_INDEX(id), 0);
}

/* plane k's scaler off (if it had it) */
static void lift_unscale(int k)
{
  if (lift_scaled_k != k || lift_scaler < 0) return;
  wr(PS(pipe, lift_scaler, PS_CTRL), 0);
  wr(PS(pipe, lift_scaler, PS_WIN_POS), 0);
  wr(PS(pipe, lift_scaler, PS_WIN_SZ), 0);
  lift_scaled_k = -1;
}

/* window k's plane (k 0: plane 2) as ws says, its buffer mapped in slot
   k; off if not on the screen */
static void lift_plane(int k, const struct vl_window * v)
{
  unsigned int d = (unsigned)PL(k + 1), slot_gtt;
  int x = v ? v->x : 0, y = v ? v->y : 0, w = v ? v->w : 0, h = v ? v->h : 0, ox = 0, oy = 0;
  unsigned int a = v ? (unsigned)(v->alpha < 0 ? 0 : v->alpha > 255 ? 255 : v->alpha) : 255;
  if (x < 0) { ox = -x; w += x; x = 0; }
  if (y < 0) { oy = -y; h += y; y = 0; }
  if (x + w > vid_w) w = vid_w - x;
  if (y + h > vid_h) h = vid_h - y;
  if (!v || w < 8 || h < 1) {                      /* (off) */
    lift_unscale(k);
    wr(PLANE_CTL(pipe) + d, 0);
    wr(PLANE_SURF(pipe) + d, 0);
    lift_surf[k] = 0;
    return;
  }
  /* (its picture from a page's start: the rest an offset in the plane,
     a layer's view anywhere in its buffer: mynos-tpsh) */
  {
    unsigned long off = v->phys & 4095;
    unsigned int skip = (unsigned int)(off / (unsigned long)v->pitch);
    ox += (int)((off % (unsigned long)v->pitch) / 4); oy += (int)skip;
  }
  {                                                /* (its slot: the one mapping it, else the other) */
    unsigned long base = v->phys & ~4095ul;
    int c = lift_cur[k];
    if (lift_mapped[k * 2 + c] != base) {
      if (lift_mapped[k * 2 + (c ^ 1)] == base) c ^= 1;
      else {
        unsigned int i, t, pages = (unsigned int)(((v->phys - base) + (unsigned long)v->pitch * (unsigned long)v->h + 4095) / 4096);
        c ^= 1;
        /* (not that slot under the scan: the switch away from it taken) */
        for (t = 0; t < 25 && lift_surf[k] && (rd(PLANE_SURFLIVE(pipe) + d) & ~0xFFFu) == LIFT_SLOT_GTT(k, c); t++)
          mynos_sleep(1000);
        for (i = 0; i < pages; i++) lift_gtt[(k * 2 + c) * LIFT_SLOT_PAGES + i] = (base + (unsigned long)i * 4096) | 1;
        (void)lift_gtt[(k * 2 + c) * LIFT_SLOT_PAGES + pages - 1];
        wr(GFX_FLSH_CNTL, 1);
        (void)rd(GFX_FLSH_CNTL);
        lift_mapped[k * 2 + c] = base;
      }
    }
    lift_cur[k] = c;
    slot_gtt = LIFT_SLOT_GTT(k, c);
  }
  wr(PLANE_STRIDE(pipe) + d, (unsigned)v->pitch / 64);
  if (v->sw && (v->sw != v->w || v->sh != v->h)) {
    /* (scaled: its picture's size the plane's, unclipped; the scaler's
       window where it shows: vid_lift took it only whole on the screen) */
    unsigned int filter = !v->filter && lift_nearest_ok ? 1u << 23 /* programmed: set 0, the nearest */ : 0;
    if (lift_scaled_k != k) { lift_unscale(lift_scaled_k); lift_scaled_k = k; }
    if (filter) lift_nearest_coefs(lift_scaler);
    wr(PS(pipe, lift_scaler, PS_CTRL), 0x80000000u | filter | (unsigned)(k + 2) << 25);
    wr(PS(pipe, lift_scaler, PS_WIN_POS), (unsigned)v->x << 16 | (unsigned)v->y);
    wr(PS(pipe, lift_scaler, PS_WIN_SZ), (unsigned)v->w << 16 | (unsigned)v->h);
    wr(PLANE_POS(pipe) + d, 0);
    wr(PLANE_SIZE(pipe) + d, (unsigned)(v->sh - 1) << 16 | (unsigned)(v->sw - 1));
    wr(PLANE_OFFSET(pipe) + d, (unsigned)(oy - (v->y < 0 ? -v->y : 0)) << 16 | (unsigned)(ox - (v->x < 0 ? -v->x : 0)));
  } else {
    lift_unscale(k);
    wr(PLANE_POS(pipe) + d, (unsigned)y << 16 | (unsigned)x);
    wr(PLANE_SIZE(pipe) + d, (unsigned)(h - 1) << 16 | (unsigned)(w - 1));
    wr(PLANE_OFFSET(pipe) + d, (unsigned)oy << 16 | (unsigned)ox);
  }
  wr(PLANE_AUX_DIST(pipe) + d, 0); wr(PLANE_AUX_OFFSET(pipe) + d, 0);
  wr(PLANE_KEYVAL(pipe) + d, 0);
  wr(PLANE_KEYMSK(pipe) + d, a < 255 ? 0x80000000u : 0);
  wr(PLANE_KEYMAX(pipe) + d, a << 24);
  /* (straight alpha, the hardware premultiplying; opaque, a program's own
     pixels: their alpha byte not read) */
  if (lift_alpha_ctl)
    wr(PLANE_CTL(pipe) + d, (svl[0].ctl & ~0x30u) | (v->opaque ? 0u : 3u << 4));
  else {
    wr(PLANE_COLOR_CTL(pipe) + d, (svl[0].color & ~0x30u) | (v->opaque ? 0u : 3u << 4));
    wr(PLANE_CTL(pipe) + d, svl[0].ctl);
  }
  wr(PLANE_SURF(pipe) + d, slot_gtt);
  lift_surf[k] = slot_gtt;
}

/* back as found: planes 2 to 4, plane 1's share and watermarks, the GTT */
static void lift_off(const char * why)
{
  int k, i;
  if (!lift_on) return;
  next_frame();
  lift_unscale(lift_scaled_k);
  for (k = 1; k <= lift_planes; k++) {
    for (i = 0; i < 8; i++) wr(PLANE_WM(pipe, i) + PL(k), 0);
    wr(PLANE_WM_TRANS(pipe) + PL(k), 0);
    wr(PLANE_BUF_CFG(pipe) + PL(k), 0);
    wr(PLANE_CTL(pipe) + PL(k), svl[k].ctl);
    wr(PLANE_SURF(pipe) + PL(k), svl[k].surf);
  }
  if (flip_ok) svl[0].surf = flip_surf[flip_cur];  /* (the screen's buffer as now: flipped since) */
  vid_write_plane(0, &svl[0]);
  next_frame();
  next_frame();
  for (k = 0; k < LIFT_SLOTS * LIFT_SLOT_PAGES; k++) lift_gtt[k] = lift_gtt_saved[k];
  (void)lift_gtt[0];
  wr(GFX_FLSH_CNTL, 1);
  (void)rd(GFX_FLSH_CNTL);
  memset(lift_mapped, 0, sizeof lift_mapped);
  memset(lift_cur, 0, sizeof lift_cur);
  memset(lift_surf, 0, sizeof lift_surf);
  lift_on = 0;
  lift_n_was = -1;
  say("windows: off (%s): the planes as the firmware left them\n", why);
}

/* the display buffer split for the planes, the first lift; checked two
   frames later: 0, or -1 (undone, no more) */
static int lift_start(const struct vl_window * ws, int n)
{
  unsigned int s, e, total, half, each, l, iir, faults = FAULT_P1 | FAULT_P2 | 1u << 9 | 1u << 10;
  int k, bad = 0;
  for (k = 0; k <= lift_planes; k++) vid_read_plane((unsigned)PL(k), &svl[k]);
  for (k = 1; k <= lift_planes; k++)
    if (svl[k].ctl & 0x80000000u || svl[k].buf) { say("windows: plane %d in use: no windows on planes\n", k + 1); return -1; }
  s = svl[0].buf & 0x3FF; e = (svl[0].buf >> 16) & 0x3FF; total = e - s + 1;
  half = total / 2; each = (total - half) / (unsigned)lift_planes;
  if (each < 16) { say("windows: plane 1's display buffer %u blocks: too few to share\n", total); return -1; }
  sv_imr = rd(DE_PIPE_IMR(pipe));
  wr(DE_PIPE_IMR(pipe), sv_imr & ~(UNDERRUN | faults));
  wr(DE_PIPE_IIR(pipe), UNDERRUN | faults);
  next_frame();
  for (l = 0; l < 8; l++) {                        /* the screen's levels that fit its half */
    unsigned int v = svl[0].wm[l];
    wr(PLANE_WM(pipe, l), (v & WM_ENABLE) && WM_BLOCKS(v) < half ? v : 0);
  }
  wr(PLANE_BUF_CFG(pipe), s | (s + half - 1) << 16);
  for (k = 1; k <= lift_planes; k++) {
    unsigned int b0 = s + half + (unsigned)(k - 1) * each;
    wr(PLANE_WM(pipe, 0) + PL(k), WM_ENABLE | 4u << 14 | each / 2);
    for (l = 1; l < 8; l++) wr(PLANE_WM(pipe, l) + PL(k), 0);
    wr(PLANE_WM_TRANS(pipe) + PL(k), 0);
    wr(PLANE_BUF_CFG(pipe) + PL(k), b0 | (b0 + each - 1) << 16);
    if (!lift_alpha_ctl) wr(PLANE_NV12_BUF_CFG(pipe) + PL(k), 0);
  }
  say("windows: display buffer: the screen %u-%u, each window plane %u blocks from %u\n", s, s + half - 1, each, s + half);
  for (k = 0; k < n; k++) {
    const struct vl_window * v = &ws[n - 1 - k];
    say("windows: plane %d: %dx%d at %d,%d, pitch %d, its first page's offset %lu, %s%s\n", k + 2, v->w, v->h, v->x, v->y,
        v->pitch, v->phys & 4095, v->opaque ? "opaque (a program's buffer)" : "alpha (a window whole)",
        v->sw && (v->sw != v->w || v->sh != v->h) ? ", scaled" : "");
  }
  lift_on = 1;
  for (k = 0; k < lift_planes; k++) lift_plane(k, k < n ? &ws[n - 1 - k] : NULL);
  next_frame();
  {
    unsigned int was = rd(DE_PIPE_IIR(pipe));
    wr(DE_PIPE_IIR(pipe), UNDERRUN | faults);
    say("windows: switched (pipe IIR at the switch %08x: cleared)\n", was);
  }
  next_frame();
  next_frame();
  next_frame();
  for (k = 0; k < n && k < lift_planes; k++) {
    unsigned int live = rd(PLANE_SURFLIVE(pipe) + PL(k + 1)) & ~0xFFFu, want = lift_surf[k];
    if (live != want) { say("windows: plane %d live %08x, its buffer at %08x\n", k + 2, live, want); bad = 1; }
  }
  iir = rd(DE_PIPE_IIR(pipe));
  wr(DE_PIPE_IMR(pipe), sv_imr);
  if (bad || (iir & (UNDERRUN | faults))) {
    int parts = 0;
    for (k = 0; k < n; k++) parts |= LIFT_PART(&ws[k]);
    say("windows: not shown right (pipe IIR %08x): undone, %s\n", iir,
        parts ? "windows' parts refused from now on, whole windows tried" : "no windows on planes");
    mynos_log("displayd: Intel's planes did not show the windows right: undone%s\n", parts ? " (whole windows tried instead)" : "");
    lift_off("its check failed");
    if (parts) { lift_parts_failed = 1; return 0; }
    lift_failed = 1;
    return -1;
  }
  say("windows: %d on planes 2 to %d: live, no underrun\n", n, n + 1);
  mynos_log("displayd: the topmost windows shown on Intel's planes\n");
  return 0;
}

static int vid_lift(const struct vl_window * ws, int n)
{
  int k, take;
  if (!lift_ok || lift_failed) return -1;         /* (never here: off, or its check failed) */
  if (vid_on || !ws) n = 0;                        /* (a video: planes 1 and 2 its) */
  if (lift_parts_failed)                           /* (a window's parts refused: none taken) */
    for (k = 0; k < n; k++) if (LIFT_PART(&ws[k])) return 0;
  take = n < lift_planes ? n : lift_planes;
  /* (each buffer within a slot, its pages whole; its rows 64-byte units) */
  {                                                /* (scaled ones: one, a scaler, whole on the screen) */
    int scaled = 0;
    for (k = n - take; k < n; k++)
      if (ws[k].sw && (ws[k].sw != ws[k].w || ws[k].sh != ws[k].h) &&
          (lift_scaler < 0 || scaled++ || ws[k].kern[0] || ws[k].kern[1] || (!ws[k].filter && !lift_nearest_ok) ||
           ws[k].x < 0 || ws[k].y < 0 || ws[k].x + ws[k].w > vid_w || ws[k].y + ws[k].h > vid_h))
        take = n - 1 - k;
  }
  for (k = n - take; k < n; k++)
    if ((ws[k].pitch & 63) ||
        (ws[k].phys & 4095) + (unsigned long)ws[k].pitch * (unsigned long)ws[k].h > (unsigned long)LIFT_SLOT_PAGES * 4096) take = n - 1 - k;
  if (take == 0) { lift_off(n ? "windows not fit" : "none to lift"); return 0; }
  if (take == lift_n_was && !memcmp(lift_was, &ws[n - take], (size_t)take * sizeof ws[0])) return take;
  if (!lift_on) {
    if (lift_start(&ws[n - take], take) < 0) return -1;
  } else
    for (k = 0; k < lift_planes; k++) lift_plane(k, k < take ? &ws[n - 1 - k] : NULL);
  memcpy(lift_was, &ws[n - take], (size_t)take * sizeof ws[0]);
  lift_n_was = take;
  return take;
}

static void vid_release(void) { lift_off("the session's end"); vid_off("the session's end"); igfx_flip_hold(1); }

static int vid_lift_room(void) { return lift_ok && !lift_failed && !vid_on ? lift_planes : 0; }

/* the planes on the surfaces given last (a frame at most) */
static void vid_lift_wait(void)
{
  int k, t;
  if (!lift_on) return;
  for (k = 0; k < lift_planes; k++)
    for (t = 0; t < 25 && lift_surf[k] && (rd(PLANE_SURFLIVE(pipe) + PL(k + 1)) & ~0xFFFu) != lift_surf[k]; t++)
      mynos_sleep(1000);
}
static const struct vl_ops vid_ops = { "Intel's planes (Gemini Lake)", VL_NV12, vid_layer, vid_commit, vid_release, NULL,
                                       0, NULL, NULL, vid_lift, 0, 0, NULL, 0, vid_lift_room, vid_lift_wait };
/* (Skylake's class: windows lifted, no video layers yet: mynos-ea1p) */
static const struct vl_ops lift_ops = { "Intel's planes (Skylake's class)", VL_NV12, NULL, NULL, vid_release, NULL,
                                        0, NULL, NULL, vid_lift, 0, 0, NULL, 0, vid_lift_room, vid_lift_wait };

/* the windows' slots (LIFT_PLANES x 8 MB of the GTT, 256 KB aligned)
   below entry top; off until the owner has seen them on the machine:
   /home/user/igfxwindows turns them on (mynos-pw9k; Skylake's class
   mynos-7aji, not yet seen on one) */
static void lift_init(unsigned int top)
{
  struct stat st;
  unsigned int k;
  /* (a page of entries, 512, aligned: the mapping's; 2 MB of the GTT's
     space, past the surfaces' 256 KB) */
  lift_gtt_first = (top - LIFT_SLOTS * LIFT_SLOT_PAGES) & ~511u;
  if (stat("/home/user/igfxwindows", &st) != 0) { say("windows: not on planes (no /home/user/igfxwindows)\n"); return; }
  if (!(lift_gtt = mynos_mapPhysical(gtt_base + (unsigned long)lift_gtt_first * 8, LIFT_SLOTS * LIFT_SLOT_PAGES * 8 / 4096))) {
    say("windows: the GTT's entries not mapped: not on planes\n");
    return;
  }
  for (k = 0; k < LIFT_SLOTS * LIFT_SLOT_PAGES; k++) lift_gtt_saved[k] = lift_gtt[k];
  lift_ok = 1;
  /* (a scaler for a scaled layer: video's where it has one, else a free one) */
  lift_scaler = vid_scaler;
  for (k = 0; lift_scaler < 0 && k < (pipe == 2 ? 1u : 2u); k++)
    if (!(rd(PS(pipe, k, PS_CTRL)) & 0x80000000u)) lift_scaler = (int)k;
  lift_nearest_ok = !lift_alpha_ctl;               /* (Gemini Lake's programmed coefficients) */
  say("windows: planes 2 to %d for the topmost windows, the GTT's entries %u-%u\n",
      lift_planes + 1, lift_gtt_first, lift_gtt_first + LIFT_SLOTS * LIFT_SLOT_PAGES - 1);
}

/* ---- the screen in two buffers (tear-free, paced to the display) ----

   displayd composes into its own copy, then copies what changed into the
   screen the display scans: a copy across the scan line tears, and a
   program is answered before its frame is on the screen. With
   /home/user/igfxflip: a second buffer (contiguous memory, mapped in the
   GTT below the windows' and the video's slots, the firmware's stride),
   the copy into the one not shown, plane 1's surface flipped to it (taken
   at the next frame's start); before the next copy the flip waited for
   (PLANE_SURFLIVE: at most a frame), which paces displayd, and so its
   programs, to the display. Each buffer is a frame behind the other:
   this frame's rectangle and the one before are copied. Held (the
   firmware's buffer shown) while the screen is dark, a video shows
   (plane 1 is its) or the session ends. Not yet seen on a machine. */

static void flip_wait(void)
{
  int i;
  for (i = 0; flip_pending && i < 25; i++) {
    if ((rd(PLANE_SURFLIVE(pipe)) & ~0xFFFu) == flip_surf[flip_cur]) flip_pending = 0;
    else mynos_sleep(1000);
  }
  flip_pending = 0;
}

int igfx_flip_init(unsigned int * fb, int fbw, int h)
{
  struct stat st;
  unsigned long phys;
  unsigned int pages, k;
  void * b;
  if (pipe < 0 || g7 || stat("/home/user/igfxflip", &st) != 0) return -1;
  if (flip_ok) {                                   /* (a new session: from the firmware's again) */
    flip_cur = 0; flip_pending = 0; flip_held = 0; flip_full = 1;
    return 0;
  }
  if (rd(PLANE_CTL(pipe)) & (7u << 10)) { say("flip: the screen is tiled: one buffer\n"); return -1; }
  if (rd(FBC_CTL) & 0x80000000u) { say("flip: frame buffer compression on: one buffer\n"); return -1; }
  if (rd(EDP_PSR_CTL) & 0x80000000u) { say("flip: panel self refresh on: one buffer\n"); return -1; }
  if ((rd(PLANE_STRIDE(pipe)) & 0x3FF) * 64u != (unsigned)fbw * 4) { say("flip: the plane's stride is not the framebuffer's: one buffer\n"); return -1; }
  flip_bytes = (unsigned)fbw * (unsigned)h * 4;
  pages = (flip_bytes + 4095) / 4096;
  if (pages > FLIP_PAGES) { say("flip: a screen of %u pages: one buffer\n", pages); return -1; }
  /* (below the lowest the video's and the windows' slots may take) */
  /* (a page of entries aligned, 512: mapped from a page's start; the Y11
     2026-12-21: 64-aligned, not mapped) */
  flip_gtt_first = (gtt_entries - 512 - VID_SLOTS * VID_SLOT_PAGES - LIFT_SLOTS * LIFT_SLOT_PAGES - FLIP_PAGES - 512) & ~511u;
  if (!(flip_gtt = mynos_mapPhysical(gtt_base + (unsigned long)flip_gtt_first * 8, FLIP_PAGES * 8 / 4096))) {
    say("flip: the GTT's entries not mapped: one buffer\n"); return -1;
  }
  if (!(b = mynos_dmaAlloc((int)pages, &phys))) { say("flip: no memory for a second buffer: one buffer\n"); return -1; }
  memcpy(b, fb, flip_bytes);
  for (k = 0; k < pages; k++) flip_gtt[k] = (phys + (unsigned long)k * 4096) | 1;
  (void)flip_gtt[pages - 1];
  wr(GFX_FLSH_CNTL, 1);
  (void)rd(GFX_FLSH_CNTL);
  flip_surf[0] = rd(PLANE_SURF(pipe)) & ~0xFFFu;
  flip_surf[1] = flip_gtt_first * 4096u;
  flip_map[0] = fb; flip_map[1] = b;
  flip_cur = 0; flip_full = 1; flip_ok = 1;
  say("flip: the screen in two buffers (the firmware's at %08x, the second at %08x, the GTT's entries from %u)\n",
      flip_surf[0], flip_surf[1], flip_gtt_first);
  return 0;
}

unsigned int * igfx_flip_target(int * full)
{
  *full = 0;
  if (!flip_ok || flip_held || vid_on) return 0;
  flip_wait();
  *full = flip_full;
  flip_full = 0;
  return flip_map[flip_cur ^ 1];
}

int igfx_flipping(void) { return flip_ok && !flip_held; }

void igfx_flip_commit(void)
{
  if (!flip_ok || flip_held || vid_on) return;
  flip_cur ^= 1;
  wr(PLANE_SURF(pipe), flip_surf[flip_cur]);
  flip_pending = 1;
}

void igfx_flip_hold(int on)
{
  if (!flip_ok) return;
  if (on && !flip_held) {
    flip_wait();
    if (flip_cur) {                                /* (the firmware's the screen again, as the second) */
      memcpy(flip_map[0], flip_map[1], flip_bytes);
      flip_cur = 0;
      wr(PLANE_SURF(pipe), flip_surf[0]);
      flip_pending = 1;
      flip_wait();
    }
    flip_held = 1;
  } else if (!on && flip_held) {
    flip_held = 0;
    flip_full = 1;                                 /* (the second behind: all of it) */
  }
}

static void igfx_flip_hold_v(void) { igfx_flip_hold(1); }

/* the backend chosen at boot (displayd lets it go at each session's end:
   taken again at the next's start; the Y11 2026-12-21: after a session
   restart no planes nor video layers) */
static const struct vl_ops * igfx_ops;
void igfx_session(void) { if (igfx_ops) vl_use(igfx_ops); }

/* whether this engine can show video layers: then vl_use (the planes not
   touched until a video shows) */
static void vid_init(int w, int h)
{
  unsigned int ctl = rd(PLANE_CTL(pipe)), k;
  int id;
  struct stat st;
  {                                      /* (planes 2 to 4 left on by a displayd before, ended without
                                            taking them back: on our GTT slots only, off) */
    unsigned long long hi = (unsigned long long)(gtt_entries - 512) * 4096u;   /* (the GTT's 4 GB: 64 bits) */
    unsigned long long lo = (unsigned long long)((gtt_entries - 512 - VID_SLOTS * VID_SLOT_PAGES - LIFT_SLOTS * LIFT_SLOT_PAGES - FLIP_PAGES - 512) & ~511u) * 4096u;
    for (k = 1; k <= LIFT_PLANES; k++) {
      unsigned int c = rd(PLANE_CTL(pipe) + PL(k)), sf = rd(PLANE_SURF(pipe) + PL(k)) & ~0xFFFu, l;
      if (!(c & 0x80000000u) || sf < lo || sf >= hi) continue;
      say("windows: plane %u left on by a displayd before (its surface %08x, one of ours): off\n", k + 1, sf);
      wr(PLANE_CTL(pipe) + PL(k), 0); wr(PLANE_SURF(pipe) + PL(k), 0);
      for (l = 0; l < 8; l++) wr(PLANE_WM(pipe, l) + PL(k), 0);
      wr(PLANE_BUF_CFG(pipe) + PL(k), 0);
    }
  }
  vid_glk = device == 0x3184 || device == 0x3185;
  /* (Kaby Lake's class: with "on" in /home/user/igfxvideo, untested yet:
     not Skylake (19xx) nor Apollo Lake (lp), which have no NV12) */
  if (!vid_glk && !lp && (device & 0xFF00) != 0x1900 && stat("/home/user/igfxvideo", &st) == 0) {
    FILE * f = fopen("/home/user/igfxvideo", "r");
    char word[16] = "";
    if (f) { if (fscanf(f, "%15s", word) != 1) word[0] = 0; fclose(f); }
    vid_v9 = !strcmp(word, "on");
    if (vid_v9) say("video: Kaby Lake's class (%04x), \"on\" in /home/user/igfxvideo: video layers tried (untested)\n", device);
  }
  if (!vid_glk && !vid_v9) {
    /* (Skylake's class, display version 9: windows on its spare planes,
       no video layers yet: mynos-7aji, mynos-ea1p) */
    say("video: not a Gemini Lake: no video layers (yet)\n");
    if (rd(FBC_CTL) & 0x80000000u) { say("windows: frame buffer compression on: not on planes\n"); return; }
    if (rd(EDP_PSR_CTL) & 0x80000000u) { say("windows: panel self refresh on: not on planes\n"); return; }
    lift_planes = pipe == 2 ? 1 : 2;
    lift_alpha_ctl = 1;
    vid_w = w; vid_h = h;
    lift_init((gtt_entries - 512) & ~511u);
    if (lift_ok) vl_use(igfx_ops = &lift_ops);
    return;
  }
  /* on by default (the owner's word, 2026-12-17: three clean rounds on
     the Y11); /home/user/igfxvideo, if there: "off" turns the layers off,
     "desktop", "rgb", "nv12" or "all" tries the switch in part, then
     undoes it (the probes, for another chip) */
  if (stat("/home/user/igfxvideo", &st) == 0) {
    FILE * f = fopen("/home/user/igfxvideo", "r");
    char word[16] = "";
    if (f) { if (fscanf(f, "%15s", word) != 1) word[0] = 0; fclose(f); }
    if (!strcmp(word, "off")) { say("video: off (\"off\" in /home/user/igfxvideo)\n"); return; }
    vid_diag = !strcmp(word, "desktop") ? 1 : !strcmp(word, "rgb") ? 2 : !strcmp(word, "nv12") ? 3 : !strcmp(word, "all") ? 4 : 0;
    if (vid_diag) say("video: PROBE mode \"%s\": the switch tried in part, then undone\n", word);
  }
  if (rd(FBC_CTL) & 0x80000000u) { say("video: frame buffer compression on: no video layers\n"); return; }
  if (rd(EDP_PSR_CTL) & 0x80000000u) { say("video: panel self refresh on: no video layers\n"); return; }
  if (ctl & (7u << 10)) { say("video: the screen is tiled (%08x): no video layers\n", ctl); return; }
  if (rd(P2(PLANE_CTL(pipe))) & 0x80000000u || rd(P2(PLANE_BUF_CFG(pipe)))) { say("video: plane 2 in use: no video layers\n"); return; }
  for (id = 0; id < (pipe == 2 ? 1 : 2) && vid_scaler < 0; id++)
    if (!(rd(PS(pipe, id, PS_CTRL)) & 0x80000000u)) vid_scaler = id;
  if (vid_scaler < 0) { say("video: no pipe scaler free: no video layers\n"); return; }
  /* the GTT's entries of the slots: the 8192 below the last page's (the
     cursor's), 4 MB each slot, 256 KB aligned (a page of entries apart) */
  vid_gtt_first = (gtt_entries - 512 - VID_SLOTS * VID_SLOT_PAGES) & ~511u;
  vid_gtt = mynos_mapPhysical(gtt_base + (unsigned long)vid_gtt_first * 8, VID_SLOTS * VID_SLOT_PAGES * 8 / 4096);
  if (!vid_gtt) { say("video: the GTT's entries not mapped: no video layers\n"); return; }
  for (k = 0; k < VID_SLOTS * VID_SLOT_PAGES; k++) vid_gtt_saved[k] = vid_gtt[k];
  for (k = 0; k < VID_SLOTS; k++) slot[k].gtt = (vid_gtt_first + k * VID_SLOT_PAGES) * 4096u;
  say("video: %s, scaler %d, the GTT's entries %u-%u (were %016lx...): video layers ready\n",
      vid_v9 ? "Kaby Lake's class" : "Gemini Lake", vid_scaler, vid_gtt_first, vid_gtt_first + VID_SLOTS * VID_SLOT_PAGES - 1, vid_gtt_saved[0]);
  /* (the display's clock, CDCLK_CTL, and the pipe's: a downscaled plane
     needs the clock above its scale times the pixel rate: Linux raises it,
     MyNOS does not yet) */
  say("video: CDCLK_CTL %08x, DE_PLL %08x %08x, the pipe's timings %08x %08x %08x %08x\n",
      rd(0x46000), rd(0x46070), rd(0x46074), rd(0x6F000), rd(0x6F004), rd(0x6F00C), rd(0x6F010));
  vid_w = w; vid_h = h;
  vid_ok = 1;
  /* the windows' slots below the video's (version 9: two planes, their
     alpha in PLANE_CTL, as without video layers) */
  if (vid_v9) { lift_planes = pipe == 2 ? 1 : 2; lift_alpha_ctl = 1; }
  lift_init(vid_gtt_first);
  vl_use(igfx_ops = &vid_ops);
}

/* ---- the backlight ---- */

static int bl_ctl = -1;                       /* Apollo/Gemini Lake: its controller */
static int bl_pch;                            /* the PCH's layout */
static int bl_dark = -1;                      /* the duty kept while the screen is dark; -1: lit */

static void backlight_init(void)
{
  int c;
  if (lp) {
    for (c = 0; c < 2; c++)
      if (rd(BXT_BLC_PWM_CTL(c)) & PWM_ENABLE) { bl_ctl = c; break; }
    if (bl_ctl >= 0)
      say("backlight: controller %d, frequency %u, duty %u\n", bl_ctl, rd(BXT_BLC_PWM_FREQ(bl_ctl)), rd(BXT_BLC_PWM_DUTY(bl_ctl)));
  } else if (g7 && (rd(BLC_PWM_PCH_CTL1) & PWM_ENABLE) && (rd(BLC_PWM_PCH_CTL2) >> 16)) {
    bl_pch = 2;                                 /* (Gen7: the duty in the CPU's register) */
    say("backlight: Gen7's, maximum %u, duty %u\n", rd(BLC_PWM_PCH_CTL2) >> 16, rd(BLC_PWM_CPU_CTL) & 0xFFFF);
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
  if (bl_dark >= 0) return -1;                /* (dark: its level kept, not changed) */
  if (bl_ctl >= 0) { max = rd(BXT_BLC_PWM_FREQ(bl_ctl)); duty = rd(BXT_BLC_PWM_DUTY(bl_ctl)); }
  else if (bl_pch == 2) { max = rd(BLC_PWM_PCH_CTL2) >> 16; duty = rd(BLC_PWM_CPU_CTL) & 0xFFFF; }
  else if (bl_pch) { max = rd(BLC_PWM_PCH_CTL2) >> 16; duty = rd(BLC_PWM_PCH_CTL2) & 0xFFFF; }
  else return -1;
  if (!max) return -1;
  pc = (int)(((unsigned long)duty * 100 + max / 2) / max) + step * 10;
  if (pc < 5) pc = 5;                         /* (never dark: the screen stays readable) */
  if (pc > 100) pc = 100;
  duty = (unsigned int)((unsigned long)max * (unsigned int)pc / 100);
  if (bl_ctl >= 0) wr(BXT_BLC_PWM_DUTY(bl_ctl), duty);
  else if (bl_pch == 2) wr(BLC_PWM_CPU_CTL, (rd(BLC_PWM_CPU_CTL) & 0xFFFF0000u) | duty);
  else wr(BLC_PWM_PCH_CTL2, (rd(BLC_PWM_PCH_CTL2) & 0xFFFF0000u) | duty);
  say("backlight: %d%% (duty %u of %u)\n", pc, duty, max);
  return pc;
}

/* the screen dark (the idle time, screen_off): the backlight's duty 0,
   kept, put back when it is lit (a laptop's panel dark too; the owner
   on the Y11, 2026-12-21: it stayed lit) */
void igfx_backlight_dark(int on)
{
  if (on && bl_dark < 0) {
    if (bl_ctl >= 0) { bl_dark = (int)rd(BXT_BLC_PWM_DUTY(bl_ctl)); wr(BXT_BLC_PWM_DUTY(bl_ctl), 0); }
    else if (bl_pch == 2) { bl_dark = (int)(rd(BLC_PWM_CPU_CTL) & 0xFFFF); wr(BLC_PWM_CPU_CTL, rd(BLC_PWM_CPU_CTL) & 0xFFFF0000u); }
    else if (bl_pch) { bl_dark = (int)(rd(BLC_PWM_PCH_CTL2) & 0xFFFF); wr(BLC_PWM_PCH_CTL2, rd(BLC_PWM_PCH_CTL2) & 0xFFFF0000u); }
    if (bl_dark >= 0) say("backlight: off (the screen dark; duty %d kept)\n", bl_dark);
  } else if (!on && bl_dark >= 0) {
    if (bl_ctl >= 0) wr(BXT_BLC_PWM_DUTY(bl_ctl), (unsigned int)bl_dark);
    else if (bl_pch == 2) wr(BLC_PWM_CPU_CTL, (rd(BLC_PWM_CPU_CTL) & 0xFFFF0000u) | (unsigned int)bl_dark);
    else wr(BLC_PWM_PCH_CTL2, (rd(BLC_PWM_PCH_CTL2) & 0xFFFF0000u) | (unsigned int)bl_dark);
    say("backlight: on again (duty %d)\n", bl_dark);
    bl_dark = -1;
  }
}

/* ---- found ---- */

/* ---- Gen6 and Gen7 (Sandy Bridge 01x2..01x6, Ivy Bridge 015x/016x,
   Haswell 04xx/0Axx/0Dxx): what the firmware left, traced, nothing
   changed (the first step to their planes: an Acer TravelMate P253-M's
   HD Graphics 4000). Their registers: Intel's PRMs for Ivy Bridge (Vol.
   3, display), i915's ILK/IVB names. The GTT: 32-bit entries, after the
   2 MB of registers in BAR0 ---- */
static int gen67(unsigned short id)
{
  unsigned short f = id & 0xFF00;
  return (f == 0x0100 && (id & 0xF0) <= 0x60) || f == 0x0400 || f == 0x0A00 || f == 0x0C00 || f == 0x0D00;
}

/* ---- Ivy Bridge's video layer (mynos-g7d7): the sprite over the primary ----

   Gen7's sprite plane (one a pipe) is above the primary: the video shows
   where the primary's pixel is the key colour (a destination key: holes
   painted G7_KEY by displayd, vl_ops.hole), YUV 4:2:2 packed (YUYV,
   mediad's layout 2), scaled by the sprite itself: any larger, at most
   half (i915's g4x_sprite_check for Ivy Bridge). Its FIFO share and WM0
   the firmware's (the TravelMate's WM0: sprite 56), the LP watermarks
   off (a scaled sprite wants them off: they are). From i915's
   intel_sprite.c (ivb_sprite_ctl, ivb_sprite_update_*) and
   intel_sprite_regs.h; the key's mask as xf86-video-intel's (channels
   26:24, all 24 bits). Checked at its first showing: its surface live,
   no underrun in ERR_INT; else undone, no layers */
#define SPRCTL(p)           PIPE(p, 0x70280)
#define SPRLINOFF(p)        PIPE(p, 0x70284)
#define SPRSTRIDE(p)        PIPE(p, 0x70288)
#define SPRPOS(p)           PIPE(p, 0x7028C)
#define SPRSIZE(p)          PIPE(p, 0x70290)
#define SPRKEYVAL(p)        PIPE(p, 0x70294)
#define SPRKEYMSK(p)        PIPE(p, 0x70298)
#define SPRSURF(p)          PIPE(p, 0x7029C)       /* writing it arms the sprite's */
#define SPRKEYMAX(p)        PIPE(p, 0x702A0)
#define SPRTILEOFF(p)       PIPE(p, 0x702A4)
#define SPRSURFLIVE(p)      PIPE(p, 0x702AC)
#define SPRSCALE(p)         PIPE(p, 0x70304)
#define G7_KEY              0xFF010307u             /* the holes' colour: rare */

static int g7v_ok, g7v_on;
static volatile unsigned int * g7v_gtt;            /* the slots' GTT entries */
static unsigned int g7v_first;
static unsigned int g7v_saved[VID_SLOTS * VID_SLOT_PAGES];
static struct { unsigned long key; unsigned int gtt, use; } g7s[VID_SLOTS];
static unsigned int g7v_cur, g7v_use;
static int g7_w, g7_h;
static struct { int on; struct vl_picture p; int sx, sy, sw, sh, dx, dy, dw, dh; } g7l;

/* the picture's pages into a slot's GTT entries (the one shown kept): its
   GTT address, or 0 */
static unsigned int g7v_map(const struct vl_picture * p)
{
  unsigned long bytes = (unsigned long)p->pitch[0] * (unsigned long)p->height;
  unsigned int pages = (unsigned int)((bytes + 4095) / 4096), i, k, best = 0;
  for (k = 0; k < VID_SLOTS; k++)
    if (g7s[k].key == p->plane[0]) { g7s[k].use = ++g7v_use; return g7s[k].gtt; }
  if (pages > VID_SLOT_PAGES || (p->plane[0] & 4095)) return 0;
  for (k = 1; k < VID_SLOTS; k++)
    if (g7s[k].gtt != g7v_cur && (g7s[best].gtt == g7v_cur || g7s[k].use < g7s[best].use)) best = k;
  for (i = 0; i < pages; i++) {
    unsigned long a = p->plane[0] + (unsigned long)i * 4096;
    g7v_gtt[best * VID_SLOT_PAGES + i] = (unsigned int)(a & 0xFFFFF000u) | (unsigned int)((a >> 28) & 0xFF0) | 1;
  }
  (void)g7v_gtt[best * VID_SLOT_PAGES + pages - 1];
  wr(GFX_FLSH_CNTL, 1);
  (void)rd(GFX_FLSH_CNTL);
  g7s[best].key = p->plane[0]; g7s[best].use = ++g7v_use;
  return g7s[best].gtt;
}

static void g7v_layer(int i, const struct vl_picture * p, int sx, int sy, int sw, int sh,
                      int dx, int dy, int dw, int dh)
{
  if (i != 0) return;                              /* (one: the sprite) */
  g7l.on = 0;
  if (!p || sw < 16 || sh < 16 || dw <= 0 || dh <= 0) return;
  if (dx < 0) { int c = (int)((long long)-dx * sw / dw); sx += c; sw -= c; dw += dx; dx = 0; }
  if (dy < 0) { int c = (int)((long long)-dy * sh / dh); sy += c; sh -= c; dh += dy; dy = 0; }
  if (dx + dw > g7_w) { int c = (int)((long long)(dx + dw - g7_w) * sw / dw); sw -= c; dw = g7_w - dx; }
  if (dy + dh > g7_h) { int c = (int)((long long)(dy + dh - g7_h) * sh / dh); sh -= c; dh = g7_h - dy; }
  sx &= ~1; sw &= ~1;
  if (sw < 16 || sh < 16 || dw < 8 || dh < 8 || sw > 2048 || sh > 2048) return;
  if (sw > 2 * dw || sh > 2 * dh) return;          /* (smaller than half: no) */
  g7l.p = *p;
  g7l.sx = sx; g7l.sy = sy; g7l.sw = sw; g7l.sh = sh; g7l.dx = dx; g7l.dy = dy; g7l.dw = dw; g7l.dh = dh;
  g7l.on = 1;
}

static void g7v_off(const char * why)
{
  unsigned int k;
  if (!g7v_on) return;
  wr(SPRCTL(pipe), 0);
  wr(SPRSCALE(pipe), 0);
  wr(SPRSURF(pipe), 0);                            /* (armed: off at the next frame) */
  next_frame();
  next_frame();
  for (k = 0; k < VID_SLOTS * VID_SLOT_PAGES; k++) g7v_gtt[k] = g7v_saved[k];
  (void)g7v_gtt[0];
  wr(GFX_FLSH_CNTL, 1);
  (void)rd(GFX_FLSH_CNTL);
  memset(g7s, 0, sizeof g7s);
  for (k = 0; k < VID_SLOTS; k++) g7s[k].gtt = (g7v_first + k * VID_SLOT_PAGES) * 4096u;
  g7v_on = 0;
  g7v_cur = 0;
  say("video: off (%s): the sprite off\n", why);
}

static void g7l_off(const char * why);
static void g7v_commit(void)
{
  unsigned int surf, ctl;
  int c = g7l.p.colours;
  if (!g7v_ok) return;
  if (g7l.on) g7l_off("a video");                  /* (the sprite its) */
  if (!g7l.on) { g7v_off("no video"); return; }
  if (!(surf = g7v_map(&g7l.p))) { say("video: its picture does not fit a slot\n"); g7v_off("a picture too big"); return; }
  ctl = 0x80000000u                                 /* SPRITE_ENABLE */
      | 1u << 14                                    /* SPRITE_TRICKLE_FEED_DISABLE (Ivy Bridge's) */
      | 0u << 25 | 0u << 16                         /* SPRITE_FORMAT_YUV422, SPRITE_YUV_ORDER_YUYV */
      | 1u << 13                                    /* SPRITE_PLANE_GAMMA_DISABLE */
      | (c == 1 || c == 2 || c == 4 || c == 5 ? 1u << 18 : 0)   /* BT.709 */
      | (c >= 3 ? 1u << 28 : 0)                     /* full range: no correction */
      | 1u << 2;                                    /* SPRITE_DEST_KEY */
  if (!g7v_on) wr(ERR_INT, ERR_UNDERRUN(pipe));
  wr(SPRSTRIDE(pipe), (unsigned int)g7l.p.pitch[0]);
  wr(SPRPOS(pipe), (unsigned int)g7l.dy << 16 | (unsigned int)g7l.dx);
  wr(SPRSIZE(pipe), (unsigned int)(g7l.dh - 1) << 16 | (unsigned int)(g7l.dw - 1));
  wr(SPRSCALE(pipe), g7l.sw != g7l.dw || g7l.sh != g7l.dh
                     ? 0x80000000u | (unsigned int)(g7l.sw - 1) << 16 | (unsigned int)(g7l.sh - 1) : 0);
  wr(SPRKEYVAL(pipe), G7_KEY & 0xFFFFFF);
  wr(SPRKEYMSK(pipe), 0x07FFFFFFu);
  wr(SPRKEYMAX(pipe), G7_KEY & 0xFFFFFF);
  wr(SPRLINOFF(pipe), (unsigned int)g7l.sy * (unsigned int)g7l.p.pitch[0] + (unsigned int)g7l.sx * 2);
  wr(SPRTILEOFF(pipe), 0);
  wr(SPRCTL(pipe), ctl);
  wr(SPRSURF(pipe), surf);
  g7v_cur = surf;
  if (!g7v_on) {
    unsigned int live, err;
    g7v_on = 1;
    say("video: %dx%d at %d,%d from %dx%d (pitch %d), the sprite %08x, at %08x\n",
        g7l.dw, g7l.dh, g7l.dx, g7l.dy, g7l.sw, g7l.sh, g7l.p.pitch[0], ctl, surf);
    next_frame();
    next_frame();
    live = rd(SPRSURFLIVE(pipe));
    err = rd(ERR_INT);
    if ((live & ~0xFFFu) == surf && !(err & ERR_UNDERRUN(pipe))) {
      say("video: the sprite live (%08x), no underrun\n", live);
      mynos_log("displayd: Intel's sprite shows a video where the desktop has its key colour\n");
    } else {
      say("video: the sprite not live (%08x, ours %08x; ERR_INT %08x): undone, no video layers\n", live, surf, err);
      mynos_log("displayd: Intel's sprite did not show the video right: undone, no video layers\n");
      g7v_off("its check failed");
      g7v_ok = 0;
      vl_use(NULL);
    }
  }
}

/* ---- the top window on Ivy Bridge's sprite (mynos-pw9k) ----

   The sprite (one a pipe, over the primary) shows the topmost window's
   frame and content, from its element buffer, opaque: Gen7's sprite reads
   no alpha (i915's ivb_sprite_formats: XRGB and XBGR only), so its shadow
   stays on the screen (displayd draws it there: vl_ops.lift_opaque) and a
   window less than opaque is not lifted. 32-bit XRGB (SPRITE_FORMAT_RGBX888,
   2 << 25), no key, not scaled; its FIFO and WM0 the firmware's, as the
   video's. The buffer's pages in an 8 MB slot of the GTT (32-bit entries)
   below the video's. Not while a video shows (the sprite its). Checked at
   its first showing as the video is (its surface live, no underrun in
   ERR_INT), else undone, and no more this session. */
#define G7L_PAGES 2048
static int g7l_ok, g7l_on, g7l_failed;
static volatile unsigned int * g7l_gtt;
static unsigned int g7l_first;
/* (two slots: a new buffer into the one the sprite does not read, the
   sprite switched to it at the frame's start; the TravelMate's scrolling
   showed frames half drawn, 2026-12-21) */
static unsigned int g7l_saved[2 * G7L_PAGES];
static unsigned long g7l_mapped[2];
static int g7l_cur;
static unsigned int g7l_surf;
static struct vl_window g7l_was;

static void g7l_off(const char * why)
{
  unsigned int k;
  if (!g7l_on) return;
  wr(SPRCTL(pipe), 0);
  wr(SPRSURF(pipe), 0);
  next_frame();
  next_frame();
  for (k = 0; k < 2 * G7L_PAGES; k++) g7l_gtt[k] = g7l_saved[k];
  (void)g7l_gtt[0];
  wr(GFX_FLSH_CNTL, 1);
  (void)rd(GFX_FLSH_CNTL);
  g7l_mapped[0] = g7l_mapped[1] = 0; g7l_cur = 0; g7l_surf = 0;
  memset(&g7l_was, 0, sizeof g7l_was);
  g7l_on = 0;
  say("windows: off (%s): the sprite off\n", why);
}

static int g7l_lift(const struct vl_window * ws, int n)
{
  const struct vl_window * v;
  unsigned int surf;
  int x, y, w, h, ox = 0, oy = 0;
  if (!g7l_ok || g7l_failed) return -1;            /* (never here: off, or its check failed) */
  if (g7v_on || !ws || n < 1) { g7l_off(n ? "a video" : "none to lift"); return 0; }
  v = &ws[n - 1];                                  /* (the topmost: one sprite) */
  if ((v->phys & 4095) || (v->pitch & 63) || (unsigned long)v->pitch * (unsigned long)v->h > (unsigned long)G7L_PAGES * 4096) {
    g7l_off("a window too big"); return 0;
  }
  if (g7l_on && !memcmp(&g7l_was, v, sizeof *v)) return 1;
  x = v->x; y = v->y; w = v->w; h = v->h;
  if (x < 0) { ox = -x; w += x; x = 0; }
  if (y < 0) { oy = -y; h += y; y = 0; }
  if (x + w > g7_w) w = g7_w - x;
  if (y + h > g7_h) h = g7_h - y;
  if (w < 8 || h < 1) { g7l_off("off the screen"); return 0; }
  {                                                /* (its slot: the one mapping it, else the other) */
    int c = g7l_cur;
    if (g7l_mapped[c] != v->phys) {
      if (g7l_mapped[c ^ 1] == v->phys) c ^= 1;
      else {
        unsigned int i, t, pages = (unsigned int)(((unsigned long)v->pitch * (unsigned long)v->h + 4095) / 4096);
        c ^= 1;
        for (t = 0; t < 25 && g7l_surf && (rd(SPRSURFLIVE(pipe)) & ~0xFFFu) == (g7l_first + (unsigned)c * G7L_PAGES) * 4096u; t++)
          mynos_sleep(1000);
        for (i = 0; i < pages; i++) {
          unsigned long a = v->phys + (unsigned long)i * 4096;
          g7l_gtt[(unsigned)c * G7L_PAGES + i] = (unsigned int)(a & 0xFFFFF000u) | (unsigned int)((a >> 28) & 0xFF0) | 1;
        }
        (void)g7l_gtt[(unsigned)c * G7L_PAGES + pages - 1];
        wr(GFX_FLSH_CNTL, 1);
        (void)rd(GFX_FLSH_CNTL);
        g7l_mapped[c] = v->phys;
      }
    }
    g7l_cur = c;
    surf = (g7l_first + (unsigned)c * G7L_PAGES) * 4096u;
  }
  if (!g7l_on) wr(ERR_INT, ERR_UNDERRUN(pipe));
  wr(SPRSTRIDE(pipe), (unsigned int)v->pitch);
  wr(SPRPOS(pipe), (unsigned int)y << 16 | (unsigned int)x);
  wr(SPRSIZE(pipe), (unsigned int)(h - 1) << 16 | (unsigned int)(w - 1));
  wr(SPRSCALE(pipe), 0);
  wr(SPRKEYVAL(pipe), 0); wr(SPRKEYMSK(pipe), 0); wr(SPRKEYMAX(pipe), 0);
  wr(SPRLINOFF(pipe), (unsigned int)oy * (unsigned int)v->pitch + (unsigned int)ox * 4);
  wr(SPRTILEOFF(pipe), 0);
  wr(SPRCTL(pipe), 0x80000000u | 2u << 25 /* RGBX888 */ | 1u << 14 /* trickle feed off */ | 1u << 13 /* its gamma off */);
  wr(SPRSURF(pipe), surf);
  g7l_surf = surf;
  g7l_was = *v;
  if (!g7l_on) {
    unsigned int live, err;
    g7l_on = 1;
    next_frame();
    next_frame();
    live = rd(SPRSURFLIVE(pipe));
    err = rd(ERR_INT);
    if ((live & ~0xFFFu) != surf || (err & ERR_UNDERRUN(pipe))) {
      say("windows: the sprite not live (%08x, ours %08x; ERR_INT %08x): undone, no window on it\n", live, surf, err);
      mynos_log("displayd: Intel's sprite did not show the window right: undone\n");
      g7l_off("its check failed");
      g7l_failed = 1;
      return -1;
    }
    say("windows: the top window on the sprite (%08x): live, no underrun\n", live);
    mynos_log("displayd: the top window shown on Intel's sprite\n");
  }
  return 1;
}

static void g7v_release(void) { g7l_off("the session's end"); g7v_off("the session's end"); }

static int g7l_room(void) { return g7l_ok && !g7l_failed && !g7v_on ? 1 : 0; }
static void g7l_wait(void)
{
  int t;
  for (t = 0; t < 25 && g7l_on && g7l_surf && (rd(SPRSURFLIVE(pipe)) & ~0xFFFu) != g7l_surf; t++) mynos_sleep(1000);
}
static const struct vl_ops g7v_ops = { "Ivy Bridge's sprite", VL_YUYV, g7v_layer, g7v_commit, g7v_release, NULL, G7_KEY,
                                       NULL, NULL, g7l_lift, 1, 0, NULL, 0, g7l_room, g7l_wait };

/* whether this engine's sprite can show video layers: then vl_use */
static void g7v_init(int w, int h)
{
  unsigned int wm0 = rd(WM0_PIPE_ILK(pipe)), k;
  struct stat st;
  if (stat("/home/user/igfxvideo", &st) == 0) {
    FILE * f = fopen("/home/user/igfxvideo", "r");
    char word[16] = "";
    if (f) { if (fscanf(f, "%15s", word) != 1) word[0] = 0; fclose(f); }
    if (!strcmp(word, "off")) { say("video: off (\"off\" in /home/user/igfxvideo)\n"); return; }
  }
  {                                      /* (a displayd before, ended without taking it back: the TravelMate 2026-12-21) */
    unsigned int top = (gtt_entries - 1024 - VID_SLOTS * VID_SLOT_PAGES) & ~1023u, lo = (top - 2 * G7L_PAGES) & ~1023u;
    unsigned long long sf = rd(SPRSURF(pipe)) & ~0xFFFu;
    if ((rd(SPRCTL(pipe)) & 0x80000000u) && sf >= (unsigned long long)lo * 4096u &&
        sf < (unsigned long long)(top + VID_SLOTS * VID_SLOT_PAGES) * 4096u) {
      say("windows: the sprite left on by a displayd before (its surface %08llx, one of ours): off\n", sf);
      wr(SPRCTL(pipe), 0); wr(SPRSURF(pipe), 0);
      next_frame();
    }
  }
  if (rd(SPRCTL(pipe)) & 0x80000000u) { say("video: the sprite in use: no video layers\n"); return; }
  if (!((wm0 >> 8) & 0x3F)) { say("video: no sprite watermark (WM0 %08x): no video layers\n", wm0); return; }
  if ((rd(0x45108) | rd(0x4510C) | rd(0x45110)) & 0x80000000u) { say("video: LP watermarks on: no video layers\n"); return; }
  if (((rd(PLANE_CTL(pipe)) >> 26) & 0xF) != 6) { say("video: the primary not 32-bit XRGB (%08x): no video layers\n", rd(PLANE_CTL(pipe))); return; }
  g7v_first = (gtt_entries - 1024 - VID_SLOTS * VID_SLOT_PAGES) & ~1023u;
  g7v_gtt = mynos_mapPhysical(gtt_base + (unsigned long)g7v_first * 4, VID_SLOTS * VID_SLOT_PAGES * 4 / 4096);
  if (!g7v_gtt) { say("video: the GTT's entries not mapped: no video layers\n"); return; }
  for (k = 0; k < VID_SLOTS * VID_SLOT_PAGES; k++) g7v_saved[k] = g7v_gtt[k];
  for (k = 0; k < VID_SLOTS; k++) g7s[k].gtt = (g7v_first + k * VID_SLOT_PAGES) * 4096u;
  g7_w = w; g7_h = h;
  g7v_ok = 1;
  /* the window's slot: 2048 entries below the video's. Off until the
     owner has seen it: /home/user/igfxwindows turns it on (mynos-pw9k) */
  g7l_first = (g7v_first - 2 * G7L_PAGES) & ~1023u;
  if (stat("/home/user/igfxwindows", &st) != 0) say("windows: not on the sprite (no /home/user/igfxwindows)\n");
  else if ((g7l_gtt = mynos_mapPhysical(gtt_base + (unsigned long)g7l_first * 4, 2 * G7L_PAGES * 4 / 4096))) {
    for (k = 0; k < 2 * G7L_PAGES; k++) g7l_saved[k] = g7l_gtt[k];
    g7l_ok = 1;
    say("windows: the sprite for the top window, the GTT's entries %u-%u (two slots)\n", g7l_first, g7l_first + 2 * G7L_PAGES - 1);
  }
  vl_use(igfx_ops = &g7v_ops);
  say("video: Ivy Bridge's sprite, WM0 %08x (sprite %u), the GTT's entries %u-%u (were %08x...): video layers ready\n",
      wm0, (wm0 >> 8) & 0x3F, g7v_first, g7v_first + VID_SLOTS * VID_SLOT_PAGES - 1, g7v_saved[0]);
}

static void gen67_probe(void);

/* an Ivy Bridge's cursor and backlight, after the probe (its registers
   mapped): the pipe that shows w x h found, the GTT's last page mapped */
static void gen7_init(int w, int h)
{
  unsigned long bar0 = (pci_read32(0, 2, 0, 0x10) & ~0xFul) | (unsigned long)pci_read32(0, 2, 0, 0x14) << 32;
  unsigned int ggms = (pci_read32(0, 2, 0, 0x50) >> 8) & 3;
  int p;
  g7 = 1;
  if (!mmio) return;
  gtt_entries = ggms ? (ggms << 20) / 4 : 0;        /* (1 or 2 MB of 32-bit entries) */
  if (!gtt_entries || !(gtt_end = mynos_mapPhysical((gtt_base = bar0 + (2ul << 20)) + (unsigned long)gtt_entries * 4 - 4096, 1))) {
    say("igfx: the GTT not mapped (GGMS %u)\n", ggms);
    return;
  }
  for (p = 0; p < 3 && pipe < 0; p++) {
    unsigned int src = rd(PIPESRC(p));
    if ((rd(PIPECONF(p)) & 0x80000000u) && (rd(PLANE_CTL(p)) & 0x80000000u) &&
        (int)(src >> 16) + 1 == w && (int)(src & 0xFFFF) + 1 == h) pipe = p;
  }
  backlight_init();
  if (pipe < 0) { say("igfx: no pipe shows %dx%d\n", w, h); return; }
  cursor_init();
  g7v_init(w, h);
  mynos_log("displayd: Intel Gen7 graphics %04x, pipe %c: hardware cursor %s, backlight %s, video layers %s\n",
            device, 'A' + pipe, cur_ok ? "ready (checked at its first showing)" : "not",
            bl_pch ? "Ctrl-Alt-Up/Down" : "not", g7v_ok ? "ready (the sprite)" : "not");
}

static void gen67_probe(void)
{
  unsigned long bar0 = (pci_read32(0, 2, 0, 0x10) & ~0xFul) | (unsigned long)pci_read32(0, 2, 0, 0x14) << 32;
  unsigned int ggc = pci_read32(0, 2, 0, 0x50) & 0xFFFF;
  int p;
  trace_off = 0;
  say("igfx: 8086:%04x (Gen6/7), BAR0 %lx, aperture %08x, GMCH_CTRL %04x (GTT size field %u, stolen field %u)\n",
      device, bar0, pci_read32(0, 2, 0, 0x18), ggc, (ggc >> 8) & 3, (ggc >> 3) & 0x1F);
  if (!bar0 || !(mmio = mynos_mapPhysical(bar0, 512))) {
    say("igfx: cannot map its registers\n");
    if (trace) fclose(trace);
    trace = NULL;
    return;
  }
  for (p = 0; p < 3; p++) {
    unsigned int b = (unsigned)p * 0x1000, src = rd(0x6001C + b);
    say("pipe %c: PIPECONF %08x, %ux%u, HTOTAL %08x VTOTAL %08x; primary: DSPCNTR %08x LINOFF %08x STRIDE %08x SURF %08x TILEOFF %08x; "
        "cursor: CNTR %08x BASE %08x POS %08x\n",
        'A' + p, rd(0x70008 + b), (src >> 16) + 1, (src & 0xFFFF) + 1, rd(0x60000 + b), rd(0x6000C + b),
        rd(0x70180 + b), rd(0x70184 + b), rd(0x70188 + b), rd(0x7019C + b), rd(0x701A4 + b),
        rd(0x70080 + b), rd(0x70084 + b), rd(0x70088 + b));
    say("pipe %c: sprite: CTL %08x LINOFF %08x STRIDE %08x POS %08x SIZE %08x KEYVAL %08x KEYMSK %08x SURF %08x KEYMAX %08x TILEOFF %08x SCALE %08x\n",
        'A' + p, rd(0x70280 + b), rd(0x70284 + b), rd(0x70288 + b), rd(0x7028C + b), rd(0x70290 + b),
        rd(0x70294 + b), rd(0x70298 + b), rd(0x7029C + b), rd(0x702A0 + b), rd(0x702A4 + b), rd(0x70304 + b));
  }
  say("watermarks: WM0 A %08x B %08x C %08x; LP1 %08x LP2 %08x LP3 %08x; sprite LP1 %08x LP2 %08x LP3 %08x; MISC %08x; DISP_ARB_CTL %08x %08x\n",
      rd(0x45100), rd(0x45104), rd(0x45200), rd(0x45108), rd(0x4510C), rd(0x45110),
      rd(0x45120), rd(0x45124), rd(0x45128), rd(0x45260), rd(0x45000), rd(0x45004));
  say("interrupts: DEIIR %08x DEIMR %08x DEIER %08x; ERR_INT %08x; GEN7_ERR_INT? %08x\n",
      rd(0x44008), rd(0x44004), rd(0x4400C), rd(0x44040), rd(0x44044));
  say("eDP (port A) %08x; panel power %08x/%08x; PWM: CPU %08x %08x, PCH %08x %08x; HSW power well %08x\n",
      rd(0x64000), rd(0xC7200), rd(0xC7204), rd(0x48250), rd(0x48254), rd(0xC8250), rd(0xC8254), rd(0x45404));
  /* the screen's surface in the GTT: its first page's entry (32 bits:
     the address's 31:12 and 39:32 in 11:4, valid bit 0) */
  for (p = 0; p < 3; p++) {
    unsigned int surf = rd(0x7019C + (unsigned)p * 0x1000), ent = surf >> 12;
    volatile unsigned int * g;
    if (!(rd(0x70180 + (unsigned)p * 0x1000) & 0x80000000u)) continue;
    g = mynos_mapPhysical(bar0 + (2ul << 20) + (unsigned long)(ent * 4 & ~4095u), 1);
    if (g) say("pipe %c: its surface %08x: GTT entry %u = %08x (next %08x)\n", 'A' + p, surf, ent,
               g[(ent * 4 & 4095) / 4], g[((ent * 4 & 4095) / 4 + 1) & 1023]);
  }
}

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
  if (gen67(device)) {
    gen67_probe();
    if ((device & 0xFFF0) == 0x0150 || (device & 0xFFF0) == 0x0160) {   /* Ivy Bridge's (015x, 016x) */
      gen7_init(w, h);
      return 0;
    }
    mynos_log("displayd: Intel graphics %04x (Sandy Bridge or Haswell): traced, the firmware's framebuffer only\n", device);
    return -1;
  }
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
      !(gtt_end = mynos_mapPhysical((gtt_base = bar0 + (8ul << 20)) + (unsigned long)gtt_entries * 8 - 4096, 1))) {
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
  vid_init(w, h);
  mynos_log("displayd: Intel Gen9 graphics %04x, pipe %c: hardware cursor %s, backlight %s\n",
            device, 'A' + pipe, cur_ok ? "ready (checked at its first showing)" : "not",
            bl_ctl >= 0 || bl_pch ? "Ctrl-Alt-Up/Down" : "not");
  return 0;
}

#else   /* no Intel graphics but on a PC */

int igfx_flip_init(unsigned int * fb, int fbw, int h) { (void)fb; (void)fbw; (void)h; return -1; }
unsigned int * igfx_flip_target(int * full) { (void)full; return 0; }
void igfx_flip_commit(void) { }
void igfx_flip_hold(int on) { (void)on; }
int igfx_flipping(void) { return 0; }
void igfx_backlight_dark(int on) { (void)on; }
void igfx_session(void) { }

int igfx_init(int w, int h) { (void)w; (void)h; return -1; }
int igfx_cursor_live(void) { return 0; }
void igfx_cursor(int x, int y, int kind, const char * const * rows, int pw, int ph)
{ (void)x; (void)y; (void)kind; (void)rows; (void)pw; (void)ph; }
void igfx_cursor_hide(void) { }
int igfx_backlight(int step) { (void)step; return -1; }

#endif
