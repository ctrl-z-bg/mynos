/* vlayer: a video layer's whole path, as a player and mediad would take it
   (mynos-lm9z.11): a window; a video layer over a rectangle of it
   (display/1's video_layer); the pictures' memory (video_frames, shared);
   pictures written there, YUV 4:2:0 (bars that move over a
   checkerboard), the caches cleaned, each shown (video_show) at 30 a
   second. Prints "vlayer: N pictures shown" at the end; where there is no
   display controller for layers, "vlayer: no layer: ..." (the window draws
   its video itself there), and ends with 0 either way. A failure: 1.

     vlayer hold SECONDS   the window and its layer only: "vlayer: token N"
     vlayer feed N SECONDS the pictures only, of that layer: as mediad, which is
                           not the window's program (mynos-t6ra.9: the window is
                           another user's desktop's, the pictures the main
                           displayd's)
     vlayer [SECONDS [WIDTH HEIGHT]]    (5; the layer 720 x 405: the pictures,
                                        640 x 360, scaled to it; smaller than
                                        2/3 of them, the HVS's other scaler) */

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <mynos.h>
#include <mynos_wire.h>

#define PROTOCOL "display/1"
static int port;
static char last_error[128];           /* the last refusal's text */

/* said on its output and in the system's log (a test reads it there) */
static void say(const char * fmt, ...) __attribute__((format(printf, 1, 2)));
static void say(const char * fmt, ...)
{
  char line[256];
  va_list a;
  va_start(a, fmt);
  vsnprintf(line, sizeof line, fmt, a);
  va_end(a);
  fputs(line, stdout);
  mynos_log("%s", line);
}

static void start(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, PROTOCOL);
  wire_put_int(w, kind);
}

/* a request, its reply in *m (freed by the caller); a message following
   the request (shared pixels), and one following the reply (*then) */
static int call(wire_writer * w, void * shared, unsigned int size, wire_reader * r,
                mynos_msg_t ** m, mynos_msg_t ** then)
{
  int ch = mynos_connectToPort(port), ok = -1;
  if (ch < 0) { wire_writer_free(w); return -1; }
  if (mynos_send(ch, w->buf, w->len, 0) >= 0 &&
      (!shared || mynos_send(ch, shared, size, MYNOS_IPC_SHARED) >= 0) &&
      mynos_recv(ch, m, 0, 0) >= 0) {
    wire_reader_init(r, (*m)->start, (*m)->size);
    if (wire_get_int(r) == 0) {
      ok = 0;
      if (then && mynos_recv(ch, then, 0, 5000) < 0) ok = -1;
    } else {
      unsigned int n;
      const char * e = wire_get_string(r, &n);
      snprintf(last_error, sizeof last_error, "%.*s", e ? (int)n : 0, e ? e : "");
      mynos_freeMsg(m);
      ok = -2;
    }
  }
  mynos_freeChannel(ch);
  wire_writer_free(w);
  return ok;
}

static void clean(const void * p, unsigned long len)
{
#ifdef __aarch64__
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + len;
  for (; a < end; a += 64) __asm__ volatile ("dc cvac, %0" : : "r"(a) : "memory");
  __asm__ volatile ("dsb sy" : : : "memory");
#else
  (void)p; (void)len;
#endif
}

int main(int argc, char ** argv)
{
  int hold = argc > 2 && !strcmp(argv[1], "hold"), feed = argc > 3 && !strcmp(argv[1], "feed");
  int seconds = feed ? atoi(argv[3]) : hold ? atoi(argv[2]) : argc > 1 ? atoi(argv[1]) : 5, wid, token, pitch, i, n = 0, r;
  int LW = argc > 3 && !feed ? atoi(argv[2]) : 720, LH = argc > 3 && !feed ? atoi(argv[3]) : 405;
  const int WW = 760, WH = 460, PW = 640, PH = 360, SLOTS = 3;
  long long frame;
  unsigned int * pixels;
  unsigned char * pics;
  wire_writer w;
  wire_reader rd;
  mynos_msg_t * m, * shared;
  if ((port = mynos_registryLookUp("display")) < 0) { say("vlayer: no display\n"); return 1; }
  if (feed) { token = atoi(argv[2]); goto pictures; }
  /* layers at all? asked first, with no window (none opened where there
     are none: the next windows' places stay as they were) */
  start(&w, 31);
  wire_put_int(&w, -1);
  wire_put_int(&w, 0); wire_put_int(&w, 0);
  wire_put_int(&w, 16); wire_put_int(&w, 16);
  if (call(&w, NULL, 0, &rd, &m, NULL) == -2 && strncmp(last_error, "no such window", 14)) {
    say("vlayer: no layer: %s\n", last_error);
    return 0;
  }
  start(&w, 1);                                    /* create */
  wire_put_cstring(&w, "video layer");
  wire_put_int(&w, WW);
  wire_put_int(&w, WH);
  if (call(&w, NULL, 0, &rd, &m, NULL) < 0) { say("vlayer: no window (a graphical session?)\n"); return 1; }
  wid = (int)wire_get_int(&rd);
  mynos_freeMsg(&m);
  pixels = malloc((size_t)WW * WH * 4);
  for (i = 0; i < WW * WH; i++) pixels[i] = 0x30404C;
  start(&w, 2);                                    /* attach */
  wire_put_int(&w, wid);
  if (call(&w, pixels, (unsigned)WW * WH * 4, &rd, &m, NULL) < 0) { say("vlayer: no pixels\n"); return 1; }
  mynos_freeMsg(&m);
  start(&w, 31);                                   /* video_layer */
  wire_put_int(&w, wid);
  wire_put_int(&w, 20); wire_put_int(&w, 20);
  wire_put_int(&w, LW); wire_put_int(&w, LH);
  if ((r = call(&w, NULL, 0, &rd, &m, NULL)) == -2) { say("vlayer: no layer: %s\n", last_error); return 0; }
  if (r < 0) { say("vlayer: video_layer failed\n"); return 1; }
  token = (int)wire_get_int(&rd);
  mynos_freeMsg(&m);
  if (hold) { say("vlayer: token %d\n", token); fflush(stdout); mynos_sleep(seconds * 1000000); return 0; }
pictures:
  start(&w, 32);                                   /* video_frames */
  wire_put_int(&w, token); wire_put_int(&w, PW);
  wire_put_int(&w, PH); wire_put_int(&w, SLOTS);
  if ((r = call(&w, NULL, 0, &rd, &m, &shared)) == -2) { say("vlayer: no layer: %s\n", last_error); return 0; }
  if (r < 0) { say("vlayer: video_frames failed\n"); return 1; }
  pitch = (int)wire_get_int(&rd);
  frame = wire_get_int(&rd);
  mynos_freeMsg(&m);
  if (shared->size < (unsigned)(frame * SLOTS)) { say("vlayer: %u bytes, not %lld\n", shared->size, frame * SLOTS); return 1; }
  pics = shared->start;
  say("vlayer: layer %x, pictures %dx%d, pitch %d, %lld bytes each\n", token, PW, PH, pitch, frame);
  for (n = 0; n < seconds * 30; n++) {
    int slot = n % SLOTS, x, y;
    unsigned char * Y = pics + (size_t)slot * frame, * U = Y + (size_t)pitch * PH, * V = U + (size_t)(pitch / 2) * (PH / 2);
    for (y = 0; y < PH; y++)
      for (x = 0; x < PW; x++)
        Y[y * pitch + x] = ((x + n * 4) / 40) % 2 ? 235 : (((x / 32) + (y / 32)) & 1 ? 180 : 40);
    for (y = 0; y < PH / 2; y++)
      for (x = 0; x < PW / 2; x++) {
        U[y * (pitch / 2) + x] = (unsigned char)(x * 255 / (PW / 2));
        V[y * (pitch / 2) + x] = (unsigned char)(y * 255 / (PH / 2));
      }
    clean(Y, (size_t)frame);
    start(&w, 33);                                 /* video_show */
    wire_put_int(&w, token); wire_put_int(&w, slot); wire_put_int(&w, 0);
    if (call(&w, NULL, 0, &rd, &m, NULL) < 0) { say("vlayer: video_show failed at %d\n", n); return 1; }
    mynos_freeMsg(&m);
    mynos_sleep(33000);
  }
  say("vlayer: %d pictures shown\n", n);
  return 0;
}
