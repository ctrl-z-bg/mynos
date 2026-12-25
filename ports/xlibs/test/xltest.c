/* xlibs' test (ports/xlibs): a MyNOS program on X's shared libraries, a
   window of Xmynos's drawn with cairo. DISPLAY=:1 xltest: the window for
   30 seconds; what it did on its output. */
#include <stdio.h>
#include <unistd.h>
#include <X11/Xlib.h>
#include <cairo/cairo.h>
#include <cairo/cairo-xlib.h>

int main(void)
{
  Display * d = XOpenDisplay(NULL);
  if (!d) { printf("xltest: no X display (DISPLAY?)\n"); return 1; }
  int s = DefaultScreen(d);
  Window w = XCreateSimpleWindow(d, RootWindow(d, s), 0, 0, 420, 240, 0, 0, WhitePixel(d, s));
  XStoreName(d, w, "xltest: cairo on X's shared libraries");
  XSelectInput(d, w, ExposureMask);
  XMapWindow(d, w);
  cairo_surface_t * sf = cairo_xlib_surface_create(d, w, DefaultVisual(d, s), 420, 240);
  cairo_t * cr = cairo_create(sf);
  printf("xltest: %s, vendor %s, cairo %s\n", DisplayString(d), ServerVendor(d), cairo_version_string());
  fflush(stdout);
  for (int i = 0; i < 300; i++) {
    while (XPending(d)) { XEvent e; XNextEvent(d, &e); }
    cairo_set_source_rgb(cr, 0.12, 0.14, 0.17); cairo_paint(cr);
    cairo_set_source_rgb(cr, 0.91, 0.40, 0.37); cairo_rectangle(cr, 20, 20, 120 + i % 100, 60); cairo_fill(cr);
    cairo_set_source_rgb(cr, 0.85, 0.87, 0.90);
    cairo_select_font_face(cr, "sans", CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_BOLD);
    cairo_set_font_size(cr, 22); cairo_move_to(cr, 20, 130); cairo_show_text(cr, "MyNOS: libX11 + cairo");
    cairo_set_line_width(cr, 3); cairo_move_to(cr, 20, 200);
    cairo_curve_to(cr, 120, 140, 260, 260, 400, 180); cairo_stroke(cr);
    cairo_surface_flush(sf); XFlush(d);
    usleep(100000);
  }
  printf("xltest: done, 300 frames drawn\n");
  cairo_destroy(cr); cairo_surface_destroy(sf); XCloseDisplay(d);
  return 0;
}
