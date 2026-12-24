/*
 * SDL 3's video driver for MyNOS (ports/sdl3, doc/decisions/sdl3.md).
 *
 * Each SDL window is a window of displayd (display/1, services/display).
 * How its frames reach the screen, the best displayd offers first:
 *
 * - buffers: two buffers of displayd's, which the display reads where they
 *   are (a plane of the controller's where it can): SDL draws in one while
 *   the other is shown, and show swaps them, answered once the display no
 *   longer reads the one SDL gets next. No copy of a frame, and the frames
 *   go at the display's pace. SDL's surface is pointed at the next buffer
 *   after each show; a program drawing on the surface itself (no renderer)
 *   gets the rectangles it changed copied into it, so that its picture
 *   stays whole, as SDL promises it.
 * - a layer, for the whole screen at a mode smaller than it (a game at 640
 *   x 480): SDL emulates the mode switch (as on Wayland), the window keeps
 *   the mode's size, and its frames are a layer of the window's, double
 *   buffered, enlarged to the screen by the display (layer_view: the
 *   nearest pixel, or smooth with SDL_MYNOS_SMOOTH=1; SDL_MYNOS_SCALE=integer
 *   for whole multiples only), the rest black. The mouse is mapped back.
 * - attach and damage, for a displayd without buffers: the window's pixels
 *   a message shared with displayd, which copies what changed.
 *
 * Events, window by window (next_event):
 * - keys as they are (raw_keys: scan codes, set 1) as SDL's scancodes, the
 *   text the layout gives as SDL's text input;
 * - the mouse in the window, its buttons and wheel; in relative mode the
 *   motion between two events (displayd has no grab: the pointer still stops
 *   at the screen's edge);
 * - close, focus, resize (the user's grip, the whole screen and back).
 *
 * Also: the pointer's shapes (an arrow, a hand, an I-beam, none; a cursor
 * made of a picture is the arrow), the windows' places (move), the display's
 * sizes as SDL's modes, and the clipboard (the clipboard service's text).
 *
 * No OpenGL and no Vulkan: MyNOS has neither.
 *
 * MyNOS team, 2026. zlib licence, as SDL 3.
 */
#include "SDL_internal.h"

#ifdef SDL_VIDEO_DRIVER_MYNOS

#include <sys/mman.h>

#include "../SDL_sysvideo.h"
#include "../SDL_pixels_c.h"
#include "../../events/SDL_events_c.h"
#include "../../events/SDL_keyboard_c.h"
#include "../../events/SDL_mouse_c.h"
#include "../../events/SDL_windowevents_c.h"
#include "../../events/scancodes_linux.h"

#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

#define PROTOCOL "display/1"
#define CLIPBOARD "clipboard/1"

enum { D_INFO = 0, D_CREATE = 1, D_ATTACH = 2, D_DAMAGE = 3, D_NEXT_EVENT = 4,
       D_DESTROY = 5, D_SET_TITLE = 6, D_MOVE = 10, D_RESIZE = 11, D_RESIZABLE = 12,
       D_SIZES = 14, D_RAW_KEYS = 15, D_FULLSCREEN = 23, D_POINTER = 24,
       D_BUFFERS = 38, D_SHOW = 39, D_LAYER = 40, D_LAYER_SHOW = 41, D_LAYER_DROP = 43,
       D_LAYER_VIEW = 45 };
enum { E_KEY = 0, E_MOUSE = 1, E_CLOSE = 2, E_TICK = 3, E_FOCUS = 4,
       E_WHEEL = 5, E_KEY_UP = 6, E_RESIZE = 7, E_SCAN = 8 };
enum { P_ARROW = 0, P_HAND = 1, P_TEXT = 2, P_NONE = 3 };
/* how a window's frames reach the display */
enum { F_NONE, F_ATTACH, F_BUFFERS, F_LAYER };

#define MIN_SIDE 16                 /* displayd's smallest window */
#define WAIT_SLICE_MS 10            /* a wait looks at SDL's wakeups this often */

struct SDL_VideoData
{
    int port;                       /* displayd's */
    int clipboard;                  /* the clipboard service's, -1 not found yet */
    int screen_w, screen_h;
    int pointer;                    /* the shape asked for (P_NONE: hidden) */
    bool relative;                  /* relative mouse mode */
    bool no_buffers;                /* displayd has none to give: attach from now on */
    SDL_AtomicInt wakeup;           /* SendWakeupEvent's, for WaitEventTimeout */
};

struct SDL_WindowData
{
    SDL_Window *window;
    int id;                         /* displayd's window */
    bool gone;                      /* displayd no longer knows the window */
    int pointer;                    /* the shape displayd has for it, -1 unknown */
    int buttons;                    /* as display/1 last gave them */
    int mx, my;                     /* the last position (relative mode) */
    bool have_pos;

    int ww, wh;                     /* the content's size displayd has */
    bool drawn;                     /* displayd has shown it (attach, or a first show) */
    void *pixels;                   /* our own shared pixels (ww x wh), or NULL */
    size_t size;                    /* their mapping's bytes */

    int way;                        /* F_...: the framebuffer's */
    int fw, fh;                     /* the framebuffer's size */
    mynos_msg_t *buf[2];            /* displayd's buffers (F_BUFFERS, F_LAYER) */
    int pitch;                      /* their rows, in pixels */
    int back;                       /* the one SDL draws in */
    bool first;                     /* nothing shown from them yet */

    bool scaled;                    /* the whole screen at a smaller mode: a layer */
    int layer;                      /* its id, -1 none */
    int lx, ly, lw, lh;             /* its place in the window */
};

struct SDL_CursorData
{
    int shape;
};

static int display_port = -1;

/* ---- requests ---- */

static void start_p(wire_writer *w, const char *protocol, int kind)
{
    wire_writer_init(w);
    wire_put_cstring(w, protocol);
    wire_put_int(w, kind);
}

static void start(wire_writer *w, int kind)
{
    start_p(w, PROTOCOL, kind);
}

/* w sent to port (and size bytes of pixels after it, shared, if pixels):
   true and the reply in *msg, r reading its value, and the n messages that
   follow it on the same connection in extra; false (SDL's error set)
   otherwise */
static bool request_at(int port, wire_writer *w, void *pixels, size_t size,
                       wire_reader *r, mynos_msg_t **msg, mynos_msg_t **extra, int n)
{
    int ch = mynos_connectToPort(port), k;
    bool ok = false;
    if (ch < 0) {
        wire_writer_free(w);
        return SDL_SetError("display: not reached");
    }
    if (mynos_send(ch, w->buf, w->len, 0) >= 0 &&
        (pixels == NULL || mynos_send(ch, pixels, size, MYNOS_IPC_SHARED) >= 0) &&
        mynos_recv(ch, msg, 0, 0) >= 0) {
        wire_reader_init(r, (*msg)->start, (*msg)->size);
        if (wire_get_int(r) == 0) {
            ok = true;
            for (k = 0; k < n; k++) {
                extra[k] = NULL;
                if (ok && mynos_recv(ch, &extra[k], 0, 2000) < 0) {
                    extra[k] = NULL;
                    ok = false;
                }
            }
            if (!ok) {
                for (k = 0; k < n; k++) {
                    if (extra[k]) {
                        mynos_freeMsg(&extra[k]);
                    }
                }
                mynos_freeMsg(msg);
                SDL_SetError("display: its buffers did not come");
            }
        } else {
            unsigned int len = 0;
            const char *e = wire_get_string(r, &len);
            SDL_SetError("display: %.*s", e ? (int)len : 0, e ? e : "");
            mynos_freeMsg(msg);
        }
    } else {
        SDL_SetError("display: no answer");
    }
    mynos_freeChannel(ch);
    wire_writer_free(w);
    return ok;
}

static bool request(wire_writer *w, void *pixels, size_t size, wire_reader *r, mynos_msg_t **msg)
{
    return request_at(display_port, w, pixels, size, r, msg, NULL, 0);
}

static bool simple(wire_writer *w)
{
    wire_reader r;
    mynos_msg_t *msg;
    if (!request(w, NULL, 0, &r, &msg)) {
        return false;
    }
    mynos_freeMsg(&msg);
    return true;
}

static void set_pointer(SDL_WindowData *data, int shape)
{
    wire_writer w;
    if (data->pointer == shape || data->gone) {
        return;
    }
    start(&w, D_POINTER);
    wire_put_int(&w, data->id);
    wire_put_int(&w, shape);
    if (simple(&w)) {
        data->pointer = shape;
    }
}

static void set_resizable(SDL_Window *window, bool on)
{
    wire_writer w;
    start(&w, D_RESIZABLE);
    wire_put_int(&w, window->internal->id);
    wire_put_int(&w, on ? SDL_max(window->min_w, MIN_SIDE) : 0);
    wire_put_int(&w, on ? SDL_max(window->min_h, MIN_SIDE) : 0);
    simple(&w);
}

/* ---- the window's content: its size, its buffers, its layer ---- */

static void free_buffers(SDL_WindowData *data)
{
    int k;
    for (k = 0; k < 2; k++) {
        if (data->buf[k]) {
            mynos_freeMsg(&data->buf[k]);
        }
    }
}

static void drop_layer(SDL_WindowData *data)
{
    if (data->layer >= 0) {
        if (!data->gone) {
            wire_writer w;
            start(&w, D_LAYER_DROP);
            wire_put_int(&w, data->layer);
            simple(&w);
        }
        data->layer = -1;
        free_buffers(data);              /* (they were the layer's) */
        if (data->way == F_LAYER) {
            data->way = F_NONE;
        }
    }
}

/* pixels of ours for the window's content, w x h (black): attach (the
   window's size as made, the first time) or resize. displayd's buffers go
   with a resize */
static bool give_pixels(SDL_WindowData *data, int kind, int w, int h)
{
    wire_writer wr;
    wire_reader r;
    mynos_msg_t *msg;
    size_t size = ((size_t)w * h * 4 + 4095) & ~(size_t)4095;
    void *p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) {
        return SDL_OutOfMemory();
    }
    start(&wr, kind);
    wire_put_int(&wr, data->id);
    if (kind == D_RESIZE) {
        wire_put_int(&wr, w);
        wire_put_int(&wr, h);
    }
    if (!request(&wr, p, (size_t)w * h * 4, &r, &msg)) {
        munmap(p, size);
        return false;
    }
    mynos_freeMsg(&msg);
    if (data->way == F_BUFFERS) {               /* (displayd let them go) */
        free_buffers(data);
        data->way = F_NONE;
    }
    if (data->pixels) {
        munmap(data->pixels, data->size);
    }
    data->pixels = p;
    data->size = size;
    data->ww = w;
    data->wh = h;
    return true;
}

/* the window's content w x h at displayd, shown, from pixels of ours */
static bool content_size(SDL_WindowData *data, int w, int h)
{
    if (!data->drawn) {                         /* the window shows from now on */
        if (!give_pixels(data, D_ATTACH, data->ww, data->wh)) {
            return false;
        }
        data->drawn = true;
        SDL_SetKeyboardFocus(data->window);     /* (displayd gives it the keys) */
    }
    if (!data->pixels || data->ww != w || data->wh != h) {
        return give_pixels(data, D_RESIZE, w, h);
    }
    return true;
}

/* displayd's two buffers for the window's content (its size, ww x wh) */
static bool get_buffers(SDL_WindowData *data)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    int count, pitch;
    start(&w, D_BUFFERS);
    wire_put_int(&w, data->id);
    if (!request_at(display_port, &w, NULL, 0, &r, &msg, data->buf, 2)) {
        return false;
    }
    count = (int)wire_get_int(&r);
    pitch = (int)wire_get_int(&r);
    mynos_freeMsg(&msg);
    if (count != 2 || pitch < data->ww) {
        free_buffers(data);
        return SDL_SetError("display: buffers not as expected");
    }
    data->pitch = pitch;
    data->back = 0;
    data->first = true;
    return true;
}

/* the frame's place on the screen: the mode's size enlarged, whole multiples
   or not (SDL_MYNOS_SCALE), in the middle */
static void layer_place(SDL_WindowData *data, int sw, int sh, int fw, int fh)
{
    const char *e = SDL_getenv("SDL_MYNOS_SCALE");
    if (e && SDL_strcmp(e, "integer") == 0 && fw <= sw && fh <= sh) {
        int k = SDL_min(sw / fw, sh / fh);
        data->lw = fw * k;
        data->lh = fh * k;
    } else if ((Sint64)sw * fh <= (Sint64)sh * fw) {
        data->lw = sw;
        data->lh = (int)((Sint64)fh * sw / fw);
    } else {
        data->lh = sh;
        data->lw = (int)((Sint64)fw * sh / fh);
    }
    data->lx = (sw - data->lw) / 2;
    data->ly = (sh - data->lh) / 2;
}

/* a layer of fw x fh, two buffers, enlarged over the whole window */
static bool open_layer(SDL_WindowData *data, int fw, int fh)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    const char *smooth = SDL_getenv("SDL_MYNOS_SMOOTH");
    int id, count, pitch;
    layer_place(data, data->ww, data->wh, fw, fh);
    start(&w, D_LAYER);
    wire_put_int(&w, data->id);
    wire_put_int(&w, data->lx);
    wire_put_int(&w, data->ly);
    wire_put_int(&w, data->lw);
    wire_put_int(&w, data->lh);
    wire_put_int(&w, fw);
    wire_put_int(&w, fh);
    wire_put_int(&w, 2);
    wire_put_int(&w, 0);                        /* opaque */
    if (!request_at(display_port, &w, NULL, 0, &r, &msg, data->buf, 2)) {
        return false;
    }
    id = (int)wire_get_int(&r);
    count = (int)wire_get_int(&r);
    pitch = (int)wire_get_int(&r);
    mynos_freeMsg(&msg);
    data->layer = id;
    if (count != 2 || pitch < fw) {
        drop_layer(data);
        return SDL_SetError("display: a layer not as expected");
    }
    start(&w, D_LAYER_VIEW);                    /* the whole buffer, enlarged */
    wire_put_int(&w, id);
    wire_put_int(&w, fw);
    wire_put_int(&w, fh);
    wire_put_int(&w, smooth && *smooth == '1' ? 1 : 0);
    if (!simple(&w)) {
        drop_layer(data);
        return false;
    }
    data->pitch = pitch;
    data->back = 0;
    data->first = true;
    return true;
}

/* where SDL draws now */
static void *back_pixels(SDL_WindowData *data)
{
    if (data->way == F_BUFFERS || data->way == F_LAYER) {
        return data->buf[data->back]->start;
    }
    return data->pixels;
}

/* ---- keys: scan codes (set 1) as SDL's scancodes ---- */

/* a grey key's (0xE000 + its byte) */
static SDL_Scancode grey_scancode(int b)
{
    switch (b) {
    case 0x1C: return SDL_SCANCODE_KP_ENTER;
    case 0x1D: return SDL_SCANCODE_RCTRL;
    case 0x35: return SDL_SCANCODE_KP_DIVIDE;
    case 0x37: return SDL_SCANCODE_PRINTSCREEN;
    case 0x38: return SDL_SCANCODE_RALT;
    case 0x47: return SDL_SCANCODE_HOME;
    case 0x48: return SDL_SCANCODE_UP;
    case 0x49: return SDL_SCANCODE_PAGEUP;
    case 0x4B: return SDL_SCANCODE_LEFT;
    case 0x4D: return SDL_SCANCODE_RIGHT;
    case 0x4F: return SDL_SCANCODE_END;
    case 0x50: return SDL_SCANCODE_DOWN;
    case 0x51: return SDL_SCANCODE_PAGEDOWN;
    case 0x52: return SDL_SCANCODE_INSERT;
    case 0x53: return SDL_SCANCODE_DELETE;
    case 0x5B: return SDL_SCANCODE_LGUI;
    case 0x5C: return SDL_SCANCODE_RGUI;
    case 0x5D: return SDL_SCANCODE_APPLICATION;
    }
    return SDL_SCANCODE_UNKNOWN;
}

static void scan_event(int code)
{
    bool down = (code & 0x80) == 0;
    int b = code & 0x7F;
    SDL_Scancode sc;
    /* (set 1's codes up to F12, 0x58, are Linux's key codes) */
    if (code & 0xE000) {
        sc = grey_scancode(b);
    } else if (b <= 0x58 && b < (int)SDL_arraysize(linux_scancode_table)) {
        sc = linux_scancode_table[b];
    } else {
        sc = SDL_SCANCODE_UNKNOWN;
    }
    if (sc != SDL_SCANCODE_UNKNOWN) {
        SDL_SendKeyboardKey(0, SDL_DEFAULT_KEYBOARD_ID, code, sc, down);
    }
}

/* a key's text, as the layout gives it: SDL's text input, if it is text
   (the other keys' VT100 sequences and control characters are not) */
static void text_event(const char *s, unsigned int n)
{
    char buf[64];
    if (n == 0 || n >= sizeof buf || (unsigned char)s[0] < 0x20 || s[0] == 0x7F) {
        return;
    }
    SDL_memcpy(buf, s, n);
    buf[n] = '\0';
    SDL_SendKeyboardText(buf);
}

/* ---- events ---- */

static void mouse_event(SDL_VideoData *vd, SDL_WindowData *data, int x, int y, int b)
{
    static const struct { int bit; Uint8 button; } map[] = {
        { 1, SDL_BUTTON_LEFT }, { 2, SDL_BUTTON_RIGHT }, { 4, SDL_BUTTON_MIDDLE }
    };
    SDL_Window *window = data->window;
    unsigned int i;
    if (data->way == F_LAYER && data->lw > 0 && data->lh > 0) {
        /* (the screen's pixels, back to the mode's) */
        x = (int)((Sint64)(x - data->lx) * data->fw / data->lw);
        y = (int)((Sint64)(y - data->ly) * data->fh / data->lh);
        x = SDL_clamp(x, 0, data->fw - 1);
        y = SDL_clamp(y, 0, data->fh - 1);
    }
    if (SDL_GetMouseFocus() != window) {
        SDL_SetMouseFocus(window);
    }
    if (vd->relative) {
        if (data->have_pos && (x != data->mx || y != data->my)) {
            SDL_SendMouseMotion(0, window, SDL_DEFAULT_MOUSE_ID, true,
                                (float)(x - data->mx), (float)(y - data->my));
        }
    } else {
        SDL_SendMouseMotion(0, window, SDL_DEFAULT_MOUSE_ID, false, (float)x, (float)y);
    }
    data->mx = x;
    data->my = y;
    data->have_pos = true;
    for (i = 0; i < SDL_arraysize(map); i++) {
        if ((b ^ data->buttons) & map[i].bit) {
            SDL_SendMouseButton(0, window, SDL_DEFAULT_MOUSE_ID, map[i].button, (b & map[i].bit) != 0);
        }
    }
    data->buttons = b;
}

/* one event of display/1's, its kind read already */
static void handle_event(SDL_VideoData *vd, SDL_WindowData *data, int kind, wire_reader *r)
{
    SDL_Window *window = data->window;
    switch (kind) {
    case E_SCAN:
        scan_event((int)wire_get_int(r));
        break;
    case E_KEY: {
        unsigned int n = 0;
        const char *s = wire_get_string(r, &n);
        if (s) {
            text_event(s, n);
        }
        break;
    }
    case E_MOUSE: {
        int x = (int)wire_get_int(r), y = (int)wire_get_int(r);
        mouse_event(vd, data, x, y, (int)wire_get_int(r));
        break;
    }
    case E_WHEEL:                               /* notches, down positive */
        SDL_SendMouseWheel(0, window, SDL_DEFAULT_MOUSE_ID, 0.0f,
                           (float)-(int)wire_get_int(r), SDL_MOUSEWHEEL_NORMAL);
        break;
    case E_FOCUS:
        if (wire_get_bool(r)) {
            SDL_SetKeyboardFocus(window);
        } else {
            data->have_pos = false;
            data->buttons = 0;
            if (SDL_GetKeyboardFocus() == window) {
                SDL_SetKeyboardFocus(NULL);
            }
        }
        break;
    case E_RESIZE: {
        /* answered by the framebuffer's next pixels. At a smaller mode the
           window keeps the mode's size: the screen's is the layer's */
        int w = (int)wire_get_int(r), h = (int)wire_get_int(r);
        if (data->scaled) {
            if (data->ww != w || data->wh != h) {
                vd->screen_w = w;               /* (the screen's size changed) */
                vd->screen_h = h;
                window->surface_valid = false;  /* (a new framebuffer: the layer again) */
            }
        } else {
            SDL_SendWindowEvent(window, SDL_EVENT_WINDOW_RESIZED, w, h);
        }
        break;
    }
    case E_CLOSE:
        SDL_SendWindowEvent(window, SDL_EVENT_WINDOW_CLOSE_REQUESTED, 0, 0);
        break;
    default:                                    /* key_up: the scan codes'; tick */
        break;
    }
}

/* the window's next event, waiting up to timeout_ms (negative: not): 1 one
   handled, 0 none, -1 the window gone */
static int next_event(SDL_VideoData *vd, SDL_WindowData *data, int timeout_ms)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    int kind;
    if (data->gone) {
        return -1;
    }
    start(&w, D_NEXT_EVENT);
    wire_put_int(&w, data->id);
    wire_put_int(&w, timeout_ms);
    if (!request(&w, NULL, 0, &r, &msg)) {
        /* displayd ended, or no longer has the window: the program is told once */
        data->gone = true;
        SDL_SendWindowEvent(data->window, SDL_EVENT_WINDOW_CLOSE_REQUESTED, 0, 0);
        return -1;
    }
    kind = (int)wire_get_int(&r);
    if (kind != E_TICK) {
        handle_event(vd, data, kind, &r);
    }
    mynos_freeMsg(&msg);
    return kind == E_TICK ? 0 : 1;
}

/* every window's waiting events, until each has none (64 at most a window) */
static int pump(SDL_VideoDevice *_this)
{
    SDL_VideoData *vd = _this->internal;
    SDL_Window *window;
    int got = 0;
    for (window = _this->windows; window; window = window->next) {
        int k;
        if (!window->internal || window->is_destroying) {
            continue;
        }
        for (k = 0; k < 64 && next_event(vd, window->internal, -1) > 0; k++) {
            got++;
        }
    }
    return got;
}

static void MYNOS_PumpEvents(SDL_VideoDevice *_this)
{
    pump(_this);
}

/* SDL's wait: displayd's (one window) or a look at all of them, in slices,
   so that SendWakeupEvent is seen. 1: an event (or a wakeup), 0: none */
static int MYNOS_WaitEventTimeout(SDL_VideoDevice *_this, Sint64 timeoutNS)
{
    SDL_VideoData *vd = _this->internal;
    Uint64 end = timeoutNS >= 0 ? SDL_GetTicksNS() + (Uint64)timeoutNS : 0;
    for (;;) {
        SDL_Window *window, *only = NULL;
        int n = 0, slice = WAIT_SLICE_MS;
        if (SDL_GetAtomicInt(&vd->wakeup)) {
            SDL_SetAtomicInt(&vd->wakeup, 0);
            return 1;
        }
        if (timeoutNS >= 0) {
            Uint64 now = SDL_GetTicksNS();
            if (now >= end) {
                return 0;
            }
            slice = (int)SDL_min((Sint64)WAIT_SLICE_MS, (Sint64)((end - now + 999999) / 1000000));
            if (slice < 1) {
                slice = 1;
            }
        }
        for (window = _this->windows; window; window = window->next) {
            if (window->internal && !window->is_destroying && !window->internal->gone) {
                only = window;
                n++;
            }
        }
        if (n == 1) {
            if (next_event(vd, only->internal, slice) != 0) {
                return 1;
            }
        } else {
            if (pump(_this) > 0) {
                return 1;
            }
            SDL_DelayNS((Uint64)slice * 1000000);
        }
    }
}

static void MYNOS_SendWakeupEvent(SDL_VideoDevice *_this, SDL_Window *window)
{
    SDL_SetAtomicInt(&_this->internal->wakeup, 1);
}

/* ---- the pointer ---- */

static SDL_Cursor *new_cursor(int shape)
{
    SDL_Cursor *c = (SDL_Cursor *)SDL_calloc(1, sizeof(*c));
    if (!c) {
        return NULL;
    }
    c->internal = (SDL_CursorData *)SDL_calloc(1, sizeof(*c->internal));
    if (!c->internal) {
        SDL_free(c);
        return NULL;
    }
    c->internal->shape = shape;
    return c;
}

static SDL_Cursor *MYNOS_CreateSystemCursor(SDL_SystemCursor id)
{
    switch (id) {
    case SDL_SYSTEM_CURSOR_POINTER:
        return new_cursor(P_HAND);
    case SDL_SYSTEM_CURSOR_TEXT:
        return new_cursor(P_TEXT);
    default:
        return new_cursor(P_ARROW);
    }
}

static SDL_Cursor *MYNOS_CreateCursor(SDL_Surface *surface, int hot_x, int hot_y)
{
    return new_cursor(P_ARROW);                 /* (displayd draws only its own) */
}

static void MYNOS_FreeCursor(SDL_Cursor *cursor)
{
    if (cursor) {
        SDL_free(cursor->internal);
        SDL_free(cursor);
    }
}

static bool MYNOS_ShowCursor(SDL_Cursor *cursor)
{
    SDL_VideoDevice *_this = SDL_GetVideoDevice();
    SDL_Window *window;
    if (!_this || !_this->internal) {
        return true;
    }
    _this->internal->pointer = cursor && cursor->internal ? cursor->internal->shape : P_NONE;
    for (window = _this->windows; window; window = window->next) {
        if (window->internal) {
            set_pointer(window->internal, _this->internal->pointer);
        }
    }
    return true;
}

static bool MYNOS_SetRelativeMouseMode(bool enabled)
{
    SDL_VideoDevice *_this = SDL_GetVideoDevice();
    SDL_Window *window;
    if (!_this || !_this->internal) {
        return SDL_Unsupported();
    }
    _this->internal->relative = enabled;
    for (window = _this->windows; window; window = window->next) {
        if (window->internal) {
            window->internal->have_pos = false;
        }
    }
    return true;
}

/* ---- windows ---- */

static void move_window(SDL_WindowData *data, int x, int y)
{
    wire_writer w;
    start(&w, D_MOVE);
    wire_put_int(&w, data->id);
    wire_put_int(&w, x);
    wire_put_int(&w, y);
    simple(&w);
}

static bool MYNOS_CreateWindow(SDL_VideoDevice *_this, SDL_Window *window, SDL_PropertiesID create_props)
{
    SDL_WindowData *data;
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    int ww = SDL_max(window->w, MIN_SIDE), hh = SDL_max(window->h, MIN_SIDE);

    data = (SDL_WindowData *)SDL_calloc(1, sizeof(*data));
    if (!data) {
        return false;
    }
    start(&w, D_CREATE);
    wire_put_cstring(&w, window->title && *window->title ? window->title : "SDL");
    wire_put_int(&w, ww);
    wire_put_int(&w, hh);
    if (!request(&w, NULL, 0, &r, &msg)) {
        SDL_free(data);
        return false;
    }
    data->id = (int)wire_get_int(&r);
    mynos_freeMsg(&msg);
    data->window = window;
    data->pointer = -1;
    data->layer = -1;
    data->ww = ww;
    data->wh = hh;
    window->internal = data;

    start(&w, D_RAW_KEYS);                      /* scan codes: SDL's scancodes */
    wire_put_int(&w, data->id);
    wire_put_bool(&w, 1);
    simple(&w);
    if (window->flags & SDL_WINDOW_RESIZABLE) {
        set_resizable(window, true);
    }
    if (!window->undefined_x && !window->undefined_y) {
        move_window(data, window->x, window->y);    /* (else displayd's cascade) */
    }
    if (ww != window->w || hh != window->h) {
        SDL_SendWindowEvent(window, SDL_EVENT_WINDOW_RESIZED, ww, hh);
    }
    set_pointer(data, _this->internal->pointer);
    return true;
}

static void MYNOS_SetWindowTitle(SDL_VideoDevice *_this, SDL_Window *window)
{
    wire_writer w;
    start(&w, D_SET_TITLE);
    wire_put_int(&w, window->internal->id);
    wire_put_cstring(&w, window->title ? window->title : "");
    simple(&w);
}

static bool MYNOS_SetWindowPosition(SDL_VideoDevice *_this, SDL_Window *window)
{
    if (window->flags & SDL_WINDOW_FULLSCREEN) {
        return true;
    }
    move_window(window->internal, window->pending.x, window->pending.y);
    SDL_SendWindowEvent(window, SDL_EVENT_WINDOW_MOVED, window->pending.x, window->pending.y);
    return true;
}

/* the program's new size: the framebuffer's next pixels give it */
static void MYNOS_SetWindowSize(SDL_VideoDevice *_this, SDL_Window *window)
{
    if (window->flags & SDL_WINDOW_FULLSCREEN) {
        window->last_size_pending = false;
        return;
    }
    SDL_SendWindowEvent(window, SDL_EVENT_WINDOW_RESIZED,
                        SDL_max(window->pending.w, MIN_SIDE), SDL_max(window->pending.h, MIN_SIDE));
}

static void MYNOS_SetWindowResizable(SDL_VideoDevice *_this, SDL_Window *window, bool resizable)
{
    set_resizable(window, resizable);
}

static void MYNOS_SetWindowMinimumSize(SDL_VideoDevice *_this, SDL_Window *window)
{
    if (window->flags & SDL_WINDOW_RESIZABLE) {
        set_resizable(window, true);
    }
}

/* the whole screen, and back: displayd's resize event follows. A mode
   smaller than the screen (SDL emulates the switch) is shown enlarged */
static SDL_FullscreenResult MYNOS_SetWindowFullscreen(SDL_VideoDevice *_this, SDL_Window *window,
                                                      SDL_VideoDisplay *display, SDL_FullscreenOp fullscreen)
{
    SDL_WindowData *data = window->internal;
    const SDL_DisplayMode *mode = &window->current_fullscreen_mode;
    wire_writer w;
    bool on = fullscreen != SDL_FULLSCREEN_OP_LEAVE;
    start(&w, D_FULLSCREEN);
    wire_put_int(&w, data->id);
    wire_put_bool(&w, on);
    if (!simple(&w)) {
        return SDL_FULLSCREEN_FAILED;
    }
    /* (the layer, if there was one, goes when SDL asks for its next
       framebuffer: until then its surface is the layer's buffer) */
    data->scaled = on && window->fullscreen_exclusive && mode->w > 0 && mode->h > 0 &&
                   (mode->w != _this->internal->screen_w || mode->h != _this->internal->screen_h);
    return SDL_FULLSCREEN_SUCCEEDED;
}

static void MYNOS_DestroyWindow(SDL_VideoDevice *_this, SDL_Window *window)
{
    SDL_WindowData *data = window->internal;
    if (!data) {
        return;
    }
    drop_layer(data);
    free_buffers(data);
    if (!data->gone) {
        wire_writer w;
        start(&w, D_DESTROY);
        wire_put_int(&w, data->id);
        simple(&w);
    }
    if (data->pixels) {
        munmap(data->pixels, data->size);
    }
    SDL_free(data);
    window->internal = NULL;
}

/* ---- the framebuffer ---- */

static bool MYNOS_CreateWindowFramebuffer(SDL_VideoDevice *_this, SDL_Window *window,
                                          SDL_PixelFormat *format, void **pixels, int *pitch)
{
    SDL_VideoData *vd = _this->internal;
    SDL_WindowData *data = window->internal;
    int w, h;

    SDL_GetWindowSizeInPixels(window, &w, &h);
    w = SDL_max(w, MIN_SIDE);
    h = SDL_max(h, MIN_SIDE);

    if (data->scaled) {
        /* the window: the screen, black; the frames: an enlarged layer */
        if (data->way != F_LAYER || data->fw != w || data->fh != h ||
            data->ww != vd->screen_w || data->wh != vd->screen_h) {
            drop_layer(data);
            free_buffers(data);
            data->way = F_NONE;
            if (!content_size(data, vd->screen_w, vd->screen_h)) {
                return false;
            }
            if (open_layer(data, w, h)) {
                wire_writer wr;
                data->way = F_LAYER;
                start(&wr, D_DAMAGE);           /* (the black around it) */
                wire_put_int(&wr, data->id);
                wire_put_int(&wr, 0);
                wire_put_int(&wr, 0);
                wire_put_int(&wr, data->ww);
                wire_put_int(&wr, data->wh);
                simple(&wr);
            } else {
                data->scaled = false;           /* (no layers: the screen's size, unscaled) */
            }
        }
    }
    if (!data->scaled && (data->way == F_NONE || data->way == F_LAYER || data->fw != w || data->fh != h)) {
        drop_layer(data);
        if (data->way == F_BUFFERS && (data->ww != w || data->wh != h)) {
            free_buffers(data);
            data->way = F_NONE;
        }
        if (data->way != F_BUFFERS) {
            data->way = F_NONE;
            /* the content's size first, if it changed (a resize lets the
               buffers go); a window never shown has its size already */
            if (data->drawn || data->ww != w || data->wh != h) {
                if (!content_size(data, w, h)) {
                    return false;
                }
            }
            if (!vd->no_buffers && get_buffers(data)) {
                data->way = F_BUFFERS;
            } else {
                vd->no_buffers = true;          /* (an older displayd) */
                if (!content_size(data, w, h)) {
                    return false;
                }
                data->way = F_ATTACH;
            }
        }
    }
    data->fw = w;
    data->fh = h;
    *format = SDL_PIXELFORMAT_XRGB8888;
    *pixels = back_pixels(data);
    *pitch = (data->way == F_ATTACH ? data->ww : data->pitch) * 4;
    return true;
}

/* the rectangles changed: shown, the buffers swapped */
static bool MYNOS_UpdateWindowFramebuffer(SDL_VideoDevice *_this, SDL_Window *window,
                                          const SDL_Rect *rects, int numrects)
{
    SDL_WindowData *data = window->internal;
    int i, x0 = SDL_MAX_SINT32, y0 = SDL_MAX_SINT32, x1 = -1, y1 = -1, shown;
    wire_writer w;
    if (data->way == F_NONE || data->gone) {
        return true;
    }
    for (i = 0; i < numrects; i++) {
        if (rects[i].w <= 0 || rects[i].h <= 0) {
            continue;
        }
        x0 = SDL_min(x0, rects[i].x);
        y0 = SDL_min(y0, rects[i].y);
        x1 = SDL_max(x1, rects[i].x + rects[i].w);
        y1 = SDL_max(y1, rects[i].y + rects[i].h);
    }
    if (data->first && data->way != F_ATTACH) {     /* (all of it, the first time) */
        x0 = y0 = 0;
        x1 = data->fw;
        y1 = data->fh;
    }
    x0 = SDL_max(x0, 0);
    y0 = SDL_max(y0, 0);
    x1 = SDL_min(x1, data->fw);
    y1 = SDL_min(y1, data->fh);
    if (x1 <= x0 || y1 <= y0) {
        return true;
    }

    switch (data->way) {
    case F_ATTACH:
        start(&w, D_DAMAGE);
        wire_put_int(&w, data->id);
        break;
    case F_BUFFERS:
        start(&w, D_SHOW);
        wire_put_int(&w, data->id);
        wire_put_int(&w, data->back);
        break;
    default:                                    /* F_LAYER */
        start(&w, D_LAYER_SHOW);
        wire_put_int(&w, data->layer);
        wire_put_int(&w, data->back);
        wire_put_int(&w, 0);
        wire_put_int(&w, 0);
        break;
    }
    wire_put_int(&w, x0);
    wire_put_int(&w, y0);
    wire_put_int(&w, x1 - x0);
    wire_put_int(&w, y1 - y0);
    if (!simple(&w)) {
        return false;
    }
    if (data->way == F_ATTACH) {
        return true;
    }
    if (data->way == F_BUFFERS && !data->drawn) {
        data->drawn = true;                     /* (a first show: as attach) */
        SDL_SetKeyboardFocus(window);
    }
    data->first = false;

    /* the other buffer is SDL's now. A renderer draws its frames whole (its
       back buffer is undefined after a present); a program drawing on the
       surface keeps its picture: what it changed, copied over */
    shown = data->back;
    data->back ^= 1;
    if (!SDL_GetRenderer(window)) {
        Uint32 *src = (Uint32 *)data->buf[shown]->start, *dst = (Uint32 *)data->buf[data->back]->start;
        int y;
        for (y = y0; y < y1; y++) {
            SDL_memcpy(dst + (size_t)y * data->pitch + x0, src + (size_t)y * data->pitch + x0,
                       (size_t)(x1 - x0) * 4);
        }
    }
    if (window->surface) {
        window->surface->pixels = back_pixels(data);
    }
    return true;
}

static void MYNOS_DestroyWindowFramebuffer(SDL_VideoDevice *_this, SDL_Window *window)
{
    /* the pixels stay the window's until the next ones replace them: displayd
       shows them meanwhile */
}

/* frames go at the display's pace already (show answers once the other
   buffer is free): vsync is what the window does */
static bool MYNOS_SetWindowFramebufferVSync(SDL_VideoDevice *_this, SDL_Window *window, int vsync)
{
    return vsync == 0 || vsync == 1 ? true : SDL_Unsupported();
}

static bool MYNOS_GetWindowFramebufferVSync(SDL_VideoDevice *_this, SDL_Window *window, int *vsync)
{
    if (vsync) {
        *vsync = window->internal && window->internal->way != F_ATTACH ? 1 : 0;
    }
    return true;
}

/* ---- the display's modes: displayd's sizes and the usual smaller ones,
   each shown enlarged on the screen ---- */

static void add_mode(SDL_VideoDisplay *display, int w, int h, int sw, int sh)
{
    SDL_DisplayMode mode;
    if (w > sw || h > sh || w < MIN_SIDE || h < MIN_SIDE) {
        return;
    }
    SDL_zero(mode);
    mode.format = SDL_PIXELFORMAT_XRGB8888;
    mode.w = w;
    mode.h = h;
    SDL_AddFullscreenDisplayMode(display, &mode);
}

static bool MYNOS_GetDisplayModes(SDL_VideoDevice *_this, SDL_VideoDisplay *display)
{
    static const int usual[][2] = {
        { 320, 200 }, { 320, 240 }, { 400, 300 }, { 512, 384 }, { 640, 400 }, { 640, 480 },
        { 800, 600 }, { 1024, 768 }, { 1280, 720 }, { 1280, 800 }, { 1280, 1024 },
        { 1366, 768 }, { 1600, 900 }, { 1920, 1080 }, { 2560, 1440 }, { 3840, 2160 }
    };
    int sw = _this->internal->screen_w, sh = _this->internal->screen_h;
    unsigned int i;
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    add_mode(display, sw, sh, sw, sh);
    start(&w, D_SIZES);                         /* (the sizes the screen may have) */
    if (request(&w, NULL, 0, &r, &msg)) {
        int n = (int)wire_get_int(&r), k;
        for (k = 0; k < n && !r.error; k++) {
            int mw = (int)wire_get_int(&r), mh = (int)wire_get_int(&r);
            if (!r.error) {
                add_mode(display, mw, mh, sw, sh);
            }
        }
        mynos_freeMsg(&msg);
    }
    for (i = 0; i < SDL_arraysize(usual); i++) {
        add_mode(display, usual[i][0], usual[i][1], sw, sh);
    }
    return true;
}

/* ---- the clipboard: the clipboard service's text ---- */

static int clipboard_port(SDL_VideoDevice *_this)
{
    if (_this->internal->clipboard < 0) {
        _this->internal->clipboard = mynos_registryLookUp("clipboard");
    }
    return _this->internal->clipboard;
}

static bool MYNOS_SetClipboardText(SDL_VideoDevice *_this, const char *text)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    int port = clipboard_port(_this);
    if (port < 0) {
        return SDL_SetError("no clipboard service");
    }
    start_p(&w, CLIPBOARD, 1);                  /* set */
    wire_put_cstring(&w, text ? text : "");
    if (!request_at(port, &w, NULL, 0, &r, &msg, NULL, 0)) {
        return false;
    }
    mynos_freeMsg(&msg);
    return true;
}

static char *MYNOS_GetClipboardText(SDL_VideoDevice *_this)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    unsigned int n = 0;
    const char *s;
    char *text;
    int port = clipboard_port(_this);
    if (port < 0) {
        return SDL_strdup("");
    }
    start_p(&w, CLIPBOARD, 0);                  /* get */
    if (!request_at(port, &w, NULL, 0, &r, &msg, NULL, 0)) {
        return SDL_strdup("");
    }
    s = wire_get_string(&r, &n);
    text = (char *)SDL_malloc(n + 1);
    if (text) {
        if (s) {
            SDL_memcpy(text, s, n);
        }
        text[s ? n : 0] = '\0';
    }
    mynos_freeMsg(&msg);
    return text;
}

static bool MYNOS_HasClipboardText(SDL_VideoDevice *_this)
{
    char *text = MYNOS_GetClipboardText(_this);
    bool has = text && *text;
    SDL_free(text);
    return has;
}

/* ---- the driver ---- */

static bool MYNOS_VideoInit(SDL_VideoDevice *_this)
{
    SDL_DisplayMode mode;
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    SDL_Mouse *mouse = SDL_GetMouse();

    SDL_zero(mode);
    mode.format = SDL_PIXELFORMAT_XRGB8888;
    start(&w, D_INFO);                          /* the screen's size */
    if (!request(&w, NULL, 0, &r, &msg)) {
        return SDL_SetError("no graphical session: start it with gui");
    }
    mode.w = (int)wire_get_int(&r);
    mode.h = (int)wire_get_int(&r);
    mynos_freeMsg(&msg);
    if (mode.w <= 0 || mode.h <= 0) {
        return SDL_SetError("no graphical session: start it with gui");
    }
    _this->internal->screen_w = mode.w;
    _this->internal->screen_h = mode.h;
    if (SDL_AddBasicVideoDisplay(&mode) == 0) {
        return false;
    }
    SDL_AddKeyboard(SDL_DEFAULT_KEYBOARD_ID, NULL);
    SDL_AddMouse(SDL_DEFAULT_MOUSE_ID, NULL);

    mouse->CreateCursor = MYNOS_CreateCursor;
    mouse->CreateSystemCursor = MYNOS_CreateSystemCursor;
    mouse->ShowCursor = MYNOS_ShowCursor;
    mouse->FreeCursor = MYNOS_FreeCursor;
    mouse->SetRelativeMouseMode = MYNOS_SetRelativeMouseMode;
    SDL_SetDefaultCursor(MYNOS_CreateSystemCursor(SDL_SYSTEM_CURSOR_DEFAULT));
    return true;
}

static void MYNOS_VideoQuit(SDL_VideoDevice *_this)
{
}

static void MYNOS_DeleteDevice(SDL_VideoDevice *device)
{
    SDL_free(device->internal);
    SDL_free(device);
}

static SDL_VideoDevice *MYNOS_CreateDevice(void)
{
    SDL_VideoDevice *device;
    SDL_VideoData *data;

    display_port = mynos_registryLookUp("display");
    if (display_port < 0) {
        SDL_SetError("no display service");
        return NULL;
    }
    device = (SDL_VideoDevice *)SDL_calloc(1, sizeof(SDL_VideoDevice));
    data = (SDL_VideoData *)SDL_calloc(1, sizeof(SDL_VideoData));
    if (!device || !data) {
        SDL_free(device);
        SDL_free(data);
        return NULL;
    }
    data->port = display_port;
    data->clipboard = -1;
    data->pointer = P_ARROW;
    data->no_buffers = SDL_getenv("SDL_MYNOS_NO_BUFFERS") != NULL;  /* (to compare) */
    device->internal = data;
    /* a mode smaller than the screen: the window has its size, the display
       enlarges it (SDL does not change the screen's) */
    device->device_caps = VIDEO_DEVICE_CAPS_MODE_SWITCHING_EMULATED;

    device->VideoInit = MYNOS_VideoInit;
    device->VideoQuit = MYNOS_VideoQuit;
    device->GetDisplayModes = MYNOS_GetDisplayModes;
    device->PumpEvents = MYNOS_PumpEvents;
    device->WaitEventTimeout = MYNOS_WaitEventTimeout;
    device->SendWakeupEvent = MYNOS_SendWakeupEvent;

    device->CreateSDLWindow = MYNOS_CreateWindow;
    device->SetWindowTitle = MYNOS_SetWindowTitle;
    device->SetWindowPosition = MYNOS_SetWindowPosition;
    device->SetWindowSize = MYNOS_SetWindowSize;
    device->SetWindowResizable = MYNOS_SetWindowResizable;
    device->SetWindowMinimumSize = MYNOS_SetWindowMinimumSize;
    device->SetWindowFullscreen = MYNOS_SetWindowFullscreen;
    device->DestroyWindow = MYNOS_DestroyWindow;

    device->CreateWindowFramebuffer = MYNOS_CreateWindowFramebuffer;
    device->UpdateWindowFramebuffer = MYNOS_UpdateWindowFramebuffer;
    device->DestroyWindowFramebuffer = MYNOS_DestroyWindowFramebuffer;
    device->SetWindowFramebufferVSync = MYNOS_SetWindowFramebufferVSync;
    device->GetWindowFramebufferVSync = MYNOS_GetWindowFramebufferVSync;

    device->SetClipboardText = MYNOS_SetClipboardText;
    device->GetClipboardText = MYNOS_GetClipboardText;
    device->HasClipboardText = MYNOS_HasClipboardText;

    device->free = MYNOS_DeleteDevice;
    return device;
}

VideoBootStrap MYNOS_bootstrap = {
    "mynos", "MyNOS's display (displayd windows)",
    MYNOS_CreateDevice,
    NULL,                                       /* (message boxes: SDL's own, in a window) */
    false
};

#endif // SDL_VIDEO_DRIVER_MYNOS
