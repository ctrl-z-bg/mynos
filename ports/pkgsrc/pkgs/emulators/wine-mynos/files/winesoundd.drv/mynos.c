/*
 * Wine's sound on MyNOS (unixlib): winesoundd.drv, mmdevapi's driver for
 * soundd (sound/1, MyNOS's services/sound), mynos-m3mx.35.
 *
 * Playing: a stream of soundd's whose frames go through a ring shared with
 * it (mynos_sound.h's mynos_sound_ring), as SDL's and QEMU's sound on
 * MyNOS do: no request for each buffer. The ring's frames are stereo,
 * 16-bit, at the program's own rate (soundd resamples); the driver
 * converts the program's samples (PCM 8, 16, 24 and 32 bits, float; 1 to 8
 * channels, mixed down to two by their speakers) and applies its volumes.
 * Each period (10 ms) the timer moves what the program wrote into the ring,
 * keeping about AHEAD_MS there: soundd takes up to 46 ms at a time. From
 * an empty ring, START_MS first (waiting a few periods for the program),
 * then the call that wakes soundd's card: a card that starts takes more
 * (QEMU's virtio card, the first time, five periods of 23 ms at once: with
 * 100 ms there, 16 ms of silence). The position is soundd's, the frames
 * the card has played.
 *
 * Recording: a recording of soundd's (one program at a time), begun at
 * Start, ended at Stop; a thread of the driver's reads it (soundd's read
 * waits for its frames) into the program's buffer.
 *
 * The rest of wineoss.drv's model (Andrew Eikum, Huw Davies): the local
 * buffer, the getbuf_last protocol, the timer loop.
 *
 * Not here: MIDI (no synthesizer: no MIDI devices), the aux mixer. 32-bit
 * programs (WoW64, mynos-m3mx.31): the thunks at the end, wineoss.drv's.
 *
 * MyNOS team, 2026.
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 */

#if 0
#pragma makedep unix
#endif

#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <pthread.h>

#include "ntstatus.h"
#define WIN32_NO_STATUS
#include "winternl.h"
#include "initguid.h"
#include "audioclient.h"
#include "mmddk.h"

#include "wine/debug.h"
#include "wine/unixlib.h"

#include "../mmdevapi/unixlib.h"

/* ---- soundd's client, in MyNOS's libc (libc.mynos.2.so): as
   mynos-lib/include/mynos_sound.h declares it (the pkgsrc tree has no
   MyNOS headers). mynos_sound_ring is the caller's: its layout is the
   library's ABI, as SDL's and QEMU's binaries have it ---- */
typedef struct {
    int port;
    int stream;
    void *mem;
    unsigned int size;
    void *h;                     /* struct mynos_sound_ring_header * */
    short *ring;
    unsigned int frames, rate;
} mynos_sound_ring;

int mynos_sound_ring_open(mynos_sound_ring *r, int rate, unsigned int frames);
unsigned int mynos_sound_ring_held(mynos_sound_ring *r);
unsigned int mynos_sound_ring_write(mynos_sound_ring *r, const short *pcm, unsigned int n);
int mynos_sound_ring_position(mynos_sound_ring *r, long long *played, long long *queued);
int mynos_sound_ring_pause(mynos_sound_ring *r, int paused);
int mynos_sound_ring_close(mynos_sound_ring *r, int drain);
int mynos_sound_input(int *rate, int *channels, int *recorder);
int mynos_sound_record(int rate, char *why, unsigned int why_size);
int mynos_sound_read(int recording, short *pcm, int frames, int *lost);
int mynos_sound_stop(int id);

WINE_DEFAULT_DEBUG_CHANNEL(soundd);

#define AHEAD_MS 100            /* in the ring, ahead of soundd */
#define START_MS 200            /* in the ring before soundd's card is woken */
#define WAKE_TICKS 3            /* periods waited at most for them */
#define RING_MS 250             /* the ring's size */
#define MIN_RATE 8000           /* soundd's streams and recordings */
#define MAX_RATE 96000
#define MAX_CHANNELS 8

enum kind { K_U8, K_S16, K_S24, K_S32, K_F32 };

struct snd_stream
{
    WAVEFORMATEX *fmt;
    EDataFlow flow;
    UINT flags;
    AUDCLNT_SHAREMODE share;
    HANDLE event;

    BOOL playing, please_quit, discont;
    UINT64 written_frames, last_pos_frames;
    UINT32 period_frames, bufsize_frames, held_frames, tmp_buffer_frames;
    UINT32 lcl_offs_frames;     /* offs into local_buffer where valid data starts */
    REFERENCE_TIME period;

    BYTE *local_buffer, *tmp_buffer;
    INT32 getbuf_last;          /* <0 when using tmp_buffer */

    enum kind kind;
    UINT32 bytes;               /* a sample's */
    float gain[MAX_CHANNELS];   /* the volumes, 0 when muted */
    float left[MAX_CHANNELS], right[MAX_CHANNELS];  /* each channel's share of the two */

    /* playing */
    mynos_sound_ring ring;
    BOOL ring_open;
    UINT32 ahead_frames, start_frames;
    BOOL waking;                /* frames put from an empty ring, soundd not called yet */
    UINT32 ring_gen;            /* the ring's, one more at each reset (a new stream) */
    UINT32 wake_ticks;
    short *conv;                /* frames converted, for the ring */

    /* recording */
    int recording;              /* soundd's, or -1 */
    pthread_t reader;
    BOOL reader_started;

    pthread_mutex_t lock;
};

static const REFERENCE_TIME def_period = 100000;
static const REFERENCE_TIME min_period = 50000;

static ULONG_PTR zero_bits = 0;

static const char render_device[] = "soundd";
static const char capture_device[] = "soundd-microphone";
static const WCHAR render_name[] = {'M','y','N','O','S',' ','s','o','u','n','d',0};
static const WCHAR capture_name[] = {'M','y','N','O','S',' ','m','i','c','r','o','p','h','o','n','e',0};

static NTSTATUS snd_not_implemented(void *args)
{
    return STATUS_SUCCESS;
}

/* copied from kernelbase */
static int muldiv( int a, int b, int c )
{
    LONGLONG ret;

    if (!c) return -1;

    /* We want to deal with a positive divisor to simplify the logic. */
    if (c < 0)
    {
        a = -a;
        c = -c;
    }

    /* If the result is positive, we "add" to round. else, we subtract to round. */
    if ((a < 0 && b < 0) || (a >= 0 && b >= 0))
        ret = (((LONGLONG)a * b) + (c / 2)) / c;
    else
        ret = (((LONGLONG)a * b) - (c / 2)) / c;

    if (ret > 2147483647 || ret < -2147483647) return -1;
    return ret;
}

static void snd_lock(struct snd_stream *stream)
{
    pthread_mutex_lock(&stream->lock);
}

static void snd_unlock(struct snd_stream *stream)
{
    pthread_mutex_unlock(&stream->lock);
}

static NTSTATUS snd_unlock_result(struct snd_stream *stream,
                                  HRESULT *result, HRESULT value)
{
    *result = value;
    snd_unlock(stream);
    return STATUS_SUCCESS;
}

static struct snd_stream *handle_get_stream(stream_handle h)
{
    return (struct snd_stream *)(UINT_PTR)h;
}

static BOOL is_render_device(const char *device)
{
    return !strcmp(device, render_device);
}

/* soundd there: its microphone's rate, 0 for none; -1 without soundd */
static int microphone_rate(void)
{
    int rate = 0, channels = 0, recorder = 0;
    if (mynos_sound_input(&rate, &channels, &recorder) < 0)
        return -1;
    return channels > 0 ? rate : 0;
}

static NTSTATUS snd_test_connect(void *args)
{
    struct test_connect_params *params = args;

    if (microphone_rate() < 0) {
        TRACE("Priority_Unavailable: no soundd\n");
        params->priority = Priority_Unavailable;
    } else
        params->priority = Priority_Preferred;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_process_attach(void *args)
{
#ifdef _WIN64
    if (NtCurrentTeb()->WowTebOffset)
    {
        SYSTEM_BASIC_INFORMATION info;

        NtQuerySystemInformation(SystemEmulationBasicInformation, &info, sizeof(info), NULL);
        zero_bits = (ULONG_PTR)info.HighestUserAddress | 0x7fffffff;
    }
#endif
    return STATUS_SUCCESS;
}

static NTSTATUS snd_main_loop(void *args)
{
    struct main_loop_params *params = args;
    NtSetEvent(params->event, NULL);
    return STATUS_SUCCESS;
}

/* one device each way: soundd's mix, and its microphone if it has one */
static NTSTATUS snd_get_endpoint_ids(void *args)
{
    struct get_endpoint_ids_params *params = args;
    const WCHAR *name = params->flow == eRender ? render_name : capture_name;
    const char *device = params->flow == eRender ? render_device : capture_device;
    unsigned int name_len, device_len, needed, offset;
    int mic = microphone_rate();

    params->num = 0;
    params->default_idx = 0;
    if (mic < 0) {
        params->result = AUDCLNT_E_SERVICE_NOT_RUNNING;
        return STATUS_SUCCESS;
    }
    if (params->flow == eCapture && mic == 0) {
        params->result = S_OK;
        return STATUS_SUCCESS;
    }

    name_len = (params->flow == eRender ? ARRAY_SIZE(render_name) : ARRAY_SIZE(capture_name));
    device_len = strlen(device) + 1;
    offset = sizeof(*params->endpoints);
    needed = offset + name_len * sizeof(WCHAR) + ((device_len + 1) & ~1);
    params->num = 1;
    if (needed > params->size) {
        params->size = needed;
        params->result = HRESULT_FROM_WIN32(ERROR_INSUFFICIENT_BUFFER);
        return STATUS_SUCCESS;
    }
    params->endpoints[0].name = offset;
    memcpy((char *)params->endpoints + offset, name, name_len * sizeof(WCHAR));
    offset += name_len * sizeof(WCHAR);
    params->endpoints[0].device = offset;
    memcpy((char *)params->endpoints + offset, device, device_len);
    params->result = S_OK;
    return STATUS_SUCCESS;
}

static UINT get_channel_mask(unsigned int channels)
{
    switch(channels){
    case 0:
        return 0;
    case 1:
        return KSAUDIO_SPEAKER_MONO;
    case 2:
        return KSAUDIO_SPEAKER_STEREO;
    case 3:
        return KSAUDIO_SPEAKER_STEREO | SPEAKER_LOW_FREQUENCY;
    case 4:
        return KSAUDIO_SPEAKER_QUAD;    /* not _SURROUND */
    case 5:
        return KSAUDIO_SPEAKER_QUAD | SPEAKER_LOW_FREQUENCY;
    case 6:
        return KSAUDIO_SPEAKER_5POINT1; /* not 5POINT1_SURROUND */
    case 7:
        return KSAUDIO_SPEAKER_5POINT1 | SPEAKER_BACK_CENTER;
    case 8:
        return KSAUDIO_SPEAKER_7POINT1_SURROUND; /* Vista deprecates 7POINT1 */
    }
    return 0;
}

/* the sample's kind, or -1 if it is not one the driver converts */
static int get_kind(const WAVEFORMATEX *fmt)
{
    const WAVEFORMATEXTENSIBLE *fmtex = (const WAVEFORMATEXTENSIBLE *)fmt;

    if(fmt->wFormatTag == WAVE_FORMAT_PCM ||
            (fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
             IsEqualGUID(&fmtex->SubFormat, &KSDATAFORMAT_SUBTYPE_PCM))){
        switch(fmt->wBitsPerSample){
        case 8: return K_U8;
        case 16: return K_S16;
        case 24: return K_S24;
        case 32: return K_S32;
        }
        return -1;
    }
    if(fmt->wFormatTag == WAVE_FORMAT_IEEE_FLOAT ||
            (fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
             IsEqualGUID(&fmtex->SubFormat, &KSDATAFORMAT_SUBTYPE_IEEE_FLOAT)))
        return fmt->wBitsPerSample == 32 ? K_F32 : -1;
    return -1;
}

/* S_OK: a format the driver plays or records as it is; S_FALSE: one it
   does not (mmdevapi then offers the mix format) */
static HRESULT check_format(const WAVEFORMATEX *fmt)
{
    if (get_kind(fmt) < 0)
        return S_FALSE;
    if (fmt->nChannels == 0 || fmt->nChannels > MAX_CHANNELS)
        return S_FALSE;
    if (fmt->nSamplesPerSec < MIN_RATE || fmt->nSamplesPerSec > MAX_RATE)
        return S_FALSE;
    if (fmt->nBlockAlign != fmt->nChannels * fmt->wBitsPerSample / 8)
        return S_FALSE;
    return S_OK;
}

static WAVEFORMATEXTENSIBLE *clone_format(const WAVEFORMATEX *fmt)
{
    WAVEFORMATEXTENSIBLE *ret;
    size_t size;

    if(fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE)
        size = sizeof(WAVEFORMATEXTENSIBLE);
    else
        size = sizeof(WAVEFORMATEX);

    ret = malloc(size);
    if(!ret)
        return NULL;

    memcpy(ret, fmt, size);

    ret->Format.cbSize = size - sizeof(WAVEFORMATEX);

    return ret;
}

/* each channel's share of the left and of the right, by its speaker: the
   centre's and the back's at -3 dB, the bass's none; each side's sum then
   made 1 at most (no clipping) */
static void set_downmix(struct snd_stream *stream)
{
    const WAVEFORMATEXTENSIBLE *fmtex = (const WAVEFORMATEXTENSIBLE *)stream->fmt;
    UINT mask = stream->fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE ? fmtex->dwChannelMask : 0;
    unsigned int c, n = stream->fmt->nChannels, bit = 1;
    float sl = 0, sr = 0;

    if (!mask) mask = get_channel_mask(n);
    for (c = 0; c < n; c++) {
        float l = 0.5f, r = 0.5f;             /* a channel of no speaker said */
        while (bit && bit < SPEAKER_RESERVED && !(mask & bit)) bit <<= 1;
        if (bit && bit < SPEAKER_RESERVED) {
            switch (bit) {
            case SPEAKER_FRONT_LEFT: case SPEAKER_FRONT_LEFT_OF_CENTER: l = 1; r = 0; break;
            case SPEAKER_FRONT_RIGHT: case SPEAKER_FRONT_RIGHT_OF_CENTER: l = 0; r = 1; break;
            case SPEAKER_LOW_FREQUENCY: l = 0; r = 0; break;
            case SPEAKER_BACK_LEFT: case SPEAKER_SIDE_LEFT: case SPEAKER_TOP_FRONT_LEFT:
            case SPEAKER_TOP_BACK_LEFT: l = 0.7071f; r = 0; break;
            case SPEAKER_BACK_RIGHT: case SPEAKER_SIDE_RIGHT: case SPEAKER_TOP_FRONT_RIGHT:
            case SPEAKER_TOP_BACK_RIGHT: l = 0; r = 0.7071f; break;
            case SPEAKER_FRONT_CENTER: l = 0.7071f; r = 0.7071f; break;
            default: break;                   /* the back's, the top's centre */
            }
            bit <<= 1;
        }
        stream->left[c] = l; stream->right[c] = r;
    }
    if (n == 1) { stream->left[0] = 1; stream->right[0] = 1; }
    for (c = 0; c < n; c++) { sl += stream->left[c]; sr += stream->right[c]; }
    for (c = 0; c < n; c++) {
        if (sl > 1) stream->left[c] /= sl;
        if (sr > 1) stream->right[c] /= sr;
    }
}

static inline float get_sample(const BYTE *p, enum kind kind)
{
    switch (kind) {
    case K_U8: return (p[0] - 128) / 128.0f;
    case K_S16: return (short)(p[0] | p[1] << 8) / 32768.0f;
    case K_S24: return (int)((UINT)p[0] << 8 | (UINT)p[1] << 16 | (UINT)p[2] << 24) / 2147483648.0f;
    case K_S32: return (int)((UINT)p[0] | (UINT)p[1] << 8 | (UINT)p[2] << 16 | (UINT)p[3] << 24) / 2147483648.0f;
    case K_F32: { float f; memcpy(&f, p, 4); return f; }
    }
    return 0;
}

static inline void put_sample(BYTE *p, enum kind kind, float v)
{
    double d = v < -1 ? -1 : v > 1 ? 1 : v;
    int i;
    switch (kind) {
    case K_U8: p[0] = (BYTE)(int)(d * 127 + 128); break;
    case K_S16: i = (int)(d * 32767); p[0] = i; p[1] = i >> 8; break;
    case K_S24: i = (int)(d * 8388607); p[0] = i; p[1] = i >> 8; p[2] = i >> 16; break;
    case K_S32: i = (int)(d * 2147483647.0); p[0] = i; p[1] = i >> 8; p[2] = i >> 16; p[3] = i >> 24; break;
    case K_F32: { float f = (float)d; memcpy(p, &f, 4); break; }
    }
}

static inline short to_s16(float v)
{
    int i = (int)(v * 32767.0f);
    return i > 32767 ? 32767 : i < -32768 ? -32768 : i;
}

/* n of the program's frames into the ring's (stereo, 16-bit) */
static void convert_out(struct snd_stream *stream, const BYTE *src, short *dst, UINT32 n)
{
    unsigned int c, ch = stream->fmt->nChannels, b = stream->bytes;
    UINT32 i;

    for (i = 0; i < n; i++, src += stream->fmt->nBlockAlign) {
        float l = 0, r = 0;
        for (c = 0; c < ch; c++) {
            float s = get_sample(src + c * b, stream->kind) * stream->gain[c];
            l += s * stream->left[c];
            r += s * stream->right[c];
        }
        dst[2 * i] = to_s16(l);
        dst[2 * i + 1] = to_s16(r);
    }
}

/* n of soundd's frames (stereo, 16-bit) into the program's */
static void convert_in(struct snd_stream *stream, const short *src, BYTE *dst, UINT32 n)
{
    unsigned int c, ch = stream->fmt->nChannels, b = stream->bytes;
    UINT32 i;

    for (i = 0; i < n; i++, dst += stream->fmt->nBlockAlign) {
        float l = src[2 * i] / 32768.0f, r = src[2 * i + 1] / 32768.0f;
        for (c = 0; c < ch; c++) {
            float v = ch == 1 ? (l + r) / 2 : c == 0 ? l : c == 1 ? r : 0;
            put_sample(dst + c * b, stream->kind, v * stream->gain[c]);
        }
    }
}

static void silence_buffer(struct snd_stream *stream, BYTE *buffer, UINT32 frames)
{
    memset(buffer, stream->kind == K_U8 ? 128 : 0, frames * stream->fmt->nBlockAlign);
}

static NTSTATUS snd_create_stream(void *args)
{
    struct create_stream_params *params = args;
    WAVEFORMATEXTENSIBLE *fmtex;
    struct snd_stream *stream;
    SIZE_T size;
    unsigned int c;

    params->result = S_OK;

    if (params->flow == eRender ? !is_render_device(params->device) : strcmp(params->device, capture_device)) {
        params->result = AUDCLNT_E_DEVICE_INVALIDATED;
        return STATUS_SUCCESS;
    }
    if (check_format(params->fmt) != S_OK) {
        params->result = AUDCLNT_E_UNSUPPORTED_FORMAT;
        return STATUS_SUCCESS;
    }

    stream = calloc(1, sizeof(*stream));
    if(!stream){
        params->result = E_OUTOFMEMORY;
        return STATUS_SUCCESS;
    }

    stream->flow = params->flow;
    stream->recording = -1;
    pthread_mutex_init(&stream->lock, NULL);

    fmtex = clone_format(params->fmt);
    if(!fmtex){
        params->result = E_OUTOFMEMORY;
        goto exit;
    }
    stream->fmt = &fmtex->Format;
    stream->kind = get_kind(stream->fmt);
    stream->bytes = stream->fmt->wBitsPerSample / 8;
    for (c = 0; c < MAX_CHANNELS; c++) stream->gain[c] = 1;
    set_downmix(stream);

    stream->period = params->period;
    stream->period_frames = muldiv(params->fmt->nSamplesPerSec, params->period, 10000000);

    stream->bufsize_frames = muldiv(params->duration, params->fmt->nSamplesPerSec, 10000000);
    if(params->share == AUDCLNT_SHAREMODE_EXCLUSIVE)
        stream->bufsize_frames -= stream->bufsize_frames % stream->period_frames;
    size = stream->bufsize_frames * params->fmt->nBlockAlign;
    if(NtAllocateVirtualMemory(GetCurrentProcess(), (void **)&stream->local_buffer, zero_bits,
                               &size, MEM_COMMIT, PAGE_READWRITE)){
        params->result = E_OUTOFMEMORY;
        goto exit;
    }

    if (stream->flow == eRender) {
        unsigned int rate = params->fmt->nSamplesPerSec, frames = rate * RING_MS / 1000;
        stream->ahead_frames = rate * AHEAD_MS / 1000;
        stream->start_frames = rate * START_MS / 1000;
        stream->conv = malloc(frames * 4);
        if (!stream->conv) {
            params->result = E_OUTOFMEMORY;
            goto exit;
        }
        if (mynos_sound_ring_open(&stream->ring, rate, frames) < 0) {
            WARN("no stream of soundd's\n");
            params->result = AUDCLNT_E_DEVICE_INVALIDATED;
            goto exit;
        }
        stream->ring_open = TRUE;
    }

    stream->share = params->share;
    stream->flags = params->flags;

exit:
    if(FAILED(params->result)){
        if(stream->local_buffer){
            size = 0;
            NtFreeVirtualMemory(GetCurrentProcess(), (void **)&stream->local_buffer, &size, MEM_RELEASE);
        }
        free(stream->conv);
        pthread_mutex_destroy(&stream->lock);
        free(stream->fmt);
        free(stream);
    }else{
        *params->channel_count = params->fmt->nChannels;
        *params->stream = (stream_handle)(UINT_PTR)stream;
    }

    return STATUS_SUCCESS;
}

/* the recording ended, its thread gone (the lock not held) */
static void end_recording(struct snd_stream *stream)
{
    int rec;
    BOOL started;

    snd_lock(stream);
    rec = stream->recording;
    started = stream->reader_started;
    stream->recording = -1;
    stream->reader_started = FALSE;
    snd_unlock(stream);
    if (rec >= 0)
        mynos_sound_stop(rec);              /* its read answers at once */
    if (started)
        pthread_join(stream->reader, NULL);
}

static NTSTATUS snd_release_stream(void *args)
{
    struct release_stream_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);
    SIZE_T size;

    if(params->timer_thread){
        stream->please_quit = TRUE;
        NtWaitForSingleObject(params->timer_thread, FALSE, NULL);
        NtClose(params->timer_thread);
    }

    end_recording(stream);
    if (stream->ring_open)
        mynos_sound_ring_close(&stream->ring, 0);
    if(stream->local_buffer){
        size = 0;
        NtFreeVirtualMemory(GetCurrentProcess(), (void **)&stream->local_buffer, &size, MEM_RELEASE);
    }
    if(stream->tmp_buffer){
        size = 0;
        NtFreeVirtualMemory(GetCurrentProcess(), (void **)&stream->tmp_buffer, &size, MEM_RELEASE);
    }
    free(stream->conv);
    free(stream->fmt);
    pthread_mutex_destroy(&stream->lock);
    free(stream);

    params->result = S_OK;
    return STATUS_SUCCESS;
}

/* the recording's thread: soundd's frames into the program's buffer, until
   the recording ends (stopped, or its source gone) */
static void *reader_main(void *arg)
{
    struct snd_stream *stream = arg;
    int rec, chunk = stream->fmt->nSamplesPerSec / 50, n, lost;    /* 20 ms */
    short *pcm = malloc(chunk * 4);

    if (!pcm) return NULL;
    snd_lock(stream);
    rec = stream->recording;
    snd_unlock(stream);
    while ((n = mynos_sound_read(rec, pcm, chunk, &lost)) >= 0) {
        UINT32 done = 0;
        snd_lock(stream);
        if (lost) stream->discont = TRUE;
        while (done < (UINT32)n) {
            UINT32 pos = (stream->lcl_offs_frames + stream->held_frames) % stream->bufsize_frames;
            UINT32 k = min((UINT32)n - done, stream->bufsize_frames - pos);
            convert_in(stream, pcm + 2 * done, stream->local_buffer + pos * stream->fmt->nBlockAlign, k);
            stream->held_frames += k;
            done += k;
            if (stream->held_frames > stream->bufsize_frames) {    /* the oldest go */
                UINT32 over = stream->held_frames - stream->bufsize_frames;
                WARN("Overflow of unread data\n");
                stream->lcl_offs_frames = (stream->lcl_offs_frames + over) % stream->bufsize_frames;
                stream->written_frames += over;
                stream->held_frames = stream->bufsize_frames;
                stream->discont = TRUE;
            }
        }
        snd_unlock(stream);
    }
    free(pcm);
    return NULL;
}

static NTSTATUS snd_start(void *args)
{
    struct start_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);

    snd_lock(stream);

    if((stream->flags & AUDCLNT_STREAMFLAGS_EVENTCALLBACK) && !stream->event)
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_EVENTHANDLE_NOT_SET);

    if(stream->playing)
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_NOT_STOPPED);

    if (stream->flow == eCapture) {
        char why[80];
        sigset_t all, old;
        stream->recording = mynos_sound_record(stream->fmt->nSamplesPerSec, why, sizeof(why));
        if (stream->recording < 0) {
            WARN("no recording: %s\n", why);
            return snd_unlock_result(stream, &params->result, AUDCLNT_E_DEVICE_IN_USE);
        }
        /* (Wine's signals not in a thread that is not Wine's) */
        sigfillset(&all);
        pthread_sigmask(SIG_BLOCK, &all, &old);
        stream->reader_started = !pthread_create(&stream->reader, NULL, reader_main, stream);
        pthread_sigmask(SIG_SETMASK, &old, NULL);
        if (!stream->reader_started) {
            mynos_sound_stop(stream->recording);
            stream->recording = -1;
            return snd_unlock_result(stream, &params->result, E_OUTOFMEMORY);
        }
    } else if (stream->ring_open)
        mynos_sound_ring_pause(&stream->ring, 0);

    stream->playing = TRUE;

    return snd_unlock_result(stream, &params->result, S_OK);
}

static NTSTATUS snd_stop(void *args)
{
    struct stop_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);

    snd_lock(stream);

    if(!stream->playing)
        return snd_unlock_result(stream, &params->result, S_FALSE);

    stream->playing = FALSE;
    if (stream->flow == eRender && stream->ring_open)
        mynos_sound_ring_pause(&stream->ring, 1);     /* what the ring holds waits */
    snd_unlock(stream);

    if (stream->flow == eCapture)
        end_recording(stream);
    params->result = S_OK;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_reset(void *args)
{
    struct reset_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);

    snd_lock(stream);

    if(stream->playing)
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_NOT_STOPPED);

    if(stream->getbuf_last)
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_BUFFER_OPERATION_PENDING);

    if(stream->flow == eRender){
        /* what the ring holds goes too: a new stream */
        if (stream->ring_open) {
            unsigned int rate = stream->ring.rate, frames = stream->ring.frames;
            mynos_sound_ring_close(&stream->ring, 0);
            stream->ring_open = mynos_sound_ring_open(&stream->ring, rate, frames) == 0;
            stream->ring_gen++;
            if (!stream->ring_open)
                WARN("no stream of soundd's after the reset\n");
        }
        stream->written_frames = 0;
        stream->last_pos_frames = 0;
        stream->waking = FALSE;
    }else{
        stream->written_frames += stream->held_frames;
    }
    stream->held_frames = 0;
    stream->lcl_offs_frames = 0;

    return snd_unlock_result(stream, &params->result, S_OK);
}

/* what the program wrote into the ring, up to ahead_frames there
   (start_frames from an empty one); TRUE: soundd's card to wake now */
static BOOL snd_write_data(struct snd_stream *stream)
{
    unsigned int in_ring = mynos_sound_ring_held(&stream->ring), done = 0, limit;
    UINT32 n;

    if (in_ring == 0 && !stream->waking) {
        stream->waking = TRUE;
        stream->wake_ticks = 0;
    }
    limit = stream->waking ? stream->start_frames : stream->ahead_frames;
    n = in_ring < limit ? min(stream->held_frames, limit - in_ring) : 0;
    while (done < n) {
        UINT32 offs = (stream->lcl_offs_frames + done) % stream->bufsize_frames;
        UINT32 k = min(n - done, stream->bufsize_frames - offs);
        convert_out(stream, stream->local_buffer + offs * stream->fmt->nBlockAlign,
                    stream->conv + 2 * done, k);
        done += k;
    }
    if (n) {
        n = mynos_sound_ring_write(&stream->ring, stream->conv, n);     /* (all: the ring has room) */
        stream->lcl_offs_frames = (stream->lcl_offs_frames + n) % stream->bufsize_frames;
        stream->held_frames -= n;
        in_ring += n;
    }
    /* soundd rests its card after a while of silence, and frames put in a
       ring do not wake it: only a call does, once there are enough */
    TRACE("held %u, put %u, in the ring %u%s\n", stream->held_frames, n, in_ring,
          stream->waking ? " (waking)" : "");
    if (stream->waking && in_ring > 0 &&
            (in_ring >= stream->start_frames || ++stream->wake_ticks >= WAKE_TICKS)) {
        stream->waking = FALSE;
        return TRUE;
    }
    return FALSE;
}

/* (a step of the timer's that took over 30 ms: which, for the warning) */
static LONGLONG step_ms(LARGE_INTEGER *t, const char *what)
{
    LARGE_INTEGER now;
    LONGLONG ms;
    NtQueryPerformanceCounter(&now, NULL);
    ms = (now.QuadPart - t->QuadPart) / 10000;
    if (ms > 30)
        WARN("the timer's %s took %d ms\n", what, (int)ms);
    *t = now;
    return ms;
}

static NTSTATUS snd_timer_loop(void *args)
{
    struct timer_loop_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);
    LARGE_INTEGER delay, now, next, t;
    mynos_sound_ring ring;
    HANDLE event;
    BOOL wake;
    int adjust;

    snd_lock(stream);

    delay.QuadPart = -stream->period;
    NtQueryPerformanceCounter(&now, NULL);
    next.QuadPart = now.QuadPart + stream->period;
    t = now;

    while(!stream->please_quit){
        /* (recording: its thread fills the buffer) */
        wake = stream->playing && stream->flow == eRender && stream->ring_open &&
               (stream->held_frames || stream->waking) && snd_write_data(stream);
        ring = stream->ring;
        event = stream->event;
        snd_unlock(stream);
        /* requests, soundd's and wineserver's, not with the lock, which the
           program's calls take */
        step_ms(&t, "ring work");
        if(wake) {
            mynos_sound_ring_pause(&ring, 0);
            step_ms(&t, "wake call");
        }
        if(event) {
            NtSetEvent(event, NULL);
            step_ms(&t, "event");
        }

        NtDelayExecution(FALSE, &delay);
        if (step_ms(&t, "sleep") > 30)
            WARN("(asked %d ms)\n", (int)(-delay.QuadPart / 10000));

        snd_lock(stream);
        step_ms(&t, "lock");
        NtQueryPerformanceCounter(&now, NULL);
        adjust = next.QuadPart - now.QuadPart;
        if (adjust < -300000)
            WARN("the timer %d ms late\n", (int)(-adjust / 10000));
        if(adjust > stream->period / 2)
            adjust = stream->period / 2;
        else if(adjust < -stream->period / 2)
            adjust = -stream->period / 2;
        delay.QuadPart = -(stream->period + adjust);
        next.QuadPart += stream->period;
    }

    snd_unlock(stream);

    return STATUS_SUCCESS;
}

static NTSTATUS snd_get_render_buffer(void *args)
{
    struct get_render_buffer_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);
    UINT32 write_pos, frames = params->frames;
    BYTE **data = params->data;
    SIZE_T size;

    snd_lock(stream);

    if(stream->getbuf_last)
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_OUT_OF_ORDER);

    if(!frames)
        return snd_unlock_result(stream, &params->result, S_OK);

    if(stream->held_frames + frames > stream->bufsize_frames)
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_BUFFER_TOO_LARGE);

    write_pos =
        (stream->lcl_offs_frames + stream->held_frames) % stream->bufsize_frames;
    if(write_pos + frames > stream->bufsize_frames){
        if(stream->tmp_buffer_frames < frames){
            if(stream->tmp_buffer){
                size = 0;
                NtFreeVirtualMemory(GetCurrentProcess(), (void **)&stream->tmp_buffer, &size, MEM_RELEASE);
                stream->tmp_buffer = NULL;
            }
            size = frames * stream->fmt->nBlockAlign;
            if(NtAllocateVirtualMemory(GetCurrentProcess(), (void **)&stream->tmp_buffer, zero_bits,
                                       &size, MEM_COMMIT, PAGE_READWRITE)){
                stream->tmp_buffer_frames = 0;
                return snd_unlock_result(stream, &params->result, E_OUTOFMEMORY);
            }
            stream->tmp_buffer_frames = frames;
        }
        *data = stream->tmp_buffer;
        stream->getbuf_last = -frames;
    }else{
        *data = stream->local_buffer + write_pos * stream->fmt->nBlockAlign;
        stream->getbuf_last = frames;
    }

    silence_buffer(stream, *data, frames);

    return snd_unlock_result(stream, &params->result, S_OK);
}

static void snd_wrap_buffer(struct snd_stream *stream, BYTE *buffer, UINT32 written_frames)
{
    UINT32 write_offs_frames =
        (stream->lcl_offs_frames + stream->held_frames) % stream->bufsize_frames;
    UINT32 write_offs_bytes = write_offs_frames * stream->fmt->nBlockAlign;
    UINT32 chunk_frames = stream->bufsize_frames - write_offs_frames;
    UINT32 chunk_bytes = chunk_frames * stream->fmt->nBlockAlign;
    UINT32 written_bytes = written_frames * stream->fmt->nBlockAlign;

    if(written_bytes <= chunk_bytes){
        memcpy(stream->local_buffer + write_offs_bytes, buffer, written_bytes);
    }else{
        memcpy(stream->local_buffer + write_offs_bytes, buffer, chunk_bytes);
        memcpy(stream->local_buffer, buffer + chunk_bytes,
                written_bytes - chunk_bytes);
    }
}

static NTSTATUS snd_release_render_buffer(void *args)
{
    struct release_render_buffer_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);
    UINT32 written_frames = params->written_frames;
    UINT flags = params->flags;
    BYTE *buffer;

    snd_lock(stream);

    if(!written_frames){
        stream->getbuf_last = 0;
        return snd_unlock_result(stream, &params->result, S_OK);
    }

    if(!stream->getbuf_last)
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_OUT_OF_ORDER);

    if(written_frames > (stream->getbuf_last >= 0 ? stream->getbuf_last : -stream->getbuf_last))
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_INVALID_SIZE);

    if(stream->getbuf_last >= 0)
        buffer = stream->local_buffer + stream->fmt->nBlockAlign *
          ((stream->lcl_offs_frames + stream->held_frames) % stream->bufsize_frames);
    else
        buffer = stream->tmp_buffer;

    if(flags & AUDCLNT_BUFFERFLAGS_SILENT)
        silence_buffer(stream, buffer, written_frames);

    if(stream->getbuf_last < 0)
        snd_wrap_buffer(stream, buffer, written_frames);

    stream->held_frames += written_frames;
    stream->written_frames += written_frames;
    stream->getbuf_last = 0;

    return snd_unlock_result(stream, &params->result, S_OK);
}

static NTSTATUS snd_get_capture_buffer(void *args)
{
    struct get_capture_buffer_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);
    UINT64 *devpos = params->devpos, *qpcpos = params->qpcpos;
    UINT32 *frames = params->frames;
    UINT *flags = params->flags;
    BYTE **data = params->data;
    SIZE_T size;

    snd_lock(stream);

    if(stream->getbuf_last)
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_OUT_OF_ORDER);

    if(stream->held_frames < stream->period_frames){
        *frames = 0;
        return snd_unlock_result(stream, &params->result, AUDCLNT_S_BUFFER_EMPTY);
    }

    *flags = stream->discont ? AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY : 0;
    stream->discont = FALSE;

    *frames = stream->period_frames;

    if(stream->lcl_offs_frames + *frames > stream->bufsize_frames){
        UINT32 chunk_bytes, offs_bytes, frames_bytes;
        if(stream->tmp_buffer_frames < *frames){
            if(stream->tmp_buffer){
                size = 0;
                NtFreeVirtualMemory(GetCurrentProcess(), (void **)&stream->tmp_buffer, &size, MEM_RELEASE);
                stream->tmp_buffer = NULL;
            }
            size = *frames * stream->fmt->nBlockAlign;
            if(NtAllocateVirtualMemory(GetCurrentProcess(), (void **)&stream->tmp_buffer, zero_bits,
                                       &size, MEM_COMMIT, PAGE_READWRITE)){
                stream->tmp_buffer_frames = 0;
                return snd_unlock_result(stream, &params->result, E_OUTOFMEMORY);
            }
            stream->tmp_buffer_frames = *frames;
        }

        *data = stream->tmp_buffer;
        chunk_bytes = (stream->bufsize_frames - stream->lcl_offs_frames) *
            stream->fmt->nBlockAlign;
        offs_bytes = stream->lcl_offs_frames * stream->fmt->nBlockAlign;
        frames_bytes = *frames * stream->fmt->nBlockAlign;
        memcpy(stream->tmp_buffer, stream->local_buffer + offs_bytes, chunk_bytes);
        memcpy(stream->tmp_buffer + chunk_bytes, stream->local_buffer,
                frames_bytes - chunk_bytes);
    }else
        *data = stream->local_buffer +
            stream->lcl_offs_frames * stream->fmt->nBlockAlign;

    stream->getbuf_last = *frames;

    if(devpos)
       *devpos = stream->written_frames;
    if(qpcpos){
        LARGE_INTEGER stamp, freq;
        NtQueryPerformanceCounter(&stamp, &freq);
        *qpcpos = (stamp.QuadPart * (INT64)10000000) / freq.QuadPart;
    }

    return snd_unlock_result(stream, &params->result, *frames ? S_OK : AUDCLNT_S_BUFFER_EMPTY);
}

static NTSTATUS snd_release_capture_buffer(void *args)
{
    struct release_capture_buffer_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);
    UINT32 done = params->done;

    snd_lock(stream);

    if(!done){
        stream->getbuf_last = 0;
        return snd_unlock_result(stream, &params->result, S_OK);
    }

    if(!stream->getbuf_last)
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_OUT_OF_ORDER);

    if(stream->getbuf_last != done)
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_INVALID_SIZE);

    stream->written_frames += done;
    stream->held_frames -= done;
    stream->lcl_offs_frames += done;
    stream->lcl_offs_frames %= stream->bufsize_frames;
    stream->getbuf_last = 0;

    return snd_unlock_result(stream, &params->result, S_OK);
}

static NTSTATUS snd_is_format_supported(void *args)
{
    struct is_format_supported_params *params = args;

    if (params->flow == eRender ? !is_render_device(params->device) : strcmp(params->device, capture_device)) {
        params->result = AUDCLNT_E_DEVICE_INVALIDATED;
        return STATUS_SUCCESS;
    }
    params->result = check_format(params->fmt_in);
    return STATUS_SUCCESS;
}

/* stereo float at 48000 Hz to play; the microphone's rate to record */
static NTSTATUS snd_get_mix_format(void *args)
{
    struct get_mix_format_params *params = args;
    WAVEFORMATEXTENSIBLE *fmt = params->fmt;
    int rate = 48000;

    if(params->flow != eRender && params->flow != eCapture){
        params->result = E_UNEXPECTED;
        return STATUS_SUCCESS;
    }
    if (params->flow == eCapture) {
        int mic = microphone_rate();
        if (mic >= MIN_RATE && mic <= MAX_RATE) rate = mic;
    }

    fmt->Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
    fmt->Format.wBitsPerSample = 32;
    fmt->SubFormat = KSDATAFORMAT_SUBTYPE_IEEE_FLOAT;
    fmt->Format.nChannels = 2;
    fmt->Format.nSamplesPerSec = rate;
    fmt->dwChannelMask = KSAUDIO_SPEAKER_STEREO;
    fmt->Format.nBlockAlign = (fmt->Format.wBitsPerSample * fmt->Format.nChannels) / 8;
    fmt->Format.nAvgBytesPerSec = fmt->Format.nSamplesPerSec * fmt->Format.nBlockAlign;
    fmt->Samples.wValidBitsPerSample = fmt->Format.wBitsPerSample;
    fmt->Format.cbSize = sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX);

    params->result = S_OK;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_get_device_period(void *args)
{
    struct get_device_period_params *params = args;

    if (params->def_period)
        *params->def_period = def_period;
    if (params->min_period)
        *params->min_period = min_period;

    params->result = S_OK;

    return STATUS_SUCCESS;
}

static NTSTATUS snd_get_buffer_size(void *args)
{
    struct get_buffer_size_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);

    snd_lock(stream);

    *params->frames = stream->bufsize_frames;

    return snd_unlock_result(stream, &params->result, S_OK);
}

static NTSTATUS snd_get_latency(void *args)
{
    struct get_latency_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);

    snd_lock(stream);

    /* a period, and what the ring keeps ahead of soundd */
    *params->latency = stream->period + (stream->flow == eRender ? AHEAD_MS * 10000 : 0);

    return snd_unlock_result(stream, &params->result, S_OK);
}

static NTSTATUS snd_get_current_padding(void *args)
{
    struct get_current_padding_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);

    snd_lock(stream);

    *params->padding = stream->held_frames;

    return snd_unlock_result(stream, &params->result, S_OK);
}

static NTSTATUS snd_get_next_packet_size(void *args)
{
    struct get_next_packet_size_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);
    UINT32 *frames = params->frames;

    snd_lock(stream);

    *frames = stream->held_frames < stream->period_frames ? 0 : stream->period_frames;

    return snd_unlock_result(stream, &params->result, S_OK);
}

static NTSTATUS snd_get_frequency(void *args)
{
    struct get_frequency_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);
    UINT64 *freq = params->freq;

    snd_lock(stream);

    if(stream->share == AUDCLNT_SHAREMODE_SHARED)
        *freq = (UINT64)stream->fmt->nSamplesPerSec * stream->fmt->nBlockAlign;
    else
        *freq = stream->fmt->nSamplesPerSec;

    return snd_unlock_result(stream, &params->result, S_OK);
}

/* playing: the frames the card has played (soundd's count: a request);
   recording: those taken from soundd */
static NTSTATUS snd_get_position(void *args)
{
    struct get_position_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);
    UINT64 *pos = params->pos, *qpctime = params->qpctime;

    if (params->device) {
        FIXME("Device position reporting not implemented\n");
        params->result = E_NOTIMPL;
        return STATUS_SUCCESS;
    }

    if(stream->flow == eRender){
        /* soundd's count, asked without the lock: the timer moves frames
           into the ring meanwhile, whatever soundd's answer waits for
           (the ring's handle copied: its port and stream) */
        mynos_sound_ring copy;
        long long played = -1, queued;
        BOOL open;
        UINT32 gen;
        UINT64 given;
        snd_lock(stream);
        copy = stream->ring;
        open = stream->ring_open;
        gen = stream->ring_gen;
        snd_unlock(stream);
        if (open) {
            LARGE_INTEGER t0, t1;
            NtQueryPerformanceCounter(&t0, NULL);
            if (mynos_sound_ring_position(&copy, &played, &queued) < 0)
                played = -1;
            NtQueryPerformanceCounter(&t1, NULL);
            if (t1.QuadPart - t0.QuadPart > 500000)
                WARN("soundd's position answered in %d ms\n", (int)((t1.QuadPart - t0.QuadPart) / 10000));
        }
        snd_lock(stream);
        given = stream->written_frames - stream->held_frames;   /* to soundd */
        if (played >= 0 && stream->ring_open && stream->ring_gen == gen)
            *pos = (UINT64)played < given ? (UINT64)played : given;
        else
            *pos = given - (stream->ring_open ? mynos_sound_ring_held(&stream->ring) : 0);
        if(*pos < stream->last_pos_frames)
            *pos = stream->last_pos_frames;
    }else{
        snd_lock(stream);
        *pos = stream->written_frames + stream->held_frames;
    }

    stream->last_pos_frames = *pos;

    TRACE("returning: %s\n", wine_dbgstr_longlong(*pos));
    if(stream->share == AUDCLNT_SHAREMODE_SHARED)
        *pos *= stream->fmt->nBlockAlign;

    if(qpctime){
        LARGE_INTEGER stamp, freq;
        NtQueryPerformanceCounter(&stamp, &freq);
        *qpctime = (stamp.QuadPart * (INT64)10000000) / freq.QuadPart;
    }

    return snd_unlock_result(stream, &params->result, S_OK);
}

/* each channel's volume, the session's and the master's: applied as the
   samples are converted */
static NTSTATUS snd_set_volumes(void *args)
{
    struct set_volumes_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);
    UINT16 i;

    snd_lock(stream);
    for (i = 0; i < stream->fmt->nChannels && i < MAX_CHANNELS; ++i)
        stream->gain[i] = params->master_volume * params->volumes[i] * params->session_volumes[i];
    snd_unlock(stream);

    return STATUS_SUCCESS;
}

static NTSTATUS snd_set_event_handle(void *args)
{
    struct set_event_handle_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);

    snd_lock(stream);

    if(!(stream->flags & AUDCLNT_STREAMFLAGS_EVENTCALLBACK))
        return snd_unlock_result(stream, &params->result, AUDCLNT_E_EVENTHANDLE_NOT_EXPECTED);

    if (stream->event){
        FIXME("called twice\n");
        return snd_unlock_result(stream, &params->result, HRESULT_FROM_WIN32(ERROR_INVALID_NAME));
    }

    stream->event = params->event;

    return snd_unlock_result(stream, &params->result, S_OK);
}

static NTSTATUS snd_is_started(void *args)
{
    struct is_started_params *params = args;
    struct snd_stream *stream = handle_get_stream(params->stream);

    snd_lock(stream);

    return snd_unlock_result(stream, &params->result, stream->playing ? S_OK : S_FALSE);
}

static NTSTATUS snd_get_prop_value(void *args)
{
    struct get_prop_value_params *params = args;

    params->result = E_NOTIMPL;

    return STATUS_SUCCESS;
}

static NTSTATUS snd_get_loopback_capture_device(void *args)
{
    struct get_loopback_capture_device_params *params = args;

    params->result = E_NOTIMPL;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_set_sample_rate(void *args)
{
    struct set_sample_rate_params *params = args;

    params->result = E_NOTIMPL;
    return STATUS_SUCCESS;
}

/* MIDI: no synthesizer, no devices. The driver is mmdevapi's MIDI driver
   too (midi_get_driver names none): its load fails, so mmdevapi starts no
   thread waiting on midi_notify_wait */
static NTSTATUS snd_midi_init(void *args)
{
    struct midi_init_params *params = args;

    *params->err = DRV_FAILURE;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_midi_out_message(void *args)
{
    struct midi_out_message_params *params = args;

    params->notify->send_notify = FALSE;
    *params->err = params->msg == MODM_GETNUMDEVS ? 0 : MMSYSERR_BADDEVICEID;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_midi_in_message(void *args)
{
    struct midi_in_message_params *params = args;

    params->notify->send_notify = FALSE;
    *params->err = params->msg == MIDM_GETNUMDEVS ? 0 : MMSYSERR_BADDEVICEID;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_midi_notify_wait(void *args)
{
    struct midi_notify_wait_params *params = args;

    params->notify->send_notify = FALSE;
    *params->quit = TRUE;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_aux_message(void *args)
{
    struct aux_message_params *params = args;

    switch (params->msg)
    {
    case DRVM_INIT:
    case DRVM_EXIT:
    case DRVM_ENABLE:
    case DRVM_DISABLE:
    case AUXDM_GETNUMDEVS:
        *params->err = 0;
        break;
    default:
        *params->err = MMSYSERR_BADDEVICEID;
        break;
    }
    return STATUS_SUCCESS;
}

const unixlib_entry_t __wine_unix_call_funcs[] =
{
    snd_process_attach,
    snd_not_implemented,
    snd_main_loop,
    snd_get_endpoint_ids,
    snd_create_stream,
    snd_release_stream,
    snd_start,
    snd_stop,
    snd_reset,
    snd_timer_loop,
    snd_get_render_buffer,
    snd_release_render_buffer,
    snd_get_capture_buffer,
    snd_release_capture_buffer,
    snd_is_format_supported,
    snd_get_loopback_capture_device,
    snd_get_mix_format,
    snd_get_device_period,
    snd_get_buffer_size,
    snd_get_latency,
    snd_get_current_padding,
    snd_get_next_packet_size,
    snd_get_frequency,
    snd_get_position,
    snd_set_volumes,
    snd_set_event_handle,
    snd_set_sample_rate,
    snd_test_connect,
    snd_is_started,
    snd_get_prop_value,
    snd_not_implemented,        /* midi_get_driver: none named, this one */
    snd_midi_init,
    snd_not_implemented,        /* midi_release */
    snd_midi_out_message,
    snd_midi_in_message,
    snd_midi_notify_wait,
    snd_aux_message,
};

C_ASSERT(ARRAYSIZE(__wine_unix_call_funcs) == funcs_count);

/* ---- 32-bit programs (WoW64): the calls with pointers of 32 bits,
   as wineoss.drv has them ---- */
#ifdef _WIN64

typedef UINT PTR32;

static NTSTATUS snd_wow64_test_connect(void *args)
{
    struct
    {
        PTR32 name;
        enum driver_priority priority;
    } *params32 = args;
    struct test_connect_params params =
    {
        .name = ULongToPtr(params32->name),
    };
    snd_test_connect(&params);
    params32->priority = params.priority;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_main_loop(void *args)
{
    struct
    {
        PTR32 event;
    } *params32 = args;
    struct main_loop_params params =
    {
        .event = ULongToHandle(params32->event)
    };
    return snd_main_loop(&params);
}

static NTSTATUS snd_wow64_get_endpoint_ids(void *args)
{
    struct
    {
        EDataFlow flow;
        PTR32 endpoints;
        unsigned int size;
        HRESULT result;
        unsigned int num;
        unsigned int default_idx;
    } *params32 = args;
    struct get_endpoint_ids_params params =
    {
        .flow = params32->flow,
        .endpoints = ULongToPtr(params32->endpoints),
        .size = params32->size
    };
    snd_get_endpoint_ids(&params);
    params32->size = params.size;
    params32->result = params.result;
    params32->num = params.num;
    params32->default_idx = params.default_idx;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_create_stream(void *args)
{
    struct
    {
        PTR32 name;
        PTR32 device;
        EDataFlow flow;
        AUDCLNT_SHAREMODE share;
        UINT flags;
        REFERENCE_TIME duration;
        REFERENCE_TIME period;
        PTR32 fmt;
        HRESULT result;
        PTR32 channel_count;
        PTR32 stream;
    } *params32 = args;
    struct create_stream_params params =
    {
        .name = ULongToPtr(params32->name),
        .device = ULongToPtr(params32->device),
        .flow = params32->flow,
        .share = params32->share,
        .flags = params32->flags,
        .duration = params32->duration,
        .period = params32->period,
        .fmt = ULongToPtr(params32->fmt),
        .channel_count = ULongToPtr(params32->channel_count),
        .stream = ULongToPtr(params32->stream)
    };
    snd_create_stream(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_release_stream(void *args)
{
    struct
    {
        stream_handle stream;
        PTR32 timer_thread;
        HRESULT result;
    } *params32 = args;
    struct release_stream_params params =
    {
        .stream = params32->stream,
        .timer_thread = ULongToHandle(params32->timer_thread)
    };
    snd_release_stream(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_get_render_buffer(void *args)
{
    struct
    {
        stream_handle stream;
        UINT32 frames;
        HRESULT result;
        PTR32 data;
    } *params32 = args;
    BYTE *data = NULL;
    struct get_render_buffer_params params =
    {
        .stream = params32->stream,
        .frames = params32->frames,
        .data = &data
    };
    snd_get_render_buffer(&params);
    params32->result = params.result;
    *(unsigned int *)ULongToPtr(params32->data) = PtrToUlong(data);
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_get_capture_buffer(void *args)
{
    struct
    {
        stream_handle stream;
        HRESULT result;
        PTR32 data;
        PTR32 frames;
        PTR32 flags;
        PTR32 devpos;
        PTR32 qpcpos;
    } *params32 = args;
    BYTE *data = NULL;
    struct get_capture_buffer_params params =
    {
        .stream = params32->stream,
        .data = &data,
        .frames = ULongToPtr(params32->frames),
        .flags = ULongToPtr(params32->flags),
        .devpos = ULongToPtr(params32->devpos),
        .qpcpos = ULongToPtr(params32->qpcpos)
    };
    snd_get_capture_buffer(&params);
    params32->result = params.result;
    *(unsigned int *)ULongToPtr(params32->data) = PtrToUlong(data);
    return STATUS_SUCCESS;
};

static NTSTATUS snd_wow64_is_format_supported(void *args)
{
    struct
    {
        PTR32 device;
        EDataFlow flow;
        AUDCLNT_SHAREMODE share;
        PTR32 fmt_in;
        HRESULT result;
    } *params32 = args;
    struct is_format_supported_params params =
    {
        .device = ULongToPtr(params32->device),
        .flow = params32->flow,
        .share = params32->share,
        .fmt_in = ULongToPtr(params32->fmt_in),
    };
    snd_is_format_supported(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_get_mix_format(void *args)
{
    struct
    {
        PTR32 device;
        EDataFlow flow;
        PTR32 fmt;
        HRESULT result;
    } *params32 = args;
    struct get_mix_format_params params =
    {
        .device = ULongToPtr(params32->device),
        .flow = params32->flow,
        .fmt = ULongToPtr(params32->fmt)
    };
    snd_get_mix_format(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_get_device_period(void *args)
{
    struct
    {
        PTR32 device;
        EDataFlow flow;
        HRESULT result;
        PTR32 def_period;
        PTR32 min_period;
    } *params32 = args;
    struct get_device_period_params params =
    {
        .device = ULongToPtr(params32->device),
        .flow = params32->flow,
        .def_period = ULongToPtr(params32->def_period),
        .min_period = ULongToPtr(params32->min_period),
    };
    snd_get_device_period(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_get_buffer_size(void *args)
{
    struct
    {
        stream_handle stream;
        HRESULT result;
        PTR32 frames;
    } *params32 = args;
    struct get_buffer_size_params params =
    {
        .stream = params32->stream,
        .frames = ULongToPtr(params32->frames)
    };
    snd_get_buffer_size(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_get_latency(void *args)
{
    struct
    {
        stream_handle stream;
        HRESULT result;
        PTR32 latency;
    } *params32 = args;
    struct get_latency_params params =
    {
        .stream = params32->stream,
        .latency = ULongToPtr(params32->latency)
    };
    snd_get_latency(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_get_current_padding(void *args)
{
    struct
    {
        stream_handle stream;
        HRESULT result;
        PTR32 padding;
    } *params32 = args;
    struct get_current_padding_params params =
    {
        .stream = params32->stream,
        .padding = ULongToPtr(params32->padding)
    };
    snd_get_current_padding(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_get_next_packet_size(void *args)
{
    struct
    {
        stream_handle stream;
        HRESULT result;
        PTR32 frames;
    } *params32 = args;
    struct get_next_packet_size_params params =
    {
        .stream = params32->stream,
        .frames = ULongToPtr(params32->frames)
    };
    snd_get_next_packet_size(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_get_frequency(void *args)
{
    struct
    {
        stream_handle stream;
        HRESULT result;
        PTR32 freq;
    } *params32 = args;
    struct get_frequency_params params =
    {
        .stream = params32->stream,
        .freq = ULongToPtr(params32->freq)
    };
    snd_get_frequency(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_get_position(void *args)
{
    struct
    {
        stream_handle stream;
        BOOL device;
        HRESULT result;
        PTR32 pos;
        PTR32 qpctime;
    } *params32 = args;
    struct get_position_params params =
    {
        .stream = params32->stream,
        .device = params32->device,
        .pos = ULongToPtr(params32->pos),
        .qpctime = ULongToPtr(params32->qpctime)
    };
    snd_get_position(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_set_volumes(void *args)
{
    struct
    {
        stream_handle stream;
        float master_volume;
        PTR32 volumes;
        PTR32 session_volumes;
    } *params32 = args;
    struct set_volumes_params params =
    {
        .stream = params32->stream,
        .master_volume = params32->master_volume,
        .volumes = ULongToPtr(params32->volumes),
        .session_volumes = ULongToPtr(params32->session_volumes),
    };
    return snd_set_volumes(&params);
}

static NTSTATUS snd_wow64_set_event_handle(void *args)
{
    struct
    {
        stream_handle stream;
        PTR32 event;
        HRESULT result;
    } *params32 = args;
    struct set_event_handle_params params =
    {
        .stream = params32->stream,
        .event = ULongToHandle(params32->event)
    };

    snd_set_event_handle(&params);
    params32->result = params.result;
    return STATUS_SUCCESS;
}

/* answered here, in the 32-bit structures: properties and loopback
   capture, none; MIDI, no devices (as the 64-bit ones) */
static NTSTATUS snd_wow64_get_prop_value(void *args)
{
    struct
    {
        PTR32 device;
        EDataFlow flow;
        PTR32 guid;
        PTR32 prop;
        HRESULT result;
        PTR32 value;
        PTR32 buffer;
        PTR32 buffer_size;
    } *params32 = args;
    params32->result = E_NOTIMPL;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_get_loopback_capture_device(void *args)
{
    struct
    {
        PTR32 name;
        PTR32 device;
        PTR32 ret_device;
        UINT32 ret_device_len;
        HRESULT result;
    } *params32 = args;
    params32->result = E_NOTIMPL;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_midi_init(void *args)
{
    struct { PTR32 err; } *params32 = args;
    *(UINT *)ULongToPtr(params32->err) = DRV_FAILURE;
    return STATUS_SUCCESS;
}

struct midi_message_params32
{
    UINT dev_id;
    UINT msg;
    UINT user;
    UINT param_1;
    UINT param_2;
    PTR32 err;
    PTR32 notify;
};

/* (send_notify: notify_context's first field, in both layouts) */
static NTSTATUS snd_wow64_midi_out_message(void *args)
{
    struct midi_message_params32 *params32 = args;
    ((struct notify_context *)ULongToPtr(params32->notify))->send_notify = FALSE;
    *(UINT *)ULongToPtr(params32->err) = params32->msg == MODM_GETNUMDEVS ? 0 : MMSYSERR_BADDEVICEID;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_midi_in_message(void *args)
{
    struct midi_message_params32 *params32 = args;
    ((struct notify_context *)ULongToPtr(params32->notify))->send_notify = FALSE;
    *(UINT *)ULongToPtr(params32->err) = params32->msg == MIDM_GETNUMDEVS ? 0 : MMSYSERR_BADDEVICEID;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_midi_notify_wait(void *args)
{
    struct { PTR32 quit; PTR32 notify; } *params32 = args;
    ((struct notify_context *)ULongToPtr(params32->notify))->send_notify = FALSE;
    *(BOOL *)ULongToPtr(params32->quit) = TRUE;
    return STATUS_SUCCESS;
}

static NTSTATUS snd_wow64_aux_message(void *args)
{
    struct
    {
        UINT dev_id;
        UINT msg;
        UINT user;
        UINT param_1;
        UINT param_2;
        PTR32 err;
    } *params32 = args;
    struct aux_message_params params =
    {
        .dev_id = params32->dev_id,
        .msg = params32->msg,
        .user = params32->user,
        .param_1 = params32->param_1,
        .param_2 = params32->param_2,
        .err = ULongToPtr(params32->err),
    };
    return snd_aux_message(&params);
}

const unixlib_entry_t __wine_unix_call_wow64_funcs[] =
{
    snd_process_attach,
    snd_not_implemented,
    snd_wow64_main_loop,
    snd_wow64_get_endpoint_ids,
    snd_wow64_create_stream,
    snd_wow64_release_stream,
    snd_start,
    snd_stop,
    snd_reset,
    snd_timer_loop,
    snd_wow64_get_render_buffer,
    snd_release_render_buffer,
    snd_wow64_get_capture_buffer,
    snd_release_capture_buffer,
    snd_wow64_is_format_supported,
    snd_wow64_get_loopback_capture_device,
    snd_wow64_get_mix_format,
    snd_wow64_get_device_period,
    snd_wow64_get_buffer_size,
    snd_wow64_get_latency,
    snd_wow64_get_current_padding,
    snd_wow64_get_next_packet_size,
    snd_wow64_get_frequency,
    snd_wow64_get_position,
    snd_wow64_set_volumes,
    snd_wow64_set_event_handle,
    snd_set_sample_rate,        /* (no pointers: the same layout) */
    snd_wow64_test_connect,
    snd_is_started,
    snd_wow64_get_prop_value,
    snd_not_implemented,        /* midi_get_driver */
    snd_wow64_midi_init,
    snd_not_implemented,        /* midi_release */
    snd_wow64_midi_out_message,
    snd_wow64_midi_in_message,
    snd_wow64_midi_notify_wait,
    snd_wow64_aux_message,
};

C_ASSERT(ARRAYSIZE(__wine_unix_call_wow64_funcs) == funcs_count);

#endif /* _WIN64 */
