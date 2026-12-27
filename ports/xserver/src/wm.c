/*
 * The window manager (doc/decisions/xserver.md, 2 and 4): a client of the
 * server, on a thread of its own in the same process. displayd draws the
 * frames, moves and raises the windows; here is what X programs expect of
 * a window manager (ICCCM, EWMH): their windows mapped at a size that can be
 * shown, titles, the focus, closing, the whole screen, a title they draw
 * themselves; and the clipboard, X's CLIPBOARD and clipboard/1 the same.
 *
 * It tells the server what it cannot read in time by itself (struct props)
 * and is told by it, through a pipe, what the user did (wm_tell).
 *
 * The clipboard goes to X programs only while one of X's windows has the
 * keys: a far machine's program does not read what is copied elsewhere.
 *
 * With -rooted only the clipboard is here (clip_only): the X screen is one
 * window of displayd's, its windows are managed by X's own window manager
 * (twm in MyNOX), and "X has the keys" is that one window having them.
 */
#include <errno.h>
#include <poll.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <xcb/xcb.h>
#include <xcb/xfixes.h>
#include <mynos_registry.h>
#include "xmynos.h"

/* ---- what is known of each window ---- */

struct win {
    struct win *next;
    struct props p;
    int base_w, base_h, inc_w, inc_h, max_w, max_h, hint_w, hint_h;   /* WM_NORMAL_HINTS */
    int input;                          /* WM_HINTS: gives itself the focus if 0 */
    int takes, deletes;                 /* WM_PROTOCOLS */
    int maximized;
    int old_w, old_h;                   /* before that */
};
static struct win *all;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int told[2] = { -1, -1 };        /* wm_tell's pipe */
static int clip_only;                   /* -rooted: the clipboard alone */
struct tell { int what; unsigned int xid; int a, b; };

static struct win *
find(unsigned int xid)
{
    struct win *w;

    for (w = all; w && w->p.xid != xid; w = w->next)
        ;
    return w;
}

int
props_get(unsigned int xid, struct props *out)
{
    struct win *w;

    pthread_mutex_lock(&lock);
    if ((w = find(xid)))
        *out = w->p;
    pthread_mutex_unlock(&lock);
    return w != NULL;
}

void
props_shown(unsigned int xid, int id)
{
    struct win *w;

    pthread_mutex_lock(&lock);
    if ((w = find(xid)))
        w->p.id = id;
    pthread_mutex_unlock(&lock);
}

void
wm_tell(int what, unsigned int xid, int a, int b)
{
    struct tell t = { what, xid, a, b };

    if (told[1] < 0)
        return;                         /* (not started) */
    if (write(told[1], &t, sizeof t) != sizeof t)
        fprintf(stderr, "Xmynos: the window manager was not told\n");
}

/* ---- atoms ---- */

#define ATOMS(A) \
    A(WM_PROTOCOLS) A(WM_DELETE_WINDOW) A(WM_TAKE_FOCUS) A(WM_STATE) A(WM_S0) A(WM_CHANGE_STATE) \
    A(UTF8_STRING) A(_NET_SUPPORTED) A(_NET_SUPPORTING_WM_CHECK) A(_NET_WM_NAME) \
    A(_NET_CLIENT_LIST) A(_NET_CLIENT_LIST_STACKING) A(_NET_ACTIVE_WINDOW) A(_NET_WORKAREA) \
    A(_NET_NUMBER_OF_DESKTOPS) A(_NET_CURRENT_DESKTOP) A(_NET_DESKTOP_GEOMETRY) \
    A(_NET_DESKTOP_VIEWPORT) A(_NET_CLOSE_WINDOW) A(_NET_WM_MOVERESIZE) A(_NET_FRAME_EXTENTS) \
    A(_NET_REQUEST_FRAME_EXTENTS) A(_NET_WM_STATE) A(_NET_WM_STATE_FULLSCREEN) \
    A(_NET_WM_STATE_MAXIMIZED_VERT) A(_NET_WM_STATE_MAXIMIZED_HORZ) A(_NET_WM_STATE_FOCUSED) \
    A(_NET_WM_STATE_MODAL) A(_MOTIF_WM_HINTS) \
    A(CLIPBOARD) A(TARGETS) A(TIMESTAMP) A(TEXT) A(INCR) A(_XMYNOS_CLIP)
enum {
#define A(n) a_##n,
    ATOMS(A)
#undef A
    a_text_utf8, a_text_plain, a_image_png, NATOMS
};
static const char *const atom_names[NATOMS] = {
#define A(n) #n,
    ATOMS(A)
#undef A
    "text/plain;charset=utf-8", "text/plain", "image/png"
};
static xcb_atom_t at[NATOMS];

static xcb_connection_t *c;
static xcb_window_t root, me;
static xcb_window_t active;             /* the one with displayd's focus */
static int now;                         /* the server's time, as last told */

static void
atoms(void)
{
    xcb_intern_atom_cookie_t k[NATOMS];
    int i;

    for (i = 0; i < NATOMS; i++)
        k[i] = xcb_intern_atom(c, 0, strlen(atom_names[i]), atom_names[i]);
    for (i = 0; i < NATOMS; i++) {
        xcb_intern_atom_reply_t *r = xcb_intern_atom_reply(c, k[i], NULL);

        at[i] = r ? r->atom : XCB_ATOM_NONE;
        free(r);
    }
}

/* ---- properties ---- */

static xcb_get_property_cookie_t
ask(xcb_window_t w, xcb_atom_t p, unsigned int words)
{
    return xcb_get_property(c, 0, w, p, XCB_GET_PROPERTY_TYPE_ANY, 0, words);
}

static xcb_get_property_reply_t *
got(xcb_get_property_cookie_t k)
{
    xcb_get_property_reply_t *r = xcb_get_property_reply(c, k, NULL);

    if (r && r->type == XCB_ATOM_NONE) {
        free(r);
        return NULL;
    }
    return r;
}

static void
set32(xcb_window_t w, xcb_atom_t p, xcb_atom_t type, int n, const uint32_t *v)
{
    xcb_change_property(c, XCB_PROP_MODE_REPLACE, w, p, type, 32, n, v);
}

/* text into a title of displayd's: UTF-8, whole characters; the old STRING
   is Latin-1 */
static void
title(struct win *w, xcb_get_property_reply_t *r)
{
    const unsigned char *s = xcb_get_property_value(r);
    int n = xcb_get_property_value_length(r), utf8 = r->type == at[a_UTF8_STRING], i, k = 0;

    for (i = 0; i < n && s[i]; i++) {
        int len = 1, j;

        if (utf8 && s[i] >= 0xC0)
            len = s[i] >= 0xF0 ? 4 : s[i] >= 0xE0 ? 3 : 2;
        if (!utf8 && s[i] >= 0x80) {
            if (k + 2 >= (int) sizeof w->p.title)
                break;
            w->p.title[k++] = 0xC0 | s[i] >> 6;
            w->p.title[k++] = 0x80 | (s[i] & 0x3F);
            continue;
        }
        if (i + len > n || k + len >= (int) sizeof w->p.title)
            break;
        for (j = 0; j < len; j++)
            w->p.title[k++] = s[i + j] < 0x20 ? ' ' : s[i + j];
        i += len - 1;
    }
    w->p.title[k] = 0;
}

/* all that is asked of a window, at once (one trip to the server) */
static void
read_props(struct win *w)
{
    xcb_window_t id = w->p.xid;
    xcb_get_property_cookie_t kn = ask(id, at[a__NET_WM_NAME], 64), ko = ask(id, XCB_ATOM_WM_NAME, 64),
        kt = ask(id, XCB_ATOM_WM_TRANSIENT_FOR, 1), ks = ask(id, XCB_ATOM_WM_NORMAL_HINTS, 18),
        kh = ask(id, XCB_ATOM_WM_HINTS, 9), kp = ask(id, at[a_WM_PROTOCOLS], 32),
        km = ask(id, at[a__MOTIF_WM_HINTS], 5), ke = ask(id, at[a__NET_WM_STATE], 32);
    xcb_get_property_reply_t *r, *o;
    struct win v;
    int fixed = 0;

    pthread_mutex_lock(&lock);
    v = *w;
    pthread_mutex_unlock(&lock);
    r = got(kn);
    o = got(ko);
    if (r || o)
        title(&v, r ? r : o);
    free(r);
    free(o);
    v.p.parent = 0;
    if ((r = got(kt))) {
        if (r->format == 32 && xcb_get_property_value_length(r) >= 4)
            v.p.parent = *(uint32_t *) xcb_get_property_value(r);
        free(r);
    }
    v.base_w = v.base_h = v.inc_w = v.inc_h = v.max_w = v.max_h = v.hint_w = v.hint_h = 0;
    v.p.placed = 0;
    if ((r = got(ks))) {
        /* WM_SIZE_HINTS: flags, 4 old, min, max, increments, aspects, base, gravity */
        uint32_t h[18] = { 0 };
        int n = xcb_get_property_value_length(r);

        if (r->format == 32)
            memcpy(h, xcb_get_property_value(r), n < (int) sizeof h ? n : (int) sizeof h);
        v.p.placed = (h[0] & 5) != 0;  /* (USPosition, PPosition) */
        if (h[0] & 16) { v.hint_w = h[5]; v.hint_h = h[6]; }
        if (h[0] & 32) { v.max_w = h[7]; v.max_h = h[8]; }
        if (h[0] & 64) { v.inc_w = h[9]; v.inc_h = h[10]; }
        if (h[0] & 256) { v.base_w = h[15]; v.base_h = h[16]; }
        else { v.base_w = v.hint_w; v.base_h = v.hint_h; }
        if (!(h[0] & 16)) { v.hint_w = v.base_w; v.hint_h = v.base_h; }
        fixed = (h[0] & 48) == 48 && v.hint_w == v.max_w && v.hint_h == v.max_h;
        free(r);
    }
    v.p.min_w = fixed ? 0 : v.hint_w > 16 ? v.hint_w : 16;
    v.p.min_h = fixed ? 0 : v.hint_h > 16 ? v.hint_h : 16;
    v.input = 1;
    if ((r = got(kh))) {
        uint32_t *h = xcb_get_property_value(r);

        if (r->format == 32 && xcb_get_property_value_length(r) >= 8 && (h[0] & 1))
            v.input = h[1] != 0;
        free(r);
    }
    v.takes = v.deletes = 0;
    if ((r = got(kp))) {
        xcb_atom_t *a = xcb_get_property_value(r);
        int i, n = r->format == 32 ? xcb_get_property_value_length(r) / 4 : 0;

        for (i = 0; i < n; i++) {
            v.takes |= a[i] == at[a_WM_TAKE_FOCUS];
            v.deletes |= a[i] == at[a_WM_DELETE_WINDOW];
        }
        free(r);
    }
    v.p.bare = 0;
    if ((r = got(km))) {
        uint32_t *h = xcb_get_property_value(r);

        /* (flags' 2: the decorations are said; none, or without a title) */
        if (r->format == 32 && xcb_get_property_value_length(r) >= 12 && (h[0] & 2))
            v.p.bare = h[2] == 0;
        free(r);
    }
    r = got(ke);
    if (r && !w->p.id) {                /* (before it is shown it says it itself) */
        xcb_atom_t *a = xcb_get_property_value(r);
        int i, n = r->format == 32 ? xcb_get_property_value_length(r) / 4 : 0;

        for (i = 0; i < n; i++) {
            v.p.fullscreen |= a[i] == at[a__NET_WM_STATE_FULLSCREEN];
            v.maximized |= a[i] == at[a__NET_WM_STATE_MAXIMIZED_VERT];
        }
    }
    free(r);
    pthread_mutex_lock(&lock);
    v.p.id = w->p.id;                   /* (the server's, meanwhile) */
    v.next = w->next;
    *w = v;
    pthread_mutex_unlock(&lock);
}

static void
client_list(void)
{
    uint32_t v[1024];
    struct win *w;
    int n = 0;

    for (w = all; w && n < 1024; w = w->next)
        v[n++] = w->p.xid;
    set32(root, at[a__NET_CLIENT_LIST], XCB_ATOM_WINDOW, n, v);
    set32(root, at[a__NET_CLIENT_LIST_STACKING], XCB_ATOM_WINDOW, n, v);
}

/* what EWMH's state says of it */
static void
say_state(struct win *w)
{
    uint32_t v[4];
    int n = 0;

    if (w->p.fullscreen)
        v[n++] = at[a__NET_WM_STATE_FULLSCREEN];
    if (w->maximized) {
        v[n++] = at[a__NET_WM_STATE_MAXIMIZED_VERT];
        v[n++] = at[a__NET_WM_STATE_MAXIMIZED_HORZ];
    }
    if (w->p.xid == active)
        v[n++] = at[a__NET_WM_STATE_FOCUSED];
    set32(w->p.xid, at[a__NET_WM_STATE], XCB_ATOM_ATOM, n, v);
}

static void
say_extents(xcb_window_t id, int bare)
{
    uint32_t v[4] = { 1, 1, TITLE_BAR + 1, 1 };

    if (bare)
        memset(v, 0, sizeof v);
    set32(id, at[a__NET_FRAME_EXTENTS], XCB_ATOM_CARDINAL, 4, v);
}

/* ---- sizes ---- */

/* the largest content displayd shows whole */
static int room_w(void) { return screen_w - 2; }
static int room_h(struct win *w) { return screen_h - TOP_BAR - (w->p.bare ? 0 : TITLE_BAR) - 2; }

static void
fit(struct win *w, int *ww, int *hh)
{
    if (*ww > room_w()) *ww = room_w();
    if (*hh > room_h(w)) *hh = room_h(w);
    if (*ww < 16) *ww = 16;
    if (*hh < 16) *hh = 16;
}

/* the size the user asks for, as its hints allow */
static void
hinted(struct win *w, int *ww, int *hh)
{
    if (w->max_w > 0 && *ww > w->max_w) *ww = w->max_w;
    if (w->max_h > 0 && *hh > w->max_h) *hh = w->max_h;
    if (*ww < w->hint_w) *ww = w->hint_w;
    if (*hh < w->hint_h) *hh = w->hint_h;
    if (w->inc_w > 1 && *ww > w->base_w) *ww -= (*ww - w->base_w) % w->inc_w;
    if (w->inc_h > 1 && *hh > w->base_h) *hh -= (*hh - w->base_h) % w->inc_h;
    fit(w, ww, hh);
}

static void
size(struct win *w, int ww, int hh)
{
    uint32_t v[2] = { ww, hh };

    xcb_configure_window(c, w->p.xid, XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT, v);
}

static void
place(struct win *w, int x, int y)
{
    uint32_t v[2] = { x, y };

    xcb_configure_window(c, w->p.xid, XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y, v);
}

/* ---- the life of a window ---- */

static void
map_request(xcb_window_t id)
{
    struct win *w = find(id);
    xcb_get_geometry_reply_t *g;
    uint32_t v[2], none = 0;
    int ww, hh;

    if (!w) {
        uint32_t mask = XCB_EVENT_MASK_PROPERTY_CHANGE;

        if (!(w = calloc(1, sizeof *w)))
            return;
        w->p.xid = id;
        xcb_change_window_attributes(c, id, XCB_CW_EVENT_MASK, &mask);
        read_props(w);
        if (!w->p.title[0] && find(w->p.parent))   /* (a dialog without a name: its window's) */
            strcpy(w->p.title, find(w->p.parent)->p.title);
        if (!(g = xcb_get_geometry_reply(c, xcb_get_geometry(c, id), NULL))) {
            free(w);
            return;                     /* (gone already) */
        }
        ww = g->width;
        hh = g->height;
        if (g->x == 0 && g->y == 0)     /* (many say a place, the corner) */
            w->p.placed = 0;
        fit(w, &ww, &hh);
        w->old_w = ww;
        w->old_h = hh;
        if (w->maximized) {
            ww = room_w();
            hh = room_h(w);
            w->p.placed = 1;
            place(w, 1, TOP_BAR + (w->p.bare ? 0 : TITLE_BAR) + 1);
        }
        else if (!w->p.placed && w->p.parent) {
            /* a dialog: in the middle of its window */
            xcb_get_geometry_reply_t *o = xcb_get_geometry_reply(c, xcb_get_geometry(c, w->p.parent), NULL);

            if (o && w->p.parent != root) {
                place(w, o->x + (o->width - ww) / 2, o->y + (o->height - hh) / 2);
                w->p.placed = 1;
            }
            free(o);
        }
        if (ww != g->width || hh != g->height)
            size(w, ww, hh);
        free(g);
        xcb_configure_window(c, id, XCB_CONFIG_WINDOW_BORDER_WIDTH, &none);
        say_extents(id, w->p.bare);
        pthread_mutex_lock(&lock);
        w->next = all;
        all = w;
        pthread_mutex_unlock(&lock);
        client_list();
    }
    v[0] = 1;                           /* (NormalState) */
    v[1] = 0;
    set32(id, at[a_WM_STATE], at[a_WM_STATE], 2, v);
    if (w->p.fullscreen || w->maximized)
        say_state(w);
    xcb_map_window(c, id);
}

static void
gone(xcb_window_t id, int destroyed)
{
    struct win **p, *w;

    pthread_mutex_lock(&lock);
    for (p = &all; (w = *p) && w->p.xid != id; p = &w->next)
        ;
    if (w)
        *p = w->next;
    pthread_mutex_unlock(&lock);
    if (!w)
        return;
    if (!destroyed) {
        uint32_t v[2] = { 0, 0 };       /* (WithdrawnState) */

        set32(id, at[a_WM_STATE], at[a_WM_STATE], 2, v);
        xcb_delete_property(c, id, at[a__NET_WM_STATE]);
    }
    free(w);
    client_list();
}

/* a program places or sizes a window of its own */
static void
configure_request(xcb_configure_request_event_t *e)
{
    struct win *w = find(e->window);
    uint32_t v[7];
    int n = 0, ww = e->width, hh = e->height;
    uint16_t mask = e->value_mask;

    if (w) {
        if (w->p.fullscreen)            /* (its size is the screen's) */
            mask &= ~(XCB_CONFIG_WINDOW_X | XCB_CONFIG_WINDOW_Y | XCB_CONFIG_WINDOW_WIDTH | XCB_CONFIG_WINDOW_HEIGHT);
        fit(w, &ww, &hh);
        mask &= ~(XCB_CONFIG_WINDOW_BORDER_WIDTH | XCB_CONFIG_WINDOW_SIBLING | XCB_CONFIG_WINDOW_STACK_MODE);
    }
    if (mask & XCB_CONFIG_WINDOW_X) v[n++] = (int32_t) e->x;
    if (mask & XCB_CONFIG_WINDOW_Y) v[n++] = (int32_t) e->y;
    if (mask & XCB_CONFIG_WINDOW_WIDTH) v[n++] = ww;
    if (mask & XCB_CONFIG_WINDOW_HEIGHT) v[n++] = hh;
    if (mask & XCB_CONFIG_WINDOW_BORDER_WIDTH) v[n++] = e->border_width;
    if (mask & XCB_CONFIG_WINDOW_SIBLING) v[n++] = e->sibling;
    if (mask & XCB_CONFIG_WINDOW_STACK_MODE) v[n++] = e->stack_mode;
    if (mask)
        xcb_configure_window(c, e->window, mask, v);
    if (w) {
        /* ICCCM 4.1.5: told even when nothing changed */
        xcb_get_geometry_reply_t *g = xcb_get_geometry_reply(c, xcb_get_geometry(c, e->window), NULL);
        xcb_configure_notify_event_t o;

        if (!g)
            return;
        memset(&o, 0, sizeof o);
        o.response_type = XCB_CONFIGURE_NOTIFY;
        o.event = o.window = e->window;
        o.x = g->x;
        o.y = g->y;
        o.width = g->width;
        o.height = g->height;
        xcb_send_event(c, 0, e->window, XCB_EVENT_MASK_STRUCTURE_NOTIFY, (char *) &o);
        free(g);
    }
}

static void
message(xcb_window_t id, xcb_atom_t type, uint32_t a, uint32_t b)
{
    xcb_client_message_event_t m;

    memset(&m, 0, sizeof m);
    m.response_type = XCB_CLIENT_MESSAGE;
    m.format = 32;
    m.window = id;
    m.type = type;
    m.data.data32[0] = a;
    m.data.data32[1] = b;
    xcb_send_event(c, 0, id, XCB_EVENT_MASK_NO_EVENT, (char *) &m);
}

/* ---- the clipboard ---- */

enum { C_SET_ITEM = 3, C_GET_ITEM = 2 };
#define CLIP_MAX (4 << 20)              /* a picture's, the service's */
static int clip_port = -1;
static xcb_timestamp_t clip_since;
static int clip_ours;                   /* CLIPBOARD is MyNOS's */
static char *clip_last;                 /* what both have: not taken again */
static unsigned int clip_last_n;
static int clip_last_kind;
static xcb_atom_t clip_wants;           /* the conversion asked of an X program */
static char *incr;                      /* one that comes in pieces */
static unsigned int incr_n;
static int incr_on;

static int
clip_call(wire_writer *w, wire_reader *r, mynos_msg_t **msg)
{
    int ch, ok = -1;

    if (clip_port < 0)
        clip_port = mynos_registryLookUp((char *) "clipboard");
    if (clip_port >= 0 && (ch = mynos_connectToPort(clip_port)) >= 0) {
        if (mynos_send(ch, w->buf, w->len, 0) >= 0 && mynos_recv(ch, msg, 0, 2000) >= 0) {
            wire_reader_init(r, (*msg)->start, (*msg)->size);
            if (wire_get_int(r) == 0)
                ok = 0;
            else
                mynos_freeMsg(msg);
        }
        mynos_freeChannel(ch);
    }
    wire_writer_free(w);
    return ok;
}

static void
clip_keep(int kind, const char *s, unsigned int n)
{
    char *m = malloc(n ? n : 1);

    if (!m)
        return;
    memcpy(m, s, n);
    free(clip_last);
    clip_last = m;
    clip_last_n = n;
    clip_last_kind = kind;
}

/* what is copied in MyNOS: 1 if it is new. A text (0) or a picture (2);
   files' names are not X's business */
static int
clip_read(void)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;
    unsigned int n = 0;
    const char *s = NULL;
    int kind = -1, new = 0;

    wire_writer_init(&w);
    wire_put_cstring(&w, "clipboard/1");
    wire_put_int(&w, C_GET_ITEM);
    if (clip_call(&w, &r, &msg) < 0)
        return 0;
    if (wire_get_bool(&r)) {            /* (an option) */
        kind = (int) wire_get_int(&r);
        if (kind == 0 || kind == 2)
            s = wire_get_string(&r, &n);
    }
    if (s && !r.error && (!clip_last || kind != clip_last_kind || n != clip_last_n || memcmp(s, clip_last, n))) {
        clip_keep(kind, s, n);
        new = 1;
    }
    mynos_freeMsg(&msg);
    return new;
}

static void
clip_write(int kind, const char *s, unsigned int n)
{
    wire_writer w;
    wire_reader r;
    mynos_msg_t *msg;

    if (!n || n > CLIP_MAX || (clip_last && kind == clip_last_kind && n == clip_last_n && !memcmp(s, clip_last, n)))
        return;
    wire_writer_init(&w);
    wire_put_cstring(&w, "clipboard/1");
    wire_put_int(&w, C_SET_ITEM);
    wire_put_int(&w, kind);
    wire_put_string(&w, s, n);
    if (clip_call(&w, &r, &msg) == 0) {
        mynos_freeMsg(&msg);
        clip_keep(kind, s, n);
    }
}

/* one of X's windows has the keys: what was copied elsewhere is X's too */
static void
clip_enter(void)
{
    if (!clip_read())
        return;
    clip_since = now;
    clip_ours = 1;
    xcb_set_selection_owner(c, me, at[a_CLIPBOARD], clip_since);
}

/* an X program pastes */
static void
clip_request(xcb_selection_request_event_t *e)
{
    xcb_selection_notify_event_t o;
    xcb_atom_t prop = e->property ? e->property : e->target;

    memset(&o, 0, sizeof o);
    o.response_type = XCB_SELECTION_NOTIFY;
    o.time = e->time;
    o.requestor = e->requestor;
    o.selection = e->selection;
    o.target = e->target;
    if (e->selection == at[a_CLIPBOARD] && active && clip_last) {
        if (e->target == at[a_TARGETS]) {
            uint32_t t[8];
            int n = 0;

            t[n++] = at[a_TARGETS];
            t[n++] = at[a_TIMESTAMP];
            if (clip_last_kind == 2)
                t[n++] = at[a_image_png];
            else {
                t[n++] = at[a_UTF8_STRING];
                t[n++] = at[a_text_utf8];
                t[n++] = at[a_text_plain];
                t[n++] = at[a_TEXT];
                t[n++] = XCB_ATOM_STRING;
            }
            set32(e->requestor, prop, XCB_ATOM_ATOM, n, t);
            o.property = prop;
        }
        else if (e->target == at[a_TIMESTAMP]) {
            set32(e->requestor, prop, XCB_ATOM_INTEGER, 1, &clip_since);
            o.property = prop;
        }
        else if (clip_last_kind == 2 ? e->target == at[a_image_png] :
                 e->target == at[a_UTF8_STRING] || e->target == at[a_text_utf8] || e->target == at[a_text_plain] ||
                 e->target == at[a_TEXT] || e->target == XCB_ATOM_STRING) {
            /* (UTF-8 for the old STRING too: what programs of today read) */
            xcb_change_property(c, XCB_PROP_MODE_REPLACE, e->requestor, prop,
                                e->target == at[a_TEXT] ? at[a_UTF8_STRING] : e->target, 8, clip_last_n, clip_last);
            o.property = prop;
        }
    }
    xcb_send_event(c, 0, e->requestor, XCB_EVENT_MASK_NO_EVENT, (char *) &o);
}

/* an X program copied: what it has is asked, the whole of it */
static void
clip_owner(xcb_xfixes_selection_notify_event_t *e)
{
    if (e->selection != at[a_CLIPBOARD] || e->owner == me)
        return;
    clip_ours = 0;
    if (!e->owner)
        return;
    incr_on = 0;
    clip_wants = at[a_TARGETS];
    now = e->timestamp;
    xcb_convert_selection(c, me, at[a_CLIPBOARD], clip_wants, at[a__XMYNOS_CLIP], e->selection_timestamp);
}

static void
clip_done(const char *s, unsigned int n)
{
    clip_write(clip_wants == at[a_image_png] ? 2 : 0, s, n);
    clip_wants = 0;
}

static xcb_get_property_reply_t *
clip_take(void)
{
    return xcb_get_property_reply(c, xcb_get_property(c, 1, me, at[a__XMYNOS_CLIP], XCB_GET_PROPERTY_TYPE_ANY,
                                                      0, CLIP_MAX / 4 + 1), NULL);
}

static void
clip_answer(xcb_selection_notify_event_t *e)
{
    xcb_get_property_reply_t *r;

    if (e->selection != at[a_CLIPBOARD] || !clip_wants || e->target != clip_wants || !e->property)
        return;
    if (!(r = clip_take()))
        return;
    if (clip_wants == at[a_TARGETS]) {
        xcb_atom_t *a = xcb_get_property_value(r);
        int i, n = r->format == 32 ? xcb_get_property_value_length(r) / 4 : 0;

        clip_wants = 0;
        for (i = 0; i < n; i++)
            if (a[i] == at[a_UTF8_STRING] || (a[i] == at[a_image_png] && !clip_wants))
                clip_wants = a[i];
        if (!n)
            clip_wants = at[a_UTF8_STRING];   /* (an old program: a text, if anything) */
        if (clip_wants)
            xcb_convert_selection(c, me, at[a_CLIPBOARD], clip_wants, at[a__XMYNOS_CLIP], e->time);
    }
    else if (r->type == at[a_INCR]) {
        /* (in pieces: each a change of the property, taken by deleting it) */
        free(incr);
        incr = NULL;
        incr_n = 0;
        incr_on = 1;
    }
    else
        clip_done(xcb_get_property_value(r), xcb_get_property_value_length(r));
    free(r);
}

static void
clip_piece(void)
{
    xcb_get_property_reply_t *r = clip_take();
    int n = r ? xcb_get_property_value_length(r) : 0;

    if (!r)
        return;
    if (n == 0) {
        incr_on = 0;
        clip_done(incr ? incr : "", incr_n);
        free(incr);
        incr = NULL;
    }
    else if (incr_n + n > CLIP_MAX) {
        incr_on = 0;
        clip_wants = 0;
        fprintf(stderr, "Xmynos: what was copied is larger than 4 MB: not taken\n");
    }
    else {
        char *m = realloc(incr, incr_n + n);

        if (m) {
            memcpy(m + incr_n, xcb_get_property_value(r), n);
            incr = m;
            incr_n += n;
        }
    }
    free(r);
}

/* ---- what the user did ---- */

static void
focus(struct tell *t)
{
    struct win *w = t->xid ? find(t->xid) : NULL;
    xcb_window_t was = active;
    uint32_t v = XCB_STACK_MODE_ABOVE;

    now = t->a;
    active = w ? w->p.xid : 0;
    set32(root, at[a__NET_ACTIVE_WINDOW], XCB_ATOM_WINDOW, 1, &active);
    if (was && (was != active) && find(was))
        say_state(find(was));
    if (!w) {
        xcb_set_input_focus(c, XCB_INPUT_FOCUS_NONE, XCB_NONE, XCB_CURRENT_TIME);
        return;
    }
    xcb_configure_window(c, w->p.xid, XCB_CONFIG_WINDOW_STACK_MODE, &v);
    if (w->input)
        xcb_set_input_focus(c, XCB_INPUT_FOCUS_NONE, w->p.xid, XCB_CURRENT_TIME);
    if (w->takes)
        message(w->p.xid, at[a_WM_PROTOCOLS], at[a_WM_TAKE_FOCUS], now);
    say_state(w);
    if (!was)
        clip_enter();
}

/* -rooted: X's one window has the keys (on), or another program has them */
static void
keys(struct tell *t)
{
    xcb_window_t was = active;

    now = t->a;
    active = t->b ? root : 0;
    if (active && !was)
        clip_enter();
}

static void
user(struct tell *t)
{
    struct win *w;
    int ww = t->a, hh = t->b;

    if (t->what == W_KEYS) {
        keys(t);
        return;
    }
    if (t->what == W_FOCUS) {
        focus(t);
        return;
    }
    if (!(w = find(t->xid)))
        return;
    if (t->what == W_CLOSE) {
        now = t->a;
        if (w->deletes)
            message(w->p.xid, at[a_WM_PROTOCOLS], at[a_WM_DELETE_WINDOW], now);
        else
            xcb_kill_client(c, w->p.xid);
        return;
    }
    /* W_RESIZE */
    if (!w->p.fullscreen) {
        int large = ww >= room_w() && hh >= room_h(w);

        if (large != w->maximized) {
            w->maximized = large;
            say_state(w);
        }
        if (!large)
            hinted(w, &ww, &hh);
    }
    size(w, ww, hh);
}

/* ---- what programs ask of a window manager ---- */

static void
maximize(struct win *w, int on)
{
    if (on == w->maximized || w->p.fullscreen)
        return;
    if (on) {
        xcb_get_geometry_reply_t *g = xcb_get_geometry_reply(c, xcb_get_geometry(c, w->p.xid), NULL);

        if (g) {
            w->old_w = g->width;
            w->old_h = g->height;
        }
        free(g);
        place(w, 1, TOP_BAR + (w->p.bare ? 0 : TITLE_BAR) + 1);
        size(w, room_w(), room_h(w));
    }
    else
        size(w, w->old_w, w->old_h);
    w->maximized = on;
    say_state(w);
}

static void
fullscreen(struct win *w, int on)
{
    if (on == w->p.fullscreen)
        return;
    pthread_mutex_lock(&lock);
    w->p.fullscreen = on;
    pthread_mutex_unlock(&lock);
    if (w->p.id && d_bool(D_FULLSCREEN, w->p.id, on) < 0)
        w->p.fullscreen = !on;          /* (another window has it) */
    say_state(w);
}

static void
client_message(xcb_client_message_event_t *e)
{
    struct win *w = find(e->window);
    uint32_t *d = e->data.data32;

    if (e->format != 32)
        return;
    if (e->type == at[a__NET_REQUEST_FRAME_EXTENTS]) {
        say_extents(e->window, 0);
        return;
    }
    if (!w)
        return;
    if (e->type == at[a__NET_ACTIVE_WINDOW]) {
        if (w->p.id)
            d_bool(D_RAISE, w->p.id, 1);
    }
    else if (e->type == at[a__NET_CLOSE_WINDOW]) {
        struct tell t = { W_CLOSE, w->p.xid, now, 0 };

        user(&t);
    }
    else if (e->type == at[a__NET_WM_STATE]) {
        int i;

        for (i = 1; i <= 2; i++) {      /* (0 off, 1 on, 2 the other) */
            if (d[i] == at[a__NET_WM_STATE_FULLSCREEN])
                fullscreen(w, d[0] == 2 ? !w->p.fullscreen : (int) d[0]);
            else if (d[i] == at[a__NET_WM_STATE_MAXIMIZED_VERT])
                maximize(w, d[0] == 2 ? !w->maximized : (int) d[0]);
        }
    }
    else if (e->type == at[a__NET_WM_MOVERESIZE]) {
        /* (8 a move; 0 to 7 a side or a corner: displayd has one, the
           bottom right one) */
        if (w->p.id && d[2] <= 8)
            d_bool(D_DRAG, w->p.id, d[2] != 8);
    }
}

static void
property(xcb_property_notify_event_t *e)
{
    struct win *w, was;

    if (e->window == me) {
        if (incr_on && e->atom == at[a__XMYNOS_CLIP] && e->state == XCB_PROPERTY_NEW_VALUE)
            clip_piece();
        return;
    }
    if (!(w = find(e->window)))
        return;
    if (e->atom != at[a__NET_WM_NAME] && e->atom != XCB_ATOM_WM_NAME && e->atom != XCB_ATOM_WM_NORMAL_HINTS &&
        e->atom != XCB_ATOM_WM_HINTS && e->atom != at[a_WM_PROTOCOLS] && e->atom != at[a__MOTIF_WM_HINTS] &&
        e->atom != XCB_ATOM_WM_TRANSIENT_FOR)
        return;
    was = *w;
    read_props(w);
    if (was.p.bare != w->p.bare)
        say_extents(w->p.xid, w->p.bare);
    if (!w->p.id)
        return;
    if (strcmp(was.p.title, w->p.title)) {
        wire_writer o;

        d_start(&o, D_SET_TITLE);
        wire_put_int(&o, w->p.id);
        wire_put_cstring(&o, w->p.title);
        d_simple(&o, NULL, 0);
    }
    if (was.p.bare != w->p.bare)
        d_bool(D_FRAME, w->p.id, !w->p.bare);
    if (was.p.min_w != w->p.min_w || was.p.min_h != w->p.min_h) {
        wire_writer o;

        d_start(&o, D_RESIZABLE);
        wire_put_int(&o, w->p.id);
        wire_put_int(&o, w->p.min_w);
        wire_put_int(&o, w->p.min_h);
        d_simple(&o, NULL, 0);
    }
}

/* ---- the thread ---- */

static int
begin(int fd)
{
    static const char name[] = "MyNOS";
    const xcb_query_extension_reply_t *x;
    xcb_screen_t *s;
    uint32_t v[8];
    int i, n = 0;
    uint32_t sup[NATOMS];
    xcb_font_t font;
    xcb_cursor_t arrow;

    c = xcb_connect_to_fd(fd, NULL);
    if (xcb_connection_has_error(c))
        return -1;
    s = xcb_setup_roots_iterator(xcb_get_setup(c)).data;
    root = s->root;
    atoms();
    if (clip_only) {
        /* (a window of its own, never shown, to own CLIPBOARD and be given
           what is pasted; told when an X program copies) */
        me = xcb_generate_id(c);
        v[0] = 1;
        v[1] = XCB_EVENT_MASK_PROPERTY_CHANGE;
        xcb_create_window(c, 0, me, root, -10, -10, 1, 1, 0, XCB_WINDOW_CLASS_INPUT_OUTPUT, s->root_visual,
                          XCB_CW_OVERRIDE_REDIRECT | XCB_CW_EVENT_MASK, v);
        goto fixes;
    }
    /* the pointer where a program says none (its menus): an arrow like
       displayd's, not X's cross */
    font = xcb_generate_id(c);
    arrow = xcb_generate_id(c);
    xcb_open_font(c, font, 6, "cursor");
    xcb_create_glyph_cursor(c, arrow, font, font, 68, 69, 0xFFFF, 0xFFFF, 0xFFFF, 0, 0, 0);
    v[0] = XCB_EVENT_MASK_SUBSTRUCTURE_REDIRECT | XCB_EVENT_MASK_SUBSTRUCTURE_NOTIFY;
    v[1] = arrow;
    xcb_change_window_attributes(c, root, XCB_CW_EVENT_MASK | XCB_CW_CURSOR, v);
    xcb_close_font(c, font);
    me = xcb_generate_id(c);
    v[0] = 1;
    v[1] = XCB_EVENT_MASK_PROPERTY_CHANGE;
    xcb_create_window(c, 0, me, root, -10, -10, 1, 1, 0, XCB_WINDOW_CLASS_INPUT_OUTPUT, s->root_visual,
                      XCB_CW_OVERRIDE_REDIRECT | XCB_CW_EVENT_MASK, v);
    xcb_set_selection_owner(c, me, at[a_WM_S0], XCB_CURRENT_TIME);
    xcb_change_property(c, XCB_PROP_MODE_REPLACE, me, at[a__NET_WM_NAME], at[a_UTF8_STRING], 8, sizeof name - 1, name);
    set32(me, at[a__NET_SUPPORTING_WM_CHECK], XCB_ATOM_WINDOW, 1, &me);
    set32(root, at[a__NET_SUPPORTING_WM_CHECK], XCB_ATOM_WINDOW, 1, &me);
    for (i = a__NET_SUPPORTED; i <= a__NET_WM_STATE_MODAL; i++)
        sup[n++] = at[i];
    set32(root, at[a__NET_SUPPORTED], XCB_ATOM_ATOM, n, sup);
    v[0] = 1;
    set32(root, at[a__NET_NUMBER_OF_DESKTOPS], XCB_ATOM_CARDINAL, 1, v);
    v[0] = 0;
    set32(root, at[a__NET_CURRENT_DESKTOP], XCB_ATOM_CARDINAL, 1, v);
    v[1] = 0;
    set32(root, at[a__NET_DESKTOP_VIEWPORT], XCB_ATOM_CARDINAL, 2, v);
    v[0] = screen_w;
    v[1] = screen_h;
    set32(root, at[a__NET_DESKTOP_GEOMETRY], XCB_ATOM_CARDINAL, 2, v);
    v[0] = 0;
    v[1] = TOP_BAR;
    v[2] = screen_w;
    v[3] = screen_h - TOP_BAR;
    set32(root, at[a__NET_WORKAREA], XCB_ATOM_CARDINAL, 4, v);
    client_list();
fixes:
    x = xcb_get_extension_data(c, &xcb_xfixes_id);
    if (x && x->present) {
        free(xcb_xfixes_query_version_reply(c, xcb_xfixes_query_version(c, 5, 0), NULL));
        xcb_xfixes_select_selection_input(c, me, at[a_CLIPBOARD], XCB_XFIXES_SELECTION_EVENT_MASK_SET_SELECTION_OWNER);
    }
    xcb_flush(c);
    return x && x->present ? x->first_event : 0;
}

static void
event(xcb_generic_event_t *e, int fixes)
{
    int type = e->response_type & 0x7F;

    if (fixes && type == fixes + XCB_XFIXES_SELECTION_NOTIFY) {
        clip_owner((xcb_xfixes_selection_notify_event_t *) e);
        return;
    }
    switch (type) {
    case XCB_MAP_REQUEST:
        map_request(((xcb_map_request_event_t *) e)->window);
        break;
    case XCB_CONFIGURE_REQUEST:
        configure_request((xcb_configure_request_event_t *) e);
        break;
    case XCB_UNMAP_NOTIFY:
        gone(((xcb_unmap_notify_event_t *) e)->window, 0);
        break;
    case XCB_DESTROY_NOTIFY:
        gone(((xcb_destroy_notify_event_t *) e)->window, 1);
        break;
    case XCB_PROPERTY_NOTIFY:
        property((xcb_property_notify_event_t *) e);
        break;
    case XCB_CLIENT_MESSAGE:
        client_message((xcb_client_message_event_t *) e);
        break;
    case XCB_SELECTION_REQUEST:
        clip_request((xcb_selection_request_event_t *) e);
        break;
    case XCB_SELECTION_NOTIFY:
        clip_answer((xcb_selection_notify_event_t *) e);
        break;
    }
}

static void *
run(void *arg)
{
    int fixes = begin((int) (intptr_t) arg);
    struct pollfd p[2];

    if (fixes < 0) {
        fprintf(stderr, "Xmynos: the window manager has no server\n");
        return NULL;
    }
    p[0].fd = xcb_get_file_descriptor(c);
    p[1].fd = told[0];
    p[0].events = p[1].events = POLLIN;
    for (;;) {
        xcb_generic_event_t *e;

        while ((e = xcb_poll_for_event(c))) {
            event(e, fixes);
            free(e);
        }
        if (xcb_connection_has_error(c))
            break;                      /* (the server ends) */
        xcb_flush(c);
        /* (a reply read just now may have brought events with it) */
        if ((e = xcb_poll_for_queued_event(c))) {
            event(e, fixes);
            free(e);
            continue;
        }
        if (poll(p, 2, -1) < 0 && errno != EINTR)
            break;
        if (p[1].revents & POLLIN) {
            struct tell t[16];
            int i, n = read(told[0], t, sizeof t) / (int) sizeof t[0];

            for (i = 0; i < n; i++)
                user(&t[i]);
        }
    }
    return NULL;
}

int
wm_start(int fd, int rooted)
{
    pthread_t t;
    pthread_attr_t a;
    int r;

    clip_only = rooted;
    if (pipe(told) < 0)
        return -1;
    pthread_attr_init(&a);
    pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
    pthread_attr_setstacksize(&a, 262144);
    r = pthread_create(&t, &a, run, (void *) (intptr_t) fd);
    pthread_attr_destroy(&a);
    return r ? -1 : 0;
}
