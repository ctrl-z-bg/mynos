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
 * displayd: the display server (doc/decisions/gui.md).
 *
 * It waits in text mode until a client starts the graphical session
 * ("display/1": start, which the gui command sends). Then it sets QEMU's
 * VGA card to 1024 x 768 x 32 (the Bochs extension, BGA), and composes the
 * screen: the desktop with its top bar and menu, the windows with their
 * title bars, and the pointer. A window's pixels are a buffer of its
 * program, shared over IPC (MYNOS_IPC_SHARED): the program draws in it and
 * says what changed (damage); displayd copies it to the screen. Events
 * (keys, the mouse, close, ticks) wait in a queue per window for the
 * program's next_event.
 *
 * The visible picture starts 256 KB into the card's memory (its Y offset):
 * the first 256 KB are VGA's text-mode memory, the text console and its
 * font, which stay as they were for when the session ends.
 *
 * Input: the PS/2 mouse (IRQ 12), with QEMU's vmmouse for absolute
 * coordinates when it is there (no pointer capture); Ctrl-Alt-End ends
 * the session (a screen without a mouse); keys from the console
 * service, read in raw mode while the session lasts, with their releases
 * (CONSOLE_RELEASES): a key event for each key, a key_up for each release.
 *
 * Viewers (2026-12-01, mynos-c9g3.2): a program may read the screen as
 * composed (screen_open, changes, frame: vncd, screenshot) and, if it
 * opened its viewer with input, type keys and move the pointer as the
 * keyboard and the mouse do (inject_keys, inject_pointer): vncd only,
 * started by a person (mynos_notPersons, mynos-ljp7). While a viewer
 * is open the top bar says so (SHARED, or REMOTE with input).
 *
 * Threads: requests (listener), the mouse, the keys, a timer (ticks, the
 * clock, windows of programs that ended); one lock for the state.
 */

#include <stdio.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <unistd.h>
#include <fcntl.h>
#include <termios.h>
#include <time.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_virtio.h>

#define SERVICE  "display"
#define PROTOCOL "display/1"
/* the screen's size: chosen when a session starts (gui WxH), 1024x768
   by default, within the video memory */
static int W = 1024, H = 768;
static unsigned long vram = 0;           /* bytes of video memory, mapped */
static unsigned int * vram_base;
static int fb_rows_skipped;              /* rows of FB_SKIP, rounded up */
#define TOP 24                         /* the top bar */
#define TITLE 22                       /* a window's title bar */
/* the windows' table: room reserved for so many (main), a page of it taken
   when a window first needs it (mynos-uh08; 32 were too few) */
#define MAXWIN 4096
#define MAXEV 64
#define FB_SKIP (256 * 1024)           /* VGA's text-mode memory: kept */
#include "igfx.h"
#include "nvdisp.h"
#include "radeon.h"
#include "gpuc.h"
#include "hvs6.h"
#include "hvs5.h"
#include "vlayer.h"
#include "hdmi6.h"

#define FONT "/share/fonts/terminus16.psf"
#define FONT_BOLD "/share/fonts/terminus16-bold.psf"
#include "aafont.h"

#define ARG(i) ((void *)(long)(i))
#define IDX(p) ((int)(long)(p))

/* ---- port I/O ---- */

#if defined(__i386__) || defined(__x86_64__)
static inline void outw(unsigned short port, unsigned short v)
{ __asm__ volatile ("outw %0, %1" : : "a"(v), "Nd"(port)); }
static inline unsigned short inw(unsigned short port)
{ unsigned short v; __asm__ volatile ("inw %1, %0" : "=a"(v) : "Nd"(port)); return v; }
static inline void outl(unsigned short port, unsigned int v)
{ __asm__ volatile ("outl %0, %1" : : "a"(v), "Nd"(port)); }
static inline unsigned int inl(unsigned short port)
{ unsigned int v; __asm__ volatile ("inl %1, %0" : "=a"(v) : "Nd"(port)); return v; }

#else
/* no I/O ports (AArch64): no Bochs display or VGA on the ports' PCI */
static inline void outw(unsigned short port, unsigned short v) { (void)port; (void)v; }
static inline unsigned short inw(unsigned short port) { (void)port; return 0xFFFF; }
static inline void outl(unsigned short port, unsigned int v) { (void)port; (void)v; }
static inline unsigned int inl(unsigned short port) { (void)port; return 0xFFFFFFFF; }
#endif

/* ---- the card ---- */

/* libmynos's (the kernel does the two port accesses together: another
   driver's address cannot come in between) */
static unsigned int pci_read(int bus, int dev, int fn, int reg)
{
  return pci_read32(bus, dev, fn, reg);
}

/* QEMU's standard VGA (1234:1111): its frame buffer, the first BAR */
static unsigned long find_lfb(void)
{
  int dev;
  for (dev = 0; dev < 32; dev++)
    if (pci_read(0, dev, 0, 0) == 0x11111234)
      return pci_read(0, dev, 0, 0x10) & 0xFFFFFFF0;
  return 0;
}

static void bga(int index, int value) { outw(0x1CE, index); outw(0x1CF, value); }
static int bga_get(int index) { outw(0x1CE, index); return inw(0x1CF); }

static unsigned int * fb;              /* the visible picture */
static int FBW = 1024;                   /* its rows' length, in pixels: W, but a firmware's
                                            framebuffer with padded rows (an Acer TravelMate
                                            P253-M's: 1366 wide, rows of 1376) */
static unsigned int * back;            /* composed here, then copied */

/* VGA's registers in text mode: saved before the graphical mode, put back
   after it (turning the Bochs extension off leaves them as it set them, a
   BIOS would set the text mode again) */
static unsigned char misc, seq[5], crtc[25], gc[9], ac[21];

static void vga_save(void)
{
  int i;
  misc = inportb(0x3CC);
  for (i = 0; i < 5; i++) { outportb(0x3C4, i); seq[i] = inportb(0x3C5); }
  for (i = 0; i < 25; i++) { outportb(0x3D4, i); crtc[i] = inportb(0x3D5); }
  for (i = 0; i < 9; i++) { outportb(0x3CE, i); gc[i] = inportb(0x3CF); }
  for (i = 0; i < 21; i++) {
    (void)inportb(0x3DA);
    outportb(0x3C0, i);
    ac[i] = inportb(0x3C1);
  }
  (void)inportb(0x3DA);
  outportb(0x3C0, 0x20);               /* the display on again */
}

static void vga_restore(void)
{
  int i;
  outportb(0x3C2, misc);
  for (i = 0; i < 5; i++) { outportb(0x3C4, i); outportb(0x3C5, seq[i]); }
  outportb(0x3D4, 0x11);               /* CRTC registers 0-7 writable */
  outportb(0x3D5, crtc[0x11] & 0x7F);
  for (i = 0; i < 25; i++) {
    outportb(0x3D4, i);
    outportb(0x3D5, i == 0x11 ? (crtc[i] & 0x7F) : crtc[i]);
  }
  outportb(0x3D4, 0x11);
  outportb(0x3D5, crtc[0x11]);
  for (i = 0; i < 9; i++) { outportb(0x3CE, i); outportb(0x3CF, gc[i]); }
  for (i = 0; i < 21; i++) {
    (void)inportb(0x3DA);
    outportb(0x3C0, i);
    outportb(0x3C0, ac[i]);
  }
  (void)inportb(0x3DA);
  outportb(0x3C0, 0x20);
}

static void mode_graphics(void)
{
  vga_save();
  bga(4, 0);                           /* disabled while it changes */
  bga(1, W);
  bga(2, H);
  bga(3, 32);
  bga(4, 0x01 | 0x40 | 0x80);          /* enabled, linear, memory kept */
  bga(8, 0);
  fb_rows_skipped = (FB_SKIP + W * 4 - 1) / (W * 4);
  bga(9, fb_rows_skipped);             /* the picture starts past 256 KB */
}

static void mode_text(void) { bga(4, 0); vga_restore(); }

/* ---- a virtio GPU (doc/decisions/virtio.md): the screen of QEMU's
   virt machines, and of -vga none -device virtio-gpu-pci. One 2D
   resource whose backing is the frame buffer here, in DMA memory: what
   is composed there goes to the host with TRANSFER_TO_HOST_2D, then
   RESOURCE_FLUSH, for the rectangle that changed ---- */

static int vgpu = 0;                     /* the screen is a virtio GPU's */
static virtio_dev_t gpu;
static virtq_t gpuq;
static unsigned char * gpu_cmd;          /* a command, then its reply */
static unsigned long gpu_cmd_phys;
static unsigned int * gpu_fb;            /* the resource's backing */
static unsigned long gpu_fb_phys, gpu_fb_bytes;
static int gpu_res = 0;                  /* the resource, 0: none */

#define GPU_GET_DISPLAY_INFO 0x0100
#define GPU_RESOURCE_CREATE_2D 0x0101
#define GPU_RESOURCE_UNREF 0x0102
#define GPU_SET_SCANOUT 0x0103
#define GPU_RESOURCE_FLUSH 0x0104
#define GPU_TRANSFER_TO_HOST_2D 0x0105
#define GPU_RESOURCE_ATTACH_BACKING 0x0106
#define GPU_OK_NODATA 0x1100
#define GPU_FORMAT_B8G8R8X8 2               /* 0x00RRGGBB, little endian */

/* a command of [n] bytes (its header's type first, the rest zero but
   the words given), waited for: 0, or -1 if the device refused it */
static int gpu_command(int n, const unsigned int * words, int nwords)
{
  virtq_buf_t b[2];
  int i;
  memset(gpu_cmd, 0, 512);
  for (i = 0; i < nwords; i++) ((unsigned int *)gpu_cmd)[i] = words[i];
  b[0].phys = gpu_cmd_phys; b[0].len = n; b[0].write = 0;
  b[1].phys = gpu_cmd_phys + 256; b[1].len = 24; b[1].write = 1;
  if (virtq_add(&gpuq, b, 2) < 0) return -1;
  virtq_kick(&gpuq);
  for (i = 0; virtq_get(&gpuq, NULL) < 0; i++)
    if (i > 1000) mynos_sleep(1000);
  return *(unsigned int *)(gpu_cmd + 256) == GPU_OK_NODATA ? 0 : -1;
}

/* the header is 6 words (type, flags, fence: 2, context, ring); the
   command's own fields follow */
/* a session in memory: no hardware (main; mynos-t6ra.3) */
static int mem_screen, mem_port, the_vncd = -1;
static int vgpu_init(void)
{
  if (virtio_find(VIRTIO_GPU, 0, &gpu) < 0) return -1;
  if (virtio_start(&gpu, 0) < 0 || virtq_setup(&gpu, 0, 16, &gpuq) < 0) return -1;
  gpu_cmd = virtio_dma(1, &gpu_cmd_phys);
  if (gpu_cmd == NULL) return -1;
  virtio_ready(&gpu);
  return 0;
}

/* the screen at W x H: a resource as large, its backing, the scanout */
static int vgpu_mode(void)
{
  unsigned long bytes = (unsigned long)W * H * 4;
  if (bytes > gpu_fb_bytes) {           /* a larger screen: more memory
					   (the smaller one stays, unused) */
    gpu_fb = virtio_dma((bytes + 4095) / 4096, &gpu_fb_phys);
    if (gpu_fb == NULL) { gpu_fb_bytes = 0; return -1; }
    gpu_fb_bytes = bytes;
  }
  if (gpu_res) {
    unsigned int unref[] = { GPU_RESOURCE_UNREF, 0, 0, 0, 0, 0, gpu_res };
    gpu_command(32, unref, 7);
  }
  gpu_res++;
  {
    unsigned int create[] = { GPU_RESOURCE_CREATE_2D, 0, 0, 0, 0, 0,
                              gpu_res, GPU_FORMAT_B8G8R8X8, W, H };
    unsigned int attach[] = { GPU_RESOURCE_ATTACH_BACKING, 0, 0, 0, 0, 0,
                              gpu_res, 1, gpu_fb_phys, 0, W * H * 4, 0 };
    unsigned int scanout[] = { GPU_SET_SCANOUT, 0, 0, 0, 0, 0,
                               0, 0, W, H, 0, gpu_res };
    if (gpu_command(40, create, 10) < 0 || gpu_command(48, attach, 12) < 0 ||
        gpu_command(48, scanout, 12) < 0)
      return -1;
  }
  return 0;
}

/* the rectangle, from the frame buffer to the host's screen */
static void vgpu_flush(int x0, int y0, int x1, int y1)
{
  unsigned int w = x1 - x0, h = y1 - y0, off = (y0 * W + x0) * 4;
  unsigned int transfer[] = { GPU_TRANSFER_TO_HOST_2D, 0, 0, 0, 0, 0,
                              x0, y0, w, h, off, 0, gpu_res, 0 };
  unsigned int flush[] = { GPU_RESOURCE_FLUSH, 0, 0, 0, 0, 0,
                           x0, y0, w, h, gpu_res, 0 };
  gpu_command(56, transfer, 14);
  gpu_command(48, flush, 12);
}

/* the session ends: the screen shows nothing of ours */
static void vgpu_off(void)
{
  unsigned int scanout[] = { GPU_SET_SCANOUT, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
  gpu_command(48, scanout, 12);
}

/* ---- a Raspberry Pi's screen (btq.7): the VideoCore's framebuffer,
   which the kernel gets from the firmware and lends for the session
   (native call 104, arch/aarch64/fbcon.c): at W x H, its address mapped
   here, the picture drawn straight in it; given back at the end, the
   kernel's text console drawn again ---- */

static int pifb = 0;                     /* the screen is a Pi's (or a PC's firmware's) */
/* a PC's firmware's framebuffer (UEFI's GOP, Multiboot2's: mynos-gx3x.1;
   arch/x86_64/fbcon.c), through the same call: its mode is the
   firmware's, fixed (op 3 says it), the session at that size */
static int pifb_fixed = 0;
/* a Pi 5 whose firmware gave no screen at boot (the display off then: it
   sets one up only if it finds one): displayd stays, and asks again at
   each session's start, so that gui works once the display is on
   (mynos-lm9z) */
static int pifb_late = 0;
/* and then, none from it at a session's start either: a screen of
   displayd's own (mynos-lm9z.11): its framebuffer in DMA memory, shown by
   the HVS, HDMI 0 started by hdmi6 at 1920 x 1080: a display turned on
   after boot shows it */
static unsigned int * own_map;
static unsigned long own_phys;
static int own_screen;

/* displayd's own screen shown (the HVS's list with it, HDMI 0 started
   once), the kernel's console drawn there (op 4): at boot, so that a
   display turned on later shows the console, and after each session.
   0, or -1 (said in the log) */
static struct hdmi6_mode own_mode;
static int own_told;                     /* the size the kernel's console was told */
static int own_asked;                    /* the display answered its EDID */

/* with ask, the display's EDID asked (at boot, and at each session's
   start until one answered: a display turned on later), its mode taken
   if it is another */
static int own_up(int ask)
{
  struct hdmi6_mode m;
  if (!own_map)
    own_map = mynos_dmaAlloc(((HDMI6_MAX_W * HDMI6_MAX_H * 4 + 4095) / 4096) | MYNOS_DMA_UNCACHED, &own_phys);
  if (!own_map) {
    mynos_log("displayd: no memory for a screen of displayd's own\n");
    return -1;
  }
  if (!own_mode.clock) hdmi6_default(&own_mode);
  if (hvs6_init_own(own_phys, own_mode.w, own_mode.h) < 0 || hdmi6_up(&own_mode) < 0) {
    mynos_log("displayd: no screen of displayd's own\n");
    return -1;
  }
  m = own_mode;
  if (ask && !own_asked && hdmi6_choose(&m)) {
    own_asked = 1;
    if (m.w != own_mode.w || m.h != own_mode.h || m.clock != own_mode.clock || m.vic != own_mode.vic) {
      vl_release();
      own_mode = m;
      if (hvs6_init_own(own_phys, m.w, m.h) < 0 || hdmi6_up(&m) < 0) {
        mynos_log("displayd: the display's mode not set\n");
        return -1;
      }
    }
  }
  if (own_told != (own_mode.w << 16 | own_mode.h)) {
    if (mynos_piScreen(4, (int)(own_phys >> 12), own_mode.w << 16 | own_mode.h, NULL) != 0)
      mynos_log("displayd: the kernel draws no console on displayd's screen\n");
    own_told = own_mode.w << 16 | own_mode.h;
  }
  own_screen = 1;
  return 0;
}
#if defined __aarch64__ || defined __x86_64__ || defined __i386__
static unsigned long pifb_phys, pifb_bytes;
static unsigned int * pifb_map;

static int pifb_present(void) { return mynos_piScreen(2, 0, 0, NULL) == 0; }

static int pifb16;                       /* a Pi 5's firmware's: 16 bits a pixel */
static int pifb_stride;                  /* its rows' length, in pixels */
static int pifb_size(int * w, int * h);
static int pifb_mode(void)
{
  unsigned long out[3];
  int kw = W, kh = H;
  /* (a Radeon showing the panel's own mode: the kernel's screen is still
     the firmware's size; the surface radeon_up made instead) */
  if (radeon_native() && pifb_size(&kw, &kh) != 0) { kw = W; kh = H; }
  if (mynos_piScreen(0, kw, kh, out) != 0) { radeon_down(); return -1; }
  if (radeon_native()) radeon_surface(out);
  pifb16 = out[2] == (unsigned long)W * 2; /* (a Pi 5's, RGB565: converted at the copy) */
  /* 32 bits a pixel, its rows maybe padded (a PC's firmware's: the
     TravelMate's GOP, 5504 bytes a row for 1366 pixels) */
  if (!pifb16 && (out[2] < (unsigned long)W * 4 || out[2] % 4 || out[2] > (unsigned long)W * 4 + 65536)) {
    mynos_log("displayd: the firmware's framebuffer has rows of %lu bytes for %d pixels: not drawn\n", out[2], W);
    radeon_down();
    mynos_piScreen(1, 0, 0, NULL);
    return -1;
  }
  pifb_stride = pifb16 ? W : (int)(out[2] / 4);
  if (out[0] != pifb_phys || out[1] > pifb_bytes || !pifb_map) {
    void * m = mynos_mapFramebuffer(out[0], (out[1] + 4095) / 4096);
    if (!m) { radeon_down(); mynos_piScreen(1, 0, 0, NULL); return -1; }
    pifb_map = m;
    pifb_phys = out[0];
    pifb_bytes = out[1];
  }
  return 0;
}

static void pifb_off(void) { radeon_down(); mynos_piScreen(1, 0, 0, NULL); }

/* the screen's own size, if it is fixed (a PC's firmware's): 0 */
static int pifb_size(int * w, int * h)
{
  unsigned long out[3];
  if (mynos_piScreen(3, 0, 0, out) != 0) return -1;
  *w = (int)out[0];
  *h = (int)out[1];
  return 0;
}

#ifdef __aarch64__
/* the firmware's "blank screen" (tag 0x40002): the HDMI output too, if
   config.txt says hdmi_blanking=1; refused, the picture is black. Not a
   Pi 5's: its firmware never answered it (the screensaver's screen_off
   froze the Pi 500, the kernel waiting on its mailbox, mynos-lm9z) */
static void pifb_blank(int on)
{
  unsigned int b[7] = { sizeof b, 0, 0x40002, 4, 0, on ? 1 : 0, 0 };
  if (mynos_piDevices() & MYNOS_PI_RP1) return;
  mynos_piFirmware(b, sizeof b);
}

/* ---- a Pi 5's firmware's display interface (its device tree's
   /firmwarekms, "raspberrypi,rpi-firmware-kms-2712": Linux's
   vc4_firmware_kms.c): its displays, their modes and its limits asked,
   only logged; the first step towards planes and modes set by MyNOS
   (mynos-lm9z) ---- */

/* one property tag: v its nbuf words (nin of them the request), the
   answer in place. The answer's length, or < 0: -2 no mailbox, -3 the
   message refused, -4 the tag not answered (not known) */
static int fw_tag(unsigned int tag, unsigned int * v, int nbuf, int nin)
{
  unsigned int b[48];
  int i;
  if (nbuf > 40) return -1;
  b[0] = (nbuf + 6) * 4; b[1] = 0; b[2] = tag; b[3] = nbuf * 4; b[4] = nin * 4;
  for (i = 0; i < nbuf; i++) b[5 + i] = i < nin ? v[i] : 0;
  b[5 + nbuf] = 0;
  if (mynos_piFirmware(b, (nbuf + 6) * 4) != 0) return -2;
  for (i = 0; i < nbuf; i++) v[i] = b[5 + i];
  if (b[1] != 0x80000000u) return -3;
  if (!(b[4] & 0x80000000u)) return -4;
  return (int)(b[4] & 0x7FFFFFFF);
}

static void fkms_probe(void)
{
  static const int ids[] = { 2, 7 };       /* HDMI0's and HDMI1's numbers */
  unsigned int v[40];
  int r, n, i;
  if (!(mynos_piDevices() & MYNOS_PI_RP1)) return;
  v[0] = 0;
  r = fw_tag(0x40013, v, 1, 0);            /* GET_NUM_DISPLAYS */
  n = r >= 0 ? (int)v[0] : 0;
  mynos_log("displayd: firmware KMS: %d displays (answer %d)\n", n, r);
  for (i = 0; i < n && i < 8; i++) {
    v[0] = i;
    r = fw_tag(0x40016, v, 1, 1);          /* GET_DISPLAY_ID */
    mynos_log("displayd: firmware KMS: display %d is %d (answer %d)\n", i, (int)v[0], r);
  }
  v[0] = v[1] = 0;
  r = fw_tag(0x40018, v, 2, 0);            /* GET_DISPLAY_CFG: max pixel clocks */
  mynos_log("displayd: firmware KMS: pixel clocks at most %u, %u (answer %d)\n", v[0], v[1], r);
  for (i = 0; i < 2; i++) {
    int k;
    for (k = 0; k < 9; k++) v[k] = 0;
    v[0] = ids[i];
    r = fw_tag(0x40017, v, 9, 9);          /* GET_DISPLAY_TIMING: struct set_timings */
    mynos_log("displayd: firmware KMS: display %d: %u kHz, %ux%u, h %u %u %u, v %u %u %u, %u Hz, vic %u, flags %x (answer %d)\n",
              ids[i], v[1], v[2] & 0xFFFF, v[4] >> 16, v[2] >> 16, v[3] & 0xFFFF, v[3] >> 16,
              v[5] & 0xFFFF, v[5] >> 16, v[6] & 0xFFFF, v[7] & 0xFFFF, v[0] >> 16, v[8], r);
    for (k = 0; k < 34; k++) v[k] = 0;
    v[1] = ids[i];
    r = fw_tag(0x30023, v, 34, 2);         /* GET_EDID_BLOCK_DISPLAY: block 0 */
    mynos_log("displayd: firmware KMS: display %d: EDID %08x %08x %08x %08x, status %u (answer %d)\n",
              ids[i], v[2], v[3], v[4], v[5], v[1], r);
  }
}
static int pi5_screenless(void) { return (mynos_piDevices() & MYNOS_PI_RP1) != 0; }
#else
static void pifb_blank(int on) { (void)on; }     /* (the picture black) */
static void fkms_probe(void) { }
static int pi5_screenless(void) { return 0; }
#endif
#else
static int pifb_present(void) { return 0; }
static int pifb_mode(void) { return -1; }
static void pifb_off(void) { }
static void pifb_blank(int on) { (void)on; }
static void fkms_probe(void) { }
static int pi5_screenless(void) { return 0; }
static int pifb_size(int * w, int * h) { (void)w; (void)h; return -1; }
static unsigned int * pifb_map;
static int pifb16, pifb_stride;
#endif

/* ---- the font (PSF 1, with a Unicode table) ---- */

static unsigned char glyphs[2][512 * 16];
static unsigned short glyph_of[2][65536];  /* 0xFFFF: none; each font its own order */
static int font_ok = 0;

static void load_font(int which, const char * path)
{
  static unsigned char data[16384];
  int fd = open(path, O_RDONLY), n, i, g, nglyphs, height;
  if (fd < 0) { mynos_log("displayd: no font %s\n", path); return; }
  n = read(fd, data, sizeof data);
  close(fd);
  if (n < 4 || data[0] != 0x36 || data[1] != 0x04) return;
  nglyphs = (data[2] & 1) ? 512 : 256;
  height = data[3];
  if (height != 16 || n < 4 + nglyphs * 16) return;
  memcpy(glyphs[which], data + 4, nglyphs * 16);
  if (data[2] & 2) {
    i = 4 + nglyphs * 16;
    for (g = 0; g < nglyphs && i + 1 < n; g++) {
      for (;;) {
	unsigned int u = data[i] | (data[i + 1] << 8);
	i += 2;
	if (u == 0xFFFF || i + 1 >= n) break;
	if (u == 0xFFFE) {                /* sequences: skipped */
	  while (i + 1 < n && (data[i] | (data[i + 1] << 8)) != 0xFFFF) i += 2;
	  continue;
	}
	if (glyph_of[which][u] == 0xFFFF) glyph_of[which][u] = g;
      }
    }
  }
  if (which == 0) font_ok = 1;
}

/* ---- the logo: a grey PGM (0 the ink), drawn faint on the desktop ---- */

#define LOGO "/share/mynos-logo-2x.pgm"
static unsigned char * logo;           /* NULL: none */
static int logo_w, logo_h;

static void load_logo(void)
{
  static char data[80000];
  int fd = open(LOGO, O_RDONLY), n, pos = 2, field[3], k;
  if (fd < 0) return;
  n = read(fd, data, sizeof data);
  close(fd);
  if (n < 2 || data[0] != 'P' || data[1] != '5') return;
  for (k = 0; k < 3; k++) {             /* width, height, maximum */
    while (pos < n && (data[pos] == ' ' || data[pos] == '\n' || data[pos] == '\r' ||
		       data[pos] == '\t' || data[pos] == '#'))
      if (data[pos] == '#') while (pos < n && data[pos] != '\n') pos++;
      else pos++;
    field[k] = 0;
    while (pos < n && data[pos] >= '0' && data[pos] <= '9') field[k] = field[k] * 10 + data[pos++] - '0';
  }
  pos++;
  if (field[2] != 255 || n - pos < field[0] * field[1]) return;
  logo_w = field[0];
  logo_h = field[1];
  logo = (unsigned char *)data + pos;
}

/* ---- drawing, in the back buffer, within the clip ---- */

static int cx0, cy0, cx1, cy1;          /* the clip: the damaged rectangle */

/* the drawing's target (mynos-6acg): the back buffer, or an element's
   buffer (a window's, the desktop's) whose first pixel is at (tgt_ox,
   tgt_oy) on the screen, rows tgt_stride pixels apart; its pixels' alpha
   (tgt_a: 0xFF000000 in an element's, read by the controller) */
static unsigned int * tgt;
static int tgt_stride, tgt_ox, tgt_oy;
static unsigned int tgt_a;
static inline unsigned int * tpx(int x, int y)
{
  return tgt ? tgt + (long)(y - tgt_oy) * tgt_stride + (x - tgt_ox) : back + (long)y * W + x;
}

static void fill(int x0, int y0, int x1, int y1, unsigned int c)
{
  int x, y;
  if (x0 < cx0) x0 = cx0;
  if (y0 < cy0) y0 = cy0;
  if (x1 > cx1) x1 = cx1;
  if (y1 > cy1) y1 = cy1;
  if (x0 >= x1) return;
  c |= tgt_a;
  for (y = y0; y < y1; y++) {
    unsigned int * p = tpx(x0, y);
    for (x = x0; x < x1; x++) *p++ = c;
  }
}

static int glyph_index(unsigned int u, int bold)
{
  const unsigned short * of = glyph_of[bold];
  if (u < 65536 && of[u] != 0xFFFF) return of[u];
  if (of[0xFFFD] != 0xFFFF) return of[0xFFFD];
  return of['?'] != 0xFFFF ? of['?'] : '?';
}

static void draw_glyph(int x, int y, int g, unsigned int c, int bold)
{
  int r, b;
  if (x + 8 <= cx0 || x >= cx1 || y + 16 <= cy0 || y >= cy1) return;
  for (r = 0; r < 16; r++) {
    unsigned char bits = glyphs[bold][g * 16 + r];
    int yy = y + r;
    if (yy < cy0 || yy >= cy1 || !bits) continue;
    for (b = 0; b < 8; b++)
      if (bits & (0x80 >> b)) {
	int xx = x + b;
	if (xx >= cx0 && xx < cx1) *tpx(xx, yy) = c | tgt_a;
      }
  }
}

/* a character in the antialiased face (aafont.c), blended into its cell
   (baseline 12 from its top, as Terminus's); 0: not in that face */
static int aa_ok;
static int draw_aa(int x, int y, unsigned int u, unsigned int c, int bold)
{
  int w, h, left, top, i, j;
  const unsigned char * m;
  if (!aa_ok) return 0;
  m = aa_glyph(u, bold, &w, &h, &left, &top);
  if (w < 0) return 0;
  if (!m) return 1;                     /* (a space) */
  int gx = x + left, gy = y + 12 - top;
  unsigned int cr = (c >> 16) & 255, cg = (c >> 8) & 255, cb = c & 255;
  for (j = 0; j < h; j++) {
    int yy = gy + j;
    if (yy < cy0 || yy >= cy1) continue;
    for (i = 0; i < w; i++) {
      int xx = gx + i, a = m[j * w + i];
      if (!a || xx < cx0 || xx >= cx1) continue;
      unsigned int * p = tpx(xx, yy), d = *p;
      unsigned int r = (cr * a + ((d >> 16) & 255) * (255 - a)) / 255;
      unsigned int g = (cg * a + ((d >> 8) & 255) * (255 - a)) / 255;
      unsigned int b = (cb * a + (d & 255) * (255 - a)) / 255;
      *p = (r << 16) | (g << 8) | b | tgt_a;
    }
  }
  return 1;
}

/* UTF-8 text, at most max cells: the cells drawn */
static int text(int x, int y, const char * s, int max, unsigned int c, int bold)
{
  int cells = 0;
  const unsigned char * p = (const unsigned char *)s;
  if (!font_ok) return 0;
  while (*p && cells < max) {
    unsigned int u = *p++;
    if (u >= 0xC0) {
      int more = u >= 0xF0 ? 3 : u >= 0xE0 ? 2 : 1;
      u &= 0x3F >> more;
      while (more-- && (*p & 0xC0) == 0x80) u = (u << 6) | (*p++ & 0x3F);
    }
    if (!draw_aa(x + 8 * cells, y, u, c, bold != 0))
      draw_glyph(x + 8 * cells, y, glyph_index(u, bold != 0), c, bold);
    cells++;
  }
  return cells;
}

/* ---- windows, events ---- */

enum { EV_KEY, EV_MOUSE, EV_CLOSE, EV_TICK, EV_FOCUS, EV_WHEEL, EV_KEY_UP, EV_RESIZE, EV_SCAN, EV_ANIM_END, EV_MOVED,
       EV_MOTION };

struct event {
  int kind;
  char text[32];                       /* EV_KEY, EV_KEY_UP */
  int x, y, buttons;                   /* EV_MOUSE, EV_MOTION's distance, EV_RESIZE's size, EV_MOVED's place; x: EV_FOCUS's bool,
                                          EV_SCAN's scan code */
};

struct window {
  int used, id, owner, shown;
  /* (shown: drawn once and on the current workspace; drawn: the program
     has drawn it once; desk: its workspace, mynos-3ko8) */
  int drawn, desk;
  int x, y, w, h;                      /* the content, on screen */
  char title[64];
  unsigned int * pix;                  /* the program's buffer, shared */
  /* displayd's copy of it, what the screen shows: taken at attach,
     resize and damage, the frames the program said were done. The
     program draws in [pix] while displayd composes (another processor):
     composed from [pix], a frame half drawn showed (GavML flickered) */
  unsigned int * copy;
  mynos_msg_t * msg;
  struct event q[MAXEV];
  int qh, qn;
  int waiting;                         /* a next_event's channel, or -1 */
  int grouped;                         /* that wait a next_events' (several windows'): the
                                          window's number goes before its event */
  long deadline;                       /* its timeout, in ms (0: none) */
  int resizable, min_w, min_h;         /* a grip, a double click on the title */
  int maximized, rx, ry, rw, rh;       /* maximized: where and how big it was */
  int fx, fy, fw, fh;                  /* before fullscreen: where and how big it was */
  long title_click;                    /* the last click on its title (ms) */
  int raw_keys;                        /* scan codes too (raw_keys: EV_SCAN) */
  int pointer;                         /* the pointer's shape over its content (pointer_shapes) */
  /* the zoom (mynos-1jx1; in fractions, mynos-69ff.4): in quarters, 4
     (or 0) none, 5 to 7 a quarter more each, 8, 12, 16 twice to four
     times, from its title's button or Ctrl-Alt-PgUp/PgDn; the program
     draws, and gets the pointer, at its own size. Whole factors: each
     pixel k x k; the others smooth (four pixels blended) */
  int zq;
  int fit;                             /* fullscreen without a resize: zoomed to fit */
  int video;                           /* its video layer (vls[]), or -1 */
  /* its copy in DMA memory (a block of displayd's arenas: mynos-glat), for the controller
     to show as an element (mynos-6acg): its physical address, or 0 (in
     malloc's memory: composed by displayd) */
  unsigned long copy_phys;
  int copy_blk;
  int cs;                              /* the copy's rows' length in pixels */
  /* its element (mynos-6acg): its frame and content in a DMA buffer
     (its arenas' block eb_blk) the controller shows, from (x - 1, y -
     TITLE - 1) on the screen, eb_w x eb_h, rows eb_s pixels apart; what
     its frame was drawn for (eb_sig) */
  unsigned int * eb;
  unsigned long eb_phys;
  int eb_blk, eb_s, eb_w, eb_h;
  /* (lifted onto a plane: its second buffer, drawn while the plane shows
     the first, then switched to at the frame's start: no frame seen half
     drawn (the TravelMate's scrolling, 2026-12-21); the rectangle drawn
     last, which the other lacks) */
  unsigned int * eb2;
  unsigned long eb2_phys;
  int eb2_blk, ebp_x0, ebp_y0, ebp_x1, ebp_y1, ebp_set;
  unsigned int eb_sig;
  /* [pix]'s rows' length (w, or the buffers' pitch); the buffers displayd
     gave it (mynos-vpe1: display/1's buffers and show), the one shown */
  int ps;
  unsigned int * buf[2];
  unsigned long buf_phys[2];
  int buf_blk[2], nbuf, bufp, buf_shown;
  int due[2][2];                        /* (each buffer's rows to write back at its next show: rows_due) */
  int clean_y0, clean_y1;               /* (those written back at the last: buf_clean_rest) */
  /* the shown buffer the controller's element itself (no copy: celem),
     and a show's answer held until the controller shows it (show_ch, the
     commit show_seq; at the latest at show_until) */
  int celem, celem_try, show_ch;
  /* its opacity, 255 opaque (display/1's animate: mynos-fvpy) */
  int op;
  /* on a plane of its own over the screen (Intel's: mynos-pw9k), its
     element buffer: not in the screen's composition */
  int lifted;
  /* (mynos-tpsh) its content (the program's buffer) and its layers on
     planes of their own, its frame on the screen's: content changes go
     to the planes, nothing composed */
  int clifted;
  /* (mynos-e704) why it is composed by displayd, if it is (NULL: the
     session's reason); how it was last said (the log's) */
  const char * why;
  int how_was;
  unsigned int show_seq;
  long show_until;
  /* (mynos-1vvg.2) bare: no frame (a program that draws its own title);
     popup: a menu's or a tooltip's window, bare, above its parent (a slot,
     -1: none), at rel_x, rel_y in the parent's pixels (none: the
     screen's), never focused, not in the bar; follow: its program is told
     where it is (told_x, told_y: the last said), and gets the pointer over
     it without the focus; pimg: the pointer's picture over it; asks: its
     program asked for the focus and may not take it */
  int bare, popup, parent, rel_x, rel_y;
  /* (mynos-dchy.83) kept above: the slot of another window of its
     program's that it stays just above (raised with it, never under it:
     a program's tool window, Euterpe's effects), -1: none */
  int above;
  int follow, told_x, told_y;
  struct pimage * pimg;
  int asks;
};

/* a pointer's picture: 32 bits a pixel, premultiplied alpha; its hot
   spot; a number of its own (the hardware cursors' image is changed when
   it differs) */
#define PMAX 64
struct pimage { int w, h, hx, hy, serial; unsigned int px[]; };

#define TT(w) ((w)->bare ? 0 : TITLE)  /* its title bar's height */

#define ZQ(w) ((w)->zq > 4 ? (w)->zq : 4)
#define ZM(v, q) ((v) * (q) / 4)       /* the window's pixels to the screen's, at q */
#define ZD(v, q) ((v) * 4 / (q))       /* and back */
#define ZE(q) ((q) % 4 ? 1 : 0)        /* a fraction's blend reaches a pixel further */
#define SW(win) ZM((win)->w, ZQ(win))  /* its content's size on the screen */
#define SH(win) ZM((win)->h, ZQ(win))
#define ZOOM_MAX 16                     /* (quarters: four times) */
static const int zoom_steps[] = { 4, 5, 6, 7, 8, 12, 16 };
#define NZSTEPS 7
#define ZOOM_NEXT (-3)                  /* set_zoom's: the next step (the button) */
#define ZOOM_LESS (-1)                  /* one less, one more (the keys) */
#define ZOOM_MORE (-2)

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

/* the last time a window asked to wait less than the timer's period: the
   timer then checks every 10 ms (the kernel's resolution), for 2 s */
static long fast_until = 0;
static struct window * win;            /* MAXWIN, never moved: pointers into it are kept */
static int nwin = 0;                   /* those after it are not in use, and were not looked at */

/* a window's layers (display/1's layer, mynos-irm1): a rectangle of the
   window (x, y, w x h of its content; w or h 0: hidden) showing its own
   buffer (bw x bh, rows pitch pixels apart; n of them) from (ox, oy),
   over the window's content and video, in the order made (their ids);
   alpha: its pixels' alpha read (straight), else opaque. elem: the
   controller's element now (else drawn by displayd); rx..rh: the
   rectangle shown last (its lines written back from the caches again);
   show_ch..show_until: a show's answer held, as a window's */
#define MAXLAYERS 1024                 /* (room reserved, as the windows') */
struct dlayer {
  int used, id, win, x, y, w, h, bw, bh, pitch, n, shown, ox, oy, alpha, elem, elem_try, op;
  /* its view in its buffer from the offset, vw x vh (0: w x h, not
     scaled), scaled to its rectangle: smooth, else the nearest pixel */
  int vw, vh, smooth;
  /* its kernels across [0] and down [1] where has_kern (layer_kernel,
     mynos-zkyj): in place of smooth's or the nearest pixel's */
  int has_kern[2], kern[2][16];
  /* (kernels on a controller that normalises them, mynos-zkyj: their
     shape in 9 bits for it (kshape); what each pixel's weights add up to,
     an overlay of black over the layer (ovl, its alpha 1 - sum / G, made
     again when ovl_sig changes); G above one: the view brightened by G
     into gbuf, the two in turn (gk the one shown, gstale: shown again
     since) */
  int kshape[2][16];
  const char * why;                    /* (mynos-e704: why displayd composes it, if it does) */
  unsigned int * ovl; unsigned long ovl_phys; int ovl_blk, ovl_pitch, ovl_sig;
  unsigned int * gbuf[2]; unsigned long gphys[2]; int gblk[2], gpitch, gk, gstale, gain;
  unsigned int * buf[2];
  unsigned long phys[2];
  int blk[2];
  int due[2][2];                       /* (each buffer's rows to write back at its next show: rows_due) */
  int show_ch;
  unsigned int show_seq;
  long show_until;
};
static struct dlayer * lay;
static int nlay = 0;                   /* those after it were never used */
static int next_layer_id = 1;

/* displayd's own animations (display/1's animate, mynos-fvpy): a window
   (lid 0) or a layer going from where it was to (tx, ty) and/or to the
   opacity to, in ms milliseconds from t0, eased; flags 1 the place, 2
   the opacity */
#define MAXANIM 32
/* (lift: a fade-in that needs its window on a plane of its own, Intel's:
   not lifted, displayd would draw each step: ended at once, mynos-czfl) */
static struct anim { int used, win, lid, flags, fx, fy, fo, tx, ty, to, lift; long t0, ms; } anims[MAXANIM];

/* window w's layers shown, in the order made: their number, into ls */
static int layers_of(const struct window * w, struct dlayer ** ls)
{
  int i, j, n = 0, slot = (int)(w - win);
  for (i = 0; i < nlay; i++) {
    struct dlayer * l = &lay[i];
    if (!l->used || l->win != slot || l->shown < 0 || l->w <= 0 || l->h <= 0) continue;
    for (j = n++; j > 0 && ls[j - 1]->id > l->id; j--) ls[j] = ls[j - 1];
    ls[j] = l;
  }
  return n;
}

/* a layer's view's size in its buffer */
#define LVW(l) ((l)->vw ? (l)->vw : (l)->w)
#define LVH(l) ((l)->vh ? (l)->vh : (l)->h)

/* a layer's rectangle within its window's content: 0 if none */
static int layer_clip(const struct dlayer * l, const struct window * w, int * x0, int * y0, int * x1, int * y1)
{
  *x0 = l->x > 0 ? l->x : 0; *y0 = l->y > 0 ? l->y : 0;
  *x1 = l->x + l->w < w->w ? l->x + l->w : w->w; *y1 = l->y + l->h < w->h ? l->y + l->h : w->h;
  return *x0 < *x1 && *y0 < *y1;
}
static int order[MAXWIN], norder = 0;  /* bottom to top */
static int next_id = 1;
static int focus = -1;                 /* a window's slot */
/* the window that holds the pointer (hold_pointer, mynos-ep9e: a game that
   looks round with the mouse): the arrow not drawn, staying where it is, the
   window told how far the mouse goes. Only the one with the keys: whatever
   takes them lets the pointer go (let_go), and the program, told of the
   focus, asks again when it has them back. -1: none */
static int holder = -1;
static int holding(void);
static void let_go(void);
static void set_focus(int slot);
static int active = 0;                 /* the graphical session */
static int px = 512, py = 384, pbuttons = 0;
static int dragging = -1, drag_dx, drag_dy;
static int closing = -1;               /* the window whose close box is held */
/* a window being resized by its grip: the size asked so far (an outline
   shows it), and the pointer's distance from the corner */
static int resizing = -1, rs_w, rs_h, rs_dx, rs_dy;
#define GRIP 12
static int menu_open = 0;
static int waiters[16], nwaiters = 0;  /* wait_session's channels */
/* the session's end is told (stop's and wait_session's replies) only
   once the keys' thread has given the console back: told before, the
   shell resumed its prompt, set its raw mode, and the thread's last
   mode changes (each sends the whole mode) put line mode back over it:
   Tab and the arrows were letters (found with MyNOS BASIC's SYSTEM) */
static int ended[17], nended = 0;      /* channels to answer then */
static int keys_running = 0;           /* the keys' thread has the console */

static void reply_unit(int ch);
static void tell_ended(int ch)
{
  if (keys_running && nended < 17) ended[nended++] = ch;
  else reply_unit(ch);
}
/* a window that has the whole screen (fullscreen): no desktop, no top
   bar, no frame, no pointer; it gets the keys and the mouse. -1: none */
static int fullscreen = -1;
/* workspaces (mynos-3ko8, as GNOME's): each window on one of ndesks, the
   current one's windows shown; each workspace its own window on the
   whole screen (fullscreen is the current one's) and its focus */
#define MAXDESKS 8
#define SEATS 4                        /* (others' desktops, a workspace each beyond these, and the gate's) */
#define ALLDESKS (MAXDESKS + SEATS + 1)
#define DESK_GATE (MAXDESKS + SEATS)
static void draw_gate(void);
static void unlock_first(void);
static int users_read(void);
static void seat_gone(int k);
static void my_seat_damage(int x0, int y0, int x1, int y1);
static int was_active;                 /* (a session in memory: ended, its displayd goes) */
static int ndesks = 4, cur_desk = 0;
static int desk_fs[ALLDESKS] = { -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1 };
static int desk_focus[ALLDESKS] = { -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1 };

static long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000L + t.tv_nsec / 1000000L;
}

/* nobody at the keyboard or the mouse (wait_idle, mynos-o31g): when the
   last one touched them, in seconds (milliseconds wrap on i386 after 24
   days); one program waits, for idle_for seconds. The screen off
   (screen_off): the picture is composed, for the viewers, not shown */
static long last_input = 0;
static int idle_waiter = -1, idle_for = 0;
static int lock_due = 0;                /* the next key, or movement, finds the gate (mynos-t6ra.4) */
static int has_password(void);
static void gate_open(void);
static int screen_dark = 0;

static long now_s(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec;
}

static struct window * find(int id)
{
  int i;
  for (i = 0; i < nwin; i++)
    if (win[i].used && win[i].id == id) return &win[i];
  return NULL;
}

/* ---- composition ---- */

#define C_DESK_TOP   0x1B3A57
#define C_DESK_BOT   0x0E1B2A
#define C_BAR        0x111820
#define C_BAR_TEXT   0xE8EEF2
#define C_ACCENT     0xF29B38
#define C_TITLE_ON   0x2D6CA2
#define C_TITLE_OFF  0x4A5560
#define C_BORDER     0x0A0F14
#define C_MENU       0xF4F6F8
#define C_MENU_TEXT  0x1A2228

struct menu_item { const char * label; const char * program; const char * arg; };
static const struct menu_item menu[] = {
  { "Terminal", "/bin/terminal.byte" },
  { "Welcome", "/bin/welcome.byte" },
  { "Clock", "/bin/clock.byte" },
  { "Services", "/bin/services.byte" },
  { "Agent", "/bin/agent_window.byte" },
  { "Recordings", "/bin/recordings.byte" },
  { "System", "/bin/system.byte" },
  { "Files", "/bin/files.byte" },
  { "Tour", "/bin/tour.byte" },
  { "Log", "/bin/log_window.byte" },
  { "Packages", "/bin/packages.byte" },
  { "Applications", "/bin/apps.byte" },
  { "Text", "/bin/text.byte" },
  { "Ask MyNOS", "/bin/ask.byte" },
  { "Approvals", "/bin/approvals.byte" },
  { "Agents", "/bin/agents.byte" },
  { "Clipboard", "/bin/copied.byte" },
  { "Settings", "/bin/settings.byte" },
  { NULL, NULL },
  { "Exit", NULL },
  { "Reboot", "/bin/turnoff.byte", "-r" },
  { "Shut down", "/bin/turnoff.byte" },
  { "Switch user", NULL },             /* (the last: only where there are others) */
};
static int nusers;
static int mem_screen;
static int in_a_seat(void);            /* this desktop (-m) is at the screen, by the main displayd */
#define NMENU ((int)(sizeof menu / sizeof menu[0]) - (mem_screen ? !in_a_seat() : nusers < 2))
#define MENU_X 4
#define MENU_W 160
#define MENU_ITEM 22

/* the pointer's shapes, which a window asks for over itself (the request
   pointer): an arrow, a hand (links), a text I-beam, none. Each is PW x PH, its
   hot spot (where the pointer is) at column PHX of row 0. A window may give a
   picture of its own too (pointer_image) */
static const char * pointer_shapes[][18] = {
  { "    X           ", "    XX          ", "    X.X         ", "    X..X        ",
    "    X...X       ", "    X....X      ", "    X.....X     ", "    X......X    ",
    "    X.......X   ", "    X........X  ", "    X.........X ", "    X......XXXXX",
    "    X...X..X    ", "    X..XX..X    ", "    X.X  X..X   ", "    XX   X..X   ",
    "    X     X..X  ", "          XXX   " },
  { "    XX          ", "   X..X         ", "   X..X         ", "   X..X         ",
    "   X..XXX       ", "   X..X..XXX    ", "   X..X..X..XX  ", "XX X..X..X..X.X ",
    "X..X..........X ", "X...X.........X ", " X............X ", "  X...........X ",
    "  X..........X  ", "   X.........X  ", "   X........X   ", "    X.......X   ",
    "    X.......X   ", "    XXXXXXXXX   " },
  { "  XX.XX         ", "   .X.          ", "   .X.          ", "   .X.          ",
    "   .X.          ", "   .X.          ", "   .X.          ", "   .X.          ",
    "   .X.          ", "   .X.          ", "   .X.          ", "   .X.          ",
    "   .X.          ", "   .X.          ", "   .X.          ", "   .X.          ",
    "   .X.          ", "  XX.XX         " },
  /* none: a window that shows a pointer of its own (an emulator's guest) */
  { "                ", "                ", "                ", "                ",
    "                ", "                ", "                ", "                ",
    "                ", "                ", "                ", "                ",
    "                ", "                ", "                ", "                ",
    "                ", "                " },
  /* (displayd's own, not asked for by a window: over a resizable
     window's grip, and while one is resized; its tip the hot spot) */
  { "    XXXXXXX     ", "    X....X      ", "    X...X       ", "    X...X       ",
    "    X.XX.X      ", "    XX  X.X    X", "    X    X.X  XX", "          X.XX.X",
    "           X...X", "           X...X", "          X....X", "         XXXXXXX",
    "                ", "                ", "                ", "                ",
    "                ", "                " },
};
#define NPOINTERS 4                      /* those a window may ask for */
#define POINTER_NONE 3
#define POINTER_RESIZE 4
#define PW 16
#define PH 18
#define PHX 4
/* what the pointer covers, as composed under it: for the viewers that
   draw the pointer themselves (own_pointer: a VNC client's cursor) */
static unsigned int under[PMAX][PMAX];
/* where it was drawn, for those viewers' frames: its pixels there (drawn_w
   0: a hardware cursor, not in the picture) */
static unsigned char drawn_at[PMAX][PMAX];
static int drawn_x, drawn_y, drawn_w, drawn_h;
/* the rectangle that may hold it on the screen, to compose when it moves */
static int prect[4];

/* the top bar's tabs: the shown windows, in the order they were made */
#define DESKS_X 96
#define DESKS_W (ndesks > 1 ? ndesks * 18 + 8 : 0)   /* the workspaces' numbers */
#define TABS_X (DESKS_X + DESKS_W)
/* the clock's time zone: how many seconds ahead of UTC it is now, as timed
   says (time/1, zone; doc/decisions/time-zone.md). Asked with the network, not
   when the clock is drawn: timed reads a file */
static int zone_ahead;
/* the volume (soundd's), left of the clock, when there is sound */
#define VOL_W 64
#define VOL_X (W - 8 * 8 - 24 - VOL_W)
/* its panel: the volume's slider; the microphone's beside it when there
   is a microphone (sound/1's input_volume) */
#define VP_W (mic_level >= 0 ? 176 : 88)
#define VP_X (VOL_X + VOL_W / 2 - VP_W / 2)
#define VP_H 176
#define VP_T0 (TOP + 36)                 /* the slider: from 100 at the top */
#define VP_T1 (TOP + VP_H - 28)          /* to 0 at the bottom */
static int volume_level = -1;            /* -1: no sound service */
static int mic_level = -1;               /* -1: no microphone */
static int volume_open = 0, volume_drag = 0;   /* volume_drag: 1 the volume's, 2 the microphone's */
/* the network (mynos-7l5y), left of the volume (or of the clock): an
   icon that says whether MyNOS is on the Internet, on a local network
   only, or on none; a click, a panel with the details. A thread of its
   own asks netd and wifid every 5 s, and whether the Internet answers
   (a name resolved) every 30 s: the bar never waits for the network */
struct netinfo {
  int service;                           /* netd answers */
  char card[12];                         /* ne2k, virtio, genet, wifi */
  int link;
  char mac[20], addr[16], mask[16], gw[16], dns[48];
  int wifi_up, rssi;                     /* rssi: dBm, 0 unknown */
  int wifi_here;                         /* wifid serves wifictl (a Pi's Wi-Fi) */
  char ssid[33];
  int internet;                          /* 1 answers, 0 not, -1 not asked yet */
};
static struct netinfo net;               /* under lock */
static int net_open = 0, net_refresh = 0;
#define NET_W 28
#define NET_X ((volume_level >= 0 ? VOL_X : W - 8 * 8 - 24) - NET_W)
#define NP_W 312
#define NP_H 254                         /* at most (8 rows, the button): the area redrawn */
#define NP_HEIGHT (72 + 18 * net_rows() + (net_wifi() ? NP_BTN_H + 10 : 0))  /* its own */
/* the Wi-Fi's button, at the panel's foot: the Wi-Fi window (mynos-xfq8) */
#define NP_BTN_W 176
#define NP_BTN_H 24
#define NP_BTN_X (NP_X + 12)
#define NP_BTN_Y (TOP + NP_HEIGHT - NP_BTN_H - 12)
static int net_wifi(void);
#define NP_X (NET_X + NET_W - NP_W > 0 ? NET_X + NET_W - NP_W : 0)
static int viewers_open(void);           /* 0 none, 1 viewed, 2 with input */
/* the battery (acpid's "battery": a laptop's, mynos-gx3x.14.2), left of
   the network, when there is one: its charge drawn in an outline, the
   percentage, a flash while it charges; amber at 20%, red at 10% unless
   it charges. Asked by the network's thread every 15 s. Its panel: a
   click on it, or by itself when the charge falls to 10% (a warning:
   acpid turns the machine off when it is nearly empty), mynos-gx3x.14.2 */
struct batinfo { int batteries, percent, state, ac, remaining, full, rate, unit; };
static struct batinfo bat;               /* under lock */
static int bat_open = 0, bat_warned = 0; /* bat_open: 1 asked, 2 the warning */
#define BAT_W (bat.batteries > 0 ? 64 : 0)
#define BAT_X (NET_X - BAT_W)
#define BAT_CHANGED() compose(BAT_X, 0, BAT_X + BAT_W, TOP)
#define BP_W 312
#define BP_H 122
#define BP_X (BAT_X + BAT_W - BP_W > 0 ? BAT_X + BAT_W - BP_W : 0)
#define BAT_PANEL_CHANGED() compose(BP_X < BAT_X ? BP_X : BAT_X, 0, BP_X + BP_W + 1, TOP + BP_H + 2)
#define REM_W (viewers_open() ? 72 : 0)    /* SHARED / REMOTE, left of the battery */
#define REM_X (BAT_X - REM_W)
/* the processes that say this machine's services are being called from
   another machine (ipcd: doc/decisions/remote-ipc.md): IPC in the bar */
#define MAXIPC 4
static int ipc_pids[MAXIPC];
static int ipc_shown(void)
{
  int k;
  for (k = 0; k < MAXIPC; k++) if (ipc_pids[k] > 0) return 1;
  return 0;
}
#define IPC_W (ipc_shown() ? 40 : 0)       /* IPC, left of SHARED / REMOTE */
#define IPC_X (REM_X - IPC_W)
#define TABS_END (IPC_X - 8)
static void compose(int x0, int y0, int x1, int y1);
static int alpha_screen(void);
static void screen_copy(int x0, int y0, int x1, int y1);
static void gpu_lost_drop(void);
static int gpu_lost_now;
static void viewers_damage(int x0, int y0, int x1, int y1);
#define NET_CHANGED() compose(NP_X < NET_X ? NP_X : NET_X, 0, NET_X + NET_W + 1, TOP + NP_H + 2)
/* the top bar's tabs, a window each, by age. No narrower than TAB_MIN: of
   more windows than fit, a run with the focused one in it, and in the last
   place how many are left out (*more), which a click goes on to (*next) */
#define TAB_MIN 40
#define TABS 256
static int tabs(int * slots, int * more, int * next)
{
  static int all[MAXWIN];
  int n = 0, i, j, at = 0, from, room = (TABS_END - TABS_X) / TAB_MIN;
  if (room > TABS) room = TABS;
  if (room < 2) room = 2;
  for (i = 0; i < nwin; i++)
    if (win[i].used && win[i].shown && !win[i].popup) {
      for (j = n; j > 0 && win[all[j - 1]].id > win[i].id; j--) all[j] = all[j - 1];
      all[j] = i;
      n++;
    }
  *more = 0; *next = -1;
  if (n <= room) { memcpy(slots, all, n * sizeof slots[0]); return n; }
  room--;                                /* (the last place: how many more) */
  for (i = 0; i < n; i++) if (all[i] == focus) at = i;
  from = at / room * room;               /* by pages: tabs do not run under the pointer */
  j = n - from < room ? n - from : room;
  memcpy(slots, all + from, j * sizeof slots[0]);
  *more = n - j;
  *next = all[(from + j) % n];
  return j;
}

static void tab_rect(int k, int n, int * x0, int * x1)
{
  int w = (TABS_END - TABS_X) / (n > 0 ? n : 1);
  if (w > 170) w = 170;
  if (w < TAB_MIN) w = TAB_MIN;
  *x0 = TABS_X + k * w;
  *x1 = *x0 + w;
}

#define BAR_CHANGED() compose(0, 0, W, TOP)

/* the network's state: 2 the Internet answers, 1 a local network only, 0
   none (no netd, no address, the link or the Wi-Fi down) */
static int net_state(void)
{
  if (!net.service || !net.addr[0] || !strcmp(net.addr, "0.0.0.0") || !net.link) return 0;
  if (!strcmp(net.card, "wifi") && !net.wifi_up) return 0;
  return net.internet == 1 ? 2 : 1;
}

/* Wi-Fi's bars, from the signal: 4 to 1 (unknown: 4) */
static int net_bars(void)
{
  int r = net.rssi;
  return !r || r >= -55 ? 4 : r >= -65 ? 3 : r >= -75 ? 2 : 1;
}

/* the battery's icon: an outline 18 x 10 with its nub, filled to the
   charge; a flash over it while it charges; the percentage beside it */
static void draw_bat_icon(void)
{
  int x = BAT_X + 6, w, charging = (bat.state & 2) != 0;
  unsigned int c = C_BAR_TEXT;
  char v[16];
  if (bat.batteries <= 0) return;
  if (!charging && bat.percent >= 0 && bat.percent <= 10) c = 0xE06C6C;
  else if (!charging && bat.percent >= 0 && bat.percent <= 20) c = 0xE8B04A;
  fill(x, 7, x + 18, 8, c);                      /* the outline */
  fill(x, 16, x + 18, 17, c);
  fill(x, 7, x + 1, 17, c);
  fill(x + 17, 7, x + 18, 17, c);
  fill(x + 18, 10, x + 20, 14, c);               /* its nub */
  w = bat.percent >= 0 ? (14 * bat.percent + 50) / 100 : 0;
  if (w > 0) fill(x + 2, 9, x + 2 + w, 15, c);
  if (charging) {                                /* a flash, dark on the fill */
    unsigned int f = w >= 9 ? C_BAR : C_BAR_TEXT;
    fill(x + 9, 8, x + 11, 12, f);
    fill(x + 7, 11, x + 12, 13, f);
    fill(x + 8, 12, x + 10, 16, f);
  }
  if (bat.percent >= 0) snprintf(v, sizeof v, "%d%%", bat.percent);
  else snprintf(v, sizeof v, "?");
  text(x + 24, 4, v, 4, c, 0);
}

/* the battery's panel: its state, the charge, the time left (or to
   full) at the present rate; as a warning, a red title and what to do */
static void draw_bat_panel(void)
{
  int x = BP_X + 12, y = TOP + 34, k, warn = bat_open == 2;
  int charging = (bat.state & 2) != 0, discharging = !charging && (bat.state & 1);
  const char * u = bat.unit == 1 ? "mAh" : "mWh";
  char rows[4][2][64], v[96];
  fill(BP_X, TOP, BP_X + BP_W, TOP + BP_H, C_MENU);
  fill(BP_X, TOP + BP_H, BP_X + BP_W, TOP + BP_H + 1, C_BORDER);
  if (warn) fill(BP_X, TOP, BP_X + BP_W, TOP + 28, 0xB03A3A);
  text(x, TOP + 8, warn ? "Battery low" : "Battery", 12, warn ? 0xFFFFFF : C_MENU_TEXT, 1);
  if (warn) {
    text(x, y - 2, "Connect the charger: when nearly", (BP_W - 24) / 8, C_MENU_TEXT, 0);
    text(x, y + 14, "empty, MyNOS turns the machine off.", (BP_W - 24) / 8, C_MENU_TEXT, 0);
  } else {
    snprintf(v, sizeof v, "%s", charging ? "Charging" : discharging ? "On the battery" :
             bat.ac == 1 ? "On the mains, not charging" : "Neither charging nor discharging");
    text(x, y - 2, v, (BP_W - 24) / 8, C_MENU_TEXT, 0);
  }
  y += warn ? 34 : 24;
  k = 0;
  snprintf(rows[k][0], 64, "Charge");
  if (bat.percent >= 0 && bat.remaining >= 0 && bat.full > 0)
    snprintf(rows[k++][1], 64, "%d%% (%d of %d %s)", bat.percent, bat.remaining, bat.full, u);
  else snprintf(rows[k++][1], 64, bat.percent >= 0 ? "%d%%" : "unknown", bat.percent);
  if (bat.rate > 0 && bat.remaining >= 0 && (discharging || (charging && bat.full > bat.remaining))) {
    long mins = 60L * (discharging ? bat.remaining : bat.full - bat.remaining) / bat.rate;
    snprintf(rows[k][0], 64, discharging ? "Left" : "To full");
    snprintf(rows[k++][1], 64, "about %ld h %02ld min", mins / 60, mins % 60);
  }
  if (!warn) {
    snprintf(rows[k][0], 64, "Mains");
    snprintf(rows[k++][1], 64, bat.ac == 1 ? "connected" : bat.ac == 0 ? "not connected" : "unknown");
  }
  for (int i = 0; i < k && y < TOP + BP_H - 14; i++, y += 18) {
    text(x, y, rows[i][0], 10, 0x5A6670, 0);
    text(x + 88, y, rows[i][1], (BP_W - 112) / 8, C_MENU_TEXT, 0);
  }
}

/* the icon: Wi-Fi's bars, or a cable's three nodes; light on the
   Internet, amber on a local network only, grey with a cross on none */
static void draw_net_icon(void)
{
  int st = net_state(), x = NET_X + 6, i;
  unsigned int c = net_open ? 0xFFFFFF : st == 2 ? C_BAR_TEXT : st == 1 ? 0xE8B04A : 0x6A7580;
  if (net_open) fill(NET_X, 3, NET_X + NET_W, TOP - 4, C_TITLE_ON);
  if (!strcmp(net.card, "wifi") || (!net.service && net.wifi_here)) {   /* (a Pi's Wi-Fi, no address yet) */
    int lit = st ? net_bars() : 0;
    for (i = 0; i < 4; i++)
      fill(x + 4 * i, 18 - 3 - 3 * i, x + 4 * i + 3, 18, i < lit ? c : 0x3A4550);
  } else {
    fill(x + 5, 5, x + 11, 10, c);               /* the network above */
    fill(x + 7, 10, x + 9, 13, c);
    fill(x, 13, x + 16, 14, c);
    fill(x, 14, x + 2, 16, c);
    fill(x + 14, 14, x + 16, 16, c);
    fill(x - 2, 16, x + 4, 20, c);               /* two machines below */
    fill(x + 12, 16, x + 18, 20, c);
  }
  if (!st)                                       /* none: a cross */
    for (i = 0; i < 5; i++) {
      fill(x + 12 + i, 3 + i, x + 13 + i, 4 + i, 0xE06C6C);
      fill(x + 16 - i, 3 + i, x + 17 - i, 4 + i, 0xE06C6C);
    }
}

/* the panel's rows of details: the card, the network (Wi-Fi's name and
   signal; QEMU's user network), the addresses */
static int net_qemu(void)
{
  return !strcmp(net.addr, "10.0.2.15") && !strcmp(net.gw, "10.0.2.2");
}
/* the button: on a Pi with a Wi-Fi, also when the cable is the network
   (to turn the Wi-Fi on again), and when netd does not answer: it holds
   its requests until it has an address, which on the Wi-Fi comes only
   once a network is joined (mynos-xfq8) */
static int net_wifi(void)
{
  return net.wifi_here || (net.service && !strcmp(net.card, "wifi"));
}
static int net_rows(void)
{
  if (!net.service) return 0;
  return 6 + (!strcmp(net.card, "wifi") ? 2 : net_qemu() ? 1 : 0);
}

/* the panel under the icon: what there is to know */
static void draw_net(void)
{
  int st = net_state(), y = TOP + 34, x = NP_X + 12, k = 0, wifi = !strcmp(net.card, "wifi");
  int h = NP_HEIGHT;
  char v[96];
  const char * rows[8][2];
  char card[64], sig[40];
  fill(NP_X, TOP, NP_X + NP_W, TOP + h, C_MENU);
  fill(NP_X, TOP + h, NP_X + NP_W, TOP + h + 1, C_BORDER);
  text(x, TOP + 8, "Network", 12, C_MENU_TEXT, 1);
  if (!net.service && net.wifi_here && net.wifi_up)
    snprintf(v, sizeof v, "Waiting for an address (DHCP)");
  else if (!net.service && net.wifi_here) snprintf(v, sizeof v, "Not connected: choose a network");
  else if (!net.service) snprintf(v, sizeof v, "Not connected: no network service");
  else if (st == 2) snprintf(v, sizeof v, "On the Internet");
  else if (st == 1) snprintf(v, sizeof v, net.internet < 0 ? "On a local network (the Internet: asking)"
                                                         : "On a local network: no Internet");
  else if (wifi && !net.wifi_up) snprintf(v, sizeof v, "Not connected to the Wi-Fi");
  else if (!net.link) snprintf(v, sizeof v, "Not connected: no link (the cable?)");
  else snprintf(v, sizeof v, "Not connected: no address (DHCP)");
  fill(x, y - 2, x + 6, y + 12, st == 2 ? 0x3FA45A : st == 1 ? 0xE8B04A : 0xE06C6C);
  text(x + 12, y - 2, v, (NP_W - 36) / 8, C_MENU_TEXT, 0);
  y += 26;
  if (net.service) {
    snprintf(card, sizeof card, "%s",
             !strcmp(net.card, "ne2k") ? "NE2000" : !strcmp(net.card, "virtio") ? "virtio-net" :
             !strcmp(net.card, "genet") ? "Ethernet (GENET)" : wifi ? "Wi-Fi" :
             net.card[0] ? net.card : "?");
    rows[k][0] = "Card"; rows[k++][1] = card;
    if (!wifi && net_qemu()) { rows[k][0] = "Network"; rows[k++][1] = "QEMU's user network"; }
    if (wifi) {
      rows[k][0] = "Network"; rows[k++][1] = net.ssid[0] ? net.ssid : "(none)";
      if (net.rssi)
        snprintf(sig, sizeof sig, "%d dBm, %s", net.rssi,
                 net.rssi >= -60 ? "good" : net.rssi >= -70 ? "fair" : "weak");
      else snprintf(sig, sizeof sig, "unknown");
      rows[k][0] = "Signal"; rows[k++][1] = sig;
    }
    rows[k][0] = "Address"; rows[k++][1] = net.addr;
    rows[k][0] = "Netmask"; rows[k++][1] = net.mask;
    rows[k][0] = "Gateway"; rows[k++][1] = net.gw;
    rows[k][0] = "DNS"; rows[k++][1] = net.dns;
    rows[k][0] = "MAC"; rows[k++][1] = net.mac;
  }
  for (int i = 0; i < k; i++, y += 18) {
    text(x, y, rows[i][0], 9, 0x6A7580, 0);
    text(x + 80, y, rows[i][1], (NP_W - 104) / 8, C_MENU_TEXT, 0);
  }
  if (net_wifi()) {                    /* the networks in range, joining one */
    fill(NP_BTN_X, NP_BTN_Y, NP_BTN_X + NP_BTN_W, NP_BTN_Y + NP_BTN_H, C_TITLE_ON);
    text(NP_BTN_X + 12, NP_BTN_Y + 4, "Wi-Fi networks...", 20, 0xFFFFFF, 1);
  }
}

static int desk_part;                   /* 0 all, 1 the background only (the desktop element's), 2 the bar only */
static void draw_desktop(void)
{
  int y;
  if (desk_part == 2) goto bar;
  for (y = cy0; y < cy1; y++) {
    /* a vertical gradient */
    int t = y * 256 / H;
    int r = (((C_DESK_TOP >> 16) & 255) * (256 - t) + ((C_DESK_BOT >> 16) & 255) * t) >> 8;
    int g = (((C_DESK_TOP >> 8) & 255) * (256 - t) + ((C_DESK_BOT >> 8) & 255) * t) >> 8;
    int b = ((C_DESK_TOP & 255) * (256 - t) + (C_DESK_BOT & 255) * t) >> 8;
    unsigned int c = (r << 16) | (g << 8) | b | tgt_a;
    unsigned int * p = tpx(cx0, y);
    int x;
    for (x = cx0; x < cx1; x++) *p++ = c;
  }
  if (logo) {                          /* the logo, faint, above the line */
    int lx = W - logo_w - 24, ly = H - logo_h - 36, x;
    for (y = (ly > cy0 ? ly : cy0); y < ly + logo_h && y < cy1; y++)
      for (x = (lx > cx0 ? lx : cx0); x < lx + logo_w && x < cx1; x++) {
	int a = (255 - logo[(y - ly) * logo_w + (x - lx)]) * 40 / 255;
	unsigned int d = *tpx(x, y);
	if (!a) continue;
	*tpx(x, y) = tgt_a |
	  ((((d >> 16) & 255) * (255 - a) + 0xD8 * a) / 255) << 16 |
	  ((((d >> 8) & 255) * (255 - a) + 0xE6 * a) / 255) << 8 |
	  (((d & 255) * (255 - a) + 0xF0 * a) / 255);
      }
  }
  text(W - 8 * 30 - 16, H - 28, "MyNOS \xc2\xb7 OCaml on a microkernel", 40, 0x5F7A90, 0);
  if (desk_part == 1) return;
 bar:
  /* the top bar */
  fill(0, 0, W, TOP, C_BAR);
  fill(0, TOP - 1, W, TOP, 0x000000);
  fill(8, 6, 12, 18, C_ACCENT);
  text(18, 4, "MyNOS", 10, C_BAR_TEXT, 1);
  if (ndesks > 1) {                    /* the workspaces' numbers, the current lit */
    int k;
    for (k = 0; k < ndesks; k++) {
      char d[2] = { (char)('1' + k), 0 };
      int x0 = DESKS_X + k * 18;
      if (k == cur_desk) fill(x0, 3, x0 + 16, TOP - 4, C_TITLE_ON);
      text(x0 + 4, 4, d, 1, k == cur_desk ? 0xFFFFFF : C_BAR_TEXT, k == cur_desk);
    }
  }
  {                                    /* a tab for each window */
    int slots[TABS], more, next, n = tabs(slots, &more, &next), k, x0, x1;
    if (more) {
      char m[16];
      snprintf(m, sizeof m, "+%d", more);
      tab_rect(n, n + 1, &x0, &x1);
      text(x0 + 6, 4, m, 5, C_BAR_TEXT, 1);
    }
    for (k = 0; k < n; k++) {
      struct window * t = &win[slots[k]];
      tab_rect(k, more ? n + 1 : n, &x0, &x1);
      fill(x0, 3, x1 - 4, TOP - 4, slots[k] == focus ? C_TITLE_ON : t->asks ? 0x8A5A1C : 0x26313B);
      text(x0 + 6, 4, t->title, (x1 - x0 - 14) / 8, slots[k] == focus ? 0xFFFFFF : 0xB8C2CC,
	   slots[k] == focus);
    }
  }
  {
    char clock[16];
    time_t t = time(NULL) + __atomic_load_n(&zone_ahead, __ATOMIC_RELAXED);
    struct tm tm;
    gmtime_r(&t, &tm);
    snprintf(clock, sizeof clock, "%02d:%02d:%02d", tm.tm_hour, tm.tm_min, tm.tm_sec);
    text(W - 8 * 8 - 12, 4, clock, 8, C_BAR_TEXT, 0);
  }
  if (volume_level >= 0) {             /* a loudspeaker, and the volume */
    char v[16];
    int i, c = volume_open ? 0xFFFFFF : C_BAR_TEXT, x = VOL_X + 6;
    if (volume_open) fill(VOL_X, 3, VOL_X + VOL_W, TOP - 4, C_TITLE_ON);
    fill(x, 10, x + 4, 15, c);
    for (i = 0; i < 5; i++) fill(x + 4 + i, 10 - i, x + 5 + i, 15 + i, c);
    if (volume_level > 0) fill(x + 11, 11, x + 12, 14, c);
    if (volume_level > 50) fill(x + 13, 9, x + 14, 16, c);
    snprintf(v, sizeof v, "%d%%", volume_level);
    text(VOL_X + 26, 4, v, 4, c, 0);
  }
  draw_net_icon();
  draw_bat_icon();
  if (viewers_open()) {                /* the screen is read, or driven, from elsewhere */
    int v = viewers_open();
    fill(REM_X + 2, 3, REM_X + REM_W - 4, TOP - 4, v == 2 ? 0xB0452E : 0x2F5F7F);
    text(REM_X + 8, 4, v == 2 ? "REMOTE" : "SHARED", 6, 0xFFFFFF, 1);
  }
  if (ipc_shown()) {                   /* services called from another machine */
    fill(IPC_X + 2, 3, IPC_X + IPC_W - 4, TOP - 4, 0x2F7F4F);
    text(IPC_X + 8, 4, "IPC", 3, 0xFFFFFF, 1);
  }
}

/* the volume's panel, under the bar: a slider, the microphone's beside it */
static void slider(int cx, int level, const char * label)
{
  int y = VP_T1 - (VP_T1 - VP_T0) * level / 100;
  char v[16];
  text(cx - 4 * (int)strlen(label), TOP + 8, label, 8, C_MENU_TEXT, 1);
  fill(cx - 3, VP_T0, cx + 3, VP_T1, 0xC0C8D0);
  fill(cx - 3, y, cx + 3, VP_T1, C_TITLE_ON);
  fill(cx - 12, y - 4, cx + 12, y + 4, C_ACCENT);
  snprintf(v, sizeof v, "%d%%", level);
  text(cx - 4 * (int)strlen(v), VP_T1 + 6, v, 5, C_MENU_TEXT, 0);
}

static void draw_volume(void)
{
  fill(VP_X, TOP, VP_X + VP_W, TOP + VP_H, C_MENU);
  fill(VP_X, TOP + VP_H, VP_X + VP_W, TOP + VP_H + 1, C_BORDER);
  slider(VP_X + 44, volume_level, "Volume");
  if (mic_level >= 0) slider(VP_X + 132, mic_level, "Mic");
}

/* a sound/1 request with one int or none (14, input: its channels
   answered): its first int (14: its second); -1 when there is no sound
   service, or it does not answer within half a second */
static int sound_ask(int kind, int level)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int port = mynos_registryLookUp("sound"), ch, res = -1;
  long long v;
  if (port < 0) return -1;
  wire_writer_init(&w);
  wire_put_cstring(&w, "sound/1");
  wire_put_int(&w, kind);
  if (kind != 14) wire_put_int(&w, level);
  if (w.error || (ch = mynos_connectToPort(port)) < 0) { wire_writer_free(&w); return -1; }
  mynos_send(ch, w.buf, w.len, 0);
  wire_writer_free(&w);
  if (mynos_recv(ch, &msg, 0, 500) < 0) { mynos_freeChannel(ch); return -1; }
  mynos_freeChannel(ch);
  wire_reader_init(&r, msg->start, msg->size);
  if (wire_get_int(&r) == 0) {
    v = wire_get_int(&r);
    if (kind == 14) v = wire_get_int(&r);
    if (!r.error) res = (int)v;
  }
  mynos_freeMsg(&msg);
  return res;
}

/* sound/1's volume (case 6): set it (0 to 100) or ask it (-1); -1 when
   there is no sound service */
static int sound_volume(int level) { return sound_ask(6, level); }

/* the microphone's level (input_volume, case 20), when there is a
   microphone (input, case 14: its channels): -1 when there is none */
static int mic_volume(int level) { return sound_ask(14, 0) > 0 ? sound_ask(20, level) : -1; }

/* a request to a service, its reply within ms: 0 and *m (to free), or
   -1 (no such service, no answer) */
static int ask_service(const char * service, wire_writer * w, int ms, mynos_msg_t ** m)
{
  int port = mynos_registryLookUp((char *)service), ch;
  if (port < 0 || w->error || (ch = mynos_connectToPort(port)) < 0) {
    wire_writer_free(w);
    return -1;
  }
  mynos_send(ch, w->buf, w->len, 0);
  wire_writer_free(w);
  if (mynos_recv(ch, m, 0, ms) < 0) { mynos_freeChannel(ch); return -1; }
  mynos_freeChannel(ch);
  return 0;
}

/* a request of [proto], case [kind], with a string argument or none: the
   reply's reader on *r (0, the message to free in *m), or -1 (an error
   reply too) */
static int ask_case(const char * service, const char * proto, int kind, const char * arg,
                    int ms, mynos_msg_t ** m, wire_reader * r)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_put_cstring(&w, proto);
  wire_put_int(&w, kind);
  if (arg) wire_put_cstring(&w, arg);
  if (ask_service(service, &w, ms, m) < 0) return -1;
  wire_reader_init(r, (*m)->start, (*m)->size);
  if (wire_get_int(r) != 0 || r->error) { mynos_freeMsg(m); return -1; }
  return 0;
}

static void zone_read(void)
{
  mynos_msg_t * m;
  wire_reader r;
  char name[64], called[32];
  if (ask_case("time", "time/1", 2, NULL, 1000, &m, &r) == 0) {
    int ahead;
    wire_get_cstring(&r, name, sizeof name);
    wire_get_cstring(&r, called, sizeof called);
    ahead = (int)wire_get_int(&r);
    if (!r.error && ahead > -100000 && ahead < 100000) __atomic_store_n(&zone_ahead, ahead, __ATOMIC_RELAXED);
    mynos_freeMsg(&m);
  }
}

static void * net_thread(void * arg)
{
  long last_check = -100000, last_bat = -100000;
  (void)arg;
  for (;;) {
    struct netinfo n;
    mynos_msg_t * m;
    wire_reader r;
    int i, refresh;
    zone_read();
    if (now_ms() - last_bat >= 15000 && !mem_screen) users_read();   /* (who may be at the screen) */
    if (now_ms() - last_bat >= 15000) {          /* the battery, every 15 s */
      struct batinfo b = { 0, -1, 0, -1, -1, -1, -1, -1 };
      last_bat = now_ms();
      if (ask_case("battery", "battery/1", 0, NULL, 1000, &m, &r) == 0) {
        b.batteries = (int)wire_get_int(&r);
        b.percent = (int)wire_get_int(&r);
        b.state = (int)wire_get_int(&r);
        b.ac = (int)wire_get_int(&r);
        b.remaining = (int)wire_get_int(&r);
        b.full = (int)wire_get_int(&r);
        b.rate = (int)wire_get_int(&r);
        b.unit = (int)wire_get_int(&r);
        if (r.error) b.batteries = 0;
        mynos_freeMsg(&m);
      }
      pthread_mutex_lock(&lock);
      if (memcmp(&b, &bat, sizeof b)) {
        int moved = (b.batteries > 0) != (bat.batteries > 0);
        int low = b.batteries > 0 && !(b.state & 2) && (b.state & 1) && b.ac != 1 &&
                  b.percent >= 0 && b.percent <= 10;
        if (bat_open) BAT_PANEL_CHANGED();       /* (the old panel's place) */
        bat = b;
        if (low && !bat_warned) {                /* the warning, once a discharge */
          bat_warned = 1;
          bat_open = 2;
        } else if (!low && (b.state & 2 || b.ac == 1 || b.percent > 12)) {
          bat_warned = 0;
          if (bat_open == 2) bat_open = 0;       /* (charging: no more warning) */
        }
        if (b.batteries <= 0) bat_open = 0;
        if (moved) BAR_CHANGED(); else BAT_CHANGED();
        if (bat_open) BAT_PANEL_CHANGED();
      }
      pthread_mutex_unlock(&lock);
    }
    memset(&n, 0, sizeof n);
    n.link = 1;
    if (ask_case("net", "net/1", 0, NULL, 2000, &m, &r) == 0) {   /* config */
      wire_get_cstring(&r, n.mac, sizeof n.mac);
      wire_get_cstring(&r, n.addr, sizeof n.addr);
      wire_get_cstring(&r, n.mask, sizeof n.mask);
      wire_get_cstring(&r, n.gw, sizeof n.gw);
      wire_get_cstring(&r, n.dns, sizeof n.dns);
      n.service = !r.error;
      mynos_freeMsg(&m);
    }
    if (n.service && ask_case("net", "net/1", 15, NULL, 2000, &m, &r) == 0) {   /* interface */
      wire_get_cstring(&r, n.card, sizeof n.card);
      n.link = (int)wire_get_int(&r);
      if (r.error) { n.card[0] = 0; n.link = 1; }
      mynos_freeMsg(&m);
    }
    n.wifi_here = mynos_registryLookUp((char *)"wifictl") >= 0;
    if ((n.service && !strcmp(n.card, "wifi")) || (!n.service && n.wifi_here)) {
      if (ask_case("wifi", "wifi/1", 2, NULL, 2000, &m, &r) == 0) {   /* status */
        n.wifi_up = (int)wire_get_int(&r);
        wire_get_cstring(&r, n.ssid, sizeof n.ssid);
        mynos_freeMsg(&m);
      }
      if (ask_case("wifi", "wifi/1", 4, NULL, 2000, &m, &r) == 0) {   /* signal */
        n.rssi = (int)wire_get_int(&r);
        if (r.error) n.rssi = 0;
        mynos_freeMsg(&m);
      }
    }
    pthread_mutex_lock(&lock);
    n.internet = !strcmp(n.addr, net.addr) ? net.internet : -1;
    refresh = net_refresh;
    net_refresh = 0;
    pthread_mutex_unlock(&lock);
    /* the Internet: a name resolved (through the network's DNS), every
       30 s, at once when the address changed or the panel opened */
    if (n.service && n.addr[0] && strcmp(n.addr, "0.0.0.0") && n.link &&
        (n.internet < 0 || refresh || now_ms() - last_check >= 30000)) {
      last_check = now_ms();
      n.internet = ask_case("net", "net/1", 2, "example.com", 8000, &m, &r) == 0;
      if (n.internet) mynos_freeMsg(&m);
    }
    pthread_mutex_lock(&lock);
    if (memcmp(&n, &net, sizeof n)) {
      int bar = net_state() != 0;
      net = n;
      if (bar != (net_state() != 0)) BAR_CHANGED();
      NET_CHANGED();
    }
    pthread_mutex_unlock(&lock);
    for (i = 0; i < 50; i++) {                   /* 5 s, or a click on the icon */
      mynos_sleep(100000);
      if (net_refresh) break;
    }
  }
  return NULL;
}

/* ---- video layers (mynos-lm9z.11.2): a window's rectangle shown from a
   picture the display controller reads, scaled and converted there (a Pi
   5's HVS: hvs6.c), under the screen: the window's pixels there are holes
   (HOLE: alpha 0 on the screen), so that whatever is drawn over them (a
   menu, another window, the pointer) covers the video. The window's
   program asks for it (video_layer: a token), gives the token to who makes
   the pictures (mediad), which asks for their memory (video_frames:
   pictures of YUV 4:2:0, shared) and says which one to show
   (video_show). Where there is no such controller, video_layer says so,
   and the program draws the pictures itself, as before. ---- */

#define HOLE 0xFE000000u               /* a back buffer's pixel: the layer's */
#define WHOLE 0xFD000000u              /* a back buffer's pixel: a window element's (mynos-6acg) */
static int wplanes;                    /* this session's windows may be the controller's elements */
/* (mynos-9tjt) refused (no memory for an element's buffer, too many
   windows, the controller): composed by displayd meanwhile, tried again
   at wplanes_retry (ms), the wait doubling from 5 s to a minute, at once
   when a window goes; wplanes_session: this session may have them */
static int wplanes_session, wplanes_back = 5000, wplanes_again;
static char wins_why[160];             /* (mynos-e704) the last refusal, said */
static char contents_why[160];         /* (the contents left out of the list: why) */
static long wplanes_retry;
static int nplanes;                    /* windows shown as elements now */
#define VL_SLOTS_MAX 4
#define VL_POOLS 4
#define VL_AT 1000                     /* a layer's slot: a pool's picture (at) */
static struct vlayer {
  int used, window, token;
  int far;                             /* the main displayd's layer, for a window of this one shown in a
                                          seat: here its place and its holes only */
  int x, y, w, h;                      /* in the window, its own pixels */
  unsigned char * frames;              /* the pictures (mynos_dmaAlloc's): */
  unsigned long phys, bytes;           /* kept for the next video: never freed */
  int pw, ph, pitch, slots;            /* the pictures' size, Y's pitch */
  unsigned long frame;                 /* one picture's bytes */
  int slot;                            /* the one shown, or -1: none yet; VL_AT: at */
  int colours;                         /* its colours (vl_picture's) */
  int set[8];                          /* what hvs6 was told last */
  /* pools the decoder writes its pictures into, shown where they are
     (video_pool, video_show_at: mynos-lm9z.11.5): kept for the next video */
  unsigned char * pool[VL_POOLS];
  unsigned long pool_phys[VL_POOLS], pool_bytes[VL_POOLS];
  int pools_given;                     /* this video's (from 0 at video_layer) */
  struct vl_picture at;                /* the picture shown in a pool */
  int at_seq;
} vls[VL_LAYERS];
static int next_token = 0x5a17;
static int holes_live;                 /* a layer shows: the copy to the screen looks for HOLE */

static struct window * find(int id);
static void full_geometry(struct window * w, int * q, int * ox, int * oy);

/* the windows (bottom to top) for the controller (mynos-6acg): told
   when they changed. 1 if told; 2 if refused (then no windows as
   elements this session: the screen to compose again whole); 0 */
static int emode(void);
#define VL_WINDOWS 16
static struct vl_window wins_told[VL_WINDOWS];
static int nwins_told = -1;
/* the desktop's element (mynos-6acg): the background (desk_part 1),
   drawn once a session */
static unsigned int * dbuf;
static unsigned long dbuf_phys;
static int dbuf_blk = -1, dbuf_s;

static void draw_window(struct window * w, int focused);
static unsigned int * dma_get_cached(int pages, int * blk, unsigned long * phys);
static void dma_put(int blk);
static int kern_split(struct dlayer * l);
static void eb_free(struct window * w);
static void layers_draw(struct window * w, int ox, int oy, int q, int which);

/* the windows as elements: displayd's, this session, unless one has the
   whole screen (then composed by displayd, as before) */
static int emode(void)
{
  return wplanes && dbuf && cur_desk != DESK_GATE && !(fullscreen >= 0 && win[fullscreen].used);
}

/* a window's element buffer drawn within (x0, y0)-(x1, y1) of the screen
   (its frame, its content, its video's holes), all of it transparent
   first if whole */
static long long stats_us(void);
static void stats_eb(long long us, long long px);
static void dcache_clean(const void * p, size_t n);
static void lift_sync(void);
static void video_sync(void);
static int lift_busy, lift_again;
static void eb_draw(struct window * w, int x0, int y0, int x1, int y1, int whole)
{
  int sx0 = cx0, sy0 = cy0, sx1 = cx1, sy1 = cy1, ex = w->x - 1, ey = w->y - TT(w) - 1;
  long long st0 = stats_us();
  /* (two buffers: a window lifted onto an Intel plane, or an element of
     the Pis', its frame and what displayd composes into it (attach and
     damage: Orpheus's controls)): drawn while the controller reads the
     other; the Pi 400 2026-12-21: flicker where it was drawn under the
     scan, worse with the screen shrunk. A frame alone too, its content an
     element of its own: its title, cleared and drawn again under the scan
     at each change of focus) */
  int dbl = (w->lifted && vl_has_lift()) || (!w->lifted && emode() && vl_has_shown());
  if (!w->eb) return;
  if (dbl && !w->eb2) {                  /* (its second buffer) */
    int pages = (w->eb_s * w->eb_h * 4 + 4095) / 4096;
    if ((w->eb2 = dma_get_cached(pages, &w->eb2_blk, &w->eb2_phys))) {
      memcpy(w->eb2, w->eb, (size_t)w->eb_s * w->eb_h * 4);
      dcache_clean(w->eb2, (size_t)w->eb_s * w->eb_h * 4);
      w->ebp_set = 0;
    }
  }
  if (dbl && w->eb2) {
    /* (into the buffer the plane does not show, once it has left it; with
       the rectangle drawn last, which that one lacks; then the two
       swapped and the plane told: switched at the next frame's start) */
    unsigned int * t; unsigned long tp; int tb;
    int ux0 = x0, uy0 = y0, ux1 = x1, uy1 = y1;
    if (w->lifted) vl_lift_wait();
    else {                               /* (the Pis: the list showing the other taken, a frame at most) */
      unsigned int asked;
      int t;
      for (t = 0; t < 25 && vl_shown(&asked) != asked; t++) mynos_sleep(1000);
    }
    if (w->ebp_set) {
      if (w->ebp_x0 < ux0) ux0 = w->ebp_x0;
      if (w->ebp_y0 < uy0) uy0 = w->ebp_y0;
      if (w->ebp_x1 > ux1) ux1 = w->ebp_x1;
      if (w->ebp_y1 > uy1) uy1 = w->ebp_y1;
    } else { ux0 = ex; uy0 = ey; ux1 = ex + w->eb_w; uy1 = ey + w->eb_h; whole = 1; }
    w->ebp_x0 = x0; w->ebp_y0 = y0; w->ebp_x1 = x1; w->ebp_y1 = y1; w->ebp_set = 1;
    t = w->eb; w->eb = w->eb2; w->eb2 = t;
    tp = w->eb_phys; w->eb_phys = w->eb2_phys; w->eb2_phys = tp;
    tb = w->eb_blk; w->eb_blk = w->eb2_blk; w->eb2_blk = tb;
    x0 = ux0; y0 = uy0; x1 = ux1; y1 = uy1;
  }
  if (!dbl) w->ebp_set = 0;              /* (the other buffer knows nothing of this: whole at its next) */
  cx0 = x0 > ex ? x0 : ex; cy0 = y0 > ey ? y0 : ey;
  cx1 = x1 < ex + w->eb_w ? x1 : ex + w->eb_w; cy1 = y1 < ey + w->eb_h ? y1 : ey + w->eb_h;
  if (cx0 < cx1 && cy0 < cy1) {
    tgt = w->eb; tgt_stride = w->eb_s; tgt_ox = ex; tgt_oy = ey;
    if (whole) { tgt_a = 0; fill(cx0, cy0, cx1, cy1, 0); }
    tgt_a = 0xFF000000u;
    draw_window(w, w == &win[focus]);
    tgt = NULL; tgt_a = 0;
    /* (drawn through the caches: the rows written back for the controller) */
    dcache_clean(w->eb + (size_t)(cy0 - ey) * w->eb_s, (size_t)(cy1 - cy0) * w->eb_s * 4);
    stats_eb(stats_us() - st0, (long long)(cx1 - cx0) * (cy1 - cy0));
  }
  cx0 = sx0; cy0 = sy0; cx1 = sx1; cy1 = sy1;
  if (dbl && w->eb2) {                   /* (the plane, or the element, on the buffer just drawn) */
    if (w->lifted) { if (lift_busy) lift_again = 1; else lift_sync(); }
    else video_sync();
  }
}

/* what a window's frame shows: drawn again when it changes */
static unsigned int eb_signature(const struct window * w)
{
  unsigned int h = 2166136261u;
  const char * t;
  h = (h ^ (unsigned)(w == &win[focus])) * 16777619u;
  h = (h ^ (unsigned)(closing >= 0 && w == &win[closing])) * 16777619u;
  h = (h ^ (unsigned)ZQ(w)) * 16777619u;
  h = (h ^ (unsigned)SW(w)) * 16777619u;
  h = (h ^ (unsigned)SH(w)) * 16777619u;
  h = (h ^ (unsigned)w->resizable) * 16777619u;
  h = (h ^ (unsigned)w->bare) * 16777619u;
  for (t = w->title; *t; t++) h = (h ^ (unsigned char)*t) * 16777619u;
  return h | 1;
}

/* the window's element buffer at its size, drawn whole if its frame
   changed: 0, or -1 (no DMA memory) */
static int eb_ready(struct window * w)
{
  int ew = SW(w) + 6, eh = SH(w) + TT(w) + 6, es = (ew + 15) & ~15;
  unsigned int sig = eb_signature(w);
  if (!w->eb || w->eb_w != ew || w->eb_h != eh) {
    int pages = (es * eh * 4 + 4095) / 4096;
    eb_free(w);
    if (!(w->eb = dma_get_cached(pages, &w->eb_blk, &w->eb_phys))) return -1;
    w->eb_s = es; w->eb_w = ew; w->eb_h = eh;
    w->eb_sig = 0;
  }
  if (sig != w->eb_sig) {
    w->eb_sig = sig;                     /* (said before: eb_draw may come back here) */
    eb_draw(w, w->x - 1, w->y - TT(w) - 1, w->x - 1 + ew, w->y - TT(w) - 1 + eh, 1);
  }
  return 0;
}

/* the desktop's element drawn (the session's start): 0, or -1 */
static int desk_ready(void)
{
  int sx0 = cx0, sy0 = cy0, sx1 = cx1, sy1 = cy1;
  if (!dbuf) {
    dbuf_s = (W + 15) & ~15;
    if (!(dbuf = dma_get_cached((dbuf_s * H * 4 + 4095) / 4096, &dbuf_blk, &dbuf_phys))) return -1;
  }
  cx0 = 0; cy0 = 0; cx1 = W; cy1 = H;
  tgt = dbuf; tgt_stride = dbuf_s; tgt_ox = 0; tgt_oy = 0; tgt_a = 0xFF000000u;
  desk_part = 1;
  draw_desktop();
  desk_part = 0;
  tgt = NULL; tgt_a = 0;
  dcache_clean(dbuf, (size_t)dbuf_s * H * 4);
  cx0 = sx0; cy0 = sy0; cx1 = sx1; cy1 = sy1;
  return 0;
}

/* the elements (bottom to top) for the controller (mynos-6acg): the
   desktop, each window; with a window on the whole screen, only its
   video's place. Told when they changed. 1 if told; 2 if refused (then
   displayd composes everything again this session); 0 */
/* the elements' list into ws: its length (-1: too many; -2: no DMA
   memory); planes, the windows' elements. content: a window showing a
   buffer of displayd's gets it as an element of its own over its frame's
   (opaque, unscaled; as many as there is room for, the lowest windows
   first): celem_try */
static int windows_list(struct vl_window * ws, int full, int content, int * planes)
{
  int n = 0, i, k, left = 0;
  for (i = 0; i < norder; i++) left += win[order[i]].used && win[order[i]].shown;
  *planes = 0;
  if (!full) {
    memset(&ws[0], 0, sizeof ws[0]);
    ws[0].phys = dbuf_phys; ws[0].pitch = dbuf_s * 4; ws[0].w = W; ws[0].h = H; ws[0].video = -1; ws[0].alpha = 255;
    n = 1;
  }
  for (i = 0; i < norder; i++) {
    struct window * w = &win[order[i]];
    if (!w->used || !w->shown) continue;
    w->celem_try = 0;
    for (k = 0; k < nlay; k++) if (lay[k].used && lay[k].win == (int)(w - win)) lay[k].elem_try = 0;
    left--;
    if (full && w != &win[fullscreen]) continue;
    if (n == VL_WINDOWS) return -1;
    memset(&ws[n], 0, sizeof ws[n]);
    ws[n].video = w->video;
    if (!full) {
      if (eb_ready(w) < 0) return -2;
      ws[n].phys = w->eb_phys; ws[n].pitch = w->eb_s * 4;
      ws[n].w = w->eb_w; ws[n].h = w->eb_h; ws[n].x = w->x - 1; ws[n].y = w->y - TT(w) - 1;
      ws[n].alpha = w->op;
      (*planes)++;
      if (content && ZQ(w) == 4 && !(closing >= 0 && w == &win[closing])) {
        /* its content, then its layers, elements of their own: all, room
           allowing (else displayd draws them in its frame's) */
        struct dlayer * ls[MAXLAYERS];
        int nl = layers_of(w, ls), buffered = w->nbuf && w->buf_shown >= 0 && w->pix == w->buf[w->buf_shown], kl = 0, extra = 0;
        for (k = 0; k < nl; k++) {
          struct dlayer * l = ls[k];
          l->why = NULL;
          if (!l->has_kern[0] && !l->has_kern[1]) continue;
          if (LVW(l) == l->w && LVH(l) == l->h) { kl = 1; l->why = "a kernel on a layer not scaled"; }
          else if (vl_kernels_normalise()) {                    /* (its shape the controller's, the rest here) */
            if (kern_split(l) < 0) { kl = 1; l->why = "a kernel the display controller cannot take, or no memory for its overlay"; }
            else if (l->ovl) extra++;
          } else if ((l->has_kern[0] && !vl_kernel_ok(l->kern[0])) || (l->has_kern[1] && !vl_kernel_ok(l->kern[1]))) {
            kl = 1; l->why = "a kernel the display controller cannot take";
          }
        }
        w->why = kl ? "a layer's kernel (displayd's: see the layer)"
               : n + 1 + buffered + nl + extra + left > VL_WINDOWS ? "no room in the display controller's list" : NULL;
        if ((buffered || nl) && !kl && n + 1 + buffered + nl + extra + left <= VL_WINDOWS) {
          if (buffered) {
            ws[n].video = -1;            /* (its video over its content) */
            n++;
            memset(&ws[n], 0, sizeof ws[n]);
            ws[n].phys = w->buf_phys[w->buf_shown]; ws[n].pitch = w->bufp * 4;
            ws[n].w = w->w; ws[n].h = w->h; ws[n].x = w->x; ws[n].y = w->y;
            ws[n].video = w->video; ws[n].opaque = 1; ws[n].alpha = w->op;
            w->celem_try = 1;
          }
          for (k = 0; k < nl; k++) {
            struct dlayer * l = ls[k];
            int lx0, ly0, lx1, ly1;
            if (!layer_clip(l, w, &lx0, &ly0, &lx1, &ly1)) continue;
            n++;
            memset(&ws[n], 0, sizeof ws[n]);
            {                            /* (its view's part that shows: scaled, the source's) */
              int vw = LVW(l), vh = LVH(l), sx0 = (lx0 - l->x) * vw / l->w, sy0 = (ly0 - l->y) * vh / l->h;
              int sx1 = (lx1 - l->x) * vw / l->w, sy1 = (ly1 - l->y) * vh / l->h;
              ws[n].phys = l->phys[l->shown] + ((unsigned long)(sy0 + l->oy) * (unsigned long)l->pitch
                                                + (unsigned long)(sx0 + l->ox)) * 4;
              ws[n].pitch = l->pitch * 4;
              if (vw != l->w || vh != l->h) {
                int split = (l->has_kern[0] || l->has_kern[1]) && vl_kernels_normalise();
                ws[n].sw = sx1 > sx0 ? sx1 - sx0 : 1; ws[n].sh = sy1 > sy0 ? sy1 - sy0 : 1; ws[n].filter = l->smooth;
                ws[n].kern[0] = l->has_kern[0] ? (split ? l->kshape[0] : l->kern[0]) : NULL;
                ws[n].kern[1] = l->has_kern[1] ? (split ? l->kshape[1] : l->kern[1]) : NULL;
                if (split && l->gain > 256 && l->gbuf[l->gk]) {     /* (the view brightened) */
                  ws[n].phys = l->gphys[l->gk] + ((unsigned long)sy0 * (unsigned long)l->gpitch + (unsigned long)sx0) * 4;
                  ws[n].pitch = l->gpitch * 4;
                }
              }
            }
            ws[n].w = lx1 - lx0; ws[n].h = ly1 - ly0; ws[n].x = w->x + lx0; ws[n].y = w->y + ly0;
            ws[n].video = -1; ws[n].opaque = !l->alpha; ws[n].alpha = w->op * l->op / 255;
            l->elem_try = 1;
            if ((l->has_kern[0] || l->has_kern[1]) && vl_kernels_normalise() && l->ovl) {
              /* (its overlay: what each pixel's weights add up to, as black's
                 alpha, over it) */
              struct vl_window * o = &ws[n + 1];
              n++;
              memset(o, 0, sizeof *o);
              o->phys = l->ovl_phys + ((unsigned long)(ly0 - l->y) * (unsigned long)l->ovl_pitch + (unsigned long)(lx0 - l->x)) * 4;
              o->pitch = l->ovl_pitch * 4;
              o->w = lx1 - lx0; o->h = ly1 - ly0; o->x = w->x + lx0; o->y = w->y + ly0;
              o->video = -1; o->opaque = 0; o->alpha = w->op * l->op / 255;
            }
          }
        }
      }
    }
    n++;
  }
  return n;
}

static int windows_sync(void)
{
  struct vl_window ws[VL_WINDOWS];
  int n, i, planes = 0, full = !emode(), content = !full && vl_has_shown(), refused = 0, told = 0, drawn = 0;
  if (!wplanes) {
    if (!wplanes_session || now_ms() < wplanes_retry) return 0;
    wplanes = 1; nwins_told = -1; wplanes_again = 1;
    full = !emode(); content = !full && vl_has_shown();
  }
  n = windows_list(ws, full, content, &planes);
  if (n < 0 || n != nwins_told || memcmp(ws, wins_told, (size_t)n * sizeof ws[0])) {
    refused = n < 0 || vl_windows(ws, n) < 0;
    if (refused && content && n != -2) {  /* (no room for the contents: the frames' copies show them) */
      n = windows_list(ws, full, content = 0, &planes);
      refused = n < 0 || vl_windows(ws, n) < 0;
      if (!refused) snprintf(contents_why, sizeof contents_why,
                             "the display controller had no room for the windows' contents (its list or line buffer): their frames only");
    } else if (!refused) contents_why[0] = 0;
    told = !refused;
  }
  for (i = 0; i < nwin; i++) {
    struct window * w = &win[i];
    int now = !refused && w->used && w->shown && w->celem_try, lost = w->celem && !now, k;
    for (k = 0; k < nlay; k++) {
      struct dlayer * l = &lay[k];
      int lnow;
      if (!l->used || l->win != i) continue;
      lnow = !refused && w->used && w->shown && l->elem_try;
      if (l->elem && !lnow) lost = 1;
      l->elem = lnow;
    }
    w->celem = now;
    if (lost && w->used && w->eb && emode()) { /* (its content, its layers, in its frame's again) */
      eb_draw(w, w->x, w->y, w->x + SW(w), w->y + SH(w), 0);
      drawn = 1;
    }
  }
  /* (drawn into their other buffers: the list with those, not yet given to
     the controller; the one it had would show the frames without, white,
     until the next) */
  if (drawn && told && (n = windows_list(ws, full, content, &planes)) >= 0) vl_windows(ws, n);
  if (refused) {
    snprintf(wins_why, sizeof wins_why, "the display controller's elements refused (%s); tried again in %d s",
             n == -1 ? "more than 15 windows" : n == -2 ? "no DMA memory for one" : "the controller refused them",
             wplanes_back / 1000);
    if (!wplanes_again || wplanes_back >= 60000)
      mynos_log("displayd: windows as the controller's elements: %s; composed by displayd, tried again in %d s\n",
                n == -1 ? "more than 15 windows" : n == -2 ? "no DMA memory for one" : "the controller refused them",
                wplanes_back / 1000);
    wplanes = 0; nplanes = 0; nwins_told = -1;
    wplanes_retry = now_ms() + wplanes_back;
    wplanes_back = wplanes_back >= 30000 ? 60000 : wplanes_back * 2;
    vl_windows(NULL, 0);
    if (wplanes_again) { wplanes_again = 0; return 0; }   /* (composed by displayd already) */
    return 2;
  }
  if (!told) return 0;
  wins_why[0] = 0;
  wplanes_back = 5000;
  if (wplanes_again) {                   /* (the screen composed again as the desktop's element) */
    wplanes_again = 0;
    mynos_log("displayd: windows as the controller's elements again\n");
    memcpy(wins_told, ws, (size_t)n * sizeof ws[0]);
    nwins_told = n;
    return 2;
  }
  if (nwins_told < 0 && planes) mynos_log("displayd: the desktop and windows shown as the display controller's elements\n");
  memcpy(wins_told, ws, (size_t)n * sizeof ws[0]);
  nwins_told = n;
  nplanes = planes + !full;
  return 1;
}

/* the topmost windows on planes of their own over the screen, where the
   controller has them (Intel's: mynos-pw9k): not while a menu, panel or
   outline is drawn over windows, a window has the whole screen, a video
   shows, or the pointer is displayd's own; a window lifted or set down
   composed again where it is */
static int nlifted;
static int lift_no_parts;              /* (a window's parts refused this session: whole windows only) */
static void compose_window(struct window * w);
static void lift_sync(void)
{
#define busy lift_busy
  struct vl_window ws[8];
  struct window * cand[8];
  struct window * f = NULL;
  static char drawn[MAXWIN];           /* (drawn before the planes changed) */
  static int never, asked;
  int n = 0, i, k, took, ok, room, parts = 0;
  if (busy || never || !vl_has_lift()) return;
  memset(drawn, 0, nwin);
  /* (busy all through: eb_ready and eb_draw below may come back here, a
     lifted window drawn: the TravelMate 2026-12-21, displayd's stack
     overflowed, lift_sync -> eb_ready -> eb_draw -> lift_sync ...) */
  busy = 1;
  if (!asked) {                          /* (once: off here? then not asked again) */
    asked = 1;
    if (vl_lift(NULL, 0) < 0) { never = 1; busy = 0; return; }
  }
  ok = active && !(fullscreen >= 0 && win[fullscreen].used) && !menu_open && !volume_open && !net_open &&
       !bat_open && resizing < 0 && (igfx_cursor_live() || radeon_cursor_live());
  for (i = 0; ok && i < VL_LAYERS; i++) if (vls[i].used) ok = 0;
  room = ok ? vl_lift_room() : 0;
  if (room > 8) room = 8;
  /* (mynos-tpsh, the owner's order) the focused window's content first:
     its buffer read by a plane, its layers each on one (not scaled: no
     scaler here yet), its frame on the screen's; all of them or none */
  if (room > 0 && norder > 0 && !lift_no_parts) {
    struct window * t = &win[order[norder - 1]];
    struct dlayer * ls[MAXLAYERS];
    int nl = t->used ? layers_of(t, ls) : 0, fits = 1;
    if (t->used && t->shown && !(closing >= 0 && t == &win[closing]) && ZQ(t) == 4 &&
        t->nbuf && t->buf_shown >= 0 && t->pix == t->buf[t->buf_shown] && t->buf_phys[t->buf_shown]) {
      /* (a scaled one by the backend's scaler, if it has one free: it
         says; with a kernel, displayd's) */
      for (k = 0; k < nl; k++) fits &= ls[k]->phys[ls[k]->shown] && !ls[k]->has_kern[0] && !ls[k]->has_kern[1];
      if (vl_lift_opaque()) fits &= nl == 0 && t->op >= 255;   /* (planes without alpha: its opaque content only) */
      if (fits && 1 + nl <= room) {
        f = t;
        memset(&ws[0], 0, sizeof ws[0]);
        ws[0].phys = t->buf_phys[t->buf_shown]; ws[0].pitch = t->bufp * 4; ws[0].w = t->w; ws[0].h = t->h;
        ws[0].x = t->x; ws[0].y = t->y; ws[0].alpha = t->op; ws[0].opaque = 1; ws[0].video = -1;
        parts = 1;
        for (k = 0; k < nl; k++) {
          struct dlayer * l = ls[k];
          int lx0, ly0, lx1, ly1;
          if (!layer_clip(l, t, &lx0, &ly0, &lx1, &ly1)) continue;
          memset(&ws[parts], 0, sizeof ws[parts]);
          {                              /* (its view's part that shows: scaled, the source's) */
            int vw = LVW(l), vh = LVH(l), sx0 = (lx0 - l->x) * vw / l->w, sy0 = (ly0 - l->y) * vh / l->h;
            int sx1 = (lx1 - l->x) * vw / l->w, sy1 = (ly1 - l->y) * vh / l->h;
            ws[parts].phys = l->phys[l->shown] + ((unsigned long)(sy0 + l->oy) * (unsigned long)l->pitch
                                                  + (unsigned long)(sx0 + l->ox)) * 4;
            if (vw != l->w || vh != l->h) {
              ws[parts].sw = sx1 > sx0 ? sx1 - sx0 : 1; ws[parts].sh = sy1 > sy0 ? sy1 - sy0 : 1;
              ws[parts].filter = l->smooth;
            }
          }
          ws[parts].pitch = l->pitch * 4; ws[parts].w = lx1 - lx0; ws[parts].h = ly1 - ly0;
          ws[parts].x = t->x + lx0; ws[parts].y = t->y + ly0;
          ws[parts].alpha = t->op * l->op / 255; ws[parts].opaque = !l->alpha; ws[parts].video = -1;
          parts++;
        }
      }
    }
  }
  /* then whole windows on the planes left, top down: with the focused
     window's content on planes, only those clear of its frame (they would
     cover it: its frame is on the screen's) */
  for (i = norder - 1 - (f ? 1 : 0); ok && i >= 0 && n + parts < room; i--) {
    struct window * w = &win[order[i]];
    if (!w->used || !w->shown) continue;
    if (closing >= 0 && w == &win[closing]) break;
    if (vl_lift_opaque() && w->op < 255) break;   /* (planes without alpha: no fade there) */
    if (vl_lift_opaque() && w->bare) break;       /* (nor the room of a frame that is not drawn) */
    if (f) {                             /* (its frame and shadow, 16 pixels round, against f's) */
      int fx1 = f->x + SW(f) + 16, fy1 = f->y + SH(f) + 16;
      int wx1 = w->x + SW(w) + 16, wy1 = w->y + SH(w) + 16;
      if (w->x - 17 < fx1 && f->x - 17 < wx1 && w->y - TT(w) - 17 < fy1 && f->y - TT(f) - 17 < wy1) break;
    }
    if (eb_ready(w) < 0) break;
    cand[n++] = w;
  }
  /* the windows leaving their planes drawn on the screen first, while
     their planes still cover them: set down after the planes changed, the
     screen showed what was under them meanwhile (the TravelMate's Welcome
     window, junk at each focus change, the hardware round of 2026-12-22) */
  for (i = 0; i < nwin; i++) {
    struct window * w = &win[i];
    int stays = 0;
    if (!w->used || !w->shown) continue;
    for (k = 0; k < n; k++) if (cand[k] == w) stays = 1;
    if (w->lifted && !stays) { w->lifted = 0; compose_window(w); }
    if (w->clifted && w != f) { w->clifted = 0; compose_window(w); }
  }
  /* and those coming onto planes drawn into their buffers first: the
     planes then show them whole from the start (drawn after, a window
     opening on the TravelMate showed what its buffer held before, the
     hardware round of 2026-12-22) */
  for (k = 0; k < n; k++) {
    struct window * w = cand[k];
    if (!w->lifted) {
      eb_draw(w, w->x - 1, w->y - TT(w) - 1, w->x - 1 + w->eb_w, w->y - TT(w) - 1 + w->eb_h, 1);
      drawn[w - win] = 1;
    }
  }
  {                                      /* (the list bottom to top: the whole windows, then the content's parts) */
    struct vl_window all[8];
    for (k = 0; k < n; k++) {
      struct window * w = cand[n - 1 - k];
      memset(&all[k], 0, sizeof all[k]);
      all[k].phys = w->eb_phys; all[k].pitch = w->eb_s * 4; all[k].w = w->eb_w; all[k].h = w->eb_h;
      all[k].x = w->x - 1; all[k].y = w->y - TT(w) - 1; all[k].alpha = w->op; all[k].video = -1;
      if (vl_lift_opaque()) { all[k].w = SW(w) + 2; all[k].h = SH(w) + TT(w) + 2; }
    }
    for (k = 0; k < parts; k++) all[n + k] = ws[k];
    took = vl_lift(n + parts ? all : NULL, n + parts);
  }
  if (took < 0) { never = 1; took = 0; }
  if (f && took < parts) {               /* (its parts not all taken: none of them; whole windows from the next sync) */
    f = NULL; parts = 0;
    took = 0;
    lift_no_parts = 1;
  }
  for (i = 0; i < nwin; i++) {
    struct window * w = &win[i];
    int now = 0, cnow = w == f;
    for (k = 0; k < took - parts && k < n; k++) if (cand[k] == w) now = 1;
    if (w->used && w->lifted != now) {
      w->lifted = now;
      /* (lifted: its buffer drawn whole, it may be old; the screen
         composed without it, or, set down, with it) */
      if (now && !drawn[i]) eb_draw(w, w->x - 1, w->y - TT(w) - 1, w->x - 1 + w->eb_w, w->y - TT(w) - 1 + w->eb_h, 1);
      if (w->shown) compose_window(w);
    } else w->lifted = now;
    if (w->used && w->clifted != cnow) {
      w->clifted = cnow;
      if (!cnow && w->shown) compose_window(w);   /* (its content on the screen's again: as it is now) */
    } else w->clifted = cnow;
  }
  busy = 0;
  if (took != nlifted) mynos_log("displayd: %d plane%s of the display controller's for windows%s\n",
                                  took, took == 1 ? "" : "s", f ? " (the focused one's content on planes)" : "");
  nlifted = took;
  if (lift_again) { lift_again = 0; lift_sync(); }   /* (a lifted window drawn meanwhile: its new buffer) */
#undef busy
}

/* a viewer's rectangle: the lifted windows over it, as the controller
   shows them (their buffers' alpha, their opacity) */
static void lifted_fill(unsigned int * rect, int x, int y, int fw, int fh)
{
  int i, row, col, x0, y0, x1, y1;
  for (i = 0; i < norder; i++) {
    struct window * w = &win[order[i]];
    int ex = w->x - 1, ey = w->y - TT(w) - 1, x0, y0, x1, y1;
    if (!w->used || !w->shown || !w->lifted || !w->eb) continue;
    x0 = ex > x ? ex : x; y0 = ey > y ? ey : y;
    x1 = ex + w->eb_w < x + fw ? ex + w->eb_w : x + fw;
    y1 = ey + w->eb_h < y + fh ? ey + w->eb_h : y + fh;
    for (row = y0; row < y1; row++) {
      const unsigned int * e = w->eb + (size_t)(row - ey) * w->eb_s - ex;
      unsigned int * d = rect + (size_t)(row - y) * fw - x;
      for (col = x0; col < x1; col++) {
        unsigned int p = e[col], q = d[col], a = (p >> 24) * (unsigned)w->op / 255;
        if (!a) continue;
        d[col] = (((p >> 16 & 255) * a + (q >> 16 & 255) * (255 - a)) / 255) << 16 |
                 (((p >> 8 & 255) * a + (q >> 8 & 255) * (255 - a)) / 255) << 8 |
                 ((p & 255) * a + (q & 255) * (255 - a)) / 255;
      }
    }
  }
  /* (mynos-tpsh) a window whose content is on planes: the screen's copy
     of it is old; its buffer and layers as the planes show them */
  for (i = 0; i < norder; i++) {
    struct window * w = &win[order[i]];
    struct dlayer * ls[MAXLAYERS];
    int nl, k;
    if (!w->used || !w->shown || !w->clifted || !w->pix) continue;
    x0 = w->x > x ? w->x : x; y0 = w->y > y ? w->y : y;
    x1 = w->x + w->w < x + fw ? w->x + w->w : x + fw;
    y1 = w->y + w->h < y + fh ? w->y + w->h : y + fh;
    for (row = y0; row < y1; row++)
      memcpy(rect + (size_t)(row - y) * fw + (x0 - x), w->pix + (size_t)(row - w->y) * w->ps + (x0 - w->x),
             (size_t)(x1 > x0 ? x1 - x0 : 0) * 4);
    nl = layers_of(w, ls);
    for (k = 0; k < nl; k++) {
      struct dlayer * l = ls[k];
      int lx0, ly0, lx1, ly1;
      if (!layer_clip(l, w, &lx0, &ly0, &lx1, &ly1)) continue;
      lx0 += w->x; lx1 += w->x; ly0 += w->y; ly1 += w->y;
      if (lx0 < x) lx0 = x;
      if (ly0 < y) ly0 = y;
      if (lx1 > x + fw) lx1 = x + fw;
      if (ly1 > y + fh) ly1 = y + fh;
      for (row = ly0; row < ly1; row++) {
        /* (scaled: the nearest pixel of its view, near what the plane shows) */
        int vw = LVW(l), vh = LVH(l), sy = (row - w->y - l->y) * vh / l->h + l->oy;
        const unsigned int * src = l->buf[l->shown] + (size_t)sy * l->pitch;
        unsigned int * d = rect + (size_t)(row - y) * fw - x;
        for (col = lx0; col < lx1; col++) {
          unsigned int p = src[(col - w->x - l->x) * vw / l->w + l->ox], q = d[col], a = l->alpha ? p >> 24 : 255;
          if (!a) continue;
          d[col] = a == 255 ? p & 0xFFFFFF :
                   (((p >> 16 & 255) * a + (q >> 16 & 255) * (255 - a)) / 255) << 16 |
                   (((p >> 8 & 255) * a + (q >> 8 & 255) * (255 - a)) / 255) << 8 |
                   ((p & 255) * a + (q & 255) * (255 - a)) / 255;
        }
      }
    }
  }
}

/* the layers as the windows are now (after a compose): told to the
   controller when something changed */
static void how_log(void);
static int vs_busy, vs_again;
static void video_sync_inner(void);
/* (once at a time: drawing an element's other buffer comes back here,
   from within: then once more after) */
static void far_sync(void);
static void video_sync(void)
{
  if (mem_screen) { far_sync(); return; }
  if (vs_busy) { vs_again = 1; return; }
  vs_busy = 1;
  do { vs_again = 0; video_sync_inner(); } while (vs_again);
  vs_busy = 0;
}

static void video_sync_inner(void)
{
  int i, changed = 0;
  if (!vl_in_use()) return;               /* (a backend may only lift windows: mynos-7aji) */
  for (i = 0; i < VL_LAYERS; i++) {
    struct vlayer * v = &vls[i];
    struct window * w = v->used ? find(v->window) : NULL;
    int now[8] = { 0 };
    if (w && w->shown && v->slot >= 0 && (fullscreen < 0 || &win[fullscreen] == w)) {
      int q = ZQ(w), ox = w->x, oy = w->y;
      if (fullscreen >= 0) full_geometry(w, &q, &ox, &oy);
      now[0] = 1; now[1] = v->slot == VL_AT ? VL_AT + (v->at_seq & 0xffff) : v->slot; now[6] = v->colours;
      now[2] = ox + ZM(v->x, q); now[3] = oy + ZM(v->y, q); now[4] = ZM(v->w, q); now[5] = ZM(v->h, q);
    }
    if (memcmp(now, v->set, sizeof now)) {
      memcpy(v->set, now, sizeof now);
      if (now[0] && v->slot == VL_AT) {    /* (a pool's picture, where it is) */
        struct vl_picture p = v->at;
        p.colours = now[6];
        vl_layer(i, &p, 0, 0, p.width, p.height, now[2], now[3], now[4], now[5]);
      } else if (now[0]) {
        struct vl_picture p;
        unsigned long f = v->phys + (unsigned long)now[1] * v->frame;
        p.plane[0] = f;
        p.plane[1] = f + (unsigned long)v->pitch * v->ph;
        if (vl_layout() == VL_NV12) {      /* (Cb and Cr interleaved, from the next 4 KB) */
          p.plane[1] = (p.plane[1] + 4095) & ~4095UL;
          p.plane[2] = 0;
          p.pitch[0] = p.pitch[1] = v->pitch; p.pitch[2] = 0;
        } else if (vl_layout() == VL_YUYV) {   /* (one plane) */
          p.plane[1] = p.plane[2] = 0;
          p.pitch[0] = v->pitch; p.pitch[1] = p.pitch[2] = 0;
        } else {
          p.plane[2] = p.plane[1] + (unsigned long)(v->pitch / 2) * (v->ph / 2);
          p.pitch[0] = v->pitch; p.pitch[1] = p.pitch[2] = v->pitch / 2;
        }
        p.width = v->pw; p.height = v->ph;
        p.colours = now[6];
        vl_layer(i, &p, 0, 0, v->pw, v->ph, now[2], now[3], now[4], now[5]);
      } else
        vl_layer(i, NULL, 0, 0, 0, 0, 0, 0, 0, 0);
      changed = 1;
    }
  }
  lift_sync();
  {
    int told = windows_sync();
    if (told) changed = 1;
    if (changed) vl_commit();
    for (holes_live = 0, i = 0; i < VL_LAYERS; i++) holes_live |= vls[i].used && vls[i].slot >= 0;
    holes_live |= nplanes > 0;
    if (told == 2) compose(0, 0, W, H);  /* (the windows' pixels composed again) */
  }
  how_log();
}

/* a window's video rectangle: holes in the back buffer, within the clip
   (screen coordinates: x0, y0 the content's top left, q its zoom) */
static void video_holes(struct window * w, int x0, int y0, int q)
{
  struct vlayer * v;
  int y, x, a, b, c, d;
  if (w->desk >= MAXDESKS) return;     /* (another user's desktop: its displayd left them in its picture,
                                          where nothing of its own covers the video) */
  if (w->video < 0 || !(vl_ready() || vls[w->video].far)) return;
  v = &vls[w->video];
  if (v->slot < 0) return;
  a = x0 + ZM(v->x, q); b = y0 + ZM(v->y, q); c = a + ZM(v->w, q); d = b + ZM(v->h, q);
  if (a < cx0) a = cx0;
  if (b < cy0) b = cy0;
  if (c > cx1) c = cx1;
  if (d > cy1) d = cy1;
  /* (never outside the window's content: a window made smaller before
     its program moved the rectangle left holes on the desktop) */
  if (fullscreen < 0) {
    if (a < w->x) a = w->x;
    if (b < w->y) b = w->y;
    if (c > w->x + SW(w)) c = w->x + SW(w);
    if (d > w->y + SH(w)) d = w->y + SH(w);
  }
  for (y = b; y < d; y++)
    for (x = a; x < c; x++) *tpx(x, y) = HOLE;
}

static int video_said;                 /* (the first layers' coming and going, logged) */

static void far_drop(void);
static void video_drop(int i, const char * why)
{
  struct vlayer * v = &vls[i];
  struct window * w = v->used ? find(v->window) : NULL;
  if (video_said < 12) { video_said++; mynos_log("displayd: video layer %d (window %d) dropped: %s\n", i, v->window, why); }
  if (w) w->video = -1;
  v->used = 0;
  v->slot = -1;
  memset(v->set, 0, sizeof v->set);
  if (v->far) { v->far = 0; far_drop(); return; }
  vl_layer(i, NULL, 0, 0, 0, 0, 0, 0, 0, 0);
  vl_commit();
}

/* a pool's picture's plane: its address in displayd's map of the pool
   (from the controller's physical one), or NULL */
static const unsigned char * pool_plane(const struct vlayer * v, unsigned long phys)
{
  int k;
  for (k = 0; k < VL_POOLS; k++)
    if (v->pool[k] && phys >= v->pool_phys[k] && phys < v->pool_phys[k] + v->pool_bytes[k])
      return v->pool[k] + (phys - v->pool_phys[k]);
  return NULL;
}

/* a viewer's rectangle (x, y, fw x fh of the screen, in rect): its holes
   painted from the layers' pictures, converted here (a controller with no
   writeback: Intel's planes; mynos-lm9z.11.3's software side). The
   nearest sample, the picture's colours (BT.601 or 709, limited or full
   range); only while a viewer asks, never for the screen itself */
static void video_fill(unsigned int * rect, int x, int y, int fw, int fh)
{
  /* 1024ths: the Y gain; Cr to R, Cb to G, Cr to G, Cb to B */
  static const int k[4][5] = {
    { 1192, 1634, 401, 832, 2066 },              /* BT.601, limited */
    { 1192, 1836, 218, 546, 2163 },              /* BT.709, limited */
    { 1024, 1436, 352, 731, 1815 },              /* BT.601, full */
    { 1024, 1613, 192, 479, 1900 },              /* BT.709, full */
  };
  int i;
  for (i = 0; i < VL_LAYERS; i++) {
    const struct vlayer * v = &vls[i];
    const unsigned char * py, * pu, * pv;
    int ys, cs, step, pw, ph, rx0, ry0, rw, rh, cx0, cy0, cx1, cy1, row, col, c, yuyv = 0;
    const int * m;
    if (!v->used || !v->set[0] || v->set[4] <= 0 || v->set[5] <= 0) continue;
    if (v->slot == VL_AT) {                      /* (a pool's: three planes) */
      if (!(py = pool_plane(v, v->at.plane[0])) || !(pu = pool_plane(v, v->at.plane[1])) ||
          !(pv = pool_plane(v, v->at.plane[2]))) continue;
      ys = v->at.pitch[0]; cs = v->at.pitch[1]; step = 1; pw = v->at.width; ph = v->at.height;
    } else if (v->frames && v->slot >= 0 && v->slot < v->slots) {
      const unsigned char * f = v->frames + (unsigned long)v->slot * v->frame;
      py = f; ys = v->pitch; pw = v->pw; ph = v->ph;
      if (vl_layout() == VL_YUYV) {      /* (Y0 U Y1 V: Y every 2 bytes, U and V every 4) */
        yuyv = 1; pu = f + 1; pv = f + 3; cs = v->pitch; step = 4;
      } else if (vl_layout() == VL_NV12) {
        pu = f + (((unsigned long)v->pitch * v->ph + 4095) & ~4095UL); pv = pu + 1; cs = v->pitch; step = 2;
      } else {
        pu = f + (unsigned long)v->pitch * v->ph; pv = pu + (unsigned long)(v->pitch / 2) * (v->ph / 2);
        cs = v->pitch / 2; step = 1;
      }
    } else continue;
    if (pw <= 0 || ph <= 0) continue;
    c = v->colours;
    m = k[(c == 1 || c == 2 || c == 4 || c == 5 ? 1 : 0) + (c >= 3 ? 2 : 0)];
    rx0 = v->set[2]; ry0 = v->set[3]; rw = v->set[4]; rh = v->set[5];
    cx0 = rx0 > x ? rx0 : x; cy0 = ry0 > y ? ry0 : y;
    cx1 = rx0 + rw < x + fw ? rx0 + rw : x + fw; cy1 = ry0 + rh < y + fh ? ry0 + rh : y + fh;
    for (row = cy0; row < cy1; row++) {
      int sy = (int)((long long)(row - ry0) * ph / rh);
      const unsigned int * b = back + (unsigned long)row * W;
      unsigned int * d = rect + (unsigned long)(row - y) * fw - x;
      const unsigned char * yl = py + (unsigned long)sy * ys, * ul = pu + (unsigned long)(yuyv ? sy : sy / 2) * cs,
                          * vl = pv + (unsigned long)(yuyv ? sy : sy / 2) * cs;
      for (col = cx0; col < cx1; col++) {
        int sx, Y, U, V, r, g, bl;
        if (b[col] != HOLE && d[col] != HOLE) continue;
        sx = (int)((long long)(col - rx0) * pw / rw);
        Y = (yl[yuyv ? sx * 2 : sx] - (c >= 3 ? 0 : 16)) * m[0];
        U = ul[(sx / 2) * step] - 128; V = vl[(sx / 2) * step] - 128;
        r = (Y + m[1] * V) >> 10; g = (Y - m[2] * U - m[3] * V) >> 10; bl = (Y + m[4] * U) >> 10;
        r = r < 0 ? 0 : r > 255 ? 255 : r; g = g < 0 ? 0 : g > 255 ? 255 : g; bl = bl < 0 ? 0 : bl > 255 ? 255 : bl;
        d[col] = (unsigned)r << 16 | (unsigned)g << 8 | (unsigned)bl;
      }
    }
  }
}

/* a viewer's rectangle (x, y, fw x fh of the screen, in rect): where the
   top element is transparent (WHOLE), the desktop's and the windows'
   elements under it, as the controller composes them (mynos-6acg); a
   video's holes left (HOLE) for the video's own fill */
static void windows_fill(unsigned int * rect, int x, int y, int fw, int fh)
{
  unsigned int * t;
  int i, row, col;
  if (!dbuf || !(t = malloc((size_t)fw * fh * 4))) return;
  for (row = 0; row < fh; row++) memcpy(t + (size_t)row * fw, dbuf + (size_t)(y + row) * dbuf_s + x, (size_t)fw * 4);
  for (i = 0; i < norder; i++) {
    struct window * w = &win[order[i]];
    int ex = w->x - 1, ey = w->y - TT(w) - 1, x0, y0, x1, y1;
    unsigned int * saved = NULL;
    if (!w->used || !w->shown || !w->eb || w->op <= 0) continue;
    if (w->op < 255 && (saved = malloc((size_t)fw * fh * 4))) memcpy(saved, t, (size_t)fw * fh * 4);
    x0 = ex > x ? ex : x; y0 = ey > y ? ey : y;
    x1 = ex + w->eb_w < x + fw ? ex + w->eb_w : x + fw;
    y1 = ey + w->eb_h < y + fh ? ey + w->eb_h : y + fh;
    for (row = y0; row < y1; row++) {
      const unsigned int * e = w->eb + (size_t)(row - ey) * w->eb_s - ex;
      unsigned int * d = t + (size_t)(row - y) * fw - x;
      for (col = x0; col < x1; col++) if (e[col] >> 24) d[col] = e[col];
    }
    /* (its content its own element: the buffer shown, opaque, over the
       frame's; a video's holes kept) */
    if (w->celem && w->pix) {
      x0 = w->x > x ? w->x : x; y0 = w->y > y ? w->y : y;
      x1 = w->x + w->w < x + fw ? w->x + w->w : x + fw;
      y1 = w->y + w->h < y + fh ? w->y + w->h : y + fh;
      for (row = y0; row < y1; row++) {
        const unsigned int * c = w->pix + (size_t)(row - w->y) * w->ps - w->x;
        unsigned int * d = t + (size_t)(row - y) * fw - x;
        for (col = x0; col < x1; col++) if (d[col] != HOLE) d[col] = c[col] | 0xFF000000u;
      }
    }
    {                                    /* (its layers that are elements: over them) */
      int sx0 = cx0, sy0 = cy0, sx1 = cx1, sy1 = cy1;
      tgt = t; tgt_stride = fw; tgt_ox = x; tgt_oy = y; tgt_a = 0xFF000000u;
      cx0 = x; cy0 = y; cx1 = x + fw; cy1 = y + fh;
      layers_draw(w, w->x, w->y, 1, 2);
      tgt = NULL; tgt_a = 0;
      cx0 = sx0; cy0 = sy0; cx1 = sx1; cy1 = sy1;
    }
    if (saved) {                         /* (its opacity: blended with what was under it) */
      unsigned int a = (unsigned)w->op;
      for (row = 0; row < fh; row++)
        for (col = 0; col < fw; col++) {
          unsigned int * d = t + (size_t)row * fw + col, q = saved[(size_t)row * fw + col], p = *d;
          if (p == q || p == HOLE) continue;
          *d = (((p >> 16 & 255) * a + (q >> 16 & 255) * (255 - a)) / 255) << 16 |
               (((p >> 8 & 255) * a + (q >> 8 & 255) * (255 - a)) / 255) << 8 |
               ((p & 255) * a + (q & 255) * (255 - a)) / 255 | (p & 0xFF000000u);
        }
      free(saved);
    }
  }
  for (row = 0; row < fh; row++)
    for (col = 0; col < fw; col++) {
      unsigned int * d = rect + (size_t)row * fw + col, v = t[(size_t)row * fw + col];
      if (*d == WHOLE) *d = v == HOLE ? HOLE : v & 0xFFFFFFu;
    }
  free(t);
}

/* a new picture of a layer's: its rectangle changed, for the viewers
   (their frames take it from the controller's writeback) */
static void video_seen(struct vlayer * v)
{
  if (viewers_open() && v->set[0] && v->set[4] > 0 && v->set[5] > 0)
    viewers_damage(v->set[2], v->set[3], v->set[2] + v->set[4], v->set[3] + v->set[5]);
}

static struct vlayer * video_by_token(int token)
{
  int i;
  for (i = 0; i < VL_LAYERS; i++)
    if (vls[i].used && vls[i].token == token) return &vls[i];
  return NULL;
}

/* (measures, for window planes' worth: mynos-6acg) the time composing
   and copying windows' damage, logged every 5 s while /tmp/displaystats
   exists */
static struct { long long compose_us, copy_us, compose_px, copy_px, eb_us, eb_px; int composes, copies, ebs; long since; } stats;
/* (a window element's buffer drawn in: its time and pixels) */
static void stats_eb(long long us, long long px) { stats.ebs++; stats.eb_us += us; stats.eb_px += px; }

static long long stats_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}
static void stats_say(void)
{
  static int on = -1;
  static long checked;
  long now = now_ms();
  if (now - checked >= 5000) {
    struct stat st;
    checked = now;
    on = stat("/tmp/displaystats", &st) == 0;
    if (on && stats.since && (stats.composes || stats.copies || stats.ebs))
      mynos_log("displayd: in %ld ms: composed %d rectangles, %lld Kpixels, %lld ms; copied %d damages, %lld Kpixels, %lld ms; drawn in elements %d rectangles, %lld Kpixels, %lld ms\n",
                now - stats.since, stats.composes, stats.compose_px / 1000, stats.compose_us / 1000,
                stats.copies, stats.copy_px / 1000, stats.copy_us / 1000,
                stats.ebs, stats.eb_px / 1000, stats.eb_us / 1000);
    memset(&stats, 0, sizeof stats);
    stats.since = now;
  }
}

/* ---- windows as the controller's elements (mynos-6acg): a window's copy
   in DMA memory, shown by the display controller under the screen, whose
   pixels there are holes (WHOLE: alpha 0); moves and overlaps without its
   pixels composed. mynos_dmaAlloc's memory is never freed: its blocks
   kept and reused ---- */

/* ---- displayd's memory for pictures (mynos-glat) ----
   Contiguous memory (what a display controller reads: the Pis' HVS,
   Intel's planes) for the elements' buffers, programs' buffers and
   layers, carved from arenas of 16 MB (mynos_dmaAlloc's largest), two
   taken at a session's start where the controller reads such memory
   (before the kernel's memory is broken up by a day's use), more on
   demand, an exact one last; a block freed goes back to its arena (its
   neighbours' room joined), never to the kernel. Where no controller
   reads programs' buffers (QEMU, PCs, Intel's: it lifts displayd's own
   buffers only), those are ordinary memory, mapped and shared as any.
   A block: an entry of blocks[] (its arena, first page, pages; or its
   mapping) */
#define ARENAS 24
#define ARENA_PAGES 4096
#define BLOCKS 256
static struct { unsigned char * p; unsigned long phys; int pages; } arena[ARENAS];
static int narena;
static struct { int used, a, first, pages; void * mm; size_t mmsize; } blocks[BLOCKS];

/* the first page of arena a where pages fit, or -1 */
static int arena_fit(int a, int pages)
{
  int start = 0, i, clash;
  for (;;) {
    for (clash = -1, i = 0; i < BLOCKS && clash < 0; i++)
      if (blocks[i].used && !blocks[i].mm && blocks[i].a == a &&
          blocks[i].first < start + pages && blocks[i].first + blocks[i].pages > start) clash = i;
    if (clash < 0) return start + pages <= arena[a].pages ? start : -1;
    start = blocks[clash].first + blocks[clash].pages;
    if (start + pages > arena[a].pages) return -1;
  }
}

/* a new arena of pages (16 MB, or what is asked): its index, or -1 */
static int arena_new(int pages)
{
  void * p;
  unsigned long phys;
  if (narena == ARENAS) return -1;
  if (!(p = mynos_dmaAlloc(pages, &phys))) {
    static int said;
    if (said++ < 8)
      mynos_log("displayd: no arena of %d pages (%d arenas, %d MB, held): the kernel's log says the largest piece\n",
                pages, narena, narena * ARENA_PAGES / 256);
    return -1;
  }
  arena[narena].p = p; arena[narena].phys = phys; arena[narena].pages = pages;
  return narena++;
}

/* (a session's start where the controller reads displayd's buffers: two
   arenas at once; the kernel keeps the memory devices reach in large
   pieces, ordinary pages placed past it first: mynos-9tjt) */
static void arenas_reserve(void)
{
  while (narena < 2 && arena_new(ARENA_PAGES) >= 0) ;
}

/* contiguous memory of pages, cached (drawn through the caches: written
   back for the controller): its address, its block in *blk, its
   physical address; NULL */
static unsigned int * dma_get_cached(int pages, int * blk, unsigned long * phys)
{
  int k, a, first = -1;
  *blk = -1; *phys = 0;
  for (k = 0; k < BLOCKS && blocks[k].used; k++) ;
  if (k == BLOCKS || pages <= 0 || pages > ARENA_PAGES) return NULL;
  for (a = 0; a < narena && first < 0; a++) first = arena_fit(a, pages);
  if (first >= 0) a--;
  else if ((a = arena_new(ARENA_PAGES)) >= 0 || (a = arena_new(pages)) >= 0) first = 0;
  else return NULL;
  blocks[k].used = 1; blocks[k].a = a; blocks[k].first = first; blocks[k].pages = pages; blocks[k].mm = NULL;
  *blk = k; *phys = arena[a].phys + (unsigned long)first * 4096;
  return (unsigned int *)(arena[a].p + (size_t)first * 4096);
}

/* memory of pages for a program's buffer or layer: contiguous where the
   controller reads them (the Pis' HVS: it says which list it shows),
   else ordinary (mapped; *phys 0) */
static unsigned int * buf_get(int pages, int * blk, unsigned long * phys)
{
  int k;
  void * m;
  if (vl_has_shown() || vl_has_lift()) return dma_get_cached(pages, blk, phys);   /* (Intel's planes read them too: mynos-tpsh) */
  *blk = -1; *phys = 0;
  for (k = 0; k < BLOCKS && blocks[k].used; k++) ;
  if (k == BLOCKS) return NULL;
  m = mmap(NULL, (size_t)pages * 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (m == MAP_FAILED) return NULL;
  blocks[k].used = 1; blocks[k].mm = m; blocks[k].mmsize = (size_t)pages * 4096; blocks[k].pages = pages;
  *blk = k;
  return m;
}

static void dma_put(int blk)
{
  if (blk < 0 || blk >= BLOCKS || !blocks[blk].used) return;
  if (blocks[blk].mm) munmap(blocks[blk].mm, blocks[blk].mmsize);
  memset(&blocks[blk], 0, sizeof blocks[blk]);
}

static unsigned int * copy_get(int ww, int hh, int * blk, unsigned long * phys, int * cs)
{
  *blk = -1; *phys = 0; *cs = ww;
  return malloc((size_t)ww * hh * 4);
}

static void copy_put(unsigned int * c, int blk)
{
  if (blk >= 0) dma_put(blk);
  else free(c);
}

/* the window's copy let go, and its element's buffer */
static void copy_free(struct window * w)
{
  copy_put(w->copy, w->copy_blk);
  w->copy = NULL; w->copy_blk = -1; w->copy_phys = 0;
}

static void eb_free(struct window * w)
{
  dma_put(w->eb_blk);
  w->eb = NULL; w->eb_blk = -1; w->eb_phys = 0; w->eb_sig = 0;
  if (w->eb2) dma_put(w->eb2_blk);
  w->eb2 = NULL; w->eb2_phys = 0; w->ebp_set = 0;
}

/* shows not answered yet (their windows' show_ch), answered by
   shows_thread once the controller shows them. While the controller
   takes no lists (stalled: a held show had to time out; until it shows
   a list again) a show is answered a frame later (16 ms), not 100: the
   program keeps the display's pace, neither stuck nor running loose
   (mynos-87u6). (The screen off is not that: the controller still
   composes, for the viewers, unseen: nothing changes for programs) */
static int shows_out, shows_stalled;
static pthread_cond_t shows_wake = PTHREAD_COND_INITIALIZER;
static void reply_unit(int ch);

/* the shows the controller now shows answered (all: every one) */
static void shows_answer(int all)
{
  unsigned int asked, now = vl_shown(&asked);
  long t = now_ms();
  int i;
  for (i = 0; i < nwin && shows_out > 0; i++) {
    struct window * w = &win[i];
    if (!w->used || w->show_ch < 0) continue;
    if (all || (int)(now - w->show_seq) >= 0 || t >= w->show_until) {
      if (!all) shows_stalled = (int)(now - w->show_seq) < 0;   /* (timed out: the controller stalled) */
      reply_unit(w->show_ch);
      w->show_ch = -1;
      shows_out--;
    }
  }
  for (i = 0; i < nlay && shows_out > 0; i++) {
    struct dlayer * l = &lay[i];
    if (!l->used || l->show_ch < 0) continue;
    if (all || (int)(now - l->show_seq) >= 0 || t >= l->show_until) {
      if (!all) shows_stalled = (int)(now - l->show_seq) < 0;
      reply_unit(l->show_ch);
      l->show_ch = -1;
      shows_out--;
    }
  }
}

static void * shows_thread(void * arg)
{
  (void)arg;
  pthread_mutex_lock(&lock);
  for (;;) {
    while (shows_out <= 0) pthread_cond_wait(&shows_wake, &lock);
    pthread_mutex_unlock(&lock);
    mynos_sleep(1000);
    pthread_mutex_lock(&lock);
    shows_answer(0);
  }
  return NULL;
}

/* memory the controller reads, written through the caches: written back
   (a program's buffer, cached: mynos-vpe1) */
static void dcache_clean(const void * p, size_t n)
{
#ifdef __aarch64__
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + n;
  for (; a < end; a += 64) __asm__ volatile ("dc cvac, %0" : : "r"(a) : "memory");
  __asm__ volatile ("dsb sy" : : : "memory");
#elif defined(__x86_64__)
  /* (Intel's display engine reads memory, not the caches: mynos-pw9k) */
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + n;
  for (; a < end; a += 64) __asm__ volatile ("clflush (%0)" : : "r"(a) : "memory");
  __asm__ volatile ("mfence" : : : "memory");
#else
  (void)p; (void)n;
#endif
}

/* two buffers shown in turn, rows y0 to y1 changed at this show, of buffer
   k: what changed is copied into the other too (Gui.present_buffers), and
   is to be written back when that one is shown. Kept for each, until its
   own show: the last show's rows alone, as it was, lost those of the show
   before it when the same buffer was shown twice (Ariadne's bar, then its
   page's part), and the other came with old cache lines in them, thin
   lines on the owner's Pi 500 (mynos-vcrn). The rows of k, in a and b */
static void rows_due(int due[2][2], int n, int k, int y0, int y1, int h, int * a, int * b)
{
  int i;
  if (y0 < 0) y0 = 0;
  if (y1 > h) y1 = h;
  for (i = 0; i < n && y0 < y1; i++) {
    if (due[i][0] >= due[i][1]) { due[i][0] = y0; due[i][1] = y1; continue; }
    if (y0 < due[i][0]) due[i][0] = y0;
    if (y1 > due[i][1]) due[i][1] = y1;
  }
  *a = due[k][0]; *b = due[k][1];
  due[k][0] = due[k][1] = 0;
}

/* a window's buffer k shown, rows y to y + h changed (h 0: all): written
   back from the caches, those rows and what this buffer missed. All of it
   each time, 2.3 MB of Ariadne's on the Pi 400 at each of its
   scroll frames (its scrollbar's rows shown with its band): the present
   then reached the list late, mynos-b9xa.9, 2026-12-21 */
static void buf_clean(struct window * w, int k, int y, int h)
{
  int y0, y1;
  rows_due(w->due, w->nbuf, k, h <= 0 ? 0 : y, h <= 0 ? w->h : y + h, w->h, &y0, &y1);
  if (y0 < y1) dcache_clean(w->buf[k] + (size_t)y0 * w->bufp, (size_t)(y1 - y0) * w->bufp * 4);
  w->clean_y0 = y0; w->clean_y1 = y1;
}

/* and the other rows, once the list is told (the controller takes it at the
   next frame: the present is not late for them). Rows said unchanged may
   have been drawn all the same, to what they were: Ariadne clears its bar
   to white and draws it again, each frame; a cache line written out in
   between leaves white in memory, the blue in the cache, and the
   controller reads memory: white dashes of 16 pixels, a line each, on the
   owner's Pi 500, with the bytecode Ariadne, slow enough (mynos-vcrn). A
   PC's flush throws the lines away, dear: not there */
static void buf_clean_rest(struct window * w)
{
#ifdef __aarch64__
  int k = w->buf_shown, a = w->clean_y0, b = w->clean_y1;
  if (!vl_has_shown() || k < 0 || k >= w->nbuf) return;
  if (a >= b) a = b = 0;
  if (a > 0) dcache_clean(w->buf[k], (size_t)a * w->bufp * 4);
  if (b < w->h) dcache_clean(w->buf[k] + (size_t)b * w->bufp, (size_t)(w->h - b) * w->bufp * 4);
#else
  (void)w;
#endif
}

/* a layer let go: a show's answer held given, its buffers back to the pool */
static void layer_free(struct dlayer * l)
{
  int k;
  if (!l->used) return;
  if (l->show_ch >= 0) { reply_unit(l->show_ch); l->show_ch = -1; shows_out--; }
  for (k = 0; k < l->n; k++) dma_put(l->blk[k]);
  if (l->ovl) dma_put(l->ovl_blk);
  for (k = 0; k < 2; k++) if (l->gbuf[k]) dma_put(l->gblk[k]);
  memset(l, 0, sizeof *l);
}

/* the buffers displayd gave the window let go (its pixels then its copy's
   until the program shows or attaches others) */
static void buffers_free(struct window * w)
{
  int k;
  if (w->show_ch >= 0) { reply_unit(w->show_ch); w->show_ch = -1; shows_out--; }
  w->celem = 0;
  for (k = 0; k < w->nbuf; k++) {
    if (w->pix == w->buf[k]) { w->pix = NULL; w->ps = w->w; }
    dma_put(w->buf_blk[k]);
    w->buf[k] = NULL; w->buf_blk[k] = -1; w->buf_phys[k] = 0;
  }
  w->nbuf = 0; w->buf_shown = -1;
}

/* a row of a window's pixels into its copy: as they are, or (a copy the
   controller shows: its pixels' alpha read, as the screen's) opaque */
static void copy_row(const struct window * w, unsigned int * d, const unsigned int * s, int n)
{
  if (!w->copy_phys) { memcpy(d, s, (size_t)n * 4); return; }
  while (n-- > 0) *d++ = *s++ | 0xFF000000u;
}

/* displayd's copy of a window's pixels (struct window's [copy]): the
   whole, at attach and resize; a rectangle, at damage */
static void take_copy(struct window * w)
{
  int r;
  copy_free(w);
  w->copy = copy_get(w->w, w->h, &w->copy_blk, &w->copy_phys, &w->cs);
  if (w->copy)
    for (r = 0; r < w->h; r++) copy_row(w, w->copy + (size_t)r * w->cs, w->pix + (size_t)r * w->ps, w->w);
}

static void copy_rect(struct window * w, int x, int y, int cw, int ch)
{
  long long st0 = stats_us();
  int r;
  if (!w->copy || !w->pix) return;
  if (x < 0) { cw += x; x = 0; }
  if (y < 0) { ch += y; y = 0; }
  if (x + cw > w->w) cw = w->w - x;
  if (y + ch > w->h) ch = w->h - y;
  for (r = y; r < y + ch && cw > 0; r++)
    copy_row(w, w->copy + r * w->cs + x, w->pix + r * w->ps + x, cw);
  stats.copies++;
  stats.copy_us += stats_us() - st0;
  if (cw > 0 && ch > 0) stats.copy_px += (long long)cw * ch;
}

/* n pixels of a row zoomed k times, from the screen's column x (from
   the window's left): each source pixel k times, no division per pixel */
static void zoom_row(unsigned int * dst, const unsigned int * row, int x, int n, int k)
{
  const unsigned int * s = row + x / k;
  int phase = x % k, i = 0;
  if (k == 2 && phase == 0) {          /* the usual case: two at a time */
    for (; i + 1 < n; i += 2) { dst[i] = dst[i + 1] = *s++; }
    if (i < n) dst[i] = *s;
    return;
  }
  while (i < n) {
    unsigned int c = *s++;
    for (; phase < k && i < n; phase++) dst[i++] = c;
    phase = 0;
  }
}

/* n pixels of a row at a fractional zoom q (quarters), from the
   window's column dx and row dy (the screen's, from its top left): each
   the four source pixels round it blended, by where its centre falls
   (1/256ths), as the source's edges hold it */
static void zoom_frac_row(unsigned int * dst, const unsigned int * src, int ss, int sw, int sh,
                          int dx, int dy, int n, int q)
{
  int sy = ((2 * dy + 1) * 512) / q - 128, i;
  int y0, y1, wy;
  const unsigned int * r0, * r1;
  if (sy < 0) sy = 0;
  y0 = sy >> 8; wy = sy & 255;
  if (y0 > sh - 1) { y0 = sh - 1; wy = 0; }
  y1 = y0 + 1 < sh ? y0 + 1 : y0;
  r0 = src + (size_t)y0 * ss; r1 = src + (size_t)y1 * ss;
  for (i = 0; i < n; i++) {
    int sx = ((2 * (dx + i) + 1) * 512) / q - 128, x0, x1, wx;
    unsigned int a, b, c, d, o = 0;
    int ch;
    if (sx < 0) sx = 0;
    x0 = sx >> 8; wx = sx & 255;
    if (x0 > sw - 1) { x0 = sw - 1; wx = 0; }
    x1 = x0 + 1 < sw ? x0 + 1 : x0;
    a = r0[x0]; b = r0[x1]; c = r1[x0]; d = r1[x1];
    for (ch = 0; ch < 24; ch += 8) {
      unsigned int top = ((a >> ch) & 255) * (256 - wx) + ((b >> ch) & 255) * wx;
      unsigned int bot = ((c >> ch) & 255) * (256 - wx) + ((d >> ch) & 255) * wx;
      o |= ((top * (256 - wy) + bot * wy + 32768) >> 16) << ch;
    }
    dst[i] = o;
  }
}

/* the zoom's label: "1x" to "4x", the quarters between */
static const char * zoom_label(int q)
{
  switch (q) {
  case 5: return "1\xc2\xbc";             /* 1¼ */
  case 6: return "1\xc2\xbd";             /* 1½ */
  case 7: return "1\xc2\xbe";             /* 1¾ */
  case 8: return "2x";
  case 12: return "3x";
  case 16: return "4x";
  default: return "1x";
  }
}

/* the zoom's button, left of the close box: "1x" to "4x" */
#define ZB_W 22
static int zoom_box_x(struct window * w) { return w->x + SW(w) - 24 - ZB_W; }

/* a window's shadow alone (under a plane that shows its frame and
   content opaque: Ivy Bridge's sprite), as draw_window draws it */
static void draw_shadow(struct window * w)
{
  int fx0 = w->x - 1, fy0 = w->y - TT(w) - 1, fx1 = w->x + SW(w) + 1, fy1 = w->y + SH(w) + 1;
  fill(fx0 + 4, fy1, fx1 + 4, fy1 + 4, 0x05080B);
  fill(fx1, fy0 + 4, fx1 + 4, fy1, 0x05080B);
}

static void draw_window(struct window * w, int focused)
{
  int q = ZQ(w), k = q / 4, sw = SW(w), sh = SH(w);
  int fx0 = w->x - 1, fy0 = w->y - TT(w) - 1, fx1 = w->x + sw + 1, fy1 = w->y + sh + 1;
  int y, ix0, ix1;
  if (fx1 <= cx0 || fx0 >= cx1 || fy1 <= cy0 || fy0 >= cy1) return;
  if (w->bare) goto content;
  /* a shadow, the border, the title bar, the zoom's button, the close box */
  fill(fx0 + 4, fy1, fx1 + 4, fy1 + 4, 0x05080B);
  fill(fx1, fy0 + 4, fx1 + 4, fy1, 0x05080B);
  fill(fx0, fy0, fx1, fy1, C_BORDER);
  fill(w->x, w->y - TT(w), w->x + sw, w->y, focused ? C_TITLE_ON : C_TITLE_OFF);
  text(w->x + 8, w->y - TT(w) + 3, w->title, (sw - 40 - ZB_W) / 8, 0xFFFFFF, focused);
  if (sw >= 80) {
    int bx = zoom_box_x(w);
    fill(bx, w->y - TT(w) + 4, bx + ZB_W, w->y - 4, q > 4 ? C_ACCENT : focused ? 0x5A6B7C : 0x4A5560);
    text(bx + 3, w->y - TT(w) + 3, zoom_label(q), 2, 0xFFFFFF, q > 4);
  }
  fill(w->x + sw - 20, w->y - TT(w) + 4, w->x + sw - 6, w->y - 4,
       closing >= 0 && w == &win[closing] ? 0x9A2A26 : focused ? 0xD9534F : 0x7A8590);
  {                                    /* × */
    int i, bx = w->x + sw - 17, by = w->y - TT(w) + 7;
    for (i = 0; i < 8; i++) {
      fill(bx + i, by + i, bx + i + 2, by + i + 1, 0xFFFFFF);
      fill(bx + 7 - i, by + i, bx + 9 - i, by + i + 1, 0xFFFFFF);
    }
  }
content:                                 /* each pixel k x k (the nearest one) */
  ix0 = w->x > cx0 ? w->x : cx0;
  ix1 = w->x + sw < cx1 ? w->x + sw : cx1;
  if (ix1 <= ix0) return;
  {
    unsigned int * src = w->copy ? w->copy : w->pix;
    int ss = w->copy ? w->cs : w->ps;    /* (its rows' length) */
    int y0 = w->y > cy0 ? w->y : cy0, n = ix1 - ix0;
    for (y = y0; y < w->y + sh && y < cy1; y++) {
      unsigned int * dst = tpx(ix0, y);  /* (the row, from ix0) */
      int x;
      if (!src)
        for (x = 0; x < n; x++) dst[x] = 0xFFFFFF | tgt_a;
      else if (q == 4)
        memcpy(dst, src + (y - w->y) * ss + (ix0 - w->x), (size_t)n * 4);
      else if (q % 4)                    /* a fraction: smooth */
        zoom_frac_row(dst, src, ss, w->w, w->h, ix0 - w->x, y - w->y, n, q);
      else if (y > y0 && (y - w->y) % k != 0)  /* the row above, again */
        memcpy(dst, tpx(ix0, y - 1), (size_t)n * 4);
      else
        zoom_row(dst, src + ((y - w->y) / k) * ss, ix0 - w->x, n, k);
      if (tgt_a) for (x = 0; x < n; x++) dst[x] |= tgt_a;
    }
  }
  video_holes(w, w->x, w->y, q);
  layers_draw(w, w->x, w->y, q, tgt && tgt == w->eb ? 1 : 0);   /* (an element's own not in its frame's) */
  if (w->resizable && !w->bare) {      /* the grip: three short diagonals */
    int i, gx = w->x + sw, gy = w->y + sh;
    for (i = 0; i < GRIP - 2; i++) {
      fill(gx - 2 - i, gy - GRIP + 1 + i, gx - 1 - i, gy - GRIP + 2 + i, 0x7F8C98);
      if (i >= 4) fill(gx - 2 - i + 4, gy - GRIP + 1 + i, gx - 1 - i + 4, gy - GRIP + 2 + i, 0x7F8C98);
      if (i >= 8) fill(gx - 2 - i + 8, gy - GRIP + 1 + i, gx - 1 - i + 8, gy - GRIP + 2 + i, 0x7F8C98);
    }
  }
}

/* a scaled layer's taps along an axis (0 across, 1 down) for its pixel
   o of on, its view vn pixels long: up to four of the view's pixels
   (idx, the edges repeated) and their weights in 1/256ths (wt); their
   number. With a kernel (layer_kernel, mynos-zkyj) its weights as
   given, interpolated between its samples (1/8 of a pixel apart), never
   made to add up to 256: a kernel narrower than a pixel leaves gaps */
static int layer_taps(const struct dlayer * l, int axis, int o, int on, int vn, int * idx, int * wt)
{
  long long u;
  int i, n = 0, base;
  if (on <= 0 || vn <= 0) { idx[0] = 0; wt[0] = 256; return 1; }
  u = (long long)(2 * o + 1) * vn * 256 / (2 * on) - 128;   /* (its centre in the view, in 1/256ths) */
  base = (int)(u >= 0 ? u / 256 : -((-u + 255) / 256));
  for (i = base - 1; i <= base + 2; i++) {
    long long d = u - (long long)i * 256;
    int j, fr, wgt;
    if (d < 0) d = -d;
    if (d >= 512) continue;
    j = (int)(d / 32); fr = (int)(d % 32) * 8;
    wgt = (l->kern[axis][j] * (256 - fr) + (j < 15 ? l->kern[axis][j + 1] : 0) * fr) / 256;
    if (!wgt) continue;
    idx[n] = i < 0 ? 0 : i >= vn ? vn - 1 : i; wt[n++] = wgt;
  }
  if (!n) { idx[0] = 0; wt[0] = 0; n = 1; }
  return n;
}

/* a layer's kernels on a controller that normalises them (the Pis' HVS):
   their shape given it (kshape); what the weights of each of the layer's
   pixels add up to (layer_taps': displayd's own scaling, as given),
   sx across times sy down, made an overlay of black over the layer, its
   alpha 1 - s / G, G the largest s if above one (else one); then the
   view brightened by G (saturating) where G is above one, the overlay
   darkening it back: as displayd's own, but for the brightest colours,
   clipped before their darkening, not after. 0, or -1 (no memory, a
   kernel the controller cannot take: displayd scales the layer) */
static int kern_split(struct dlayer * l)
{
  static int sxs[8192], sys_[8192];
  int a, i, x, y, vw = LVW(l), vh = LVH(l), mx[2] = { 256, 256 }, unity = 1, sig, g;
  int idx[4], wt[4];
  if (l->w <= 0 || l->h <= 0 || l->w > 8192 || l->h > 8192) return -1;
  for (a = 0; a < 2; a++) {
    int peak = 0, * sa = a ? sys_ : sxs, on = a ? l->h : l->w, vn = a ? vh : vw, o, n, k;
    if (!l->has_kern[a]) { for (o = 0; o < on; o++) sa[o] = 256; continue; }
    for (i = 0; i < 16; i++) if (abs(l->kern[a][i]) > peak) peak = abs(l->kern[a][i]);
    for (i = 0; i < 16; i++) l->kshape[a][i] = peak > 255 ? l->kern[a][i] * 255 / peak : l->kern[a][i];
    if (!vl_kernel_ok(l->kshape[a])) return -1;
    mx[a] = 0;
    for (o = 0; o < on; o++) {
      n = layer_taps(l, a, o, on, vn, idx, wt);
      for (sa[o] = 0, k = 0; k < n; k++) sa[o] += wt[k];
      if (sa[o] > mx[a]) mx[a] = sa[o];
      if (sa[o] < 248 || sa[o] > 264) unity = 0;
    }
  }
  g = mx[0] * mx[1] / 256;
  if (g < 256) g = 256;
  /* the overlay: made again when the kernels, the size or the view change */
  sig = (int)(((unsigned)l->w * 31u + (unsigned)l->h) * 31u + (unsigned)vw * 7u + (unsigned)vh + (unsigned)g);
  for (a = 0; a < 2; a++) for (i = 0; i < 16; i++) sig = sig * 33 + (l->has_kern[a] ? l->kern[a][i] : 0);
  if (unity) {
    if (l->ovl) { dma_put(l->ovl_blk); l->ovl = NULL; }
  } else if (!l->ovl || l->ovl_sig != sig) {
    int pitch = (l->w + 15) & ~15;
    if (l->ovl) { dma_put(l->ovl_blk); l->ovl = NULL; }
    if (!(l->ovl = dma_get_cached((int)(((long long)pitch * l->h * 4 + 4095) / 4096), &l->ovl_blk, &l->ovl_phys))) return -1;
    l->ovl_pitch = pitch;
    for (y = 0; y < l->h; y++)
      for (x = 0; x < l->w; x++) {
        int s2 = (int)((long long)sxs[x] * sys_[y] / 256), al = 255 - s2 * 255 / g;
        l->ovl[(size_t)y * pitch + x] = (unsigned)(al < 0 ? 0 : al > 255 ? 255 : al) << 24;
      }
    dcache_clean(l->ovl, (size_t)pitch * l->h * 4);
    l->ovl_sig = sig;
  }
  /* the view brightened, where G is above one */
  if (g <= 264) {
    for (i = 0; i < 2; i++) if (l->gbuf[i]) { dma_put(l->gblk[i]); l->gbuf[i] = NULL; }
    l->gain = 256;
    return 0;
  }
  if (!l->gbuf[0] || l->gpitch < ((vw + 15) & ~15) || l->gain != g) {
    int pitch = (vw + 15) & ~15, pages = (int)(((long long)pitch * vh * 4 + 4095) / 4096);
    for (i = 0; i < 2; i++) if (l->gbuf[i]) { dma_put(l->gblk[i]); l->gbuf[i] = NULL; }
    for (i = 0; i < 2; i++)
      if (!(l->gbuf[i] = dma_get_cached(pages, &l->gblk[i], &l->gphys[i]))) {
        if (i) { dma_put(l->gblk[0]); l->gbuf[0] = NULL; }
        return -1;
      }
    l->gpitch = pitch; l->gain = g; l->gstale = 1;
  }
  if (l->gstale) {
    unsigned int * d = l->gbuf[l->gk ^ 1];
    const unsigned int * src = l->buf[l->shown];
    for (y = 0; y < vh; y++)
      for (x = 0; x < vw; x++) {
        unsigned int p = src[(size_t)(l->oy + y) * l->pitch + l->ox + x];
        int r = (int)((p >> 16 & 255) * (unsigned)g / 256), gr = (int)((p >> 8 & 255) * (unsigned)g / 256),
            b = (int)((p & 255) * (unsigned)g / 256);
        d[(size_t)y * l->gpitch + x] = (p & 0xFF000000u) | (unsigned)(r > 255 ? 255 : r) << 16 |
                                       (unsigned)(gr > 255 ? 255 : gr) << 8 | (unsigned)(b > 255 ? 255 : b);
      }
    dcache_clean(d, (size_t)l->gpitch * vh * 4);
    l->gk ^= 1; l->gstale = 0;
  }
  return 0;
}

/* the same along an axis without a kernel: smooth (two, as layers_draw's
   bilinear) or the nearest pixel (one) */
static int layer_taps_plain(const struct dlayer * l, int o, int on, int vn, int * idx, int * wt)
{
  long long u;
  if (on <= 0 || vn <= 0) { idx[0] = 0; wt[0] = 256; return 1; }
  if (!l->smooth) { idx[0] = (int)((long long)o * vn / on); wt[0] = 256; return 1; }
  u = (long long)(2 * o + 1) * vn * 256 / (2 * on) - 128;
  if (u < 0) u = 0;
  idx[0] = (int)(u >> 8); idx[1] = idx[0] + 1 < vn ? idx[0] + 1 : vn - 1;
  wt[1] = (int)(u & 255); wt[0] = 256 - wt[1];
  return 2;
}

#define KTAPS_W 4096                   /* (a kernel layer's taps across, precomputed: its width at most) */
static int ktap_n[KTAPS_W], ktap_i[KTAPS_W][4], ktap_w[KTAPS_W][4];

/* window w's layers, its content at (ox, oy) on the screen, each pixel
   k x k, within the clip, into the target (tpx): which 0, all; 1, those
   not the controller's elements; 2, those only. A video's hole under an
   opaque one is covered (the layer over the video) */
static void layers_draw(struct window * w, int ox, int oy, int q, int which)
{
  struct dlayer * ls[MAXLAYERS];
  int i, n = layers_of(w, ls);
  for (i = 0; i < n; i++) {
    struct dlayer * l = ls[i];
    int lx0, ly0, lx1, ly1, x0, y0, x1, y1, x, y, kern;
    if ((which == 1 && l->elem) || (which == 2 && !l->elem)) continue;
    if (!layer_clip(l, w, &lx0, &ly0, &lx1, &ly1)) continue;
    x0 = ox + ZM(lx0, q); y0 = oy + ZM(ly0, q); x1 = ox + ZM(lx1, q); y1 = oy + ZM(ly1, q);
    if (x0 < cx0) x0 = cx0;
    if (y0 < cy0) y0 = cy0;
    if (x1 > cx1) x1 = cx1;
    if (y1 > cy1) y1 = cy1;
    kern = l->has_kern[0] || l->has_kern[1];
    if (kern) {                          /* (its taps across, once a draw) */
      if (x1 - x0 > KTAPS_W) x1 = x0 + KTAPS_W;
      for (x = x0; x < x1; x++) {
        int lx = ZD(x - ox, q) - l->x, vw = LVW(l);
        ktap_n[x - x0] = l->has_kern[0] ? layer_taps(l, 0, lx, l->w, vw, ktap_i[x - x0], ktap_w[x - x0])
                                        : layer_taps_plain(l, lx, l->w, vw, ktap_i[x - x0], ktap_w[x - x0]);
      }
    }
    for (y = y0; y < y1; y++) {
      /* (the view scaled to the rectangle: the nearest pixel, or smooth,
         from four in 1/256ths; or by its kernels) */
      int vw = LVW(l), vh = LVH(l), ly = ZD(y - oy, q) - l->y;
      long long fy = l->h > 0 ? ((long long)(2 * ly + 1) * vh * 256 / (2 * l->h)) - 128 : 0;
      int sy0 = (int)(l->smooth ? (fy < 0 ? 0 : fy >> 8) : (long long)ly * vh / (l->h > 0 ? l->h : 1));
      int sy1 = sy0 + 1 < vh ? sy0 + 1 : vh - 1;
      unsigned int wy = l->smooth && fy > 0 ? (unsigned)(fy & 255) : 0;
      const unsigned int * src = l->buf[l->shown] + (size_t)(sy0 + l->oy) * l->pitch + l->ox;
      const unsigned int * src2 = l->buf[l->shown] + (size_t)(sy1 + l->oy) * l->pitch + l->ox;
      unsigned int * d = tpx(x0, y);
      int yi[4], yw[4], ny = !kern ? 0 : l->has_kern[1] ? layer_taps(l, 1, ly, l->h, vh, yi, yw)
                                                         : layer_taps_plain(l, ly, l->h, vh, yi, yw);
      /* (unscaled, unzoomed, its opacity full: the row as it is, no
         division nor branch a pixel. The ASUS X501U composed Ariadne's
         scrolling band 20 times slower than it copied the same rows into
         the screen: 6.7 s of 10 s, mynos-6hp8, 2026-12-23. The same
         pixels as below) */
      if (!kern && q == 4 && vw == l->w && vh == l->h && l->op >= 255) {
        const unsigned int * s = src + (x0 - ox - l->x);
        int nx = x1 - x0, i;
        if (!l->alpha)
          for (i = 0; i < nx; i++) d[i] = (s[i] & 0xFFFFFFu) | tgt_a;
        else
          /* (runs of transparent pixels skipped eight at a time; x / 255
             as (x + 1 + (x >> 8)) >> 8, the same for every x up to 255 x
             255: a layer mostly clear, Ariadne's pins over its page,
             cost most of a frame's composing) */
#define DIV255(x) (((x) + 1 + ((x) >> 8)) >> 8)
          for (i = 0; i < nx; ) {
            unsigned int p, a;
            if (i + 8 <= nx && !((s[i] | s[i + 1] | s[i + 2] | s[i + 3] | s[i + 4] | s[i + 5] | s[i + 6] | s[i + 7]) >> 24)) {
              i += 8;
              continue;
            }
            p = s[i]; a = p >> 24;
            if (a == 255) d[i] = (p & 0xFFFFFFu) | tgt_a;
            else if (a && d[i] != HOLE && d[i] != WHOLE) {
              unsigned int q = d[i], r = DIV255((p >> 16 & 255) * a + (q >> 16 & 255) * (255 - a)),
                           g = DIV255((p >> 8 & 255) * a + (q >> 8 & 255) * (255 - a)),
                           b = DIV255((p & 255) * a + (q & 255) * (255 - a));
              d[i] = r << 16 | g << 8 | b | tgt_a;
            }
            i++;
          }
#undef DIV255
        continue;
      }
      for (x = x0; x < x1; x++, d++) {
        int lx = ZD(x - ox, q) - l->x;
        unsigned int p, a;
        if (kern) {                      /* (by its kernels: the taps down times those across) */
          long long acc[4] = { 0, 0, 0, 0 };
          int t, u2, c, nx = ktap_n[x - x0];
          for (t = 0; t < ny; t++) {
            const unsigned int * s = l->buf[l->shown] + (size_t)(yi[t] + l->oy) * l->pitch + l->ox;
            for (u2 = 0; u2 < nx; u2++) {
              unsigned int q = s[ktap_i[x - x0][u2]];
              long long wq = (long long)yw[t] * ktap_w[x - x0][u2];
              for (c = 0; c < 4; c++) acc[c] += wq * ((q >> (8 * c)) & 255);
            }
          }
          for (p = 0, c = 0; c < 4; c++) {
            long long v = acc[c] >> 16;
            p |= (unsigned int)(v < 0 ? 0 : v > 255 ? 255 : v) << (8 * c);
          }
        } else if (vw == l->w && vh == l->h) p = src[lx];
        else if (!l->smooth) p = src[(long long)lx * vw / l->w];
        else {
          long long fx = (long long)(2 * lx + 1) * vw * 256 / (2 * l->w) - 128;
          int sx0 = fx < 0 ? 0 : (int)(fx >> 8), sx1 = sx0 + 1 < vw ? sx0 + 1 : vw - 1, c;
          unsigned int wx = fx > 0 ? (unsigned)(fx & 255) : 0, q00 = src[sx0], q01 = src[sx1], q10 = src2[sx0], q11 = src2[sx1];
          for (p = 0, c = 0; c < 32; c += 8) {
            unsigned int t = (((q00 >> c) & 255) * (256 - wx) + ((q01 >> c) & 255) * wx) * (256 - wy) +
                             (((q10 >> c) & 255) * (256 - wx) + ((q11 >> c) & 255) * wx) * wy;
            p |= (t >> 16) << c;
          }
        }
        a = l->alpha ? p >> 24 : 255;
        if (l->op < 255) a = a * (unsigned)l->op / 255;
        if (a == 255) *d = (p & 0xFFFFFFu) | tgt_a;
        else if (a && *d != HOLE && *d != WHOLE) {
          unsigned int q = *d, r = ((p >> 16 & 255) * a + (q >> 16 & 255) * (255 - a)) / 255,
                       g = ((p >> 8 & 255) * a + (q >> 8 & 255) * (255 - a)) / 255,
                       b = ((p & 255) * a + (q & 255) * (255 - a)) / 255;
          *d = r << 16 | g << 8 | b | tgt_a;
        }
      }
    }
  }
}

static void kf_stop(int slot, int lid);
static void post(struct window * w, const struct event * e);

/* a window's (lid 0) or a layer's place and opacity now, drawn: in
   element mode the controller's list, else the rectangles composed */
static void video_sync(void);
static void compose_window(struct window * w);
static void compose_content(struct window * w, int x, int y, int cw, int chh);
static void anim_set(struct window * w, struct dlayer * l, int flags, int x, int y, int op)
{
  if (!l) {
    int ox = w->x, oy = w->y, ow = SW(w), oh = SH(w);
    if (flags & 1) { w->x = x; w->y = y < TOP + TT(w) ? TOP + TT(w) : y; }
    if (flags & 2) w->op = op;
    if (!w->shown) return;
    if ((emode() || w->lifted) && w->eb && w->eb_sig) {
      if (ox != w->x || oy != w->y) { compose(ox - 1, oy - TT(w) - 1, ox + ow + 5, oy + oh + 5); compose_window(w); }
      video_sync();
      viewers_damage(ox - 1, oy - TT(w) - 1, ox + ow + 5, oy + oh + 5);
      viewers_damage(w->x - 1, w->y - TT(w) - 1, w->x + SW(w) + 5, w->y + SH(w) + 5);
    } else {
      compose(ox - 1, oy - TT(w) - 1, ox + ow + 5, oy + oh + 5);
      compose_window(w);
    }
  } else {
    int had, now, px0, py0, px1, py1, nx0, ny0, nx1, ny1, kz = ZQ(w);
    had = l->shown >= 0 && layer_clip(l, w, &px0, &py0, &px1, &py1);
    if (flags & 1) { l->x = x; l->y = y; }
    if (flags & 2) l->op = op;
    now = l->shown >= 0 && layer_clip(l, w, &nx0, &ny0, &nx1, &ny1);
    if (!w->shown || (!had && !now)) return;
    if (!had) { px0 = nx0; py0 = ny0; px1 = nx1; py1 = ny1; }
    /* (a lifted window's: its buffer drawn, as an element's) */
    if (now) {
      if (nx0 < px0) px0 = nx0;
      if (ny0 < py0) py0 = ny0;
      if (nx1 > px1) px1 = nx1;
      if (ny1 > py1) py1 = ny1;
    }
    if ((emode() || w->lifted) && w->eb && w->eb_sig) {
      video_sync();
      if (!l->elem) eb_draw(w, w->x + ZM(px0, kz) - ZE(kz), w->y + ZM(py0, kz) - ZE(kz), w->x + ZM(px1, kz) + 2 * ZE(kz), w->y + ZM(py1, kz) + 2 * ZE(kz), 0);
      viewers_damage(w->x + ZM(px0, kz) - ZE(kz), w->y + ZM(py0, kz) - ZE(kz), w->x + ZM(px1, kz) + 2 * ZE(kz), w->y + ZM(py1, kz) + 2 * ZE(kz));
    } else compose_content(w, px0, py0, px1 - px0, py1 - py0);
  }
}

/* the animations a step on (the timer's, every 10 ms while one runs) */
static void anims_tick(long now)
{
  int i;
  for (i = 0; i < MAXANIM; i++) {
    struct anim * a = &anims[i];
    struct window * w;
    struct dlayer * l = NULL;
    double f, e;
    int k;
    if (!a->used) continue;
    w = &win[a->win];
    if (a->lid) for (k = 0; k < nlay && !l; k++) if (lay[k].used && lay[k].id == a->lid) l = &lay[k];
    if (!w->used || (a->lid && !l)) { a->used = 0; continue; }
    if (a->lift && !w->lifted && !emode() && now - a->t0 > 40) {   /* (not on a plane: at once) */
      anim_set(w, l, a->flags, a->tx, a->ty, a->to);
      a->used = 0;
      continue;
    }
    f = a->ms > 0 ? (double)(now - a->t0) / (double)a->ms : 1.0;
    if (f >= 1.0) f = 1.0;
    e = f * f * (3.0 - 2.0 * f);          /* (eased: slow, fast, slow) */
    anim_set(w, l, a->flags, a->fx + (int)((a->tx - a->fx) * e), a->fy + (int)((a->ty - a->fy) * e),
             a->fo + (int)((a->to - a->fo) * e));
    if (f >= 1.0) a->used = 0;
    else fast_until = now + 100;
  }
}

/* an animation of a window (lid 0) or of a layer from where it is now,
   replacing one of the same; ms 0: at once */
static void anim_start(struct window * w, struct dlayer * l, int flags, int x, int y, int op, int ms)
{
  int i, slot = (int)(w - win), lid = l ? l->id : 0;
  struct anim * a = NULL;
  for (i = 0; i < MAXANIM; i++) if (anims[i].used && anims[i].win == slot && anims[i].lid == lid) anims[i].used = 0;
  kf_stop(slot, lid);                    /* (a keyframes of the same: replaced) */
  if (ms <= 0) { anim_set(w, l, flags, x, y, op); return; }
  for (i = 0; i < MAXANIM && !a; i++) if (!anims[i].used) a = &anims[i];
  if (!a) { anim_set(w, l, flags, x, y, op); return; }
  a->used = 1; a->win = slot; a->lid = lid; a->flags = flags; a->lift = 0;
  a->fx = l ? l->x : w->x; a->fy = l ? l->y : w->y; a->fo = l ? l->op : w->op;
  a->tx = flags & 1 ? x : a->fx; a->ty = flags & 1 ? y : a->fy; a->to = flags & 2 ? op : a->fo;
  a->t0 = now_ms(); a->ms = ms;
  fast_until = a->t0 + ms + 100;
}

/* keyframe animations (display/1's keyframes, mynos-sfo8): CSS's
   animations as displayd's own. Segments in turn, each its duration, the
   values it ends at (x, y: flags 1; opacity: flags 2) and its timing
   (CSS's: linear; cubic-bezier; steps), evaluated continuously; a delay
   (negative: started that long ago), iterations in thousandths (0:
   infinite), a direction, a fill; the 0% values given or where the
   target is. Answered at once; the end told to the program if it asked */
#define MAXKF 16
#define KF_SEGS 16
struct kseg { int ms, flags, x, y, op, timing, a, b, c, d; };
static struct kf {
  int used, win, lid, delay, iters, dir, fill, notify, flags;
  int bx, by, bo;                      /* where the target was */
  int sx, sy, so;                      /* the 0% values (given, else where it was) */
  long t0;
  int nseg;
  struct kseg seg[KF_SEGS];
} kfs[MAXKF];

/* a cubic Bezier's y at x (CSS's cubic-bezier, control points in
   thousandths): x's parameter by Newton's steps, bisection if they stall */
static double bez(double x1, double y1, double x2, double y2, double x)
{
  double t = x, lo = 0, hi = 1;
  int i;
  for (i = 0; i < 8; i++) {
    double cx = 3 * x1 * t * (1 - t) * (1 - t) + 3 * x2 * t * t * (1 - t) + t * t * t - x;
    double dx = 3 * x1 * (1 - t) * (1 - t) + 6 * (x2 - x1) * t * (1 - t) + 3 * (1 - x2) * t * t;
    if (cx > -1e-6 && cx < 1e-6) break;
    if (dx < 1e-6 && dx > -1e-6) break;
    t -= cx / dx;
    if (t < 0 || t > 1) break;
  }
  if (t < 0 || t > 1 || i == 8) {
    for (t = x, i = 0; i < 30; i++) {
      double cx = 3 * x1 * t * (1 - t) * (1 - t) + 3 * x2 * t * t * (1 - t) + t * t * t;
      if (cx < x) lo = t; else hi = t;
      t = (lo + hi) / 2;
    }
  }
  return 3 * y1 * t * (1 - t) * (1 - t) + 3 * y2 * t * t * (1 - t) + t * t * t;
}

/* a segment's timing at p (0..1): 0 linear; 1 cubic-bezier(a, b, c, d in
   thousandths); 2 steps(a, b: 0 jump-end, 1 jump-start, 2 jump-none, 3
   jump-both); 3 ease, 4 ease-in, 5 ease-out, 6 ease-in-out */
static double timing(const struct kseg * s, double p)
{
  if (p <= 0) {                        /* (steps jumping at the start: their first step at once) */
    int n = s->a > 0 ? s->a : 1;
    return s->timing == 2 && s->b == 1 ? 1.0 / n : s->timing == 2 && s->b == 3 ? 1.0 / (n + 1) : 0;
  }
  if (p >= 1) return 1;
  switch (s->timing) {
  case 1: return bez(s->a / 1000.0, s->b / 1000.0, s->c / 1000.0, s->d / 1000.0, p);
  case 2: {
    int n = s->a > 0 ? s->a : 1, k = (int)(p * n);
    double v;
    switch (s->b) {
    case 1: v = (double)(k + 1) / n; break;
    case 2: v = n > 1 ? (double)k / (n - 1) : 1; break;
    case 3: v = (double)(k + 1) / (n + 1); break;
    default: v = (double)k / n; break;
    }
    return v < 0 ? 0 : v > 1 ? 1 : v;
  }
  case 3: return bez(0.25, 0.1, 0.25, 1.0, p);
  case 4: return bez(0.42, 0, 1.0, 1.0, p);
  case 5: return bez(0, 0, 0.58, 1.0, p);
  case 6: return bez(0.42, 0, 0.58, 1.0, p);
  default: return p;
  }
}

/* a keyframes' values at t ms into one iteration (forward) */
static void kf_at(const struct kf * k, long t, int * x, int * y, int * o)
{
  int cx = k->sx, cy = k->sy, co = k->so, i;
  for (i = 0; i < k->nseg; i++) {
    const struct kseg * s = &k->seg[i];
    int ex = s->flags & 1 ? s->x : cx, ey = s->flags & 1 ? s->y : cy, eo = s->flags & 2 ? s->op : co;
    if (t < s->ms || i == k->nseg - 1) {
      double e = timing(s, s->ms > 0 ? (double)t / s->ms : 1.0);
      *x = cx + (int)((ex - cx) * e); *y = cy + (int)((ey - cy) * e); *o = co + (int)((eo - co) * e);
      return;
    }
    t -= s->ms;
    cx = ex; cy = ey; co = eo;
  }
  *x = cx; *y = cy; *o = co;
}

/* the keyframes a step on: their values now set; the ended ones told
   (notify) and left as their fill says */
static void kfs_tick(long now)
{
  int i, k;
  for (i = 0; i < MAXKF; i++) {
    struct kf * a = &kfs[i];
    struct window * w;
    struct dlayer * l = NULL;
    long d = 0, t;
    int x, y, o, done = 0, fl = a->fill;
    if (!a->used) continue;
    w = &win[a->win];
    if (a->lid) for (k = 0; k < nlay && !l; k++) if (lay[k].used && lay[k].id == a->lid) l = &lay[k];
    if (!w->used || (a->lid && !l)) { a->used = 0; continue; }
    for (k = 0; k < a->nseg; k++) d += a->seg[k].ms;
    t = now - a->t0 - a->delay;
    if (d <= 0) d = 1;
    if (t < 0) {                         /* (its delay: the 0% values held if backwards or both) */
      if (fl == 2 || fl == 3) { kf_at(a, 0, &x, &y, &o); anim_set(w, l, a->flags, x, y, o); }
      fast_until = now + 100;
      continue;
    }
    {
      long long done_ms = a->iters > 0 ? (long long)a->iters * d / 1000 : -1;   /* (its whole length) */
      long long tt = t;
      long it, tl;
      int rev;
      if (done_ms >= 0 && tt >= done_ms) { tt = done_ms; done = 1; }
      it = (long)(tt / d); tl = (long)(tt - (long long)it * d);
      if (done && tl == 0 && it > 0) { it--; tl = d; }   /* (an end on an iteration's end: that iteration's) */
      rev = a->dir == 1 || (a->dir == 2 && (it & 1)) || (a->dir == 3 && !(it & 1));
      kf_at(a, rev ? d - tl : tl, &x, &y, &o);
    }
    if (done) {
      if (fl == 1 || fl == 3) anim_set(w, l, a->flags, x, y, o);   /* (forwards: kept) */
      else anim_set(w, l, a->flags, a->bx, a->by, a->bo);          /* (none: back as it was) */
      if (a->notify) {
        struct event e;
        memset(&e, 0, sizeof e);
        e.kind = EV_ANIM_END; e.x = a->lid; e.y = a->iters;
        post(w, &e);
      }
      a->used = 0;
    } else {
      anim_set(w, l, a->flags, x, y, o);
      fast_until = now + 100;
    }
  }
}

static void kf_stop(int slot, int lid)
{
  int i;
  for (i = 0; i < MAXKF; i++) if (kfs[i].used && kfs[i].win == slot && kfs[i].lid == lid) kfs[i].used = 0;
}

/* a window less than opaque, composed (displayd's software path): drawn
   over a copy of what is under it, that blended back by its opacity */
static void draw_window_faded(struct window * w, int focused)
{
  int x0 = w->x - 1 > cx0 ? w->x - 1 : cx0, y0 = w->y - TT(w) - 1 > cy0 ? w->y - TT(w) - 1 : cy0;
  int x1 = w->x + SW(w) + 5 < cx1 ? w->x + SW(w) + 5 : cx1, y1 = w->y + SH(w) + 5 < cy1 ? w->y + SH(w) + 5 : cy1;
  int sx0 = cx0, sy0 = cy0, sx1 = cx1, sy1 = cy1, x, y, rw = x1 - x0;
  unsigned int * t, a = (unsigned)w->op;
  if (x0 >= x1 || y0 >= y1 || tgt || !(t = malloc((size_t)rw * (y1 - y0) * 4))) return;
  for (y = y0; y < y1; y++) memcpy(t + (size_t)(y - y0) * rw, back + (long)y * W + x0, (size_t)rw * 4);
  tgt = t; tgt_stride = rw; tgt_ox = x0; tgt_oy = y0; tgt_a = 0;
  cx0 = x0; cy0 = y0; cx1 = x1; cy1 = y1;
  draw_window(w, focused);
  tgt = NULL;
  cx0 = sx0; cy0 = sy0; cx1 = sx1; cy1 = sy1;
  for (y = y0; y < y1; y++) {
    unsigned int * d = back + (long)y * W + x0, * s = t + (size_t)(y - y0) * rw;
    for (x = 0; x < rw; x++) {
      unsigned int p = s[x], q = d[x];
      if (p == HOLE || q == HOLE || q == WHOLE) { d[x] = p; continue; }
      d[x] = (((p >> 16 & 255) * a + (q >> 16 & 255) * (255 - a)) / 255) << 16 |
             (((p >> 8 & 255) * a + (q >> 8 & 255) * (255 - a)) / 255) << 8 |
             ((p & 255) * a + (q & 255) * (255 - a)) / 255;
    }
  }
  free(t);
}

/* a window seen for the first time: faded in where the controller does
   it (its elements' alpha: no pixels drawn; Intel's planes with alpha
   once lifted, while windows are: mynos-czfl); elsewhere at once */
static void appear(struct window * w)
{
  int i;
  if (w->popup) return;                  /* (a menu: at once) */
  if (emode() && vl_has_shown()) {
    w->op = 0;
    anim_start(w, NULL, 2, 0, 0, 255, 150);
    return;
  }
  if (!(nlifted > 0 && vl_has_lift() && !vl_lift_opaque())) return;
  w->op = 0;
  anim_start(w, NULL, 2, 0, 0, 255, 150);
  for (i = 0; i < MAXANIM; i++)
    if (anims[i].used && anims[i].win == (int)(w - win) && anims[i].lid == 0) anims[i].lift = 1;
}

/* the outline of the size a grip asks for */
static void draw_outline(void)
{
  struct window * w = &win[resizing];
  int x0 = w->x - 1, y0 = w->y - TT(w) - 1, x1 = w->x + rs_w + 1, y1 = w->y + rs_h + 1;
  fill(x0, y0, x1, y0 + 2, C_ACCENT);
  fill(x0, y1 - 2, x1, y1, C_ACCENT);
  fill(x0, y0, x0 + 2, y1, C_ACCENT);
  fill(x1 - 2, y0, x1, y1, C_ACCENT);
}

static void draw_menu(void)
{
  int i, y = TOP;
  fill(MENU_X, y, MENU_X + MENU_W, y + NMENU * MENU_ITEM + 8, C_MENU);
  fill(MENU_X, y + NMENU * MENU_ITEM + 8, MENU_X + MENU_W, y + NMENU * MENU_ITEM + 9, C_BORDER);
  for (i = 0; i < NMENU; i++) {
    int iy = y + 4 + i * MENU_ITEM;
    if (!menu[i].label) {
      fill(MENU_X + 8, iy + MENU_ITEM / 2, MENU_X + MENU_W - 8, iy + MENU_ITEM / 2 + 1, 0xC0C8D0);
      continue;
    }
    if (px >= MENU_X && px < MENU_X + MENU_W && py >= iy && py < iy + MENU_ITEM)
      fill(MENU_X + 2, iy, MENU_X + MENU_W - 2, iy + MENU_ITEM, 0xD8E6F2);
    text(MENU_X + 14, iy + 3, menu[i].label, 18, C_MENU_TEXT, 0);
  }
}

static int window_at(int x, int y);

static int in_content(const struct window * w, int x, int y)
{
  return x >= w->x && x < w->x + SW(w) && y >= w->y && y < w->y + SH(w);
}

/* the window under a point; with one on the whole screen, that one or a
   popup of its own */
static int pointer_over(int x, int y)
{
  int i;
  if (!(fullscreen >= 0 && win[fullscreen].used)) return window_at(x, y);
  for (i = norder - 1; i >= 0; i--) {
    struct window * w = &win[order[i]];
    if (w->used && w->shown && w->popup && w->parent == fullscreen && in_content(w, x, y)) return order[i];
  }
  return fullscreen;
}

/* the pointer's picture: the one the window under it asked for, over its
   content; else the arrow */
static int next_picture = 1;
static struct pimage * pointer_now(void)
{
  static struct pimage * shapes[POINTER_RESIZE + 1];
  int i, r, c, k = 0;
  if (!shapes[0])                        /* (the shapes above, as pictures: once) */
    for (i = 0; i <= POINTER_RESIZE; i++) {
      static struct { struct pimage p; unsigned int px[PW * PH]; } mem[POINTER_RESIZE + 1];
      struct pimage * p = &mem[i].p;
      p->w = PW; p->h = PH; p->hx = PHX; p->hy = 0; p->serial = next_picture++;
      for (r = 0; r < PH; r++)
        for (c = 0; c < PW; c++) {
          char v = pointer_shapes[i][r][c];
          p->px[r * PW + c] = v == ' ' ? 0 : v == 'X' ? 0xFF000000u : 0xFFFFFFFFu;
        }
      shapes[i] = p;
    }
  if (holding()) return shapes[POINTER_NONE];
  if (resizing >= 0) return shapes[POINTER_RESIZE];
  i = pointer_over(px, py);
  if (i >= 0 && !menu_open) {
    struct window * w = &win[i];
    if (i == fullscreen) return w->pimg ? w->pimg : shapes[w->pointer];
    if (w->resizable && !w->bare && in_content(w, px, py) && px >= w->x + SW(w) - GRIP && py >= w->y + SH(w) - GRIP)
      k = POINTER_RESIZE;                /* (its grip) */
    else if (in_content(w, px, py)) {
      if (w->pimg) return w->pimg;
      k = w->pointer;
    }
  }
  return shapes[k];
}

/* the hardware's cursor, if it is the pointer */
static int pointer_hard(const struct pimage * p)
{
  igfx_cursor(px - p->hx, py - p->hy, p->serial, p->px, p->w, p->h);    /* (Intel's) */
  radeon_cursor(px - p->hx, py - p->hy, p->serial, p->px, p->w, p->h);  /* (a Radeon's) */
  if (!igfx_cursor_live() && !radeon_cursor_live()) return 0;
  drawn_w = 0;
  return 1;
}

static void draw_pointer(void)
{
  const struct pimage * p = pointer_now();
  int r, c, x0 = px - p->hx, y0 = py - p->hy;
  if (pointer_hard(p)) return;
  drawn_x = x0; drawn_y = y0; drawn_w = p->w; drawn_h = p->h;
  /* (drawn before it was told to move: that place is to compose too) */
  if (prect[0] >= prect[2]) { prect[0] = x0; prect[1] = y0; prect[2] = x0 + p->w; prect[3] = y0 + p->h; }
  else {
    if (x0 < prect[0]) prect[0] = x0;
    if (y0 < prect[1]) prect[1] = y0;
    if (x0 + p->w > prect[2]) prect[2] = x0 + p->w;
    if (y0 + p->h > prect[3]) prect[3] = y0 + p->h;
  }
  for (r = 0; r < p->h; r++)
    for (c = 0; c < p->w; c++) {
      unsigned int v = p->px[r * p->w + c], a = v >> 24, * d, q;
      int x = x0 + c, y = y0 + r;
      drawn_at[r][c] = a != 0;
      if (!a || x < cx0 || x >= cx1 || y < cy0 || y >= cy1) continue;
      d = &back[y * W + x];
      q = under[r][c] = *d;
      if (a == 255) *d = v & 0xFFFFFFu;
      else if (q == WHOLE || q == HOLE) {
        /* (what is under it is the controller's: a pixel is the
           pointer's or it is not) */
        if (a >= 128)
          *d = ((v >> 16 & 255) * 255 / a) << 16 | ((v >> 8 & 255) * 255 / a) << 8 | (v & 255) * 255 / a;
      } else {
        unsigned int n = 255 - a;
        unsigned int cr = (v >> 16 & 255) + (q >> 16 & 255) * n / 255, cg = (v >> 8 & 255) + (q >> 8 & 255) * n / 255;
        unsigned int cb = (v & 255) + (q & 255) * n / 255;
        *d = (cr > 255 ? 255 : cr) << 16 | (cg > 255 ? 255 : cg) << 8 | (cb > 255 ? 255 : cb);
      }
    }
}

/* the pointer moved, or its picture changed: shown where it is */
static void compose(int x0, int y0, int x1, int y1);
static void pointer_redraw(void)
{
  const struct pimage * p = pointer_now();
  int o[4];
  if (pointer_hard(p)) return;           /* (a register: no redraw) */
  memcpy(o, prect, sizeof o);
  prect[0] = px - p->hx; prect[1] = py - p->hy;
  prect[2] = prect[0] + p->w; prect[3] = prect[1] + p->h;
  if (o[0] < o[2]) compose(o[0], o[1], o[2], o[3]);
  compose(prect[0], prect[1], prect[2], prect[3]);
}

/* the window that has the whole screen: its zoom (quarters) and where its
   pixels start. Zoomed to fit (entered with a zoom), the largest step
   that fits, or whole factor past the steps' (an emulator's small
   window), in the middle; else at its size, at the top left */
static void full_geometry(struct window * w, int * q, int * ox, int * oy)
{
  *q = 4; *ox = 0; *oy = 0;
  if (w->fit && w->w > 0 && w->h > 0) {
    int i, kx = W / w->w, ky = H / w->h, k = kx < ky ? kx : ky;
    for (i = NZSTEPS - 1; i > 0; i--)
      if (ZM(w->w, zoom_steps[i]) <= W && ZM(w->h, zoom_steps[i]) <= H) break;
    *q = 4 * k > zoom_steps[i] ? 4 * k : zoom_steps[i];
    *ox = (W - ZM(w->w, *q)) / 2;
    *oy = (H - ZM(w->h, *q)) / 2;
    if (*ox < 0) *ox = 0;
    if (*oy < 0) *oy = 0;
  }
}

/* compose a rectangle of the screen, and show it (under the lock) */
static void compose_inner(int x0, int y0, int x1, int y1);
/* (element mode) the top element's content: the bar, the pointer; the
   whole screen while a menu, a panel or a resize outline is there (or
   was, at the last compose) */
static int top_full_was, ptr_was[4];
static void compose_top(int x0, int y0, int x1, int y1)
{
  int full = menu_open || volume_open || net_open || bat_open || resizing >= 0;
  const struct pimage * pi = pointer_now();
  int p0 = px - pi->hx, p1 = py - pi->hy, p2 = p0 + pi->w, p3 = p1 + pi->h;
  int bx1 = x1 < W ? x1 : W, by1 = y1 < TOP ? y1 : TOP;
  if (x0 < bx1 && y0 < by1) compose_inner(x0, y0, bx1, by1);
  if (full || top_full_was) compose_inner(x0, y0, x1, y1);
  else {
    int a0 = p0 < ptr_was[0] ? p0 : ptr_was[0], a1 = p1 < ptr_was[1] ? p1 : ptr_was[1];
    int a2 = p2 > ptr_was[2] ? p2 : ptr_was[2], a3 = p3 > ptr_was[3] ? p3 : ptr_was[3];
    if (a0 < x0) a0 = x0;
    if (a1 < y0) a1 = y0;
    if (a2 > x1) a2 = x1;
    if (a3 > y1) a3 = y1;
    if (a0 < a2 && a1 < a3) compose_inner(a0, a1, a2, a3);
  }
  top_full_was = full;
  ptr_was[0] = p0; ptr_was[1] = p1; ptr_was[2] = p2; ptr_was[3] = p3;
  if (x0 < 0) x0 = 0;
  if (y0 < 0) y0 = 0;
  if (x1 > W) x1 = W;
  if (y1 > H) y1 = H;
  if (x0 < x1 && y0 < y1) viewers_damage(x0, y0, x1, y1);
  video_sync();
}

static void compose(int x0, int y0, int x1, int y1)
{
  static int emode_was;
  long long t = stats_us();
  if (active && emode()) {
    /* (element mode begun: the session's start, a window's whole screen
       left: the top element made transparent everywhere once) */
    if (!emode_was) { top_full_was = 1; compose_top(0, 0, W, H); }
    compose_top(x0, y0, x1, y1);
  } else compose_inner(x0, y0, x1, y1);
  emode_was = active && emode();
  stats.composes++;
  stats.compose_us += stats_us() - t;
  if (x1 > x0 && y1 > y0) stats.compose_px += (long long)(x1 - x0) * (y1 - y0);
  stats_say();
}

/* (with /etc/drivers/displaytimes, read at the first frame: the time
   composing into back and copying into the screen, every 10 s in the
   log: where a frame's time goes, before a GPU's copy engine takes the
   copy; the ASUS X501U's, mynos-6hp8) */
static int dtimes = -1;
static long long dt_compose, dt_copy, dt_bytes, dt_since, dt_gpu;
static int dt_frames;
static long long now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000LL + t.tv_nsec / 1000;
}
static void dtimes_say(long long t)
{
  if (!dt_since) { dt_since = t; return; }
  if (t - dt_since < 10000000LL) return;
  if (dt_frames)
    mynos_log("displayd: times (%lld s): %d frames, composing %lld ms, copying into the screen %lld ms (%lld KB)%s%lld%s\n",
              (t - dt_since) / 1000000LL, dt_frames, dt_compose / 1000, dt_copy / 1000, dt_bytes / 1024,
              gscreen_live() ? ", waiting for the GPU " : "", gscreen_live() ? dt_gpu / 1000 : 0LL,
              gscreen_live() ? (gscreen_copies() ? " ms (its copies)" : " ms") : "");
  dt_compose = dt_copy = dt_bytes = dt_gpu = 0; dt_frames = 0; dt_since = t;
}

/* (with /etc/drivers/displaytimes, at a session's start: 4 MB of ordinary
   memory and 4 MB of DMA memory written and read, timed: the ASUS X501U
   composed 5 times faster into a back buffer of DMA memory) */
static void mem_bench(void)
{
  static unsigned int * m, * d;
  static unsigned long dbus;
  const size_t n = 4u << 20;
  unsigned int * bufs[2];
  const char * names[2] = { "ordinary (malloc)", "DMA (dmaAlloc)" };
  int k, rep;
  if (!m) m = malloc(n);
  if (!d) d = mynos_dmaAlloc((int)(n / 4096), &dbus);
  bufs[0] = m; bufs[1] = d;
  for (k = 0; k < 2; k++) {
    long long t0, tw, tr;
    volatile unsigned int sum = 0;
    size_t i;
    if (!bufs[k]) { mynos_log("displayd: memory: %s: none\n", names[k]); continue; }
    memset(bufs[k], 0, n);                         /* (its pages there) */
    t0 = now_us();
    for (rep = 0; rep < 32; rep++) memset(bufs[k], rep, n);
    tw = now_us() - t0;
    t0 = now_us();
    for (rep = 0; rep < 32; rep++) { unsigned int s2 = 0; for (i = 0; i < n / 4; i += 8) s2 += bufs[k][i]; sum += s2; }
    tr = now_us() - t0;
    mynos_log("displayd: memory: %s at %p: written %lld MB/s, read %lld MB/s\n", names[k], (void *)bufs[k],
              tw ? 128LL * 1000000 / tw : 0, tr ? 128LL * 1000000 / tr : 0);
  }
}

static void compose_inner(int x0, int y0, int x1, int y1)
{
  int i, y;
  long long t0 = 0, t1 = 0;
  if (!active) return;
  if (x0 < 0) x0 = 0;
  if (y0 < 0) y0 = 0;
  if (x1 > W) x1 = W;
  if (y1 > H) y1 = H;
  if (x0 >= x1 || y0 >= y1) return;
  if (dtimes < 0) { dtimes = mynos_switch("displaytimes", NULL, 0) != NULL; if (dtimes) mem_bench(); }
  if (dtimes) t0 = now_us();
  gscreen_wait();                        /* (back read by the GPU, gpud: its last jobs done first) */
  if (dtimes) { long long wv = gscreen_waited(); dt_gpu += wv; t0 += wv; }
  if (gpu_lost_now) {                    /* (the GPU given up: its layers dropped, all composed again) */
    gpu_lost_now = 0;
    gpu_lost_drop();
    x0 = 0; y0 = 0; x1 = W; y1 = H;
  }
  cx0 = x0; cy0 = y0; cx1 = x1; cy1 = y1;
  if (cur_desk == DESK_GATE) {           /* who is at the screen: nobody's windows */
    draw_gate();
    draw_pointer();
  } else if (fullscreen >= 0 && win[fullscreen].used) {
    struct window * w = &win[fullscreen];
    unsigned int * src = w->copy ? w->copy : w->pix;
    int k, q, ox, oy;
    if (!w->pimg) {                      /* (its own pointer, if any) */
      igfx_cursor_hide();
      radeon_cursor_hide();
    }
    full_geometry(w, &q, &ox, &oy);
    k = q / 4;
    /* its pixels where it has them (it may still be smaller than the
       screen, before it answers the resize; or zoomed to fit), black
       elsewhere */
    for (y = y0; y < y1; y++) {
      int x;
      unsigned int * dst = back + y * W;
      if (!src || y < oy || y >= oy + ZM(w->h, q)) {
        for (x = x0; x < x1; x++) dst[x] = 0;
        continue;
      }
      if (q == 4) {                      /* (a row's piece at once) */
        int xs = x0 > ox ? x0 : ox, xe = x1 < ox + w->w ? x1 : ox + w->w;
        for (x = x0; x < xs && x < x1; x++) dst[x] = 0;
        if (xe > xs) memcpy(dst + xs, src + (y - oy) * (w->copy ? w->cs : w->ps) + (xs - ox), (xe - xs) * 4);
        for (x = xe > xs ? xe : xs; x < x1; x++) dst[x] = 0;
        continue;
      }
      {
        int xs = x0 > ox ? x0 : ox, xe = x1 < ox + ZM(w->w, q) ? x1 : ox + ZM(w->w, q);
        for (x = x0; x < xs && x < x1; x++) dst[x] = 0;
        if (xe > xs) {
          if (q % 4)                     /* a fraction: smooth */
            zoom_frac_row(dst + xs, src, w->copy ? w->cs : w->ps, w->w, w->h, xs - ox, y - oy, xe - xs, q);
          else if (y > y0 && y > oy && (y - oy) % k != 0)   /* the row above, again */
            memcpy(dst + xs, dst - W + xs, (xe - xs) * 4);
          else
            zoom_row(dst + xs, src + ((y - oy) / k) * (w->copy ? w->cs : w->ps), xs - ox, xe - xs, k);
        }
        for (x = xe > xs ? xe : xs; x < x1; x++) dst[x] = 0;
      }
    }
    video_holes(w, ox, oy, q);
    layers_draw(w, ox, oy, q, 0);
    for (i = 0; i < norder; i++) {       /* (its menus) */
      struct window * m = &win[order[i]];
      if (m->used && m->shown && m->popup && m->parent == fullscreen) draw_window(m, 0);
    }
    /* the top bar is gone, its warning is not: the screen read, or
       driven, from elsewhere shows over the window's top right corner */
    if (viewers_open()) {
      int v = viewers_open();
      fill(W - 76, 3, W - 4, TOP - 4, v == 2 ? 0xB0452E : 0x2F5F7F);
      text(W - 70, 4, v == 2 ? "REMOTE" : "SHARED", 6, 0xFFFFFF, 1);
    }
    if (ipc_shown()) {
      int right = viewers_open() ? W - 78 : W - 4;
      fill(right - 36, 3, right, TOP - 4, 0x2F7F4F);
      text(right - 30, 4, "IPC", 3, 0xFFFFFF, 1);
    }
    if (w->pimg) draw_pointer();         /* (a window that gives displayd its pointer) */
  } else if (emode()) {
    /* (element mode: the desktop and the windows are the controller's
       elements; here only what is over them, the rest transparent) */
    fill(x0, y0, x1, y1, WHOLE);
    desk_part = 2;
    draw_desktop();
    desk_part = 0;
    if (resizing >= 0) draw_outline();
    if (menu_open) draw_menu();
    if (volume_open) draw_volume();
    if (net_open) draw_net();
    if (bat_open) draw_bat_panel();
    draw_pointer();
  } else {
  /* a rectangle all inside the content of a window (a game's frame, a
     video's): its pixels cover the desktop and the windows below it,
     not drawn (they would be drawn over at once) */
  int first = -1;
  for (i = norder - 1; i >= 0 && first < 0; i--) {
    struct window * w = &win[order[i]];
    if (w->used && w->shown && !w->lifted && (w->copy || w->pix) && x0 >= w->x && y0 >= w->y &&
        x1 <= w->x + SW(w) && y1 <= w->y + SH(w))
      first = i;
  }
  if (first < 0) { draw_desktop(); first = 0; }
  for (i = first; i < norder; i++) {
    struct window * w = &win[order[i]];
    if (!w->used || !w->shown) continue;
    if (w->lifted) {                     /* (on a plane; on an opaque one, its shadow here) */
      if (vl_lift_opaque()) draw_shadow(w);
      continue;
    }
    if (w->op >= 255) draw_window(w, order[i] == focus);
    else if (w->op > 0) draw_window_faded(w, order[i] == focus);
  }
  if (resizing >= 0) draw_outline();
  if (menu_open) draw_menu();
  if (volume_open) draw_volume();
  if (net_open) draw_net();
  if (bat_open) draw_bat_panel();
  draw_pointer();
  }
  if (dtimes) t1 = now_us();
  {
  /* (a PC's Intel screen in two buffers, igfx_flip: this frame into the
     one not shown, with the rectangle of the frame before, which it
     lacks; flipped to it at the next frame's start) */
  static int fx0, fy0, fx1, fy1, fset;
  int cx0 = x0, cy0 = y0, cx1 = x1, cy1 = y1, ffull = 0;
  unsigned int * dst = fb, * ft = screen_dark ? NULL : igfx_flip_target(&ffull);
  if (ft) {
    dst = ft;
    if (ffull || !fset) { cx0 = 0; cy0 = 0; cx1 = W; cy1 = H; }
    else {
      if (fx0 < cx0) cx0 = fx0;
      if (fy0 < cy0) cy0 = fy0;
      if (fx1 > cx1) cx1 = fx1;
      if (fy1 > cy1) cy1 = fy1;
    }
    fx0 = x0; fy0 = y0; fx1 = x1; fy1 = y1; fset = 1;
  }
  if (mem_screen) ;                      /* (nobody looks at it but the viewers) */
  else if (!screen_dark && pifb16 && fb == pifb_map) {
    for (y = y0; y < y1; y++) {             /* (a Pi 5's: 0xRRGGBB to RGB565) */
      unsigned short * d = (unsigned short *)fb + y * FBW + x0;
      const unsigned int * p = back + y * W + x0;
      int x;
      for (x = x0; x < x1; x++, p++)
        *d++ = (unsigned short)((*p >> 8 & 0xF800) | (*p >> 5 & 0x07E0) | (*p >> 3 & 0x1F));
    }
  } else if (!screen_dark && alpha_screen()) {
    for (y = cy0; y < cy1; y++) {           /* (a Pi's at 32 bits: ARGB, the alpha opaque;
                                               0 a transparent pixel, a Pi 5's screen
                                               black: mynos-lm9z.15; a PC's with video
                                               layers, its screen on an alpha plane) */
      unsigned int * d = dst + y * FBW + cx0;
      const unsigned int * p = back + y * W + cx0;
      int x;
      if (holes_live && vl_hole()) {     /* (a key colour: the layer over the screen shows
                                            there; a pixel of that colour otherwise nudged) */
        unsigned int key = vl_hole();
        for (x = cx0; x < cx1; x++, p++) {
          unsigned int v = *p | 0xFF000000u;
          *d++ = *p == HOLE || *p == WHOLE ? key : v == key ? v ^ 1u : v;
        }
      } else if (holes_live)             /* (a layer's hole: alpha 0, the layer shows) */
        for (x = cx0; x < cx1; x++, p++) *d++ = *p == HOLE || *p == WHOLE ? 0 : *p | 0xFF000000u;
      else
        for (x = cx0; x < cx1; x++) *d++ = *p++ | 0xFF000000u;
    }
    if (vgpu) vgpu_flush(x0, y0, x1, y1);   /* (a test's layers only) */
  } else if (!screen_dark) {
    if (dst == fb && (gscreen_copies() || vl_into_screen()))   /* (the GPU's copies, its layers: gpud) */
      screen_copy(cx0, cy0, cx1, cy1);
    else
      for (y = cy0; y < cy1; y++)
        memcpy(dst + y * FBW + cx0, back + y * W + cx0, (cx1 - cx0) * 4);
    if (vgpu) vgpu_flush(x0, y0, x1, y1);
  }
  if (ft) {                              /* (written back from the caches, then flipped) */
    for (y = cy0; y < cy1; y++) dcache_clean(dst + y * FBW + cx0, (size_t)(cx1 - cx0) * 4);
    igfx_flip_commit();
  }
  if (dtimes) {
    long long t2 = now_us();
    dt_compose += t1 - t0; dt_copy += t2 - t1; dt_frames++;
    dt_bytes += (long long)(cx1 - cx0) * (cy1 - cy0) * 4;
    dtimes_say(t2);
  }
  }
  viewers_damage(x0, y0, x1, y1);
  video_sync();
}

/* the screen's pixels with their alpha: a Pi's firmware screen at 32
   bits (its display controller reads the alpha: mynos-lm9z.15), and any
   screen with video layers (a PC's then on an alpha plane: mynos-ea1p) */
static int alpha_screen(void)
{
#ifdef __aarch64__
  if (fb == pifb_map) return 1;
#endif
  return vl_ready() && !vl_into_screen();   /* (a GPU's layers drawn into the screen: no alpha, gpuc.c) */
}

/* ---- the screen's copies and video layers by the GPU (gpud: gpuc.c,
   mynos-rawl.1) ---- */

/* a rectangle of back into the screen: the GPU's job, or the processor's */
static void copy_part(int x0, int y0, int x1, int y1)
{
  int y;
  if (x0 >= x1 || y0 >= y1) return;
  if (gscreen_copies() && gscreen_copy(x0, y0, x1, y1) == 0) return;
  for (y = y0; y < y1; y++) memcpy(fb + y * FBW + x0, back + y * W + x0, (size_t)(x1 - x0) * 4);
}

/* the same less the layers' rectangles r[0..n) (the GPU draws them) */
static void copy_minus(int x0, int y0, int x1, int y1, int (*r)[4], int n)
{
  int a, b, c, d;
  if (x0 >= x1 || y0 >= y1) return;
  if (!n) { copy_part(x0, y0, x1, y1); return; }
  a = x0 > r[0][0] ? x0 : r[0][0]; b = y0 > r[0][1] ? y0 : r[0][1];
  c = x1 < r[0][2] ? x1 : r[0][2]; d = y1 < r[0][3] ? y1 : r[0][3];
  if (a >= c || b >= d) { copy_minus(x0, y0, x1, y1, r + 1, n - 1); return; }
  copy_minus(x0, y0, x1, b, r + 1, n - 1);              /* (above) */
  copy_minus(x0, d, x1, y1, r + 1, n - 1);              /* (below) */
  copy_minus(x0, b, a, d, r + 1, n - 1);                /* (left) */
  copy_minus(c, b, x1, d, r + 1, n - 1);                /* (right) */
}

static void screen_copy(int x0, int y0, int x1, int y1)
{
  int r[VL_LAYERS][4], n = vl_rects(r, VL_LAYERS);
  copy_minus(x0, y0, x1, y1, r, n);
  if (n) vl_present(x0, y0, x1, y1);
  gscreen_flush();
}

/* the GPU given up mid-session (gpuc.c): its layers dropped (mediad's
   pictures then in software, its ring), at the next frame, which is
   composed whole */
static void gpu_lost(void) { gpu_lost_now = 1; }

static void gpu_lost_drop(void)
{
  int i;
  if (!vl_into_screen()) return;
  for (i = 0; i < VL_LAYERS; i++) if (vls[i].used) video_drop(i, "the GPU given up");
  vl_release();
}

static void set_dark(int on)
{
  if (!active || on == screen_dark) return;
  screen_dark = on;
  if (mem_screen) return;
  gscreen_dark(on);                      /* (the GPU's layers not drawn into a dark screen) */
  if (on) { igfx_cursor_hide(); radeon_cursor_hide(); }
  igfx_flip_hold(on);                    /* (dark: the firmware's buffer; lit: flipping again, all of it) */
  igfx_backlight_dark(on);               /* (a laptop's panel dark too) */
  if (on && vl_ready()) {               /* (black, opaque: no layer shows through) */
    size_t i;
    for (i = 0; i < (size_t)FBW * H; i++) fb[i] = 0xFF000000u;
  } else if (on) {
    memset(fb, 0, (size_t)FBW * H * (pifb16 && fb == pifb_map ? 2 : 4));
    if (vgpu) vgpu_flush(0, 0, W, H);
  }
  if (pifb) pifb_blank(on);
  if (!on) compose(0, 0, W, H);
}

/* a key, the pointer or the wheel: somebody is there */
static void input_seen(void)
{
  last_input = now_s();
  if (screen_dark) set_dark(0);
}

static void compose_window(struct window * w)
{
  if (w->drawn && !w->shown) return;   /* (on another workspace) */
  compose(w->x - 1, w->y - TT(w) - 1, w->x + SW(w) + 5, w->y + SH(w) + 5);
}

/* a rectangle of a window's content (its own coordinates), composed
   where it is on the screen */
static void compose_content(struct window * w, int x, int y, int cw, int chh)
{
  int q = ZQ(w), ox = w->x, oy = w->y, e;
  if (w->drawn && !w->shown) return;   /* (on another workspace) */
  if (fullscreen >= 0 && w == &win[fullscreen]) full_geometry(w, &q, &ox, &oy);
  e = ZE(q);
  compose(ox + ZM(x, q) - e, oy + ZM(y, q) - e, ox + ZM(x + cw, q) + 2 * e, oy + ZM(y + chh, q) + 2 * e);
}

/* ---- how things are shown (display/1's how, how_all, backend;
   mynos-e704): by the display controller or composed by displayd, and
   why, in displayd's words; the backend adds its own (its name) ---- */

/* why a window is composed by displayd when nothing of its own says */
static const char * how_session_why(char * b, size_t n)
{
  if (!vl_has_windows() && !vl_has_lift()) {
    snprintf(b, n, "this display has no elements nor planes for windows (%s)",
             vl_name() ? vl_name() : "a framebuffer only");
    return b;
  }
  if (vl_has_windows() && !wplanes_session)
    return mynos_switch("nowinplanes", NULL, 0) ? "the switch nowinplanes (/etc/drivers)" : "no memory for the desktop's element";
  if (wins_why[0]) return wins_why;
  return NULL;
}

/* a window's entries (what, how, why): itself, then its layers shown */
static void how_window(wire_writer * o, struct window * w)
{
  struct dlayer * ls[MAXLAYERS];
  int nl = layers_of(w, ls), k;
  char what[48], how[240], why[200];
  const char * wy = NULL;
  wire_put_int(o, 1 + nl);
  why[0] = 0;
  if (ZQ(w) > 4) wy = "zoomed (displayd enlarges it)";
  else if (w->clifted) wy = NULL;
  else if (!w->lifted && !(emode() && w->celem))
    wy = w->why ? w->why : emode() && contents_why[0] ? contents_why : how_session_why(why, sizeof why);
  wire_put_cstring(o, "window");
  if (w->clifted)
    wire_put_cstring(o, "its buffer on a plane of the display controller's, read where the program draws; "
                        "its frame composed by displayd on the screen's");
  else if (w->lifted)
    wire_put_cstring(o, "on a plane of the display controller's: the whole window, composed by displayd into its buffer");
  else if (emode() && w->celem)
    wire_put_cstring(o, "the display controller's elements: its frame, and its buffer read where the program draws");
  else if (emode())
    wire_put_cstring(o, w->nbuf ? "the display controller's element: its frame, its content composed into it by displayd"
                                : "the display controller's element: its frame, its content (drawn into displayd's copy) composed into it");
  else
    wire_put_cstring(o, "composed by displayd on the screen");
  if (!wy && vl_has_lift() && !w->lifted && !w->clifted && !emode())
    wy = "Intel's planes are few: the focused window's content first, then windows clear of it";
  wire_put_cstring(o, wy ? wy : "");
  for (k = 0; k < nl; k++) {
    struct dlayer * l = ls[k];
    int scaled = LVW(l) != l->w || LVH(l) != l->h, kern = l->has_kern[0] || l->has_kern[1];
    int split = kern && l->elem && vl_kernels_normalise() && scaled;
    const char * by = l->elem ? "the display controller" : w->clifted ? "a pipe scaler" : "displayd";
    snprintf(what, sizeof what, "layer %d", l->id);
    snprintf(how, sizeof how, "%s%s%s%s%s%s",
             l->elem ? "an element of the display controller's" : w->clifted ? "a plane of the display controller's" : "composed by displayd",
             scaled ? "; scaled by " : "", scaled ? by : "",
             !scaled ? "" : kern ? (split ? (l->ovl ? ", a kernel: its shape by the controller, what its weights add up to an overlay element"
                                                    : ", a kernel adding up to one, by the controller")
                                         : ", a kernel") : l->smooth ? ", smooth" : ", the nearest pixel",
             split && l->gain > 256 ? "; its view brightened in software (the beam above one)" : "",
             l->alpha ? "; its pixels' alpha" : "");
    wire_put_cstring(o, what);
    wire_put_cstring(o, how);
    wire_put_cstring(o, l->elem || w->clifted ? "" : l->why ? l->why : wy ? wy : "");
  }
}

/* a short code of how a window is shown, its layers' too: said in the
   log when it changes (a fallback seen at once, not only on asking) */
static int how_code(struct window * w)
{
  struct dlayer * ls[MAXLAYERS];
  int nl = layers_of(w, ls), k, c = w->clifted ? 4 : w->lifted ? 3 : emode() ? (w->celem ? 2 : 1) : 0;
  for (k = 0; k < nl && k < 8; k++) c |= (ls[k]->elem || w->clifted ? 1 : 0) << (4 + k);
  return c + 1;
}

static void how_log(void)
{
  int i;
  for (i = 0; i < nwin; i++) {
    struct window * w = &win[i];
    int c;
    if (!w->used || !w->shown) continue;
    c = how_code(w);
    if (c == w->how_was) continue;
    if (w->how_was) {
      char b[200];
      const char * y = w->why ? w->why : how_session_why(b, sizeof b);
      mynos_log("displayd: window %d (%s): %s%s%s\n", w->id, w->title,
                w->clifted ? "its content on planes" : w->lifted ? "on a plane" :
                emode() ? (w->celem ? "its content an element" : "its content composed into its element") : "composed by displayd",
                (c & 15) <= 2 && y ? "; why: " : "", (c & 15) <= 2 && y ? y : "");
    }
    w->how_was = c;
  }
}

/* ---- replies ---- */

static void send_reply(int ch, wire_writer * w)
{
  if (w->error) {
    wire_writer_free(w);
    wire_writer_init(w);
    wire_reply_error(w, "displayd: out of memory");
  }
  mynos_send(ch, w->buf, w->len, 0);
  mynos_freeChannel(ch);
  wire_writer_free(w);
}

static void reply_error(int ch, const char * m)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, m);
  send_reply(ch, &w);
}

static void reply_unit(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  send_reply(ch, &w);
}

static void reply_int(int ch, int v)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, v);
  send_reply(ch, &w);
}

#define reply_event(ch, e) reply_event_for(ch, -1, e)
static void reply_event_for(int ch, int id, const struct event * e)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  if (id >= 0) wire_put_int(&w, id);           /* (next_events: whose event) */
  wire_put_int(&w, e->kind);
  switch (e->kind) {
  case EV_KEY: case EV_KEY_UP: wire_put_cstring(&w, e->text); break;
  case EV_MOUSE: case EV_MOTION:
    wire_put_int(&w, e->x);
    wire_put_int(&w, e->y);
    wire_put_int(&w, e->buttons);
    break;
  case EV_FOCUS: wire_put_bool(&w, e->x); break;
  case EV_RESIZE: case EV_MOVED:
    wire_put_int(&w, e->x);
    wire_put_int(&w, e->y);
    break;
  case EV_WHEEL: case EV_SCAN: wire_put_int(&w, e->x); break;
  case EV_ANIM_END:                    /* (a keyframes' end, to the programs that asked) */
    wire_put_int(&w, e->x);
    wire_put_int(&w, e->y);
    break;
  }
  send_reply(ch, &w);
}

/* a window's waiting next_event answered; a next_events' (several
   windows of one program waiting on one channel): the window's number
   first, the others let go */
static void answer(struct window * w, const struct event * e)
{
  int ch = w->waiting, i;
  if (ch < 0) return;
  if (w->grouped) {
    for (i = 0; i < nwin; i++)
      if (win[i].used && win[i].waiting == ch && win[i].grouped) { win[i].waiting = -1; win[i].grouped = 0; }
    reply_event_for(ch, w->id, e);
  } else {
    w->waiting = -1;
    reply_event(ch, e);
  }
}

/* an event for a window: to its waiting next_event, or queued */
static void post(struct window * w, const struct event * e)
{
  if (w->waiting >= 0) {
    answer(w, e);
    return;
  }
  if (e->kind == EV_MOUSE && w->qn > 0) {   /* moves: only the last one */
    struct event * last = &w->q[(w->qh + w->qn - 1) % MAXEV];
    if (last->kind == EV_MOUSE && last->buttons == e->buttons) { *last = *e; return; }
  }
  if (e->kind == EV_MOTION && w->qn > 0) {  /* distances: added, none lost */
    struct event * last = &w->q[(w->qh + w->qn - 1) % MAXEV];
    if (last->kind == EV_MOTION && last->buttons == e->buttons) { last->x += e->x; last->y += e->y; return; }
  }
  if (e->kind == EV_MOVED && w->qn > 0 && w->q[(w->qh + w->qn - 1) % MAXEV].kind == EV_MOVED) {
    w->q[(w->qh + w->qn - 1) % MAXEV] = *e;
    return;
  }
  if (w->qn == MAXEV) {                /* full: a key or a click lost */
    if (e->kind == EV_MOUSE || e->kind == EV_MOTION) return;
    w->qh = (w->qh + 1) % MAXEV;
    w->qn--;
  }
  w->q[(w->qh + w->qn) % MAXEV] = *e;
  w->qn++;
}

static void post_kind(struct window * w, int kind, int x)
{
  struct event e;
  memset(&e, 0, sizeof e);
  e.kind = kind;
  e.x = x;
  post(w, &e);
}

/* ---- viewers: the screen read, and driven, by a program (vncd, a
   screenshot): what changed since its last changes, the pixels of a
   rectangle, keys and the pointer as the keyboard and the mouse give
   them (mynos-c9g3.2) ---- */

#define MAXVIEW 4
#define MAXRECT 16

struct viewer {
  int used, id, owner, input;
  int own_pointer;                     /* its frames without the pointer: it draws its own */
  int n, all;                          /* rectangles changed since the last changes; all: the screen */
  int r[MAXRECT][4];                   /* x0, y0, x1, y1 */
  int waiting;                         /* a changes' channel, or -1 */
  long deadline;                       /* its timeout, in ms (0: none) */
};

static struct viewer views[MAXVIEW];
static int next_view = 1;

static int viewers_open(void)
{
  int i, v = 0;
  for (i = 0; i < MAXVIEW; i++)
    if (views[i].used) v = views[i].input ? 2 : (v ? v : 1);
  return v;
}

/* what changed: (active, width, height, its rectangles) */
static void reply_changes(struct viewer * v)
{
  wire_writer o;
  int k;
  wire_writer_init(&o);
  wire_reply_ok(&o);
  wire_put_bool(&o, active);
  wire_put_int(&o, active ? W : 0);
  wire_put_int(&o, active ? H : 0);
  if (!active) wire_put_int(&o, 0);
  else if (v->all) {
    wire_put_int(&o, 1);
    wire_put_int(&o, 0); wire_put_int(&o, 0); wire_put_int(&o, W); wire_put_int(&o, H);
  } else {
    wire_put_int(&o, v->n);
    for (k = 0; k < v->n; k++) {
      wire_put_int(&o, v->r[k][0]);
      wire_put_int(&o, v->r[k][1]);
      wire_put_int(&o, v->r[k][2] - v->r[k][0]);
      wire_put_int(&o, v->r[k][3] - v->r[k][1]);
    }
  }
  send_reply(v->waiting, &o);
  v->waiting = -1;
  v->n = 0;
  v->all = 0;
}

/* a rectangle of the screen composed again (under the lock): to every
   viewer's list, merged into one that holds it or overlaps it; a full
   list: the whole screen */
static void viewers_damage(int x0, int y0, int x1, int y1)
{
  int i, k;
  /* (within the screen: a window reaching past its edge (Ariadne's on
     the Pi 400's 1024x600, 2026-12-21) gave rectangles a viewer's frame
     request refused, "not within the screen": vncd's updates ended) */
  if (x0 < 0) x0 = 0;
  if (y0 < 0) y0 = 0;
  if (x1 > W) x1 = W;
  if (y1 > H) y1 = H;
  if (mem_screen) my_seat_damage(x0, y0, x1, y1);
  if (x0 >= x1 || y0 >= y1) return;
  for (i = 0; i < MAXVIEW; i++) {
    struct viewer * v = &views[i];
    if (!v->used) continue;
    if (!v->all) {
      for (k = 0; k < v->n; k++) {
        int * r = v->r[k];
        if (x0 <= r[2] && x1 >= r[0] && y0 <= r[3] && y1 >= r[1]) {   /* touching: one */
          if (x0 < r[0]) r[0] = x0;
          if (y0 < r[1]) r[1] = y0;
          if (x1 > r[2]) r[2] = x1;
          if (y1 > r[3]) r[3] = y1;
          break;
        }
      }
      if (k == v->n) {
        if (v->n == MAXRECT) v->all = 1;
        else {
          v->r[k][0] = x0; v->r[k][1] = y0; v->r[k][2] = x1; v->r[k][3] = y1;
          v->n++;
        }
      }
    }
    if (v->waiting >= 0) reply_changes(v);
  }
}

/* the session started or ended: every viewer sees it at once */
static void viewers_all(void)
{
  int i;
  for (i = 0; i < MAXVIEW; i++)
    if (views[i].used) {
      views[i].all = 1;
      if (views[i].waiting >= 0) reply_changes(&views[i]);
    }
}

static void viewer_close(struct viewer * v)
{
  if (v->waiting >= 0) {
    v->all = 1;
    reply_changes(v);
  }
  v->used = 0;
  BAR_CHANGED();
}

static struct viewer * viewer_owned(int ch, int id, int caller)
{
  int i;
  for (i = 0; i < MAXVIEW; i++)
    if (views[i].used && views[i].id == id) {
      if (views[i].owner != caller) { reply_error(ch, "not your viewer"); return NULL; }
      return &views[i];
    }
  reply_error(ch, "no such viewer");
  return NULL;
}

static void end_session(void);
static int release_text(const unsigned char * s, int n, char * text);

/* a key as the console gives it (raw, CONSOLE_RELEASES and
   CONSOLE_SCANCODES): to the focused window (under the lock). 1: the
   session ended (Ctrl-Alt-End), 2: no window has the focus */
static void set_zoom(struct window * w, int k);
static void cycle_focus(int back);
static int desk_switch(int n);
static int desk_move(int slot, int n);
static void spawn_program(const char * path, const char * arg);
static void volume_key(int k);
/* ---- who is at the screen (mynos-t6ra.4, doc/decisions/users.md) ----
   The screen is one displayd's, the system's, which alone touches the hardware.
   The first user's windows are its own, on the workspaces of always. Another
   user's desktop is that user's displayd, which composes in memory (-m), and
   is here one window that has the whole screen, on a workspace apart (a seat).
   The gate is another workspace apart, with no window: the names and a
   password, drawn and read by us, where no program sees either.
     Ctrl-Alt-Home, or the menu's last item: the gate. A user chosen there,
     with its password (userd looks at it), has the screen, as it was left.
   While a seat or the gate is shown, the first user's viewers (vncd, a
   screenshot) see nothing and type nothing, and no program changes what the
   screen shows. */
#define NAMES 16
static struct seat {
  int user, pid;                       /* pid 0: started, not heard of yet */
  long since;
  char name[32];
} seats[SEATS];                        /* its workspace: MAXDESKS + its place */
static struct {
  int n, sel, len, busy, slow;         /* busy: a thread asks userd */
  struct { char name[32]; int number, password; } who[NAMES];
  char pw[80], say[96];
} gate;
static int the_port = -1;              /* "display"'s, for a seat to call */
static int home_desk = 0;              /* the first user's workspace, to come back to */

static void desk_show(int n);
static int ask_service(const char * service, wire_writer * w, int ms, mynos_msg_t ** m);
static int key_length(const unsigned char * s, int n);
static const char * set_size(int nw, int nh);
static void pointer_to(int x, int y, int buttons);
static void wheel(int dz);
static void settle(void);
static int deliver_key(const unsigned char * k, int len);

static int seat_of(int pid)
{
  int i;
  for (i = 0; i < SEATS; i++) if (seats[i].user && seats[i].pid == pid) return i;
  return -1;
}

/* a program of another user's: the displayd that the gate started for it, or
   that it found running, heard of now for the first time */
static int seat_comes(int pid, int user)
{
  int i;
  for (i = 0; i < SEATS; i++)
    if (seats[i].user == user && (seats[i].pid == pid || (!seats[i].pid && now_ms() - seats[i].since < 30000))) {
      seats[i].pid = pid;
      return 1;
    }
  return 0;
}

static void gate_say(const char * s) { snprintf(gate.say, sizeof gate.say, "%s", s); if (cur_desk == DESK_GATE) compose(0, 0, W, H); }

/* a request to userd: kind, and at most two strings. 0, r at the answer, or
   -1 and why (without the lock) */
static int ask_users(int kind, const char * a, const char * b, mynos_msg_t ** m, wire_reader * r, char * why, int size)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_put_cstring(&w, "users/1");
  wire_put_int(&w, kind);
  if (a) wire_put_cstring(&w, a);
  if (b) wire_put_cstring(&w, b);
  if (ask_service("users", &w, 15000, m) < 0) { snprintf(why, size, "userd does not answer"); return -1; }
  wire_reader_init(r, (*m)->start, (*m)->size);
  if (wire_get_int(r) == 0 && !r->error) return 0;
  wire_get_cstring(r, why, size);
  mynos_freeMsg(m);
  return -1;
}

/* the users, into gate.who: how many (without the lock but to write them) */
static int users_read(void)
{
  mynos_msg_t * m;
  wire_reader r;
  char why[96];
  int i, k, n, g;
  if (ask_users(0, NULL, NULL, &m, &r, why, sizeof why) < 0) return -1;
  n = (int)wire_get_int(&r);
  pthread_mutex_lock(&lock);
  for (i = 0, gate.n = 0; i < n && !r.error; i++) {
    char name[64], other[256];
    int number, password;
    wire_get_cstring(&r, name, sizeof name);
    number = (int)wire_get_int(&r);
    wire_get_cstring(&r, other, sizeof other);
    g = (int)wire_get_int(&r);
    for (k = 0; k < g && !r.error; k++) wire_get_cstring(&r, other, sizeof other);
    password = wire_get_bool(&r);
    if (r.error || gate.n == NAMES) continue;
    snprintf(gate.who[gate.n].name, sizeof gate.who[0].name, "%.31s", name);
    gate.who[gate.n].number = number;
    gate.who[gate.n++].password = password;
  }
  nusers = gate.n;
  if (gate.sel >= gate.n) gate.sel = 0;
  if (cur_desk == DESK_GATE) compose(0, 0, W, H);
  pthread_mutex_unlock(&lock);
  mynos_freeMsg(&m);
  return n;
}

/* the first user, whose screen it is, has one: without it nothing is locked */
static int has_password(void) { return !mem_screen && gate.n > 0 && gate.who[0].password; }

static void * gate_thread(void * arg) { (void)arg; users_read(); return NULL; }

static void gate_ask(void);
static void gate_open(void)
{
  pthread_t t;
  int i;
  if (mem_screen) { gate_ask(); return; }
  if (!active || mem_screen || cur_desk == DESK_GATE) return;
  lock_due = 0;
  /* (alone and without a password: there is nobody to let in, nor to keep out) */
  if (nusers < 2 && !(gate.n == 1 && gate.who[0].password)) return;
  if (screen_dark) set_dark(0);
  /* (who was here is the one offered) */
  gate.sel = 0;
  if (cur_desk >= MAXDESKS)
    for (i = 0; i < gate.n; i++) if (gate.who[i].number == seats[cur_desk - MAXDESKS].user) gate.sel = i;
  memset(gate.pw, 0, sizeof gate.pw);
  gate.len = 0;
  gate.say[0] = 0;
  desk_show(DESK_GATE);
  pthread_create(&t, NULL, gate_thread, NULL);
  pthread_detach(t);
}

/* that user's desktop shown: there already, or started (its displayd calls
   us back: seat_comes, then its window's first picture shows it) */
static void seat_show(const char * name, int number)
{
  char size[24], back_to[24], port[16];
  char * argv[] = { "login", "-f", (char *)name, "/sbin/displayd", "-m", size, "-p", port, "-s", back_to, NULL };
  static char * envp[] = { "PATH=/usr/local/bin:/bin:/sbin", "HOME=/home/user", "OCAMLLIB=/lib/ocaml", "MYNOS_SVCOUT=svcout", NULL };
  int i, k = -1;
  for (i = 0; i < SEATS; i++) if (seats[i].user == number) k = i;
  if (k >= 0 && seats[k].pid && desk_fs[MAXDESKS + k] >= 0) { desk_show(MAXDESKS + k); return; }
  for (i = 0; i < SEATS && k < 0; i++) if (!seats[i].user) k = i;
  if (k < 0) { gate_say("Too many people are here already"); return; }
  seats[k].user = number;
  seats[k].pid = 0;
  seats[k].since = now_ms();
  snprintf(seats[k].name, sizeof seats[k].name, "%.31s", name);
  snprintf(size, sizeof size, "%dx%d", W, H);
  snprintf(back_to, sizeof back_to, "%d", the_port);
  snprintf(port, sizeof port, "%d", 5900 + number - 1000);
  if (mynos_spawnPriv("/bin/login", argv, envp, 0) < 0) { seats[k].user = 0; gate_say("The desktop does not start"); return; }
  gate_say("Your desktop is starting...");
}

static void * enter_thread(void * arg)
{
  char name[32], pw[80], why[96] = "";
  int number, ok = 1, first;
  (void)arg;
  pthread_mutex_lock(&lock);
  strcpy(name, gate.who[gate.sel].name);
  number = gate.who[gate.sel].number;
  first = gate.sel == 0;               /* (the list's first is the console's) */
  strcpy(pw, gate.pw);
  if (!gate.who[gate.sel].password) {
    /* without a password: the first user, as at the start; nobody else */
    ok = first;
    if (!ok) snprintf(why, sizeof why, "%s has no password yet (user password %s)", name, name);
    pw[0] = 0;
  }
  pthread_mutex_unlock(&lock);
  if (ok && !(first && !pw[0] && !gate.who[0].password)) {
    mynos_msg_t * m;
    wire_reader r;
    ok = ask_users(4, name, pw, &m, &r, why, sizeof why) == 0;
    if (ok) mynos_freeMsg(&m);
    else snprintf(why, sizeof why, "Wrong password");
  }
  memset(pw, 0, sizeof pw);
  pthread_mutex_lock(&lock);
  memset(gate.pw, 0, sizeof gate.pw);
  gate.len = 0;
  gate.busy = 0;
  gate.say[0] = 0;
  if (cur_desk == DESK_GATE) {
    if (!ok) gate_say(why);
    else if (first) desk_show(home_desk);
    else seat_show(name, number);
  }
  settle();
  pthread_mutex_unlock(&lock);
  return NULL;
}

static void gate_enter(void)
{
  pthread_t t;
  if (gate.busy || !gate.n) return;
  gate.busy = 1;
  gate_say("...");
  pthread_create(&t, NULL, enter_thread, NULL);
  pthread_detach(t);
}

/* somebody is back: the screensaver told (a key), so that it is gone when the
   screen is given back; and the gate */
static void unlock_first(void)
{
  if (fullscreen >= 0 && win[fullscreen].used) {
    struct event e;
    memset(&e, 0, sizeof e);
    e.kind = EV_KEY;
    e.text[0] = ' ';
    post(&win[fullscreen], &e);
  }
  gate_open();
}

#define GATE_W 360
#define GATE_X ((W - GATE_W) / 2)
#define GATE_Y (H / 4)
#define GATE_ROW 24

static void draw_gate(void)
{
  int i, y = GATE_Y, rows = gate.n;
  char dots[40];
  fill(0, 0, W, H, 0x14283C);
  fill(GATE_X, y, GATE_X + GATE_W, y + 150 + rows * GATE_ROW, 0xF4F6F8);
  fill(GATE_X, y, GATE_X + GATE_W, y + 32, 0x2D6CA2);
  text(GATE_X + 14, y + 8, "MyNOS: who are you?", 40, 0xFFFFFF, 1);
  for (i = 0; i < rows; i++) {
    int ry = y + 44 + i * GATE_ROW;
    if (i == gate.sel) fill(GATE_X + 10, ry, GATE_X + GATE_W - 10, ry + GATE_ROW, 0xD8E6F2);
    text(GATE_X + 20, ry + 4, gate.who[i].name, 32, 0x202830, i == gate.sel);
  }
  y += 52 + rows * GATE_ROW;
  text(GATE_X + 20, y, "Password", 20, 0x5A6670, 0);
  fill(GATE_X + 20, y + 20, GATE_X + GATE_W - 20, y + 44, 0x9AA6B2);
  fill(GATE_X + 21, y + 21, GATE_X + GATE_W - 21, y + 43, 0xFFFFFF);
  for (i = 0; i < gate.len && i < 38; i++) dots[i] = '*';
  dots[i] = 0;
  text(GATE_X + 26, y + 24, dots, 38, 0x202830, 0);
  text(GATE_X + 20, y + 56, gate.say, 40, 0xB0452E, 0);
}

/* a key at the gate: a sequence as the console gives it */
static void gate_key(const unsigned char * k, int len)
{
  if (gate.busy || gate.n == 0) return;
  if (len == 1 && (k[0] == '\r' || k[0] == '\n')) { gate_enter(); return; }
  if (len == 3 && k[1] == '[' && (k[2] == 'A' || k[2] == 'B')) {
    gate.sel = (gate.sel + (k[2] == 'A' ? gate.n - 1 : 1)) % gate.n;
    gate.len = 0;
    memset(gate.pw, 0, sizeof gate.pw);
  } else if (len == 1 && (k[0] == 127 || k[0] == 8)) {
    while (gate.len > 0 && (gate.pw[--gate.len] & 0xC0) == 0x80) ;     /* (a whole character) */
    gate.pw[gate.len] = 0;
  } else if (k[0] >= ' ' && k[0] != 127 && gate.len + len < 73) {
    memcpy(gate.pw + gate.len, k, len);
    gate.len += len;
    gate.pw[gate.len] = 0;
  } else return;
  gate.say[0] = 0;
  compose(0, 0, W, H);
}

static void gate_click(int x, int y)
{
  int i = (y - GATE_Y - 44) / GATE_ROW;
  if (gate.busy || x < GATE_X || x >= GATE_X + GATE_W || y < GATE_Y + 44 || i >= gate.n) return;
  gate.sel = i;
  gate.len = 0;
  memset(gate.pw, 0, sizeof gate.pw);
  compose(0, 0, W, H);
}

/* a seat's window is there, its first picture in it: who waits at the gate
   for it has it */
static void seat_ready(int k)
{
  if (cur_desk == DESK_GATE && now_ms() - seats[k].since < 30000 && !gate.busy) desk_show(MAXDESKS + k);
}

/* a seat's window goes (its user's session ended): the gate, if it was shown */
static void seat_gone(int k)
{
  seats[k].user = seats[k].pid = 0;
  if (cur_desk == MAXDESKS + k) { gate.sel = 0; gate.len = 0; gate.say[0] = 0; desk_show(DESK_GATE); }
}

/* ---- the other side: this displayd (-m) shown in a seat ----
   A window of the main displayd's as large as its screen; its keys and its
   pointer ours. Its pixels, shared, are a copy of our picture (front), where only
   finished frames go, and only while the main displayd does not read them:
   given back itself, it was read half composed, the desktop drawn and not yet
   the windows, or a video not yet its hole (blocks flashing at each window
   moved, the video paused too: the owner's Pi 500, 2026-12-27, mynos-tk46) */
static struct {
  int port, on, id, dirty, x0, y0, x1, y1;
  int layers;                          /* the main displayd has video layers */
  unsigned int * front;
  int fw, fh;
  pthread_cond_t some;
} my_seat = { -1, 0, 0, 0, 0, 0, 0, 0, 0, NULL, 0, 0, PTHREAD_COND_INITIALIZER };

static void my_seat_damage(int x0, int y0, int x1, int y1)      /* (under the lock) */
{
  if (!my_seat.on) return;
  if (!my_seat.dirty) { my_seat.x0 = x0; my_seat.y0 = y0; my_seat.x1 = x1; my_seat.y1 = y1; }
  else {
    if (x0 < my_seat.x0) my_seat.x0 = x0;
    if (y0 < my_seat.y0) my_seat.y0 = y0;
    if (x1 > my_seat.x1) my_seat.x1 = x1;
    if (y1 > my_seat.y1) my_seat.y1 = y1;
  }
  my_seat.dirty = 1;
  pthread_cond_signal(&my_seat.some);
}

/* a display/1 request to the main displayd: ints, a title first if any; pixels:
   the message after it. The answer's value, or -1 and why (without the lock; a
   video's place with it: the main displayd never waits for us) */
static __thread char main_why[96];
static long main_ask(int kind, const char * title, const int * v, int n, void * pixels, unsigned int size, struct event * e)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  long value = -1;
  int i, ch = mynos_connectToPort(my_seat.port);
  if (ch < 0) return -1;
  wire_writer_init(&w);
  wire_put_cstring(&w, "display/1");
  wire_put_int(&w, kind);
  if (title) wire_put_cstring(&w, title);
  for (i = 0; i < n; i++) wire_put_int(&w, v[i]);
  if (!w.error && mynos_send(ch, w.buf, w.len, 0) >= 0 &&
      (!pixels || mynos_send(ch, pixels, size, MYNOS_IPC_SHARED) >= 0) && mynos_recv(ch, &m, 0, 0) >= 0) {
    wire_reader_init(&r, m->start, m->size);
    if (wire_get_int(&r) == 0) {
      value = kind == 1 || kind == 31 || e ? (long)wire_get_int(&r) : 0;
      if (e) {
        memset(e, 0, sizeof *e);
        e->kind = (int)value;
        if (value == EV_KEY || value == EV_KEY_UP) wire_get_cstring(&r, e->text, sizeof e->text);
        else if (value == EV_MOUSE) { e->x = (int)wire_get_int(&r); e->y = (int)wire_get_int(&r); e->buttons = (int)wire_get_int(&r); }
        else if (value == EV_WHEEL) e->x = (int)wire_get_int(&r);
      }
      if (r.error) value = -1;
    } else wire_get_cstring(&r, main_why, sizeof main_why);
    mynos_freeMsg(&m);
  }
  wire_writer_free(&w);
  mynos_freeChannel(ch);
  return value;
}

/* ---- a video of ours on the main displayd's layers (mynos-t6ra.9) ----
   The layer is one of our seat's window there, at our window's place on the
   screen; its token goes to who makes the pictures (mediad), who shows them there
   and not through us. Our picture has the holes, where no window or menu of ours
   covers the video. */
static long far_layer(int x, int y, int w, int h)
{
  int v[5];
  v[0] = my_seat.id; v[1] = x; v[2] = y; v[3] = w; v[4] = h;
  main_why[0] = 0;
  return main_ask(31, NULL, v, 5, NULL, 0, NULL);
}

static void far_drop(void) { if (my_seat.on) far_layer(0, 0, 0, 0); }

/* Switch user in this desktop's menu: the gate is the main displayd's */
static int in_a_seat(void) { return my_seat.on; }
static void gate_ask(void) { if (my_seat.on) main_ask(65, NULL, NULL, 0, NULL, 0, NULL); }

/* its rectangle on the screen */
static void far_place(struct vlayer * v, struct window * w, int * now)
{
  int q = ZQ(w), ox = w->x, oy = w->y;
  if (fullscreen >= 0 && w == &win[fullscreen]) full_geometry(w, &q, &ox, &oy);
  now[0] = 1; now[1] = ox + ZM(v->x, q); now[2] = oy + ZM(v->y, q); now[3] = ZM(v->w, q); now[4] = ZM(v->h, q);
}

/* the layer where the window is now (not shown: where it was, behind our
   picture without a hole): 1 if it is to be told, its place in now */
static int far_moved(int * now)
{
  int i;
  for (i = 0; i < VL_LAYERS; i++) {
    struct vlayer * v = &vls[i];
    struct window * w = v->used && v->far ? find(v->window) : NULL;
    if (!w || !w->shown || !my_seat.on) continue;
    memset(now, 0, sizeof v->set);
    far_place(v, w, now);
    if (memcmp(now, v->set, sizeof v->set)) return 1;
  }
  return 0;
}

/* after a compose: it goes with the picture that has its hole there
   (my_seat_damages), which that compose has marked */
static void far_sync(void)
{
  int now[8];
  if (far_moved(now) && !my_seat.dirty) my_seat_damage(now[1], now[2], now[1] + now[3], now[2] + now[4]);
}

static void * my_seat_damages(void * arg)
{
  (void)arg;
  pthread_mutex_lock(&lock);
  while (my_seat.on) {
    int v[5], now[8], moved, i, x0, y0, x1, y1;
    if (!my_seat.dirty) { pthread_cond_wait(&my_seat.some, &lock); continue; }
    x0 = my_seat.x0 > 0 ? my_seat.x0 : 0; y0 = my_seat.y0 > 0 ? my_seat.y0 : 0;
    x1 = my_seat.x1 < my_seat.fw ? my_seat.x1 : my_seat.fw; y1 = my_seat.y1 < my_seat.fh ? my_seat.y1 : my_seat.fh;
    if (W != my_seat.fw || H < y1) { x1 = x0; y1 = y0; }     /* (the size changing) */
    my_seat.dirty = 0;
    /* (a frame finished, under the lock; the last one is no longer read: its
       damage was answered) */
    for (i = y0; i < y1 && x0 < x1; i++)
      memcpy(my_seat.front + (size_t)i * my_seat.fw + x0, back + (size_t)i * W + x0, (size_t)(x1 - x0) * 4);
    if ((moved = far_moved(now)))
      for (i = 0; i < VL_LAYERS; i++) if (vls[i].used && vls[i].far) memcpy(vls[i].set, now, sizeof vls[i].set);
    if (x0 >= x1 || y0 >= y1) { x0 = y0 = 0; x1 = y1 = 1; }
    v[0] = my_seat.id; v[1] = x0; v[2] = y0; v[3] = x1 - x0; v[4] = y1 - y0;
    pthread_mutex_unlock(&lock);
    if (moved) far_layer(now[1], now[2], now[3], now[4]);    /* (kept there, for the damage that follows) */
    if (main_ask(3, NULL, v, 5, NULL, 0, NULL) < 0) usleep(20000);
    pthread_mutex_lock(&lock);
  }
  pthread_mutex_unlock(&lock);
  return NULL;
}

static void * my_seat_thread(void * arg)
{
  pthread_t t;
  int v[2], id;
  void * pixels;
  (void)arg;
  pthread_mutex_lock(&lock);
  v[0] = W; v[1] = H;
  if (my_seat.front && (my_seat.fw != W || my_seat.fh != H)) {
    munmap(my_seat.front, (size_t)my_seat.fw * my_seat.fh * 4);
    my_seat.front = NULL;
  }
  if (!my_seat.front) {
    void * f = mmap(NULL, (size_t)W * H * 4, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    my_seat.front = f == MAP_FAILED ? NULL : f;
    my_seat.fw = W; my_seat.fh = H;
  }
  pixels = my_seat.front;
  if (!pixels) {
    mynos_log("displayd: no memory for this desktop's picture at the screen\n");
    my_seat.port = -1;
    pthread_mutex_unlock(&lock);
    return NULL;
  }
  memcpy(pixels, back, (size_t)W * H * 4);
  pthread_mutex_unlock(&lock);
  id = (int)main_ask(1, "a desktop", v, 2, NULL, 0, NULL);
  if (id < 0 || main_ask(2, NULL, &id, 1, pixels, (unsigned)v[0] * v[1] * 4, NULL) < 0) {
    mynos_log("displayd: the main displayd does not take this desktop\n");
    pthread_mutex_lock(&lock); my_seat.port = -1; pthread_mutex_unlock(&lock);
    return NULL;
  }
  pthread_mutex_lock(&lock);
  my_seat.id = id;
  my_seat.on = 1;
  {                                    /* (asked with no window: it says which of the two is missing) */
    int none[5] = { -1, 0, 0, 16, 16 };
    main_why[0] = 0;
    my_seat.layers = main_ask(31, NULL, none, 5, NULL, 0, NULL) < 0 && !strncmp(main_why, "no such window", 14);
  }
  my_seat_damage(0, 0, W, H);
  pthread_mutex_unlock(&lock);
  pthread_create(&t, NULL, my_seat_damages, NULL);
  for (;;) {
    struct event e;
    int wait[2] = { id, 0 };
    if (main_ask(4, NULL, wait, 2, NULL, 0, &e) < 0) break;
    pthread_mutex_lock(&lock);
    if (active && e.kind == EV_KEY) {
      int n = strlen(e.text), i = 0;
      while (i < n && active) {
        int len = key_length((unsigned char *)e.text + i, n - i);
        if (deliver_key((unsigned char *)e.text + i, len) == 1) break;
        i += len;
      }
    } else if (active && e.kind == EV_MOUSE) pointer_to(e.x, e.y, e.buttons & 7);
    else if (active && e.kind == EV_WHEEL) wheel(e.x);
    settle();
    if (!active && was_active) { if (the_vncd > 0) mynos_kill(the_vncd); exit(0); }
    pthread_mutex_unlock(&lock);
  }
  pthread_mutex_lock(&lock);
  my_seat.on = 0;
  my_seat.port = -1;
  my_seat.layers = 0;
  {
    int i;
    for (i = 0; i < VL_LAYERS; i++) if (vls[i].used && vls[i].far) { struct window * w = find(vls[i].window); video_drop(i, "the seat ended"); if (w) compose_window(w); }
  }
  pthread_cond_signal(&my_seat.some);
  pthread_mutex_unlock(&lock);
  return NULL;
}

/* shown by the main displayd at that port, its screen w x h (under the lock) */
static const char * my_seat_begin(int port, int w, int h)
{
  pthread_t t;
  const char * why;
  if (!mem_screen) return "this displayd has a screen";
  if (my_seat.port >= 0) return "shown there already";
  if ((w != W || h != H) && active && (why = set_size(w, h))) return why;
  my_seat.port = port;
  pthread_create(&t, NULL, my_seat_thread, NULL);
  pthread_detach(t);
  return NULL;
}

/* a scan code (ESC [ > code k, CONSOLE_SCANCODES), or 0 */
static int scan_of(const unsigned char * k, int len)
{
  int j, c = 0;
  if (len < 5 || k[1] != '[' || k[2] != '>' || k[len - 1] != 'k') return 0;
  for (j = 3; j < len - 1; j++) c = c * 10 + (k[j] - '0');
  return c;
}

static int deliver_key(const unsigned char * k, int len)
{
  static int waking = 0;                 /* the scan code of the key that found the gate */
  struct event e;
  int scan;
  input_seen();
  /* who is at the screen: the gate's key, whoever is; at the gate, a password;
     another user's desktop has all the rest, as it comes */
  if (!mem_screen && len == 6 && !memcmp(k, "\033[1;7H", 6)) { gate_open(); return 0; }
  /* after the screensaver: it ends, and the gate; the key is nobody's. Its scan
     code comes first and its text after: both, and those it repeats if held,
     until another code (its release) */
  scan = scan_of(k, len);
  if (lock_due && cur_desk < MAXDESKS) {
    unlock_first();
    waking = scan;
    return 0;
  }
  if (waking) {
    if (cur_desk == DESK_GATE && (!scan || scan == waking)) return 0;
    waking = 0;
  }
  if (cur_desk == DESK_GATE) { gate_key(k, len); return 0; }
  if (cur_desk >= MAXDESKS) {
    int slot = desk_fs[cur_desk];
    if (slot < 0 || !win[slot].used || len >= (int)sizeof e.text) return 0;
    memset(&e, 0, sizeof e);
    e.kind = EV_KEY;
    memcpy(e.text, k, len);
    post(&win[slot], &e);
    return 0;
  }
  /* Ctrl-Alt-End (consoled's, a terminal's ESC [ 1 ; 7 F): the session
     ends, as the menu's last item (a screen without a mouse: a
     Raspberry Pi's, for now) */
  if (len == 6 && !memcmp(k, "\033[1;7F", 6)) {
    end_session();
    return 1;
  }
  /* Alt+Tab, Alt+Shift+Tab (consoled's and vncd's ESC [ 9 ; 3 u, ; 4 u,
     CSI u): another window's focus (mynos-jiee); their releases nothing */
  if (len == 6 && (!memcmp(k, "\033[9;3u", 6) || !memcmp(k, "\033[9;4u", 6))) {
    cycle_focus(k[4] == '4');
    return 0;
  }
  /* Ctrl-Alt-Esc (consoled's ESC [ 27 ; 7 u): the keys, and the pointer,
     taken from the window, until a click gives them back (mynos-ep9e) */
  if (len == 7 && !memcmp(k, "\033[27;7u", 7)) {
    set_focus(-1);
    return 0;
  }
  if (len == 8 && (!memcmp(k, "\033[9;3:3u", 8) || !memcmp(k, "\033[9;4:3u", 8))) return 0;
  /* Print Screen (consoled's CSI 57361 u): the screen as a PNG in
     /home/user, by the screenshot program (a viewer of display/1) */
  if (len == 8 && !memcmp(k, "\033[57361u", 8)) {
    char name[64];
    time_t now = time(NULL) + __atomic_load_n(&zone_ahead, __ATOMIC_RELAXED);
    struct tm t;
    gmtime_r(&now, &t);
    strftime(name, sizeof name, "/home/user/screenshot-%Y%m%d-%H%M%S.png", &t);
    spawn_program("/bin/screenshot.byte", name);
    mynos_log("displayd: Print Screen: %s\n", name);
    return 0;
  }
  /* a laptop's mute, volume down, volume up keys (consoled's CSI 57440,
     57438, 57439 u, kitty's): the volume's */
  if (len == 8 && (!memcmp(k, "\033[57440u", 8) || !memcmp(k, "\033[57438u", 8) || !memcmp(k, "\033[57439u", 8))) {
    volume_key(k[6] - '0');
    return 0;
  }
  /* Ctrl-Alt-Up, Down (ESC [ 1 ; 7 A, B): the backlight brighter, darker,
     where displayd drives it (Intel's Gen9, mynos-gx3x.10) */
  if (len == 6 && (!memcmp(k, "\033[1;7A", 6) || !memcmp(k, "\033[1;7B", 6)) &&
      igfx_backlight(k[5] == 'A' ? 1 : -1) >= 0)
    return 0;
  /* Ctrl-Alt-Left, Right (ESC [ 1 ; 7 D, C): the workspace before, after;
     with Shift (; 8) the focused window taken along (mynos-3ko8); their
     releases (: 3) nothing */
  if (len == 6 && (!memcmp(k, "\033[1;7D", 6) || !memcmp(k, "\033[1;7C", 6))) {
    desk_switch(cur_desk + (k[5] == 'C' ? 1 : -1));
    return 0;
  }
  if (len == 6 && (!memcmp(k, "\033[1;8D", 6) || !memcmp(k, "\033[1;8C", 6))) {
    if (focus >= 0) desk_move(focus, cur_desk + (k[5] == 'C' ? 1 : -1));
    else desk_switch(cur_desk + (k[5] == 'C' ? 1 : -1));
    return 0;
  }
  if (len == 8 && k[2] == '1' && k[3] == ';' && (k[4] == '7' || k[4] == '8') && !memcmp(k + 5, ":3", 2) &&
      (k[7] == 'C' || k[7] == 'D')) return 0;
  if (focus < 0) return 2;
  /* Ctrl-Alt-PgUp, PgDn (ESC [ 5 ; 7 ~, ESC [ 6 ; 7 ~): the focused
     window's zoom, one more, one less (mynos-1jx1) */
  if (len == 6 && (!memcmp(k, "\033[5;7~", 6) || !memcmp(k, "\033[6;7~", 6))) {
    set_zoom(&win[focus], k[2] == '5' ? ZOOM_MORE : ZOOM_LESS);
    return 0;
  }
  memset(&e, 0, sizeof e);
  /* a scan code (ESC [ > code k, CONSOLE_SCANCODES): to the focused
     window if it asked for raw keys, else nothing */
  if (len >= 5 && k[1] == '[' && k[2] == '>' && k[len - 1] == 'k') {
    int j;
    for (j = 3; j < len - 1; j++) e.x = e.x * 10 + (k[j] - '0');
    if (win[focus].raw_keys) {
      e.kind = EV_SCAN;
      post(&win[focus], &e);
    }
    return 0;
  }
  if (release_text(k, len, e.text)) e.kind = EV_KEY_UP;
  else {
    e.kind = EV_KEY;
    memcpy(e.text, k, len < (int)sizeof e.text ? len : (int)sizeof e.text - 1);
  }
  post(&win[focus], &e);
  return 0;
}

/* ---- the window stack ---- */

/* popups above their parents, in the order they are in; those of no
   window above all. And the windows kept above another (keep_above,
   mynos-dchy.83) just above it, with their popups, in the order they are
   in: raising a window raises those kept above it, and raising one of
   them leaves it above the others kept there */
static int stack_was[MAXWIN], stack_n;
static void stack_place(int slot)
{
  int j;
  order[stack_n++] = slot;
  for (j = 0; j < norder; j++)
    if (win[stack_was[j]].popup && win[stack_was[j]].parent == slot) order[stack_n++] = stack_was[j];
  for (j = 0; j < norder; j++)
    if (!win[stack_was[j]].popup && win[stack_was[j]].above == slot) stack_place(stack_was[j]);
}

static void popups_up(void)
{
  int i, j, any = 0;
  for (i = 0; i < norder; i++) any |= win[order[i]].popup || win[order[i]].above >= 0;
  if (!any) return;
  memcpy(stack_was, order, norder * sizeof stack_was[0]);
  stack_n = 0;
  for (i = 0; i < norder; i++)
    if (!win[stack_was[i]].popup && win[stack_was[i]].above < 0) stack_place(stack_was[i]);
  for (j = 0; j < norder; j++) if (win[stack_was[j]].popup && win[stack_was[j]].parent < 0) order[stack_n++] = stack_was[j];
}

static void raise_window(int slot)
{
  int i, j;
  for (i = 0; i < norder && order[i] != slot; i++) ;
  if (i == norder) return;
  for (j = i; j < norder - 1; j++) order[j] = order[j + 1];
  order[norder - 1] = slot;
  popups_up();
}

static void set_focus(int slot)
{
  int old = focus;
  if (slot == focus) return;
  if (slot >= 0 && win[slot].drawn && !win[slot].shown) return;   /* (on another workspace) */
  if (slot >= 0 && win[slot].popup) return;   /* (the keys stay where they are) */
  if (slot >= 0 && cur_desk >= MAXDESKS && win[slot].desk != cur_desk) return;   /* (another user's at the screen) */
  focus = slot;                        /* first: the old one is drawn without */
  let_go();
  if (old >= 0 && win[old].used) {
    post_kind(&win[old], EV_FOCUS, 0);
    compose_window(&win[old]);
  }
  if (slot >= 0) {
    raise_window(slot);
    win[slot].asks = 0;
    post_kind(&win[slot], EV_FOCUS, 1);
    compose_window(&win[slot]);
  }
  BAR_CHANGED();
}

/* Alt+Tab: the top window sent to the bottom, the one under it raised
   and focused (each Alt+Tab another, every window in turn); with Shift
   (back) the bottom one raised. Windows not shown yet are passed over;
   nothing while a window has the whole screen. */
static void cycle_focus(int back)
{
  int i, n, top, down;
  if (fullscreen >= 0 || norder == 0) return;
  if (back) {
    for (i = 0; i < norder; i++)
      if (win[order[i]].shown && !win[order[i]].popup) { set_focus(order[i]); return; }
    return;
  }
  for (i = norder - 1; i > 0 && win[order[i]].popup; i--) ;
  down = order[i];
  for (n = 0; n < norder; n++) {
    top = order[norder - 1];
    for (i = norder - 1; i > 0; i--) order[i] = order[i - 1];
    order[0] = top;
    if (win[order[norder - 1]].shown && !win[order[norder - 1]].popup && order[norder - 1] != down) break;
  }
  if (n == norder) { popups_up(); return; }   /* one window shown: itself */
  set_focus(order[norder - 1]);
  if (win[down].used && win[down].shown) compose_window(&win[down]);   /* now under the others */
}

/* workspace n the current one (mynos-3ko8): its windows shown, the
   others' not (their programs go on, answered as covered windows are),
   its window on the whole screen and its focus back. 0, or -1: no such */
static int desk_switch(int n)
{
  if (n < 0 || n >= ndesks || cur_desk >= MAXDESKS) return -1;    /* (nor from a seat or the gate: no program's to leave) */
  if (n != cur_desk) desk_show(n);
  return 0;
}

static void desk_show(int n)
{
  int i, f;
  if (n == cur_desk) return;
  if (cur_desk < MAXDESKS) home_desk = cur_desk;
  desk_fs[cur_desk] = fullscreen;
  desk_focus[cur_desk] = focus;
  cur_desk = n;
  fullscreen = desk_fs[n] >= 0 && win[desk_fs[n]].used && win[desk_fs[n]].desk == n ? desk_fs[n] : -1;
  for (i = 0; i < nwin; i++)
    if (win[i].used) {
      win[i].shown = win[i].drawn && win[i].desk == n;
      /* (its element's frame drawn whole again: hidden, its content's
         draws drew the frame too, unfocused, its signature unchanged;
         back, the Pi 400 showed it grey, focused) */
      if (win[i].shown) win[i].eb_sig = 0;
    }
  dragging = resizing = closing = -1;
  menu_open = volume_open = net_open = 0;
  if (bat_open == 1) bat_open = 0;
  f = desk_focus[n];
  if (fullscreen >= 0) f = fullscreen;
  if (f < 0 || !win[f].used || !win[f].shown)
    for (f = -1, i = norder - 1; i >= 0 && f < 0; i--) if (win[order[i]].used && win[order[i]].shown && !win[order[i]].popup) f = order[i];
  if (focus >= 0 && win[focus].used) post_kind(&win[focus], EV_FOCUS, 0);
  focus = -1;
  let_go();
  if (f >= 0) set_focus(f);
  compose(0, 0, W, H);
  BAR_CHANGED();
  viewers_all();
}

/* a window to workspace n, the current one following it (as GNOME's
   Shift+Ctrl+Alt+arrows); with the whole screen, it keeps it there
   unless that workspace has one. 0, or -1 */
static int desk_move(int slot, int n)
{
  struct window * w = &win[slot];
  if (n < 0 || n >= ndesks || !w->used) return -1;
  if (w->desk == n) return 0;
  if (fullscreen == slot) {
    if (desk_fs[n] >= 0 && win[desk_fs[n]].used && win[desk_fs[n]].desk == n) return -1;
    fullscreen = -1;
    desk_fs[n] = slot;
  } else
    for (int k = 0; k < MAXDESKS; k++) if (desk_fs[k] == slot) desk_fs[k] = -1;
  if (focus == slot) focus = -1;
  w->desk = n;
  w->shown = 0;
  if (focus < 0) let_go();
  desk_focus[n] = slot;
  return desk_switch(n);
}

/* the number of workspaces (1 to MAXDESKS): the windows on those gone to
   the last one left (their whole screen given up there if it has one) */
static int desk_count(int n)
{
  int i;
  if (n < 1 || n > MAXDESKS) return -1;
  if (cur_desk >= n) desk_switch(n - 1);
  for (i = 0; i < nwin; i++)
    if (win[i].used && win[i].desk >= n) {
      for (int k = n; k < MAXDESKS; k++) if (desk_fs[k] == i) { desk_fs[k] = -1; if (desk_fs[n - 1] < 0) desk_fs[n - 1] = i; }
      win[i].desk = n - 1;
      win[i].shown = win[i].drawn && win[i].desk == cur_desk;
    }
  for (i = n; i < MAXDESKS; i++) desk_fs[i] = desk_focus[i] = -1;
  ndesks = n;
  compose(0, 0, W, H);
  BAR_CHANGED();
  return 0;
}

/* (popups, and windows that follow their place: mynos-1vvg.2) the window
   told that the pointer is over it; the one a button was pressed in, told
   all of it until it is let go; the popup told of a press elsewhere, and
   of what follows until it is let go. Slots, or -1 */
static int over = -1, held = -1, outside = -1;

static void remove_window(int slot)
{
  struct window * w = &win[slot];
  int i, j, went = -1;
  if (!w->used) return;
  for (i = 0; i < nwin; i++) if (win[i].used && win[i].popup && win[i].parent == slot) remove_window(i);
  for (i = 0; i < nwin; i++) if (win[i].used && win[i].above == slot) win[i].above = -1;
  if (w->waiting >= 0) {
    struct event e;
    memset(&e, 0, sizeof e);
    e.kind = EV_CLOSE;
    answer(w, &e);
  }
  if (w->video >= 0) video_drop(w->video, "its window removed");
  w->used = 0;
  if (w->msg) mynos_freeMsg(&w->msg);
  w->msg = NULL;
  free(w->pimg);
  w->pimg = NULL;
  buffers_free(w);
  for (i = 0; i < nlay; i++) if (lay[i].used && lay[i].win == slot) layer_free(&lay[i]);
  w->pix = NULL;
  copy_free(w);
  eb_free(w);
  for (i = j = 0; i < norder; i++) if (order[i] != slot) order[j++] = order[i];
  norder = j;
  while (nwin > 0 && !win[nwin - 1].used) nwin--;
  for (i = 0; i < ALLDESKS; i++) {
    if (desk_fs[i] == slot) { desk_fs[i] = -1; if (i >= MAXDESKS) went = i - MAXDESKS; }
    if (desk_focus[i] == slot) desk_focus[i] = -1;
  }
  if (focus == slot) {
    focus = -1;
    let_go();
    for (i = norder - 1; i >= 0; i--)
      if (win[order[i]].used && !win[order[i]].popup && (win[order[i]].shown || !win[order[i]].drawn)) { set_focus(order[i]); break; }
  }
  if (dragging == slot) dragging = -1;
  if (closing == slot) closing = -1;
  if (resizing == slot) resizing = -1;
  if (over == slot) over = -1;
  if (held == slot) held = -1;
  if (outside == slot) outside = -1;
  if (fullscreen == slot) {            /* the desktop again, all of it */
    fullscreen = -1;
    compose(0, 0, W, H);
  }
  compose(w->x - 1, w->y - TT(w) - 1, w->x + SW(w) + 5, w->y + SH(w) + 5);
  BAR_CHANGED();
  if (went >= 0) seat_gone(went);
}

/* the topmost window under a point: its slot, or -1 */
static int window_at(int x, int y)
{
  int i;
  for (i = norder - 1; i >= 0; i--) {
    struct window * w = &win[order[i]];
    int b = !w->bare;                    /* (its border) */
    if (w->used && w->shown && x >= w->x - b && x < w->x + SW(w) + b &&
	y >= w->y - TT(w) - b && y < w->y + SH(w) + b)
      return order[i];
  }
  return -1;
}

/* ---- the session ---- */

/* arg: its argument, or NULL */
static void spawn_program(const char * path, const char * arg)
{
  /* (its home: another user's displayd has it from login, /home/NAME; the
     system's starts it through login below, which says it) */
  static char home[300];
  static char * envp[] = { "PATH=/usr/local/bin:/bin:/sbin", home, "OCAMLLIB=/lib/ocaml", NULL };
  const char * h = getenv("HOME");
  char * argv[] = { "ocamlrun", (char *)path, (char *)arg, NULL };
  /* the session's programs are its user's: ours, or if we are the system's
     displayd that of the one the console is for (doc/decisions/users.md) */
  char * user[] = { "login", "-f", "-", "/bin/ocamlrun", (char *)path, (char *)arg, NULL };
  int users = getuid() == 0 && mynos_registryLookUp("users") >= 0;
  snprintf(home, sizeof home, "HOME=%s", h && !strncmp(h, "/home/", 6) && strlen(h) < 256 ? h : "/home/user");
  if (mynos_spawnPriv(users ? "/bin/login" : "/bin/ocamlrun", users ? user : argv, envp, 0) < 0)
    mynos_log("displayd: cannot start %s\n", path);
}

/* the screen is one user's: ours, or if we are the system's displayd that of
   the one the console is for; and the system's. Another's program opens no
   window here, sees nothing, types nothing (doc/decisions/users.md) */
static int another_users(int caller)
{
  static int whose = -1;
  struct mynos_identity id;
  if (mynos_user(MYNOS_USER_OF, caller, &id) < 0) return 0;    /* (it has ended) */
  if (id.user == 0) return 0;
  if (whose < 0) whose = getuid() ? (int)getuid() : mynos_firstUser();
  if (whose >= 0 && (unsigned int)whose == id.user) return 0;
  return !seat_comes(caller, (int)id.user);      /* (but for who has the screen by the gate) */
}

static void * keys_thread(void * arg);

/* a size the video memory holds, past the text-mode memory kept: 0 if so */
/* ---- the screen's own mode and the one it is driven at (mynos-1fj6).
   The owner's 1024x600 panel on the Pi 400 (2026-12-21) was driven by
   the firmware in a TV mode, 720x576, and the session at 1200x768 shrunk
   into it: squashed. The screen's EDID (its first detailed timing: its
   own mode) asked of the firmware on a Pi 4 (displayd has the io
   privilege, programs have not); a Pi 5's displayd drives HDMI from the
   EDID itself (own_mode); a PC's firmware's mode is its panel's */
static struct {
  int asked, w, h, hz;                 /* 0 x 0: not known */
  int mm_w, mm_h;                      /* its picture's size (0: not known) */
  char name[14];
} edid;

static void edid_ask(void)
{
#ifdef __aarch64__
  unsigned int b[40];
  const unsigned char * e = (const unsigned char *)&b[7];
  int i, k;
  if (edid.asked) return;
  edid.asked = 1;
  if (!pifb || (mynos_piDevices() & (MYNOS_PI_PCIE | MYNOS_PI_RP1)) != MYNOS_PI_PCIE) return;
  memset(b, 0, sizeof b);
  b[0] = sizeof b;
  b[2] = 0x00030020;                   /* GET_EDID_BLOCK */
  b[3] = 136;
  b[4] = 4;
  b[5] = 0;                            /* block 0 */
  if (mynos_piFirmware(b, sizeof b) != 0 || !(b[4] & 0x80000000u) || b[6] != 0 ||
      b[7] != 0xFFFFFF00u || b[8] != 0x00FFFFFFu) {
    mynos_log("displayd: the screen's EDID: the firmware has none\n");
    return;
  }
  if (!edid_physical(e, &edid.mm_w, &edid.mm_h)) edid.mm_w = edid.mm_h = 0;
  for (k = 0; k < 4; k++) {
    const unsigned char * d = e + 54 + 18 * k;
    unsigned int clk = (unsigned)(d[0] | d[1] << 8) * 10000u;    /* Hz */
    if (clk && !edid.w) {              /* (the first: the screen's own mode) */
      int hb = d[3] | (d[4] & 15) << 8, vb = d[6] | (d[7] & 15) << 8;
      edid.w = d[2] | (d[4] >> 4) << 8;
      edid.h = d[5] | (d[7] >> 4) << 8;
      if (edid.w + hb > 0 && edid.h + vb > 0)
        edid.hz = (int)(((double)clk / ((double)(edid.w + hb) * (edid.h + vb))) + 0.5);
    } else if (!clk && d[3] == 0xFC) {                           /* its name */
      for (i = 0; i < 13 && d[5 + i] != '\n' && d[5 + i]; i++) edid.name[i] = (char)d[5 + i];
      while (i > 0 && edid.name[i - 1] == ' ') i--;
      edid.name[i] = 0;
    }
  }
  mynos_log("displayd: the screen's EDID: %s, its own mode %dx%d at %d Hz\n",
            edid.name[0] ? edid.name : "no name", edid.w, edid.h, edid.hz);
#endif
}

/* the mode the screen is driven at: 0, or -1 if not known */
static int output_mode(int * w, int * h)
{
#ifdef __aarch64__
  if (own_screen || pifb_late) {
    if (!own_mode.clock) return -1;
    *w = own_mode.w; *h = own_mode.h;
    return 0;
  }
  if (pifb && hvs5_output(w, h) == 0) return 0;
#endif
  if (pifb && pifb_fixed) { *w = W; *h = H; return 0; }
  return -1;
}

/* the screen's own mode: 0, or -1 if not known */
static int screen_own(int * w, int * h, int * hz)
{
#ifdef __aarch64__
  if (own_screen || pifb_late) {
    if (!own_mode.clock) return -1;
    *w = own_mode.w; *h = own_mode.h;
    *hz = (int)((double)own_mode.clock /
                ((double)(own_mode.w + own_mode.hfp + own_mode.hsync + own_mode.hbp) *
                 (own_mode.h + own_mode.vfp + own_mode.vsync + own_mode.vbp)) + 0.5);
    return 0;
  }
#endif
  edid_ask();
  if (!edid.w || !edid.h) return -1;
  *w = edid.w; *h = edid.h; *hz = edid.hz;
  return 0;
}

/* the screen's picture size in millimetres, from its EDID (mynos-qmih):
   0, or -1 if not known */
static int screen_physical(int * w, int * h)
{
#ifdef __aarch64__
  if (own_screen || pifb_late) return hdmi6_physical(w, h) ? 0 : -1;
#endif
  edid_ask();
  if (!edid.mm_w || !edid.mm_h) return -1;
  *w = edid.mm_w; *h = edid.mm_h;
  return 0;
}

static const char * size_refused(int w, int h)
{
  unsigned long rows;
  if (w < 800 || h < 600 || w > 4096 || h > 4096 || w % 8) return "from 800x600, a width multiple of 8";
  rows = vgpu || pifb || mem_screen ? 0 : (FB_SKIP + w * 4 - 1) / (w * 4);
  if ((rows + h) * (unsigned long)w * 4 > vram) return "more than the video memory holds";
  /* (a Pi 4's framebuffer larger than the output driven: the firmware
     does not shrink it, it shows its top left (2026-12-23); as gui's
     start gives way to the screen's own, mynos-1fj6. Where the size is
     the screen's whatever is asked (a fixed framebuffer, a Pi 5's), no
     need) */
#ifdef __aarch64__
  if (pifb && !pifb_fixed && !pifb_late && !own_screen) {
    int ow, oh;
    if (hvs5_output(&ow, &oh) == 0 && (w > ow || h > oh)) return "larger than the output driven";
  }
#endif
  return NULL;
}

static unsigned long back_bus, back_dma_bytes;   /* (back's physical address, when DMA memory: a Radeon's copies) */

/* the screen at w x h: back, the backend's mode, the controller's lists
   and planes (a session's start; set_size's, its windows kept,
   mynos-scmz.1): 0, or -1 (said in the log) */
static int screen_make(int w, int h)
{
  unsigned int * b;
  if (pifb_late) {                      /* a Pi 5's screen, if there is one now */
    int fw, fh;
    /* (the display asked again if it did not answer at boot: its mode
       before the session's size is taken) */
    if (own_up(1) < 0) {
      mynos_log("displayd: still no screen from the Pi's firmware, none of displayd's own\n");
      return -1;
    }
    w = fw = own_mode.w; h = fh = own_mode.h;
    vram = (unsigned long)fw * fh * 4;
  } else if (pifb_fixed) {                     /* the firmware's mode, whatever was asked */
    int fw, fh;
    unsigned long o[3];
    w = W; h = H;
    if (pifb_size(&fw, &fh) == 0) {
      w = fw; h = fh;
      /* or the panel's own, a Radeon's controller made to show it
         (radeon.c: the firmware's picture was scaled up to it) */
      if (radeon_session() && mynos_piScreen(0, fw, fh, o) == 0 && radeon_up(o[0], o[2], fw, fh, &w, &h, o) < 0) {
        w = fw; h = fh;
      }
      vram = (unsigned long)w * h * 4;
    }
  }
  {
    /* (with the GPU copying the screen or drawing its video layers,
       /etc/drivers/gpuscreen or gpuvideo: back in one physical piece,
       gpud's GART maps it; kept for the next sessions, as the process's
       DMA memory is never freed; else ordinary memory, back's own, grown
       or shrunk in place) */
    static unsigned int * dback;
    static unsigned long dback_bus;
    static size_t dback_bytes;
    size_t need = (size_t)w * h * 4;
    int dmaback = mynos_switch("dmaback", NULL, 0) != NULL;   /* (a test: back in DMA memory on any machine) */
    if (((pifb && gscreen_wanted()) || dmaback) && (dback_bytes >= need ||
        ((dback = mynos_dmaAlloc((int)((need + 4095) / 4096), &dback_bus)) && (dback_bytes = need)))) {
      if (back && back != dback) free(back);
      back = dback; back_bus = dback_bus; back_dma_bytes = dback_bytes;
      W = w; H = h;
    } else if (mem_screen) {
      /* (the main displayd maps it, shown in a seat: pages of its own) */
      static size_t mback;
      if (!mback || mback != need) {
        b = mmap(NULL, need, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (b == MAP_FAILED) return -1;
        if (mback) munmap(back, mback); else free(back);
        back = b; mback = need;
      }
      W = w; H = h;
    } else if (w != W || h != H || !back || back == dback) {
      b = realloc(back == dback ? NULL : back, need);
      if (!b) { if (radeon_native()) pifb_off(); return -1; }
      back = b; back_bus = 0;
      W = w; H = h;
    }
  }
  if (mem_screen) {
    /* (its pages never touched: nothing is copied there) */
    unsigned int * m = realloc(fb, (size_t)W * H * 4);
    if (!m) { mynos_log("displayd: no memory for %dx%d\n", W, H); return -1; }
    fb = m;
    FBW = W;
  } else if (vgpu) {
    if (vgpu_mode() < 0) {
      mynos_log("displayd: the virtio GPU refused %dx%d\n", W, H);
      return -1;
    }
    fb = gpu_fb;
    FBW = W;
  } else if (own_screen) {
    /* displayd's own screen (own_up: shown, HDMI started): the console
       no more drawn there (op 0); the HVS's list again (a session's end
       gave it back) */
    unsigned long out[3];
    if (mynos_piScreen(0, W, H, out) != 0 || own_up(0) < 0) {
      mynos_log("displayd: no screen of displayd's own\n");
      return -1;
    }
    pifb16 = 0;
    /* (as the firmware's at 32 bits: its pixels' alpha opaque, the
       holes 0, at the copy to the screen) */
    pifb_map = own_map;
    fb = own_map;
    FBW = W;
  } else if (pifb) {
    if (pifb_mode() < 0) {
      mynos_log("displayd: the firmware's framebuffer refused %dx%d\n", W, H);
      return -1;
    }
    fb = pifb_map;
    FBW = pifb_stride;
    if (FBW != W) mynos_log("displayd: the firmware's framebuffer: rows of %d pixels for %d\n", FBW, W);
    /* (the GPU's copies and video layers, gpud: mynos-rawl.1) */
    if (back_bus && gscreen_wanted() && gscreen_up(back_bus, back_dma_bytes, W, H, pifb_phys, pifb_bytes, FBW) == 0) {
      gscreen_on_lost(gpu_lost);
      gscreen_back_cpu(back);
      gvl_init();
    }
    /* a Pi 5's display controller: video layers (32 bits a pixel only) */
    if (!pifb16 && pi5_screenless()) hvs6_init(pifb_phys, W, H);
    else if (!pifb16) hvs5_init(pifb_phys, W, H);      /* (a Pi 4's: hvs5 says if it is one) */
  } else {
    mode_graphics();
    fb = vram_base + fb_rows_skipped * W;
    FBW = W;
  }
  if (px > W - 1) px = W - 1;            /* the pointer stays where it was, */
  if (py > H - 1) py = H - 1;            /* on the screen */
  /* windows as the controller's elements where it has them (mynos-6acg;
     /etc/drivers/nowinplanes: composed by displayd, as before) */
  {
    if (!pifb16 && !mem_screen) igfx_session();          /* (Intel's planes again: let go at the last session's end) */
    if (!mem_screen && mynos_switch("testlayers", NULL, 0) != NULL) vl_test();
    wplanes = vl_has_windows() && !mynos_switch("nowinplanes", NULL, 0);
    wplanes_session = wplanes; wplanes_back = 5000; wplanes_again = 0;
    lift_no_parts = 0;
    if (vl_has_shown()) arenas_reserve();   /* (mynos-glat: the controller reads displayd's buffers) */
    if (!pifb16 && !mem_screen) igfx_flip_init(fb, FBW, H);   /* (a PC's Intel screen in two buffers: /etc/drivers/igfxflip) */
    nplanes = 0;
    nwins_told = -1;
    if (wplanes && desk_ready() < 0) {
      mynos_log("displayd: no DMA memory for the desktop's element: composed by displayd\n");
      wplanes = 0; wplanes_session = 0;
    }
  }
  return 0;
}

static void start_session(int w, int h)
{
  pthread_t t;
  int waits = 0;
  if (active) return;
  /* the previous session's keys' thread, still giving the console back
     (within 0.1 s: active is 0, it sees it at its next read): waited
     for, so that one thread reads the console, and its keys_running and
     ended stay the old session's (next's review). Not for ever: this is
     the thread every request waits for (mynos-tp8e) */
  while (keys_running) {
    if (++waits > 300) {
      mynos_log("displayd: the last session's keys not given back by the console: no new session\n");
      return;
    }
    pthread_mutex_unlock(&lock);
    usleep(10000);
    pthread_mutex_lock(&lock);
  }
  if (active) return;
  if (screen_make(w, h) < 0) return;
  active = 1;
  screen_dark = 0;
  last_input = now_s();
  menu_open = 0;
  compose(0, 0, W, H);
  viewers_all();
  if (mem_screen) {                      /* (its keys are the viewer's: vncd) */
    spawn_program("/bin/welcome.byte", NULL);
    return;
  }
  keys_running = 1;
  pthread_create(&t, NULL, keys_thread, NULL);
}

/* wait_idle's answer: 1 nobody there for so long; 0 the session ended,
   or another program waits instead */
static void idle_answer(int idle)
{
  wire_writer o;
  if (idle_waiter < 0) return;
  wire_writer_init(&o);
  wire_reply_ok(&o);
  wire_put_bool(&o, idle);
  send_reply(idle_waiter, &o);
  idle_waiter = -1;
}

/* the screen given back (a session's end; set_size's, before it is made
   again): the controller's lists and planes, the backend's mode */
static void screen_unmake(const char * why)
{
  int i;
  igfx_cursor_hide();
  radeon_cursor_hide();
  for (i = 0; i < VL_LAYERS; i++) if (vls[i].used) video_drop(i, why);
  wplanes = 0; nplanes = 0; nwins_told = -1; wplanes_session = 0;
  dma_put(dbuf_blk); dbuf = NULL; dbuf_blk = -1;
  vl_release();
  gscreen_down();                        /* (gpud's imports let go, before the screen is given back) */
  if (mem_screen) ;
  else if (vgpu) vgpu_off();
  else if (own_screen) { own_up(0); pifb_off(); }   /* (its list again, the console drawn there) */
  else if (pifb) pifb_off();
  else mode_text();
}

static void end_session(void)
{
  int i;
  if (!active) return;
  for (i = 0; i < nwin; i++) if (win[i].used) remove_window(i);
  fullscreen = -1;
  cur_desk = 0; ndesks = 4;            /* (the next session's: gui sets Settings' number) */
  for (i = 0; i < ALLDESKS; i++) desk_fs[i] = desk_focus[i] = -1;
  home_desk = 0;
  if (screen_dark) set_dark(0);
  idle_answer(0);
  active = 0;
  viewers_all();
  screen_unmake("the session's end");
  for (i = 0; i < nwaiters; i++) tell_ended(waiters[i]);
  nwaiters = 0;
}

/* ---- resizing ---- */

/* the largest window a program may ask for: the screen less its frame, but
   never less than 1280 x 960: programs are written for 1024 x 768 and more,
   and on a netbook's smaller screen (the N510's: GRUB's VBE mode, 800 x 600
   or less) a window bigger than the screen is shown cropped, at the top
   left, moved by its title, not refused ("bad size": every program but the
   Clock died there, 12-10) */
#define WIN_MAX_W (W - 2 > 1280 ? W - 2 : 1280)
#define WIN_MAX_H (H - TOP - TITLE - 2 > 960 ? H - TOP - TITLE - 2 : 960)

/* the largest content a window can have where it stands */
static int max_w(struct window * w) { return W - 1 - w->x; }
static int max_h(struct window * w) { return H - 1 - w->y; }

static void post_resize(struct window * w, int nw, int nh)
{
  struct event e;
  memset(&e, 0, sizeof e);
  e.kind = EV_RESIZE;
  e.x = nw;
  e.y = nh;
  post(w, &e);
}

/* a double click on the title: as big as the screen, or back. The window
   moves at once; its program answers the resize event with new pixels */
static void toggle_maximize(struct window * w)
{
  int ox = w->x, oy = w->y;
  if (!w->maximized) {
    w->rx = w->x; w->ry = w->y; w->rw = w->w; w->rh = w->h;
    w->x = 1;
    w->y = TOP + TT(w) + 1;
    w->maximized = 1;
    post_resize(w, ZD(W - 2, ZQ(w)), ZD(H - TOP - TT(w) - 2, ZQ(w)));
  } else {
    w->x = w->rx;
    w->y = w->ry;
    w->maximized = 0;
    post_resize(w, w->rw, w->rh);
  }
  compose(ox - 1, oy - TT(w) - 1, ox + SW(w) + 5, oy + SH(w) + 5);
  compose_window(w);
}

/* the screen's size changed while the session runs (display/1's
   set_size, mynos-scmz.1: the Settings window's): the screen given back
   and made again at w x h, the windows kept: moved inside it, the
   maximized and the fullscreen one resized to it (their programs told,
   as by their maximize); viewers told (a new size). Not where the
   firmware or the output's mode fixes the size (a PC's firmware's
   screen, a Pi 5's): said. A video's layer is let go (its picture then
   drawn by its window). NULL, or why not (the size before kept) */
static const char * set_size(int nw, int nh)
{
  const char * why;
  int ow = W, oh = H, i;
  if (!active) return "no graphical session";
  if (nw == W && nh == H) return NULL;
  if (pifb_fixed || pifb_late || own_screen) return "this screen's size is its firmware's or its output's own: not changed here";
  if ((why = size_refused(nw, nh))) return why;
  if (screen_dark) set_dark(0);
  mynos_log("displayd: the screen's size %dx%d -> %dx%d\n", ow, oh, nw, nh);
  screen_unmake("the screen's size changed");
  if (screen_make(nw, nh) < 0) {
    why = "the display refused it: the size before kept";
    if (screen_make(ow, oh) < 0) {
      mynos_log("displayd: the screen not made again at %dx%d either: the session ended\n", ow, oh);
      end_session();
      return "the display refused it, and the size before too: the session ended";
    }
  } else why = NULL;
  for (i = 0; i < nwin; i++) {
    struct window * w = &win[i];
    if (!w->used) continue;
    if (fullscreen == i) post_resize(w, W, H);
    else if (w->maximized) {
      w->x = 1; w->y = TOP + TT(w) + 1;
      post_resize(w, ZD(W - 2, ZQ(w)), ZD(H - TOP - TT(w) - 2, ZQ(w)));
    } else {
      if (w->x + SW(w) > W - 1) w->x = W - 1 - SW(w);
      if (w->y + SH(w) > H - 1) w->y = H - 1 - SH(w);
      if (w->x < 1) w->x = 1;
      if (w->y < TOP + TT(w) + 1) w->y = TOP + TT(w) + 1;
    }
  }
  BAR_CHANGED();
  compose(0, 0, W, H);
  viewers_all();
  return why;
}

/* a zoom's step (zoom_steps) */
static int zoom_step_of(int q)
{
  int i;
  for (i = NZSTEPS - 1; i > 0 && zoom_steps[i] > q; i--) ;
  return i;
}

/* the zoom: k a step's number (0: none ... NZSTEPS - 1); ZOOM_NEXT the
   next one, round from the largest that fits to none (the button);
   ZOOM_LESS one less, ZOOM_MORE one more (the keys). The window stays
   where it is if it fits, else moves up and left; the program is not
   told */
static void set_zoom(struct window * w, int k)
{
  int ox = w->x, oy = w->y, ow = SW(w), oh = SH(w), most, now = zoom_step_of(ZQ(w));
  int room_w = W - 2, room_h = H - TOP - TT(w) - 2;
  for (most = NZSTEPS - 1; most > 0 && (ZM(w->w, zoom_steps[most]) > room_w || ZM(w->h, zoom_steps[most]) > room_h); most--) ;
  if (k == ZOOM_NEXT) k = now + 1 > most ? 0 : now + 1;
  else if (k == ZOOM_LESS) k = now - 1;
  else if (k == ZOOM_MORE) k = now + 1;
  if (k > most) k = most;
  if (k < 0) k = 0;
  if (k == now) return;
  w->zq = zoom_steps[k];
  if (fullscreen >= 0 && w == &win[fullscreen]) { compose(0, 0, W, H); return; }
  if (w->x + SW(w) > W - 1) w->x = W - 1 - SW(w);
  if (w->y + SH(w) > H - 1) w->y = H - 1 - SH(w);
  if (w->x < 1) w->x = 1;
  if (w->y < TOP + TT(w) + 1) w->y = TOP + TT(w) + 1;
  compose(ox - 1, oy - TT(w) - 1, ox + ow + 5, oy + oh + 5);
  compose_window(w);
}

#define VOLUME_CHANGED() compose(VOL_X + VOL_W / 2 - 88, 0, VOL_X + VOL_W / 2 + 89, TOP + VP_H + 2)

/* the volume (which 1) or the microphone's level (2) from its slider's
   height */
static void volume_at(int which, int y)
{
  int v = (VP_T1 - y) * 100 / (VP_T1 - VP_T0), got;
  if (v < 0) v = 0;
  if (v > 100) v = 100;
  if (which == 2) { if ((got = mic_volume(v)) >= 0) mic_level = got; }
  else if ((got = sound_volume(v)) >= 0) volume_level = got;
  VOLUME_CHANGED();
}

/* a mute (0), volume down (8), volume up (9) key: the volume 5 lower or
   higher; mute to 0, again to what it was */
static void volume_key(int k)
{
  static int before_mute = -1;
  int v, got;
  if (volume_level < 0) return;                 /* (no sound service) */
  if (k == 0) {
    if (volume_level > 0) { before_mute = volume_level; v = 0; }
    else v = before_mute > 0 ? before_mute : 50;
  } else v = volume_level + (k == 9 ? 5 : -5);
  if (v < 0) v = 0;
  if (v > 100) v = 100;
  if ((got = sound_volume(v)) >= 0) volume_level = got;
  VOLUME_CHANGED();
}

/* popups where their parents are now, and as large; and the windows that
   follow their place told of it. After whatever may have moved one (under
   the lock) */
static void settle(void)
{
  int i;
  if (!active) return;
  for (i = 0; i < nwin; i++) {
    struct window * w = &win[i];
    if (!w->used) continue;
    if (w->popup) {
      struct window * p = w->parent >= 0 ? &win[w->parent] : NULL;
      int q = 4, ox = 0, oy = 0, nx, ny, shown;
      if (p && fullscreen == w->parent) full_geometry(p, &q, &ox, &oy);
      else if (p) { q = ZQ(p); ox = p->x; oy = p->y; }
      nx = ox + ZM(w->rel_x, q); ny = oy + ZM(w->rel_y, q);
      if (p) w->desk = p->desk;
      shown = w->drawn && w->desk == cur_desk;
      if (nx != w->x || ny != w->y || q != ZQ(w) || shown != w->shown) {
        int x0 = w->x, y0 = w->y, x1 = w->x + SW(w), y1 = w->y + SH(w), was = w->shown;
        w->x = nx; w->y = ny; w->zq = q; w->shown = shown;
        if (was) compose(x0 - 1, y0 - 1, x1 + 5, y1 + 5);
        if (shown) compose_window(w);
      }
    } else if (w->follow && (w->x != w->told_x || w->y != w->told_y)) {
      struct event e;
      memset(&e, 0, sizeof e);
      e.kind = EV_MOVED;
      e.x = w->told_x = w->x;
      e.y = w->told_y = w->y;
      post(w, &e);
    }
  }
}

/* ---- the pointer ---- */

/* the pointer for a window, in its own pixels (zoomed: the screen's /
   the zoom; outside, below 0 or past its size) */
static void mouse_tell(int slot, int x, int y, int buttons)
{
  struct window * w = &win[slot];
  struct event e;
  int q = ZQ(w), ox = w->x, oy = w->y;
  if (slot == fullscreen) full_geometry(w, &q, &ox, &oy);
  memset(&e, 0, sizeof e);
  e.kind = EV_MOUSE;
  e.x = x >= ox ? ZD(x - ox, q) : x - ox;
  e.y = y >= oy ? ZD(y - oy, q) : y - oy;
  e.buttons = buttons;
  post(w, &e);
}

/* the pointer for popups and windows that follow: the one under it, with
   the focus or without; while a button is held, the one it was pressed in.
   1 if it was for one of them */
static int mouse_route(int x, int y, int buttons, int changed)
{
  int in = pointer_over(x, y);
  if (in >= 0 && in != fullscreen && !in_content(&win[in], x, y)) in = -1;
  if (held >= 0) {
    mouse_tell(held, x, y, buttons);
    over = held;
    if (!buttons) held = -1;
    return 1;
  }
  if (over >= 0 && over != in) {         /* (left) */
    mouse_tell(over, x, y, buttons);
    over = -1;
  }
  if (in < 0 || !(win[in].follow || win[in].popup)) return 0;
  if (in == outside) return 1;           /* (told already) */
  over = in;
  mouse_tell(in, x, y, buttons);
  if (changed && buttons) held = in;
  return 1;
}

/* a press that is not in a window of the program whose popup is open: told
   to the popup too, so that a menu closes */
static void mouse_outside(int x, int y, int buttons, int changed)
{
  int i, u;
  if (outside >= 0) {
    mouse_tell(outside, x, y, buttons);
    if (!buttons) outside = -1;
    return;
  }
  if (!(changed & buttons)) return;
  for (i = norder - 1; i >= 0 && !(win[order[i]].popup && win[order[i]].shown); i--) ;
  if (i < 0) return;
  u = pointer_over(x, y);
  if (u >= 0 && win[u].owner == win[order[i]].owner && (u == fullscreen || in_content(&win[u], x, y))) return;
  outside = order[i];
  mouse_tell(outside, x, y, buttons);
}

/* the holder has the pointer: not while the user does something with it that
   began before (a window dragged, a menu open), nor at the gate */
static int holding(void)
{
  return holder >= 0 && active && !lock_due && cur_desk < MAXDESKS && dragging < 0 && resizing < 0 &&
    closing < 0 && !volume_drag && !menu_open && !volume_open && !net_open && bat_open != 1;
}

static void let_go(void)
{
  if (holder < 0) return;
  holder = -1;
  pointer_redraw();
}

/* the mouse gone dx, dy, the pointer held: as far as it goes, in its own
   counts (no edge of the screen, no zoom) */
static void pointer_held(int dx, int dy, int buttons)
{
  struct event e;
  if (!dx && !dy && buttons == pbuttons) return;
  input_seen();
  pbuttons = buttons;
  if (!buttons) held = outside = -1;     /* (pressed before it was held) */
  memset(&e, 0, sizeof e);
  e.kind = EV_MOTION;
  e.x = dx; e.y = dy; e.buttons = buttons;
  post(&win[holder], &e);
}

/* a mouse that says where it is (vmmouse's, a tablet's, a viewer's), last:
   held, the distance from there, which ends at the screen's edge */
static int abs_x = 512, abs_y = 384;

static void pointer_move(int x, int y, int buttons);
static void pointer_to(int x, int y, int buttons)
{
  if (holding()) {
    pointer_held(x - abs_x, y - abs_y, buttons);
    abs_x = x; abs_y = y;
  } else {
    pointer_move(x, y, buttons);
    abs_x = px; abs_y = py;
  }
  settle();
}

/* one that says how far it went */
static void pointer_by(int dx, int dy, int buttons)
{
  if (!holding()) { pointer_to(px + dx, py + dy, buttons); return; }
  pointer_held(dx, dy, buttons);
  settle();
}

static void pointer_move(int x, int y, int buttons)
{
  int oy = py, changed = buttons ^ pbuttons, slot;
  int moved = x != px || y != py || changed;
  if (active && moved) input_seen();
  if (x < 0) x = 0;
  if (y < 0) y = 0;
  if (x > W - 1) x = W - 1;
  if (y > H - 1) y = H - 1;
  px = x; py = y; pbuttons = buttons;
  if (!active) return;
  if (lock_due && cur_desk < MAXDESKS) { if (moved) unlock_first(); return; }
  if (cur_desk == DESK_GATE) {
    if ((changed & 1) && (buttons & 1)) gate_click(x, y);
    pointer_redraw();
    return;
  }
  mouse_outside(x, y, buttons, changed);
  if (fullscreen >= 0 && win[fullscreen].used) {   /* all to that window */
    struct event e;
    int q, fox, foy;
    if ((changed & buttons) && cur_desk < MAXDESKS) set_focus(fullscreen);   /* (taken by Ctrl-Alt-Esc) */
    if (mouse_route(x, y, buttons, changed)) {
      if (win[fullscreen].pimg) pointer_redraw();
      return;
    }
    full_geometry(&win[fullscreen], &q, &fox, &foy);
    memset(&e, 0, sizeof e);
    e.kind = EV_MOUSE;
    e.x = ZD(x - fox, q); e.y = ZD(y - foy, q);
    if (x < fox) e.x = -1;
    if (y < foy) e.y = -1;
    e.buttons = buttons;
    post(&win[fullscreen], &e);
    if (win[fullscreen].pimg) pointer_redraw();
    return;
  }

  if (dragging >= 0 && (buttons & 1)) {           /* moving a window */
    struct window * w = &win[dragging];
    int nx = x - drag_dx, ny = y - drag_dy;
    if (ny < TOP + TT(w)) ny = TOP + TT(w);
    if (nx != w->x || ny != w->y) {
      int ax0 = w->x, ay0 = w->y;
      w->x = nx; w->y = ny;
      compose((ax0 < nx ? ax0 : nx) - 1, (ay0 < ny ? ay0 : ny) - TT(w) - 1,
	      (ax0 > nx ? ax0 : nx) + SW(w) + 5, (ay0 > ny ? ay0 : ny) + SH(w) + 5);
    }
  } else if (dragging >= 0)
    dragging = -1;

  if (resizing >= 0) {                             /* a grip held */
    struct window * w = &win[resizing];
    int ow = rs_w, oh = rs_h;
    if (buttons & 1) {
      rs_w = x - w->x + rs_dx;
      rs_h = y - w->y + rs_dy;
      if (rs_w < ZM(w->min_w, ZQ(w))) rs_w = ZM(w->min_w, ZQ(w));
      if (rs_h < ZM(w->min_h, ZQ(w))) rs_h = ZM(w->min_h, ZQ(w));
      if (rs_w > max_w(w)) rs_w = max_w(w);
      if (rs_h > max_h(w)) rs_h = max_h(w);
      if (rs_w != ow || rs_h != oh) {
        int bw = (rs_w > ow ? rs_w : ow), bh = (rs_h > oh ? rs_h : oh);
        compose(w->x - 1, w->y - TT(w) - 1, w->x + bw + 5, w->y + bh + 5);
      }
    } else {                                       /* let go: the program is told */
      int q = ZQ(w);                               /* (its size: the screen's / the zoom) */
      resizing = -1;
      if (ZD(rs_w, q) != w->w || ZD(rs_h, q) != w->h) {
        w->maximized = 0;
        post_resize(w, ZD(rs_w, q), ZD(rs_h, q));
      }
      compose(w->x - 1, w->y - TT(w) - 1, w->x + (rs_w > SW(w) ? rs_w : SW(w)) + 5,
              w->y + (rs_h > SH(w) ? rs_h : SH(w)) + 5);
    }
  }

  /* the battery's panel: a click on the icon opens it, a click
     elsewhere closes it (the warning too) */
  if ((changed & 1) && (buttons & 1) && bat_open) {
    bat_open = 0;
    BAT_PANEL_CHANGED();
    if (x >= BP_X && x < BP_X + BP_W && y >= TOP && y < TOP + BP_H) return;
    if (y < TOP && x >= BAT_X && x < BAT_X + BAT_W) return;
  } else if ((changed & 1) && (buttons & 1) && bat.batteries > 0 && !menu_open && !volume_open &&
             !net_open && y < TOP && x >= BAT_X && x < BAT_X + BAT_W) {
    bat_open = 1;
    BAT_PANEL_CHANGED();
    return;
  }

  /* the network's panel: a click on the icon opens it (and asks the
     network again at once), a click elsewhere closes it */
  if ((changed & 1) && (buttons & 1) && net_open) {
    if (net_wifi() && x >= NP_BTN_X && x < NP_BTN_X + NP_BTN_W && y >= NP_BTN_Y &&
        y < NP_BTN_Y + NP_BTN_H) {                 /* Wi-Fi networks...: its window */
      net_open = 0;
      NET_CHANGED();
      spawn_program("/bin/wifi_window.byte", NULL);
      return;
    }
    if (x >= NP_X && x < NP_X + NP_W && y >= TOP && y < TOP + NP_HEIGHT) return;
    net_open = 0;
    NET_CHANGED();
    if (y < TOP && x >= NET_X && x < NET_X + NET_W) return;
  } else if ((changed & 1) && (buttons & 1) && !menu_open && !volume_open &&
             y < TOP && x >= NET_X && x < NET_X + NET_W) {
    net_open = 1;
    net_refresh = 1;
    NET_CHANGED();
    return;
  }

  /* the volume's panel: the slider follows the pointer while held */
  if (volume_drag) {
    if (buttons & 1) { if (y != oy) volume_at(volume_drag, y); }
    else volume_drag = 0;
  }
  if ((changed & 1) && (buttons & 1) && volume_open) {
    if (x >= VP_X && x < VP_X + VP_W && y >= TOP && y < TOP + VP_H) {
      if (y >= VP_T0 - 10 && y <= VP_T1 + 10) {
        volume_drag = mic_level >= 0 && x >= VP_X + VP_W / 2 ? 2 : 1;
        volume_at(volume_drag, y);
      }
      return;
    }
    volume_open = 0;                               /* a click elsewhere: closed */
    VOLUME_CHANGED();
    if (y < TOP && x >= VOL_X && x < VOL_X + VOL_W) return;
  } else if ((changed & 1) && (buttons & 1) && volume_level >= 0 && !menu_open &&
             y < TOP && x >= VOL_X && x < VOL_X + VOL_W) {
    int got = sound_volume(-1);
    if (got >= 0) volume_level = got;
    mic_level = mic_volume(-1);
    volume_open = 1;
    VOLUME_CHANGED();
    return;
  }

  if ((changed & 1) && (buttons & 1)) {           /* a click */
    if (menu_open) {
      int i = (y - TOP - 4) / MENU_ITEM;
      menu_open = 0;
      compose(MENU_X, TOP, MENU_X + MENU_W, TOP + NMENU * MENU_ITEM + 10);
      if (x >= MENU_X && x < MENU_X + MENU_W && y >= TOP + 4 && i >= 0 && i < NMENU &&
	  menu[i].label) {
	if (menu[i].program) spawn_program(menu[i].program, menu[i].arg);
	else if (menu[i].label[0] == 'S') gate_open();
	else end_session();
	return;
      }
    } else if (y < TOP && x < 80) {
      menu_open = 1;
      compose(MENU_X, TOP, MENU_X + MENU_W, TOP + NMENU * MENU_ITEM + 10);
    } else if (y < TOP && x >= DESKS_X && x < DESKS_X + DESKS_W) {   /* a workspace's number */
      desk_switch((x - DESKS_X) / 18);
      return;
    } else if (y < TOP) {                          /* a window's tab */
      int slots[TABS], more, next, n = tabs(slots, &more, &next), k, x0, x1;
      if (more) {
	tab_rect(n, n + 1, &x0, &x1);
	if (x >= x0 && x < x1) set_focus(next);
      }
      for (k = 0; k < n; k++) {
	tab_rect(k, more ? n + 1 : n, &x0, &x1);
	if (x >= x0 && x < x1 - 4) set_focus(slots[k]);
      }
    }
    slot = window_at(x, y);
    if (slot >= 0) {
      struct window * w = &win[slot];
      set_focus(slot);
      if (y < w->y) {                              /* the title bar */
	if (x >= w->x + SW(w) - 20) {              /* the close box: held */
	  closing = slot;
	  compose(w->x + SW(w) - 20, w->y - TT(w), w->x + SW(w), w->y);
	} else if (SW(w) >= 80 && x >= zoom_box_x(w) && x < zoom_box_x(w) + ZB_W) {
	  set_zoom(w, ZOOM_NEXT);                  /* the zoom's button */
	} else if (w->resizable && now_ms() - w->title_click < 400) {
	  w->title_click = 0;                      /* a double click */
	  toggle_maximize(w);
	} else {
	  w->title_click = now_ms();
	  dragging = slot; drag_dx = x - w->x; drag_dy = y - w->y;
	}
      } else if (w->resizable && !w->bare && x >= w->x + SW(w) - GRIP && y >= w->y + SH(w) - GRIP &&
		 x < w->x + SW(w) && y < w->y + SH(w)) { /* the grip */
	resizing = slot;
	rs_w = SW(w); rs_h = SH(w);
	rs_dx = w->x + SW(w) - x;
	rs_dy = w->y + SH(w) - y;
      }
    }
  }
  if ((changed & 1) && !(buttons & 1) && closing >= 0) {   /* released */
    struct window * w = &win[closing];
    closing = -1;
    compose(w->x + SW(w) - 20, w->y - TT(w), w->x + SW(w), w->y);
    /* closed only if released on the close box: a slip is not a close */
    if (w->used && x >= w->x + SW(w) - 20 && x < w->x + SW(w) && y >= w->y - TT(w) && y < w->y)
      post_kind(w, EV_CLOSE, 0);
  }
  /* popups' and following windows'; else the focused window's: clicks in
     it, and moves over it (and the one that leaves it, so that it stops
     showing what is under the pointer) */
  if (dragging < 0 && resizing < 0) {
    static int was_inside = 0;
    int routed = mouse_route(x, y, buttons, changed);
    if (focus >= 0 && !win[focus].follow) {
      int inside = !routed && in_content(&win[focus], x, y);
      if ((changed && inside) || (!changed && (inside || was_inside)) ||
          (changed && !(buttons & 1) && was_inside))
        mouse_tell(focus, x, y, buttons);
      was_inside = inside;
    } else was_inside = 0;
  }
  if (menu_open) compose(MENU_X, TOP, MENU_X + MENU_W, TOP + NMENU * MENU_ITEM + 10);
  pointer_redraw();
}

/* the wheel: to the window under the pointer (positive: down); over the
   volume, or its panel, the volume (5 a notch) */
static void wheel(int dz)
{
  int slot;
  if (!active || dz == 0) return;
  input_seen();
  if (!holding() && volume_level >= 0 && ((py < TOP && px >= VOL_X && px < VOL_X + VOL_W) ||
      (volume_open && px >= VP_X && px < VP_X + VP_W && py < TOP + VP_H))) {
    int mic = volume_open && py >= TOP && mic_level >= 0 && px >= VP_X + VP_W / 2;
    int v = (mic ? mic_level : volume_level) - 5 * dz, got;
    if (v < 0) v = 0;
    if (v > 100) v = 100;
    if (mic) { if ((got = mic_volume(v)) >= 0) mic_level = got; }
    else if ((got = sound_volume(v)) >= 0) volume_level = got;
    VOLUME_CHANGED();
    return;
  }
  slot = holding() ? holder : pointer_over(px, py);
  if (slot >= 0) {
    struct event e;
    memset(&e, 0, sizeof e);
    e.kind = EV_WHEEL;
    e.x = dz;
    post(&win[slot], &e);
  }
}

/* QEMU's vmmouse: absolute coordinates, through the VMware port */
static void vmport(unsigned int cmd, unsigned int arg, unsigned int r[4])
{
  unsigned int a = 0x564D5868, b = arg, c = cmd, d = 0x5658;
#if defined(__i386__) || defined(__x86_64__)
  __asm__ volatile ("inl %%dx, %%eax" : "+a"(a), "+b"(b), "+c"(c), "+d"(d));
#else
  a = b = c = d = 0;                    /* no VMware port: no vmmouse */
#endif
  r[0] = a; r[1] = b; r[2] = c; r[3] = d;
}

static int vmmouse = 0;

static void vmmouse_init(void)
{
  unsigned int r[4];
  vmport(10, ~0u, r);                            /* GETVERSION */
  if (r[1] != 0x564D5868) return;
  vmport(41, 0x45414552, r);                     /* ENABLE */
  vmport(40, 0, r);                              /* STATUS */
  if ((r[0] & 0xFFFF0000) == 0xFFFF0000 || (r[0] & 0xFFFF) == 0) return;
  vmport(39, 1, r);                              /* DATA: the version */
  if (r[0] != 0x3442554A) return;
  vmport(41, 0x53424152, r);                     /* REQUEST_ABSOLUTE */
  vmmouse = 1;
}

static void vmmouse_read(void)
{
  unsigned int r[4], n;
  vmport(40, 0, r);
  if ((r[0] & 0xFFFF0000) == 0xFFFF0000) { vmmouse = 0; return; }
  for (n = r[0] & 0xFFFF; n >= 4; n -= 4) {
    int buttons;
    vmport(39, 4, r);
    buttons = ((r[0] & 0x20) ? 1 : 0) | ((r[0] & 0x10) ? 2 : 0) | ((r[0] & 0x08) ? 4 : 0);
    pointer_to((int)(r[1] * W / 65536), (int)(r[2] * H / 65536), buttons);
    wheel((signed char)(r[3] & 0xFF));
  }
}

/* ---- a virtio tablet (absolute) or mouse (relative) ---- */

static virtio_dev_t vptr;
static virtq_t vptr_q;
static const char * vptr_kind = NULL;
static int vptr_absolute = 0, vptr_max[2] = { 32767, 32767 };

/* virtio-input's event types (Linux's: not displayd's own EV_*) */
#define VEV_SYN 0
#define VEV_KEY 1
#define VEV_REL 2
#define VEV_ABS 3
#define BTN_LEFT 0x110
#define BTN_RIGHT 0x111
#define BTN_MIDDLE 0x112
#define REL_X 0
#define REL_Y 1
#define REL_WHEEL 8
#define CFG_EV_BITS 0x11
#define CFG_ABS_INFO 0x12

static void vptr_select(int sel, int sub)
{
  vptr.device[0] = sel;
  vptr.device[1] = sub;
}

/* does it report events of this type? */
static int vptr_has(virtio_dev_t * d, int type)
{
  d->device[0] = CFG_EV_BITS;
  d->device[1] = type;
  return virtio_config8(d, 2) != 0;
}

#define VPTR_EVENTS 64
struct vev { unsigned short type, code; unsigned int value; };
static struct vev * vev;
static unsigned long vev_phys;

static void * vptr_thread(void * arg)
{
  int sem = IDX(arg), id;
  int x = px, y = py, dx = 0, dy = 0, b = pbuttons, dz = 0;
  for (;;) {
    while ((id = virtq_get(&vptr_q, NULL)) >= 0) {
      struct vev e = vev[id];
      virtq_buf_t buf = { vev_phys + id * sizeof *vev, sizeof *vev, 1 };
      virtq_add(&vptr_q, &buf, 1);
      if (e.type == VEV_ABS && e.code < 2) {
        int v = (int)((long long)e.value * (e.code ? H : W) / (vptr_max[e.code] + 1));
        if (e.code) y = v; else x = v;
      } else if (e.type == VEV_REL && e.code == REL_X) dx += (int)e.value;
      else if (e.type == VEV_REL && e.code == REL_Y) dy += (int)e.value;
      else if (e.type == VEV_REL && e.code == REL_WHEEL) dz += (int)e.value;
      else if (e.type == VEV_KEY && e.code >= BTN_LEFT && e.code <= BTN_MIDDLE) {
        int bit = e.code == BTN_LEFT ? 1 : e.code == BTN_RIGHT ? 2 : 4;
        b = e.value ? (b | bit) : (b & ~bit);
      } else if (e.type == VEV_SYN) {   /* a report is whole */
        pthread_mutex_lock(&lock);
        if (vptr_absolute) pointer_to(x, y, b);
        else pointer_by(dx, dy, b);
        if (dz) wheel(-dz);
        x = abs_x; y = abs_y; dx = dy = dz = 0;
        pthread_mutex_unlock(&lock);
      }
    }
    virtq_kick(&vptr_q);
    if (sem >= 0) {
      if (mynos_P(sem) < 0) return NULL;
      virtio_isr(&vptr);
      mynos_enableIrq(vptr.irq);
    } else
      mynos_sleep(10000);
  }
  return NULL;
}

/* the first virtio input device with a pointer, if any */
static void vpointer_start(void)
{
  int i, sem;
  pthread_t t;
  for (i = 0; i < 8; i++) {
    if (virtio_find(VIRTIO_INPUT, i, &vptr) < 0) return;
    if (vptr_has(&vptr, VEV_ABS) || vptr_has(&vptr, VEV_REL)) break;
  }
  if (i == 8) return;
  vptr_absolute = vptr_has(&vptr, VEV_ABS);
  if (vptr_absolute) {                 /* the axes' ranges: max at +4 */
    int a;
    for (a = 0; a < 2; a++) {
      vptr_select(CFG_ABS_INFO, a);
      if (virtio_config8(&vptr, 2)) vptr_max[a] = virtio_config32(&vptr, 8 + 4);
      if (vptr_max[a] <= 0) vptr_max[a] = 32767;
    }
  }
  if (virtio_start(&vptr, 0) < 0 || virtq_setup(&vptr, 0, VPTR_EVENTS, &vptr_q) < 0 ||
      (vev = virtio_dma(1, &vev_phys)) == NULL)
    return;
  for (i = 0; i < vptr_q.size; i++) {
    virtq_buf_t b = { vev_phys + i * sizeof *vev, sizeof *vev, 1 };
    virtq_add(&vptr_q, &b, 1);
  }
  virtio_ready(&vptr);
  virtq_kick(&vptr_q);
  sem = mynos_driverRegister("vpointer", vptr.irq | MYNOS_IRQ_PCI, NULL, NULL);
  if (sem >= 0) mynos_enableIrq(vptr.irq);
  vptr_kind = vptr_absolute ? ", virtio tablet" : ", virtio mouse";
  pthread_create(&t, NULL, vptr_thread, ARG(sem));
}

static void kbc_wait(void)
{
  int i;
  for (i = 0; i < 100000 && (inportb(0x64) & 2); i++) ;
}

/* a byte from the mouse, waited for a while (before its IRQ is on); -1 */
static int aux_read(void)
{
  int i;
  for (i = 0; i < 200000; i++) {
    unsigned char st = inportb(0x64);
    if ((st & 0x21) == 0x21) return inportb(0x60);
  }
  return -1;
}

/* a command to the mouse, its acknowledgement read */
static void mouse_cmd(unsigned char c)
{
  kbc_wait(); outportb(0x64, 0xD4);
  kbc_wait(); outportb(0x60, c);
  aux_read();
}

static int packet = 3;               /* 4: IntelliMouse, with the wheel */

static void * mouse_thread(void * arg)
{
  int sem = IDX(arg);
  unsigned char pkt[4];
  int n = 0;
  for (;;) {
    unsigned char st;
    if (mynos_P(sem) < 0) return NULL;
    pthread_mutex_lock(&lock);
    while (((st = inportb(0x64)) & 1) && (st & 0x20)) {
      unsigned char b = inportb(0x60);
      /* not a packet's start: the commands' acknowledgements (0xFA, whose
	 bit 3 looks like a packet's first byte), or out of step */
      if (n == 0 && (!(b & 0x08) || b == 0xFA)) continue;
      pkt[n++] = b;
      if (n < packet) continue;
      n = 0;
      if (vmmouse) continue;                     /* its coordinates instead */
      {
	int dx = pkt[1] - ((pkt[0] & 0x10) ? 256 : 0);
	int dy = pkt[2] - ((pkt[0] & 0x20) ? 256 : 0);
	pointer_by(dx, -dy, pkt[0] & 7);
	if (packet == 4) wheel((signed char)pkt[3]);
      }
    }
    if (vmmouse) vmmouse_read();
    pthread_mutex_unlock(&lock);
  }
  return NULL;
}

/* ---- a mouse whose driver is not displayd's own: the service
   "pointer" (pointer/1), on a thread of its own. USB's (usbd, whose
   controller has the keyboard too) sends its reports here: motion (dy
   positive: down), the buttons (1 left, 2 right, 4 middle), the wheel
   (positive: up, away from the user) ---- */

#define POINTER_SERVICE  "pointer"
#define POINTER_PROTOCOL "pointer/1"

static const wire_request_doc pointer_requests[] = {
  { 0, "move", "(dx:I,dy:I,buttons:I,wheel:I)", "U",
    "A mouse's report: its motion (dy positive: down), its buttons (1 left, 2 right, "
    "4 middle), its wheel (positive: up). The io privilege only (a mouse's driver)." },
};

static void * pointer_service(void * arg)
{
  int port = mynos_registryRegister(POINTER_SERVICE);
  (void)arg;
  if (port < 0) {
    mynos_log("displayd: cannot register " POINTER_SERVICE " (%d)\n", port);
    return NULL;
  }
  for (;;) {
    int ch = mynos_listenPort(port), caller, info;
    mynos_msg_t * m;
    wire_reader r;
    wire_writer w;
    const char * id;
    unsigned int idlen;
    long long dx, dy, buttons, wz;
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    caller = mynos_channelPeer(ch);
    wire_writer_init(&w);
    wire_reader_init(&r, m->start, m->size);
    id = wire_get_string(&r, &idlen);
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen)
        && wire_at_end(&r))
      wire_reply_description(&w, POINTER_PROTOCOL,
                             "A mouse's reports from its driver into the display server.",
                             pointer_requests, sizeof pointer_requests / sizeof pointer_requests[0]);
    else if (!r.error && idlen == strlen(POINTER_PROTOCOL) && !memcmp(id, POINTER_PROTOCOL, idlen)
             && wire_get_int(&r) == 0 && (dx = wire_get_int(&r), dy = wire_get_int(&r),
                                          buttons = wire_get_int(&r), wz = wire_get_int(&r),
                                          !r.error) && wire_at_end(&r)) {
      info = caller > 0 ? mynos_processInfo(caller) : -1;
      if (info < 0 || !(info & MYNOS_PRIV_IO))
        wire_reply_error(&w, "denied: a mouse's driver only (the io privilege)");
      else {
        pthread_mutex_lock(&lock);
        pointer_by((int)dx, (int)dy, (int)buttons & 7);
        if (wz) wheel(-(int)wz);           /* (wheel() takes the PS/2 mouse's sign) */
        pthread_mutex_unlock(&lock);
        wire_reply_ok(&w);
      }
    } else
      wire_reply_error(&w, "invalid: " POINTER_SERVICE " speaks " POINTER_PROTOCOL);
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
  }
  return NULL;
}

/* ---- the keys: the console, raw, while the session lasts ---- */

/* the length of the key at s (n bytes left): a UTF-8 character, a
   control character, or a sequence (ESC [ parameters final, ESC O x); a
   read ends with a whole key (consoled queues each at once) */
static int key_length(const unsigned char * s, int n)
{
  int i;
  if (s[0] == 0x1B) {
    if (n >= 3 && s[1] == 'O') return 3;
    if (n < 3 || s[1] != '[') return 1;               /* Escape */
    for (i = 2; i < n && s[i] >= 0x20 && s[i] <= 0x3F; i++) ;
    return i < n ? i + 1 : n;                          /* to the final byte */
  }
  i = s[0] >= 0xF0 ? 4 : s[0] >= 0xE0 ? 3 : s[0] >= 0xC0 ? 2 : 1;
  return i < n ? i : n;
}

static int utf8_put(unsigned int u, char * out)
{
  if (u < 0x80) { out[0] = u; return 1; }
  if (u < 0x800) { out[0] = 0xC0 | (u >> 6); out[1] = 0x80 | (u & 0x3F); return 2; }
  if (u < 0x10000) {
    out[0] = 0xE0 | (u >> 12); out[1] = 0x80 | ((u >> 6) & 0x3F);
    out[2] = 0x80 | (u & 0x3F); return 3;
  }
  out[0] = 0xF0 | (u >> 18); out[1] = 0x80 | ((u >> 12) & 0x3F);
  out[2] = 0x80 | ((u >> 6) & 0x3F); out[3] = 0x80 | (u & 0x3F); return 4;
}

/* a release (ESC [ n ; mod:3 final, CONSOLE_RELEASES): the text its key's
   press sent, into text; 0 if the key is not a release. mod 1: none, 2:
   Shift (an arrow, Home, End: ESC [ 1 ; 2 A...; a function key: ESC [ 13 ; 2 ~) */
static int release_text(const unsigned char * s, int n, char * text)
{
  unsigned int num = 0;
  int i = 2, mod;
  char final = s[n - 1];
  if (n < 8 || s[0] != 0x1B || s[1] != '[' || s[n - 5] != ';' || s[n - 3] != ':' ||
      s[n - 2] != '3' || s[n - 4] < '1' || s[n - 4] > '9') return 0;
  mod = s[n - 4] - '0';
  for (; i < n - 5; i++) {
    if (s[i] < '0' || s[i] > '9') return 0;
    num = num * 10 + (s[i] - '0');
  }
  if (mod == 1 && final == 'u') text[utf8_put(num, text)] = 0;
  else if (mod == 1 && final == '~') snprintf(text, 32, "\033[%u~", num);
  else if (mod == 1 && final >= 'A' && final <= 'H') snprintf(text, 32, "\033[%c", final);
  else if (final >= 'A' && final <= 'H') snprintf(text, 32, "\033[1;%d%c", mod, final);
  else if (final == '~') snprintf(text, 32, "\033[%u;%d~", num, mod);   /* (Shift-F3...) */
  else if (final == 'u') snprintf(text, 32, "\033[%u;%du", num, mod);   /* (Ctrl-+...: CSI u) */
  else return 0;
  return 1;
}

static void * keys_thread(void * arg)
{
  struct termios saved, t;
  unsigned char buf[256];
  int pend = 0, waits = 0;
  (void)arg;
  tcgetattr(0, &saved);
  t = saved;
  /* every key goes to the focused window, Ctrl-C too: not an interrupt
     for the program the text console's sh waits for (gui) */
  t.c_lflag &= ~(ICANON | ECHO | ISIG);
  t.c_cc[VMIN] = 0;
  t.c_cc[VTIME] = 1;                               /* 0.1 s: then look again */
  tcsetattr(0, TCSANOW, &t);
  mynos_consoleKeyReleases(1);
  mynos_consoleKeyScancodes(1);      /* for the windows that ask (raw_keys) */
  for (;;) {
    /* a sequence a read ended in the middle of (a serial terminal's
       bytes come as they come), kept for the next: buf starts with it */
    int got = read(0, buf + pend, sizeof buf - pend), n = pend + (got > 0 ? got : 0), i = 0;
    pend = 0;
    pthread_mutex_lock(&lock);
    if (!active) { pthread_mutex_unlock(&lock); break; }
    while (n > 0 && i < n) {
      int len = key_length(buf + i, n - i);
      /* unfinished (ESC alone, or ESC [ without its final byte): kept,
         to be whole after the next reads; if nothing more comes, it is
         what it is (ESC alone: Escape) after 0.3 s, a sequence begun
         after 1 s (a terminal's bytes, through an emulated UART, came
         in two pieces more than 0.1 s apart; ncurses waits 1 s too) */
      if (buf[i] == 0x1B && i + len == n && n - i < 16 &&
          (n - i == 1 || (buf[i + 1] == '[' &&
                          !(buf[n - 1] >= 0x40 && buf[n - 1] <= 0x7E && n - i > 2))) &&
          (got > 0 ? (waits = 0, 1) : ++waits < (n - i == 1 ? 3 : 10))) {
        pend = n - i;
        memmove(buf, buf + i, pend);
        break;
      }
      waits = 0;
      /* (only the session's end stops the keys read: with no window
         focused, a key's scan codes came first and the Ctrl+Alt+Left
         after them was lost, on an empty workspace, mynos-3ko8) */
      if (deliver_key(buf + i, len) == 1) break;
      i += len;
    }
    pthread_mutex_unlock(&lock);
  }
  mynos_consoleKeyScancodes(0);
  mynos_consoleKeyReleases(0);
  /* what was still queued for the session, Ctrl-Alt-End's own releases:
     left there, the shell took "184k" as typed, now and then (mynos-0bvw.8).
     Until nothing comes for 0.1 s (VTIME), or for a second: a key held */
  {
    long until = now_ms() + 1000;
    while (read(0, buf, sizeof buf) > 0 && now_ms() < until) ;
  }
  saved.c_lflag |= ICANON | ECHO;
  tcsetattr(0, TCSANOW, &saved);
  /* the console given back: now the session's end may be told */
  pthread_mutex_lock(&lock);
  keys_running = 0;
  {
    int i;
    for (i = 0; i < nended; i++) reply_unit(ended[i]);
    nended = 0;
  }
  pthread_mutex_unlock(&lock);
  return NULL;
}

/* ---- the timer: ticks, the clock, windows of programs that ended ---- */

/* Every 100 ms; every 10 ms while a window waits for shorter ticks (an
   animation, a game): checked every 100 ms, a tick of 1/60 s came 10
   times a second at most. */
static void * timer_thread(void * arg)
{
  int last_second = -1, ask_volume = 0;
  (void)arg;
  for (;;) {
    int i;
    long now;
    mynos_sleep(now_ms() < fast_until ? 10000 : 100000);
    pthread_mutex_lock(&lock);
    now = now_ms();
    for (i = 0; i < nwin; i++) {
      struct window * w = &win[i];
      if (w->used && w->waiting >= 0 && w->deadline && now >= w->deadline) {
	struct event e;
	memset(&e, 0, sizeof e);
	e.kind = EV_TICK;
	answer(w, &e);
      }
    }
    /* a window with the whole screen (a video, a game) is looked at */
    anims_tick(now);
    kfs_tick(now);
    settle();
    /* (window elements refused: tried again when due, composing by
       displayd asking for no sync meanwhile) */
    if (!wplanes && wplanes_session && active && now_ms() >= wplanes_retry) video_sync();
    if (cur_desk >= MAXDESKS) {          /* another user, or the gate */
      /* (nobody there as long as the first user's screensaver waits, or ten
         minutes: the gate; its own desktop has no screensaver) */
      if (cur_desk != DESK_GATE && now_s() - last_input >= (idle_for > 0 ? idle_for : 600)) gate_open();
    } else if (fullscreen >= 0) last_input = now_s();
    else if (idle_waiter >= 0 && now_s() - last_input >= idle_for) { lock_due = has_password(); idle_answer(1); }
    for (i = 0; i < MAXVIEW; i++)                  /* the viewers' changes: none in time */
      if (views[i].used && views[i].waiting >= 0 && views[i].deadline && now >= views[i].deadline)
        reply_changes(&views[i]);
    if (time(NULL) % 60 != last_second) {
      last_second = time(NULL) % 60;
      for (i = 0; i < nwin; i++) {
	int info;
	if (!win[i].used) continue;
	info = mynos_processInfo(win[i].owner);
	if (info < 0 || !(info & MYNOS_PROC_ALIVE)) {
	  if (win[i].video >= 0 && video_said < 12) {
	    video_said++;
	    mynos_log("displayd: window %d (a video's) removed: its owner, process %d, gone (%d)\n", win[i].id, win[i].owner, info);
	  }
	  remove_window(i);
	}
      }
      for (i = 0; i < MAXVIEW; i++) {             /* viewers of programs that ended */
	int info;
	if (!views[i].used) continue;
	info = mynos_processInfo(views[i].owner);
	if (info < 0 || !(info & MYNOS_PROC_ALIVE)) viewer_close(&views[i]);
      }
      for (i = 0; i < MAXIPC; i++) {              /* an ipcd that ended: no IPC */
	int info;
	if (ipc_pids[i] <= 0) continue;
	info = mynos_processInfo(ipc_pids[i]);
	if (info < 0 || !(info & MYNOS_PROC_ALIVE)) { ipc_pids[i] = 0; compose(0, 0, W, H); }
      }
      compose(W - 8 * 8 - 12, 0, W, TOP);          /* the clock */
      /* the volume, every five seconds: soundd may have come, gone, or
         been changed by another program */
      if (last_second % 5 == 0 && !volume_drag) ask_volume = 1;
    }
    pthread_mutex_unlock(&lock);
    /* asked without the lock: soundd may take its time (up to half a
       second), and the pointer and the windows must not wait for it */
    if (ask_volume) {
      int v = sound_volume(-1), mv = v >= 0 ? mic_volume(-1) : -1;
      ask_volume = 0;
      pthread_mutex_lock(&lock);
      if (mv != mic_level && !volume_drag) {        /* (a microphone came or went) */
        mic_level = mv;
        if (volume_open) VOLUME_CHANGED();
      }
      if (v != volume_level && !volume_drag) {
        int was = volume_level;
        volume_level = v;
        if (v < 0) volume_open = 0;
        if ((was < 0) != (v < 0)) compose(0, 0, W, TOP + VP_H + 2);   /* the tabs too */
        else VOLUME_CHANGED();
      }
      pthread_mutex_unlock(&lock);
    }
  }
  return NULL;
}

/* ---- requests ---- */

static const wire_request_doc requests[] = {
  { 1, "info", "U", "(width:I,height:I)", "The screen's size, in pixels." },
  { 0, "create", "(title:S,width:I,height:I)", "I",
    "A window, of this size (its content): its number. It shows once attached." },
  { 0, "attach", "window:I", "U",
    "Give a window its pixels: the same connection then carries a shared message "
    "of width x height 32-bit pixels (0xRRGGBB), which stays shared with the display." },
  { 0, "damage", "((window:I,x:I,y:I),(width:I,height:I))", "U",
    "A part of the window's pixels changed: it is shown again." },
  { 0, "next_event", "(window:I,timeout_ms:I)",
    "V(0:key=S,1:mouse=(x:I,y:I,buttons:I),2:close=U,3:tick=U,4:focus=B,5:wheel=I,"
    "6:key_up=S,7:resize=(width:I,height:I),8:scan=I,9:animation_ended=(layer:I,iterations:I),10:moved=(x:I,y:I),11:motion=(dx:I,dy:I,buttons:I))",
    "The window's next event: keys (UTF-8, VT100 sequences for the others) and their "
    "releases (key_up: the same text), the "
    "mouse in the window (buttons: 1 left, 2 right, 4 middle), close, focus, the "
    "wheel over it (its notches, positive towards the user: down), resize (the size "
    "the user asked for: answer with resize), scan (a key's scan code, set 1: "
    "0x80 on its release, 0xE000 + the grey keys', after raw_keys), moved (where its "
    "content is on the screen, after place); tick when none "
    "came within timeout_ms (0: wait forever; negative: do not wait). Waits." },
  { 0, "destroy", "window:I", "U", "Close a window." },
  { 0, "set_title", "(window:I,title:S)", "U", "A window's title." },
  { 0, "start", "U", "U", "Start the graphical session: the screen leaves text mode." },
  { 0, "wait_session", "U", "U", "Wait until the graphical session ends. Waits." },
  { 0, "stop", "U", "U", "End the graphical session: windows get close, text mode is back." },
  { 0, "move", "(window:I,x:I,y:I)", "U", "Move a window (its content's top left corner)." },
  { 0, "resize", "(window:I,width:I,height:I)", "U",
    "A window's new size: the same connection then carries a shared message of its "
    "pixels, as attach does, which replaces the old one." },
  { 0, "resizable", "(window:I,min_width:I,min_height:I)", "U",
    "Let the user resize a window (a grip, a double click on the title to maximize), "
    "down to this size; 0: not resizable." },
  { 0, "start_at", "(width:I,height:I)", "U",
    "Start the graphical session with the screen at this size (from 800x600, a width "
    "multiple of 8, within the video memory)." },
  { 1, "sizes", "U", "L<(width:I,height:I)>",
    "The usual screen sizes the video memory holds (start_at takes others too)." },
  { 0, "raw_keys", "(window:I,on:B)", "U",
    "A window's keys as they are too: a scan event for every key pressed, repeated "
    "and released, Shift, Ctrl and Alt alone included (an emulator's keyboard)." },
  { 0, "screen_open", "input:B", "I",
    "A viewer of the screen as composed (a screenshot, vncd): its number. With input, "
    "it may also type keys and move the pointer. While one is open the top bar says "
    "SHARED (REMOTE with input). Its first changes is the whole screen." },
  { 0, "changes", "(viewer:I,timeout_ms:I)",
    "((active:B,width:I,height:I),rects:L<((x:I,y:I),(width:I,height:I))>)",
    "What the screen changed since the viewer's last changes: the session (active), the "
    "screen's size, the rectangles composed again (none within timeout_ms; 0: wait "
    "forever; negative: do not wait). Waits." },
  { 0, "frame", "(viewer:I,((x:I,y:I),(width:I,height:I)))", "S",
    "The pixels of a rectangle of the screen, as composed: width x height 32-bit "
    "little-endian pixels, 0xRRGGBB, row after row." },
  { 0, "inject_keys", "(viewer:I,keys:S)", "U",
    "Keys for the focused window, as the console gives them in raw mode: UTF-8, VT100 "
    "sequences, releases (ESC [ n ; 1:3 u...), scan codes (ESC [ > code k). A viewer "
    "opened with input only." },
  { 0, "inject_pointer", "((viewer:I,x:I,y:I),(buttons:I,wheel:I))", "U",
    "The pointer at x, y on the screen, its buttons (1 left, 2 right, 4 middle), the "
    "wheel's notches (positive: up). A viewer opened with input only." },
  { 0, "screen_close", "viewer:I", "U", "Close a viewer." },
  { 0, "own_pointer", "viewer:I", "((width:I,height:I),rows:L<S>)",
    "The viewer draws the pointer itself (a VNC client's cursor): its frames from now on "
    "show what the pointer covers instead. The pointer's shape: rows of X (black), . "
    "(white), space (transparent); its hot spot is the top left corner." },
  { 0, "fullscreen", "(window:I,on:B)", "U",
    "A window has the whole screen (on), or its place back: no desktop, no top bar, no "
    "frame; the keys and the mouse go to it. It gets a resize event to the screen's "
    "size (or its old one), to answer with resize. One window at a time." },
  { 0, "pointer", "(window:I,shape:I)", "U",
    "The pointer's shape over the window's content: 0 an arrow, 1 a hand (a link), 2 a text I-beam, "
    "3 none (the window shows one of its own)." },
  { 0, "remote_calls", "on:B", "U",
    "This machine's services are being called from another machine (on), or no longer: "
    "the top bar says IPC while it is on and the caller (ipcd) runs." },
  { 0, "attach_copy", "window:I", "U",
    "Give a window pixels that displayd keeps, white, instead of shared ones: for a "
    "program of another machine (no shared memory), which sends them with put." },
  { 0, "put", "(window:I,tiles:L<((x:I,y:I),(width:I,height:I),pixels:S)>)", "U",
    "Rectangles of an attach_copy window's pixels: width x height 32-bit little-endian "
    "pixels, 0xRRGGBB, row after row; shown at once." },
  { 0, "resize_copy", "(window:I,width:I,height:I)", "U",
    "An attach_copy window's new size: its pixels white again, to put." },
  { 0, "wait_idle", "seconds:I", "B",
    "Wait until no key was pressed and the pointer did not move for so many seconds (a "
    "window with the whole screen counts as somebody there): true; false if the session "
    "ended, or another program waits instead (one at a time). Waits." },
  { 0, "screen_off", "U", "U",
    "The screen off, until a key, the pointer or the wheel (which goes where it would "
    "have gone)." },
  { 0, "video_layer", "(window:I,(x:I,y:I),(width:I,height:I))", "I",
    "A rectangle of the window (its own pixels) shown from pictures the display controller "
    "scales and converts (a Pi 5's), under the screen: what the window draws there is "
    "replaced. A token, for who makes the pictures (video_frames, video_show); again: the "
    "rectangle moved; width 0: no layer. Refused where there is no such controller, or "
    "none free: the window draws the pictures itself." },
  { 0, "video_frames", "((token:I,width:I),(height:I,slots:I))", "(pitch:I,frame:I,layout:I)",
    "Memory for slots pictures of width x height, YUV 4:2:0, frame bytes each, laid out as "
    "the controller reads them: layout 0, three planes (Y, then Cb, then Cr, Y's rows pitch "
    "bytes apart, the others' pitch / 2); layout 1, NV12 (Y, then from the next 4 KB Cb and "
    "Cr interleaved, both pitch bytes a row). The same connection then carries it, a shared message. "
    "Written, then shown with video_show; the processor's caches cleaned first (the "
    "controller reads the memory)." },
  { 0, "video_show", "(token:I,slot:I,colours:I)", "U",
    "The layer shows that picture, from the next frame of the screen; its colours: 0 BT.601, "
    "1 BT.709, 2 BT.2020, + 3 for the full range (else the studio's, 16-235)." },
  { 0, "video_pool", "(token:I,bytes:I)", "I",
    "Memory of the layer's that the decoder writes its pictures into, shown where they are "
    "(video_show_at): no copy. Its number (up to 4 a video), then the same connection carries "
    "it, a shared message, zeroed. Layout 0 only (three planes); refused elsewhere." },
  { 0, "video_show_at", "((token:I,pool:I,y:I),((cb:I,cr:I,ypitch:I),((cpitch:I,width:I,height:I),colours:I)))", "U",
    "The layer shows the picture in that pool: its Y, Cb and Cr planes at those offsets, Y's "
    "rows ypitch bytes apart, Cb's and Cr's cpitch, width x height; its colours as "
    "video_show's. The processor's caches cleaned first." },
  { 0, "screen_on", "U", "U",
    "The screen on again (a laptop's lid opened: acpid)." },
  { 0, "brightness", "step:I", "I",
    "The backlight a step brighter (1) or dimmer (-1), 10% each (never under 5%): its level in percent. An error where displayd drives none (a laptop's brightness keys: acpid)." },
  { 0, "buffers", "window:I", "(count:I,pitch:I)",
    "Buffers for a window's content, which the display reads where it can show them as they are: "
    "count of them, each width x height 32-bit pixels (0xRRGGBB), rows pitch pixels apart. The "
    "same connection then carries them, shared messages, white. Drawn by the program, shown with "
    "show; a window's resize lets them go (asked again)." },
  { 0, "show", "((window:I,buffer:I,x:I),(y:I,width:I,height:I))", "U",
    "The window shows that buffer from now on; the rectangle is what changed since the buffer "
    "shown before (the whole window the first time). The answer comes once the display reads "
    "the other buffers no more: then they are the program's to draw in." },
  { 0, "layer", "((window:I,x:I,y:I),((width:I,height:I),((bwidth:I,bheight:I),(count:I,flags:I))))", "(layer:I,(count:I,pitch:I))",
    "A layer of the window: its rectangle x, y, width x height (of its content; 0 wide or high: "
    "hidden) shows a buffer of its own, bwidth x bheight, from an offset (layer_show): scrolling "
    "is the offset changed. Over the window's content and its video, in the order made. count "
    "buffers (1 or 2), 32-bit pixels, rows pitch pixels apart, then on the same connection, "
    "shared messages: white, or, flags 1 (its pixels' alpha read: 0xAARRGGBB, not premultiplied), "
    "transparent. Shown by the display where it can as they are; it goes with its window." },
  { 0, "layer_show", "((layer:I,buffer:I,(ox:I,oy:I)),((x:I,y:I),(width:I,height:I)))", "U",
    "The layer shows that buffer from (ox, oy) from now on; the rectangle (the buffer's "
    "coordinates) is what changed since the buffer shown before. The answer comes once the "
    "display reads only what it shows now: the other buffer, and the shown one's parts out of "
    "view, are the program's to draw in." },
  { 0, "layer_place", "((layer:I,x:I,y:I),(width:I,height:I))", "U",
    "The layer's rectangle in its window, from now on (within its buffer from its offset)." },
  { 0, "layer_drop", "layer:I", "U",
    "The layer gone, its buffers with it." },
  { 0, "animate", "((window:I,layer:I,ms:I),((x:I,y:I),(opacity:I,flags:I)))", "U",
    "The window (layer 0: its content's place on the screen, as move's) or one of its layers (its "
    "place in the window) goes to x, y (flags 1) and to that opacity, 0 to 255 (flags 2), in ms "
    "milliseconds (0: at once), eased, drawn by the display without the program: a slide, a "
    "fade. Another of the same replaces it from where it is. Answered at once." },
  { 0, "layer_view", "((layer:I,width:I),(height:I,filter:I))", "U",
    "The layer's view in its buffer, from its offset, width x height (0: its rectangle's size), "
    "scaled to its rectangle: filter 0 the nearest pixel (crisp: pixel art, an emulator's "
    "screen), 1 smooth. The display scales it where it can, else displayd does." },
  { 0, "keyframes", "((window:I,layer:I,delay:I),((iterations:I,direction:I,fill:I),((notify:I,((x:I,y:I,opacity:I),flags:I)),segments:L<((ms:I,x:I,y:I),((opacity:I,flags:I),(timing:I,(a:I,b:I),(c:I,d:I))))>)))", "U",
    "A CSS animation run by the display: the window (layer 0) or one of its layers goes through "
    "segments in turn, each ms long, ending at x, y (flags 1) and opacity (flags 2), its timing 0 "
    "linear, 1 cubic-bezier(a, b, c, d in thousandths), 2 steps(a; b: 0 jump-end, 1 jump-start, 2 "
    "jump-none, 3 jump-both), 3 ease, 4 ease-in, 5 ease-out, 6 ease-in-out; from the 0% values "
    "given (flags), else where it is. delay ms (negative: started that long ago); iterations in "
    "thousandths (0: infinite); direction 0 normal, 1 reverse, 2 alternate, 3 alternate-reverse; "
    "fill 0 none, 1 forwards, 2 backwards, 3 both; notify: an animation_ended event at its end. "
    "Another keyframes or animate for the same replaces it. Answered at once." },
  { 0, "present", "((window:I,show:I,(x:I,y:I,(width:I,height:I))),entries:L<((layer:I,kind:I,buffer:I),((ox:I,oy:I),((x:I,y:I),(width:I,height:I))))>)", "U",
    "A frame of the window at once: its layers' entries (kind 0: shows that buffer from (ox, oy), "
    "the rectangle what changed in it; kind 1: placed at x, y, width x height, 0 wide or high "
    "hidden) and, show 0 or more, the window's own buffer shown (the rectangle what changed; 0 wide or high: all of it). "
    "Applied together, the display's list written once: the answer once the display shows them "
    "(as show's and layer_show's). At most 32 entries." },
  { 0, "layer_kernel", "((layer:I,axis:I),weights:L<I>)", "U",
    "The layer's scaling filter along an axis (0 across, 1 down), in place of layer_view's: a "
    "symmetric kernel, 16 weights in 1/256ths, its values at 0, 1/8, 2/8 ... 15/8 of a source pixel "
    "from its centre (0 from 2 on). They need not add up to 256: a kernel narrower than a pixel "
    "leaves darker gaps between the pixels (an old screen's scanlines). layer_view sets both axes "
    "back to its filter. The display scales with it where it can, else displayd does." },
  { 1, "how", "window:I", "L<(what:S,how:S,why:S)>",
    "How the window and each of its layers are shown: by the display controller (an element, a plane, "
    "scaled by it) or composed by displayd, and why when displayd composes it." },
  { 1, "how_all", "viewer:I", "L<((window:I,title:S),items:L<(what:S,how:S,why:S)>)>",
    "how, for every window on the screen, bottom to top: through a viewer (screen_open)." },
  { 1, "backend", "U", "((name:S,can:L<S>),switches:L<S>)",
    "The display's backend: its name, what it does in hardware, and the switches (/etc/drivers) that "
    "change it." },
  { 1, "output", "U", "(driven:(width:I,height:I),(name:S,own:(width:I,height:I),hz:I))",
    "The screen: the mode it is driven at, and its own (from its EDID: its name, its size, its refresh "
    "in Hz); 0 x 0 where not known. A screen driven at another mode than its own shows a scaled, "
    "perhaps distorted, picture." },
  { 0, "set_size", "(width:I,height:I)", "U",
    "The screen's size changed while the session runs, its windows kept (moved inside it; a max"
    "imized or fullscreen window resized to it, its program told). From 800x600, a width multip"
    "le of 8, within the video memory; refused where the firmware or the output's mode fixes the size." },
  { 1, "workspaces", "U", "(current:I,count:I)",
    "The workspaces: the current one (from 0) and how many there are. Each window is on one; the c"
    "urrent one's are shown, the others' programs go on as covered windows'." },
  { 0, "set_workspace", "workspace:I", "U",
    "Workspace n (from 0) the current one: its windows shown, its focus back." },
  { 0, "set_workspaces", "count:I", "U",
    "How many workspaces (1 to 8); the windows on those gone moved to the last one left." },
  { 0, "popup", "((window:I,x:I,y:I),(width:I,height:I))", "I",
    "A window for a menu, a tooltip, a list that drops down: no frame, no place in the bar, never "
    "the focus (the keys go where they went). It belongs to the window given: above it, at x, y in "
    "its pixels, from its content's corner (anywhere on the screen), moving with it, as large, gone "
    "with it; window 0: to none, at x, y on the screen. Its number: then as a window's (attach, "
    "next_event, move, resize, destroy). Over it the pointer is told as place's windows are. A press "
    "in no window of the program is told to the topmost popup as well, and what follows until the "
    "button is let go (x, y outside it): a menu closes." },
  { 0, "window_frame", "(window:I,on:B)", "U",
    "A window's frame (its title bar, its border), or none: a program that draws its own (drag)." },
  { 0, "place", "(window:I,on:B)", "(x:I,y:I)",
    "Where the window's content is on the screen; and, on, a moved event from now on each time it "
    "changes. Such a window is told of the pointer whenever it is over it, focused or not, and of "
    "all it does while a button pressed in it is held, wherever it goes." },
  { 0, "pointer_image", "((window:I,x:I,y:I),((width:I,height:I),pixels:S))", "U",
    "The pointer over the window's content is this picture, x, y its hot spot: width x height (64 "
    "at most, 0: none) 32-bit little-endian pixels, 0xAARRGGBB, premultiplied, row after row. "
    "With the whole screen too. pointer goes back to a shape." },
  { 0, "raise", "(window:I,focus:B)", "U",
    "The window above the others and, focus, the keys to it: when the focused window is the "
    "caller's too, or none is. Else the keys stay with the program the user is in, and the "
    "window's tab in the bar is lit until it is chosen." },
  { 0, "drag", "(window:I,resize:B)", "U",
    "The user drags the window from where the pointer is (resize: its corner), as by its title or "
    "its grip: a press in a part of the window that the program draws as its title. Nothing if no "
    "button is held." },
  { 0, "seat", "(port:I,width:I,height:I)", "U",
    "A session in memory (displayd -m) shown by the displayd at that port, whose screen has that "
    "size: as a window that has all of it. The main displayd's gate asks it." },
  { 1, "sitter", "U", "I",
    "Who sits at the screen: a user's number; 0 if there is no graphical session, -1 while it asks "
    "who is there. For the microphone and the camera." },
  { 0, "lock", "U", "U",
    "The next key, or the pointer moved, finds the gate, which asks the password: the "
    "screensaver's. Nothing where the first user has none. From another user's desktop at the "
    "screen (its menu's Switch user): the gate at once." },
  { 0, "next_events", "(windows:L<I>,timeout_ms:I)",
    "(window:I,event:V(0:key=S,1:mouse=(x:I,y:I,buttons:I),2:close=U,3:tick=U,4:focus=B,5:wheel=I,"
    "6:key_up=S,7:resize=(width:I,height:I),8:scan=I,9:animation_ended=(layer:I,iterations:I),10:moved=(x:I,y:I),11:motion=(dx:I,dy:I,buttons:I)))",
    "next_event over several of the caller's windows (1 to 16), the first's queue first: whose "
    "event it is, and the event. A program with a second window (Gui's) waits on them all." },
  { 1, "physical", "U", "(width_mm:I,height_mm:I)",
    "The screen's picture size in millimetres, from its EDID (its first detailed timing, else its "
    "size in centimetres); 0 x 0 where not known (no EDID read here, a projector, a TV giving only "
    "its aspect ratio). With the session's size, its pixels' density: what text's size follows." },
  { 0, "keep_above", "(window:I,over:I)", "U",
    "Keep a window just above another of the caller's (over; 0: no more): raised with it, never "
    "under it; still focused, moved and closed as any (a tool window: an effect's controls above "
    "the program playing)." },
  { 0, "hold_pointer", "(window:I,on:B)", "U",
    "Hold the pointer for a window, the one with the keys (a game that looks round with the "
    "mouse): no arrow, and motion events, how far the mouse went, with no edge, in place of "
    "mouse's. Let go by on false, and whenever the window loses the keys (its focus event "
    "says so: ask again when they are back); Ctrl-Alt-Esc takes them." },
};

static void describe(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, PROTOCOL,
    "The display (displayd, in C): the graphical session, windows (their pixels "
    "shared with it, or copied, from another machine), their events.",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(ch, &w);
}

#define POPUP_MAX 8192

static struct window * owned(int ch, int id, int caller)
{
  struct window * w = find(id);
  if (!w) { reply_error(ch, "no such window"); return NULL; }
  if (w->owner != caller) { reply_error(ch, "not your window"); return NULL; }
  return w;
}

/* a window made, of ww x hh, its caller's: or NULL (answered) */
static struct window * new_window(int ch, int caller, int ww, int hh)
{
  int i;
  struct window * w;
  for (i = 0; i < nwin && win[i].used; i++) ;
  if (i == MAXWIN) { reply_error(ch, "too many windows"); return NULL; }
  if (i == nwin) nwin++;
  w = &win[i];
  memset(w, 0, sizeof *w);
  w->used = 1;
  w->id = next_id++;
  w->video = -1;
  w->copy_blk = -1;
  w->eb_blk = -1;
  w->buf_blk[0] = w->buf_blk[1] = -1;
  w->show_ch = -1;
  w->op = 255;
  w->owner = caller;
  w->w = ww; w->h = hh;
  w->waiting = -1;
  w->grouped = 0;
  w->parent = -1;
  w->above = -1;
  {
    int k = seat_of(caller);
    w->desk = k >= 0 ? MAXDESKS + k : cur_desk >= MAXDESKS ? home_desk : cur_desk;
  }
  w->drawn = 0;
  order[norder++] = i;
  return w;
}

/* a request (under the lock); deferred ones keep their channel */
static void handle(int ch, int caller, const char * msg, unsigned int len)
{
  wire_reader r;
  unsigned int n;
  const char * id;
  int kind;
  struct window * w;
  char title[64];

  wire_reader_init(&r, msg, len);
  id = wire_get_string(&r, &n);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n) &&
      wire_at_end(&r)) { describe(ch); return; }
  if (r.error || n != strlen(PROTOCOL) || memcmp(id, PROTOCOL, n)) {
    reply_error(ch, "protocol: displayd speaks " PROTOCOL);
    return;
  }
#define END() if (!wire_at_end(&r) || r.error) { reply_error(ch, "malformed request"); return; }
  kind = wire_get_int(&r);
  /* (another user's desktop is a window here, and nothing else) */
  /* (while another user, or the gate, has the screen, the first user's programs
     neither end the session, which would leave who is there at that user's
     text console, nor change the screen's size; the system's may: a power-off) */
  if (cur_desk >= MAXDESKS && (kind == 9 || kind == 53) && seat_of(caller) < 0) {
    struct mynos_identity id;
    if (mynos_user(MYNOS_USER_OF, caller, &id) < 0 || id.user != 0) { reply_error(ch, "denied: another user is at the screen"); return; }
  }
  /* (and a video layer of that window; and the gate, from its menu) */
  if (seat_of(caller) >= 0 && (kind < 0 || kind > 5) && kind != 31 && kind != 65) { reply_error(ch, "denied: another user's desktop has its window only"); return; }
  switch (kind) {
  case 63: {                                       /* seat */
    int port = (int)wire_get_int(&r), sw = (int)wire_get_int(&r), sh = (int)wire_get_int(&r);
    const char * why;
    END();
    if ((why = my_seat_begin(port, sw, sh))) reply_error(ch, why); else reply_unit(ch);
    break;
  }
  case 65:                                         /* lock */
    END();
    if (seat_of(caller) >= 0) {          /* (its Switch user: at once, if it is the one at the screen) */
      int k = seat_of(caller);
      reply_unit(ch);
      if (cur_desk == MAXDESKS + k) gate_open();
      break;
    }
    if (active && cur_desk < MAXDESKS) lock_due = has_password();
    reply_unit(ch);
    break;
  case 64: {                                       /* sitter */
    static int first = -1;
    END();
    if (first < 0 && active && cur_desk < MAXDESKS) first = getuid() ? (int)getuid() : mynos_firstUser();
    reply_int(ch, !active ? 0 : cur_desk == DESK_GATE ? -1 : cur_desk >= MAXDESKS ? seats[cur_desk - MAXDESKS].user
                  : first < 0 ? 0 : first);
    break;
  }
  case 66: {                                       /* next_events */
    /* the next event of any of the caller's windows listed: a program with
       a second window (Gui's) waits on them all, told whose it is */
    int ids[16], n = wire_get_int(&r), k, timeout;
    struct window * ws[16];
    if (n < 1 || n > 16) { reply_error(ch, "1 to 16 windows"); return; }
    for (k = 0; k < n; k++) ids[k] = wire_get_int(&r);
    timeout = wire_get_int(&r);
    END();
    for (k = 0; k < n; k++) {
      if (!(ws[k] = owned(ch, ids[k], caller))) return;
      if (ws[k]->waiting >= 0) { reply_error(ch, "already waiting"); return; }
    }
    for (k = 0; k < n; k++)
      if (ws[k]->qn > 0) {
        struct event e = ws[k]->q[ws[k]->qh];
        ws[k]->qh = (ws[k]->qh + 1) % MAXEV;
        ws[k]->qn--;
        reply_event_for(ch, ws[k]->id, &e);
        return;
      }
    if (timeout < 0) {                             /* a poll: tick at once */
      struct event e;
      memset(&e, 0, sizeof e);
      e.kind = EV_TICK;
      reply_event_for(ch, ws[0]->id, &e);
      return;
    }
    for (k = 0; k < n; k++) {
      ws[k]->waiting = ch;
      ws[k]->grouped = 1;
      ws[k]->deadline = timeout > 0 ? now_ms() + timeout : 0;
    }
    if (timeout > 0 && timeout < 100) fast_until = now_ms() + 2000;
    break;
  }
  case 0: {                                        /* info */
    wire_writer o;
    END();
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, W);
    wire_put_int(&o, H);
    send_reply(ch, &o);
    break;
  }
  case 1: {                                        /* create */
    int ww, hh;
    wire_get_cstring(&r, title, sizeof title);
    ww = wire_get_int(&r);
    hh = wire_get_int(&r);
    END();
    if (!active) {
      reply_error(ch, "no graphical session: start it with gui"); return;
    }
    if (seat_of(caller) >= 0 ? ww != W || hh != H : ww < 16 || hh < 16 || ww > WIN_MAX_W || hh > WIN_MAX_H) {
      reply_error(ch, "bad size"); return;
    }
    if (!(w = new_window(ch, caller, ww, hh))) return;
    /* a cascade from the top left */
    w->x = 40 + (w->id % 8) * 32;
    w->y = TOP + TT(w) + 24 + (w->id % 8) * 28;
    if (w->x + ww > W - 4) w->x = W - 4 - ww;
    if (w->y + hh > H - 4) w->y = H - 4 - hh;
    if (w->x < 1) w->x = 1;
    if (w->y < TOP + TT(w) + 1) w->y = TOP + TT(w) + 1;
    strcpy(w->title, title);
    reply_int(ch, w->id);
    break;
  }
  case 2: {                                        /* attach */
    mynos_msg_t * m = NULL;
    int wid = wire_get_int(&r), first;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    /* the pixels: the next message, shared */
    pthread_mutex_unlock(&lock);
    n = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    if ((int)n < 0 || !m) { reply_error(ch, "attach: no pixels"); return; }
    if (!(w = find(wid)) || m->size < (unsigned)(w->w * w->h * 4)) {
      mynos_freeMsg(&m);
      reply_error(ch, "attach: not the window's size");
      return;
    }
    if (w->msg) mynos_freeMsg(&w->msg);
    w->msg = m;
    buffers_free(w);
    w->pix = (unsigned int *)m->start;
    w->ps = w->w;
    take_copy(w);
    first = !w->drawn;
    w->drawn = 1; w->shown = w->desk == cur_desk;
    if (w->desk >= MAXDESKS) {           /* another user's desktop: the whole of its workspace */
      reply_unit(ch);
      w->x = w->y = 0;
      desk_fs[w->desk] = w - win;
      seat_ready(w->desk - MAXDESKS);
      break;
    }
    if (first) appear(w);                /* (before anything composes, the bar too: seen whole, gone, then fading in) */
    BAR_CHANGED();
    reply_unit(ch);
    /* a window on the whole screen keeps the keys: a new one, behind
       it, would take them unseen */
    if (w->shown && (fullscreen < 0 || !win[fullscreen].used)) set_focus(w - win);
    compose_window(w);
    break;
  }
  case 3: {                                        /* damage */
    int wid = wire_get_int(&r), x = wire_get_int(&r), y = wire_get_int(&r);
    int dw = wire_get_int(&r), dh = wire_get_int(&r);
    END();
    if (!(w = owned(ch, wid, caller))) return;
    /* the frame into displayd's copy, then the reply: the program may
       draw its next one at once (another processor) */
    copy_rect(w, x, y, dw, dh);
    if (w->clifted && w->pix) {          /* (its buffer on a plane: written back, nothing composed, mynos-tpsh) */
      int yy0 = y < 0 ? 0 : y, yy1 = y + dh > w->h ? w->h : y + dh;
      if (yy0 < yy1) dcache_clean(w->pix + (size_t)yy0 * w->ps, (size_t)(yy1 - yy0) * w->ps * 4);
      reply_unit(ch);
      break;
    }
    reply_unit(ch);
    if ((emode() || w->lifted) && w->eb && w->eb_sig) { /* (an element: its buffer only, the controller shows it) */
      int q = ZQ(w), e = ZE(q), ax = w->x + ZM(x > 0 ? x : 0, q) - e, ay = w->y + ZM(y > 0 ? y : 0, q) - e;
      eb_draw(w, ax, ay, w->x + ZM(x + dw, q) + 2 * e, w->y + ZM(y + dh, q) + 2 * e, 0);
      viewers_damage(ax, ay, w->x + ZM(x + dw, q) + 2 * e, w->y + ZM(y + dh, q) + 2 * e);
    } else compose_content(w, x, y, dw, dh);
    break;
  }
  case 4: {                                        /* next_event */
    int wid = wire_get_int(&r), timeout = wire_get_int(&r);
    END();
    if (!(w = owned(ch, wid, caller))) return;
    if (w->waiting >= 0) { reply_error(ch, "already waiting"); return; }
    if (w->qn > 0) {
      struct event e = w->q[w->qh];
      w->qh = (w->qh + 1) % MAXEV;
      w->qn--;
      reply_event(ch, &e);
    } else if (timeout < 0) {                      /* a poll: tick at once */
      struct event e;
      memset(&e, 0, sizeof e);
      e.kind = EV_TICK;
      reply_event(ch, &e);
    } else {
      w->waiting = ch;
      w->grouped = 0;
      w->deadline = timeout > 0 ? now_ms() + timeout : 0;
      if (timeout > 0 && timeout < 100) fast_until = now_ms() + 2000;
    }
    break;
  }
  case 5: {                                        /* destroy */
    int wid = wire_get_int(&r);
    END();
    if (!(w = owned(ch, wid, caller))) return;
    reply_unit(ch);
    wplanes_retry = 0;                   /* (its memory back: elements tried again at once) */
    if (w->video >= 0 && video_said < 12) {
      video_said++;
      mynos_log("displayd: window %d (a video's) destroyed by its owner, process %d (caller %d)\n", w->id, w->owner, caller);
    }
    remove_window(w - win);
    break;
  }
  case 6: {                                        /* set_title */
    int wid = wire_get_int(&r);
    wire_get_cstring(&r, title, sizeof title);
    END();
    if (!(w = owned(ch, wid, caller))) return;
    strcpy(w->title, title);
    reply_unit(ch);
    compose(w->x, w->y - TT(w), w->x + SW(w), w->y);
    BAR_CHANGED();
    break;
  }
  case 7: {                                        /* start */
    int ow, oh;
    END();
    /* (the screen's size as driven, where known and possible: not
       shrunk or enlarged by the controller; mynos-1fj6) */
    if (!active && output_mode(&ow, &oh) == 0 && !size_refused(ow, oh)) start_session(ow, oh);
    else start_session(1024, 768);
    if (!active && keys_running) reply_error(ch, "the last session has not ended yet: the console has its keys");
    else if (!active && pifb_late) reply_error(ch, "no screen: the Pi's firmware has none (was the display off at boot?)");
    else reply_unit(ch);
    break;
  }
  case 14: {                                       /* sizes */
    static const int usual[][2] = {
      { 800, 600 }, { 1024, 768 }, { 1152, 864 }, { 1280, 720 }, { 1280, 800 },
      { 1280, 960 }, { 1280, 1024 }, { 1360, 768 }, { 1440, 900 }, { 1600, 900 },
      { 1600, 1200 }, { 1680, 1050 }, { 1920, 1080 }, { 1920, 1200 }, { 2560, 1440 },
      { 2560, 1600 }, { 3840, 2160 } };
    int k, n = 0, ow, oh, extra = 0;
    wire_writer o;
    END();
    for (k = 0; k < (int)(sizeof usual / sizeof usual[0]); k++)
      if (!size_refused(usual[k][0], usual[k][1])) n++;
    /* (the screen's as driven, if not one of them: mynos-1fj6) */
    if (output_mode(&ow, &oh) == 0 && !size_refused(ow, oh)) {
      extra = 1;
      for (k = 0; k < (int)(sizeof usual / sizeof usual[0]); k++)
        if (usual[k][0] == ow && usual[k][1] == oh) extra = 0;
    }
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, n + extra);
    if (extra) { wire_put_int(&o, ow); wire_put_int(&o, oh); }
    for (k = 0; k < (int)(sizeof usual / sizeof usual[0]); k++)
      if (!size_refused(usual[k][0], usual[k][1])) {
        wire_put_int(&o, usual[k][0]);
        wire_put_int(&o, usual[k][1]);
      }
    send_reply(ch, &o);
    break;
  }
  case 15: {                                       /* raw_keys */
    int wid = wire_get_int(&r), on = wire_get_bool(&r);
    END();
    if (!(w = owned(ch, wid, caller))) return;
    w->raw_keys = on;
    reply_unit(ch);
    break;
  }
  case 13: {                                       /* start_at */
    int ww = wire_get_int(&r), hh = wire_get_int(&r);
    const char * why;
    END();
    if (active) { reply_unit(ch); break; }
    if ((why = size_refused(ww, hh))) { reply_error(ch, why); break; }
    start_session(ww, hh);
    if (!active && keys_running) reply_error(ch, "the last session has not ended yet: the console has its keys");
    else if (W != ww || H != hh) reply_error(ch, "no memory for the screen");
    else reply_unit(ch);
    break;
  }
  case 8:                                          /* wait_session */
    END();
    if (!active || nwaiters == 16) { tell_ended(ch); break; }
    waiters[nwaiters++] = ch;
    break;
  case 9: END(); end_session(); tell_ended(ch); break;      /* stop */
  case 11: {                                       /* resize */
    mynos_msg_t * m = NULL;
    int wid = wire_get_int(&r), ww = wire_get_int(&r), hh = wire_get_int(&r);
    int ox, oy, ow, oh, full;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    full = fullscreen >= 0 && w == &win[fullscreen];
    if (w->popup ? ww < 1 || hh < 1 || ww > POPUP_MAX || hh > POPUP_MAX :
        ww < 16 || hh < 16 || ww > (full ? W : WIN_MAX_W) || hh > (full ? H : WIN_MAX_H)) {
      reply_error(ch, "bad size"); return;
    }
    /* the pixels of the new size: the next message, shared */
    pthread_mutex_unlock(&lock);
    n = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    if ((int)n < 0 || !m) { reply_error(ch, "resize: no pixels"); return; }
    if (!(w = find(wid)) || m->size < (unsigned)(ww * hh * 4)) {
      mynos_freeMsg(&m);
      reply_error(ch, "resize: not that size");
      return;
    }
    ox = w->x; oy = w->y; ow = SW(w); oh = SH(w);
    if (w->msg) mynos_freeMsg(&w->msg);
    w->msg = m;
    buffers_free(w);
    w->pix = (unsigned int *)m->start;
    w->w = ww; w->h = hh;
    w->ps = w->w;                        /* (its rows: the new width's) */
    take_copy(w);
    /* on the screen whole: moved up and left if it grew past its edge */
    if (full) { w->x = 0; w->y = 0; }
    else if (!w->popup) {
      /* zoomed: as much as still fits */
      while (ZQ(w) > 4 && (SW(w) > W - 2 || SH(w) > H - TOP - TT(w) - 2)) w->zq = zoom_steps[zoom_step_of(ZQ(w)) - 1];
      if (w->x + SW(w) > W - 1) w->x = W - 1 - SW(w);
      if (w->y + SH(w) > H - 1) w->y = H - 1 - SH(w);
      if (w->x < 1) w->x = 1;
      if (w->y < TOP + TT(w) + 1) w->y = TOP + TT(w) + 1;
    }
    reply_unit(ch);
    compose(ox - 1, oy - TT(w) - 1, ox + ow + 5, oy + oh + 5);
    compose_window(w);
    BAR_CHANGED();
    break;
  }
  case 12: {                                       /* resizable */
    int wid = wire_get_int(&r), mw = wire_get_int(&r), mh = wire_get_int(&r);
    END();
    if (!(w = owned(ch, wid, caller))) return;
    w->resizable = mw > 0 && mh > 0;
    w->min_w = mw < 16 ? 16 : mw;
    w->min_h = mh < 16 ? 16 : mh;
    reply_unit(ch);
    compose_window(w);
    break;
  }
  case 16: {                                       /* screen_open */
    int i, input = wire_get_bool(&r);
    END();
    /* the keyboard and the mouse are a person's (mynos-ljp7): only to
       vncd, started by one, never to a program that would press Allow */
    if (input) {
      static const char * const drivers[] = { "vncd", NULL };
      char who[80], why[160];
      /* (a session in memory is seen by the vncd that we start, and by no
         other: its user's own) */
      if (mem_screen ? caller != the_vncd : mynos_notPersons(caller, drivers, who, sizeof who)) {
        if (mem_screen) snprintf(who, sizeof who, "a program that this displayd did not start");
        mynos_log("displayd: a viewer with input refused, from %s (process %d)\n", who, caller);
        snprintf(why, sizeof why, "denied: only vncd, started by a person, types and points; this is %s", who);
        reply_error(ch, why);
        return;
      }
    }
    for (i = 0; i < MAXVIEW && views[i].used; i++) ;
    if (i == MAXVIEW) { reply_error(ch, "too many viewers"); return; }
    memset(&views[i], 0, sizeof views[i]);
    views[i].used = 1;
    views[i].id = next_view++;
    views[i].owner = caller;
    views[i].input = input;
    views[i].all = 1;
    views[i].waiting = -1;
    mynos_log("displayd: a viewer of the screen%s (process %d)\n",
              input ? ", with input" : "", caller);
    reply_int(ch, views[i].id);
    BAR_CHANGED();
    break;
  }
  case 17: {                                       /* changes */
    struct viewer * v;
    int vid = wire_get_int(&r), timeout = wire_get_int(&r);
    END();
    if (!(v = viewer_owned(ch, vid, caller))) return;
    if (v->waiting >= 0) { reply_error(ch, "already waiting"); return; }
    v->waiting = ch;
    if (v->all || v->n > 0 || timeout < 0) reply_changes(v);
    else v->deadline = timeout > 0 ? now_ms() + timeout : 0;
    break;
  }
  case 18: {                                       /* frame */
    struct viewer * v;
    wire_writer o;
    int vid = wire_get_int(&r), x = wire_get_int(&r), y = wire_get_int(&r);
    int fw = wire_get_int(&r), fh = wire_get_int(&r), row;
    END();
    if (!(v = viewer_owned(ch, vid, caller))) return;
    if (!active) { reply_error(ch, "no graphical session"); return; }
    if (cur_desk >= MAXDESKS && cur_desk != DESK_GATE && x >= 0 && y >= 0 && fw > 0 && fh > 0 && x + fw <= W && y + fh <= H) {
      /* (another user is at the screen: black) */
      unsigned int * none = calloc((size_t)fw * fh, 4);
      if (!none) { reply_error(ch, "displayd: out of memory"); return; }
      wire_writer_init(&o);
      wire_reply_ok(&o);
      wire_put_string(&o, none, (unsigned)fw * fh * 4);
      free(none);
      send_reply(ch, &o);
      return;
    }
    if (x < 0 || y < 0 || fw <= 0 || fh <= 0 || x + fw > W || y + fh > H) {
      reply_error(ch, "not within the screen"); return;
    }
    wire_writer_init(&o);
    wire_reply_ok(&o);
    {
      unsigned int * rect = malloc((size_t)fw * fh * 4);
      if (!rect) { wire_writer_free(&o); reply_error(ch, "displayd: out of memory"); return; }
      for (row = 0; row < fh; row++)
        memcpy(rect + row * fw, back + (y + row) * W + x, (size_t)fw * 4);
      /* what the pointer covers, instead of it (not drawn while a
         window has the whole screen: nothing to take away) */
      if (v->own_pointer && !(fullscreen >= 0 && win[fullscreen].used && !win[fullscreen].pimg)) {
        int pr, pc;
        for (pr = 0; pr < drawn_h; pr++)
          for (pc = 0; pc < drawn_w; pc++) {
            int sx = drawn_x + pc, sy = drawn_y + pr;
            if (!drawn_at[pr][pc] || sx < x || sx >= x + fw || sy < y || sy >= y + fh)
              continue;
            rect[(sy - y) * fw + (sx - x)] = under[pr][pc];
          }
      }
      if (nlifted) lifted_fill(rect, x, y, fw, fh);
      /* a video's holes: the controller's picture there (its writeback,
         taken again at most every 30 ms: mynos-lm9z.11.3), not black */
      if (holes_live) {
        static unsigned int * cap;
        static unsigned long cap_phys;
        static int cap_w, cap_h, cap_ok;
        static long cap_ms = -1000;
        long t = now_ms();
        if (vl_has_capture() && (!cap || cap_w != W || cap_h != H)) {
          cap = mynos_dmaAlloc(((W * H * 4 + 4095) / 4096) | MYNOS_DMA_UNCACHED, &cap_phys);
          cap_w = W; cap_h = H; cap_ms = -1000;
        }
        if (cap && t - cap_ms >= 30) { cap_ok = vl_capture(cap_phys, W * 4) == 0; cap_ms = t; }
        if (nplanes) windows_fill(rect, x, y, fw, fh);
        if (!cap || !cap_ok) video_fill(rect, x, y, fw, fh);   /* (no writeback: converted here) */
        else
          for (row = 0; row < fh; row++) {
            unsigned int * d = rect + row * fw;
            const unsigned int * b = back + (y + row) * W + x, * c = cap + (y + row) * W + x;
            int col;
            for (col = 0; col < fw; col++) if (b[col] == HOLE || d[col] == HOLE) d[col] = c[col] & 0xFFFFFFu;
          }
      }
      wire_put_string(&o, rect, (unsigned)fw * fh * 4);
      free(rect);
    }
    send_reply(ch, &o);
    break;
  }
  case 19: {                                       /* inject_keys */
    struct viewer * v;
    unsigned int kn, i = 0;
    int vid = wire_get_int(&r);
    const unsigned char * k = (const unsigned char *)wire_get_string(&r, &kn);
    END();
    if (!(v = viewer_owned(ch, vid, caller))) return;
    if (!v->input) { reply_error(ch, "denied: a viewer without input"); return; }
    if (!active) { reply_error(ch, "no graphical session"); return; }
    /* (at the gate they may: who sees this screen from afar, by vncd, has to
       give the password after the screensaver too) */
    if (cur_desk >= MAXDESKS && cur_desk != DESK_GATE) { reply_error(ch, "denied: another user is at the screen"); return; }
    reply_unit(ch);
    while (i < kn) {
      int len = key_length(k + i, kn - i);
      if (deliver_key(k + i, len) == 1) break;
      i += len;
    }
    break;
  }
  case 20: {                                       /* inject_pointer */
    struct viewer * v;
    int vid = wire_get_int(&r), x = wire_get_int(&r), y = wire_get_int(&r);
    int buttons = wire_get_int(&r), wz = wire_get_int(&r);
    END();
    if (!(v = viewer_owned(ch, vid, caller))) return;
    if (!v->input) { reply_error(ch, "denied: a viewer without input"); return; }
    if (!active) { reply_error(ch, "no graphical session"); return; }
    /* (at the gate they may: who sees this screen from afar, by vncd, has to
       give the password after the screensaver too) */
    if (cur_desk >= MAXDESKS && cur_desk != DESK_GATE) { reply_error(ch, "denied: another user is at the screen"); return; }
    reply_unit(ch);
    pointer_to(x, y, buttons & 7);
    if (wz) wheel(-wz);                    /* (wheel() takes the PS/2 mouse's sign) */
    break;
  }
  case 21: {                                       /* screen_close */
    struct viewer * v;
    int vid = wire_get_int(&r);
    END();
    if (!(v = viewer_owned(ch, vid, caller))) return;
    reply_unit(ch);
    viewer_close(v);
    break;
  }
  case 22: {                                       /* own_pointer */
    struct viewer * v;
    wire_writer o;
    int k, vid = wire_get_int(&r);
    END();
    if (!(v = viewer_owned(ch, vid, caller))) return;
    v->own_pointer = 1;
    wire_writer_init(&o);
    wire_reply_ok(&o);
    /* the arrow, its hot spot in the top left corner (the columns before
       PHX are blank in it): a VNC client shows it whatever shape a window
       asks for (pointer), the protocol telling it no change of shape */
    wire_put_int(&o, PW - PHX);
    wire_put_int(&o, PH);
    wire_put_int(&o, PH);
    for (k = 0; k < PH; k++) wire_put_cstring(&o, pointer_shapes[0][k] + PHX);
    send_reply(ch, &o);
    break;
  }
  case 23: {                                       /* fullscreen */
    int wid = wire_get_int(&r), on = wire_get_bool(&r), slot;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    slot = (int)(w - win);
    if (w->drawn && !w->shown) {                   /* (on another workspace: its own) */
      int * fs = &desk_fs[w->desk];
      if (on && *fs != slot) {
        if (*fs >= 0 && win[*fs].used && win[*fs].desk == w->desk) { reply_error(ch, "another window has the whole screen"); return; }
        w->fx = w->x; w->fy = w->y; w->fw = w->w; w->fh = w->h;
        *fs = slot;
        w->x = 0; w->y = 0;
        w->fit = ZQ(w) > 4;
        if (!w->fit) post_resize(w, W, H);
      } else if (!on && *fs == slot) {
        *fs = -1;
        w->x = w->fx; w->y = w->fy;
        if (!w->fit) post_resize(w, w->fw, w->fh);
        w->fit = 0;
      }
      reply_unit(ch);
      break;
    }
    if (on && fullscreen != slot) {
      if (fullscreen >= 0) { reply_error(ch, "another window has the whole screen"); return; }
      w->fx = w->x; w->fy = w->y; w->fw = w->w; w->fh = w->h;
      fullscreen = slot;
      w->x = 0; w->y = 0;
      set_focus(slot);
      menu_open = volume_open = net_open = 0;
      if (bat_open == 1) bat_open = 0;           /* (the warning stays) */
      /* zoomed: its size kept, as large as fits (no resize); else the
         screen's size */
      w->fit = ZQ(w) > 4;
      if (!w->fit) post_resize(w, W, H);
    } else if (!on && fullscreen == slot) {
      fullscreen = -1;
      w->x = w->fx; w->y = w->fy;
      if (!w->fit) post_resize(w, w->fw, w->fh);
      w->fit = 0;
    }
    reply_unit(ch);
    compose(0, 0, W, H);
    break;
  }
  case 25: {                                       /* remote_calls */
    int on = wire_get_bool(&r), k, had = -1, free_k = -1;
    END();
    for (k = 0; k < MAXIPC; k++) {
      if (ipc_pids[k] == caller) had = k;
      else if (ipc_pids[k] <= 0 && free_k < 0) free_k = k;
    }
    if (on && had < 0) {
      if (free_k < 0) { reply_error(ch, "too many callers"); return; }
      ipc_pids[free_k] = caller;
    } else if (!on && had >= 0) ipc_pids[had] = 0;
    reply_unit(ch);
    compose(0, 0, W, H);
    break;
  }
  case 26: {                                       /* attach_copy */
    int wid = wire_get_int(&r), first;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    copy_free(w);
    if (!(w->copy = copy_get(w->w, w->h, &w->copy_blk, &w->copy_phys, &w->cs))) { reply_error(ch, "out of memory"); return; }
    memset(w->copy, 0xFF, (size_t)w->cs * w->h * 4);
    if (w->msg) mynos_freeMsg(&w->msg);
    w->pix = NULL;
    first = !w->drawn;
    w->drawn = 1; w->shown = w->desk == cur_desk;
    if (first) appear(w);                /* (before anything composes, the bar too: seen whole, gone, then fading in) */
    BAR_CHANGED();
    reply_unit(ch);
    if (w->shown && (fullscreen < 0 || !win[fullscreen].used)) set_focus(w - win);
    compose_window(w);
    break;
  }
  case 27: {                                       /* put */
    int wid = wire_get_int(&r), k, nt = (int)wire_get_int(&r);
    int x0 = 1 << 30, y0 = 1 << 30, x1 = -1, y1 = -1;
    if (!(w = find(wid))) { reply_error(ch, "no such window"); return; }
    if (w->owner != caller) { reply_error(ch, "not your window"); return; }
    if (w->pix || !w->copy) { reply_error(ch, "put: not an attach_copy window"); return; }
    for (k = 0; k < nt && !r.error; k++) {
      int tx = wire_get_int(&r), ty = wire_get_int(&r);
      int tw = wire_get_int(&r), th = wire_get_int(&r), row;
      unsigned int n;
      const unsigned char * px = (const unsigned char *)wire_get_string(&r, &n);
      if (r.error) break;
      if (tx < 0 || ty < 0 || tw <= 0 || th <= 0 || tx + tw > w->w || ty + th > w->h
          || n != (unsigned)(tw * th * 4)) {
        reply_error(ch, "put: a rectangle outside the window, or not its size");
        return;
      }
      for (row = 0; row < th; row++)
        copy_row(w, w->copy + (ty + row) * w->cs + tx, (const unsigned int *)(px + (size_t)row * tw * 4), tw);
      if (tx < x0) x0 = tx;
      if (ty < y0) y0 = ty;
      if (tx + tw > x1) x1 = tx + tw;
      if (ty + th > y1) y1 = ty + th;
    }
    END();
    reply_unit(ch);
    if (x1 > x0) compose_content(w, x0, y0, x1 - x0, y1 - y0);
    break;
  }
  case 28: {                                       /* resize_copy */
    int wid = wire_get_int(&r), ww = wire_get_int(&r), hh = wire_get_int(&r);
    int ox, oy, ow, oh, full;
    unsigned int * c;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    if (w->pix) { reply_error(ch, "resize_copy: not an attach_copy window"); return; }
    full = fullscreen >= 0 && w == &win[fullscreen];
    if (ww < 16 || hh < 16 || ww > (full ? W : WIN_MAX_W) || hh > (full ? H : WIN_MAX_H)) {
      reply_error(ch, "bad size"); return;
    }
    {
      int blk, cs;
      unsigned long phys;
      if (!(c = copy_get(ww, hh, &blk, &phys, &cs))) { reply_error(ch, "out of memory"); return; }
      memset(c, 0xFF, (size_t)cs * hh * 4);
      copy_free(w);
      w->copy = c; w->copy_blk = blk; w->copy_phys = phys; w->cs = cs;
    }
    ox = w->x; oy = w->y; ow = SW(w); oh = SH(w);
    w->w = ww; w->h = hh;
    if (full) { w->x = 0; w->y = 0; }
    else {
      /* zoomed: as much as still fits */
      while (ZQ(w) > 4 && (SW(w) > W - 2 || SH(w) > H - TOP - TT(w) - 2)) w->zq = zoom_steps[zoom_step_of(ZQ(w)) - 1];
      if (w->x + SW(w) > W - 1) w->x = W - 1 - SW(w);
      if (w->y + SH(w) > H - 1) w->y = H - 1 - SH(w);
      if (w->x < 1) w->x = 1;
      if (w->y < TOP + TT(w) + 1) w->y = TOP + TT(w) + 1;
    }
    reply_unit(ch);
    compose(ox - 1, oy - TT(w) - 1, ox + ow + 5, oy + oh + 5);
    compose_window(w);
    BAR_CHANGED();
    break;
  }
  case 29: {                                       /* wait_idle */
    int s = wire_get_int(&r);
    END();
    if (s < 1) { reply_error(ch, "wait_idle: from 1 second"); return; }
    idle_answer(0);                      /* the one that waited before */
    idle_waiter = ch;
    idle_for = s;
    if (!active) idle_answer(0);
    break;
  }
  case 31: {                                       /* video_layer */
    int wid = wire_get_int(&r), x = wire_get_int(&r), y = wire_get_int(&r);
    int vw = wire_get_int(&r), vh = wire_get_int(&r), i, had;
    struct vlayer * v;
    END();
    /* (said before the window is looked at: a program may ask first,
       with no window yet, and open none where there are no layers) */
    if (vw > 0 && !vl_ready() && !(my_seat.on && my_seat.layers)) { reply_error(ch, "no video layers here (no display controller for them)"); return; }
    if (!(w = owned(ch, wid, caller))) return;
    if (vw > 0 && vh > 0 && !vl_ready() && w->video < 0) {   /* (the main displayd's, one for a desktop) */
      long token;
      int now[8] = { 0 };
      for (i = 0; i < VL_LAYERS; i++) if (vls[i].used) { reply_error(ch, "no video layer free"); return; }
      v = &vls[0];
      v->x = x; v->y = y; v->w = vw; v->h = vh;
      far_place(v, w, now);
      if ((token = far_layer(now[1], now[2], now[3], now[4])) <= 0) { reply_error(ch, main_why[0] ? main_why : "no video layer"); return; }
      v->used = v->far = 1; v->window = w->id; v->token = (int)token; v->slot = 0; v->pools_given = 0;
      memcpy(v->set, now, sizeof now);
      w->video = 0;
      reply_int(ch, v->token);
      compose_window(w);
      break;
    }
    if (vw <= 0 || vh <= 0) {
      if (w->video >= 0) { video_drop(w->video, "its window asked (a 0 size)"); compose_window(w); }
      reply_int(ch, 0);
      break;
    }
    had = w->video >= 0;
    if (!had) {
      for (i = 0; i < VL_LAYERS && vls[i].used; i++) ;
      if (i == VL_LAYERS) { reply_error(ch, "no video layer free"); return; }
      vls[i].used = 1;
      vls[i].window = w->id;
      vls[i].token = next_token = next_token * 1103515245 + 12345 + (int)now_ms();
      vls[i].token &= 0x7FFFFFFF;
      vls[i].slot = -1;
      vls[i].pools_given = 0;
      memset(vls[i].set, 0, sizeof vls[i].set);
      w->video = i;
      if (video_said < 12) { video_said++; mynos_log("displayd: video layer %d for window %d\n", i, w->id); }
    }
    v = &vls[w->video];
    if (w->desk >= MAXDESKS && had) {   /* (another user's desktop: with its picture, whose damage follows) */
      v->x = x; v->y = y; v->w = vw; v->h = vh;
      reply_int(ch, v->token);
      break;
    }
    {                                  /* where it was too: its holes gone */
      int q = ZQ(w), ox = v->x, oy = v->y, ow = v->w, oh = v->h;
      v->x = x; v->y = y; v->w = vw; v->h = vh;
      reply_int(ch, v->token);
      if (ow > 0 && oh > 0) compose(w->x + ZM(ox, q), w->y + ZM(oy, q), w->x + ZM(ox + ow, q) + ZE(q), w->y + ZM(oy + oh, q) + ZE(q));
    }
    compose_window(w);
    break;
  }
  case 32: {                                       /* video_frames */
    int token = wire_get_int(&r), pw = wire_get_int(&r), ph = wire_get_int(&r);
    int slots = wire_get_int(&r), pitch;
    unsigned long frame, need;
    struct vlayer * v;
    wire_writer o;
    END();
    if (!(v = video_by_token(token))) { reply_error(ch, "video_frames: no such layer"); return; }
    if (pw < 16 || ph < 16 || pw > 1920 || ph > 1088 || slots < 2 || slots > VL_SLOTS_MAX) {
      reply_error(ch, "video_frames: 16x16 to 1920x1088, 2 to 4 pictures");
      return;
    }
    pw &= ~1; ph &= ~1;
    pitch = vl_layout() == VL_YUYV ? (pw * 2 + 63) & ~63 : (pw + 63) & ~63;
    /* (NV12: Cb and Cr from the next 4 KB, Intel's planes' rule; YUYV:
       one plane, two bytes a pixel) */
    frame = vl_layout() == VL_NV12 ? ((((unsigned long)pitch * ph + 4095) & ~4095UL) + (unsigned long)pitch * ph / 2 + 4095) & ~4095UL
          : vl_layout() == VL_YUYV ? ((unsigned long)pitch * ph + 4095) & ~4095UL
                                   : ((unsigned long)pitch * ph * 3 / 2 + 4095) & ~4095UL;
    need = frame * slots;
    if (!v->frames || need > v->bytes) {
      /* (the video's size, kept for the next: 12 MB for any video's was
         too much at once on a Pi 400, its second layer refused; a larger
         video's: another, the smaller one kept, the maker may still map
         it. Uncached here: displayd's own writes, the zeros below, must
         not reach the memory later, over the pictures written meanwhile) */
      unsigned long phys;
      unsigned char * m = mynos_dmaAlloc((int)(need / 4096) | MYNOS_DMA_UNCACHED, &phys);
      if (m) { v->frames = m; v->phys = phys; v->bytes = need; }
      if (m && vl_into_screen()) gvl_memory(phys, need);
      else mynos_log("displayd: video_frames: no %lu bytes of DMA memory\n", need);
    }
    if (!v->frames || need > v->bytes) { reply_error(ch, "video_frames: no memory for the pictures"); return; }
    if (vl_into_screen()) gvl_memory(v->phys, v->bytes);   /* (the GPU reads them: imported once, gpuc.c) */
    memset(v->frames, 0, need);
    v->pw = pw; v->ph = ph; v->pitch = pitch; v->frame = frame; v->slots = slots;
    v->slot = -1;
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, pitch);
    wire_put_int(&o, (long long)frame);
    wire_put_int(&o, vl_layout());
    if (!o.error) mynos_send(ch, o.buf, o.len, 0);
    wire_writer_free(&o);
    mynos_send(ch, v->frames, (unsigned int)need, MYNOS_IPC_SHARED);
    mynos_freeChannel(ch);
    break;
  }
  case 34: {                                       /* video_pool */
    int token = wire_get_int(&r), k;
    long long bytes = wire_get_int(&r);
    struct vlayer * v;
    unsigned long need;
    wire_writer o;
    END();
    if (!(v = video_by_token(token))) { reply_error(ch, "video_pool: no such layer"); return; }
    if (vl_layout() != VL_I420) { reply_error(ch, "video_pool: not in this layout"); return; }
    if (bytes < 65536 || bytes > (16LL << 20) || v->pools_given >= VL_POOLS) {
      reply_error(ch, "video_pool: 64 KB to 16 MB, 4 a video");
      return;
    }
    need = ((unsigned long)bytes + 4095) & ~4095UL;
    k = v->pools_given;
    if (!v->pool[k] || v->pool_bytes[k] < need) {   /* (a smaller one kept: still mapped, maybe) */
      unsigned long phys;
      unsigned char * m = mynos_dmaAlloc((int)(need / 4096) | MYNOS_DMA_UNCACHED, &phys);
      if (!m) { reply_error(ch, "video_pool: no memory"); return; }
      v->pool[k] = m; v->pool_phys[k] = phys; v->pool_bytes[k] = need;
    }
    if (vl_into_screen()) gvl_memory(v->pool_phys[k], v->pool_bytes[k]);
    memset(v->pool[k], 0, need);
    v->pools_given++;
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, k);
    if (!o.error) mynos_send(ch, o.buf, o.len, 0);
    wire_writer_free(&o);
    mynos_send(ch, v->pool[k], (unsigned int)need, MYNOS_IPC_SHARED);
    mynos_freeChannel(ch);
    break;
  }
  case 35: {                                       /* video_show_at */
    int token = wire_get_int(&r), k = wire_get_int(&r);
    long long y = wire_get_int(&r), cb = wire_get_int(&r), cr = wire_get_int(&r);
    int yp = wire_get_int(&r), cp = wire_get_int(&r), pw = wire_get_int(&r), ph = wire_get_int(&r);
    int colours = wire_get_int(&r);
    struct vlayer * v;
    struct window * vw;
    unsigned long b;
    END();
    if (!(v = video_by_token(token))) { reply_error(ch, "video_show_at: no such layer"); return; }
    if (!vl_ready()) { reply_error(ch, "video_show: no video layers now"); return; }
    if (k < 0 || k >= v->pools_given || !v->pool[k]) { reply_error(ch, "video_show_at: no such pool"); return; }
    b = v->pool_bytes[k];
    if (pw < 16 || ph < 16 || pw > 4096 || ph > 4096 || yp < pw || cp < pw / 2 || y < 0 || cb < 0 || cr < 0 ||
        (unsigned long)y + (unsigned long)yp * ph > b || (unsigned long)cb + (unsigned long)cp * (ph / 2) > b ||
        (unsigned long)cr + (unsigned long)cp * (ph / 2) > b) {
      reply_error(ch, "video_show_at: the picture is not in the pool");
      return;
    }
    reply_unit(ch);
    v->at.plane[0] = v->pool_phys[k] + (unsigned long)y;
    v->at.plane[1] = v->pool_phys[k] + (unsigned long)cb;
    v->at.plane[2] = v->pool_phys[k] + (unsigned long)cr;
    v->at.pitch[0] = yp; v->at.pitch[1] = v->at.pitch[2] = cp;
    v->at.width = pw & ~1; v->at.height = ph & ~1;
    v->colours = colours >= 0 && colours < 6 ? colours : 0;
    v->at.colours = v->colours;
    v->at_seq++;
    if (v->slot < 0 && (vw = find(v->window))) {     /* the first: the holes now */
      v->slot = VL_AT;
      holes_live = 1;
      compose_window(vw);
    } else {
      v->slot = VL_AT;
      video_sync();
    }
    video_seen(v);
    break;
  }
  case 33: {                                       /* video_show */
    int token = wire_get_int(&r), slot = wire_get_int(&r), colours = wire_get_int(&r);
    struct vlayer * v;
    struct window * vw;
    END();
    if (!(v = video_by_token(token)) || !v->frames || !v->pw) {
      if (video_said < 12) {
        video_said++;
        mynos_log("displayd: video_show refused: %s\n", !v ? "no layer with its token" : !v->frames ? "no pictures' memory" : "no pictures' size");
      }
      reply_error(ch, "video_show: no such layer, or no pictures");
      return;
    }
    /* (the controller's layers gone: its check failed: the pictures' maker
       back to its ring, as for a layer gone) */
    if (!vl_ready()) { reply_error(ch, "video_show: no video layers now"); return; }
    if (slot < 0 || slot >= v->slots) { reply_error(ch, "video_show: no such picture"); return; }
    reply_unit(ch);
    v->colours = colours >= 0 && colours < 6 ? colours : 0;
    if (v->slot < 0 && (vw = find(v->window))) {     /* the first: the holes now */
      v->slot = slot;
      holes_live = 1;
      compose_window(vw);
    } else {
      v->slot = slot;
      video_sync();
    }
    video_seen(v);
    break;
  }
  case 30:                                         /* screen_off */
    END();
    if (!active) { reply_error(ch, "no graphical session"); return; }
    reply_unit(ch);
    set_dark(1);
    break;
  case 37: {                                       /* brightness */
    int step = wire_get_int(&r), pc;
    END();
    if ((pc = igfx_backlight(step > 0 ? 1 : step < 0 ? -1 : 0)) < 0) { reply_error(ch, "no backlight driven by displayd"); return; }
    reply_int(ch, pc);
    break;
  }
  case 38: {                                       /* buffers */
    int wid = wire_get_int(&r), k, bp, pages;
    wire_writer o;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    buffers_free(w);
    bp = (w->w + 15) & ~15;              /* (64-byte rows: what display controllers read) */
    pages = (bp * w->h * 4 + 4095) / 4096;
    for (k = 0; k < 2; k++) {
      if (!(w->buf[k] = buf_get(pages, &w->buf_blk[k], &w->buf_phys[k]))) {
        w->nbuf = k;
        buffers_free(w);
        reply_error(ch, "buffers: no memory for them");
        return;
      }
      memset(w->buf[k], 0xFF, (size_t)bp * w->h * 4);
    }
    w->nbuf = 2; w->bufp = bp; w->buf_shown = -1;
    for (k = 0; k < 2; k++) { w->due[k][0] = 0; w->due[k][1] = w->h; }   /* (all of each, at its first show) */
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, 2);
    wire_put_int(&o, bp);
    if (!o.error) mynos_send(ch, o.buf, o.len, 0);
    wire_writer_free(&o);
    for (k = 0; k < 2; k++) mynos_send(ch, w->buf[k], (unsigned int)((size_t)bp * w->h * 4), MYNOS_IPC_SHARED);
    mynos_freeChannel(ch);
    break;
  }
  case 39: {                                       /* show */
    int wid = wire_get_int(&r), k = wire_get_int(&r), x = wire_get_int(&r);
    int y = wire_get_int(&r), dw = wire_get_int(&r), dh = wire_get_int(&r);
    END();
    if (!(w = owned(ch, wid, caller))) return;
    if (k < 0 || k >= w->nbuf) { reply_error(ch, "show: no such buffer"); return; }
    if (w->show_ch >= 0) { reply_error(ch, "show: the one before not answered yet"); return; }
    /* read where it is from now on: no copy of displayd's (the other
       buffer the program's) */
    w->pix = w->buf[k]; w->ps = w->bufp; w->buf_shown = k;
    if (w->copy) copy_free(w);
    if (vl_has_shown() || w->clifted) buf_clean(w, k, y, dh);
    if (w->clifted && w->shown) {        /* (its content on a plane: that plane on this buffer, mynos-tpsh) */
      reply_unit(ch);
      video_sync();
      break;
    }
    if (!w->drawn) {                     /* (its first: as attach) */
      w->drawn = 1; w->shown = w->desk == cur_desk;
      appear(w);
      BAR_CHANGED();
      if (w->shown && (fullscreen < 0 || !win[fullscreen].used)) set_focus(w - win);
      reply_unit(ch);
      compose_window(w);
      break;
    }
    if ((emode() || w->lifted) && w->eb && w->eb_sig) {
      int kz = ZQ(w), ax = w->x + ZM(x > 0 ? x : 0, kz) - ZE(kz), ay = w->y + ZM(y > 0 ? y : 0, kz) - ZE(kz);
      video_sync();                      /* (its content's element: this buffer) */
      buf_clean_rest(w);
      if (shows_stalled) {               /* (shown again: no longer stalled?) */
        unsigned int asked, now = vl_shown(&asked);
        if (now == asked) shows_stalled = 0;
      }
      if (w->celem) {
        /* the answer once the controller shows it: until then it reads
           the other one */
        unsigned int asked;
        vl_shown(&asked);
        w->show_ch = ch; w->show_seq = asked; w->show_until = now_ms() + (shows_stalled ? 16 : 100);
        shows_out++;
        pthread_cond_signal(&shows_wake);
      } else {
        reply_unit(ch);
        eb_draw(w, ax, ay, w->x + ZM((x + dw), kz) + 2 * ZE(kz), w->y + ZM((y + dh), kz) + 2 * ZE(kz), 0);
      }
      viewers_damage(ax, ay, w->x + ZM((x + dw), kz) + 2 * ZE(kz), w->y + ZM((y + dh), kz) + 2 * ZE(kz));
    } else {
      reply_unit(ch);                    /* (the other buffer no longer read) */
      compose_content(w, x, y, dw, dh);
    }
    break;
  }
  case 40: {                                       /* layer */
    int wid = wire_get_int(&r), lx = wire_get_int(&r), ly = wire_get_int(&r);
    int lw = wire_get_int(&r), lh = wire_get_int(&r), bw = wire_get_int(&r), bh = wire_get_int(&r);
    int count = wire_get_int(&r), flags = wire_get_int(&r), i, k, pitch, pages;
    struct dlayer * l = NULL;
    wire_writer o;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    /* (its rectangle may be larger than its buffer: shown scaled, its
       view set by layer_view before layer_show) */
    if (lw < 0 || lh < 0 || bw < 1 || bh < 1 || bw > 8192 || bh > 32768 || lw > 8192 || lh > 8192 ||
        count < 1 || count > 2) { reply_error(ch, "layer: bad size or count"); return; }
    pitch = (bw + 15) & ~15;             /* (64-byte rows: what display controllers read) */
    if ((long long)pitch * bh * 4 > 16LL << 20) { reply_error(ch, "layer: a buffer of more than 16 MB"); return; }
    for (i = 0; i < nlay && !l; i++) if (!lay[i].used) l = &lay[i];
    if (!l && nlay < MAXLAYERS) l = &lay[nlay++];
    if (!l) { reply_error(ch, "layer: too many layers"); return; }
    memset(l, 0, sizeof *l);
    pages = (int)(((long long)pitch * bh * 4 + 4095) / 4096);
    l->blk[0] = l->blk[1] = -1;
    for (k = 0; k < count; k++)
      if (!(l->buf[k] = buf_get(pages, &l->blk[k], &l->phys[k]))) {
        for (i = 0; i < k; i++) dma_put(l->blk[i]);
        memset(l, 0, sizeof *l);
        reply_error(ch, "layer: no memory for its buffers");
        return;
      }
    l->used = 1; l->id = next_layer_id++; l->win = (int)(w - win);
    l->x = lx; l->y = ly; l->w = lw; l->h = lh; l->bw = bw; l->bh = bh; l->pitch = pitch; l->n = count;
    l->alpha = flags & 1; l->shown = -1; l->show_ch = -1; l->op = 255;
    for (k = 0; k < 2; k++) l->due[k][1] = bh;   /* (all of each, at its first show, whatever it says) */
    for (k = 0; k < count; k++) memset(l->buf[k], l->alpha ? 0 : 0xFF, (size_t)pitch * bh * 4);
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, l->id);
    wire_put_int(&o, count);
    wire_put_int(&o, pitch);
    if (!o.error) mynos_send(ch, o.buf, o.len, 0);
    wire_writer_free(&o);
    for (k = 0; k < count; k++) mynos_send(ch, l->buf[k], (unsigned int)((size_t)pitch * bh * 4), MYNOS_IPC_SHARED);
    mynos_freeChannel(ch);
    break;
  }
  case 41: case 42: case 43: case 45: case 48: {    /* layer_show, layer_place, layer_drop, layer_view, layer_kernel */
    int lid = wire_get_int(&r), k = 0, ox = 0, oy = 0, x = 0, y = 0, dw = 0, dh = 0, i;
    int kaxis = 0, kn = 0, kw[16];
    int px0, py0, px1, py1, had;
    struct dlayer * l = NULL;
    int op = kind;
    if (op == 41) { k = wire_get_int(&r); ox = wire_get_int(&r); oy = wire_get_int(&r); }
    if (op == 41 || op == 42) { x = wire_get_int(&r); y = wire_get_int(&r); dw = wire_get_int(&r); dh = wire_get_int(&r); }
    if (op == 45) { dw = wire_get_int(&r); dh = wire_get_int(&r); k = wire_get_int(&r); }
    if (op == 48) {
      kaxis = wire_get_int(&r); kn = wire_get_int(&r);
      for (i = 0; i < kn; i++) { int v = wire_get_int(&r); if (i < 16) kw[i] = v; }
    }
    END();
    for (i = 0; i < nlay && !l; i++) if (lay[i].used && lay[i].id == lid) l = &lay[i];
    if (!l) { reply_error(ch, "no such layer"); return; }
    if (!(w = owned(ch, win[l->win].id, caller))) return;
    /* (the rectangle it covered: drawn again where it no longer is) */
    had = l->shown >= 0 && layer_clip(l, w, &px0, &py0, &px1, &py1);
    if (op == 43) {
      layer_free(l);
      reply_unit(ch);
    } else if (op == 45) {                         /* view: its size in the buffer, scaled */
      int vw = dw ? dw : l->w, vh = dh ? dh : l->h;
      if (dw < 0 || dh < 0 || l->ox + vw > l->bw || l->oy + vh > l->bh) {
        reply_error(ch, "layer_view: larger than its buffer from its offset"); return;
      }
      l->vw = dw; l->vh = dh; l->smooth = k & 1; l->gstale = 1;
      l->has_kern[0] = l->has_kern[1] = 0;         /* (its filter on both axes again) */
      k = 0;
      reply_unit(ch);
    } else if (op == 48) {                         /* a kernel along an axis (mynos-zkyj) */
      if (kaxis < 0 || kaxis > 1 || kn != 16) { reply_error(ch, "layer_kernel: an axis 0 or 1 and 16 weights"); return; }
      for (i = 0; i < 16; i++) l->kern[kaxis][i] = kw[i] < -1024 ? -1024 : kw[i] > 1024 ? 1024 : kw[i];
      l->gstale = 1;
      l->has_kern[kaxis] = 1;
      k = 0;
      reply_unit(ch);
    } else if (op == 42) {                         /* place */
      if (dw < 0 || dh < 0 || (!l->vw && l->ox + dw > l->bw) || (!l->vh && l->oy + dh > l->bh)) {
        reply_error(ch, "layer_place: larger than its buffer from its offset"); return;
      }
      l->x = x; l->y = y; l->w = dw; l->h = dh;
      reply_unit(ch);
    } else {                                       /* show */
      int sy0, sy1;
      if (k < 0 || k >= l->n) { reply_error(ch, "layer_show: no such buffer"); return; }
      if (ox < 0 || oy < 0 || ox + LVW(l) > l->bw || oy + LVH(l) > l->bh) {
        reply_error(ch, "layer_show: its offset out of its buffer"); return;
      }
      if (l->show_ch >= 0) { reply_error(ch, "layer_show: the one before not answered yet"); return; }
      /* (written back from the caches: the rows changed now and, with two
         buffers, those changed for the one shown before) */
      sy0 = sy1 = 0;
      if (vl_has_shown() || w->clifted) rows_due(l->due, l->n, k, y, dw > 0 && dh > 0 ? y + dh : y, l->bh, &sy0, &sy1);
      if (sy0 < sy1)
        dcache_clean(l->buf[k] + (size_t)sy0 * l->pitch, (size_t)(sy1 - sy0) * l->pitch * 4);
      l->shown = k; l->ox = ox; l->oy = oy; l->gstale = 1;
    }
    /* then the screen: the controller's elements told; what displayd
       draws, drawn where it was and where it is */
    {
      int kz = ZQ(w), nx0, ny0, nx1, ny1, now = op != 43 && l->shown >= 0 && layer_clip(l, w, &nx0, &ny0, &nx1, &ny1);
      int ax0 = had ? px0 : nx0, ay0 = had ? py0 : ny0, ax1 = had ? px1 : nx1, ay1 = had ? py1 : ny1;
      if (now && had) {
        if (nx0 < ax0) ax0 = nx0;
        if (ny0 < ay0) ay0 = ny0;
        if (nx1 > ax1) ax1 = nx1;
        if (ny1 > ay1) ay1 = ny1;
      }
      if (!w->shown || (!had && !now)) {
        if (op == 41) reply_unit(ch);
        break;
      }
      if (w->clifted) {                  /* (its layers on planes: as they are now, mynos-tpsh) */
        if (op == 41) reply_unit(ch);
        video_sync();
        break;
      }
      if ((emode() || w->lifted) && w->eb && w->eb_sig) {
        int was_elem = l->elem;
        video_sync();
        if (op == 42 && was_elem && l->elem) ;  /* (an element moved: the controller's, nothing drawn) */
        else if (op == 41 && l->elem && l->n == 1) reply_unit(ch);   /* (one buffer: nothing to wait for, nothing to draw) */
        else if (op == 41 && l->elem) {  /* (the answer once the controller shows it) */
          unsigned int asked;
          vl_shown(&asked);
          l->show_ch = ch; l->show_seq = asked; l->show_until = now_ms() + (shows_stalled ? 16 : 100);
          shows_out++;
          pthread_cond_signal(&shows_wake);
        } else {
          if (op == 41) reply_unit(ch);
          eb_draw(w, w->x + ZM(ax0, kz) - ZE(kz), w->y + ZM(ay0, kz) - ZE(kz), w->x + ZM(ax1, kz) + 2 * ZE(kz), w->y + ZM(ay1, kz) + 2 * ZE(kz), 0);
        }
        viewers_damage(w->x + ZM(ax0, kz) - ZE(kz), w->y + ZM(ay0, kz) - ZE(kz), w->x + ZM(ax1, kz) + 2 * ZE(kz), w->y + ZM(ay1, kz) + 2 * ZE(kz));
      } else {
        if (op == 41) reply_unit(ch);
        compose_content(w, ax0, ay0, ax1 - ax0, ay1 - ay0);
      }
    }
    break;
  }
  case 47: {                                       /* present: a frame's shows at once */
#define PRESENT_MAX 32
#define GROW(a0, b0, a1, b1) do { ux0 = (a0) < ux0 ? (a0) : ux0; uy0 = (b0) < uy0 ? (b0) : uy0; \
                                  ux1 = (a1) > ux1 ? (a1) : ux1; uy1 = (b1) > uy1 ? (b1) : uy1; } while (0)
#define SGROW(a0, b0, a1, b1) do { sx0 = (a0) < sx0 ? (a0) : sx0; sy0 = (b0) < sy0 ? (b0) : sy0; \
                                   sx1 = (a1) > sx1 ? (a1) : sx1; sy1 = (b1) > sy1 ? (b1) : sy1; } while (0)
    int wid = wire_get_int(&r), sk = wire_get_int(&r), sx = wire_get_int(&r), sy = wire_get_int(&r);
    int sw = wire_get_int(&r), sh = wire_get_int(&r), n = wire_get_int(&r), i, j, slot, kz;
    int ux0 = 1 << 30, uy0 = 1 << 30, ux1 = -1, uy1 = -1, any_elem = 0, first = 0;
    int sx0 = 1 << 30, sy0 = 1 << 30, sx1 = -1, sy1 = -1;   /* (what displayd draws itself) */
    struct { struct dlayer * l; int id, kind, k, ox, oy, x, y, w, h; } e[PRESENT_MAX];
    if (n < 0 || n > PRESENT_MAX) { reply_error(ch, "present: at most 32 entries"); return; }
    for (i = 0; i < n; i++) {
      e[i].id = wire_get_int(&r); e[i].kind = wire_get_int(&r); e[i].k = wire_get_int(&r);
      e[i].ox = wire_get_int(&r); e[i].oy = wire_get_int(&r);
      e[i].x = wire_get_int(&r); e[i].y = wire_get_int(&r); e[i].w = wire_get_int(&r); e[i].h = wire_get_int(&r);
    }
    END();
    if (!(w = owned(ch, wid, caller))) return;
    slot = (int)(w - win);
    if (w->show_ch >= 0) { reply_error(ch, "present: the one before not answered yet"); return; }
    if (sk >= 0 && sk >= w->nbuf) { reply_error(ch, "present: no such buffer of the window"); return; }
    if (sk >= 0 && (sw <= 0 || sh <= 0)) { sx = 0; sy = 0; sw = w->w; sh = w->h; }
    /* (all checked first: nothing applied if one is wrong. Each layer as
       the frame leaves it: its offset and place together, whatever their
       order; the states between are never shown. Checked one entry at a
       time against the layer before the frame, a video's layer at the
       edge of Ariadne's band, its offset and size changing in one frame,
       was refused in either order, and Ariadne drew its frames one call
       at a time: two scans each, mynos-b9xa.9, 2026-12-21) */
    {
      struct { struct dlayer * l; int w, h, ox, oy, moved; } st[PRESENT_MAX];
      int ns = 0, q;
      for (i = 0; i < n; i++) {
        struct dlayer * l = NULL;
        for (j = 0; j < nlay && !l; j++) if (lay[j].used && lay[j].id == e[i].id && lay[j].win == slot) l = &lay[j];
        if (!l) { reply_error(ch, "present: no such layer of that window"); return; }
        if (l->show_ch >= 0) { reply_error(ch, "present: a layer's show not answered yet"); return; }
        if (e[i].kind == 0) {
          if (e[i].k < 0 || e[i].k >= l->n) { reply_error(ch, "present: no such buffer of a layer"); return; }
        } else if (e[i].kind == 1) {
          if (e[i].w < 0 || e[i].h < 0) { reply_error(ch, "present: a layer's place of a negative size"); return; }
        } else { reply_error(ch, "present: an entry neither show (0) nor place (1)"); return; }
        e[i].l = l;
        for (q = 0; q < ns && st[q].l != l; q++) ;
        if (q == ns) { st[q].l = l; st[q].w = l->w; st[q].h = l->h; st[q].ox = l->ox; st[q].oy = l->oy; st[q].moved = 0; ns++; }
        if (e[i].kind == 0) { st[q].ox = e[i].ox; st[q].oy = e[i].oy; st[q].moved = 1; }
        else { st[q].w = e[i].w; st[q].h = e[i].h; }
      }
      for (q = 0; q < ns; q++) {
        struct dlayer * l = st[q].l;
        int vw = l->vw ? l->vw : st[q].w, vh = l->vh ? l->vh : st[q].h;
        if (st[q].ox < 0 || st[q].oy < 0 || st[q].ox + vw > l->bw || st[q].oy + vh > l->bh) {
          reply_error(ch, st[q].moved ? "present: a layer's offset out of its buffer (as the frame leaves it)"
                                      : "present: a layer's place larger than its buffer from its offset");
          return;
        }
      }
    }
    /* applied: each layer's state; the window's buffer; the rectangle
       they touched (the window's coordinates), where it was and is */
    for (i = 0; i < n; i++) {
      struct dlayer * l = e[i].l;
      int a0, b0, a1, b1, had = l->shown >= 0 && layer_clip(l, w, &a0, &b0, &a1, &b1);
      /* (no element: displayd draws it; an element placed is the
         controller's to move: nothing drawn, unless it is no element
         after the list (below). Every place was drawn, and each frame
         of Ariadne's band moving its video's layer cost a draw, its wait
         for the list shown and a list more: its present answered two
         scans late, mynos-b9xa.9, 2026-12-21) */
      int soft = !l->elem;
      if (had) { GROW(a0, b0, a1, b1); if (soft) SGROW(a0, b0, a1, b1); }
      if (e[i].kind == 1) { l->x = e[i].x; l->y = e[i].y; l->w = e[i].w; l->h = e[i].h; }
      else {
        int y0 = 0, y1 = 0, k = e[i].k;
        if (vl_has_shown() || w->clifted)
          rows_due(l->due, l->n, k, e[i].y, e[i].w > 0 && e[i].h > 0 ? e[i].y + e[i].h : e[i].y, l->bh, &y0, &y1);
        if (y0 < y1) dcache_clean(l->buf[k] + (size_t)y0 * l->pitch, (size_t)(y1 - y0) * l->pitch * 4);
        l->shown = k; l->ox = e[i].ox; l->oy = e[i].oy; l->gstale = 1;
      }
      if (l->shown >= 0 && layer_clip(l, w, &a0, &b0, &a1, &b1)) { GROW(a0, b0, a1, b1); if (soft) SGROW(a0, b0, a1, b1); }
    }
    if (sk >= 0) {                       /* (the window's own: read where it is from now on) */
      w->pix = w->buf[sk]; w->ps = w->bufp; w->buf_shown = sk;
      if (w->copy) copy_free(w);
      if (vl_has_shown() || w->clifted) buf_clean(w, sk, sy, sh);
      if (!w->shown) {
        first = 1;
        w->shown = 1;
        appear(w);
        BAR_CHANGED();
        if (fullscreen < 0 || !win[fullscreen].used) set_focus(slot);
      } else if (sw > 0 && sh > 0) { GROW(sx, sy, sx + sw, sy + sh); if (!w->celem) SGROW(sx, sy, sx + sw, sy + sh); }
    }
    if (ux0 < 0) ux0 = 0;
    if (uy0 < 0) uy0 = 0;
    if (ux1 > w->w) ux1 = w->w;
    if (uy1 > w->h) uy1 = w->h;
    if (first) { reply_unit(ch); compose_window(w); break; }
    if (!w->shown) { reply_unit(ch); break; }
    if (w->clifted) { reply_unit(ch); video_sync(); break; }   /* (on planes: as they are now, mynos-tpsh) */
    kz = ZQ(w);
    if ((emode() || w->lifted) && w->eb && w->eb_sig) {
      video_sync();                      /* (one list, all of it) */
      if (sk >= 0) buf_clean_rest(w);
      for (i = 0; i < n; i++)            /* (a layer no element now: drawn where it is) */
        if (!e[i].l->elem && e[i].l->shown >= 0) {
          int a0, b0, a1, b1;
          if (layer_clip(e[i].l, w, &a0, &b0, &a1, &b1)) SGROW(a0, b0, a1, b1);
        }
      if (shows_stalled) {               /* (shown again: no longer stalled?) */
        unsigned int asked, now = vl_shown(&asked);
        if (now == asked) shows_stalled = 0;
      }
      for (i = 0; i < n && !any_elem; i++) any_elem = e[i].kind == 0 && e[i].l->elem && e[i].l->n > 1;   /* (one buffer: no wait) */
      if (sk >= 0 && w->celem) any_elem = 1;
      if (any_elem) {                    /* (the answer once the controller shows it) */
        unsigned int asked;
        vl_shown(&asked);
        w->show_ch = ch; w->show_seq = asked; w->show_until = now_ms() + (shows_stalled ? 16 : 100);
        shows_out++;
        pthread_cond_signal(&shows_wake);
      } else reply_unit(ch);
      if (ux0 < ux1 && uy0 < uy1) {
        /* (displayd draws only what the controller does not show itself:
           a layer of no element of its own, the window's buffer where it
           has none, a layer placed: as layer_show, show, layer_place) */
        if (sx0 < 0) sx0 = 0;
        if (sy0 < 0) sy0 = 0;
        if (sx1 > w->w) sx1 = w->w;
        if (sy1 > w->h) sy1 = w->h;
        if (sx0 < sx1 && sy0 < sy1) eb_draw(w, w->x + ZM(sx0, kz) - ZE(kz), w->y + ZM(sy0, kz) - ZE(kz), w->x + ZM(sx1, kz) + 2 * ZE(kz), w->y + ZM(sy1, kz) + 2 * ZE(kz), 0);
        viewers_damage(w->x + ZM(ux0, kz) - ZE(kz), w->y + ZM(uy0, kz) - ZE(kz), w->x + ZM(ux1, kz) + 2 * ZE(kz), w->y + ZM(uy1, kz) + 2 * ZE(kz));
      }
    } else {
      reply_unit(ch);
      if (ux0 < ux1 && uy0 < uy1) compose_content(w, ux0, uy0, ux1 - ux0, uy1 - uy0);
    }
    break;
  }
  case 44: {                                       /* animate */
    int wid = wire_get_int(&r), lid = wire_get_int(&r), ms = wire_get_int(&r);
    int x = wire_get_int(&r), y = wire_get_int(&r), op = wire_get_int(&r), flags = wire_get_int(&r), i;
    struct dlayer * l = NULL;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    if (lid) {
      for (i = 0; i < nlay && !l; i++) if (lay[i].used && lay[i].id == lid && lay[i].win == (int)(w - win)) l = &lay[i];
      if (!l) { reply_error(ch, "animate: no such layer of that window"); return; }
    }
    if ((flags & 3) == 0 || ms < 0 || ms > 60000) { reply_error(ch, "animate: nothing to change, or too long"); return; }
    if (op < 0) op = 0;
    if (op > 255) op = 255;
    reply_unit(ch);
    anim_start(w, l, flags & 3, x, y, op, ms);
    break;
  }
  case 46: {                                       /* keyframes */
    int wid = wire_get_int(&r), lid = wire_get_int(&r), delay = wire_get_int(&r);
    int iters = wire_get_int(&r), dir = wire_get_int(&r), fill = wire_get_int(&r), notify = wire_get_int(&r);
    int sx = wire_get_int(&r), sy = wire_get_int(&r), so = wire_get_int(&r), sflags = wire_get_int(&r);
    int n = wire_get_int(&r), i, k, slot;
    struct kseg sg[KF_SEGS];
    struct dlayer * l = NULL;
    struct kf * a = NULL;
    if (n < 1 || n > KF_SEGS) { reply_error(ch, "keyframes: 1 to 16 segments"); return; }
    for (i = 0; i < n; i++) {
      sg[i].ms = wire_get_int(&r); sg[i].x = wire_get_int(&r); sg[i].y = wire_get_int(&r);
      sg[i].op = wire_get_int(&r); sg[i].flags = wire_get_int(&r) & 3;
      sg[i].timing = wire_get_int(&r); sg[i].a = wire_get_int(&r); sg[i].b = wire_get_int(&r);
      sg[i].c = wire_get_int(&r); sg[i].d = wire_get_int(&r);
      if (sg[i].ms < 0) sg[i].ms = 0;
      if (sg[i].op < 0) sg[i].op = 0;
      if (sg[i].op > 255) sg[i].op = 255;
    }
    END();
    if (!(w = owned(ch, wid, caller))) return;
    slot = (int)(w - win);
    if (lid) {
      for (i = 0; i < nlay && !l; i++) if (lay[i].used && lay[i].id == lid && lay[i].win == slot) l = &lay[i];
      if (!l) { reply_error(ch, "keyframes: no such layer of that window"); return; }
    }
    if (iters < 0 || dir < 0 || dir > 3 || fill < 0 || fill > 3) { reply_error(ch, "keyframes: bad iterations, direction or fill"); return; }
    for (i = 0; i < MAXANIM; i++) if (anims[i].used && anims[i].win == slot && anims[i].lid == lid) anims[i].used = 0;
    kf_stop(slot, lid);
    for (i = 0; i < MAXKF && !a; i++) if (!kfs[i].used) a = &kfs[i];
    if (!a) { reply_error(ch, "keyframes: too many running"); return; }
    memset(a, 0, sizeof *a);
    a->win = slot; a->lid = lid; a->delay = delay; a->iters = iters; a->dir = dir; a->fill = fill; a->notify = notify;
    a->bx = l ? l->x : w->x; a->by = l ? l->y : w->y; a->bo = l ? l->op : w->op;
    a->sx = sflags & 1 ? sx : a->bx; a->sy = sflags & 1 ? sy : a->by; a->so = sflags & 2 ? (so < 0 ? 0 : so > 255 ? 255 : so) : a->bo;
    a->flags = sflags & 3;
    for (k = 0; k < n; k++) { a->seg[k] = sg[k]; a->flags |= sg[k].flags; }
    a->nseg = n; a->t0 = now_ms();
    a->used = a->flags != 0;
    reply_unit(ch);
    if (a->used) { fast_until = a->t0 + 100; kfs_tick(a->t0); }
    break;
  }
  case 36:                                         /* screen_on */
    END();
    if (!active) { reply_error(ch, "no graphical session"); return; }
    reply_unit(ch);
    set_dark(0);
    break;
  case 10: {                                       /* move */
    int wid = wire_get_int(&r), x = wire_get_int(&r), y = wire_get_int(&r);
    int ox, oy;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    if (w->popup) { w->rel_x = x; w->rel_y = y; reply_unit(ch); break; }   /* (settle's) */
    ox = w->x; oy = w->y;
    w->x = x;
    w->y = y < TOP + TT(w) ? TOP + TT(w) : y;
    reply_unit(ch);
    compose(ox - 1, oy - TT(w) - 1, ox + SW(w) + 5, oy + SH(w) + 5);
    compose_window(w);
    break;
  }
  case 57: {                                       /* popup */
    int wid = wire_get_int(&r), x = wire_get_int(&r), y = wire_get_int(&r);
    int ww = wire_get_int(&r), hh = wire_get_int(&r), up = -1;
    END();
    if (!active) { reply_error(ch, "no graphical session: start it with gui"); return; }
    if (wid) {
      if (!(w = owned(ch, wid, caller))) return;
      up = (int)(w - win);
      if (w->popup) { x += w->rel_x; y += w->rel_y; up = w->parent; }   /* (a menu's menu: its window's) */
    }
    if (ww < 1 || hh < 1 || ww > POPUP_MAX || hh > POPUP_MAX) { reply_error(ch, "bad size"); return; }
    if (!(w = new_window(ch, caller, ww, hh))) return;
    w->bare = w->popup = 1;
    w->parent = up;
    w->rel_x = x; w->rel_y = y;
    popups_up();
    reply_int(ch, w->id);                /* (its place: settle's) */
    break;
  }
  case 58: {                                       /* frame */
    int wid = wire_get_int(&r), on = wire_get_bool(&r), was;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    reply_unit(ch);
    if (w->popup || w->bare == !on) break;
    was = w->bare;
    w->bare = 0;                         /* (the larger of the two composed) */
    if (was && w->y < TOP + TITLE + 1) w->y = TOP + TITLE + 1;
    w->bare = !on;
    if (w->shown) compose(w->x - 1, w->y - TITLE - 1, w->x + SW(w) + 5, w->y + SH(w) + 5);
    break;
  }
  case 59: {                                       /* place */
    int wid = wire_get_int(&r), on = wire_get_bool(&r);
    wire_writer o;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    w->follow = on;
    w->told_x = w->x; w->told_y = w->y;
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, w->x);
    wire_put_int(&o, w->y);
    send_reply(ch, &o);
    break;
  }
  case 60: {                                       /* pointer_image */
    int wid = wire_get_int(&r), hx = wire_get_int(&r), hy = wire_get_int(&r);
    int pw = wire_get_int(&r), ph = wire_get_int(&r);
    unsigned int pn;
    const char * pixels = wire_get_string(&r, &pn);
    struct pimage * p;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    if (pw < 0 || ph < 0 || pw > PMAX || ph > PMAX || pn != (unsigned)(pw * ph * 4)) {
      reply_error(ch, "a picture of 64 x 64 at most, 4 bytes a pixel"); return;
    }
    if (hx < 0 || hy < 0 || hx >= PMAX || hy >= PMAX) { reply_error(ch, "a hot spot out of the picture"); return; }
    if (!(p = malloc(sizeof *p + pn))) { reply_error(ch, "displayd: out of memory"); return; }
    p->w = pw; p->h = ph; p->hx = hx; p->hy = hy; p->serial = next_picture++;
    if (pn) memcpy(p->px, pixels, pn);
    free(w->pimg);
    w->pimg = p;
    reply_unit(ch);
    pointer_redraw();
    break;
  }
  case 61: {                                       /* raise */
    int wid = wire_get_int(&r), keys = wire_get_bool(&r), slot;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    reply_unit(ch);
    slot = (int)(w - win);
    if (w->popup || slot == focus) break;
    if (w->shown && fullscreen < 0 && (focus < 0 || win[focus].owner == caller)) {
      if (keys) set_focus(slot);
      else { raise_window(slot); compose_window(w); }
    } else if (!w->asks) { w->asks = 1; BAR_CHANGED(); }
    break;
  }
  case 62: {                                       /* drag */
    int wid = wire_get_int(&r), size = wire_get_bool(&r), slot;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    reply_unit(ch);
    slot = (int)(w - win);
    if (w->popup || !w->shown || !(pbuttons & 1) || fullscreen >= 0 || dragging >= 0 || resizing >= 0) break;
    if (!size) { dragging = slot; drag_dx = px - w->x; drag_dy = py - w->y; }
    else if (w->resizable) {
      resizing = slot;
      rs_w = SW(w); rs_h = SH(w);
      rs_dx = w->x + SW(w) - px;
      rs_dy = w->y + SH(w) - py;
    }
    break;
  }
  case 24: {                                       /* pointer */
    int wid = wire_get_int(&r), shape = wire_get_int(&r);
    END();
    if (!(w = owned(ch, wid, caller))) return;
    if (shape < 0 || shape >= NPOINTERS) shape = 0;
    reply_unit(ch);
    if (w->pointer != shape || w->pimg) {
      free(w->pimg);
      w->pimg = NULL;
      w->pointer = shape;
      pointer_redraw();
    }
    break;
  }
  case 49: {                                       /* how */
    int wid = wire_get_int(&r);
    wire_writer o;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    wire_writer_init(&o);
    wire_reply_ok(&o);
    how_window(&o, w);
    send_reply(ch, &o);
    break;
  }
  case 50: {                                       /* how_all: every window, through a viewer */
    int vid = wire_get_int(&r), i, n = 0;
    wire_writer o;
    END();
    if (!viewer_owned(ch, vid, caller)) return;
    wire_writer_init(&o);
    wire_reply_ok(&o);
    for (i = 0; i < norder; i++) if (win[order[i]].used && win[order[i]].shown) n++;
    wire_put_int(&o, n);
    for (i = 0; i < norder; i++) {
      struct window * x = &win[order[i]];
      if (!x->used || !x->shown) continue;
      wire_put_int(&o, x->id);
      wire_put_cstring(&o, x->title);
      how_window(&o, x);
    }
    send_reply(ch, &o);
    break;
  }
  case 51: {                                       /* backend */
    static const char * const switches[] = {
      "nowinplanes", "hvs5noscale", "igfxwindows", "igfxflip", "igfxvideo", "noradeon", "radeoncursor",
      "gpuscreen", "gpuvideo", NULL };
    const char * can[12];
    char lift[64];
    int nc = 0, i, ns = 0;
    wire_writer o;
    END();
    if (vl_ready()) can[nc++] = "video layers";
    if (vl_has_windows()) can[nc++] = "windows, their content and layers as the controller's elements";
    if (vl_has_lift()) {
      snprintf(lift, sizeof lift, "windows on planes (%d now)", vl_lift_room());
      can[nc++] = lift;
    }
    if (vl_kernels()) can[nc++] = vl_kernels_normalise() ? "scaling kernels (normalised: displayd keeps their sums)" : "scaling kernels";
    if (vl_has_shown()) can[nc++] = "shows answered once the display shows them";
    if (vl_has_capture()) can[nc++] = "the screen captured as shown (viewers)";
    if (igfx_flipping()) can[nc++] = "the screen in two buffers, flipped (tear-free)";
    if (radeon_native()) can[nc++] = "the screen's own mode (its controller's scaler off: mynos-6hp8)";
    if (gscreen_copies()) can[nc++] = "the screen's copies by the GPU (gpud: mynos-rawl.1)";
    if (vl_into_screen()) can[nc++] = "video converted and scaled by the GPU into the screen (gpud: mynos-rawl.1)";
    if (vl_has_lift() && vl_lift_opaque()) can[nc++] = "planes without alpha (opaque content only)";
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_cstring(&o, vl_name() ? vl_name() : vgpu ? "virtio-gpu (no controller of its own: displayd composes)"
                                                     : "a framebuffer (displayd composes)");
    wire_put_int(&o, nc);
    for (i = 0; i < nc; i++) wire_put_cstring(&o, can[i]);
    for (i = 0; switches[i]; i++) if (mynos_switch(switches[i], NULL, 0)) ns++;
    wire_put_int(&o, ns);
    for (i = 0; switches[i]; i++) {
      const char * at = mynos_switch(switches[i], NULL, 0);
      if (at) wire_put_cstring(&o, at);
    }
    send_reply(ch, &o);
    break;
  }
  case 54: {                                       /* workspaces (mynos-3ko8) */
    wire_writer o;
    END();
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, cur_desk);
    wire_put_int(&o, ndesks);
    send_reply(ch, &o);
    break;
  }
  case 55: case 56: {                              /* set_workspace, set_workspaces */
    int n = wire_get_int(&r);
    END();
    if (!active) { reply_error(ch, "no session"); break; }
    if ((kind == 55 ? desk_switch(n) : desk_count(n)) < 0)
      reply_error(ch, kind == 55 ? "no such workspace" : "from 1 to 8 workspaces");
    else reply_unit(ch);
    break;
  }
  case 53: {                                       /* set_size (mynos-scmz.1) */
    int ww = wire_get_int(&r), hh = wire_get_int(&r);
    const char * why;
    END();
    if ((why = set_size(ww, hh))) reply_error(ch, why);
    else reply_unit(ch);
    break;
  }
  case 52: {                                       /* output (mynos-1fj6) */
    int dw = 0, dh = 0, ow = 0, oh = 0, hz = 0;
    wire_writer o;
    END();
    if (output_mode(&dw, &dh) < 0) dw = dh = 0;
    if (screen_own(&ow, &oh, &hz) < 0) ow = oh = hz = 0;
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, dw); wire_put_int(&o, dh);
    wire_put_cstring(&o, edid.name);
    wire_put_int(&o, ow); wire_put_int(&o, oh); wire_put_int(&o, hz);
    send_reply(ch, &o);
    break;
  }
  case 68: {                                       /* keep_above (mynos-dchy.83) */
    int wid = wire_get_int(&r), oid = wire_get_int(&r), up = -1, k, n;
    struct window * o;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    if (oid) {
      if (!(o = owned(ch, oid, caller))) return;
      up = (int)(o - win);
      if (w->popup || o->popup || o == w) { reply_error(ch, "not a window to keep above"); return; }
      for (k = up, n = 0; k >= 0 && n <= MAXWIN; k = win[k].above, n++)   /* (no loop) */
        if (k == (int)(w - win)) { reply_error(ch, "kept above itself"); return; }
    }
    reply_unit(ch);
    w->above = up;
    popups_up();
    compose_window(w);
    break;
  }
  case 69: {                                       /* hold_pointer (mynos-ep9e) */
    int wid = wire_get_int(&r), on = wire_get_bool(&r), slot;
    END();
    if (!(w = owned(ch, wid, caller))) return;
    slot = (int)(w - win);
    if (on && slot != focus) { reply_error(ch, "the window has not the keys"); return; }
    reply_unit(ch);
    if (!on) { if (holder == slot) let_go(); break; }
    holder = slot;
    pointer_redraw();
    break;
  }
  case 67: {                                       /* physical (mynos-qmih) */
    int mw = 0, mh = 0;
    wire_writer o;
    END();
    if (screen_physical(&mw, &mh) < 0) mw = mh = 0;
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, mw); wire_put_int(&o, mh);
    send_reply(ch, &o);
    break;
  }
  default:
    reply_error(ch, "unknown request");
  }
}

/* a session in memory (mynos-t6ra.3, doc/decisions/users.md): another user's
   desktop, on no screen: composed here, seen and used through a vncd of its
   own, on PORT of this machine only (ssh -L). No hardware, no privilege: the
   user's own program, which has the name "display" in the user's namespace */
static int mem_seat = -1;               /* -s: the main displayd's port */

/* the desktop this user has already (gui, by ssh), to be shown by the main
   displayd: 1 if there is one, told */
static int one_already(void)
{
  static mynos_reg_entry_t names[256];
  struct mynos_identity id;
  int i, n = mynos_registryList(names, 256), told = 0;
  for (i = 0; i < n && i < 256 && !told; i++) {
    wire_writer w;
    mynos_msg_t * m;
    int ch;
    if (strcmp(names[i].name, SERVICE) || names[i].owner == getpid() ||
        mynos_user(MYNOS_USER_OF, names[i].owner, &id) < 0 || id.user != getuid()) continue;
    if ((ch = mynos_connectToPort(names[i].port)) < 0) continue;
    wire_writer_init(&w);
    wire_put_cstring(&w, PROTOCOL);
    wire_put_int(&w, 63);
    wire_put_int(&w, mem_seat); wire_put_int(&w, W); wire_put_int(&w, H);
    if (!w.error && mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &m, 0, 10000) >= 0) { mynos_freeMsg(&m); told = 1; }
    wire_writer_free(&w);
    mynos_freeChannel(ch);
  }
  return told;
}

static int memory_session(int argc, char ** argv)
{
  char port[16];
  char * vnc[] = { "ocamlrun", "/sbin/vncd.byte", "-p", port, NULL };
  extern char ** environ;
  int i;
  for (i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "-m") && i + 1 < argc && sscanf(argv[i + 1], "%dx%d", &W, &H) == 2) { mem_screen = 1; i++; }
    else if (!strcmp(argv[i], "-p") && i + 1 < argc) mem_port = atoi(argv[++i]);
    else if (!strcmp(argv[i], "-s") && i + 1 < argc) mem_seat = atoi(argv[++i]);
    else { fprintf(stderr, "usage: displayd [-m WIDTHxHEIGHT -p PORT]\n"); return -1; }
  }
  if (!mem_screen) return 0;
  vram = 64UL << 20;
  if (mem_seat > 0 && one_already()) exit(0);
  if (size_refused(W, H)) { fprintf(stderr, "displayd: %dx%d: %s\n", W, H, size_refused(W, H)); return -1; }
  if (mem_port > 0) {
    snprintf(port, sizeof port, "%d", mem_port);
    the_vncd = mynos_spawnPriv("/bin/ocamlrun", vnc, environ, 0);
    if (the_vncd < 0) mynos_log("displayd: cannot start vncd (%d)\n", the_vncd);
  }
  return 0;
}

int main(int argc, char ** argv)
{
  unsigned long lfb;
  void * base;
  int port, sem = -1, i;
  pthread_t t;

  win = mmap(NULL, MAXWIN * sizeof *win, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  lay = mmap(NULL, MAXLAYERS * sizeof *lay, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (win == MAP_FAILED || lay == MAP_FAILED) { mynos_log("displayd: no memory for its windows\n"); return 1; }
  for (i = 0; i < 65536; i++) glyph_of[0][i] = glyph_of[1][i] = 0xFFFF;
  load_font(0, FONT);
  load_font(1, FONT_BOLD);
  /* (titles and the bar in the programs' face: mynos-uqow) */
  aa_ok = aa_load("/share/fonts/LiberationMono-Regular.ttf", "/share/fonts/LiberationMono-Bold.ttf");
  load_logo();
  if (memory_session(argc, argv) < 0) return 2;
  if (!mem_screen) fkms_probe();

  if (mem_screen) lfb = 0;
  else if (bga_get(0) >= 0xB0C0 && bga_get(0) <= 0xB0CF && (lfb = find_lfb())) {
    /* the video memory, all of it (its size in 64 KB, register 10; 8 MB
       if it does not say), so that any size it holds can be shown */
    vram = (unsigned long)bga_get(10) * 65536;
    if (vram < 4UL << 20 || vram > 64UL << 20) vram = 8UL << 20;
    base = mynos_mapPhysical(lfb, vram / 4096);
    if (!base) {
      mynos_log("displayd: cannot map the frame buffer\n");
      return 1;
    }
    vram_base = (unsigned int *)base;
    fb_rows_skipped = (FB_SKIP + W * 4 - 1) / (W * 4);
    fb = vram_base + fb_rows_skipped * W;
  } else if (vgpu_init() == 0) {
    vgpu = 1;
    lfb = 0;
    vram = 16UL << 20;          /* what dmaAlloc gives in one piece */
  } else if (pifb_present()) {
    int fw, fh;
    pifb = 1;
    lfb = 0;
    vram = 64UL << 20;          /* (the firmware says no if it has less) */
    if (pifb_size(&fw, &fh) == 0) {        /* a PC's, a Pi 5's: the firmware's mode */
      pifb_fixed = 1;
      W = fw; H = fh;
      vram = (unsigned long)fw * fh * 4;
      mynos_log("displayd: %dx%d, the firmware's framebuffer\n", W, H);
      igfx_init(W, H);                     /* Intel's engine beside it, if Gen9's */
    }
  } else if (pi5_screenless()) {
    pifb = 1;
    pifb_fixed = 1;
    pifb_late = 1;
    lfb = 0;
    vram = 64UL << 20;
    mynos_log("displayd: a Pi 5 with no screen from its firmware (the display off at boot?): its own\n");
    own_up(1);
  } else {
    mynos_log("displayd: no Bochs VGA (QEMU's standard VGA), no virtio GPU, no Pi's or firmware's screen: no graphics\n");
    return MYNOS_EXIT_NO_DEVICE;   /* by choice: init does not start it again */
  }
  if (!mem_screen) nv_probe();                   /* (an NVIDIA's display engine: logged only, mynos-8l8z) */
  if (!mem_screen) radeon_probe(pifb_fixed, W, H);   /* (an AMD's: the panel's own mode at the session's start, mynos-6hp8) */
  if (pifb) {                   /* (the screen's own mode, said if it is driven at another: mynos-1fj6) */
    int dw, dh, ow, oh, hz;
    if (output_mode(&dw, &dh) == 0 && screen_own(&ow, &oh, &hz) == 0 && (dw != ow || dh != oh))
      mynos_log("displayd: the screen is driven at %dx%d, its own mode is %dx%d at %d Hz: its picture "
                "scaled by it (displayinfo mode: its own from the next start)\n", dw, dh, ow, oh, hz);
  }
  back = malloc(W * H * 4);
  if (!back) {
    mynos_log("displayd: no memory\n");
    return 1;
  }

  /* the mouse: PS/2 on IRQ 12, and vmmouse if there is one; a virtio
     tablet or mouse too */
  if (mem_screen) goto serve;
  sem = inportb(0x64) == 0xFF ? MYNOS_ERR_INVALID      /* no controller */
                              : mynos_driverRegister("mouse", 12, NULL, NULL);
  if (sem >= 0) {
    kbc_wait(); outportb(0x64, 0xA8);              /* the auxiliary port on */
    kbc_wait(); outportb(0x64, 0x60);              /* command byte: both IRQs */
    kbc_wait(); outportb(0x60, 0x47);
    mouse_cmd(0xF6);                                /* defaults */
    /* IntelliMouse: sample rates 200, 100, 80, then its ID says 3: packets
       of 4 bytes, the wheel in the fourth */
    mouse_cmd(0xF3); mouse_cmd(200);
    mouse_cmd(0xF3); mouse_cmd(100);
    mouse_cmd(0xF3); mouse_cmd(80);
    kbc_wait(); outportb(0x64, 0xD4);
    kbc_wait(); outportb(0x60, 0xF2);               /* its ID */
    if (aux_read() == 0xFA && aux_read() == 3) packet = 4;
    mouse_cmd(0xF4);                                /* reporting on */
    vmmouse_init();
    mynos_enableIrq(12);
    pthread_create(&t, NULL, mouse_thread, ARG(sem));
  } else
    mynos_log("displayd: no PS/2 mouse (%d)\n", sem);
  vpointer_start();
  pthread_create(&t, NULL, pointer_service, NULL);   /* a USB mouse's (usbd) */
 serve:

  pthread_create(&t, NULL, timer_thread, NULL);
  pthread_create(&t, NULL, shows_thread, NULL);
  pthread_create(&t, NULL, net_thread, NULL);       /* the network's icon */

  port = mynos_registryRegister(SERVICE);
  if (port < 0) {
    mynos_log("displayd: cannot register (%d)\n", port);
    return 1;
  }
  the_port = port;
  if (mem_screen && mem_seat > 0) {      /* started by the gate: shown there at once */
    pthread_mutex_lock(&lock);
    start_session(W, H);
    was_active = active;
    my_seat_begin(mem_seat, W, H);
    pthread_mutex_unlock(&lock);
  }
  mynos_log("displayd: %dx%d (up to %lu MB of video memory), %s, %s%s%s\n",
            W, H, vram >> 20, mem_screen ? "in memory" : vgpu ? "virtio GPU" : pifb_fixed ? "the firmware's framebuffer" : pifb ? "a Pi's framebuffer" : "Bochs VGA",
	    mem_screen ? "a viewer's keys and pointer" : vmmouse ? "vmmouse (absolute)" : sem >= 0 ? "PS/2 mouse" : "no PS/2 mouse",
	    packet == 4 ? ", wheel" : "", vptr_kind ? vptr_kind : "");

  for (;;) {
    mynos_msg_t * m;
    int caller;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    caller = mynos_channelPeer(ch);
    if (another_users(caller)) {
      reply_error(ch, "denied: the screen is another user's");
      mynos_freeMsg(&m);
      continue;
    }
    pthread_mutex_lock(&lock);
    handle(ch, caller, m->start, m->size);
    settle();
    /* (a session in memory is all there is to it: ended, we go, and its vncd) */
    if (active) was_active = 1;
    else if (mem_screen && was_active) {
      if (the_vncd > 0) mynos_kill(the_vncd);
      return 0;
    }
    pthread_mutex_unlock(&lock);
    mynos_freeMsg(&m);
  }
  return 0;
}
