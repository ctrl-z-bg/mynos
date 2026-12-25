/*
 * The X server's display part for MyNOS (ports/xserver,
 * doc/decisions/xserver.md): "hw/mynos" of X.Org's sources.
 *
 * Phase 0, the whole X screen in one window of displayd's (display/1): fb
 * draws in the window's pixels, shared with displayd, and what changed
 * (the root window's damage) is told before each wait. The pointer is
 * displayd's arrow, whatever the X program asks for: X draws none.
 *
 * A thread waits for the window's events (next_event) and writes them to a
 * pipe, which the server's loop watches with its clients: only the loop
 * touches X's state.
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

#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

#define PROTOCOL "display/1"
enum { D_INFO = 0, D_CREATE = 1, D_ATTACH = 2, D_DAMAGE = 3, D_NEXT_EVENT = 4,
       D_RAW_KEYS = 15 };
enum { E_KEY = 0, E_MOUSE = 1, E_CLOSE = 2, E_TICK = 3, E_FOCUS = 4,
       E_WHEEL = 5, E_KEY_UP = 6, E_RESIZE = 7, E_SCAN = 8 };

/* an event as the thread passes it on */
struct ev { int kind, a, b, c; };

static int port = -1;                  /* displayd's */
static int win = -1;                   /* its window */
static int width = 1024, height = 700;
static uint32_t *pixels;
static int pipe_fd[2] = { -1, -1 };
static DamagePtr damage;
static DeviceIntPtr mouse, keyboard;
static CloseScreenProcPtr close_screen;
static unsigned char down[256];        /* X's key codes held */
static int buttons;                    /* display/1's */

/* xkb/ddxLoad.c's: the compiled keymap's name */
extern const char *mynos_layout;

/* ---- requests ---- */

static void
start(wire_writer *w, int kind)
{
    wire_writer_init(w);
    wire_put_cstring(w, PROTOCOL);
    wire_put_int(w, kind);
}

/* w sent (and size bytes of pixels after it, shared): the reply in *msg, r
   reading its value; 0, or -1 */
static int
request(wire_writer *w, void *pix, size_t size, wire_reader *r, mynos_msg_t **msg)
{
    int ch = mynos_connectToPort(port), res = -1;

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

static int
simple(wire_writer *w, void *pix, size_t size)
{
    wire_reader r;
    mynos_msg_t *msg;

    if (request(w, pix, size, &r, &msg) < 0)
        return -1;
    mynos_freeMsg(&msg);
    return 0;
}

/* ---- the window ---- */

static void *
events(void *arg)
{
    for (;;) {
        wire_writer w;
        wire_reader r;
        mynos_msg_t *msg;
        struct ev e = { 0, 0, 0, 0 };

        start(&w, D_NEXT_EVENT);
        wire_put_int(&w, win);
        wire_put_int(&w, 60000);
        if (request(&w, NULL, 0, &r, &msg) < 0)
            e.kind = E_CLOSE;           /* displayd or the session ended */
        else {
            e.kind = (int) wire_get_int(&r);
            switch (e.kind) {
            case E_MOUSE:
                e.a = (int) wire_get_int(&r);
                e.b = (int) wire_get_int(&r);
                e.c = (int) wire_get_int(&r);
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
        if (e.kind == E_CLOSE)
            break;
    }
    return NULL;
}

static Bool
open_window(void)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    size_t size = ((size_t) width * height * 4 + 4095) & ~(size_t) 4095;
    char title[32];

    if (win >= 0)
        return TRUE;                    /* (the server's reset: the same) */
    if ((port = mynos_registryLookUp((char *) "display")) < 0) {
        ErrorF("Xmynos: no display service\n");
        return FALSE;
    }
    pixels = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (pixels == MAP_FAILED)
        return FALSE;
    snprintf(title, sizeof title, "X :%s", display);
    start(&w, D_CREATE);
    wire_put_cstring(&w, title);
    wire_put_int(&w, width);
    wire_put_int(&w, height);
    if (request(&w, NULL, 0, &r, &msg) < 0)
        return FALSE;
    win = (int) wire_get_int(&r);
    mynos_freeMsg(&msg);
    start(&w, D_ATTACH);
    wire_put_int(&w, win);
    if (simple(&w, pixels, (size_t) width * height * 4) < 0)
        return FALSE;
    start(&w, D_RAW_KEYS);
    wire_put_int(&w, win);
    wire_put_bool(&w, 1);
    simple(&w, NULL, 0);
    return TRUE;
}

/* before each wait: the rectangles changed since the last (the smallest
   that holds them all, when they are many) */
static void
block_handler(void *data, void *timeout)
{
    RegionPtr region = damage ? DamageRegion(damage) : NULL;
    BoxPtr b;
    int n;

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

        start(&w, D_DAMAGE);
        wire_put_int(&w, win);
        wire_put_int(&w, b->x1);
        wire_put_int(&w, b->y1);
        wire_put_int(&w, b->x2 - b->x1);
        wire_put_int(&w, b->y2 - b->y1);
        simple(&w, NULL, 0);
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

static void
key(int code)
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

static void
set_buttons(int now)
{
    /* display/1: 1 left, 2 right, 4 middle; X: 1 left, 2 middle, 3 right */
    static const int xb[3] = { 1, 3, 2 };
    int i;

    for (i = 0; i < 3; i++)
        if ((now ^ buttons) & 1 << i)
            button(xb[i], now >> i & 1);
    buttons = now;
}

static void
input_ready(int fd, int ready, void *data)
{
    struct ev e[64];
    ssize_t n = read(fd, e, sizeof e);
    int i, k;

    for (i = 0; i < n / (ssize_t) sizeof e[0]; i++)
        switch (e[i].kind) {
        case E_MOUSE:
            if (mouse) {
                ValuatorMask mask;

                valuator_mask_zero(&mask);
                valuator_mask_set(&mask, 0, e[i].a);
                valuator_mask_set(&mask, 1, e[i].b);
                QueuePointerEvents(mouse, MotionNotify, 0,
                                   POINTER_ABSOLUTE | POINTER_SCREEN, &mask);
                set_buttons(e[i].c);
            }
            break;
        case E_WHEEL:                  /* notches, down positive */
            for (k = abs(e[i].a); k > 0 && mouse; k--) {
                button(e[i].a > 0 ? 5 : 4, TRUE);
                button(e[i].a > 0 ? 5 : 4, FALSE);
            }
            break;
        case E_SCAN:
            key(e[i].a);
            break;
        case E_FOCUS:
            if (!e[i].a) {             /* what is held is let go elsewhere */
                for (k = 8; k < 256; k++)
                    if (down[k] && keyboard) {
                        QueueKeyboardEvents(keyboard, KeyRelease, k);
                        down[k] = 0;
                    }
                if (mouse)
                    set_buttons(0);
            }
            break;
        case E_CLOSE:
            GiveUp(0);
            break;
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

void
InitInput(int argc, char *argv[])
{
    mouse = AddInputDevice(serverClient, mouse_proc, TRUE);
    keyboard = AddInputDevice(serverClient, keyboard_proc, TRUE);
    AssignTypeAndName(mouse, MakeAtom(XI_MOUSE, sizeof(XI_MOUSE) - 1, TRUE), "MyNOS mouse");
    AssignTypeAndName(keyboard, MakeAtom(XI_KEYBOARD, sizeof(XI_KEYBOARD) - 1, TRUE),
                      "MyNOS keyboard");
    (void) mieqInit();
    if (pipe_fd[0] < 0) {
        pthread_t t;

        if (pipe(pipe_fd) < 0 || pthread_create(&t, NULL, events, NULL) != 0)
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

/* X's cursor is not drawn (displayd's arrow is there) */
static Bool
cursor_ok(DeviceIntPtr dev, ScreenPtr screen, CursorPtr cursor)
{
    return TRUE;
}

static void
set_cursor(DeviceIntPtr dev, ScreenPtr screen, CursorPtr cursor, int x, int y)
{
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

static miPointerScreenFuncRec pointer_funcs = {
    cursor_off_screen, cross_screen, miPointerWarpCursor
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
    RRScreenSetSizeRange(screen, width, height, width, height);
    snprintf(name, sizeof name, "%dx%d", width, height);
    memset(&info, 0, sizeof info);
    info.width = width;
    info.height = height;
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
    damage = DamageCreate(NULL, NULL, DamageReportNone, TRUE, screen, NULL);
    if (!damage)
        return FALSE;
    DamageRegister(&(*screen->GetScreenPixmap) (screen)->drawable, damage);
    return TRUE;
}

static Bool
screen_init(ScreenPtr screen, int argc, char **argv)
{
    if (!open_window())
        return FALSE;
    miSetVisualTypesAndMasks(24, (1 << TrueColor) | (1 << DirectColor), 8, TrueColor,
                             0xff0000, 0x00ff00, 0x0000ff);
    miSetPixmapDepths();
    if (!fbScreenInit(screen, pixels, width, height, monitorResolution, monitorResolution,
                      width, 32) ||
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
    create_resources = screen->CreateScreenResources;
    screen->CreateScreenResources = resources;
    close_screen = screen->CloseScreen;
    screen->CloseScreen = screen_closed;
    return RegisterBlockAndWakeupHandlers(block_handler, wakeup_handler, NULL);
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
            width = w;
            height = h;
        }
        else
            FatalError("Xmynos: -geometry WIDTHxHEIGHT\n");
        return 2;
    }
    if (strcmp(argv[i], "-layout") == 0 && i + 1 < argc) {
        mynos_layout = argv[i + 1];
        return 2;
    }
    return 0;
}

void
ddxUseMsg(void)
{
    ErrorF("-geometry WxH          the X screen's size\n");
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
