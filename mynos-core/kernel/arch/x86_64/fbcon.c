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
 * The text console on a PC's framebuffer (mynos-gx3x.1): under UEFI there
 * is no VGA text, only the framebuffer the firmware set (GOP), which GRUB
 * hands over (Multiboot2: boot.c). As on a Raspberry Pi
 * (arch/aarch64/fbcon.c): the kernel's terminal (video.c) writes its cells
 * (a character, an attribute) in RAM here, not at 0xB8000, and after each
 * change those that changed are drawn, with Terminus's 8x16 glyphs
 * (third_party/fonts: font.asm), in VGA's 16 colours. The mode is the
 * firmware's, fixed (1920 x 1080 on a laptop): the 80 x 25 cells are drawn
 * as large as a whole factor lets them, in the middle.
 *
 * The graphical session (displayd) takes the screen with native call 104,
 * as on the Pi: op 3, its size; op 0, the screen at that size (its address,
 * size, pitch), the console no more drawn; op 1, back to the console; op
 * 2, whether there is one.
 */

#include "global.h"
#include "paging.h"
#include "video.h"
#include "kutils.h"
#include "process.h"
#include "mynos.h"
#include "mem/mem.h"
#include "boot.h"

ulong32_t video_glyph_char(unsigned char slot);

#define TEXT_W (COLUMNS * 8)
#define TEXT_H (ROWS * 16)

/* video.c's cells: VGA's text memory, or here (a framebuffer) */
unsigned long video_base = BOOT_VA(0xB8000);
static unsigned char cells[ROWS * COLUMNS * 2];

extern const unsigned char font_psf[], font_psf_end[];
static unsigned char glyphs[256][16];

static volatile uint8_t * fb;           /* NULL: no screen */
static uint32_t fb_w, fb_h, fb_pitch;   /* (the pitch in bytes) */
static uint32_t fb_bytes;               /* a pixel's: 4, or 3 (24 bits: OVMF's
                                           mode for QEMU's standard VGA) */

/* a pixel at p: 32 or 24 bits */
static inline void put(volatile uint8_t * p, uint32_t v)
{
  if (fb_bytes == 4) *(volatile uint32_t *)p = v;
  else { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); }
}
static uint32_t scale, left, top;       /* the text's size and place */
static int text_on = 0;                 /* the console is drawn */
static unsigned short shadow[ROWS * COLUMNS];
static int shadow_ok = 0;
static int cur_r = ROWS, cur_c = 0;     /* the cursor drawn */
static uint32_t palette[16];
static int fb_said;                     /* 1: not usable; 2: used (fb_say) */

static const uint32_t vga_rgb[16] = {
  0x000000, 0x0000AA, 0x00AA00, 0x00AAAA, 0xAA0000, 0xAA00AA, 0xAA5500, 0xAAAAAA,
  0x555555, 0x5555FF, 0x55FF55, 0x55FFFF, 0xFF5555, 0xFF55FF, 0xFFFF55, 0xFFFFFF
};

/* 0xRRGGBB as the framebuffer has its colours */
static uint32_t pixel(uint32_t rgb)
{
  const struct x86_boot_fb * f = &x86_boot_fb;
  return ((rgb >> 16) & 0xFF) << f->red_pos | ((rgb >> 8) & 0xFF) << f->green_pos |
         (rgb & 0xFF) << f->blue_pos;
}

static void fill(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t v)
{
  volatile uint8_t * p = fb + y * fb_pitch + x * fb_bytes;
  uint32_t i, j;
  for (j = 0; j < h; j++, p += fb_pitch)
    for (i = 0; i < w; i++) put(p + i * fb_bytes, v);
}

static void draw_cell(int r, int c, unsigned short v)
{
  const unsigned char * g = glyphs[v & 0xFF];
  uint32_t fg = palette[(v >> 8) & 15], bg = palette[(v >> 12) & 7];
  volatile uint8_t * row = fb + (top + (uint32_t)r * 16 * scale) * fb_pitch +
                           (left + (uint32_t)c * 8 * scale) * fb_bytes;
  uint32_t y, x, k;
  for (y = 0; y < 16; y++) {
    unsigned char bits = g[y];
    for (k = 0; k < scale; k++, row += fb_pitch)
      for (x = 0; x < 8 * scale; x++)
        put(row + x * fb_bytes, (bits & (0x80 >> (x / scale))) ? fg : bg);
  }
}

static void draw_cursor(int r, int c, unsigned short v)
{
  fill(left + (uint32_t)c * 8 * scale, top + ((uint32_t)r * 16 + 14) * scale,
       8 * scale, 2 * scale, palette[(v >> 8) & 15]);
}

/* after a change of the cells (video.c): those that changed, drawn; the
   cursor (at row, col; row ROWS: none) */
void arch_text_sync(const unsigned char * c, int row, int col)
{
  int i;
  if (!fb || !text_on) return;
  for (i = 0; i < ROWS * COLUMNS; i++) {
    unsigned short v = c[2 * i] | (unsigned short)c[2 * i + 1] << 8;
    if (!shadow_ok || v != shadow[i] ||
        (i == cur_r * COLUMNS + cur_c && (row != cur_r || col != cur_c))) {
      shadow[i] = v;
      draw_cell(i / COLUMNS, i % COLUMNS, v);
      if (i == cur_r * COLUMNS + cur_c) cur_r = ROWS;   /* drawn over */
    }
  }
  shadow_ok = 1;
  if (row < ROWS && col < COLUMNS && (row != cur_r || col != cur_c))
    draw_cursor(row, col, shadow[row * COLUMNS + col]);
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
    kbzero(glyphs[s], 16);
    if (s == 0 || s == ' ') continue;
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

/* the whole screen black, the text drawn again at the next change */
static void text_again(void)
{
  fill(0, 0, fb_w, fb_h, palette[0]);
  shadow_ok = 0;
  cur_r = ROWS;
  text_on = 1;
}

/* A framebuffer past the first 4 GB (an Alder Lake's graphics have their
   window at 256 GB, where its firmware puts it: mynos-cdeq): the direct
   map's gigabytes that hold it made here, in the boot's tables, which
   mm.c keeps; 2 MB pages, as start.asm's for the first four. The page
   directories, two at most (a framebuffer across two gigabytes) */
static uint64_t high_pd[2][512] __attribute__((aligned(4096)));
#define DIRECT_MAP_GB 512                   /* (one PDPT) */
static uint64_t * pd_entry(paddr_t a)
{
  extern uint64_t boot_pd_high[];           /* start.asm's: the first 4 GB */
  extern char boot_pml4[];
  static paddr_t gb[2];
  uint64_t * pml4 = (uint64_t *)boot_pml4, * pdpt;
  int i, k;
  if (a < (4ULL << 30)) return &boot_pd_high[a >> 21];
  for (i = 0; i < 2 && gb[i] && gb[i] != a >> 30; i++) ;
  if (i == 2) return NULL;
  if (!gb[i]) {
    gb[i] = a >> 30;
    for (k = 0; k < 512; k++) high_pd[i][k] = (gb[i] << 30) + ((paddr_t)k << 21) + 0x83;   /* present, written, 2 MB */
    pdpt = PHYS_TO_VIRT(pml4[256] & 0x000FFFFFFFFFF000ULL);
    pdpt[gb[i]] = (uint64_t)BOOT_PA(high_pd[i]) | 3;
  }
  return &high_pd[i][(a >> 21) & 511];
}

/* at boot (boot.c), before the first message: the text on the
   firmware's framebuffer, if Multiboot2 gave one we can draw (32 or 24
   bits a pixel, RGB, within what the direct map can reach, 512 GB) */
void x86_fb_text_init(void)
{
  const struct x86_boot_fb * f = &x86_boot_fb;
  int i;
  if (!f->addr) return;
  if (f->type != 1 || (f->bpp != 32 && f->bpp != 24) || f->width < TEXT_W || f->height < TEXT_H ||
      f->addr + (paddr_t)f->pitch * f->height > ((paddr_t)DIRECT_MAP_GB << 30)) {
    fb_said = 1;                            /* (said at the first message) */
    return;
  }
  fb = PHYS_TO_VIRT(f->addr);
  fb_w = f->width;
  fb_h = f->height;
  fb_pitch = f->pitch;
  fb_bytes = f->bpp / 8;
  scale = fb_w / TEXT_W < fb_h / TEXT_H ? fb_w / TEXT_W : fb_h / TEXT_H;
  left = (fb_w - TEXT_W * scale) / 2;
  top = (fb_h - TEXT_H * scale) / 2;
  for (i = 0; i < 16; i++) palette[i] = pixel(vga_rgb[i]);
  /* the direct map's 2 MB pages over it, made if it has none there;
     write-combining (PWT: the PAT's entry 1, gdt.c, from
     arch_init_kernel_space on) where they hold no RAM (a GPU's window;
     not QEMU's ramfb, in RAM) */
  {
    paddr_t a = f->addr & ~0x1FFFFFULL, end = f->addr + (paddr_t)f->pitch * f->height;
    int wc = x86_64_device_phys_ok(a, (uint32_t)(((end + 0x1FFFFF) & ~0x1FFFFFULL) - a) >> 12);
    for (; a < end; a += 0x200000) {
      uint64_t * e = pd_entry(a);
      if (wc && e) *e |= 8;
      __asm__ volatile ("invlpg (%0)" : : "r"(PHYS_TO_VIRT(a)) : "memory");
    }
  }
  glyphs_init();
  video_base = (unsigned long)cells;
  text_again();
  fb_said = 2;
}

/* the firmware's framebuffer, said in the log (main.c, after the
   welcome: before, nothing is written): its size, place and format, and
   whether the console is on it */
void x86_fb_say(void)
{
  const struct x86_boot_fb * f = &x86_boot_fb;
  if (!fb_said) return;
  printk("Screen: the firmware's framebuffer, ");
  print_uint(f->width); printk("x"); print_uint(f->height);
  printk(", "); print_uint(f->bpp); printk(" bits, type "); print_uint(f->type);
  printk(", pitch "); print_uint(f->pitch); printk(", at ");
  if (f->addr >> 32) { print_uint_hex((uint32_t)(f->addr >> 32)); printk(":"); }
  print_uint_hex((uint32_t)f->addr);
  printk(fb_said == 2 ? ": the console on it\n" : ": not usable here\n");
}

/* native call 104 (displayd, the io privilege): op 3, the screen's size
   (width, height, pitch in bytes) in out[0..2]; op 0, the screen at
   w x h (its own size only: the firmware's mode is fixed): its address,
   size and pitch in out[0..2], the console no more drawn; op 1, the
   screen back to the console; op 2, 0 if there is a screen */
long x86_fb_call(long op, long w, long h, unsigned long * out)
{
  if (!(processTable[currProcess]->privileges & MYNOS_PRIV_IO)) return MYNOS_ERR_DENY;
  if (op == 2) return fb && fb_bytes == 4 ? 0 : MYNOS_ERR_INVALID;   /* (displayd: 32 bits) */
  if (!fb) return MYNOS_ERR_INVALID;
  if (op == 3 || op == 0) {
    if (!__mem_userArea(out, 3 * sizeof *out)) return MYNOS_ERR_INVALID;
    if (op == 3) {
      out[0] = fb_w;
      out[1] = fb_h;
      out[2] = fb_pitch;
      return 0;
    }
    if ((uint32_t)w != fb_w || (uint32_t)h != fb_h) return MYNOS_ERR_INVALID;
    text_on = 0;
    out[0] = x86_boot_fb.addr;
    out[1] = (unsigned long)fb_pitch * fb_h;
    out[2] = fb_pitch;
    return 0;
  }
  if (op == 1) {
    text_again();
    arch_text_sync(cells, ROWS, 0);
    return 0;
  }
  return MYNOS_ERR_INVALID;
}
