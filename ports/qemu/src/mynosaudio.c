/*
 * QEMU's sound on MyNOS (ports/qemu, doc/decisions/qemu.md): a stream of
 * soundd (sound/1, services/sound) whose frames go through a ring shared
 * with it (mynos_sound.h). The microphone is a recording of soundd's, only
 * while the guest records: a read waits for its frames, so a thread reads.
 *
 * MyNOS team, 2026. GPL 2 or later, as QEMU.
 */

#include "qemu/osdep.h"
#include "qemu/module.h"
#include "qemu/audio.h"
#include "qemu/lockable.h"
#include "qemu/thread.h"
#include "qemu/error-report.h"
#include "qom/object.h"
#include "audio_int.h"

#include <mynos_sound.h>

#define TYPE_AUDIO_MYNOS "audio-mynos"
OBJECT_DECLARE_SIMPLE_TYPE(AudioMynos, AUDIO_MYNOS)

struct AudioMynos {
    AudioMixengBackend parent_obj;
};

typedef struct MynosVoiceOut {
    HWVoiceOut hw;
    mynos_sound_ring ring;
    RateCtl rate;               /* without soundd: silence, at its pace */
    bool open;
} MynosVoiceOut;

static size_t my_free(HWVoiceOut *hw)
{
    MynosVoiceOut *v = (MynosVoiceOut *)hw;

    if (!v->open) {
        return audio_generic_buffer_get_free(hw);
    }
    return (size_t)(v->ring.frames - mynos_sound_ring_held(&v->ring)) *
           hw->info.bytes_per_frame;
}

static size_t my_write(HWVoiceOut *hw, void *buf, size_t len)
{
    MynosVoiceOut *v = (MynosVoiceOut *)hw;
    unsigned int n;
    bool empty;

    if (!v->open) {
        return audio_rate_get_bytes(&v->rate, &hw->info, len);
    }
    /* soundd rests its card after a while of silence, and frames put in a
       ring do not wake it: only a call does (sound/1's pause, off, with
       frames there). An empty ring, so: written, then the call */
    empty = mynos_sound_ring_held(&v->ring) == 0;
    n = mynos_sound_ring_write(&v->ring, buf, len / hw->info.bytes_per_frame);
    if (empty && n > 0) {
        mynos_sound_ring_pause(&v->ring, 0);
    }
    return (size_t)n * hw->info.bytes_per_frame;
}

static int my_init_out(HWVoiceOut *hw, struct audsettings *as)
{
    MynosVoiceOut *v = (MynosVoiceOut *)hw;
    struct audsettings s = *as;

    /* soundd's streams: stereo, 16 bits, 8000 to 96000 Hz */
    s.freq = MIN(MAX(s.freq, 8000), 96000);
    s.nchannels = 2;
    s.fmt = AUDIO_FORMAT_S16;
    s.big_endian = false;
    audio_pcm_init_info(&hw->info, &s);
    /* a sixth of a second: soundd takes a block of 46 ms at a time */
    hw->samples = s.freq / 6;
    v->open = mynos_sound_ring_open(&v->ring, s.freq, hw->samples) == 0;
    if (!v->open) {
        warn_report("no sound: soundd does not answer");
        audio_rate_start(&v->rate);
    }
    return 0;
}

static void my_fini_out(HWVoiceOut *hw)
{
    MynosVoiceOut *v = (MynosVoiceOut *)hw;

    if (v->open) {
        mynos_sound_ring_close(&v->ring, 0);
        v->open = false;
    }
}

static void my_enable_out(HWVoiceOut *hw, bool enable)
{
    MynosVoiceOut *v = (MynosVoiceOut *)hw;

    /* (a stream stopped is not paused: what its ring still holds, a sixth of
       a second, is the sound's end, and is heard) */
    if (!v->open && enable) {
        audio_rate_start(&v->rate);
    }
}

/* ---- the microphone ---- */

typedef struct MynosVoiceIn {
    HWVoiceIn hw;
    QemuThread thread;
    QemuMutex lock;             /* what follows, shared with the thread */
    short *ring;                /* frames not taken yet: stereo, 16 bits */
    unsigned int cap, head, count;
    bool ended;                 /* no microphone, or no more */
    int id;                     /* the recording, or -1 */
    RateCtl rate;               /* without one: silence, at its pace */
    bool silent;
} MynosVoiceIn;

static void *my_reader(void *opaque)
{
    MynosVoiceIn *v = opaque;
    int chunk = v->hw.info.freq / 100, n, i, lost;
    g_autofree short *b = g_new(short, chunk * 2);

    while ((n = mynos_sound_read(v->id, b, chunk, &lost)) > 0) {
        QEMU_LOCK_GUARD(&v->lock);
        for (i = 0; i < n; i++) {
            unsigned int at = (v->head + v->count) % v->cap;

            v->ring[2 * at] = b[2 * i];
            v->ring[2 * at + 1] = b[2 * i + 1];
            if (v->count < v->cap) {
                v->count++;
            } else {            /* not taken in time: the oldest goes */
                v->head = (v->head + 1) % v->cap;
            }
        }
    }
    qemu_mutex_lock(&v->lock);
    v->ended = true;            /* stopped, or unplugged */
    qemu_mutex_unlock(&v->lock);
    return NULL;
}

static size_t my_read(HWVoiceIn *hw, void *buf, size_t len)
{
    MynosVoiceIn *v = (MynosVoiceIn *)hw;
    short *out = buf;
    size_t i, n = len / hw->info.bytes_per_frame;

    WITH_QEMU_LOCK_GUARD(&v->lock) {
        if (!v->ended || v->count > 0) {
            n = MIN(n, v->count);
            for (i = 0; i < n; i++) {
                out[2 * i] = v->ring[2 * v->head];
                out[2 * i + 1] = v->ring[2 * v->head + 1];
                v->head = (v->head + 1) % v->cap;
            }
            v->count -= n;
            return n * hw->info.bytes_per_frame;
        }
    }
    /* silence: a guest that records without a microphone does not hang */
    if (!v->silent) {
        v->silent = true;
        audio_rate_start(&v->rate);
    }
    len = audio_rate_get_bytes(&v->rate, &hw->info, len);
    memset(buf, 0, len);
    return len;
}

static void my_enable_in(HWVoiceIn *hw, bool enable)
{
    MynosVoiceIn *v = (MynosVoiceIn *)hw;
    char why[64];

    if (enable && v->id < 0) {
        v->head = v->count = 0;
        v->silent = false;
        v->id = mynos_sound_record(hw->info.freq, why, sizeof(why));
        v->ended = v->id < 0;
        if (v->id < 0) {
            warn_report("the guest records silence: %s", why);
        } else {
            qemu_thread_create(&v->thread, "mynos-mic", my_reader, v,
                               QEMU_THREAD_JOINABLE);
        }
    } else if (!enable && v->id >= 0) {
        mynos_sound_stop(v->id);        /* the thread's read ends with it */
        qemu_thread_join(&v->thread);
        v->id = -1;
    }
}

static int my_init_in(HWVoiceIn *hw, struct audsettings *as)
{
    MynosVoiceIn *v = (MynosVoiceIn *)hw;
    struct audsettings s = *as;

    s.freq = MIN(MAX(s.freq, 8000), 96000);
    s.nchannels = 2;
    s.fmt = AUDIO_FORMAT_S16;
    s.big_endian = false;
    audio_pcm_init_info(&hw->info, &s);
    /* (a card's microphone gives a block of 46 ms at a time) */
    hw->samples = s.freq / 6;
    v->cap = s.freq / 4;
    v->ring = g_new0(short, v->cap * 2);
    v->id = -1;
    v->ended = true;
    qemu_mutex_init(&v->lock);
    return 0;
}

static void my_fini_in(HWVoiceIn *hw)
{
    MynosVoiceIn *v = (MynosVoiceIn *)hw;

    my_enable_in(hw, false);
    qemu_mutex_destroy(&v->lock);
    g_free(v->ring);
}

static void audio_mynos_class_init(ObjectClass *klass, const void *data)
{
    AudioMixengBackendClass *k = AUDIO_MIXENG_BACKEND_CLASS(klass);

    k->max_voices_out = INT_MAX;
    k->max_voices_in = 1;       /* soundd has one recording at a time */
    k->voice_size_out = sizeof(MynosVoiceOut);
    k->voice_size_in = sizeof(MynosVoiceIn);

    k->init_out = my_init_out;
    k->fini_out = my_fini_out;
    k->write = my_write;
    k->buffer_get_free = my_free;
    k->run_buffer_out = audio_generic_run_buffer_out;
    k->enable_out = my_enable_out;

    k->init_in = my_init_in;
    k->fini_in = my_fini_in;
    k->read = my_read;
    k->run_buffer_in = audio_generic_run_buffer_in;
    k->enable_in = my_enable_in;
}

static const TypeInfo audio_types[] = {
    {
        .name = TYPE_AUDIO_MYNOS,
        .parent = TYPE_AUDIO_MIXENG_BACKEND,
        .instance_size = sizeof(AudioMynos),
        .class_init = audio_mynos_class_init,
    },
};

DEFINE_TYPES(audio_types)
module_obj(TYPE_AUDIO_MYNOS);
