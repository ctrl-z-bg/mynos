/*
 * Each X window a window of displayd's (doc/decisions/xserver.md, 2).
 *
 * The root window is not shown. Its children are redirected by Composite:
 * each draws in a pixmap of its own, whose memory (made here: create_pixmap)
 * is the one shared with displayd. Before each wait of the server's loop
 * what displayd knows of every window is made what X has: it is made, moved,
 * given its new pixels, told what changed (windows_sync). So nothing is
 * asked of displayd in the middle of X's work, and ten changes in a request
 * are one.
 *
 * A window that X's window manager does not touch (override-redirect: a
 * menu, a tooltip) is a popup, which displayd keeps above the window it
 * belongs to and never gives the keys to; the others have displayd's frame.
 * X's coordinates are the screen's: displayd says where the user moves each
 * window (place), so that programs open their menus in the right place.
 *
 * Which window the pointer is over is displayd's to say: X's own stacking
 * is asked only while a button is held outside the window it was pressed in
 * (xy_to_window), and a point covered by another program's window is no X
 * window's.
 */
#ifdef HAVE_DIX_CONFIG_H
#include <dix-config.h>
#endif

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/socket.h>

#include <X11/X.h>
#include <X11/Xproto.h>
#include <X11/Xatom.h>
#include "scrnintstr.h"
#include "windowstr.h"
#include "pixmapstr.h"
#include "cursorstr.h"
#include "propertyst.h"
#include "dixstruct.h"
#include "inputstr.h"
#include "mi.h"
#include "damage.h"
#include "compint.h"
#include "servermd.h"
#include "opaque.h"
#include "xmynos.h"

struct xw {
    struct xw *next;
    WindowPtr win;
    DamagePtr damage;
    int id;                             /* displayd's, 0: none yet */
    int popup;
    int failed;                         /* refused: not asked again */
    struct xw *parent;                  /* a popup's */
    int x, y;                           /* where displayd has it (a popup: from its parent) */
    int serial;                         /* the pixels displayd has: their pixmap's */
    int w, h;
    int shape;                          /* its shape changed */
    int cursor;                         /* the pointer's picture it has */
};
static struct xw *all;
static struct xw *over;                 /* the one the pointer is over, displayd says */
static struct xw *warped;               /* its program moved the pointer (windows_warp) */
static struct xw *holder;               /* displayd holds the pointer for it */
static struct xw *focus;                /* the one with the keys */
static int by_stack;                    /* a button held outside: X's stacking */
static ClientPtr wm;                    /* the window manager's client */
static ScreenPtr the_screen;

/* a pixmap whose memory is a window's pixels: whole pages, to be shared */
struct shared { void *mem; size_t size; int serial; };
static DevPrivateKeyRec shared_key;
#define SHARED(p) ((struct shared *) dixLookupPrivate(&(p)->devPrivates, &shared_key))

static CreatePixmapProcPtr create_pixmap_was;
static DestroyPixmapProcPtr destroy_pixmap_was;
static RealizeWindowProcPtr realize_was;
static UnrealizeWindowProcPtr unrealize_was;
static SetShapeProcPtr set_shape_was;
static XYToWindowProcPtr xy_to_window_was;

static PixmapPtr
create_pixmap(ScreenPtr screen, int w, int h, int depth, unsigned hint)
{
    static int serial;
    PixmapPtr p;
    struct shared *s;
    size_t size = ((size_t) w * h * 4 + 4095) & ~(size_t) 4095;
    void *mem;

    if (hint != CREATE_PIXMAP_USAGE_BACKING_PIXMAP || w <= 0 || h <= 0 || depth < 24)
        return create_pixmap_was(screen, w, h, depth, hint);
    if (!(p = create_pixmap_was(screen, 0, 0, depth, hint)))
        return NULL;
    mem = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (mem == MAP_FAILED) {
        destroy_pixmap_was(p);
        return NULL;
    }
    s = SHARED(p);
    s->mem = mem;
    s->size = size;
    s->serial = ++serial;
    screen->ModifyPixmapHeader(p, w, h, depth, 32, w * 4, mem);
    return p;
}

static Bool
destroy_pixmap(PixmapPtr p)
{
    struct shared s = { NULL, 0, 0 };
    Bool r;

    if (p->refcnt == 1)
        s = *SHARED(p);
    r = destroy_pixmap_was(p);
    if (s.mem)
        munmap(s.mem, s.size);          /* (displayd's own mapping stays) */
    return r;
}

static struct xw *
of_id(int id)
{
    struct xw *x;

    for (x = all; x && x->id != id; x = x->next)
        ;
    return x;
}

static struct xw *
of_window(WindowPtr win)
{
    struct xw *x;

    for (x = all; x && x->win != win; x = x->next)
        ;
    return x;
}

/* where its content is on X's screen, its border too (a popup's: the
   window manager takes the others' away) */
static void
corner(struct xw *x, int *ox, int *oy)
{
    *ox = x->win->drawable.x - wBorderWidth(x->win);
    *oy = x->win->drawable.y - wBorderWidth(x->win);
}

/* ---- shown and hidden ---- */

static Bool
realize(WindowPtr win)
{
    ScreenPtr screen = win->drawable.pScreen;
    struct xw *x;
    Bool r;

    screen->RealizeWindow = realize_was;
    r = screen->RealizeWindow(win);
    realize_was = screen->RealizeWindow;
    screen->RealizeWindow = realize;
    if (!r || win->parent != screen->root || win->drawable.class != InputOutput || of_window(win))
        return r;
    if (!(x = calloc(1, sizeof *x)))
        return r;
    x->win = win;
    x->popup = win->overrideRedirect;
    x->shape = 1;
    x->damage = DamageCreate(NULL, NULL, DamageReportNone, TRUE, screen, NULL);
    if (!x->damage) {
        free(x);
        return r;
    }
    DamageRegister(&win->drawable, x->damage);
    x->next = all;
    all = x;
    return r;
}

static Bool
unrealize(WindowPtr win)
{
    ScreenPtr screen = win->drawable.pScreen;
    struct xw *x = win->parent == screen->root ? of_window(win) : NULL, **p, *c;
    Bool r;

    if (x) {
        if (x->id) {
            wire_writer w;

            d_start(&w, D_DESTROY);
            wire_put_int(&w, x->id);
            d_simple(&w, NULL, 0);
            props_shown(win->drawable.id, 0);
        }
        DamageUnregister(x->damage);
        DamageDestroy(x->damage);
        for (p = &all; *p != x; p = &(*p)->next)
            ;
        *p = x->next;
        for (c = all; c; c = c->next)   /* (displayd's went with it: made again) */
            if (c->parent == x) {
                c->parent = NULL;
                c->id = 0;
                c->serial = 0;
                c->cursor = 0;
            }
        if (over == x)
            over = NULL;
        if (warped == x)
            warped = NULL;
        if (holder == x)
            holder = NULL;
        if (focus == x)
            focus = NULL;
        free(x);
    }
    screen->UnrealizeWindow = unrealize_was;
    r = screen->UnrealizeWindow(win);
    unrealize_was = screen->UnrealizeWindow;
    screen->UnrealizeWindow = unrealize;
    return r;
}

static void
set_shape(WindowPtr win, int kind)
{
    ScreenPtr screen = win->drawable.pScreen;
    struct xw *x = of_window(win);

    screen->SetShape = set_shape_was;
    screen->SetShape(win, kind);
    set_shape_was = screen->SetShape;
    screen->SetShape = set_shape;
    if (x)
        x->shape = 1;
}

/* ---- displayd's windows made what X's are ---- */

/* the window a popup belongs to: the one it says (WM_TRANSIENT_FOR), or
   the one with the keys, or the one the pointer is over */
static struct xw *
parent_of(struct xw *x)
{
    PropertyPtr p;
    struct xw *up = NULL;

    if (dixLookupProperty(&p, x->win, XA_WM_TRANSIENT_FOR, serverClient, DixReadAccess) == Success &&
        p->format == 32 && p->size == 1) {
        CARD32 id = *(CARD32 *) p->data;

        for (up = all; up && up->win->drawable.id != id; up = up->next)
            ;
    }
    if (!up || up == x || !up->id)
        up = focus ? focus : over;
    if (up && up->popup)
        up = up->parent;
    return up != x && up && up->id ? up : NULL;
}

static int
create(struct xw *x, struct shared *s, int w, int h)
{
    wire_writer o;
    wire_reader r;
    mynos_msg_t *msg;
    struct props pr;
    int ox, oy, moved = 0;

    corner(x, &ox, &oy);
    memset(&pr, 0, sizeof pr);
    if (x->popup) {
        x->parent = parent_of(x);
        if (x->parent) {
            int px, py;

            corner(x->parent, &px, &py);
            ox -= px;
            oy -= py;
        }
        d_start(&o, D_POPUP);
        wire_put_int(&o, x->parent ? x->parent->id : 0);
        wire_put_int(&o, ox);
        wire_put_int(&o, oy);
    } else {
        if (!props_get(x->win->drawable.id, &pr))
            return 0;                   /* (the window manager is on its way) */
        d_start(&o, D_CREATE);
        wire_put_cstring(&o, pr.title);
    }
    wire_put_int(&o, w);
    wire_put_int(&o, h);
    if (d_request(&o, NULL, 0, &r, &msg) < 0) {
        x->failed = 1;
        return 0;
    }
    x->id = (int) wire_get_int(&r);
    mynos_freeMsg(&msg);
    x->x = ox;
    x->y = oy;
    if (!x->popup) {
        if (pr.bare)
            d_bool(D_FRAME, x->id, 0);
        if (pr.min_w > 0) {
            d_start(&o, D_RESIZABLE);
            wire_put_int(&o, x->id);
            wire_put_int(&o, pr.min_w);
            wire_put_int(&o, pr.min_h);
            d_simple(&o, NULL, 0);
        }
        d_bool(D_RAW_KEYS, x->id, 1);
        if (pr.placed) {
            d_start(&o, D_MOVE);
            wire_put_int(&o, x->id);
            wire_put_int(&o, ox);
            wire_put_int(&o, oy);
            d_simple(&o, NULL, 0);
        }
        d_start(&o, D_PLACE);
        wire_put_int(&o, x->id);
        wire_put_bool(&o, 1);
        if (d_request(&o, NULL, 0, &r, &msg) == 0) {
            x->x = (int) wire_get_int(&r);
            x->y = (int) wire_get_int(&r);
            mynos_freeMsg(&msg);
            moved = x->x != ox || x->y != oy;
        }
    }
    d_start(&o, D_ATTACH);
    wire_put_int(&o, x->id);
    if (d_simple(&o, s->mem, (size_t) w * h * 4) < 0) {
        x->failed = 1;
        return 0;
    }
    if (!x->popup) {
        props_shown(x->win->drawable.id, x->id);
        if (pr.fullscreen)
            d_bool(D_FULLSCREEN, x->id, 1);
    }
    d_watch(x->id);
    x->serial = s->serial;
    x->w = w;
    x->h = h;
    return moved ? 2 : 1;
}

/* X's window where displayd put it, in the window manager's name (another
   client's would be asked of it) */
static void
follow(struct xw *x)
{
    int ox, oy;
    XID v[2];

    corner(x, &ox, &oy);
    if (ox == x->x && oy == x->y)
        return;
    v[0] = x->x;
    v[1] = x->y;
    ConfigureWindow(x->win, CWX | CWY, v, wm ? wm : serverClient);
}

/* outside its shape (X draws nothing there, displayd shows a rectangle):
   white, as a new window of displayd's is */
static void
unshaped(struct xw *x, PixmapPtr p, struct shared *s)
{
    RegionRec out;
    BoxRec box = { 0, 0, 0, 0 };
    BoxPtr b;
    int n, i, j, bw = wBorderWidth(x->win), w = p->drawable.width;

    if (!wBoundingShape(x->win))
        return;
    box.x2 = p->drawable.width;
    box.y2 = p->drawable.height;
    RegionInit(&out, &box, 1);
    RegionTranslate(&out, -bw, -bw);
    RegionSubtract(&out, &out, wBoundingShape(x->win));
    RegionTranslate(&out, bw, bw);
    for (n = RegionNumRects(&out), b = RegionRects(&out); n > 0; n--, b++)
        for (j = b->y1; j < b->y2; j++)
            for (i = b->x1; i < b->x2; i++)
                ((uint32_t *) s->mem)[(size_t) j * w + i] = 0xFFFFFF;
    RegionUninit(&out);
}

static void
damage_rect(struct xw *x, int x1, int y1, int x2, int y2)
{
    wire_writer w;

    if (x1 < 0) x1 = 0;
    if (y1 < 0) y1 = 0;
    if (x2 > x->w) x2 = x->w;
    if (y2 > x->h) y2 = x->h;
    if (x1 >= x2 || y1 >= y2)
        return;
    d_start(&w, D_DAMAGE);
    wire_put_int(&w, x->id);
    wire_put_int(&w, x1);
    wire_put_int(&w, y1);
    wire_put_int(&w, x2 - x1);
    wire_put_int(&w, y2 - y1);
    d_simple(&w, NULL, 0);
}

static void
sync_one(struct xw *x)
{
    PixmapPtr p = the_screen->GetWindowPixmap(x->win);
    struct shared *s = p ? SHARED(p) : NULL;
    RegionPtr region = DamageRegion(x->damage);
    int w, h, ox, oy, bw = wBorderWidth(x->win), n, dirty = RegionNotEmpty(region);
    BoxPtr b;

    if (x->failed || !s || !s->mem)     /* (not redirected: nothing of its own) */
        return;
    w = p->drawable.width;
    h = p->drawable.height;
    if (x->shape) {
        unshaped(x, p, s);
        dirty = dirty || x->id;
    }
    if (!x->id) {
        if (!dirty)                     /* (nothing drawn: not shown yet) */
            return;
        n = create(x, s, w, h);
        if (n) {
            x->shape = 0;
            DamageEmpty(x->damage);
        }
        if (n == 2)
            follow(x);
        return;
    }
    corner(x, &ox, &oy);
    if (x->parent) {
        int px, py;

        corner(x->parent, &px, &py);
        ox -= px;
        oy -= py;
    }
    if (ox != x->x || oy != x->y) {
        wire_writer m;

        x->x = ox;
        x->y = oy;
        d_start(&m, D_MOVE);
        wire_put_int(&m, x->id);
        wire_put_int(&m, ox);
        wire_put_int(&m, oy);
        d_simple(&m, NULL, 0);          /* (elsewhere: a moved event says where) */
    }
    if (s->serial != x->serial) {
        wire_writer m;

        if (!x->shape)
            unshaped(x, p, s);
        x->shape = 0;
        d_start(&m, D_RESIZE);
        wire_put_int(&m, x->id);
        wire_put_int(&m, w);
        wire_put_int(&m, h);
        if (d_simple(&m, s->mem, (size_t) w * h * 4) < 0)
            return;
        x->serial = s->serial;
        x->w = w;
        x->h = h;
        DamageEmpty(x->damage);
        return;
    }
    if (x->shape) {
        x->shape = 0;
        damage_rect(x, 0, 0, w, h);
        DamageEmpty(x->damage);
        return;
    }
    if (!dirty)
        return;
    n = RegionNumRects(region);
    b = RegionRects(region);
    if (n > 16) {
        n = 1;
        b = RegionExtents(region);
    }
    for (; n > 0; n--, b++)
        damage_rect(x, b->x1 + bw, b->y1 + bw, b->x2 + bw, b->y2 + bw);
    DamageEmpty(x->damage);
}

/* the window manager's client, as it comes */
static void
client_came(CallbackListPtr *list, void *closure, void *data)
{
    ClientPtr c = ((NewClientInfoRec *) data)->client;

    if (!wm && c->clientState == ClientStateInitial)
        wm = c;
    else if (c == wm && c->clientState == ClientStateGone)
        wm = NULL;
}

void
windows_sync(void)
{
    static int begun;
    struct xw *x;

    if (!begun) {
        int fd[2];

        begun = 1;
        /* (nothing is drawn in the root window; its children are redirected) */
        SetRootClip(the_screen, ROOT_CLIP_INPUT_ONLY);
        if (compRedirectSubwindows(serverClient, the_screen->root, CompositeRedirectManual) != Success)
            FatalError("Xmynos: the windows are not redirected (the Composite extension?)\n");
        AddCallback(&ClientStateCallback, client_came, NULL);
        if (socketpair(AF_UNIX, SOCK_STREAM, 0, fd) < 0 || !AddClientOnOpenFD(fd[0]) ||
            wm_start(fd[1], 0) < 0)
            FatalError("Xmynos: no window manager\n");
        return;
    }
    for (x = all; x; x = x->next)       /* (windows, then the popups above them) */
        if (!x->popup)
            sync_one(x);
    for (x = all; x; x = x->next)
        if (x->popup)
            sync_one(x);
}

/* ---- the pointer's picture ---- */

static uint32_t picture[64 * 64];
static int pic_w, pic_h, pic_x, pic_y, pic_serial = 1;
static int pic_hidden;                  /* the program shows no pointer */
static int asked;                       /* it was asked, since the keys came */

/* A program that hides the pointer and moves it, or keeps it in its
   window, looks round with the mouse (a game): displayd holds the pointer
   for it, and says how far the mouse goes, past the screen's edge too
   (mynos-ep9e). For the window with the keys; asked once each time they
   come, since an older displayd says no */
static void
hold(struct xw *x)
{
    if (holder || !x || x != focus || !x->id || !pic_hidden || asked)
        return;
    asked = 1;
    if (d_bool(D_HOLD_POINTER, x->id, 1) >= 0)
        holder = x;
}

static void
let_go(void)
{
    asked = 0;
    if (holder && holder->id)
        d_bool(D_HOLD_POINTER, holder->id, 0);
    holder = NULL;
}

static void
give_picture(struct xw *x)
{
    wire_writer w;

    if (!x || !x->id || x->cursor == pic_serial)
        return;
    x->cursor = pic_serial;
    d_start(&w, D_POINTER_IMAGE);
    wire_put_int(&w, x->id);
    wire_put_int(&w, pic_x);
    wire_put_int(&w, pic_y);
    wire_put_int(&w, pic_w);
    wire_put_int(&w, pic_h);
    wire_put_string(&w, picture, (unsigned) pic_w * pic_h * 4);
    d_simple(&w, NULL, 0);
}

/* the cursor's picture, in picture[] */
static void
make_picture(CursorPtr c)
{
    int cw = c ? c->bits->width : 0, ch = c ? c->bits->height : 0, dx = 0, dy = 0, i, j;

    pic_hidden = !c;
    if (!c) {
        /* none: the program hides the pointer with a cursor all transparent
           (SDL's, a game's), which X's pointer code gives as no cursor. One
           clear pixel: with no picture displayd draws its arrow */
        pic_w = pic_h = 1;
        pic_x = pic_y = 0;
        picture[0] = 0;
        pic_serial++;
        return;
    }
    /* (a larger one: the part round where it points) */
    if (cw > 64 && c->bits->xhot > 40) dx = c->bits->xhot - 40 < cw - 64 ? c->bits->xhot - 40 : cw - 64;
    if (ch > 64 && c->bits->yhot > 40) dy = c->bits->yhot - 40 < ch - 64 ? c->bits->yhot - 40 : ch - 64;
    pic_w = cw > 64 ? 64 : cw;
    pic_h = ch > 64 ? 64 : ch;
    pic_x = c->bits->xhot - dx;
    pic_y = c->bits->yhot - dy;
    if (pic_x < 0 || pic_x > 63) pic_x = 0;
    if (pic_y < 0 || pic_y > 63) pic_y = 0;
    for (j = 0; j < pic_h; j++)
        for (i = 0; i < pic_w; i++) {
            uint32_t v = 0;
            int sx = i + dx, sy = j + dy;

            if (c->bits->argb)
                v = c->bits->argb[sy * cw + sx];
            else {
                int at = sy * BitmapBytePad(cw) + sx / 8, bit = 1 << (sx & 7);

                if (c->bits->mask[at] & bit)
                    v = 0xFF000000u | (c->bits->source[at] & bit ?
                                       (uint32_t) (c->foreRed >> 8) << 16 | (uint32_t) (c->foreGreen >> 8) << 8 | c->foreBlue >> 8 :
                                       (uint32_t) (c->backRed >> 8) << 16 | (uint32_t) (c->backGreen >> 8) << 8 | c->backBlue >> 8);
            }
            picture[j * pic_w + i] = v;
        }
    pic_serial++;
}

void
windows_cursor(CursorPtr c)
{
    make_picture(c);
    give_picture(over);
    if (!pic_hidden)
        let_go();
}

/* -rooted -fullscreen: X's cursor as displayd's pointer over its one
   window, which displayd draws no other pointer over (a window with the
   whole screen gives its own, as a game's) */
void
windows_cursor_to(int id, CursorPtr c)
{
    wire_writer w;

    if (id < 0)
        return;
    make_picture(c);
    if (pic_w <= 0 || pic_h <= 0)
        return;
    d_start(&w, D_POINTER_IMAGE);
    wire_put_int(&w, id);
    wire_put_int(&w, pic_x);
    wire_put_int(&w, pic_y);
    wire_put_int(&w, pic_w);
    wire_put_int(&w, pic_h);
    wire_put_string(&w, picture, (unsigned) pic_w * pic_h * 4);
    d_simple(&w, NULL, 0);
}

/* ---- displayd's events ---- */

/* the X window at a point: in the one displayd says the pointer is over,
   or none; a button held outside, by X's stacking */
static WindowPtr
xy_to_window(ScreenPtr screen, SpritePtr sprite, int x, int y)
{
    if (by_stack)
        return xy_to_window_was(screen, sprite, x, y);
    sprite->spriteTraceGood = 1;
    if (!over || !over->win->mapped)
        return sprite->spriteTrace[0];
    sprite->spriteTrace[1] = over->win; /* (room for 32 from the start) */
    sprite->spriteTraceGood = 2;
    return miSpriteTrace(sprite, x, y);
}

/* A program that hides the pointer and moves it (XWarpPointer: a game that
   looks round with the mouse puts it back in the middle at each picture).
   displayd's own cannot be moved: X's is then apart from it, and goes as
   far as it goes, until the pointer is seen again or is over another
   window. A program with the keys may move it into its window before
   displayd has told of a pointer there at all. */
static int at_x, at_y;                  /* X's pointer, when apart */
static int real_x, real_y;              /* displayd's, on X's screen */
static int guessed;                     /* `over' is a warp's word, not displayd's */

void
windows_warp(int x, int y)
{
    int ox, oy;

    if (!over && focus) {
        corner(focus, &ox, &oy);
        if (x < ox || y < oy || x >= ox + focus->w || y >= oy + focus->h)
            return;
        over = focus;
        guessed = 1;
    }
    else if (!over || !pic_hidden)
        return;
    warped = over;
    at_x = x;
    at_y = y;
    hold(over);
}

/* the mouse's way, the pointer held: X's goes as far as the screen does,
   or from where the program puts it */
static void
motion(struct xw *x, int dx, int dy, int now)
{
    if (x != holder)
        return;                         /* (let go meanwhile) */
    if (warped != x) {
        warped = x;
        at_x = real_x;
        at_y = real_y;
    }
    over = x;
    at_x = at_x + dx < 0 ? 0 : at_x + dx >= screen_w ? screen_w - 1 : at_x + dx;
    at_y = at_y + dy < 0 ? 0 : at_y + dy >= screen_h ? screen_h - 1 : at_y + dy;
    in_motion(at_x, at_y, dx, dy);
    in_buttons(now);
    ProcessInputEvents();
}

static void
pointer(struct xw *x, int a, int b, int now)
{
    struct xw *was = over;
    int ox, oy, dx, dy, in = a >= 0 && b >= 0 && a < x->w && b < x->h, held = in_buttons_now();

    if (!in && !held) {
        if (now) {
            /* a press elsewhere, told because a popup is open: only for who
               holds the pointer (its menu closes) */
            if (!in_grabbed())
                return;
        }
        else if (over != x)
            return;                     /* (left after another was entered) */
        over = NULL;
    }
    else if (in) {
        over = x;
        give_picture(x);
    }
    by_stack = !in && held;
    corner(x, &ox, &oy);
    /* (come from elsewhere: where it went meanwhile is not known) */
    dx = was == over && !guessed ? ox + a - real_x : 0;
    dy = was == over && !guessed ? oy + b - real_y : 0;
    guessed = 0;
    real_x = ox + a;
    real_y = oy + b;
    if (warped != over || !pic_hidden)
        warped = NULL;
    if (warped) {
        at_x = at_x + dx < 0 ? 0 : at_x + dx >= screen_w ? screen_w - 1 : at_x + dx;
        at_y = at_y + dy < 0 ? 0 : at_y + dy >= screen_h ? screen_h - 1 : at_y + dy;
        in_motion(at_x, at_y, dx, dy);
    }
    else
        in_motion(real_x, real_y, dx, dy);
    in_buttons(now);
    /* (now: what is over is as the event says) */
    ProcessInputEvents();
    by_stack = 0;
    if (!in && !now && over == x)       /* (let go outside: over nothing, till told) */
        over = NULL;
    if (pic_hidden && over && in_confined())
        hold(over);
}

void
windows_event(const struct ev *e)
{
    struct xw *x = of_id(e->id);

    if (!x)
        return;                         /* (one that X has closed already) */
    switch (e->kind) {
    case E_MOUSE:
        pointer(x, e->a, e->b, e->c);
        break;
    case E_MOTION:
        motion(x, e->a, e->b, e->c);
        break;
    case E_WHEEL:
        in_wheel(e->a);
        break;
    case E_SCAN:
        in_key(e->a);
        break;
    case E_FOCUS:
        if (e->a || focus == x) {       /* (displayd has let the pointer go) */
            holder = NULL;
            asked = 0;
        }
        if (e->a) {
            focus = x;
            wm_tell(W_FOCUS, x->win->drawable.id, (int) currentTime.milliseconds, 0);
        }
        else if (focus == x) {
            focus = NULL;
            in_release_all();
            wm_tell(W_FOCUS, 0, (int) currentTime.milliseconds, 0);
        }
        break;
    case E_MOVED:
        x->x = e->a;
        x->y = e->b;
        follow(x);
        break;
    case E_RESIZE:
        wm_tell(W_RESIZE, x->win->drawable.id, e->a, e->b);
        break;
    case E_CLOSE:
        if (!x->popup)
            wm_tell(W_CLOSE, x->win->drawable.id, (int) currentTime.milliseconds, 0);
        break;
    case E_GONE:                        /* not closed by us: the session ended */
        GiveUp(0);
        break;
    }
}

int
windows_init(ScreenPtr screen)
{
    the_screen = screen;
    if (!dixRegisterPrivateKey(&shared_key, PRIVATE_PIXMAP, sizeof(struct shared)))
        return FALSE;
#define WRAP(field, was, now) was = screen->field, screen->field = now
    WRAP(CreatePixmap, create_pixmap_was, create_pixmap);
    WRAP(DestroyPixmap, destroy_pixmap_was, destroy_pixmap);
    WRAP(RealizeWindow, realize_was, realize);
    WRAP(UnrealizeWindow, unrealize_was, unrealize);
    WRAP(SetShape, set_shape_was, set_shape);
    WRAP(XYToWindow, xy_to_window_was, xy_to_window);
    return TRUE;
}
