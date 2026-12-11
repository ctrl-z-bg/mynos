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
 * The text console on a PC's framebuffer, for the i386 (mynos-gx3x.11): an
 * old PC with a BIOS (the owner's Samsung N510: an Atom N270, NVIDIA's
 * ION), where GRUB sets a VBE mode (Multiboot 1's video request,
 * start.asm) so that the graphical session has a screen; VGA's text is
 * then gone. As x86-64's under UEFI (arch/x86_64/fbcon.c, which this
 * follows): video.c's cells in RAM, drawn after each change with
 * Terminus's 8x16 glyphs (font.asm, x86-64's) in VGA's 16 colours, as
 * large as a whole factor lets them, in the middle; native call 104 gives
 * the screen to displayd.
 *
 * Where it is mapped: the i386 kernel's gigabyte is RAM, mapped one to
 * one; its last page directory entry stays empty (arch_init_kernel_space,
 * mynos-vm8), and every process copies the kernel's entries. Here that
 * entry gets a page table of the kernel's own (its pages the supervisor's
 * only) for the framebuffer, at boot, before any process: a window of 4
 * MB (1024 x 600 x 4 bytes: the N510's; a bigger screen stays in text).
 * Write-combining by the PAT (entry 1, chosen by PWT), as on x86-64, if
 * the processor has a PAT.
 */

#include "global.h"
#include "paging.h"
#include "video.h"
#include "kutils.h"
#include "process.h"
#include "mynos.h"
#include "mem/mem.h"
#include "mem/physicalmem.h"
#include "multiboot.h"

ulong32_t video_glyph_char(unsigned char slot);
extern int _asm_last_kernel_page_dir_entry_used;

#define TEXT_W (COLUMNS * 8)
#define TEXT_H (ROWS * 16)
#define PWT    (1u << 3)

/* video.c's cells: VGA's text memory, or here (a framebuffer) */
unsigned long video_base = 0xB8000;
static unsigned char cells[ROWS * COLUMNS * 2];

extern const unsigned char font_psf[], font_psf_end[];
static unsigned char glyphs[256][16];

/* Multiboot 1's framebuffer (its information's flags bit 12) */
static struct {
  uint32_t addr, pitch, width, height;
  uint8_t bpp, type, red_pos, green_pos, blue_pos;
} boot_fb;

static volatile uint8_t * fb;           /* NULL: no screen */
static uint32_t fb_w, fb_h, fb_pitch, fb_bytes;
static uint32_t scale, left, top;
static int text_on = 0;
static unsigned short shadow[ROWS * COLUMNS];
static int shadow_ok = 0;
static int cur_r = ROWS, cur_c = 0;
static uint32_t palette[16];
static int fb_said;                     /* 1: not usable; 2: used */
static int pat;                         /* the PAT set: PWT is write-combining */

static const uint32_t vga_rgb[16] = {
  0x000000, 0x0000AA, 0x00AA00, 0x00AAAA, 0xAA0000, 0xAA00AA, 0xAA5500, 0xAAAAAA,
  0x555555, 0x5555FF, 0x55FF55, 0x55FFFF, 0xFF5555, 0xFF55FF, 0xFFFF55, 0xFFFFFF
};

static inline void put(volatile uint8_t * p, uint32_t v)
{
  if (fb_bytes == 4) *(volatile uint32_t *)p = v;
  else { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); }
}

static uint32_t pixel(uint32_t rgb)
{
  return ((rgb >> 16) & 0xFF) << boot_fb.red_pos | ((rgb >> 8) & 0xFF) << boot_fb.green_pos |
         (rgb & 0xFF) << boot_fb.blue_pos;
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
      if (i == cur_r * COLUMNS + cur_c) cur_r = ROWS;
    }
  }
  shadow_ok = 1;
  if (row < ROWS && col < COLUMNS && (row != cur_r || col != cur_c))
    draw_cursor(row, col, shadow[row * COLUMNS + col]);
  cur_r = row;
  cur_c = col;
}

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

static void text_again(void)
{
  fill(0, 0, fb_w, fb_h, palette[0]);
  shadow_ok = 0;
  cur_r = ROWS;
  text_on = 1;
}

/* the PAT's entry 1 write-combining (as x86-64's: 06 01 07 00, 06 04 07
   00), if the processor has a PAT (CPUID 1, EDX bit 16) */
static void pat_init(void)
{
  uint32_t a = 1, b, c = 0, d, cr3;
  __asm__ volatile ("cpuid" : "+a"(a), "=b"(b), "+c"(c), "=d"(d));
  if (!(d & (1u << 16))) return;
  __asm__ volatile ("wrmsr" : : "c"(0x277), "a"(0x00070106u), "d"(0x00070406u));
  __asm__ volatile ("movl %%cr3, %0; movl %0, %%cr3" : "=r"(cr3) : : "memory");
  pat = 1;
}

/* at boot, before the first message (main.c): Multiboot 1's framebuffer,
   if GRUB set one we can draw (RGB, 32 or 24 bits, within the window):
   the cells in RAM from now on (drawn once it is mapped) */
void i386_fb_early(const void * info)
{
  const uint8_t * mbi = info;
  uint32_t flags = *(const uint32_t *)mbi;
  if (!(flags & (1u << 12))) return;
  boot_fb.addr = *(const uint32_t *)(mbi + 88);
  if (*(const uint32_t *)(mbi + 92)) return;          /* above 4 GB: not here */
  boot_fb.pitch = *(const uint32_t *)(mbi + 96);
  boot_fb.width = *(const uint32_t *)(mbi + 100);
  boot_fb.height = *(const uint32_t *)(mbi + 104);
  boot_fb.bpp = mbi[108];
  boot_fb.type = mbi[109];
  /* (the colours' fields: a union with a 32-bit member, at 112, not 110:
     read at 110 the kernel's green was red) */
  boot_fb.red_pos = mbi[112];
  boot_fb.green_pos = mbi[114];
  boot_fb.blue_pos = mbi[116];
  if (boot_fb.type != 1) { boot_fb.addr = 0; return; }     /* (EGA text: VGA's, as before) */
  if ((boot_fb.bpp != 32 && boot_fb.bpp != 24) || boot_fb.width < TEXT_W || boot_fb.height < TEXT_H ||
      (boot_fb.addr & 0xFFF) + boot_fb.pitch * boot_fb.height > 4u << 20) {
    fb_said = 1;
    return;
  }
  video_base = (unsigned long)cells;                  /* (VGA's text is gone) */
}

/* after init_memory (main.c): the window mapped, the text drawn */
void i386_fb_map(void)
{
  uint32_t idx = (uint32_t)_asm_last_kernel_page_dir_entry_used, pt, j, n, base;
  int i;
  pat_init();
  if (!boot_fb.addr || fb_said) return;
  pt = pmem_findAFreePhysicalPage();
  if (!pt) { fb_said = 1; return; }
  __SET_PAGE_DIR_ENTRY(idx, pt << 12);
  INIT_PAGE_TABLE(__GET_PAGE_TABLE_ENTRY(idx, 0));
  base = boot_fb.addr & ~0xFFFu;
  n = ((boot_fb.addr & 0xFFF) + boot_fb.pitch * boot_fb.height + 0xFFF) >> 12;
  for (j = 0; j < n; j++)
    *(uint32_t *)__GET_PAGE_TABLE_ENTRY(idx, j) =
      (base + j * PAGE_SIZE) | PF_PRESENT | PF_READWRITE | (pat ? PWT : 0);
  {
    uint32_t cr3;
    __asm__ volatile ("movl %%cr3, %0; movl %0, %%cr3" : "=r"(cr3) : : "memory");
  }
  fb = (volatile uint8_t *)((idx << 22) + (boot_fb.addr & 0xFFF));
  fb_w = boot_fb.width;
  fb_h = boot_fb.height;
  fb_pitch = boot_fb.pitch;
  fb_bytes = boot_fb.bpp / 8;
  scale = fb_w / TEXT_W < fb_h / TEXT_H ? fb_w / TEXT_W : fb_h / TEXT_H;
  left = (fb_w - TEXT_W * scale) / 2;
  top = (fb_h - TEXT_H * scale) / 2;
  for (i = 0; i < 16; i++) palette[i] = pixel(vga_rgb[i]);
  glyphs_init();
  text_again();
  arch_text_sync(cells, ROWS, 0);
  fb_said = 2;
}

/* the screen, said in the log (after init_memory) */
void i386_fb_say(void)
{
  if (!fb_said) return;
  printk("Screen: GRUB's framebuffer (VBE), ");
  print_uint(boot_fb.width); printk("x"); print_uint(boot_fb.height);
  printk(", "); print_uint(boot_fb.bpp); printk(" bits, pitch "); print_uint(boot_fb.pitch);
  printk(", at "); print_uint_hex(boot_fb.addr);
  printk(fb_said == 2 ? (pat ? ": the console on it (write-combining)\n" : ": the console on it\n")
                      : ": not usable here\n");
}

/* native call 104 (displayd, the io privilege), as x86-64's: op 3 the
   screen's size; op 0 the screen at that size (address, size, pitch), the
   console no more drawn; op 1 back to the console; op 2, 0 if there is a
   screen of 32 bits */
long i386_fb_call(long op, long w, long h, unsigned long * out)
{
  if (!(processTable[currProcess]->privileges & MYNOS_PRIV_IO)) return MYNOS_ERR_DENY;
  if (op == 2) return fb && fb_bytes == 4 ? 0 : MYNOS_ERR_INVALID;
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
    out[0] = boot_fb.addr;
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
