/*
 * SDL 1.2's audio driver for MyNOS (ports/dosbox, doc/decisions/dosbox.md):
 * a stream of soundd (sound/1, services/sound), 22050 Hz, stereo, 16-bit
 * signed little-endian: SDL converts what the program asks for into it.
 * SDL's audio thread fills a buffer with the program's callback; the
 * driver writes it to the stream, and keeps the stream at most AHEAD
 * seconds ahead of the clock (soundd holds a second before it makes a
 * writer wait: that much delay would be heard).
 *
 * MyNOS team, 2026. LGPL 2.1 or later, as SDL 1.2.
 */

#include "SDL_config.h"

#include <time.h>

#include "SDL_timer.h"
#include "SDL_audio.h"
#include "../SDL_audiomem.h"
#include "../SDL_audio_c.h"
#include "../SDL_sysaudio.h"

#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

#define _THIS SDL_AudioDevice *this
#define PROTOCOL "sound/1"
#define RATE 22050
#define AHEAD 0.08                      /* seconds the stream may be ahead */

struct SDL_PrivateAudioData {
	int port;                       /* soundd's */
	int stream;
	Uint8 *mixbuf;
	Uint32 mixlen;
	double start;                   /* the clock when the first samples went */
	double written;                 /* seconds of samples written since */
};

static double now(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

static void start(wire_writer *w, int kind)
{
	wire_writer_init(w);
	wire_put_cstring(w, PROTOCOL);
	wire_put_int(w, kind);
}

/* a request; 0 and the reply's reader, or -1 */
static int request(_THIS, wire_writer *w, wire_reader *r, mynos_msg_t **msg)
{
	int ch = mynos_connectToPort(this->hidden->port), ret = -1;
	if (ch < 0) { wire_writer_free(w); return -1; }
	if (mynos_send(ch, w->buf, w->len, 0) >= 0 && mynos_recv(ch, msg, 0, 0) >= 0) {
		wire_reader_init(r, (*msg)->start, (*msg)->size);
		if (wire_get_int(r) == 0) ret = 0;
		else mynos_freeMsg(msg);
	}
	mynos_freeChannel(ch);
	wire_writer_free(w);
	return ret;
}

static int simple(_THIS, wire_writer *w)
{
	wire_reader r;
	mynos_msg_t *msg;
	if (request(this, w, &r, &msg) < 0) return -1;
	mynos_freeMsg(&msg);
	return 0;
}

/* until the stream is at most AHEAD seconds ahead of the clock */
static void MYNOS_WaitAudio(_THIS)
{
	double ahead;
	if (this->hidden->written == 0) return;
	ahead = this->hidden->start + this->hidden->written - now();
	if (ahead < 0) {                        /* late: from now on */
		this->hidden->start = now();
		this->hidden->written = 0;
	} else if (ahead > AHEAD)
		SDL_Delay((Uint32)((ahead - AHEAD) * 1000));
}

static void MYNOS_PlayAudio(_THIS)
{
	wire_writer w;
	if (this->hidden->written == 0) this->hidden->start = now();
	start(&w, 2);                           /* write */
	wire_put_int(&w, this->hidden->stream);
	wire_put_string(&w, this->hidden->mixbuf, this->hidden->mixlen);
	simple(this, &w);
	this->hidden->written += (double)this->hidden->mixlen / (RATE * 4);
}

static Uint8 *MYNOS_GetAudioBuf(_THIS)
{
	return this->hidden->mixbuf;
}

static void MYNOS_CloseAudio(_THIS)
{
	if (this->hidden->stream >= 0) {
		wire_writer w;
		start(&w, 4);                   /* stop: at once */
		wire_put_int(&w, this->hidden->stream);
		simple(this, &w);
		this->hidden->stream = -1;
	}
	if (this->hidden->mixbuf != NULL) {
		SDL_FreeAudioMem(this->hidden->mixbuf);
		this->hidden->mixbuf = NULL;
	}
}

static int MYNOS_OpenAudio(_THIS, SDL_AudioSpec *spec)
{
	wire_writer w;
	wire_reader r;
	mynos_msg_t *msg;
	this->hidden->port = mynos_registryLookUp("sound");
	if (this->hidden->port < 0) {
		SDL_SetError("no sound service");
		return -1;
	}
	spec->freq = RATE;                      /* what soundd plays: SDL converts */
	spec->format = AUDIO_S16LSB;
	spec->channels = 2;
	if (spec->samples > 2048) spec->samples = 2048;
	SDL_CalculateAudioSpec(spec);
	this->hidden->mixlen = spec->size;
	this->hidden->mixbuf = (Uint8 *)SDL_AllocAudioMem(spec->size);
	if (this->hidden->mixbuf == NULL) { SDL_OutOfMemory(); return -1; }
	SDL_memset(this->hidden->mixbuf, spec->silence, spec->size);
	start(&w, 1);                           /* open: a stream */
	if (request(this, &w, &r, &msg) < 0) {
		SDL_SetError("sound: no stream");
		return -1;
	}
	this->hidden->stream = (int)wire_get_int(&r);
	mynos_freeMsg(&msg);
	this->hidden->written = 0;
	return 0;
}

static int MYNOS_Available(void)
{
	return mynos_registryLookUp("sound") >= 0;
}

static void MYNOS_DeleteDevice(SDL_AudioDevice *device)
{
	SDL_free(device->hidden);
	SDL_free(device);
}

static SDL_AudioDevice *MYNOS_CreateDevice(int devindex)
{
	SDL_AudioDevice *this = (SDL_AudioDevice *)SDL_malloc(sizeof(SDL_AudioDevice));
	if (this) {
		SDL_memset(this, 0, sizeof *this);
		this->hidden = (struct SDL_PrivateAudioData *)SDL_malloc(sizeof *this->hidden);
	}
	if (this == NULL || this->hidden == NULL) {
		SDL_OutOfMemory();
		if (this) SDL_free(this);
		return NULL;
	}
	SDL_memset(this->hidden, 0, sizeof *this->hidden);
	this->hidden->stream = -1;
	this->OpenAudio = MYNOS_OpenAudio;
	this->WaitAudio = MYNOS_WaitAudio;
	this->PlayAudio = MYNOS_PlayAudio;
	this->GetAudioBuf = MYNOS_GetAudioBuf;
	this->CloseAudio = MYNOS_CloseAudio;
	this->free = MYNOS_DeleteDevice;
	return this;
}

AudioBootStrap MYNOS_AUD_bootstrap = {
	"mynos", "MyNOS's sound (a soundd stream)",
	MYNOS_Available, MYNOS_CreateDevice
};
