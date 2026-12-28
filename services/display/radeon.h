/*
 * radeon (mynos-6hp8): an AMD Radeon's display engine, DCE 4.1 (Palm,
 * "Wrestler": the HD 6250/6290/6310/6320/7310/7340 of the C-60, E-350,
 * E-450 APUs: the ASUS X501U's 1002:9807), beside the firmware's
 * framebuffer. See radeon.c.
 */
#ifndef RADEON_H
#define RADEON_H

/* an AMD display controller looked for (PCI, buses 0-7): what its
   firmware left, logged and in radeon.txt; with fixed (a PC's firmware's
   framebuffer of w x h), whether the panel's own mode can be had without
   a mode set (its timing already driven, the picture scaled up to it) */
void radeon_probe(int fixed, int w, int h);

/* a session's start (said in radeon.txt): 1 if radeon_up may give the
   panel's own mode */
int radeon_session(void);

/* a session's start on the firmware's framebuffer (its physical address
   phys, pitch bytes a row, fw x fh): the panel's own mode, if
   radeon_probe found it can be had (and /etc/drivers/noradeon is not
   there): the scaler off, the surface its size at the same place, *w x
   *h set to it, out[0..2] the surface's physical address, size and pitch
   (bytes), as the kernel's screen call gives them: 0. Else -1, nothing
   changed */
int radeon_up(unsigned long phys, unsigned long pitch, int fw, int fh, int * w, int * h, unsigned long * out);

/* 1 while the panel's own mode is shown (radeon_up, not yet down) */
int radeon_native(void);

/* the surface radeon_up gave (its address, size, pitch) in out[0..2] */
void radeon_surface(unsigned long * out);

/* the firmware's setup back as it was (a session's end): the kernel's
   console drawn on it again */
void radeon_down(void);

/* the hardware cursor (with /etc/drivers/radeoncursor, the panel's own mode
   up): as igfx's (igfx.h), at (x, y) its top left, shape kind (rows: ph
   strings of pw characters, ' ' clear, 'X' its outline, others its
   inside) */
void radeon_cursor(int x, int y, int serial, const unsigned int * px, int pw, int ph);
void radeon_cursor_hide(void);
/* the hardware cursor is the pointer: displayd draws none */
int radeon_cursor_live(void);
/* the GPU's async DMA engine copying the screen (/etc/drivers/radeondma,
   the panel's own mode up, mynos-6hp8): wanted; set up for displayd's
   back buffer (one physical piece back_phys, back_bytes; w x h, rows w
   apart; the screen's rows fbw pixels apart): 0, or -1 (displayd copies
   as before); live; a rectangle's rows copied, a fence after (0, or -1:
   displayd copies it); waited for before back is drawn in again; given
   back (radeon_down does it too) */
int radeon_dma_wanted(void);
int radeon_dma_up(unsigned long back_phys, unsigned long back_bytes, int w, int h, int fbw);
int radeon_dma_live(void);
int radeon_dma_copy(int x0, int y0, int x1, int y1);
void radeon_dma_wait(void);
void radeon_dma_down(void);

#endif
