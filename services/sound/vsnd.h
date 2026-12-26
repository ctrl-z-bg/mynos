/* vsnd.c: soundd's output through a virtio sound card (virtio 1.2,
   5.14: QEMU's virtio-sound-pci; media.md, choice 5) */
#ifndef SOUND_VSND_H
#define SOUND_VSND_H

/* the mixer's frames (44100 Hz, stereo) in a period: 23 ms; VSND_PERIODS
   of them offered to the card at a time */
#define VSND_FRAMES 1024
#define VSND_PERIODS 4

/* a virtio sound card set up (an output stream at 44100 Hz, 16-bit
   stereo, prepared): 1 (in what, a line on it), and in *irq its
   interrupt line; 0 none; -1 it refused */
int vsnd_open(char * what, int len, int * irq);
/* the stream started, or stopped (its periods kept): 0, or -1 */
int vsnd_start(void);
int vsnd_stop(void);
/* the period [p]'s frames, to fill; offered to the card */
short * vsnd_period(int p);
void vsnd_offer(int p);
/* a period the card has played and given back, or -1 */
int vsnd_played(void);
/* recording: whether the card has an input stream; the stream started
   (its periods offered before), or stopped (they stay with the card): 0,
   or -1 */
int vsnd_has_input(void);
int vsnd_rec_start(void);
int vsnd_rec_stop(void);
/* an input period offered to the card, to fill; its frames */
void vsnd_rec_offer(int p);
const short * vsnd_rec_period(int p);
/* a period the card has filled (in *frames, how many: 0 on an error), or -1 */
int vsnd_recorded(int * frames);
/* both streams set to n periods of frames (sound.md's 9: a duplex stream;
   back to VSND_FRAMES, VSND_PERIODS after): every request given back
   first; the caller offers all periods again. 0, or -1 */
int vsnd_set_period(int frames, int n);
/* the periods now: their frames, how many */
int vsnd_frames(void);
int vsnd_nperiods(void);
/* the interrupt seen, its line unmasked again */
void vsnd_ack(void);

#endif
