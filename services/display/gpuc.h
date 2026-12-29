/*
 * gpuc: displayd as a client of gpud (gpu/1's first requests; mynos-rawl.1,
 * doc/decisions/gpu.md): hardware-neutral, whatever GPU gpud drives. Two
 * uses, each behind a switch in /etc/drivers, read at a session's start:
 *
 *  - gpuscreen: displayd's composed rows copied into the screen by the
 *    GPU (its copy engine) instead of the processor (the back buffer in
 *    one physical piece of DMA memory, the screen's own memory imported);
 *  - gpuvideo: video layers where the display controller has none (a
 *    Radeon's DCE 4.1): the YUV pictures converted and scaled by the GPU
 *    straight into the screen, keyed on displayd's holes (what is drawn
 *    over the video stays), instead of mediad's software conversion.
 *
 * Every wait bounded; on any error, a fence not reached in a second, the
 * GPU is given up for the session and displayd goes on in software, as
 * without gpud.
 */
#ifndef GPUC_H
#define GPUC_H

/* the switches: 1 if either use is wanted (the back buffer then DMA
   memory) */
int gscreen_wanted(void);

/* the session's screen: the back buffer (one physical piece back_phys,
   back_bytes, w x h, rows w apart) and the screen (fb_phys, fb_bytes, rows
   fbw pixels apart) imported into gpud: 0, or -1 (nothing changed) */
int gscreen_up(unsigned long back_phys, unsigned long back_bytes, int w, int h,
               unsigned long fb_phys, unsigned long fb_bytes, int fbw);
/* back's mapping in displayd (its rows written back from the caches
   before a copy, where gpud says the GPU does not see them) */
void gscreen_back_cpu(const unsigned int * p);
/* the screen imported (for either use) */
int gscreen_live(void);
/* the screen's copies by the GPU (gpuscreen) */
int gscreen_copies(void);
/* the rows y0..y1, columns x0..x1 of back into the screen: a job (0), or
   -1 (displayd copies them) */
int gscreen_copy(int x0, int y0, int x1, int y1);
/* the jobs asked since the last flush sent (a fence kept) */
void gscreen_flush(void);
/* the last fence's jobs done (before back is drawn in again): a second at
   most, else the GPU given up (gscreen_lost's function called) */
void gscreen_wait(void);
/* the microseconds spent in gscreen_wait since the last call (displaytimes) */
long long gscreen_waited(void);
/* the session's end: the imports let go */
void gscreen_down(void);
/* the screen dark (1) or lit: no layer drawn into it while dark */
void gscreen_dark(int on);
/* displayd's function for the GPU given up mid-session (its video layers
   dropped, the screen composed again) */
void gscreen_on_lost(void (*fn)(void));

/* the video layers' backend through gpud (gpuvideo, the screen live, gpud
   converting keyed): vl_use'd; 0, or -1 */
int gvl_init(void);
/* a layer's picture memory (displayd's video_frames' and pools', its
   physical address): imported once, its handle; -1 */
int gvl_memory(unsigned long phys, unsigned long bytes);

#endif
