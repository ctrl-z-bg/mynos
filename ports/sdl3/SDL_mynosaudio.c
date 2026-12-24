/*
 * SDL 3's audio driver for MyNOS (ports/sdl3, doc/decisions/sdl3.md).
 *
 * Playback: a stream of soundd (sound/1, services/sound) whose frames go
 * through a ring shared with it (mynos_sound.h), as QEMU's sound does: no
 * request for each buffer. Stereo, 16-bit signed little-endian, at the rate
 * the program asks for (8000 to 96000 Hz): SDL converts the rest. SDL's
 * audio thread waits until the ring has room for a buffer, then writes it.
 *
 * Recording: a recording of soundd's, from the microphone, begun when the
 * device opens and ended when it closes (one program records at a time).
 *
 * MyNOS team, 2026. zlib licence, as SDL 3.
 */
#include "SDL_internal.h"

#ifdef SDL_AUDIO_DRIVER_MYNOS

#include "../SDL_sysaudio.h"

#include <mynos_sound.h>

/* buffers of SDL's the ring holds: the latency, against gaps when the
   audio thread is late (soundd takes 46 ms at a time) */
#define RING_BUFFERS 4

struct SDL_PrivateAudioData
{
    mynos_sound_ring ring;              /* playback */
    bool open;
    int recording;                      /* soundd's recording, or -1 */
    Uint8 *mixbuf;
};

static bool MYNOS_OpenDevice(SDL_AudioDevice *device)
{
    struct SDL_PrivateAudioData *h;
    unsigned int frames;

    h = (struct SDL_PrivateAudioData *)SDL_calloc(1, sizeof(*h));
    if (!h) {
        return false;
    }
    device->hidden = h;
    h->recording = -1;

    /* soundd's streams and recordings: stereo, 16 bits, 8000 to 96000 Hz */
    device->spec.format = SDL_AUDIO_S16LE;
    device->spec.channels = 2;
    device->spec.freq = SDL_clamp(device->spec.freq, 8000, 96000);
    SDL_UpdatedAudioDeviceFormat(device);

    if (device->recording) {
        char why[80];
        h->recording = mynos_sound_record(device->spec.freq, why, sizeof(why));
        if (h->recording < 0) {
            return SDL_SetError("sound: no recording: %s", why);
        }
        return true;
    }

    h->mixbuf = (Uint8 *)SDL_malloc(device->buffer_size);
    if (!h->mixbuf) {
        return false;
    }
    SDL_memset(h->mixbuf, device->silence_value, device->buffer_size);
    /* (at least a sixth of a second: soundd's blocks are 46 ms) */
    frames = (unsigned int)SDL_max(device->sample_frames * RING_BUFFERS, device->spec.freq / 6);
    if (mynos_sound_ring_open(&h->ring, device->spec.freq, frames) < 0) {
        return SDL_SetError("sound: no stream (is soundd running?)");
    }
    h->open = true;
    return true;
}

/* until the ring has room for one of SDL's buffers */
static bool MYNOS_WaitDevice(SDL_AudioDevice *device)
{
    struct SDL_PrivateAudioData *h = device->hidden;
    unsigned int room = (unsigned int)device->sample_frames;
    if (h->ring.frames - mynos_sound_ring_held(&h->ring) >= room) {
        return true;
    }
    return mynos_sound_ring_wait(&h->ring, h->ring.frames - room) == 0;
}

static bool MYNOS_PlayDevice(SDL_AudioDevice *device, const Uint8 *buffer, int buflen)
{
    struct SDL_PrivateAudioData *h = device->hidden;
    const short *pcm = (const short *)buffer;
    unsigned int n = (unsigned int)buflen / 4, done = 0;
    /* soundd rests its card after a while of silence, and frames put in a
       ring do not wake it: only a call does. An empty ring: the frames,
       then the call */
    bool empty = mynos_sound_ring_held(&h->ring) == 0;
    while (done < n) {
        unsigned int k = mynos_sound_ring_write(&h->ring, pcm + 2 * done, n - done);
        if (k == 0) {
            if (mynos_sound_ring_wait(&h->ring, h->ring.frames - (n - done)) < 0) {
                return false;
            }
            continue;
        }
        done += k;
        if (empty) {
            mynos_sound_ring_pause(&h->ring, 0);
            empty = false;
        }
    }
    return true;
}

static Uint8 *MYNOS_GetDeviceBuf(SDL_AudioDevice *device, int *buffer_size)
{
    return device->hidden->mixbuf;
}

/* soundd's read waits for the frames itself */
static bool MYNOS_WaitRecordingDevice(SDL_AudioDevice *device)
{
    return true;
}

static int MYNOS_RecordDevice(SDL_AudioDevice *device, void *buffer, int buflen)
{
    int lost = 0, n = mynos_sound_read(device->hidden->recording, (short *)buffer, buflen / 4, &lost);
    if (n < 0) {
        return -1;                              /* stopped, or the microphone gone */
    }
    return n * 4;
}

static void MYNOS_FlushRecording(SDL_AudioDevice *device)
{
    /* (what soundd holds is the program's next frames: nothing to drop here) */
}

static void MYNOS_CloseDevice(SDL_AudioDevice *device)
{
    struct SDL_PrivateAudioData *h = device->hidden;
    if (!h) {
        return;
    }
    if (h->open) {
        mynos_sound_ring_close(&h->ring, 0);
    }
    if (h->recording >= 0) {
        mynos_sound_stop(h->recording);
    }
    SDL_free(h->mixbuf);
    SDL_free(h);
    device->hidden = NULL;
}

static bool MYNOS_Init(SDL_AudioDriverImpl *impl)
{
    impl->OpenDevice = MYNOS_OpenDevice;
    impl->WaitDevice = MYNOS_WaitDevice;
    impl->PlayDevice = MYNOS_PlayDevice;
    impl->GetDeviceBuf = MYNOS_GetDeviceBuf;
    impl->WaitRecordingDevice = MYNOS_WaitRecordingDevice;
    impl->RecordDevice = MYNOS_RecordDevice;
    impl->FlushRecording = MYNOS_FlushRecording;
    impl->CloseDevice = MYNOS_CloseDevice;

    impl->OnlyHasDefaultPlaybackDevice = true;
    impl->OnlyHasDefaultRecordingDevice = true;
    impl->HasRecordingSupport = true;
    return true;
}

AudioBootStrap MYNOSAUDIO_bootstrap = {
    "mynos", "MyNOS's sound (soundd)", MYNOS_Init, false, false
};

#endif // SDL_AUDIO_DRIVER_MYNOS
