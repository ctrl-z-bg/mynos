/*
 * Wine's sound on MyNOS, from a Windows program's side (mynos-m3mx.35,
 * ports/wine/check-sound.sh): what the program finds, tones it plays the
 * ways Windows programs play them, a recording. Built with llvm-mingw:
 *   x86_64-w64-mingw32-clang -O2 -o sound.exe sound.c -lole32 -lwinmm -ldsound
 *
 *   sound devices                    the devices winmm and mmdevapi offer
 *   sound waveout HZ SECONDS RATE    a sine through waveOut, 16-bit stereo
 *   sound wasapi HZ SECONDS          a sine through IAudioClient (shared,
 *                                    event-driven, the mix format); its
 *                                    position against the clock, each half second
 *   sound surround HZ SECONDS        5.1 float at 48000 Hz, the sine on the
 *                                    front left only: left heard, right silent
 *   sound dsound HZ SECONDS          a sine through DirectSound: a second's
 *                                    secondary buffer (44100 Hz, 16-bit
 *                                    stereo), looped, SECONDS long
 *   sound wavein SECONDS FILE        a recording through waveIn (44100 Hz,
 *                                    16-bit stereo) into a WAV file
 *
 * Each prints lines "sound: ..."; "FAIL" in one when a call fails.
 *
 * MyNOS team, 2026. GPL 2 or later.
 */
#define COBJMACROS
#include <initguid.h>
#include <windows.h>
#include <mmsystem.h>
#include <mmreg.h>
#include <ks.h>
#include <ksmedia.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <dsound.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

/* (mingw's ksmedia.h declares it, no library defines it) */
static const GUID subtype_float = {0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

static double now_s(void)
{
    LARGE_INTEGER c, f;
    QueryPerformanceCounter(&c); QueryPerformanceFrequency(&f);
    return (double)c.QuadPart / f.QuadPart;
}

static int devices(void)
{
    UINT i, n = waveOutGetNumDevs();
    IMMDeviceEnumerator *e = NULL;
    IMMDevice *d = NULL;
    HRESULT hr;

    printf("sound: waveOut devices %u\n", n);
    for (i = 0; i < n; i++) {
        WAVEOUTCAPSW c;
        if (waveOutGetDevCapsW(i, &c, sizeof(c)) == MMSYSERR_NOERROR)
            printf("sound: waveOut %u: %ls, %u channels\n", i, c.szPname, c.wChannels);
    }
    n = waveInGetNumDevs();
    printf("sound: waveIn devices %u\n", n);
    for (i = 0; i < n; i++) {
        WAVEINCAPSW c;
        if (waveInGetDevCapsW(i, &c, sizeof(c)) == MMSYSERR_NOERROR)
            printf("sound: waveIn %u: %ls\n", i, c.szPname);
    }
    printf("sound: midiOut devices %u\n", midiOutGetNumDevs());
    CoInitialize(NULL);
    hr = CoCreateInstance(&CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL, &IID_IMMDeviceEnumerator, (void **)&e);
    if (FAILED(hr)) { printf("sound: FAIL no IMMDeviceEnumerator %08lx\n", hr); return 1; }
    hr = IMMDeviceEnumerator_GetDefaultAudioEndpoint(e, eRender, eConsole, &d);
    printf("sound: default render endpoint %s (%08lx)\n", SUCCEEDED(hr) ? "yes" : "none", hr);
    if (d) IMMDevice_Release(d), d = NULL;
    hr = IMMDeviceEnumerator_GetDefaultAudioEndpoint(e, eCapture, eConsole, &d);
    printf("sound: default capture endpoint %s (%08lx)\n", SUCCEEDED(hr) ? "yes" : "none", hr);
    if (d) IMMDevice_Release(d);
    IMMDeviceEnumerator_Release(e);
    return 0;
}

/* waveOut: buffers of 100 ms, four queued, refilled as they come back */
static int play_waveout(const WAVEFORMATEX *wf, double hz, double seconds, int only_first)
{
    HWAVEOUT wo;
    HANDLE ev = CreateEventW(NULL, FALSE, FALSE, NULL);
    WAVEHDR h[4];
    UINT bytes = wf->nAvgBytesPerSec / 10, frame = 0, total = (UINT)(seconds * wf->nSamplesPerSec);
    UINT i, c, queued = 0;
    int is_float = wf->wFormatTag == WAVE_FORMAT_EXTENSIBLE &&
        IsEqualGUID(&((WAVEFORMATEXTENSIBLE *)wf)->SubFormat, &subtype_float);
    MMRESULT r = waveOutOpen(&wo, WAVE_MAPPER, wf, (DWORD_PTR)ev, 0, CALLBACK_EVENT);
    double t0;

    if (r != MMSYSERR_NOERROR) { printf("sound: FAIL waveOutOpen %u\n", r); return 1; }
    printf("sound: waveOut open, %lu Hz, %u channels, %u bits%s\n", wf->nSamplesPerSec,
           wf->nChannels, wf->wBitsPerSample, is_float ? " float" : "");
    memset(h, 0, sizeof(h));
    for (i = 0; i < 4; i++) {
        h[i].lpData = malloc(bytes); h[i].dwBufferLength = bytes;
        waveOutPrepareHeader(wo, &h[i], sizeof(h[i]));
        h[i].dwFlags |= WHDR_DONE;
    }
    t0 = now_s();
    while (frame < total || queued) {
        for (i = 0; i < 4; i++) {
            if (!(h[i].dwFlags & WHDR_DONE)) continue;
            if (h[i].dwUser) { h[i].dwUser = 0; queued--; }
            if (frame >= total) continue;
            {
                UINT n = bytes / wf->nBlockAlign, k;
                if (n > total - frame) n = total - frame;
                for (k = 0; k < n; k++, frame++) {
                    float v = 0.4f * (float)sin(2 * M_PI * hz * frame / wf->nSamplesPerSec);
                    for (c = 0; c < wf->nChannels; c++) {
                        float s = (only_first && c) ? 0 : v;
                        if (is_float) ((float *)h[i].lpData)[k * wf->nChannels + c] = s;
                        else ((short *)h[i].lpData)[k * wf->nChannels + c] = (short)(s * 32767);
                    }
                }
                h[i].dwBufferLength = n * wf->nBlockAlign;
                h[i].dwFlags &= ~WHDR_DONE; h[i].dwUser = 1; queued++;
                r = waveOutWrite(wo, &h[i], sizeof(h[i]));
                if (r != MMSYSERR_NOERROR) { printf("sound: FAIL waveOutWrite %u\n", r); return 1; }
            }
        }
        if (frame >= total && !queued) break;     /* (the last back: no event to wait for) */
        if (WaitForSingleObject(ev, 3000) == WAIT_TIMEOUT) {
            MMTIME t; t.wType = TIME_SAMPLES;
            waveOutGetPosition(wo, &t, sizeof(t));
            printf("sound: FAIL waveOut stalled: %u frames written, position %lu, %u buffers out\n",
                   frame, t.u.sample, queued);
            return 1;
        }
    }
    printf("sound: waveOut played %u frames in %.2f s\n", total, now_s() - t0);
    for (i = 0; i < 4; i++) waveOutUnprepareHeader(wo, &h[i], sizeof(h[i]));
    waveOutClose(wo);
    return 0;
}

static int waveout(double hz, double seconds, int rate)
{
    WAVEFORMATEX wf = { WAVE_FORMAT_PCM, 2, rate, rate * 4, 4, 16, 0 };
    return play_waveout(&wf, hz, seconds, 0);
}

static int surround(double hz, double seconds)
{
    WAVEFORMATEXTENSIBLE x;
    memset(&x, 0, sizeof(x));
    x.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
    x.Format.nChannels = 6;
    x.Format.nSamplesPerSec = 48000;
    x.Format.wBitsPerSample = 32;
    x.Format.nBlockAlign = 6 * 4;
    x.Format.nAvgBytesPerSec = 48000 * 6 * 4;
    x.Format.cbSize = sizeof(x) - sizeof(WAVEFORMATEX);
    x.Samples.wValidBitsPerSample = 32;
    x.dwChannelMask = KSAUDIO_SPEAKER_5POINT1;
    x.SubFormat = subtype_float;
    return play_waveout(&x.Format, hz, seconds, 1);
}

static int wasapi(double hz, double seconds)
{
    IMMDeviceEnumerator *e; IMMDevice *d; IAudioClient *ac; IAudioRenderClient *rc;
    WAVEFORMATEX *wf; REFERENCE_TIME def, min, lat;
    UINT32 size, pad, frame = 0, total;
    HANDLE ev = CreateEventW(NULL, FALSE, FALSE, NULL);
    double t0, next = 0.5, phase = 0;
    UINT64 pos, freq;
    HRESULT hr;

    CoInitialize(NULL);
#define TRY(x) if (FAILED(hr = (x))) { printf("sound: FAIL %s %08lx\n", #x, hr); return 1; }
    TRY(CoCreateInstance(&CLSID_MMDeviceEnumerator, NULL, CLSCTX_ALL, &IID_IMMDeviceEnumerator, (void **)&e));
    TRY(IMMDeviceEnumerator_GetDefaultAudioEndpoint(e, eRender, eConsole, &d));
    TRY(IMMDevice_Activate(d, &IID_IAudioClient, CLSCTX_ALL, NULL, (void **)&ac));
    TRY(IAudioClient_GetMixFormat(ac, &wf));
    TRY(IAudioClient_GetDevicePeriod(ac, &def, &min));
    TRY(IAudioClient_Initialize(ac, AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, 0, 0, wf, NULL));
    TRY(IAudioClient_SetEventHandle(ac, ev));
    TRY(IAudioClient_GetBufferSize(ac, &size));
    TRY(IAudioClient_GetStreamLatency(ac, &lat));
    TRY(IAudioClient_GetService(ac, &IID_IAudioRenderClient, (void **)&rc));
    {
        IAudioClock *clk;
        TRY(IAudioClient_GetService(ac, &IID_IAudioClock, (void **)&clk));
        TRY(IAudioClock_GetFrequency(clk, &freq));
        printf("sound: wasapi mix format %lu Hz, %u channels, %u bits; period %.1f ms (min %.1f), "
               "buffer %u frames, latency %.1f ms\n", wf->nSamplesPerSec, wf->nChannels,
               wf->wBitsPerSample, def / 1e4, min / 1e4, size, lat / 1e4);
        total = (UINT32)(seconds * wf->nSamplesPerSec);
        TRY(IAudioClient_Start(ac));
        t0 = now_s();
        while (frame < total) {
            BYTE *buf; UINT32 n, k, c;
            if (WaitForSingleObject(ev, 2000) == WAIT_TIMEOUT) { printf("sound: FAIL no event\n"); return 1; }
            TRY(IAudioClient_GetCurrentPadding(ac, &pad));
            n = size - pad;
            if (n > total - frame) n = total - frame;
            if (!n) continue;
            TRY(IAudioRenderClient_GetBuffer(rc, n, &buf));
            for (k = 0; k < n; k++, frame++) {
                float v = 0.4f * (float)sin(phase);
                phase += 2 * M_PI * hz / wf->nSamplesPerSec;
                for (c = 0; c < wf->nChannels; c++) ((float *)buf)[k * wf->nChannels + c] = v;
            }
            TRY(IAudioRenderClient_ReleaseBuffer(rc, n, 0));
            if (now_s() - t0 >= next) {
                TRY(IAudioClock_GetPosition(clk, &pos, NULL));
                printf("sound: wasapi at %.2f s: position %.3f s\n", now_s() - t0, (double)pos / freq);
                next += 0.5;
            }
        }
        /* until what it holds has played */
        do { Sleep(10); TRY(IAudioClient_GetCurrentPadding(ac, &pad)); } while (pad);
        Sleep(300);
        TRY(IAudioClock_GetPosition(clk, &pos, NULL));
        printf("sound: wasapi wrote %.3f s, position %.3f s after %.2f s\n",
               (double)total / wf->nSamplesPerSec, (double)pos / freq, now_s() - t0);
        IAudioClient_Stop(ac);
        IAudioClock_Release(clk);
    }
    IAudioRenderClient_Release(rc);
    IAudioClient_Release(ac);
    return 0;
}

static int dsound(double hz, double seconds)
{
    WAVEFORMATEX wf = { WAVE_FORMAT_PCM, 2, 44100, 44100 * 4, 4, 16, 0 };
    DSBUFFERDESC desc;
    IDirectSound8 *ds;
    IDirectSoundBuffer *buf;
    void *p1, *p2; DWORD n1, n2, i, status = 0;
    HRESULT hr;

    TRY(DirectSoundCreate8(NULL, &ds, NULL));
    /* (a console program's window, or none: Wine keeps the level only) */
    TRY(IDirectSound8_SetCooperativeLevel(ds, GetConsoleWindow(), DSSCL_PRIORITY));
    memset(&desc, 0, sizeof(desc));
    desc.dwSize = sizeof(desc);
    desc.dwFlags = DSBCAPS_GLOBALFOCUS | DSBCAPS_GETCURRENTPOSITION2;
    desc.dwBufferBytes = wf.nAvgBytesPerSec;
    desc.lpwfxFormat = &wf;
    TRY(IDirectSound8_CreateSoundBuffer(ds, &desc, &buf, NULL));
    TRY(IDirectSoundBuffer_Lock(buf, 0, desc.dwBufferBytes, &p1, &n1, &p2, &n2, 0));
    /* (a whole number of periods in the second: it loops without a seam) */
    for (i = 0; i < n1 / 4; i++) {
        short v = (short)(0.4 * 32767 * sin(2 * M_PI * hz * i / 44100));
        ((short *)p1)[2 * i] = v; ((short *)p1)[2 * i + 1] = v;
    }
    TRY(IDirectSoundBuffer_Unlock(buf, p1, n1, p2, n2));
    TRY(IDirectSoundBuffer_Play(buf, 0, 0, DSBPLAY_LOOPING));
    Sleep((DWORD)(seconds * 1000));
    TRY(IDirectSoundBuffer_GetStatus(buf, &status));
    TRY(IDirectSoundBuffer_Stop(buf));
    printf("sound: dsound played %.1f s, %s\n", seconds, (status & DSBSTATUS_PLAYING) ? "playing until stopped" : "FAIL not playing");
    IDirectSoundBuffer_Release(buf);
    IDirectSound8_Release(ds);
    return 0;
}

static void put32(FILE *f, DWORD v) { fwrite(&v, 4, 1, f); }
static void put16(FILE *f, WORD v) { fwrite(&v, 2, 1, f); }

static int wavein(double seconds, const char *file)
{
    WAVEFORMATEX wf = { WAVE_FORMAT_PCM, 2, 44100, 44100 * 4, 4, 16, 0 };
    UINT total = (UINT)(seconds * 44100) * 4, got = 0, i;
    char *all = malloc(total);
    HANDLE ev = CreateEventW(NULL, FALSE, FALSE, NULL);
    WAVEHDR h[4];
    HWAVEIN wi;
    FILE *f;
    MMRESULT r = waveInOpen(&wi, WAVE_MAPPER, &wf, (DWORD_PTR)ev, 0, CALLBACK_EVENT);

    if (r != MMSYSERR_NOERROR) { printf("sound: FAIL waveInOpen %u\n", r); return 1; }
    memset(h, 0, sizeof(h));
    for (i = 0; i < 4; i++) {
        h[i].lpData = malloc(17640); h[i].dwBufferLength = 17640;    /* 100 ms */
        waveInPrepareHeader(wi, &h[i], sizeof(h[i]));
        waveInAddBuffer(wi, &h[i], sizeof(h[i]));
    }
    r = waveInStart(wi);
    if (r != MMSYSERR_NOERROR) { printf("sound: FAIL waveInStart %u\n", r); return 1; }
    while (got < total) {
        if (WaitForSingleObject(ev, 3000) == WAIT_TIMEOUT) { printf("sound: FAIL waveIn stalled\n"); return 1; }
        for (i = 0; i < 4 && got < total; i++) {
            UINT n;
            if (!(h[i].dwFlags & WHDR_DONE)) continue;
            n = h[i].dwBytesRecorded;
            if (n > total - got) n = total - got;
            memcpy(all + got, h[i].lpData, n); got += n;
            h[i].dwFlags &= ~WHDR_DONE;
            waveInAddBuffer(wi, &h[i], sizeof(h[i]));
        }
    }
    waveInReset(wi);
    for (i = 0; i < 4; i++) waveInUnprepareHeader(wi, &h[i], sizeof(h[i]));
    waveInClose(wi);
    f = fopen(file, "wb");
    if (!f) { printf("sound: FAIL no %s\n", file); return 1; }
    fwrite("RIFF", 4, 1, f); put32(f, 36 + got); fwrite("WAVEfmt ", 8, 1, f);
    put32(f, 16); put16(f, 1); put16(f, 2); put32(f, 44100); put32(f, 44100 * 4); put16(f, 4); put16(f, 16);
    fwrite("data", 4, 1, f); put32(f, got); fwrite(all, got, 1, f); fclose(f);
    printf("sound: waveIn recorded %u frames into %s\n", got / 4, file);
    return 0;
}

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    if (argc >= 2 && !strcmp(argv[1], "devices")) return devices();
    if (argc >= 5 && !strcmp(argv[1], "waveout")) return waveout(atof(argv[2]), atof(argv[3]), atoi(argv[4]));
    if (argc >= 4 && !strcmp(argv[1], "wasapi")) return wasapi(atof(argv[2]), atof(argv[3]));
    if (argc >= 4 && !strcmp(argv[1], "surround")) return surround(atof(argv[2]), atof(argv[3]));
    if (argc >= 4 && !strcmp(argv[1], "dsound")) return dsound(atof(argv[2]), atof(argv[3]));
    if (argc >= 4 && !strcmp(argv[1], "wavein")) return wavein(atof(argv[2]), argv[3]);
    printf("usage: sound devices | waveout HZ S RATE | wasapi HZ S | surround HZ S | dsound HZ S | wavein S FILE\n");
    return 2;
}
