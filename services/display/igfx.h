/*
 * igfx (mynos-gx3x.10): Intel's Gen9 display engine (HD/UHD 620/630,
 * HD 500/505, UHD 600/605) beside the firmware's framebuffer: its mode
 * kept; a hardware cursor, the backlight. See igfx.c.
 */
#ifndef IGFX_H
#define IGFX_H

/* the engine found (a Gen9 Intel at 00:02.0 driving a w x h picture):
   0, else -1 (nothing done) */
int igfx_init(int w, int h);

/* the cursor at (x, y) (its top left), shape kind (rows: ph strings of
   pw characters, ' ' clear, 'X' its outline, others its inside) */
void igfx_cursor(int x, int y, int serial, const unsigned int * px, int pw, int ph);
void igfx_cursor_hide(void);

/* the hardware cursor is the pointer (checked at its first showing): the
   display server draws none of its own */
int igfx_cursor_live(void);

/* the backlight a step (10%) up (+1) or down (-1): its level in %, or -1
   (none to drive) */
int igfx_backlight(int step);

/* the screen dark (1: the backlight off, its level kept) or lit again (0) */
void igfx_backlight_dark(int on);

/* a graphical session's start: the backend chosen at boot in use again */
void igfx_session(void);

/* the screen in two buffers, flipped at the frame's start (tear-free,
   paced: mynos-gx3x's PCs, as the Pis' lists): with /etc/drivers/igfxflip,
   on a linear screen of fbw pixels a row, h rows, its pixels at fb: 0,
   else -1 (displayd writes fb as before) */
int igfx_flip_init(unsigned int * fb, int fbw, int h);

/* the buffer to write this frame into (not on the screen; the one before
   taken by the display, waited for: at most a frame), *full set if it
   needs the whole screen (else the rectangles of this frame and the one
   before); NULL: not flipping now (write fb) */
unsigned int * igfx_flip_target(int * full);

/* that buffer shown from the next frame */
void igfx_flip_commit(void);

/* on: the firmware's buffer the screen again, flipping held (the screen
   dark, a video, the session's end); off: flipping again */
void igfx_flip_hold(int on);

/* 1 if the screen is in two buffers now (flipped, not held) */
int igfx_flipping(void);

#endif
