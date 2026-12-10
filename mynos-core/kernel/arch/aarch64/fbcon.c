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
 * The text console on a Raspberry Pi's screen (MYNOS_RASPI, btq.7): no
 * text mode there, only a framebuffer, which the VideoCore's firmware
 * gives through the mailbox (raspi.c). The kernel's terminal (video.c)
 * writes its cells (a character, an attribute: VGA's text memory, in
 * RAM) as on the PC; after each change (video.c's cursor update) the
 * cells that changed are drawn here, with Terminus's 8x16 glyphs
 * (third_party/fonts, in the kernel's image: font.S), each slot's
 * glyph the character video.c gives it, in VGA's 16 colours. The text
 * screen is 640 x 400 pixels, 80 x 25 cells: the firmware scales it to
 * the display. A Pi 5's firmware stretches it over the whole display (a
 * 16:9 screen's text squashed): there the framebuffer is the display's
 * own size and the text is drawn scaled by a whole number, centred.
 *
 * The graphical session (displayd) asks for the screen with native call
 * 104: a framebuffer of its size, whose address it maps; meanwhile the
 * text is kept in the cells, not drawn, and drawn again when it gives
 * the screen back.
 */

#ifdef MYNOS_RASPI

#include "global.h"
#include "layout.h"
#include "video.h"
#include "kutils.h"
#include "process.h"
#include "mynos.h"
#include "mem/mem.h"

int raspi_mbox(volatile uint32_t * buf);
ulong32_t video_glyph_char(unsigned char slot);

#define TEXT_W (COLUMNS * 8)
#define TEXT_H (ROWS * 16)

extern const unsigned char font_psf[], font_psf_end[];
static unsigned char glyphs[256][16];

static volatile uint32_t * fb;          /* NULL: no screen */
static uint32_t fb_w, fb_h, fb_pitch;   /* (the pitch in pixels) */
static paddr_t fb_phys;
static uint32_t fb_bytes;
static int text_on = 0;                 /* the console is drawn */
static unsigned short shadow[ROWS * COLUMNS];
static int shadow_ok = 0;
static int cur_r = ROWS, cur_c = 0;     /* the cursor drawn */
static uint32_t scale = 1, off_x, off_y;  /* the text's (a Pi 5's: the display's size) */
static uint32_t bpp = 32, org;            /* a Pi 5's firmware's own buffer: its depth (32
                                             or 16), the pixel the display shows first */
static uint32_t virt_w, virt_h, virt_x, virt_y;   /* (said on the screen: fb_note) */

/* pixel i of the buffer, 0x00RRGGBB (16 bits: RGB 565) */
static inline void put_px(uint32_t i, uint32_t rgb)
{
  if (bpp == 32) fb[i] = rgb;
  else ((volatile uint16_t *)fb)[i] =
         (uint16_t)(((rgb >> 8) & 0xF800) | ((rgb >> 5) & 0x07E0) | ((rgb >> 3) & 0x1F));
}
extern int raspi_pi5;

static const uint32_t palette[16] = {
  0x000000, 0x0000AA, 0x00AA00, 0x00AAAA, 0xAA0000, 0xAA00AA, 0xAA5500, 0xAAAAAA,
  0x555555, 0x5555FF, 0x55FF55, 0x55FFFF, 0xFF5555, 0xFF55FF, 0xFFFF55, 0xFFFFFF
};

static volatile uint32_t mb[64] __attribute__((aligned(16)));

/* a framebuffer of w x h, 32 bits a pixel (0x00RRGGBB): 0 if given */
static int fb_set(uint32_t w, uint32_t h)
{
  int i = 0;
  mb[i++] = 0;                    /* the size, below */
  mb[i++] = 0;
  mb[i++] = 0x48003; mb[i++] = 8; mb[i++] = 0; mb[i++] = w; mb[i++] = h;  /* physical */
  mb[i++] = 0x48004; mb[i++] = 8; mb[i++] = 0; mb[i++] = w; mb[i++] = h;  /* virtual */
  mb[i++] = 0x48009; mb[i++] = 8; mb[i++] = 0; mb[i++] = 0; mb[i++] = 0;  /* offset */
  mb[i++] = 0x48005; mb[i++] = 4; mb[i++] = 0; mb[i++] = 32;             /* depth */
  mb[i++] = 0x48006; mb[i++] = 4; mb[i++] = 0; mb[i++] = 0;              /* BGR in memory */
  mb[i++] = 0x40001; mb[i++] = 8; mb[i++] = 0; mb[i++] = 4096; mb[i++] = 0;  /* allocate */
  mb[i++] = 0x40008; mb[i++] = 4; mb[i++] = 0; mb[i++] = 0;              /* pitch */
  mb[i++] = 0;
  mb[0] = i * 4;
  if (raspi_mbox(mb) != 0) return -1;
  /* the answers: the size (5, 6), the depth (20), the buffer (28, 29),
     the pitch (33) */
  if (mb[28] == 0 || mb[20] != 32) return -1;
  fb_w = mb[5];
  fb_h = mb[6];
  fb_phys = mb[28] & 0x3FFFFFFF;          /* a bus address: the ARM's */
  fb_bytes = mb[29];
  fb_pitch = mb[33] / 4;
  fb = DEVICE(fb_phys);
  return 0;
}

/* a glyph at pixel (px, py) of the text's place, scaled */
static void draw_glyph(uint32_t px, uint32_t py, const unsigned char * g, uint32_t fg,
                       uint32_t bg, uint32_t sc)
{
  uint32_t i = org + py * fb_pitch + px, y, x;
  for (y = 0; y < 16 * sc; y++, i += fb_pitch) {
    unsigned char bits = g[y / sc];
    for (x = 0; x < 8 * sc; x++) put_px(i + x, (bits & (0x80 >> (x / sc))) ? fg : bg);
  }
}

static void draw_cell(int r, int c, unsigned short v)
{
  draw_glyph(off_x + (uint32_t)c * 8 * scale, off_y + (uint32_t)r * 16 * scale,
             glyphs[v & 0xFF], palette[(v >> 8) & 15], palette[(v >> 12) & 7], scale);
}

static void draw_cursor(int r, int c, unsigned short v)
{
  uint32_t fg = palette[(v >> 8) & 15];
  uint32_t i = org + (off_y + ((uint32_t)r * 16 + 14) * scale) * fb_pitch +
               off_x + (uint32_t)c * 8 * scale, y, x;
  for (y = 0; y < 2 * scale; y++, i += fb_pitch)
    for (x = 0; x < 8 * scale; x++) put_px(i + x, fg);
}

/* after a change of the cells (video.c): those that changed, drawn; the
   cursor (at row, col; row ROWS: none) */
void arch_text_sync(const unsigned char * cells, int row, int col)
{
  int i;
  if (!fb || !text_on) return;
  for (i = 0; i < ROWS * COLUMNS; i++) {
    unsigned short v = cells[2 * i] | (unsigned short)cells[2 * i + 1] << 8;
    if (!shadow_ok || v != shadow[i] ||
        (i == cur_r * COLUMNS + cur_c && (row != cur_r || col != cur_c))) {
      shadow[i] = v;
      draw_cell(i / COLUMNS, i % COLUMNS, v);
      if (i == cur_r * COLUMNS + cur_c) cur_r = ROWS;   /* drawn over */
    }
  }
  shadow_ok = 1;
  if (row < ROWS && col < COLUMNS && (row != cur_r || col != cur_c)) {
    draw_cursor(row, col, shadow[row * COLUMNS + col]);
  }
  cur_r = row;
  cur_c = col;
}

/* the glyphs of the 256 slots, from the PSF's Unicode table */
static void glyphs_init(void)
{
  const unsigned char * f = font_psf;
  unsigned int n = (f[2] & 1) ? 512 : 256, size = f[3], g, s;
  const unsigned char * table = f + 4 + n * size;
  for (s = 0; s < 256; s++) {
    ulong32_t u = video_glyph_char((unsigned char)s);
    const unsigned char * t = table;
    if (s == 0 || s == ' ') { kbzero(glyphs[s], 16); continue; }
    kbzero(glyphs[s], 16);
    for (g = 0; g < n && t + 1 < font_psf_end; g++) {
      int found = 0;
      for (;;) {
        unsigned int v = t[0] | t[1] << 8;
        t += 2;
        if (v == 0xFFFF) break;
        if (v == u) found = 1;
      }
      if (found) {
        int y;
        for (y = 0; y < 16 && y < (int)size; y++) glyphs[s][y] = f[4 + g * size + y];
        break;
      }
    }
  }
}

/* the screen's memory: a program may map it (raspi.c's
   raspi_device_ok, a Pi 5's: of what is below 1 GB, only this) */
int raspi_fb_holds(unsigned long p, unsigned long end)
{
  return fb && p >= (fb_phys & ~0xFFFUL) && end <= fb_phys + fb_bytes + 0xFFF;
}

/* the display's size (the firmware's physical one): 0 if not said */
static int display_size(uint32_t * w, uint32_t * h)
{
  mb[0] = 8 * 4;
  mb[1] = 0;
  mb[2] = 0x40003; mb[3] = 8; mb[4] = 0; mb[5] = 0; mb[6] = 0;
  mb[7] = 0;
  if (raspi_mbox(mb) != 0 || mb[5] < TEXT_W || mb[6] < TEXT_H) return -1;
  *w = mb[5];
  *h = mb[6];
  return 0;
}

/* a Pi 5's: the buffer the firmware already shows (its boot screen's),
   as it is: nothing set, its size, depth, pitch and offset asked. 0 if
   usable */
static int fb_get(void)
{
  int i = 0;
  mb[i++] = 0;
  mb[i++] = 0;
  mb[i++] = 0x40001; mb[i++] = 8; mb[i++] = 0; mb[i++] = 4096; mb[i++] = 0;  /* 5, 6 */
  mb[i++] = 0x40003; mb[i++] = 8; mb[i++] = 0; mb[i++] = 0; mb[i++] = 0;     /* 10, 11 */
  mb[i++] = 0x40004; mb[i++] = 8; mb[i++] = 0; mb[i++] = 0; mb[i++] = 0;     /* 15, 16 */
  mb[i++] = 0x40009; mb[i++] = 8; mb[i++] = 0; mb[i++] = 0; mb[i++] = 0;     /* 20, 21 */
  mb[i++] = 0x40005; mb[i++] = 4; mb[i++] = 0; mb[i++] = 0;                 /* 25 */
  mb[i++] = 0x40008; mb[i++] = 4; mb[i++] = 0; mb[i++] = 0;                 /* 29 */
  mb[i++] = 0;
  mb[0] = i * 4;
  if (raspi_mbox(mb) != 0 || mb[5] == 0 || (mb[25] != 32 && mb[25] != 16) || mb[29] == 0 ||
      mb[10] < TEXT_W || mb[11] < TEXT_H)
    return -1;
  bpp = mb[25];
  fb_w = mb[10];
  fb_h = mb[11];
  virt_w = mb[15]; virt_h = mb[16]; virt_x = mb[20]; virt_y = mb[21];
  fb_phys = mb[5] & 0x3FFFFFFF;
  fb_bytes = mb[6];
  fb_pitch = mb[29] / (bpp / 8);
  org = virt_y * fb_pitch + virt_x;
  fb = DEVICE(fb_phys);
  return 0;
}

/* the screen's numbers in its top left corner, outside the text (a
   board without its serial port: a photo shows them) */
static void fb_note(void)
{
  char t[96];
  int n = 0, k;
  uint32_t v[9] = { fb_w, fb_h, fb_pitch, bpp, virt_w, virt_h, virt_x, virt_y, scale };
  const char * lab[9] = { "fb ", "x", " pitch ", " bpp ", " virt ", "x", " at ", ",", " text x" };
  for (k = 0; k < 9; k++) {
    const char * l = lab[k];
    char d[12];
    int m = 0;
    uint32_t x = v[k];
    while (*l) t[n++] = *l++;
    do { d[m++] = (char)('0' + x % 10); x /= 10; } while (x);
    while (m) t[n++] = d[--m];
  }
  for (k = 0; k < n && (uint32_t)(k + 1) * 8 < fb_w; k++)
    draw_glyph((uint32_t)k * 8, 0, glyphs[(unsigned char)t[k]], 0xAAAAAA, 0, 1);
}

/* the text screen: 640 x 400 (the firmware scales it); a Pi 5's the
   display's size, the text scaled by a whole number and centred, the
   rest black. 0 if given */
static int text_screen(void)
{
  uint32_t w, h, y, x;
  scale = 1; off_x = off_y = 0; bpp = 32; org = 0;
  if (raspi_pi5 && (fb_get() == 0 ||
                    (display_size(&w, &h) == 0 && fb_set(w, h) == 0)) &&
      fb_w >= TEXT_W && fb_h >= TEXT_H) {
    scale = fb_w / TEXT_W < fb_h / TEXT_H ? fb_w / TEXT_W : fb_h / TEXT_H;
    off_x = (fb_w - TEXT_W * scale) / 2;
    off_y = (fb_h - TEXT_H * scale) / 2;
    for (y = 0; y < fb_h; y++)
      for (x = 0; x < fb_w; x++) put_px(org + y * fb_pitch + x, 0);
    if (off_y >= 16) fb_note();
    return 0;
  }
  return fb_set(TEXT_W, TEXT_H);
}

/* a line of text pinned in the screen's top border, under fb_note's
   (line k, from 1), where the console's scrolling does not reach (a Pi
   5's: a board without its serial port, its findings for a photo) */
void raspi_fb_pin(int k, const char * s)
{
  int n;
  if (!fb || !raspi_pi5 || off_y < 16 * (uint32_t)(k + 1)) return;
  for (n = 0; s[n] && (uint32_t)(n + 1) * 8 < fb_w; n++)
    draw_glyph((uint32_t)n * 8, 16 * (uint32_t)k, glyphs[(unsigned char)s[n]], 0xAAAAAA, 0, 1);
}

/* at boot, once printk is there (raspi.c's init_pics): the screen the
   firmware gave, for a photo of a board without its serial port */
void raspi_fb_report(void)
{
  if (!fb) { printk("screen: none\n"); return; }
  printk("screen: ");
  print_uint(fb_w); printk(" x "); print_uint(fb_h);
  printk(", pitch "); print_uint(fb_pitch);
  printk(", text x"); print_uint(scale);
  printk(" at "); print_uint(off_x); printk(","); print_uint(off_y);
  printk("\n");
}

/* at boot (dtb.c): the text screen, if the firmware gives one */
void raspi_fb_init(void)
{
  glyphs_init();
  if (text_screen() == 0) text_on = 1;
}

/* native call 104 (displayd, the io privilege): op 0, the screen for
   the graphical session at w x h: its address, size and pitch (bytes)
   in out[0..2] (a user's three longs), the console no more drawn; op 1,
   the screen back to the console, drawn again; op 2, 0 if there is a
   screen */
long raspi_fb_call(long op, long w, long h, unsigned long * out)
{
  if (!(processTable[currProcess]->privileges & MYNOS_PRIV_IO)) return MYNOS_ERR_DENY;
  if (op == 0) {
    if (w <= 0 || h <= 0 || w > 4096 || h > 4096) return MYNOS_ERR_INVALID;
    if (!__mem_userArea(out, 3 * sizeof *out)) return MYNOS_ERR_INVALID;
    text_on = 0;
    if (fb_set((uint32_t)w, (uint32_t)h) != 0) {
      if (text_screen() == 0) { text_on = 1; shadow_ok = 0; }
      return MYNOS_ERR_INVALID;
    }
    out[0] = fb_phys;
    out[1] = fb_bytes;
    out[2] = fb_pitch * 4;
    return 0;
  }
  if (op == 2) return fb ? 0 : MYNOS_ERR_INVALID;     /* is there a screen */
  if (op == 1) {
    if (text_screen() != 0) return MYNOS_ERR_INVALID;
    text_on = 1;
    shadow_ok = 0;
    cur_r = ROWS;
    return 0;
  }
  return MYNOS_ERR_INVALID;
}

#endif
