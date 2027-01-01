/*
 * The X server's display part for MyNOS (ports/xserver,
 * doc/decisions/xserver.md): "hw/mynos" of X.Org's sources.
 *
 * Each X window is a window of displayd's (display/1): windows.c, with the
 * window manager of wm.c. With -rooted, the whole X screen in one window
 * instead: fb draws in the window's pixels, shared with displayd, and what
 * changed (the root window's damage) is told before each wait; the pointer
 * is then displayd's arrow, X draws none. The clipboard is wm.c's then too,
 * alone (X's own window manager has the windows): X's CLIPBOARD and
 * clipboard/1 the same while the window has the keys.
 *
 * A thread for each window waits for its events (next_event) and writes
 * them to a pipe, which the server's loop watches with its clients: only
 * the loop touches X's state.
 *
 * Keys come as scan codes (raw_keys), set 1, which up to F12 are Linux's
 * key codes; X's are those plus 8, as with evdev. The layout is one of the
 * keymaps compiled when the package was built (-layout, xkb/ddxLoad.c's
 * patch).
 *
 * MyNOS team, 2026. MIT licence, as the X server.
 */
#ifdef HAVE_DIX_CONFIG_H
#include <dix-config.h>
#endif

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <pthread.h>
#include <sys/mman.h>
#include <sys/socket.h>

#include <X11/X.h>
#include <X11/Xproto.h>
#include <X11/keysym.h>
#include "scrnintstr.h"
#include "servermd.h"
#include "fb.h"
#include "mi.h"
#include "micmap.h"
#include "mipointer.h"
#include "colormapst.h"
#include "gcstruct.h"
#include "input.h"
#include "inputstr.h"
#include "inpututils.h"
#include "exevents.h"
#include "extinit.h"
#include "xkbsrv.h"
#include "xserver-properties.h"
#include "damage.h"
#include "randrstr.h"
#include "glx_extinit.h"

#include <mynos_registry.h>
#include "xmynos.h"

#define PROTOCOL "display/1"

int d_port = -1;                       /* displayd's */
int screen_w = 1024, screen_h = 700;   /* X's screen: displayd's; -rooted: the window's */
static int rooted;
static int full_screen;                /* -rooted -fullscreen: the window has the whole screen */
static int win = -1;                   /* -rooted: the X screen's window */
static uint32_t *pixels;
static int pipe_fd[2] = { -1, -1 };
static DamagePtr damage;
static DeviceIntPtr mouse, keyboard;
static CloseScreenProcPtr close_screen;
static unsigned char down[256];        /* X's key codes held */
static int buttons;                    /* display/1's */
static int watched;

/* xkb/ddxLoad.c's: the compiled keymap's name */
extern const char *mynos_layout;
static int layout_given;
static int lifeline;                   /* ends with who started it */

/* ---- requests ---- */

void
d_start(wire_writer *w, int kind)
{
    wire_writer_init(w);
    wire_put_cstring(w, PROTOCOL);
    wire_put_int(w, kind);
}

/* w sent (and size bytes of pixels after it, shared): the reply in *msg, r
   reading its value; 0, or -1 */
int
d_request(wire_writer *w, void *pix, size_t size, wire_reader *r, mynos_msg_t **msg)
{
    int ch = mynos_connectToPort(d_port), res = -1;

    if (ch >= 0 && mynos_send(ch, w->buf, w->len, 0) >= 0 &&
        (!pix || mynos_send(ch, pix, size, MYNOS_IPC_SHARED) >= 0) &&
        mynos_recv(ch, msg, 0, 0) >= 0) {
        wire_reader_init(r, (*msg)->start, (*msg)->size);
        if (wire_get_int(r) == 0)
            res = 0;
        else {
            unsigned int n = 0;
            const char *e = wire_get_string(r, &n);
            ErrorF("Xmynos: display: %.*s\n", e ? (int) n : 0, e ? e : "");
            mynos_freeMsg(msg);
        }
    }
    if (ch >= 0)
        mynos_freeChannel(ch);
    wire_writer_free(w);
    return res;
}

int
d_simple(wire_writer *w, void *pix, size_t size)
{
    wire_reader r;
    mynos_msg_t *msg;

    if (d_request(w, pix, size, &r, &msg) < 0)
        return -1;
    mynos_freeMsg(&msg);
    return 0;
}

int
d_two(int kind, int id, int v)
{
    wire_writer w;

    d_start(&w, kind);
    wire_put_int(&w, id);
    wire_put_int(&w, v);
    return d_simple(&w, NULL, 0);
}

int
d_bool(int kind, int id, int on)
{
    wire_writer w;

    d_start(&w, kind);
    wire_put_int(&w, id);
    wire_put_bool(&w, on);
    return d_simple(&w, NULL, 0);
}

/* ---- a window's events ---- */

static void *
events(void *arg)
{
    int id = (int) (intptr_t) arg;

    for (;;) {
        wire_writer w;
        wire_reader r;
        mynos_msg_t *msg;
        struct ev e = { id, 0, 0, 0, 0 };

        d_start(&w, D_NEXT_EVENT);
        wire_put_int(&w, id);
        wire_put_int(&w, 60000);
        if (d_request(&w, NULL, 0, &r, &msg) < 0)
            e.kind = E_GONE;            /* destroyed, or displayd's session ended */
        else {
            e.kind = (int) wire_get_int(&r);
            switch (e.kind) {
            case E_MOUSE:
            case E_MOTION:
                e.a = (int) wire_get_int(&r);
                e.b = (int) wire_get_int(&r);
                e.c = (int) wire_get_int(&r);
                break;
            case E_RESIZE:
            case E_MOVED:
                e.a = (int) wire_get_int(&r);
                e.b = (int) wire_get_int(&r);
                break;
            case E_WHEEL:
            case E_SCAN:
                e.a = (int) wire_get_int(&r);
                break;
            case E_FOCUS:
                e.a = wire_get_bool(&r);
                break;
            }
            mynos_freeMsg(&msg);
        }
        if (e.kind != E_TICK && write(pipe_fd[1], &e, sizeof e) != sizeof e)
            break;
        if (e.kind == E_GONE)
            break;
    }
    return NULL;
}

int
d_watch(int id)
{
    pthread_t t;
    pthread_attr_t a;
    int r;

    pthread_attr_init(&a);
    pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
    pthread_attr_setstacksize(&a, 65536);
    r = pthread_create(&t, &a, events, (void *) (intptr_t) id);
    pthread_attr_destroy(&a);
    return r ? -1 : 0;
}

/* displayd found, and its screen's size (0), or said why not */
static int
find_display(int *w, int *h)
{
    wire_writer o;
    wire_reader r;
    mynos_msg_t *msg;

    if (d_port < 0 && (d_port = mynos_registryLookUp((char *) "display")) < 0) {
        ErrorF("Xmynos: no display service\n");
        return -1;
    }
    d_start(&o, D_INFO);
    if (d_request(&o, NULL, 0, &r, &msg) < 0)
        return -1;
    *w = (int) wire_get_int(&r);
    *h = (int) wire_get_int(&r);
    mynos_freeMsg(&msg);
    return 0;
}

/* ---- -rooted: the one window ---- */

static Bool
open_window(void)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    size_t size = ((size_t) screen_w * screen_h * 4 + 4095) & ~(size_t) 4095;
    char title[32];

    if (win >= 0)
        return TRUE;                    /* (the server's reset: the same) */
    pixels = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (pixels == MAP_FAILED)
        return FALSE;
    snprintf(title, sizeof title, "X :%s", display);
    d_start(&w, D_CREATE);
    wire_put_cstring(&w, title);
    wire_put_int(&w, screen_w);
    wire_put_int(&w, screen_h);
    if (d_request(&w, NULL, 0, &r, &msg) < 0)
        return FALSE;
    win = (int) wire_get_int(&r);
    mynos_freeMsg(&msg);
    d_start(&w, D_ATTACH);
    wire_put_int(&w, win);
    if (d_simple(&w, pixels, (size_t) screen_w * screen_h * 4) < 0)
        return FALSE;
    d_start(&w, D_RAW_KEYS);
    wire_put_int(&w, win);
    wire_put_bool(&w, 1);
    d_simple(&w, NULL, 0);
    /* -fullscreen: displayd's whole screen, no desktop, no top bar (X as
       the only view: MyNOX's startx); refused, a window as without it */
    if (full_screen && d_bool(D_FULLSCREEN, win, 1) < 0)
        ErrorF("Xmynos: displayd did not give the whole screen: a window instead\n");
    return TRUE;
}

/* -rooted: wm.c's clipboard, a client of the server on a socket pair, once
   the server waits for its first clients; without it X programs still copy
   among themselves */
static void
clip_begin(void)
{
    static int begun;
    int fd[2];

    if (begun)
        return;
    begun = 1;
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, fd) < 0 || !AddClientOnOpenFD(fd[0]) || wm_start(fd[1], 1) < 0)
        ErrorF("Xmynos: no clipboard with MyNOS's programs\n");
}

/* before each wait: the rectangles changed since the last (the smallest
   that holds them all, when they are many) */
static void
block_handler(void *data, void *timeout)
{
    RegionPtr region = damage ? DamageRegion(damage) : NULL;
    BoxPtr b;
    int n;

    if (!rooted) {
        windows_sync();
        return;
    }
    clip_begin();

    if (!region || !RegionNotEmpty(region))
        return;
    n = RegionNumRects(region);
    b = RegionRects(region);
    if (n > 16) {
        n = 1;
        b = RegionExtents(region);
    }
    for (; n > 0; n--, b++) {
        wire_writer w;

        d_start(&w, D_DAMAGE);
        wire_put_int(&w, win);
        wire_put_int(&w, b->x1);
        wire_put_int(&w, b->y1);
        wire_put_int(&w, b->x2 - b->x1);
        wire_put_int(&w, b->y2 - b->y1);
        d_simple(&w, NULL, 0);
    }
    DamageEmpty(damage);
}

static void
wakeup_handler(void *data, int result)
{
}

/* ---- input, in the server's loop ---- */

/* set 1's codes after E0, as Linux's key codes */
static int
extended(int b)
{
    static const struct { unsigned char scan, key; } t[] = {
        { 0x1C, 96 }, { 0x1D, 97 }, { 0x35, 98 }, { 0x37, 99 }, { 0x38, 100 },
        { 0x47, 102 }, { 0x48, 103 }, { 0x49, 104 }, { 0x4B, 105 }, { 0x4D, 106 },
        { 0x4F, 107 }, { 0x50, 108 }, { 0x51, 109 }, { 0x52, 110 }, { 0x53, 111 },
        { 0x5B, 125 }, { 0x5C, 126 }, { 0x5D, 127 },
    };
    unsigned int i;

    for (i = 0; i < sizeof t / sizeof t[0]; i++)
        if (t[i].scan == b)
            return t[i].key;
    return 0;
}

void
in_key(int code)
{
    int b = code & 0x7F, k = code & 0xE000 ? extended(b) : b <= 0x58 ? b : 0;

    if (k == 0 || !keyboard)
        return;
    k += 8;
    if (code & 0x80) {
        if (down[k])
            QueueKeyboardEvents(keyboard, KeyRelease, k);
        down[k] = 0;
    }
    else {
        /* (X repeats keys by itself: a held key's are left out) */
        if (!down[k])
            QueueKeyboardEvents(keyboard, KeyPress, k);
        down[k] = 1;
    }
}

static void
button(int b, Bool press)
{
    ValuatorMask mask;

    valuator_mask_zero(&mask);
    QueuePointerEvents(mouse, press ? ButtonPress : ButtonRelease, b, 0, &mask);
}

int
in_buttons_now(void)
{
    return buttons;
}

int
in_grabbed(void)
{
    DeviceIntPtr m = mouse ? GetMaster(mouse, MASTER_POINTER) : NULL;

    return m && m->deviceGrab.grab != NULL;
}

int
in_confined(void)
{
    DeviceIntPtr m = mouse ? GetMaster(mouse, MASTER_POINTER) : NULL;

    return m && m->deviceGrab.grab && m->deviceGrab.grab->confineTo;
}

/* The pointer at x, y, the mouse gone dx, dy. Two events: XInput 2's raw
   ones say the distance, as of a mouse (its axes are relative: SDL's games
   that look round with the mouse), and no more; the others the place. */
void
in_motion(int x, int y, int dx, int dy)
{
    ValuatorMask mask;

    if (!mouse)
        return;
    if (dx || dy) {
        valuator_mask_zero(&mask);
        valuator_mask_set(&mask, 0, dx);
        valuator_mask_set(&mask, 1, dy);
        QueuePointerEvents(mouse, MotionNotify, 0, POINTER_RELATIVE | POINTER_RAWONLY, &mask);
    }
    valuator_mask_zero(&mask);
    valuator_mask_set(&mask, 0, x);
    valuator_mask_set(&mask, 1, y);
    QueuePointerEvents(mouse, MotionNotify, 0, POINTER_ABSOLUTE | POINTER_SCREEN | POINTER_NORAW, &mask);
}

void
in_wheel(int notches)                  /* down positive */
{
    int k;

    for (k = abs(notches); k > 0 && mouse; k--) {
        button(notches > 0 ? 5 : 4, TRUE);
        button(notches > 0 ? 5 : 4, FALSE);
    }
}

void
in_release_all(void)
{
    int k;

    for (k = 8; k < 256; k++)
        if (down[k] && keyboard) {
            QueueKeyboardEvents(keyboard, KeyRelease, k);
            down[k] = 0;
        }
    in_buttons(0);
}

void
in_buttons(int now)
{
    /* display/1: 1 left, 2 right, 4 middle; X: 1 left, 2 middle, 3 right */
    static const int xb[3] = { 1, 3, 2 };
    int i;

    if (!mouse)
        return;
    for (i = 0; i < 3; i++)
        if ((now ^ buttons) & 1 << i)
            button(xb[i], now >> i & 1);
    buttons = now;
}

static void
input_ready(int fd, int ready, void *data)
{
    static int was_x, was_y;
    struct ev e[64];
    ssize_t n = read(fd, e, sizeof e);
    int i;

    for (i = 0; i < n / (ssize_t) sizeof e[0]; i++) {
        if (!rooted) {
            windows_event(&e[i]);
            continue;
        }
        switch (e[i].kind) {
        case E_MOUSE:
            in_motion(e[i].a, e[i].b, e[i].a - was_x, e[i].b - was_y);
            was_x = e[i].a;
            was_y = e[i].b;
            in_buttons(e[i].c);
            break;
        case E_WHEEL:
            in_wheel(e[i].a);
            break;
        case E_SCAN:
            in_key(e[i].a);
            break;
        case E_FOCUS:
            if (!e[i].a)               /* what is held is let go elsewhere */
                in_release_all();
            wm_tell(W_KEYS, 0, (int) currentTime.milliseconds, e[i].a);
            break;
        case E_CLOSE:
        case E_GONE:
            GiveUp(0);
            break;
        }
    }
}

void
ProcessInputEvents(void)
{
    mieqProcessInputEvents();
}

void
DDXRingBell(int volume, int pitch, int duration)
{
}

static int
keyboard_proc(DeviceIntPtr dev, int what)
{
    DevicePtr pub = (DevicePtr) dev;

    switch (what) {
    case DEVICE_INIT:
        InitKeyboardDeviceStruct(dev, NULL, NULL, NULL);
        break;
    case DEVICE_ON:
        pub->on = TRUE;
        break;
    case DEVICE_OFF:
        pub->on = FALSE;
        break;
    }
    return Success;
}

static int
mouse_proc(DeviceIntPtr dev, int what)
{
#define NBUTTONS 7
    DevicePtr pub = (DevicePtr) dev;
    BYTE map[NBUTTONS + 1];
    Atom labels[NBUTTONS] = { 0 }, axes[2] = { 0 };
    int i;

    switch (what) {
    case DEVICE_INIT:
        for (i = 0; i <= NBUTTONS; i++)
            map[i] = i;
        labels[0] = XIGetKnownProperty(BTN_LABEL_PROP_BTN_LEFT);
        labels[1] = XIGetKnownProperty(BTN_LABEL_PROP_BTN_MIDDLE);
        labels[2] = XIGetKnownProperty(BTN_LABEL_PROP_BTN_RIGHT);
        labels[3] = XIGetKnownProperty(BTN_LABEL_PROP_BTN_WHEEL_UP);
        labels[4] = XIGetKnownProperty(BTN_LABEL_PROP_BTN_WHEEL_DOWN);
        labels[5] = XIGetKnownProperty(BTN_LABEL_PROP_BTN_HWHEEL_LEFT);
        labels[6] = XIGetKnownProperty(BTN_LABEL_PROP_BTN_HWHEEL_RIGHT);
        axes[0] = XIGetKnownProperty(AXIS_LABEL_PROP_REL_X);
        axes[1] = XIGetKnownProperty(AXIS_LABEL_PROP_REL_Y);
        InitPointerDeviceStruct(pub, map, NBUTTONS, labels, (PtrCtrlProcPtr) NoopDDA,
                                GetMotionHistorySize(), 2, axes);
        break;
    case DEVICE_ON:
        pub->on = TRUE;
        break;
    case DEVICE_OFF:
        pub->on = FALSE;
        break;
    }
    return Success;
}

/* -lifeline: who started the server holds the other end of its input, and
   however it ends the server does too (ssh -X's) */
static void
input_ended(int fd, int ready, void *data)
{
    char b[64];

    if (read(fd, b, sizeof b) <= 0)
        GiveUp(0);
}

void
InitInput(int argc, char *argv[])
{
    mouse = AddInputDevice(serverClient, mouse_proc, TRUE);
    keyboard = AddInputDevice(serverClient, keyboard_proc, TRUE);
    AssignTypeAndName(mouse, MakeAtom(XI_MOUSE, sizeof(XI_MOUSE) - 1, TRUE), "MyNOS mouse");
    AssignTypeAndName(keyboard, MakeAtom(XI_KEYBOARD, sizeof(XI_KEYBOARD) - 1, TRUE),
                      "MyNOS keyboard");
    (void) mieqInit();
    if (lifeline)
        SetNotifyFd(0, input_ended, X_NOTIFY_READ, NULL);
    if (rooted && !watched) {
        watched = 1;
        if (d_watch(win) < 0)
            FatalError("Xmynos: no thread for the window's events\n");
    }
    SetNotifyFd(pipe_fd[0], input_ready, X_NOTIFY_READ, NULL);
}

void
CloseInput(void)
{
    if (pipe_fd[0] >= 0)
        RemoveNotifyFd(pipe_fd[0]);
    mouse = keyboard = NULL;
    memset(down, 0, sizeof down);
    buttons = 0;
    mieqFini();
}

/* ---- the screen ---- */

static Bool
cursor_off_screen(ScreenPtr *screen, int *x, int *y)
{
    return FALSE;
}

static void
cross_screen(ScreenPtr screen, Bool entering)
{
}

/* X draws no cursor: displayd's arrow is there, or the window's own
   picture (windows.c) */
static Bool
cursor_ok(DeviceIntPtr dev, ScreenPtr screen, CursorPtr cursor)
{
    return TRUE;
}

static void
set_cursor(DeviceIntPtr dev, ScreenPtr screen, CursorPtr cursor, int x, int y)
{
    if (!rooted)
        windows_cursor(cursor);
    else if (full_screen)
        windows_cursor_to(win, cursor);
}

static void
move_cursor(DeviceIntPtr dev, ScreenPtr screen, int x, int y)
{
}

static Bool
cursor_init(DeviceIntPtr dev, ScreenPtr screen)
{
    return TRUE;
}

static void
cursor_done(DeviceIntPtr dev, ScreenPtr screen)
{
}

static miPointerSpriteFuncRec sprite_funcs = {
    cursor_ok, cursor_ok, set_cursor, move_cursor, cursor_init, cursor_done
};

static void
warp_cursor(DeviceIntPtr dev, ScreenPtr screen, int x, int y)
{
    miPointerWarpCursor(dev, screen, x, y);
    if (!rooted)
        windows_warp(x, y);
}

static miPointerScreenFuncRec pointer_funcs = {
    cursor_off_screen, cross_screen, warp_cursor
};

static Bool
screen_closed(ScreenPtr screen)
{
    screen->CloseScreen = close_screen;
    RemoveBlockAndWakeupHandlers(block_handler, wakeup_handler, NULL);
    damage = NULL;                      /* (went with the root pixmap) */
    if (screen->devPrivate)
        (*screen->DestroyPixmap) (screen->devPrivate);
    screen->devPrivate = NULL;
    return screen->CloseScreen(screen);
}

static Bool
rr_get_info(ScreenPtr screen, Rotation *rotations)
{
    *rotations = RR_Rotate_0;
    return TRUE;
}

/* one output, "MyNOS", of the window's size */
static Bool
randr(ScreenPtr screen)
{
    xRRModeInfo info;
    RRModePtr mode;
    RRCrtcPtr crtc;
    RROutputPtr output;
    char name[32];

    if (!RRScreenInit(screen))
        return FALSE;
    rrGetScrPriv(screen)->rrGetInfo = rr_get_info;
    RRScreenSetSizeRange(screen, screen_w, screen_h, screen_w, screen_h);
    snprintf(name, sizeof name, "%dx%d", screen_w, screen_h);
    memset(&info, 0, sizeof info);
    info.width = screen_w;
    info.height = screen_h;
    info.nameLength = strlen(name);
    return (mode = RRModeGet(&info, name)) &&
        (crtc = RRCrtcCreate(screen, NULL)) &&
        (output = RROutputCreate(screen, "MyNOS", 5, NULL)) &&
        RROutputSetClones(output, NULL, 0) &&
        RROutputSetModes(output, &mode, 1, 1) &&
        RROutputSetCrtcs(output, &crtc, 1) &&
        RROutputSetConnection(output, RR_Connected) &&
        RROutputSetPhysicalSize(output, screen->mmWidth, screen->mmHeight) &&
        RRCrtcNotify(crtc, mode, 0, 0, RR_Rotate_0, NULL, 1, &output);
}

/* the root window is there: what changes in it is watched */
static CreateScreenResourcesProcPtr create_resources;

static Bool
resources(ScreenPtr screen)
{
    screen->CreateScreenResources = create_resources;
    if (!(*screen->CreateScreenResources) (screen))
        return FALSE;
    if (!rooted)
        return TRUE;
    damage = DamageCreate(NULL, NULL, DamageReportNone, TRUE, screen, NULL);
    if (!damage)
        return FALSE;
    DamageRegister(&(*screen->GetScreenPixmap) (screen)->drawable, damage);
    return TRUE;
}

/* the root window's pixels when no window shows it: read (a new window's
   first content is copied from there), never written: zeros, taken from
   the system page by page if they are */
static Bool
root_pixels(void)
{
    if (!pixels)
        pixels = mmap(NULL, (size_t) screen_w * screen_h * 4, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (pixels == MAP_FAILED)
        pixels = NULL;
    return pixels != NULL;
}

static Bool
screen_init(ScreenPtr screen, int argc, char **argv)
{
    if (rooted ? !open_window() : !root_pixels())
        return FALSE;
    miSetVisualTypesAndMasks(24, (1 << TrueColor) | (1 << DirectColor), 8, TrueColor,
                             0xff0000, 0x00ff00, 0x0000ff);
    miSetPixmapDepths();
    if (!fbScreenInit(screen, pixels, screen_w, screen_h, monitorResolution, monitorResolution,
                      screen_w, 32) ||
        !fbPictureInit(screen, 0, 0))
        return FALSE;
    if (!randr(screen))
        return FALSE;
    if (!miPointerInitialize(screen, &sprite_funcs, &pointer_funcs, TRUE))
        return FALSE;
    screen->blackPixel = 0;
    screen->whitePixel = 0xffffff;
    if (!fbCreateDefColormap(screen))
        return FALSE;
    if (!DamageSetup(screen))
        return FALSE;
    if (!rooted && !windows_init(screen))
        return FALSE;
    create_resources = screen->CreateScreenResources;
    screen->CreateScreenResources = resources;
    close_screen = screen->CloseScreen;
    screen->CloseScreen = screen_closed;
    return RegisterBlockAndWakeupHandlers(block_handler, wakeup_handler, NULL);
}

/* without -layout: the one of MyNOS's console (console/1's keymap, asked
   with -1: not changed) */
static void
system_layout(void)
{
    static const char *const names[] = { "us", "it" };
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    int port = mynos_registryLookUp((char *) "console"), ch, l;

    if (port < 0 || (ch = mynos_connectToPort(port)) < 0)
        return;
    wire_writer_init(&w);
    wire_put_cstring(&w, "console/1");
    wire_put_int(&w, 2 /* keymap */);
    wire_put_int(&w, -1);
    if (mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &msg, 0, 2000) >= 0) {
        wire_reader_init(&r, msg->start, msg->size);
        if (wire_get_int(&r) == 0 && (l = (int) wire_get_int(&r)) >= 0 && l < 2 && !r.error)
            mynos_layout = names[l];
        mynos_freeMsg(&msg);
    }
    wire_writer_free(&w);
    mynos_freeChannel(ch);
}

/* the layout chosen before any keyboard is made (the server keeps the
   first one's map), and named to the programs that ask */
static void
choose_layout(void)
{
    XkbRMLVOSet set;

    if (!layout_given)
        system_layout();
    memset(&set, 0, sizeof set);
    set.layout = (char *) mynos_layout;
    XkbSetRulesDflts(&set);
}

void
InitOutput(ScreenInfo *info, int argc, char **argv)
{
    static const int depths[] = { 1, 4, 8, 16, 24, 32 };
    static const int bpp[] = { 1, 8, 8, 16, 32, 32 };
    unsigned int i;

    if (!monitorResolution)
        monitorResolution = 96;
    for (i = 0; i < sizeof depths / sizeof depths[0]; i++) {
        info->formats[i].depth = depths[i];
        info->formats[i].bitsPerPixel = bpp[i];
        info->formats[i].scanlinePad = BITMAP_SCANLINE_PAD;
    }
    info->numPixmapFormats = i;
    info->imageByteOrder = IMAGE_BYTE_ORDER;
    info->bitmapScanlineUnit = BITMAP_SCANLINE_UNIT;
    info->bitmapScanlinePad = BITMAP_SCANLINE_PAD;
    info->bitmapBitOrder = BITMAP_BIT_ORDER;
    xorgGlxCreateVendor();
    choose_layout();
    if (pipe_fd[0] < 0) {
        int w, h;

        if (pipe(pipe_fd) < 0)
            FatalError("Xmynos: no pipe\n");
        if (find_display(&w, &h) < 0)
            FatalError("Xmynos: no display (is the graphical session on?)\n");
        /* (-rooted: -geometry's size, or the default; -fullscreen: the
           screen's, as without -rooted) */
        if (!rooted || full_screen) {
            screen_w = w;
            screen_h = h;
        }
    }
    if (AddScreen(screen_init, argc, argv) < 0)
        FatalError("Xmynos: no window (is the graphical session on?)\n");
}

/* ---- the server's calls ---- */

int
ddxProcessArgument(int argc, char *argv[], int i)
{
    if (strcmp(argv[i], "-geometry") == 0 && i + 1 < argc) {
        int w, h;

        if (sscanf(argv[i + 1], "%dx%d", &w, &h) == 2 && w >= 64 && h >= 64 &&
            w <= 8192 && h <= 8192) {
            screen_w = w;
            screen_h = h;
        }
        else
            FatalError("Xmynos: -geometry WIDTHxHEIGHT\n");
        return 2;
    }
    if (strcmp(argv[i], "-rooted") == 0) {
        rooted = 1;
        return 1;
    }
    if (strcmp(argv[i], "-fullscreen") == 0) {
        full_screen = 1;
        return 1;
    }
    if (strcmp(argv[i], "-lifeline") == 0) {
        lifeline = 1;
        return 1;
    }
    if (strcmp(argv[i], "-layout") == 0 && i + 1 < argc) {
        mynos_layout = argv[i + 1];
        layout_given = 1;
        return 2;
    }
    return 0;
}

void
ddxUseMsg(void)
{
    ErrorF("-rooted                the whole X screen in one window\n");
    ErrorF("-fullscreen            with -rooted: that window has the whole screen\n");
    ErrorF("-lifeline              the server ends when its standard input does\n");
    ErrorF("-geometry WxH          its size\n");
    ErrorF("-layout NAME           the keyboard's (us, it, ...)\n");
}

void
ddxGiveUp(enum ExitCode error)
{
}

void
OsVendorInit(void)
{
}

void
OsVendorFatalError(const char *f, va_list args)
{
}

#if defined(DDXBEFORERESET)
void
ddxBeforeReset(void)
{
}
#endif

#if INPUTTHREAD
void
ddxInputThreadInit(void)
{
}
#endif
