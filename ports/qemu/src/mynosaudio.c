/*
 * QEMU's sound on MyNOS (ports/qemu, doc/decisions/qemu.md): a stream of
 * soundd (sound/1, services/sound) whose frames go through a ring shared
 * with it (mynos_sound.h). Playing only: no microphone.
 *
 * MyNOS team, 2026. GPL 2 or later, as QEMU.
 */

#include "qemu/osdep.h"
#include "qemu/module.h"
#include "qemu/audio.h"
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

static void audio_mynos_class_init(ObjectClass *klass, const void *data)
{
    AudioMixengBackendClass *k = AUDIO_MIXENG_BACKEND_CLASS(klass);

    k->max_voices_out = INT_MAX;
    k->max_voices_in = 0;
    k->voice_size_out = sizeof(MynosVoiceOut);
    k->voice_size_in = 0;

    k->init_out = my_init_out;
    k->fini_out = my_fini_out;
    k->write = my_write;
    k->buffer_get_free = my_free;
    k->run_buffer_out = audio_generic_run_buffer_out;
    k->enable_out = my_enable_out;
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
