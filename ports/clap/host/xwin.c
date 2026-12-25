/* A plugin's window for claphost and lv2host (doc/decisions/daw.md,
   Plugins; mynos-coe7): a top-level X window, a MyNOS window through
   Xmynos, that the plugin's own UI is put in (CLAP's set_parent, LV2's
   ui:parent). libxcb is loaded only when a window is asked for (dlopen,
   from the xlibs package's folder: MyNOS's loader takes no
   LD_LIBRARY_PATH), so the hosts run without X's libraries too. */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <dlfcn.h>
#include "xwin.h"

typedef struct xcb_connection_t xcb_connection_t;
typedef struct { uint32_t sequence; } xcb_void_cookie_t;
typedef struct { uint32_t sequence; } xcb_intern_atom_cookie_t;
typedef struct { uint8_t response_type, pad0; uint16_t sequence; uint32_t length; uint32_t atom; } xcb_intern_atom_reply_t;
typedef struct { uint8_t response_type, pad0; uint16_t sequence; uint32_t pad[7]; uint32_t full_sequence; } xcb_generic_event_t;
typedef struct {
  uint32_t root, default_colormap, white_pixel, black_pixel, current_input_masks;
  uint16_t width_in_pixels, height_in_pixels, width_in_millimeters, height_in_millimeters, min_installed_maps, max_installed_maps;
  uint32_t root_visual;
  uint8_t backing_stores, save_unders, root_depth, allowed_depths_len;
} xcb_screen_t;
typedef struct { xcb_screen_t * data; int rem; int index; } xcb_screen_iterator_t;
typedef struct xcb_setup_t xcb_setup_t;
/* a ClientMessage (33) and a ConfigureNotify (22), as the protocol lays them out */
typedef struct { uint8_t response_type, format; uint16_t sequence; uint32_t window, type; uint32_t data32[5]; } xcb_client_message_event_t;
typedef struct { uint8_t response_type, pad0; uint16_t sequence; uint32_t event, window, above_sibling;
                 int16_t x, y; uint16_t width, height, border_width; uint8_t override_redirect, pad1; } xcb_configure_notify_event_t;

static struct {
  xcb_connection_t * (*connect)(const char *, int *);
  int (*has_error)(xcb_connection_t *);
  const xcb_setup_t * (*get_setup)(xcb_connection_t *);
  xcb_screen_iterator_t (*roots)(const xcb_setup_t *);
  uint32_t (*generate_id)(xcb_connection_t *);
  xcb_void_cookie_t (*create_window)(xcb_connection_t *, uint8_t, uint32_t, uint32_t, int16_t, int16_t, uint16_t, uint16_t,
                                     uint16_t, uint16_t, uint32_t, uint32_t, const void *);
  xcb_void_cookie_t (*map_window)(xcb_connection_t *, uint32_t);
  xcb_void_cookie_t (*destroy_window)(xcb_connection_t *, uint32_t);
  xcb_void_cookie_t (*configure_window)(xcb_connection_t *, uint32_t, uint16_t, const void *);
  xcb_void_cookie_t (*change_property)(xcb_connection_t *, uint8_t, uint32_t, uint32_t, uint32_t, uint8_t, uint32_t, const void *);
  xcb_intern_atom_cookie_t (*intern_atom)(xcb_connection_t *, uint8_t, uint16_t, const char *);
  xcb_intern_atom_reply_t * (*intern_atom_reply)(xcb_connection_t *, xcb_intern_atom_cookie_t, void **);
  xcb_generic_event_t * (*poll_for_event)(xcb_connection_t *);
  int (*flush)(xcb_connection_t *);
  void (*disconnect)(xcb_connection_t *);
} x;
static void * lib;
static xcb_connection_t * conn;
static uint32_t win, wm_delete, wm_protocols;

#define XLIBS "/usr/local/pkg/xlibs/lib/libxcb.so.1"

static int load(char * why, size_t size)
{
  if (lib) return 1;
  lib = dlopen(XLIBS, RTLD_NOW | RTLD_LOCAL);
  if (!lib) lib = dlopen("libxcb.so.1", RTLD_NOW | RTLD_LOCAL);
  if (!lib) { snprintf(why, size, "no X libraries: pkg install xlibs"); return 0; }
#define F(n, s) if (!(*(void **)&x.n = dlsym(lib, s))) { snprintf(why, size, "libxcb without %s", s); return 0; }
  F(connect, "xcb_connect") F(has_error, "xcb_connection_has_error") F(get_setup, "xcb_get_setup")
  F(roots, "xcb_setup_roots_iterator") F(generate_id, "xcb_generate_id") F(create_window, "xcb_create_window")
  F(map_window, "xcb_map_window") F(destroy_window, "xcb_destroy_window") F(configure_window, "xcb_configure_window")
  F(change_property, "xcb_change_property") F(intern_atom, "xcb_intern_atom") F(intern_atom_reply, "xcb_intern_atom_reply")
  F(poll_for_event, "xcb_poll_for_event") F(flush, "xcb_flush") F(disconnect, "xcb_disconnect")
#undef F
  return 1;
}

static uint32_t atom(const char * name)
{
  xcb_intern_atom_reply_t * r = x.intern_atom_reply(conn, x.intern_atom(conn, 0, strlen(name), name), NULL);
  uint32_t a = r ? r->atom : 0;
  free(r);
  return a;
}

int xwin_open(const char * title, int w, int h, char * why, size_t size)
{
  if (win) return 1;
  if (!load(why, size)) return 0;
  if (!getenv("DISPLAY")) { snprintf(why, size, "no X server (DISPLAY not set: pkg install xserver)"); return 0; }
  int scr = 0;
  conn = x.connect(NULL, &scr);
  if (!conn || x.has_error(conn)) { snprintf(why, size, "no X server at %s", getenv("DISPLAY")); conn = NULL; return 0; }
  xcb_screen_iterator_t it = x.roots(x.get_setup(conn));
  xcb_screen_t * s = it.data;
  win = x.generate_id(conn);
  /* back pixel, events: structure (ConfigureNotify) */
  uint32_t values[2] = { s->black_pixel, 1u << 17 };
  x.create_window(conn, 0 /* (the parent's depth) */, win, s->root, 0, 0, w > 0 ? w : 400, h > 0 ? h : 300, 0,
                  1 /* InputOutput */, s->root_visual, 0x2 | 0x800 /* CWBackPixel, CWEventMask */, values);
  x.change_property(conn, 0, win, 39 /* WM_NAME */, 31 /* STRING */, 8, strlen(title), title);
  wm_protocols = atom("WM_PROTOCOLS");
  wm_delete = atom("WM_DELETE_WINDOW");
  x.change_property(conn, 0, win, wm_protocols, 4 /* ATOM */, 32, 1, &wm_delete);
  x.map_window(conn, win);
  x.flush(conn);
  return 1;
}

unsigned long xwin_id(void) { return win; }

void xwin_resize(int w, int h)
{
  if (!win) return;
  uint32_t v[2] = { (uint32_t)w, (uint32_t)h };
  x.configure_window(conn, win, 0x4 | 0x8 /* width, height */, v);
  x.flush(conn);
}

/* its events since the last call: 1 if it was closed (its close button) */
int xwin_poll(void)
{
  int closed = 0;
  if (!conn) return 0;
  xcb_generic_event_t * e;
  while ((e = x.poll_for_event(conn))) {
    if ((e->response_type & 0x7f) == 33) {
      xcb_client_message_event_t * m = (xcb_client_message_event_t *)e;
      if (m->type == wm_protocols && m->data32[0] == wm_delete) closed = 1;
    }
    free(e);
  }
  if (x.has_error(conn)) closed = 1;
  return closed;
}

void xwin_close(void)
{
  if (!conn) return;
  if (win) x.destroy_window(conn, win);
  x.flush(conn);
  x.disconnect(conn);
  conn = NULL; win = 0;
}
