/* hda.c: soundd's output through Intel High Definition Audio (a PC's
   sound: the BMAX Y11's Realtek ALC282 on Gemini Lake, mynos-gx3x.13;
   QEMU's ich9-intel-hda) */
#ifndef SOUND_HDA_H
#define SOUND_HDA_H

/* the mixer's frames (44100 Hz, stereo) in a buffer: 46 ms; two of them,
   played by the controller's DMA in turn */
#define HDA_FRAMES 2048

/* a controller and an analog codec set up, its outputs on (the speaker,
   or the headphones when plugged in), playing silence: 1 (in what, a
   line on it); 0 none; -1 found but not usable (said in what) */
int hda_open(char * what, int len);
/* the codecs asked by hda_open (vendor << 16 | device), the one driven
   last: how many, at most max */
int hda_codecs(unsigned int * out, int max);
/* the buffer the DMA plays now (0, 1), or -1 */
int hda_current(void);
/* HDA_FRAMES of the mix into buffer h (the one not playing) */
void hda_put(int h, const short * pcm);
/* now and then (the refilling thread's): the headphone jack looked at,
   the speaker off while headphones are plugged in */
void hda_tick(void);
/* recording (mynos-y4eq): whether the codec has an input (a microphone,
   built in or a jack's; a line in) and the controller an input stream;
   the stream started (from the jack's microphone while one is plugged
   in, else the built-in one) or stopped: 0, or -1 */
int hda_has_input(void);
int hda_rec_start(void);
int hda_rec_stop(void);
/* the next buffer the input has filled (HDA_FRAMES at 44100 Hz, stereo),
   or -1; its frames */
int hda_recorded(void);
const short * hda_rec_buffer(int b);

#endif
