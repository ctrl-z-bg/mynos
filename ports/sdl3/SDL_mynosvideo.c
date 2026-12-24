/*
 * SDL 3's video driver for MyNOS (ports/sdl3, doc/decisions/sdl3.md).
 *
 * Each SDL window is a window of displayd (display/1, services/display).
 * Its pixels are a message shared with displayd, 32 bits a pixel, 0x00RRGGBB
 * (SDL_PIXELFORMAT_XRGB8888), and that message is SDL's framebuffer itself:
 * SDL's software renderer, or the program, draws there; a damage request
 * shows what changed (displayd copies it, so the next frame may be drawn at
 * once).
 *
 * Events, window by window (next_event):
 * - keys as they are (raw_keys: scan codes, set 1) as SDL's scancodes, the
 *   text the layout gives as SDL's text input;
 * - the mouse in the window, its buttons and wheel; in relative mode the
 *   motion between two events (displayd has no grab: the pointer still stops
 *   at the screen's edge);
 * - close, focus, resize (the user's grip, the whole screen and back).
 *
 * The pointer: displayd's shapes (an arrow, a hand, an I-beam, none). A
 * cursor made of a picture is shown as the arrow.
 *
 * No OpenGL and no Vulkan: MyNOS has neither.
 *
 * MyNOS team, 2026. zlib licence, as SDL 3.
 */
#include "SDL_internal.h"

#ifdef SDL_VIDEO_DRIVER_MYNOS

#include <sys/mman.h>

#include "../SDL_sysvideo.h"
#include "../../events/SDL_events_c.h"
#include "../../events/SDL_keyboard_c.h"
#include "../../events/SDL_mouse_c.h"
#include "../../events/SDL_windowevents_c.h"
#include "../../events/scancodes_linux.h"

#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

#define PROTOCOL "display/1"

enum { D_INFO = 0, D_CREATE = 1, D_ATTACH = 2, D_DAMAGE = 3, D_NEXT_EVENT = 4,
       D_DESTROY = 5, D_SET_TITLE = 6, D_RESIZE = 11, D_RESIZABLE = 12,
       D_RAW_KEYS = 15, D_FULLSCREEN = 23, D_POINTER = 24 };
enum { E_KEY = 0, E_MOUSE = 1, E_CLOSE = 2, E_TICK = 3, E_FOCUS = 4,
       E_WHEEL = 5, E_KEY_UP = 6, E_RESIZE = 7, E_SCAN = 8 };
enum { P_ARROW = 0, P_HAND = 1, P_TEXT = 2, P_NONE = 3 };

#define MIN_SIDE 16                 /* displayd's smallest window */
#define WAIT_SLICE_MS 10            /* a wait looks at SDL's wakeups this often */

struct SDL_VideoData
{
    int port;                       /* displayd's */
    int pointer;                    /* the shape asked for (P_NONE: hidden) */
    bool relative;                  /* relative mouse mode */
    SDL_AtomicInt wakeup;           /* SendWakeupEvent's, for WaitEventTimeout */
};

struct SDL_WindowData
{
    SDL_Window *window;
    int id;                         /* displayd's window */
    void *pixels;                   /* the shared pixels (pw x ph), or NULL */
    size_t size;                    /* their mapping's bytes */
    int pw, ph;
    bool attached;                  /* pixels given once: resize from then on */
    bool gone;                      /* displayd no longer knows the window */
    int pointer;                    /* the shape displayd has for it, -1 unknown */
    int buttons;                    /* as display/1 last gave them */
    int mx, my;                     /* the last position (relative mode) */
    bool have_pos;
};

struct SDL_CursorData
{
    int shape;
};

static int display_port = -1;

/* ---- display/1 ---- */

static void start(wire_writer *w, int kind)
{
    wire_writer_init(w);
    wire_put_cstring(w, PROTOCOL);
    wire_put_int(w, kind);
}

/* w sent (and size bytes of pixels after it, shared, if pixels): true and the
   reply in *msg, r reading its value; false (SDL's error set) otherwise */
static bool request(wire_writer *w, void *pixels, size_t size, wire_reader *r, mynos_msg_t **msg)
{
    int ch = mynos_connectToPort(display_port);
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
        } else {
            unsigned int n = 0;
            const char *e = wire_get_string(r, &n);
            SDL_SetError("display: %.*s", e ? (int)n : 0, e ? e : "");
            mynos_freeMsg(msg);
        }
    } else {
        SDL_SetError("display: no answer");
    }
    mynos_freeChannel(ch);
    wire_writer_free(w);
    return ok;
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
    case E_RESIZE: {                            /* answered by the framebuffer's resize */
        int w = (int)wire_get_int(r), h = (int)wire_get_int(r);
        SDL_SendWindowEvent(window, SDL_EVENT_WINDOW_RESIZED, w, h);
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
    window->internal = data;

    start(&w, D_RAW_KEYS);                      /* scan codes: SDL's scancodes */
    wire_put_int(&w, data->id);
    wire_put_bool(&w, 1);
    simple(&w);
    if (window->flags & SDL_WINDOW_RESIZABLE) {
        set_resizable(window, true);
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

/* the program's new size: the framebuffer's next resize gives the pixels */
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

/* the whole screen, and back: displayd's resize event follows */
static SDL_FullscreenResult MYNOS_SetWindowFullscreen(SDL_VideoDevice *_this, SDL_Window *window,
                                                      SDL_VideoDisplay *display, SDL_FullscreenOp fullscreen)
{
    wire_writer w;
    start(&w, D_FULLSCREEN);
    wire_put_int(&w, window->internal->id);
    wire_put_bool(&w, fullscreen != SDL_FULLSCREEN_OP_LEAVE);
    return simple(&w) ? SDL_FULLSCREEN_SUCCEEDED : SDL_FULLSCREEN_FAILED;
}

static void MYNOS_DestroyWindow(SDL_VideoDevice *_this, SDL_Window *window)
{
    SDL_WindowData *data = window->internal;
    if (!data) {
        return;
    }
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

/* ---- the framebuffer: the window's shared pixels ---- */

static bool MYNOS_CreateWindowFramebuffer(SDL_VideoDevice *_this, SDL_Window *window,
                                          SDL_PixelFormat *format, void **pixels, int *pitch)
{
    SDL_WindowData *data = window->internal;
    int w, h;

    SDL_GetWindowSizeInPixels(window, &w, &h);
    w = SDL_max(w, MIN_SIDE);
    h = SDL_max(h, MIN_SIDE);
    if (!data->pixels || w != data->pw || h != data->ph) {
        wire_writer wr;
        wire_reader r;
        mynos_msg_t *msg;
        size_t size = ((size_t)w * h * 4 + 4095) & ~(size_t)4095;
        void *p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (p == MAP_FAILED) {
            return SDL_OutOfMemory();
        }
        if (data->attached) {
            start(&wr, D_RESIZE);
            wire_put_int(&wr, data->id);
            wire_put_int(&wr, w);
            wire_put_int(&wr, h);
        } else {
            start(&wr, D_ATTACH);               /* the window shows from now on */
            wire_put_int(&wr, data->id);
        }
        if (!request(&wr, p, (size_t)w * h * 4, &r, &msg)) {
            munmap(p, size);
            return false;
        }
        mynos_freeMsg(&msg);
        if (data->pixels) {
            munmap(data->pixels, data->size);
        }
        data->pixels = p;
        data->size = size;
        data->pw = w;
        data->ph = h;
        if (!data->attached) {
            data->attached = true;
            SDL_SetKeyboardFocus(window);       /* (displayd gives it the keys) */
        }
    }
    *format = SDL_PIXELFORMAT_XRGB8888;
    *pixels = data->pixels;
    *pitch = data->pw * 4;
    return true;
}

/* the rectangles shown again: one damage request, their union */
static bool MYNOS_UpdateWindowFramebuffer(SDL_VideoDevice *_this, SDL_Window *window,
                                          const SDL_Rect *rects, int numrects)
{
    SDL_WindowData *data = window->internal;
    int i, x0 = SDL_MAX_SINT32, y0 = SDL_MAX_SINT32, x1 = -1, y1 = -1;
    wire_writer w;
    if (!data->pixels || data->gone) {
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
    x0 = SDL_max(x0, 0);
    y0 = SDL_max(y0, 0);
    x1 = SDL_min(x1, data->pw);
    y1 = SDL_min(y1, data->ph);
    if (x1 <= x0 || y1 <= y0) {
        return true;
    }
    start(&w, D_DAMAGE);
    wire_put_int(&w, data->id);
    wire_put_int(&w, x0);
    wire_put_int(&w, y0);
    wire_put_int(&w, x1 - x0);
    wire_put_int(&w, y1 - y0);
    return simple(&w);
}

static void MYNOS_DestroyWindowFramebuffer(SDL_VideoDevice *_this, SDL_Window *window)
{
    /* the pixels stay the window's until the next ones replace them: displayd
       shows them meanwhile */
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
    data->pointer = P_ARROW;
    device->internal = data;

    device->VideoInit = MYNOS_VideoInit;
    device->VideoQuit = MYNOS_VideoQuit;
    device->PumpEvents = MYNOS_PumpEvents;
    device->WaitEventTimeout = MYNOS_WaitEventTimeout;
    device->SendWakeupEvent = MYNOS_SendWakeupEvent;

    device->CreateSDLWindow = MYNOS_CreateWindow;
    device->SetWindowTitle = MYNOS_SetWindowTitle;
    device->SetWindowSize = MYNOS_SetWindowSize;
    device->SetWindowResizable = MYNOS_SetWindowResizable;
    device->SetWindowMinimumSize = MYNOS_SetWindowMinimumSize;
    device->SetWindowFullscreen = MYNOS_SetWindowFullscreen;
    device->DestroyWindow = MYNOS_DestroyWindow;

    device->CreateWindowFramebuffer = MYNOS_CreateWindowFramebuffer;
    device->UpdateWindowFramebuffer = MYNOS_UpdateWindowFramebuffer;
    device->DestroyWindowFramebuffer = MYNOS_DestroyWindowFramebuffer;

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
