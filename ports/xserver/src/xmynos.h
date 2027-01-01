/*
 * Xmynos's parts (ports/xserver, doc/decisions/xserver.md): mynos.c, the
 * server's screen, keyboard and mouse; windows.c, each X window a window of
 * displayd's; wm.c, the window manager, a client of the server on a thread
 * of its own.
 */
#ifndef XMYNOS_H
#define XMYNOS_H

#include <stddef.h>
#include <stdint.h>
#include <mynos.h>
#include <mynos_wire.h>

/* displayd's bars: windows are placed and sized to be seen whole */
#define TOP_BAR 24
#define TITLE_BAR 22

enum { D_INFO = 0, D_CREATE = 1, D_ATTACH = 2, D_DAMAGE = 3, D_NEXT_EVENT = 4, D_DESTROY = 5,
       D_SET_TITLE = 6, D_MOVE = 10, D_RESIZE = 11, D_RESIZABLE = 12, D_RAW_KEYS = 15,
       D_FULLSCREEN = 23, D_POPUP = 57, D_FRAME = 58, D_PLACE = 59, D_POINTER_IMAGE = 60,
       D_RAISE = 61, D_DRAG = 62, D_HOLD_POINTER = 69 };
enum { E_KEY = 0, E_MOUSE = 1, E_CLOSE = 2, E_TICK = 3, E_FOCUS = 4,
       E_WHEEL = 5, E_KEY_UP = 6, E_RESIZE = 7, E_SCAN = 8, E_MOVED = 10, E_MOTION = 11,
       E_GONE = 100 };                  /* (ours: the window is no more) */

/* an event of a window of displayd's, as its thread passes it on */
struct ev { int id, kind, a, b, c; };

/* ---- mynos.c: displayd's requests, from any thread ---- */
void d_start(wire_writer *w, int kind);
int d_request(wire_writer *w, void *pix, size_t size, wire_reader *r, mynos_msg_t **msg);
int d_simple(wire_writer *w, void *pix, size_t size);
int d_two(int kind, int id, int v);     /* a request of a window and a number */
int d_bool(int kind, int id, int on);   /* or a bool */
int d_watch(int id);                    /* a thread for its events: 0 */
extern int d_port;
extern int screen_w, screen_h;

/* what the threads and windows.c have for the mouse and keyboard */
void in_motion(int x, int y, int dx, int dy);   /* (place, distance) */
void in_buttons(int now);
int in_buttons_now(void);
int in_grabbed(void);                   /* a program holds the pointer */
int in_confined(void);                  /* and keeps it in a window of its own */
void in_wheel(int notches);
void in_key(int scan);
void in_release_all(void);

/* ---- windows.c, in the server's loop ---- */
struct _Screen;
struct _Cursor;
int windows_init(struct _Screen *screen);
void windows_event(const struct ev *e);
void windows_sync(void);
void windows_cursor(struct _Cursor *cursor);
void windows_warp(int x, int y);         /* a program moved the pointer */
void windows_cursor_to(int id, struct _Cursor *cursor);

/* ---- what the window manager knows of a window, and the server needs
   when it is shown (wm.c writes it, under a lock) ---- */
struct props {
    unsigned int xid;
    int id;                             /* displayd's, 0: not shown yet */
    char title[64];
    unsigned int parent;                /* WM_TRANSIENT_FOR */
    int min_w, min_h;                   /* 0: not resizable */
    int bare;                           /* draws its own title */
    int placed;                         /* asks for its place */
    int fullscreen;
};
int props_get(unsigned int xid, struct props *out);
void props_shown(unsigned int xid, int id);

/* wm.c: its thread, on its end of a connection to the server. With
   -rooted (rooted 1) only its clipboard: the windows are X's own window
   manager's, and W_KEYS (b: 1 or 0) says whether X's one window has the
   keys */
int wm_start(int fd, int rooted);
enum { W_FOCUS = 1, W_CLOSE, W_RESIZE, W_KEYS };
void wm_tell(int what, unsigned int xid, int a, int b);

#endif
