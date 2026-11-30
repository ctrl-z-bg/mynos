/* hdmi.c: soundd's output over HDMI on a Raspberry Pi 4 or 400 (btq.12) */
#ifndef SOUND_HDMI_H
#define SOUND_HDMI_H

/* the mixer's frames (22050 Hz, stereo) in a buffer: 43.5 ms, ten IEC
   958 blocks once doubled to 44100 Hz */
#define HDMI_FRAMES 960

/* the HDMI's sound set up and started, playing silence: 1 (in what, a
   line on it); 0 not a Pi 4; -1 no HDMI with sound (a DVI screen, or
   none); -2 no DMA memory */
int hdmi_open(char * what, int len);
/* the buffer the DMA plays now (0, 1), or -1 */
int hdmi_current(void);
/* HDMI_FRAMES of the mix into buffer h (the one not playing) */
void hdmi_put(int h, const short * pcm);

#endif
