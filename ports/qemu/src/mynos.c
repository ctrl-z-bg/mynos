/*
 * QEMU's display on MyNOS (ports/qemu, doc/decisions/qemu.md): a window of
 * displayd (display/1, services/display), 32 bits a pixel, its pixels a
 * shared message.
 *
 * One window, for one console at a time: Ctrl+Alt+1, 2... chooses it (1
 * the guest's screen, then the monitor and the serial ports that are not
 * elsewhere), Ctrl+Alt+F the whole screen and back. The guest's picture as
 * it is, enlarged by whole pixels when it is small or the window has the
 * whole screen, made smaller only if it does not fit the screen.
 *
 * Keys as they are (display/1's raw_keys: scan codes, set 1). The pointer:
 * where it is in the window, for a guest with a tablet (-device
 * usb-tablet); else how far it moved. With a tablet, or the whole screen,
 * MyNOS's own arrow is hidden over the picture: the guest shows its
 * pointer in the same place.
 *
 * The events are waited for by a thread of its own (next_event answers at
 * once when a key comes) and handled in the main loop by a bottom half: no
 * polling, no delay.
 *
 * MyNOS team, 2026. GPL 2 or later, as QEMU.
 */

#include "qemu/osdep.h"
#include "qemu/main-loop.h"
#include "qemu/module.h"
#include "qemu/thread.h"
#include "qemu/error-report.h"
#include "system/runstate-action.h"
#include "ui/console.h"
#include "ui/input.h"
#include "ui/kbd-state.h"
#include "system/system.h"
#include "system/runstate.h"
#include "standard-headers/linux/input-event-codes.h"

#include <sys/mman.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

enum { D_INFO = 0, D_CREATE = 1, D_ATTACH = 2, D_DAMAGE = 3, D_NEXT_EVENT = 4,
       D_DESTROY = 5, D_SET_TITLE = 6, D_RESIZE = 11, D_RAW_KEYS = 15,
       D_FULLSCREEN = 23, D_POINTER = 24 };
enum { E_KEY = 0, E_MOUSE = 1, E_CLOSE = 2, E_TICK = 3, E_FOCUS = 4,
       E_WHEEL = 5, E_KEY_UP = 6, E_RESIZE = 7, E_SCAN = 8 };

struct event { int kind, a, b, c; };

static struct {
    DisplayChangeListener dcl;
    DisplayOptions *opts;
    QKbdState *kbd;
    int port;                   /* displayd's */
    int window;                 /* -1: none */
    int screen_w, screen_h;
    int w, h;                   /* the window's */
    uint32_t *pixels;
    size_t size;                /* the mapping's */
    bool fullscreen;
    bool swallow;               /* a hot key's own release */
    /* the picture in the window: pw x ph at (px, py), and for each of its
       columns the guest's */
    int px, py, pw, ph;
    int *column;
    DisplaySurface *surface;
    int buttons, mx, my;
    bool have_pos;
    bool hidden;                /* MyNOS's pointer, over the window */
    /* the thread's events, for the bottom half */
    QemuThread thread;
    QemuMutex lock;
    GArray *events;
    QEMUBH *bh;
} my = { .window = -1 };

static const DisplayChangeListenerOps dcl_ops;

/* ---- display/1 ---- */

static void start(wire_writer *w, int kind)
{
    wire_writer_init(w);
    wire_put_cstring(w, "display/1");
    wire_put_int(w, kind);
}

/* w sent (and size bytes of pixels after it, shared): 0, the reply in
   *msg and r at its value; -1 for an error (said, if say) */
static int request(wire_writer *w, void *pixels, size_t size,
                   wire_reader *r, mynos_msg_t **msg, bool say)
{
    int ch = mynos_connectToPort(my.port), ret = -1;

    if (ch >= 0) {
        if (mynos_send(ch, w->buf, w->len, 0) >= 0 &&
            (!pixels || mynos_send(ch, pixels, size, MYNOS_IPC_SHARED) >= 0) &&
            mynos_recv(ch, msg, 0, 0) >= 0) {
            wire_reader_init(r, (*msg)->start, (*msg)->size);
            if (wire_get_int(r) == 0) {
                ret = 0;
            } else {
                unsigned int n = 0;
                const char *e = wire_get_string(r, &n);
                if (say) {
                    error_report("display: %.*s", e ? (int)n : 0, e ? e : "");
                }
                mynos_freeMsg(msg);
            }
        }
        mynos_freeChannel(ch);
    }
    wire_writer_free(w);
    return ret;
}

static int simple(wire_writer *w)
{
    wire_reader r;
    mynos_msg_t *msg;

    if (request(w, NULL, 0, &r, &msg, true) < 0) {
        return -1;
    }
    mynos_freeMsg(&msg);
    return 0;
}

static void damage(int x, int y, int w, int h)
{
    wire_writer wr;

    start(&wr, D_DAMAGE);
    wire_put_int(&wr, my.window);
    wire_put_int(&wr, x);
    wire_put_int(&wr, y);
    wire_put_int(&wr, w);
    wire_put_int(&wr, h);
    simple(&wr);
}

/* ---- the window ---- */

/* how many of s's bytes, max at most, end with a whole UTF-8 character */
static int cut(const char *s, int max)
{
    int n = strlen(s);

    if (n > max) {
        for (n = max; n > 0 && (s[n] & 0xc0) == 0x80; n--) {
        }
    }
    return n;
}

static void set_title(void)
{
    static const char keys[] = "Ctrl+Alt+1, 2: screen, monitor; F: full screen";
    const char *name = qemu_get_vm_name();
    g_autofree char *t = name ? g_strdup_printf("QEMU (%s) - %s", name, keys)
                              : g_strdup_printf("QEMU - %s", keys);
    /* displayd takes 63 bytes: without the keys, then a cut name */
    if (name && strlen(t) > 63) {
        g_free(t);
        t = g_strdup_printf("QEMU (%.*s)", cut(name, 56), name);
    }
    wire_writer w;

    start(&w, D_SET_TITLE);
    wire_put_int(&w, my.window);
    wire_put_cstring(&w, t);
    simple(&w);
}

/* the window at w x h: made, or its size changed; new pixels, black */
static bool window_size(int w, int h)
{
    size_t size = QEMU_ALIGN_UP((size_t)w * h * 4, 4096);
    uint32_t *p;
    wire_writer wr;
    wire_reader r;
    mynos_msg_t *msg;
    bool made = my.window < 0;

    if (!made && w == my.w && h == my.h) {
        return true;
    }
    p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) {
        error_report("display: no memory for a %d x %d window", w, h);
        return false;
    }
    if (made) {
        start(&wr, D_CREATE);
        wire_put_cstring(&wr, "QEMU");
        wire_put_int(&wr, w);
        wire_put_int(&wr, h);
        if (request(&wr, NULL, 0, &r, &msg, true) < 0) {
            munmap(p, size);
            return false;
        }
        my.window = wire_get_int(&r);
        mynos_freeMsg(&msg);
        start(&wr, D_RAW_KEYS);
        wire_put_int(&wr, my.window);
        wire_put_bool(&wr, 1);
        simple(&wr);
        start(&wr, D_ATTACH);
        wire_put_int(&wr, my.window);
    } else {
        start(&wr, D_RESIZE);
        wire_put_int(&wr, my.window);
        wire_put_int(&wr, w);
        wire_put_int(&wr, h);
    }
    if (request(&wr, p, (size_t)w * h * 4, &r, &msg, true) < 0) {
        munmap(p, size);
        return false;
    }
    mynos_freeMsg(&msg);
    if (my.pixels) {
        munmap(my.pixels, my.size);
    }
    my.pixels = p;
    my.size = size;
    my.w = w;
    my.h = h;
    if (made) {
        set_title();
    }
    return true;
}

/* where the picture goes in the window, for the surface and the window's
   size as they are now */
static void place(void)
{
    int sw = surface_width(my.surface), sh = surface_height(my.surface), i;

    if (sw <= my.w && sh <= my.h) {
        int z = MIN(my.w / sw, my.h / sh);
        my.pw = sw * z;
        my.ph = sh * z;
    } else if ((int64_t)sw * my.h > (int64_t)sh * my.w) {
        my.pw = my.w;
        my.ph = MAX(1, (int64_t)sh * my.w / sw);
    } else {
        my.ph = my.h;
        my.pw = MAX(1, (int64_t)sw * my.h / sh);
    }
    my.px = (my.w - my.pw) / 2;
    my.py = (my.h - my.ph) / 2;
    my.column = g_renew(int, my.column, my.pw);
    for (i = 0; i < my.pw; i++) {
        my.column[i] = (int64_t)i * sw / my.pw;
    }
}

/* the guest's rectangle drawn in the window, and shown */
/* row j of a picture made smaller: each pixel the mean of those it stands
   for (dropping some would drop the thin strokes of the letters) */
static void shrink(uint32_t *d, int j, int x0, int x1)
{
    int sw = surface_width(my.surface), sh = surface_height(my.surface);
    int stride = surface_stride(my.surface), i, r, c;
    int r0 = (int64_t)j * sh / my.ph;
    int r1 = MIN(sh, ((int64_t)(j + 1) * sh + my.ph - 1) / my.ph);
    const uint8_t *base = surface_data(my.surface);

    for (i = x0; i < x1; i++) {
        int c0 = my.column[i];
        int c1 = MIN(sw, ((int64_t)(i + 1) * sw + my.pw - 1) / my.pw);
        uint32_t red = 0, green = 0, blue = 0, n = (r1 - r0) * (c1 - c0);

        for (r = r0; r < r1; r++) {
            const uint32_t *s = (const uint32_t *)(base + (size_t)r * stride);
            for (c = c0; c < c1; c++) {
                red += (s[c] >> 16) & 0xff;
                green += (s[c] >> 8) & 0xff;
                blue += s[c] & 0xff;
            }
        }
        d[i] = (red / n) << 16 | (green / n) << 8 | blue / n;
    }
}

static void draw(int x, int y, int w, int h)
{
    int sw, sh, x0, x1, y0, y1, i, j, last = -1;

    if (!my.surface || my.window < 0) {
        return;
    }
    sw = surface_width(my.surface);
    sh = surface_height(my.surface);
    x0 = MAX(x, 0);
    y0 = MAX(y, 0);
    x1 = MIN(x + w, sw);
    y1 = MIN(y + h, sh);
    if (x0 >= x1 || y0 >= y1) {
        return;
    }
    /* in the picture: every pixel that shows one of them */
    x0 = (int64_t)x0 * my.pw / sw;
    y0 = (int64_t)y0 * my.ph / sh;
    x1 = MIN(my.pw, ((int64_t)x1 * my.pw + sw - 1) / sw);
    y1 = MIN(my.ph, ((int64_t)y1 * my.ph + sh - 1) / sh);
    for (j = y0; j < y1; j++) {
        int row = (int64_t)j * sh / my.ph;
        const uint32_t *s = (const uint32_t *)
            ((uint8_t *)surface_data(my.surface) + (size_t)row * surface_stride(my.surface));
        uint32_t *d = my.pixels + (size_t)(my.py + j) * my.w + my.px;

        if (my.pw < sw) {
            shrink(d, j, x0, x1);
        } else if (row == last) {       /* enlarged: the row above again */
            memcpy(d + x0, d + x0 - my.w, (size_t)(x1 - x0) * 4);
        } else if (my.pw == sw) {
            memcpy(d + x0, s + x0, (size_t)(x1 - x0) * 4);
        } else {
            for (i = x0; i < x1; i++) {
                d[i] = s[my.column[i]];
            }
        }
        last = row;
    }
    damage(my.px + x0, my.py + y0, x1 - x0, y1 - y0);
}

static void draw_all(void)
{
    if (my.surface && my.window >= 0) {
        memset(my.pixels, 0, (size_t)my.w * my.h * 4);
        place();
        draw(0, 0, surface_width(my.surface), surface_height(my.surface));
        if (my.pw < my.w || my.ph < my.h) {
            damage(0, 0, my.w, my.h);
        }
    }
}

/* ---- QEMU's side ---- */

static void my_update(DisplayChangeListener *dcl, int x, int y, int w, int h)
{
    draw(x, y, w, h);
}

static void *event_thread(void *unused);

static void my_switch(DisplayChangeListener *dcl, DisplaySurface *surface)
{
    bool first = my.window < 0;

    my.surface = surface;
    if (!surface) {
        return;
    }
    if (!my.fullscreen) {
        /* the guest's size, twice if small; no larger than the screen has
           room for (the top bar and the title: 46 rows) */
        int w = surface_width(surface), h = surface_height(surface);
        int maxw = MAX(my.screen_w - 2, 320), maxh = MAX(my.screen_h - 48, 200);

        if (w <= 400 && h <= 300 && w * 2 <= maxw && h * 2 <= maxh) {
            w *= 2;
            h *= 2;
        }
        if (w > maxw || h > maxh) {
            if ((int64_t)w * maxh > (int64_t)h * maxw) {
                h = (int64_t)h * maxw / w;
                w = maxw;
            } else {
                w = (int64_t)w * maxh / h;
                h = maxh;
            }
        }
        if (!window_size(MAX(w, 16), MAX(h, 16))) {
            if (first) {
                exit(1);
            }
            my.surface = NULL;
            return;
        }
    }
    draw_all();
    if (first) {
        qemu_thread_create(&my.thread, "display", event_thread, NULL, QEMU_THREAD_DETACHED);
    }
}

static bool my_check_format(DisplayChangeListener *dcl, pixman_format_code_t f)
{
    return f == PIXMAN_x8r8g8b8 || f == PIXMAN_a8r8g8b8;
}

/* MyNOS's arrow or none over the window, as QEMU's other displays do: none
   when the guest's pointer is where MyNOS's is (a tablet), or when it is
   the only one meant (the whole screen). Not for a card that leaves its
   pointer to the display to draw (virtio-vga): the arrow stands for it */
static void set_pointer(void)
{
    QemuConsole *con = my.dcl.con;
    bool hide = qemu_console_is_graphic(con) && !qemu_console_get_cursor(con) &&
                !(my.opts->has_show_cursor && my.opts->show_cursor) &&
                (my.fullscreen || qemu_input_is_absolute(con));
    wire_writer w;

    if (hide == my.hidden || my.window < 0) {
        return;
    }
    my.hidden = hide;
    start(&w, D_POINTER);
    wire_put_int(&w, my.window);
    wire_put_int(&w, hide ? 3 : 0);     /* (an older displayd: the arrow) */
    simple(&w);
}

static void my_refresh(DisplayChangeListener *dcl)
{
    qemu_console_hw_update(dcl->con);
    set_pointer();
}

static const DisplayChangeListenerOps dcl_ops = {
    .dpy_name = "mynos",
    .dpy_refresh = my_refresh,
    .dpy_gfx_update = my_update,
    .dpy_gfx_switch = my_switch,
    .dpy_gfx_check_format = my_check_format,
};

/* ---- events ---- */

static void show_console(unsigned int n)
{
    QemuConsole *con = qemu_console_lookup_by_index(n);

    if (!con || con == my.dcl.con) {
        return;
    }
    qkbd_state_lift_all_keys(my.kbd);
    qemu_console_unregister_listener(&my.dcl);
    my.surface = NULL;
    qkbd_state_switch_console(my.kbd, con);
    qemu_console_register_listener(con, &my.dcl, &dcl_ops);
    qemu_console_hw_invalidate(con);
}

static void set_fullscreen(bool on)
{
    wire_writer w;

    start(&w, D_FULLSCREEN);
    wire_put_int(&w, my.window);
    wire_put_bool(&w, on);
    if (simple(&w) == 0) {
        my.fullscreen = on;         /* an E_RESIZE follows */
    }
}

static void key(int code)
{
    bool down = !(code & 0x80);
    unsigned int lnx = 0;
    QemuConsole *con = my.dcl.con;

    code &= ~0x80;
    if (code < qemu_input_map_atset1_to_linux_len) {
        lnx = qemu_input_map_atset1_to_linux[code];
    }
    if (!lnx) {
        return;
    }
    if (down && qkbd_state_modifier_get(my.kbd, QKBD_MOD_CTRL) &&
        qkbd_state_modifier_get(my.kbd, QKBD_MOD_ALT) &&
        ((lnx >= KEY_1 && lnx <= KEY_9) || lnx == KEY_F)) {
        if (lnx == KEY_F) {
            if (!my.swallow) {      /* (not at its repeats) */
                qkbd_state_lift_all_keys(my.kbd);
                set_fullscreen(!my.fullscreen);
            }
        } else {
            show_console(lnx - KEY_1);
        }
        my.swallow = true;
        return;
    }
    if (!down && my.swallow && ((lnx >= KEY_1 && lnx <= KEY_9) || lnx == KEY_F)) {
        my.swallow = false;
        return;
    }
    qkbd_state_key_event(my.kbd, lnx, down);
    if (down && QEMU_IS_TEXT_CONSOLE(con)) {
        QemuTextConsole *s = QEMU_TEXT_CONSOLE(con);
        if (lnx == KEY_ENTER) {
            qemu_text_console_put_keysym(s, '\n');
        } else {
            qemu_text_console_put_linux(s, lnx,
                qkbd_state_modifier_get(my.kbd, QKBD_MOD_CTRL));
        }
    }
}

static void mouse(int x, int y, int buttons)
{
    static uint32_t bmap[INPUT_BUTTON__MAX] = {
        [INPUT_BUTTON_LEFT] = 1, [INPUT_BUTTON_RIGHT] = 2, [INPUT_BUTTON_MIDDLE] = 4,
    };
    QemuConsole *con = my.dcl.con;

    if (!my.surface || !qemu_console_is_graphic(con)) {
        return;
    }
    /* in the guest's pixels */
    x = (int64_t)(x - my.px) * surface_width(my.surface) / my.pw;
    y = (int64_t)(y - my.py) * surface_height(my.surface) / my.ph;
    if (buttons != my.buttons) {
        qemu_input_update_buttons(con, bmap, my.buttons, buttons);
        my.buttons = buttons;
    }
    if (qemu_input_is_absolute(con)) {
        int w = surface_width(my.surface), h = surface_height(my.surface);
        qemu_input_queue_abs(con, INPUT_AXIS_X, MIN(MAX(x, 0), w - 1), 0, w);
        qemu_input_queue_abs(con, INPUT_AXIS_Y, MIN(MAX(y, 0), h - 1), 0, h);
    } else if (my.have_pos) {
        qemu_input_queue_rel(con, INPUT_AXIS_X, x - my.mx);
        qemu_input_queue_rel(con, INPUT_AXIS_Y, y - my.my);
    }
    my.mx = x;
    my.my = y;
    my.have_pos = true;
    qemu_input_event_sync();
}

static void wheel(int n)
{
    InputButton b = n > 0 ? INPUT_BUTTON_WHEEL_DOWN : INPUT_BUTTON_WHEEL_UP;

    if (!qemu_console_is_graphic(my.dcl.con)) {
        return;
    }
    for (n = MIN(abs(n), 16); n > 0; n--) {
        qemu_input_queue_btn(my.dcl.con, b, true);
        qemu_input_event_sync();
        qemu_input_queue_btn(my.dcl.con, b, false);
        qemu_input_event_sync();
    }
}

/* in the main loop: what the thread received */
static void handle_events(void *unused)
{
    GArray *a;
    unsigned int i;

    qemu_mutex_lock(&my.lock);
    a = my.events;
    my.events = g_array_new(false, false, sizeof(struct event));
    qemu_mutex_unlock(&my.lock);
    for (i = 0; i < a->len; i++) {
        struct event *e = &g_array_index(a, struct event, i);
        switch (e->kind) {
        case E_KEY:             /* a character for QEMU's own consoles */
            if (QEMU_IS_TEXT_CONSOLE(my.dcl.con) &&
                !qkbd_state_modifier_get(my.kbd, QKBD_MOD_CTRL) &&
                !qkbd_state_modifier_get(my.kbd, QKBD_MOD_ALT)) {
                qemu_text_console_put_keysym(QEMU_TEXT_CONSOLE(my.dcl.con), e->a);
            }
            break;
        case E_SCAN:
            key(e->a);
            break;
        case E_MOUSE:
            mouse(e->a, e->b, e->c);
            break;
        case E_WHEEL:
            wheel(e->a);
            break;
        case E_FOCUS:
            if (!e->a) {
                qkbd_state_lift_all_keys(my.kbd);
                my.swallow = false;
                my.have_pos = false;
            }
            break;
        case E_RESIZE:                  /* the whole screen, or back from it */
            if (window_size(e->a, e->b)) {
                if (my.fullscreen) {
                    draw_all();
                } else {
                    my_switch(&my.dcl, my.surface);
                }
            }
            break;
        case E_CLOSE:
            if (!my.opts->has_window_close || my.opts->window_close) {
                shutdown_action = SHUTDOWN_ACTION_POWEROFF;
                qemu_system_shutdown_request(SHUTDOWN_CAUSE_HOST_UI);
            }
            break;
        }
    }
    g_array_free(a, true);
}

static void *event_thread(void *unused)
{
    for (;;) {
        wire_writer w;
        wire_reader r;
        mynos_msg_t *msg;
        struct event e = { E_CLOSE, 0, 0, 0 };
        const char *s;
        unsigned int n;
        bool gone;

        start(&w, D_NEXT_EVENT);
        wire_put_int(&w, my.window);
        wire_put_int(&w, 0);                    /* until one comes */
        gone = request(&w, NULL, 0, &r, &msg, false) < 0;
        if (!gone) {
            e.kind = wire_get_int(&r);
            switch (e.kind) {
            case E_MOUSE:
                e.a = wire_get_int(&r);
                e.b = wire_get_int(&r);
                e.c = wire_get_int(&r);
                break;
            case E_RESIZE:
                e.a = wire_get_int(&r);
                e.b = wire_get_int(&r);
                break;
            case E_WHEEL: case E_SCAN:
                e.a = wire_get_int(&r);
                break;
            case E_FOCUS:
                e.a = wire_get_bool(&r);
                break;
            case E_KEY:                         /* as the layout has it */
                s = wire_get_string(&r, &n);
                e.a = !r.error && n == 1 && s[0] >= ' ' && s[0] < 0x7f ? s[0] : 0;
                break;
            }
            mynos_freeMsg(&msg);
            if ((e.kind == E_KEY && !e.a) || e.kind == E_KEY_UP || e.kind == E_TICK) {
                continue;                       /* (the other keys: E_SCAN's) */
            }
        }
        qemu_mutex_lock(&my.lock);
        g_array_append_val(my.events, e);
        qemu_mutex_unlock(&my.lock);
        qemu_bh_schedule(my.bh);
        if (gone) {                             /* the window or displayd */
            return NULL;
        }
    }
}

/* ---- start and end ---- */

static void my_init(DisplayState *ds, DisplayOptions *o)
{
    QemuConsole *con = qemu_console_lookup_by_index(0);
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;

    my.port = mynos_registryLookUp((char *)"display");
    if (my.port >= 0) {
        start(&w, D_INFO);
        if (request(&w, NULL, 0, &r, &msg, true) == 0) {
            my.screen_w = wire_get_int(&r);
            my.screen_h = wire_get_int(&r);
            mynos_freeMsg(&msg);
        }
    }
    if (my.screen_w <= 0) {
        error_report("no graphical session: start it (gui), or use "
                     "-nographic or -display vnc=:0");
        exit(1);
    }
    if (!con) {
        return;
    }
    my.opts = o;
    qemu_mutex_init(&my.lock);
    my.events = g_array_new(false, false, sizeof(struct event));
    my.bh = qemu_bh_new(handle_events, NULL);
    my.kbd = qkbd_state_init(con);
    qemu_console_register_listener(con, &my.dcl, &dcl_ops);
    if (o->has_full_screen && o->full_screen && my.window >= 0) {
        set_fullscreen(true);
    }
}

static void my_cleanup(void)
{
    wire_writer w;

    if (my.window >= 0) {
        start(&w, D_DESTROY);
        wire_put_int(&w, my.window);
        simple(&w);
        my.window = -1;
    }
}

static QemuDisplay display_mynos = {
    .type = DISPLAY_TYPE_MYNOS,
    .init = my_init,
    .cleanup = my_cleanup,
    .vc = "vc",
};

static void register_mynos(void)
{
    qemu_display_register(&display_mynos);
}

type_init(register_mynos);
