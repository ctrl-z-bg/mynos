/*
 * SDL 1.2's video driver for MyNOS (ports/dosbox, doc/decisions/dosbox.md):
 * the screen is a window of displayd (display/1, services/display), its
 * pixels a shared message, 32 bits a pixel (0xAARRGGBB, as Gfx's): SDL
 * converts other depths (its shadow surface). Events: the keys as they are
 * (display/1's raw_keys: scan codes, set 1, every key pressed and released,
 * Shift, Ctrl and Alt alone, F1-F12) turned into SDL keysyms; with a
 * displayd without them, the keys' text (and their releases) as keysyms;
 * the mouse; close; focus.
 *
 * A small mode (narrower than 640: 320 x 200) is shown enlarged, each
 * pixel z x z (SDL_MYNOS_ZOOM says z; 1: not), so that DOSBox and
 * ScummVM need no scaler of their own: the app's surface is then a layer
 * of the window (display/1's layer and layer_view: displayd's buffer,
 * enlarged by the display, the nearest pixel; the Pis' HVS for nothing),
 * each update a layer_show. Where displayd has no layers, the driver
 * enlarges the picture into the window itself, as before.
 *
 * MyNOS team, 2026. LGPL 2.1 or later, as SDL 1.2.
 */

#include "SDL_config.h"

#include <stdio.h>
#include <string.h>
#include <sys/mman.h>

#include "SDL_video.h"
#include "SDL_mouse.h"
#include "../SDL_sysvideo.h"
#include "../SDL_pixels_c.h"
#include "../../events/SDL_sysevents.h"
#include "../../events/SDL_events_c.h"

#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

#define _THIS SDL_VideoDevice *this
#define PROTOCOL "display/1"

struct SDL_PrivateVideoData {
	int port;                       /* displayd's */
	int window;                     /* -1: none yet */
	int w, h;
	void *pixels;
	size_t size;                    /* of the mapping */
	int buttons;                    /* the mouse's, as display/1 gives them */
	int raw;                        /* scan events (raw_keys), not the keys' text */
	char title[128];
	int zoom;                       /* the window's pixels for each of the app's (1: none) */
	int screen_w, screen_h;         /* the screen's (VideoInit's: SDL then sets info's to the mode's) */
	int W, H;                       /* the window's size: w x h times zoom */
	int layer;                      /* the app's surface as a layer of the window: its id; -1 none */
	mynos_msg_t *lmsg;              /* the layer's buffer, displayd's (kept while used) */
	int lpitch;                     /* its rows, in pixels */
	void *apix;                     /* the app's own surface (no layer, zoom > 1) */
	size_t asize;
};

/* ---- display/1 ---- */

static void start(wire_writer *w, int kind)
{
	wire_writer_init(w);
	wire_put_cstring(w, PROTOCOL);
	wire_put_int(w, kind);
}

/* w sent (and size bytes of pixels after it, shared, if pixels): 0 and the
   reply in *msg, r reading its value; -1 for an error or a failed call */
static int request(_THIS, wire_writer *w, void *pixels, size_t size,
		   wire_reader *r, mynos_msg_t **msg)
{
	int ch = mynos_connectToPort(this->hidden->port), ret = -1;
	if (ch < 0) { wire_writer_free(w); return -1; }
	if (mynos_send(ch, w->buf, w->len, 0) >= 0 &&
	    (pixels == NULL || mynos_send(ch, pixels, size, MYNOS_IPC_SHARED) >= 0) &&
	    mynos_recv(ch, msg, 0, 0) >= 0) {
		wire_reader_init(r, (*msg)->start, (*msg)->size);
		if (wire_get_int(r) == 0) ret = 0;
		else {
			/* (SDL 1.2's SDL_SetError knows %s, not %.*s: a copy) */
			unsigned int n;
			const char *e = wire_get_string(r, &n);
			char text[128];
			if (e == NULL) n = 0;
			if (n >= sizeof text) n = sizeof text - 1;
			SDL_memcpy(text, e ? e : "", n);
			text[n] = '\0';
			SDL_SetError("display: %s", text);
			mynos_freeMsg(msg);
		}
	}
	mynos_freeChannel(ch);
	wire_writer_free(w);
	return ret;
}

static int simple(_THIS, wire_writer *w)
{
	wire_reader r;
	mynos_msg_t *msg;
	if (request(this, w, NULL, 0, &r, &msg) < 0) return -1;
	mynos_freeMsg(&msg);
	return 0;
}

/* ---- the app's surface as a layer (display/1's 40, 41, 43, 45) ---- */

/* a layer over the whole window, its buffer the app's w x h, enlarged by
   the zoom (layer_view, the nearest pixel): 0, or -1 (none: an older
   displayd, or none to spare) */
static int layer_open(_THIS, int width, int height)
{
	wire_writer w;
	wire_reader r;
	mynos_msg_t *msg = NULL, *buf = NULL;
	int ch, id = -1, n = 0, pitch = 0;
	start(&w, 40);                                  /* layer */
	wire_put_int(&w, this->hidden->window);
	wire_put_int(&w, 0);
	wire_put_int(&w, 0);
	wire_put_int(&w, this->hidden->W);
	wire_put_int(&w, this->hidden->H);
	wire_put_int(&w, width);
	wire_put_int(&w, height);
	wire_put_int(&w, 1);                            /* one buffer: SDL's updates are partial */
	wire_put_int(&w, 0);                            /* opaque */
	ch = mynos_connectToPort(this->hidden->port);
	if (ch < 0) { wire_writer_free(&w); return -1; }
	if (mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &msg, 0, 0) >= 0) {
		wire_reader_init(&r, msg->start, msg->size);
		if (wire_get_int(&r) == 0) {
			id = (int)wire_get_int(&r);
			n = (int)wire_get_int(&r);
			pitch = (int)wire_get_int(&r);
			if (n < 1 || mynos_recv(ch, &buf, 0, 0) < 0) id = -1;
		}
		mynos_freeMsg(&msg);
	}
	mynos_freeChannel(ch);
	wire_writer_free(&w);
	if (id < 0) return -1;
	this->hidden->layer = id;
	this->hidden->lmsg = buf;
	this->hidden->lpitch = pitch;
	start(&w, 45);                                  /* layer_view: the app's size, enlarged */
	wire_put_int(&w, id);
	wire_put_int(&w, width);
	wire_put_int(&w, height);
	wire_put_int(&w, 0);                            /* the nearest pixel */
	if (simple(this, &w) < 0) {
		start(&w, 43);
		wire_put_int(&w, id);
		simple(this, &w);
		mynos_freeMsg(&this->hidden->lmsg);
		this->hidden->layer = -1;
		return -1;
	}
	return 0;
}

static void layer_close(_THIS)
{
	if (this->hidden->layer >= 0 && this->hidden->window >= 0) {
		wire_writer w;
		start(&w, 43);                          /* layer_drop */
		wire_put_int(&w, this->hidden->layer);
		simple(this, &w);
	}
	if (this->hidden->lmsg) mynos_freeMsg(&this->hidden->lmsg);
	this->hidden->lmsg = NULL;
	this->hidden->layer = -1;
}

/* the layer's buffer shown, (x, y, w, h) of it changed */
static void layer_show(_THIS, int x, int y, int w, int h)
{
	wire_writer wr;
	start(&wr, 41);                                 /* layer_show */
	wire_put_int(&wr, this->hidden->layer);
	wire_put_int(&wr, 0);
	wire_put_int(&wr, 0);
	wire_put_int(&wr, 0);
	wire_put_int(&wr, x);
	wire_put_int(&wr, y);
	wire_put_int(&wr, w);
	wire_put_int(&wr, h);
	simple(this, &wr);
}

/* the enlargement for a w x h mode: SDL_MYNOS_ZOOM's, else about 640
   wide for a narrower one; at most 4, within the screen */
static int zoom_for(_THIS, int width, int height)
{
	const char *e = SDL_getenv("SDL_MYNOS_ZOOM");
	int z = 1, sw = this->hidden->screen_w, sh = this->hidden->screen_h;
	if (e && *e) z = SDL_atoi(e);
	else if (width > 0 && width < 640) z = (640 + width - 1) / width;
	if (z < 1) z = 1;
	if (z > 4) z = 4;
	while (z > 1 && sw > 0 && sh > 0 && (width * z > sw - 16 || height * z > sh - 64)) z--;
	return z;
}

/* ---- keys: display/1's text into SDL's keysyms ---- */

/* the keys a sequence's modifier parameter (xterm's: 1 + bits) holds */
static SDLMod xterm_mods(int m)
{
	SDLMod mod = KMOD_NONE;
	m -= 1;
	if (m & 1) mod |= KMOD_LSHIFT;
	if (m & 2) mod |= KMOD_LALT;
	if (m & 4) mod |= KMOD_LCTRL;
	return mod;
}

/* an ASCII character as a key on a US keyboard, with Shift if needed */
static SDLKey ascii_key(int c, SDLMod *mod)
{
	static const char shifted[] = "!@#$%^&*()_+{}|:\"<>?~";
	static const char base[] =    "1234567890-=[]\\;',./`";
	const char *s;
	if (c >= 'A' && c <= 'Z') { *mod |= KMOD_LSHIFT; return (SDLKey)(c - 'A' + 'a'); }
	if (c >= 1 && c <= 26 && c != 8 && c != 9 && c != 10 && c != 13) {
		*mod |= KMOD_LCTRL;                     /* Ctrl and a letter */
		return (SDLKey)('a' + c - 1);
	}
	if (c != 0 && (s = strchr(shifted, c)) != NULL) {
		*mod |= KMOD_LSHIFT;
		return (SDLKey)base[s - shifted];
	}
	switch (c) {
	case '\r': case '\n': return SDLK_RETURN;
	case 127: case 8: return SDLK_BACKSPACE;
	case 9: return SDLK_TAB;
	case 27: return SDLK_ESCAPE;
	}
	if (c >= 32 && c < 127) return (SDLKey)c;
	return SDLK_UNKNOWN;
}

/* one key's text (a character, or ESC and a sequence): its key, modifiers
   and the character it types (0: none) */
static SDLKey text_key(const unsigned char *s, unsigned int n, SDLMod *mod, Uint16 *unicode)
{
	*mod = KMOD_NONE;
	*unicode = 0;
	if (n == 0) return SDLK_UNKNOWN;
	if (s[0] == 27 && n >= 3 && (s[1] == '[' || s[1] == 'O')) {
		int p[2] = { 0, 1 }, np = 0;
		unsigned int i = 2;
		char final;
		while (i < n && ((s[i] >= '0' && s[i] <= '9') || s[i] == ';')) {
			if (s[i] == ';') { if (np < 1) np++; }
			else p[np] = p[np] * 10 + (s[i] - '0');
			i++;
		}
		if (i >= n) return SDLK_UNKNOWN;
		final = (char)s[i];
		if (np == 1) *mod = xterm_mods(p[1]);
		switch (final) {
		case 'A': return SDLK_UP;
		case 'B': return SDLK_DOWN;
		case 'C': return SDLK_RIGHT;
		case 'D': return SDLK_LEFT;
		case 'H': return SDLK_HOME;
		case 'F': return SDLK_END;
		case 'P': return SDLK_F1;
		case 'Q': return SDLK_F2;
		case 'R': return SDLK_F3;
		case 'S': return SDLK_F4;
		case '~':
			switch (p[0]) {
			case 1: case 7: return SDLK_HOME;
			case 2: return SDLK_INSERT;
			case 3: return SDLK_DELETE;
			case 4: case 8: return SDLK_END;
			case 5: return SDLK_PAGEUP;
			case 6: return SDLK_PAGEDOWN;
			case 11: return SDLK_F1;
			case 12: return SDLK_F2;
			case 13: return SDLK_F3;
			case 14: return SDLK_F4;
			case 15: return SDLK_F5;
			case 17: return SDLK_F6;
			case 18: return SDLK_F7;
			case 19: return SDLK_F8;
			case 20: return SDLK_F9;
			case 21: return SDLK_F10;
			case 23: return SDLK_F11;
			case 24: return SDLK_F12;
			}
		}
		return SDLK_UNKNOWN;
	}
	if (s[0] == 27 && n == 2 && s[1] >= 32 && s[1] < 127) {     /* Alt and a key */
		SDLKey k = ascii_key(s[1], mod);
		*mod |= KMOD_LALT;
		return k;
	}
	if (n == 1) {
		*unicode = s[0] == '\r' ? '\r' : s[0];
		return ascii_key(s[0], mod);
	}
	return SDLK_UNKNOWN;                    /* other UTF-8: not on the US keyboard */
}

static void modifier_keys(SDLMod mod, Uint8 state)
{
	SDL_keysym k;
	SDL_memset(&k, 0, sizeof k);
	if (mod & KMOD_LCTRL) { k.sym = SDLK_LCTRL; SDL_PrivateKeyboard(state, &k); }
	if (mod & KMOD_LALT) { k.sym = SDLK_LALT; SDL_PrivateKeyboard(state, &k); }
	if (mod & KMOD_LSHIFT) { k.sym = SDLK_LSHIFT; SDL_PrivateKeyboard(state, &k); }
}

/* a key pressed (down) or released, from its text: its modifiers around it */
static void key_event(const char *text, unsigned int n, int down)
{
	SDL_keysym k;
	SDLMod mod;
	SDL_memset(&k, 0, sizeof k);
	k.sym = text_key((const unsigned char *)text, n, &mod, &k.unicode);
	if (k.sym == SDLK_UNKNOWN) return;
	k.scancode = 0;
	if (down) {
		modifier_keys(mod, SDL_PRESSED);
		SDL_PrivateKeyboard(SDL_PRESSED, &k);
	} else {
		k.unicode = 0;
		SDL_PrivateKeyboard(SDL_RELEASED, &k);
		modifier_keys(mod, SDL_RELEASED);
	}
}

/* a text of several keys (a paste): each pressed and released */
static void keys_text(const char *s, unsigned int n, int down)
{
	unsigned int i = 0;
	if (n <= 1 || s[0] == 27) { key_event(s, n, down); return; }
	if (!down) return;
	for (i = 0; i < n; i++) {
		if ((unsigned char)s[i] >= 128) continue;
		key_event(s + i, 1, 1);
		key_event(s + i, 1, 0);
	}
}

/* ---- keys as they are: scan codes (set 1), on a US keyboard ---- */

static const SDLKey scan_keys[0x59] = {
	SDLK_UNKNOWN, SDLK_ESCAPE, SDLK_1, SDLK_2, SDLK_3, SDLK_4, SDLK_5, SDLK_6,
	SDLK_7, SDLK_8, SDLK_9, SDLK_0, SDLK_MINUS, SDLK_EQUALS, SDLK_BACKSPACE, SDLK_TAB,
	SDLK_q, SDLK_w, SDLK_e, SDLK_r, SDLK_t, SDLK_y, SDLK_u, SDLK_i,
	SDLK_o, SDLK_p, SDLK_LEFTBRACKET, SDLK_RIGHTBRACKET, SDLK_RETURN, SDLK_LCTRL, SDLK_a, SDLK_s,
	SDLK_d, SDLK_f, SDLK_g, SDLK_h, SDLK_j, SDLK_k, SDLK_l, SDLK_SEMICOLON,
	SDLK_QUOTE, SDLK_BACKQUOTE, SDLK_LSHIFT, SDLK_BACKSLASH, SDLK_z, SDLK_x, SDLK_c, SDLK_v,
	SDLK_b, SDLK_n, SDLK_m, SDLK_COMMA, SDLK_PERIOD, SDLK_SLASH, SDLK_RSHIFT, SDLK_KP_MULTIPLY,
	SDLK_LALT, SDLK_SPACE, SDLK_CAPSLOCK, SDLK_F1, SDLK_F2, SDLK_F3, SDLK_F4, SDLK_F5,
	SDLK_F6, SDLK_F7, SDLK_F8, SDLK_F9, SDLK_F10, SDLK_NUMLOCK, SDLK_SCROLLOCK, SDLK_KP7,
	SDLK_KP8, SDLK_KP9, SDLK_KP_MINUS, SDLK_KP4, SDLK_KP5, SDLK_KP6, SDLK_KP_PLUS, SDLK_KP1,
	SDLK_KP2, SDLK_KP3, SDLK_KP0, SDLK_KP_PERIOD, SDLK_UNKNOWN, SDLK_UNKNOWN, SDLK_LESS, SDLK_F11,
	SDLK_F12 };

/* a grey key's (E0 before its byte) */
static SDLKey scan_grey(int b)
{
	switch (b) {
	case 0x1C: return SDLK_KP_ENTER;
	case 0x1D: return SDLK_RCTRL;
	case 0x35: return SDLK_KP_DIVIDE;
	case 0x37: return SDLK_PRINT;
	case 0x38: return SDLK_RALT;
	case 0x47: return SDLK_HOME;
	case 0x48: return SDLK_UP;
	case 0x49: return SDLK_PAGEUP;
	case 0x4B: return SDLK_LEFT;
	case 0x4D: return SDLK_RIGHT;
	case 0x4F: return SDLK_END;
	case 0x50: return SDLK_DOWN;
	case 0x51: return SDLK_PAGEDOWN;
	case 0x52: return SDLK_INSERT;
	case 0x53: return SDLK_DELETE;
	case 0x5B: return SDLK_LSUPER;
	case 0x5C: return SDLK_RSUPER;
	case 0x5D: return SDLK_MENU;
	}
	return SDLK_UNKNOWN;
}

/* the character a key types on a US keyboard, Shift as SDL holds it now */
static Uint16 scan_unicode(SDLKey k)
{
	static const char shifted[] = "!@#$%^&*()_+{}|:\"<>?~";
	static const char base[] =    "1234567890-=[]\\;',./`";
	int shift = (SDL_GetModState() & KMOD_SHIFT) != 0;
	const char *s;
	if (k >= SDLK_a && k <= SDLK_z) return (Uint16)(shift ? k - 32 : k);
	if (k == SDLK_SPACE || k == SDLK_RETURN || k == SDLK_TAB || k == SDLK_ESCAPE)
		return (Uint16)(k == SDLK_RETURN ? '\r' : k);
	if (k == SDLK_BACKSPACE) return 8;
	if (k < 128 && k != 0 && (s = strchr(base, (int)k)) != NULL)
		return (Uint16)(shift ? shifted[s - base] : k);
	return 0;
}

static void scan_event(int code)
{
	SDL_keysym k;
	int up = (code & 0x80) != 0, b = code & 0x7F;
	SDL_memset(&k, 0, sizeof k);
	k.sym = (code & 0xE000) ? scan_grey(b) : b < (int)(sizeof scan_keys / sizeof scan_keys[0]) ? scan_keys[b] : SDLK_UNKNOWN;
	if (k.sym == SDLK_UNKNOWN) return;
	k.scancode = (Uint8)b;
	if (!up && SDL_TranslateUNICODE) k.unicode = scan_unicode(k.sym);
	SDL_PrivateKeyboard(up ? SDL_RELEASED : SDL_PRESSED, &k);
}

/* ---- events ---- */

static void mouse_event(_THIS, int x, int y, int b)
{
	static const struct { int bit; Uint8 button; } map[] = {
		{ 1, SDL_BUTTON_LEFT }, { 2, SDL_BUTTON_RIGHT }, { 4, SDL_BUTTON_MIDDLE } };
	unsigned int i;
	if (this->hidden->zoom > 1) { x /= this->hidden->zoom; y /= this->hidden->zoom; }
	SDL_PrivateMouseMotion(0, 0, (Sint16)x, (Sint16)y);
	for (i = 0; i < 3; i++)
		if ((b ^ this->hidden->buttons) & map[i].bit)
			SDL_PrivateMouseButton(b & map[i].bit ? SDL_PRESSED : SDL_RELEASED,
					       map[i].button, 0, 0);
	this->hidden->buttons = b;
}

/* display/1's waiting events, until none (a tick): at most 64 a call */
static void MYNOS_PumpEvents(_THIS)
{
	int k;
	if (this->hidden->window < 0) return;
	for (k = 0; k < 64; k++) {
		wire_writer w;
		wire_reader r;
		mynos_msg_t *msg;
		long long kind;
		start(&w, 4);                           /* next_event, not waiting */
		wire_put_int(&w, this->hidden->window);
		wire_put_int(&w, -1);
		if (request(this, &w, NULL, 0, &r, &msg) < 0) { SDL_PrivateQuit(); return; }
		kind = wire_get_int(&r);
		switch (kind) {
		case 0: case 6: {                       /* key, key_up */
			unsigned int n;
			const char *s = wire_get_string(&r, &n);
			if (s && !this->hidden->raw) keys_text(s, n, kind == 0);
			break;
		}
		case 8:                                 /* scan: a key as it is */
			scan_event((int)wire_get_int(&r));
			break;
		case 1: {                               /* mouse */
			int x = (int)wire_get_int(&r), y = (int)wire_get_int(&r);
			mouse_event(this, x, y, (int)wire_get_int(&r));
			break;
		}
		case 2:                                 /* close */
			SDL_PrivateQuit();
			break;
		case 4:                                 /* focus */
			SDL_PrivateAppActive(wire_get_bool(&r) ? 1 : 0, SDL_APPINPUTFOCUS);
			break;
		case 5: {                               /* wheel: notches, down positive */
			int n = (int)wire_get_int(&r);
			Uint8 b = n > 0 ? SDL_BUTTON_WHEELDOWN : SDL_BUTTON_WHEELUP;
			if (n < 0) n = -n;
			while (n-- > 0) {
				SDL_PrivateMouseButton(SDL_PRESSED, b, 0, 0);
				SDL_PrivateMouseButton(SDL_RELEASED, b, 0, 0);
			}
			break;
		}
		default:                                /* tick: no more; resize: ours */
			break;
		}
		mynos_freeMsg(&msg);
		if (kind == 3) return;
	}
}

static void MYNOS_InitOSKeymap(_THIS)
{
}

/* ---- the screen ---- */

static int MYNOS_VideoInit(_THIS, SDL_PixelFormat *vformat)
{
	wire_writer w;
	wire_reader r;
	mynos_msg_t *msg;
	this->hidden->port = mynos_registryLookUp("display");
	if (this->hidden->port < 0) {
		SDL_SetError("no display service (start the graphical session: gui)");
		return -1;
	}
	this->hidden->window = -1;
	vformat->BitsPerPixel = 32;
	vformat->BytesPerPixel = 4;
	vformat->Rmask = 0x00FF0000;
	vformat->Gmask = 0x0000FF00;
	vformat->Bmask = 0x000000FF;
	start(&w, 0);                                   /* info: the screen's size */
	if (request(this, &w, NULL, 0, &r, &msg) == 0) {
		this->info.current_w = (int)wire_get_int(&r);
		this->info.current_h = (int)wire_get_int(&r);
		this->hidden->screen_w = this->info.current_w;
		this->hidden->screen_h = this->info.current_h;
		mynos_freeMsg(&msg);
	}
	this->info.wm_available = 1;
	return 0;
}

static SDL_Rect **MYNOS_ListModes(_THIS, SDL_PixelFormat *format, Uint32 flags)
{
	return (SDL_Rect **)-1;                         /* any size: a window */
}

static void *new_pixels(_THIS, int width, int height, size_t *size)
{
	void *p;
	*size = ((size_t)width * height * 4 + 4095) & ~(size_t)4095;
	p = mmap(NULL, *size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	return p == MAP_FAILED ? NULL : p;
}

static SDL_Surface *MYNOS_SetVideoMode(_THIS, SDL_Surface *current,
				       int width, int height, int bpp, Uint32 flags)
{
	wire_writer w;
	wire_reader r;
	mynos_msg_t *msg;
	size_t size;
	int z = zoom_for(this, width, height), W = width * z, H = height * z;
	void *p = new_pixels(this, W, H, &size);
	if (p == NULL) { SDL_OutOfMemory(); return NULL; }
	layer_close(this);                              /* (the last mode's) */
	if (this->hidden->window < 0) {
		start(&w, 1);                           /* create */
		wire_put_cstring(&w, this->hidden->title[0] ? this->hidden->title : "SDL");
		wire_put_int(&w, W);
		wire_put_int(&w, H);
		if (request(this, &w, NULL, 0, &r, &msg) < 0) { munmap(p, size); return NULL; }
		this->hidden->window = (int)wire_get_int(&r);
		mynos_freeMsg(&msg);
		start(&w, 15);                          /* raw_keys: scan codes */
		wire_put_int(&w, this->hidden->window);
		wire_put_bool(&w, 1);
		this->hidden->raw = simple(this, &w) == 0;
		start(&w, 2);                           /* attach: the pixels */
		wire_put_int(&w, this->hidden->window);
	} else {
		start(&w, 11);                          /* resize: new pixels */
		wire_put_int(&w, this->hidden->window);
		wire_put_int(&w, W);
		wire_put_int(&w, H);
	}
	if (request(this, &w, p, (size_t)W * H * 4, &r, &msg) < 0) {
		munmap(p, size);
		return NULL;
	}
	mynos_freeMsg(&msg);
	if (this->hidden->pixels) munmap(this->hidden->pixels, this->hidden->size);
	this->hidden->pixels = p;
	this->hidden->size = size;
	if (!SDL_ReallocFormat(current, 32, 0x00FF0000, 0x0000FF00, 0x000000FF, 0)) {
		SDL_SetError("Couldn't allocate the pixel format");
		return NULL;
	}
	current->flags = SDL_SWSURFACE | (flags & SDL_ANYFORMAT);
	this->hidden->w = current->w = width;
	this->hidden->h = current->h = height;
	this->hidden->zoom = z; this->hidden->W = W; this->hidden->H = H;
	if (this->hidden->apix) munmap(this->hidden->apix, this->hidden->asize);
	this->hidden->apix = NULL;
	/* the app's surface: a layer's buffer (displayd's, enlarged by the
	   display), else its own enlarged here (zoom > 1), else the window's */
	if (layer_open(this, width, height) == 0) {
		current->pitch = (Uint16)(this->hidden->lpitch * 4);
		current->pixels = this->hidden->lmsg->start;
		SDL_memset(current->pixels, 0, (size_t)current->pitch * height);
		layer_show(this, 0, 0, width, height);
	} else if (z > 1 && (this->hidden->apix = new_pixels(this, width, height, &this->hidden->asize))) {
		current->pitch = (Uint16)(width * 4);
		current->pixels = this->hidden->apix;
	} else {
		this->hidden->zoom = 1; this->hidden->W = width; this->hidden->H = height;
		current->pitch = (Uint16)(width * 4);
		current->pixels = p;
	}
	return current;
}

static int MYNOS_AllocHWSurface(_THIS, SDL_Surface *surface) { return -1; }
static void MYNOS_FreeHWSurface(_THIS, SDL_Surface *surface) { }
static int MYNOS_LockHWSurface(_THIS, SDL_Surface *surface) { return 0; }
static void MYNOS_UnlockHWSurface(_THIS, SDL_Surface *surface) { }

/* the rectangles shown again: one damage request, their union */
static void MYNOS_UpdateRects(_THIS, int numrects, SDL_Rect *rects)
{
	wire_writer w;
	int i, x0 = 1 << 30, y0 = 1 << 30, x1 = -1, y1 = -1;
	if (this->hidden->window < 0 || numrects <= 0) return;
	for (i = 0; i < numrects; i++) {
		if (rects[i].w == 0 || rects[i].h == 0) continue;
		if (rects[i].x < x0) x0 = rects[i].x;
		if (rects[i].y < y0) y0 = rects[i].y;
		if (rects[i].x + rects[i].w > x1) x1 = rects[i].x + rects[i].w;
		if (rects[i].y + rects[i].h > y1) y1 = rects[i].y + rects[i].h;
	}
	if (x1 <= x0 || y1 <= y0) return;
	if (this->hidden->layer >= 0) { layer_show(this, x0, y0, x1 - x0, y1 - y0); return; }
	if (this->hidden->zoom > 1 && this->hidden->apix) {  /* (enlarged here: no layers) */
		int z = this->hidden->zoom, y, x, k;
		const Uint32 *src = (const Uint32 *)this->hidden->apix;
		Uint32 *dst = (Uint32 *)this->hidden->pixels;
		for (y = y0; y < y1; y++) {
			Uint32 *d = dst + (size_t)y * z * this->hidden->W + x0 * z;
			const Uint32 *s = src + (size_t)y * this->hidden->w + x0;
			for (x = 0; x < x1 - x0; x++)
				for (k = 0; k < z; k++) d[x * z + k] = s[x];
			for (k = 1; k < z; k++) SDL_memcpy(d + (size_t)k * this->hidden->W, d, (size_t)(x1 - x0) * z * 4);
		}
		x0 *= z; y0 *= z; x1 *= z; y1 *= z;
	}
	start(&w, 3);                                   /* damage */
	wire_put_int(&w, this->hidden->window);
	wire_put_int(&w, x0);
	wire_put_int(&w, y0);
	wire_put_int(&w, x1 - x0);
	wire_put_int(&w, y1 - y0);
	simple(this, &w);
}

static int MYNOS_SetColors(_THIS, int firstcolor, int ncolors, SDL_Color *colors)
{
	return 1;                                       /* 32 bits: no palette */
}

static void MYNOS_SetCaption(_THIS, const char *title, const char *icon)
{
	wire_writer w;
	if (title == NULL) return;
	SDL_strlcpy(this->hidden->title, title, sizeof this->hidden->title);
	if (this->hidden->window < 0) return;
	start(&w, 6);                                   /* set_title */
	wire_put_int(&w, this->hidden->window);
	wire_put_cstring(&w, title);
	simple(this, &w);
}

static void MYNOS_VideoQuit(_THIS)
{
	if (this->hidden->window >= 0) {
		wire_writer w;
		layer_close(this);
		start(&w, 5);                           /* destroy */
		wire_put_int(&w, this->hidden->window);
		simple(this, &w);
		this->hidden->window = -1;
	}
	if (this->hidden->apix) munmap(this->hidden->apix, this->hidden->asize);
	this->hidden->apix = NULL;
	if (this->hidden->pixels) munmap(this->hidden->pixels, this->hidden->size);
	this->hidden->pixels = NULL;
	if (this->screen) this->screen->pixels = NULL;
}

/* ---- the driver ---- */

static int MYNOS_Available(void)
{
	return mynos_registryLookUp("display") >= 0;
}

static void MYNOS_DeleteDevice(SDL_VideoDevice *device)
{
	SDL_free(device->hidden);
	SDL_free(device);
}

static SDL_VideoDevice *MYNOS_CreateDevice(int devindex)
{
	SDL_VideoDevice *device = (SDL_VideoDevice *)SDL_malloc(sizeof(SDL_VideoDevice));
	if (device) {
		SDL_memset(device, 0, sizeof *device);
		device->hidden = (struct SDL_PrivateVideoData *)SDL_malloc(sizeof *device->hidden);
	}
	if (device == NULL || device->hidden == NULL) {
		SDL_OutOfMemory();
		if (device) SDL_free(device);
		return NULL;
	}
	SDL_memset(device->hidden, 0, sizeof *device->hidden);
	device->hidden->window = -1;
	device->hidden->layer = -1;
	device->hidden->zoom = 1;
	device->VideoInit = MYNOS_VideoInit;
	device->ListModes = MYNOS_ListModes;
	device->SetVideoMode = MYNOS_SetVideoMode;
	device->SetColors = MYNOS_SetColors;
	device->UpdateRects = MYNOS_UpdateRects;
	device->VideoQuit = MYNOS_VideoQuit;
	device->AllocHWSurface = MYNOS_AllocHWSurface;
	device->LockHWSurface = MYNOS_LockHWSurface;
	device->UnlockHWSurface = MYNOS_UnlockHWSurface;
	device->FreeHWSurface = MYNOS_FreeHWSurface;
	device->SetCaption = MYNOS_SetCaption;
	device->InitOSKeymap = MYNOS_InitOSKeymap;
	device->PumpEvents = MYNOS_PumpEvents;
	device->free = MYNOS_DeleteDevice;
	return device;
}

VideoBootStrap MYNOS_bootstrap = {
	"mynos", "MyNOS's display (a displayd window)",
	MYNOS_Available, MYNOS_CreateDevice
};
