/* claphost: one CLAP plugin for Euterpe, in a process of its own
   (doc/decisions/daw.md, Plugins). A plugin that crashes takes this
   process down, not the mix.

     claphost FILE NAME

   loads FILE (a .clap: a shared library with clap_entry), registers NAME
   and serves one client on one channel, kept open: a request, a reply,
   until the client says Q or goes (the channel breaks).

   Messages (little-endian; a string: its length in 2 bytes, its bytes):
     D                      the plugins in the file: count u32, each: id,
                            name, vendor, version, description, features
                            (comma-separated)
     C id                   that one created and initialized
     I                      its parameters: count u32, each: id u32, flags
                            u32, min f64, max f64, default f64, value f64,
                            name, module; then its channels in u32, out
                            u32, its latency u32
     A rate u32 max u32     activated (processing started)
     P n u32 k u32          n frames, k parameter changes (index u32,
       changes, input       offset u32, value f64), the input: 2n f32 (L R)
                            -> the output: 2n f32, then its own changes:
                            count u32, each index u32, value f64
     S                      its state saved: the bytes
     L bytes                its state loaded
     G                      its window opened (embedded in a top-level X
                            window, a MyNOS window through Xmynos: xwin.c)
     E k u32 changes        Euterpe's values to its window (index u32, value
                            f64) -> closed u8 (its window closed by the
                            user), count u32, the window's own changes
                            (index u32, value f64)
     H                      its window closed
     Q                      the end
   Each reply begins with a byte: 0 done (what follows), 1 not (a string:
   why). One thread: the plugin's main thread and its audio thread are
   the same (thread-check says both). */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <dlfcn.h>
#include <mynos.h>
#include <mynos_registry.h>
#include <time.h>
#include <clap/clap.h>
#include "xwin.h"

#define MAX_FRAMES 4096
#define MAX_EVENTS 512

static const clap_plugin_entry_t * entry;
static const clap_plugin_factory_t * factory;
static const clap_plugin_t * plugin;
static const clap_plugin_params_t * params;
static const clap_plugin_audio_ports_t * aports;
static const clap_plugin_state_t * state;
static const clap_plugin_latency_t * latency;
static const clap_plugin_gui_t * gui;
static const clap_plugin_timer_support_t * ptimer;
static const clap_plugin_posix_fd_support_t * pfd;
static int gui_open, gui_closed, want_flush;
static uint32_t nparams;
static clap_id * param_ids;
static uint32_t in_ch = 2, out_ch = 2;
static int active, processing, want_callback, want_restart;
static uint32_t rate = 48000, max_frames = MAX_FRAMES;
static int64_t steady;

/* ---- messages ---- */
typedef struct { unsigned char * b; uint32_t n, cap; } out_t;

static void put(out_t * w, const void * p, uint32_t n)
{
  if (w->n + n > w->cap) {
    uint32_t cap = w->cap ? w->cap : 4096;
    while (cap < w->n + n) cap *= 2;
    unsigned char * b = realloc(w->b, cap);
    if (!b) { fprintf(stderr, "claphost: out of memory\n"); exit(1); }
    w->b = b; w->cap = cap;
  }
  memcpy(w->b + w->n, p, n);
  w->n += n;
}
static void put8(out_t * w, uint8_t v) { put(w, &v, 1); }
static void put32(out_t * w, uint32_t v) { unsigned char b[4] = { v, v >> 8, v >> 16, v >> 24 }; put(w, b, 4); }
static void putf64(out_t * w, double d) { uint64_t v; memcpy(&v, &d, 8); put32(w, (uint32_t)v); put32(w, (uint32_t)(v >> 32)); }
static void putstr(out_t * w, const char * s)
{
  uint32_t n = s ? strlen(s) : 0;
  if (n > 65535) n = 65535;
  unsigned char b[2] = { n, n >> 8 };
  put(w, b, 2);
  put(w, s ? s : "", n);
}

typedef struct { const unsigned char * p; uint32_t n, at; int err; } in_t;

static int need(in_t * r, uint32_t k) { if (r->at + k > r->n) { r->err = 1; return 0; } return 1; }
static uint32_t get32(in_t * r)
{
  if (!need(r, 4)) return 0;
  const unsigned char * b = r->p + r->at;
  r->at += 4;
  return b[0] | b[1] << 8 | b[2] << 16 | (uint32_t)b[3] << 24;
}
static double getf64(in_t * r) { uint64_t lo = get32(r), hi = get32(r); uint64_t v = lo | hi << 32; double d; memcpy(&d, &v, 8); return d; }
static float getf32(in_t * r) { uint32_t v = get32(r); float f; memcpy(&f, &v, 4); return f; }
static void getstr(in_t * r, char * buf, uint32_t size)
{
  uint32_t n = 0;
  if (need(r, 2)) { n = r->p[r->at] | r->p[r->at + 1] << 8; r->at += 2; }
  if (!need(r, n)) n = 0;
  uint32_t k = n < size - 1 ? n : size - 1;
  memcpy(buf, r->p + r->at, k);
  buf[k] = 0;
  r->at += n;
}

static void fail(out_t * w, const char * why) { w->n = 0; put8(w, 1); putstr(w, why); }

/* ---- the host, as the plugin sees it ---- */
static void log_log(const clap_host_t * h, clap_log_severity s, const char * msg)
{
  (void)h;
  if (s >= CLAP_LOG_WARNING) fprintf(stderr, "claphost: %s\n", msg);
}
static const clap_host_log_t host_log = { log_log };
static bool yes(const clap_host_t * h) { (void)h; return true; }
static const clap_host_thread_check_t host_thread_check = { yes, yes };
static void params_rescan(const clap_host_t * h, clap_param_rescan_flags f) { (void)h; (void)f; }
static void params_clear(const clap_host_t * h, clap_id id, clap_param_clear_flags f) { (void)h; (void)id; (void)f; }
static void params_flush(const clap_host_t * h) { (void)h; want_flush = 1; }
static const clap_host_params_t host_params = { params_rescan, params_clear, params_flush };
static void state_dirty(const clap_host_t * h) { (void)h; }
static const clap_host_state_t host_state = { state_dirty };
static void latency_changed(const clap_host_t * h) { (void)h; }
static const clap_host_latency_t host_latency = { latency_changed };
static bool ports_supported(const clap_host_t * h, uint32_t f) { (void)h; (void)f; return false; }
static void ports_rescan(const clap_host_t * h, uint32_t f) { (void)h; (void)f; }
static const clap_host_audio_ports_t host_audio_ports = { ports_supported, ports_rescan };

/* ---- the window's needs: its size asked, timers, its X connection's fd ---- */
static void gui_hints(const clap_host_t * h) { (void)h; }
static bool gui_request_resize(const clap_host_t * h, uint32_t w, uint32_t hh) { (void)h; xwin_resize(w, hh); return true; }
static bool gui_request_show(const clap_host_t * h) { (void)h; return true; }
static bool gui_request_hide(const clap_host_t * h) { (void)h; return true; }
static void gui_closed_cb(const clap_host_t * h, bool destroyed) { (void)h; (void)destroyed; gui_closed = 1; }
static const clap_host_gui_t host_gui = { gui_hints, gui_request_resize, gui_request_show, gui_request_hide, gui_closed_cb };

#define TIMERS 16
static struct { clap_id id; uint32_t period; double due; int on; } timers[TIMERS];
static double now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
static bool timer_register(const clap_host_t * h, uint32_t period, clap_id * id)
{
  (void)h;
  for (int i = 0; i < TIMERS; i++)
    if (!timers[i].on) { timers[i].on = 1; timers[i].id = i; timers[i].period = period ? period : 30; timers[i].due = now_ms() + timers[i].period; *id = i; return true; }
  return false;
}
static bool timer_unregister(const clap_host_t * h, clap_id id) { (void)h; if (id < TIMERS) timers[id].on = 0; return true; }
static const clap_host_timer_support_t host_timer = { timer_register, timer_unregister };

/* (its fds: offered to it as ready at each tick, as a poll would; it reads them
   without waiting, as X programs do) */
#define FDS 8
static struct { int fd; clap_posix_fd_flags_t flags; int on; } fds[FDS];
static bool fd_register(const clap_host_t * h, int fd, clap_posix_fd_flags_t f)
{
  (void)h;
  for (int i = 0; i < FDS; i++) if (!fds[i].on) { fds[i].on = 1; fds[i].fd = fd; fds[i].flags = f; return true; }
  return false;
}
static bool fd_modify(const clap_host_t * h, int fd, clap_posix_fd_flags_t f)
{ (void)h; for (int i = 0; i < FDS; i++) if (fds[i].on && fds[i].fd == fd) { fds[i].flags = f; return true; } return false; }
static bool fd_unregister(const clap_host_t * h, int fd)
{ (void)h; for (int i = 0; i < FDS; i++) if (fds[i].on && fds[i].fd == fd) fds[i].on = 0; return true; }
static const clap_host_posix_fd_support_t host_fd = { fd_register, fd_modify, fd_unregister };

static const void * host_get_extension(const clap_host_t * h, const char * id)
{
  (void)h;
  if (!strcmp(id, CLAP_EXT_GUI)) return &host_gui;
  if (!strcmp(id, CLAP_EXT_TIMER_SUPPORT)) return &host_timer;
  if (!strcmp(id, CLAP_EXT_POSIX_FD_SUPPORT)) return &host_fd;
  if (!strcmp(id, CLAP_EXT_LOG)) return &host_log;
  if (!strcmp(id, CLAP_EXT_THREAD_CHECK)) return &host_thread_check;
  if (!strcmp(id, CLAP_EXT_PARAMS)) return &host_params;
  if (!strcmp(id, CLAP_EXT_STATE)) return &host_state;
  if (!strcmp(id, CLAP_EXT_LATENCY)) return &host_latency;
  if (!strcmp(id, CLAP_EXT_AUDIO_PORTS)) return &host_audio_ports;
  return NULL;
}
static void host_request_restart(const clap_host_t * h) { (void)h; want_restart = 1; }
static void host_request_process(const clap_host_t * h) { (void)h; }
static void host_request_callback(const clap_host_t * h) { (void)h; want_callback = 1; }

static const clap_host_t host = {
  CLAP_VERSION_INIT, NULL, "Euterpe", "MyNOS", "https://github.com/ctrl-z-bg/mynos", "0.1",
  host_get_extension, host_request_restart, host_request_process, host_request_callback
};

static void callbacks(void)
{
  if (want_callback && plugin) { want_callback = 0; plugin->on_main_thread(plugin); }
}

/* ---- events ---- */
static clap_event_param_value_t evs[MAX_EVENTS];
static uint32_t nevs;
static uint32_t in_size(const clap_input_events_t * l) { (void)l; return nevs; }
static const clap_event_header_t * in_get(const clap_input_events_t * l, uint32_t i) { (void)l; return i < nevs ? &evs[i].header : NULL; }
static const clap_input_events_t in_events = { NULL, in_size, in_get };

static uint32_t outn;
static uint32_t out_index[MAX_EVENTS];
static double out_value[MAX_EVENTS];
static uint32_t index_of(clap_id id)
{
  for (uint32_t i = 0; i < nparams; i++) if (param_ids[i] == id) return i;
  return UINT32_MAX;
}
static bool out_push(const clap_output_events_t * l, const clap_event_header_t * e)
{
  (void)l;
  if (e->space_id == CLAP_CORE_EVENT_SPACE_ID && e->type == CLAP_EVENT_PARAM_VALUE && outn < MAX_EVENTS) {
    const clap_event_param_value_t * pv = (const clap_event_param_value_t *)e;
    uint32_t i = index_of(pv->param_id);
    if (i != UINT32_MAX) { out_index[outn] = i; out_value[outn] = pv->value; outn++; }
  }
  return true;
}
static const clap_output_events_t out_events = { NULL, out_push };

/* ---- state, through memory ---- */
static out_t state_out;
static in_t state_in;
static int64_t ostream_write(const clap_ostream_t * s, const void * b, uint64_t n) { (void)s; put(&state_out, b, (uint32_t)n); return (int64_t)n; }
static int64_t istream_read(const clap_istream_t * s, void * b, uint64_t n)
{
  (void)s;
  uint64_t left = state_in.n - state_in.at;
  if (n > left) n = left;
  memcpy(b, state_in.p + state_in.at, n);
  state_in.at += (uint32_t)n;
  return (int64_t)n;
}

/* ---- the requests ---- */
static void list(out_t * w)
{
  uint32_t n = factory ? factory->get_plugin_count(factory) : 0;
  put8(w, 0);
  put32(w, n);
  for (uint32_t i = 0; i < n; i++) {
    const clap_plugin_descriptor_t * d = factory->get_plugin_descriptor(factory, i);
    char feats[512] = "";
    if (d && d->features)
      for (const char * const * f = d->features; *f; f++) {
        if (feats[0]) strncat(feats, ",", sizeof feats - strlen(feats) - 1);
        strncat(feats, *f, sizeof feats - strlen(feats) - 1);
      }
    putstr(w, d ? d->id : ""); putstr(w, d ? d->name : ""); putstr(w, d ? d->vendor : "");
    putstr(w, d ? d->version : ""); putstr(w, d ? d->description : ""); putstr(w, feats);
  }
}

static uint32_t main_channels(bool is_input)
{
  clap_audio_port_info_t info;
  if (!aports || aports->count(plugin, is_input) == 0) return is_input && aports ? 0 : 2;
  if (!aports->get(plugin, 0, is_input, &info)) return 2;
  return info.channel_count;
}

static void create(in_t * r, out_t * w)
{
  char id[256];
  getstr(r, id, sizeof id);
  if (plugin) { fail(w, "a plugin already"); return; }
  if (!factory) { fail(w, "no plugin factory in the file"); return; }
  plugin = factory->create_plugin(factory, &host, id);
  if (!plugin) { fail(w, "the plugin could not be created"); return; }
  if (!plugin->init(plugin)) { plugin = NULL; fail(w, "the plugin did not initialize"); return; }
  params = plugin->get_extension(plugin, CLAP_EXT_PARAMS);
  aports = plugin->get_extension(plugin, CLAP_EXT_AUDIO_PORTS);
  state = plugin->get_extension(plugin, CLAP_EXT_STATE);
  latency = plugin->get_extension(plugin, CLAP_EXT_LATENCY);
  nparams = params ? params->count(plugin) : 0;
  param_ids = calloc(nparams ? nparams : 1, sizeof *param_ids);
  for (uint32_t i = 0; i < nparams; i++) {
    clap_param_info_t pi;
    param_ids[i] = params->get_info(plugin, i, &pi) ? pi.id : CLAP_INVALID_ID;
  }
  in_ch = main_channels(true);
  out_ch = main_channels(false);
  callbacks();
  put8(w, 0);
}

static void info(out_t * w)
{
  if (!plugin) { fail(w, "no plugin"); return; }
  put8(w, 0);
  put32(w, nparams);
  for (uint32_t i = 0; i < nparams; i++) {
    clap_param_info_t pi;
    double v = 0;
    memset(&pi, 0, sizeof pi);
    params->get_info(plugin, i, &pi);
    if (!params->get_value(plugin, pi.id, &v)) v = pi.default_value;
    put32(w, pi.id); put32(w, pi.flags);
    putf64(w, pi.min_value); putf64(w, pi.max_value); putf64(w, pi.default_value); putf64(w, v);
    putstr(w, pi.name); putstr(w, pi.module);
  }
  put32(w, in_ch); put32(w, out_ch);
  put32(w, latency && active ? latency->get(plugin) : 0);
}

static void activate(in_t * r, out_t * w)
{
  rate = get32(r);
  max_frames = get32(r);
  if (r->err || !plugin) { fail(w, "activate: rate and frames, after a plugin"); return; }
  if (max_frames > MAX_FRAMES) max_frames = MAX_FRAMES;
  if (processing) { plugin->stop_processing(plugin); processing = 0; }
  if (active) { plugin->deactivate(plugin); active = 0; }
  if (!plugin->activate(plugin, rate, 1, max_frames)) { fail(w, "the plugin did not activate"); return; }
  active = 1;
  processing = plugin->start_processing(plugin);
  callbacks();
  put8(w, 0);
}

static float ibuf[2][MAX_FRAMES], obuf[2][MAX_FRAMES];

static void process(in_t * r, out_t * w)
{
  uint32_t n = get32(r), k = get32(r);
  if (r->err || n > max_frames || !active) { fail(w, "process: frames past the most, or not active"); return; }
  if (want_restart) {        /* (the plugin asked: deactivated and activated again, between blocks) */
    want_restart = 0;
    if (processing) plugin->stop_processing(plugin);
    plugin->deactivate(plugin);
    active = plugin->activate(plugin, rate, 1, max_frames);
    processing = active && plugin->start_processing(plugin);
    if (!active) { fail(w, "the plugin did not activate again"); return; }
  }
  nevs = 0;
  for (uint32_t i = 0; i < k; i++) {
    uint32_t idx = get32(r), off = get32(r);
    double v = getf64(r);
    if (idx < nparams && nevs < MAX_EVENTS) {
      clap_event_param_value_t * e = &evs[nevs++];
      memset(e, 0, sizeof *e);
      e->header.size = sizeof *e;
      e->header.time = off < n ? off : (n ? n - 1 : 0);
      e->header.space_id = CLAP_CORE_EVENT_SPACE_ID;
      e->header.type = CLAP_EVENT_PARAM_VALUE;
      e->param_id = param_ids[idx];
      e->note_id = -1; e->port_index = -1; e->channel = -1; e->key = -1;
      e->value = v;
    }
  }
  for (uint32_t f = 0; f < n; f++) { ibuf[0][f] = getf32(r); ibuf[1][f] = getf32(r); }
  if (r->err) { fail(w, "process: the input short"); return; }
  if (in_ch == 1) for (uint32_t f = 0; f < n; f++) ibuf[0][f] = 0.5f * (ibuf[0][f] + ibuf[1][f]);
  float * ins[2] = { ibuf[0], ibuf[1] }, * outs[2] = { obuf[0], obuf[1] };
  clap_audio_buffer_t ain = { ins, NULL, in_ch > 2 ? 2 : in_ch, 0, 0 };
  clap_audio_buffer_t aout = { outs, NULL, out_ch > 2 ? 2 : out_ch, 0, 0 };
  clap_process_t pr;
  memset(&pr, 0, sizeof pr);
  pr.steady_time = steady;
  pr.frames_count = n;
  pr.audio_inputs = &ain; pr.audio_inputs_count = in_ch ? 1 : 0;
  pr.audio_outputs = &aout; pr.audio_outputs_count = 1;
  pr.in_events = &in_events;
  pr.out_events = &out_events;
  outn = 0;
  if (!processing) processing = plugin->start_processing(plugin);
  plugin->process(plugin, &pr);
  steady += n;
  callbacks();
  put8(w, 0);
  for (uint32_t f = 0; f < n; f++) {
    float lo = obuf[0][f], ro = out_ch > 1 ? obuf[1][f] : obuf[0][f];
    uint32_t a, b;
    memcpy(&a, &lo, 4); memcpy(&b, &ro, 4);
    put32(w, a); put32(w, b);
  }
  put32(w, outn);
  for (uint32_t i = 0; i < outn; i++) { put32(w, out_index[i]); putf64(w, out_value[i]); }
}

static void save(out_t * w)
{
  clap_ostream_t os = { NULL, ostream_write };
  state_out.n = 0;
  if (!plugin || !state || !state->save(plugin, &os)) { fail(w, "no state to save"); return; }
  put8(w, 0);
  put(w, state_out.b ? state_out.b : (unsigned char *)"", state_out.n);
}

static void load(in_t * r, out_t * w)
{
  clap_istream_t is = { NULL, istream_read };
  state_in.p = r->p + r->at; state_in.n = r->n - r->at; state_in.at = 0;
  if (!plugin || !state || !state->load(plugin, &is)) { fail(w, "the state not loaded"); return; }
  callbacks();
  put8(w, 0);
}

/* ---- its window ---- */
static uint32_t win_changes[MAX_EVENTS];
static double win_values[MAX_EVENTS];
static uint32_t nwin;

static bool win_push(const clap_output_events_t * l, const clap_event_header_t * e)
{
  (void)l;
  if (e->space_id == CLAP_CORE_EVENT_SPACE_ID && e->type == CLAP_EVENT_PARAM_VALUE && nwin < MAX_EVENTS) {
    const clap_event_param_value_t * pv = (const clap_event_param_value_t *)e;
    uint32_t i = index_of(pv->param_id);
    if (i != UINT32_MAX) {
      uint32_t k = 0;
      while (k < nwin && win_changes[k] != i) k++;
      win_changes[k] = i; win_values[k] = pv->value;
      if (k == nwin) nwin++;
    }
  }
  return true;
}
static const clap_output_events_t win_out = { NULL, win_push };

static void win_flush(void)
{
  if (params && params->flush) params->flush(plugin, &in_events, &win_out);
  nevs = 0;
}

/* the window's instance run on silence, a short block at each tick: some
   plugins (DPF's) give their window's changes only from process() */
static float (*silence)[64], (*wsink)[64];
static void win_process(void)
{
  if (!active) return;
  if (!silence) { silence = calloc(2, sizeof *silence); wsink = calloc(2, sizeof *wsink); if (!silence || !wsink) return; }
  if (!processing) processing = plugin->start_processing(plugin);
  float * ins[2] = { silence[0], silence[1] }, * outs[2] = { wsink[0], wsink[1] };
  clap_audio_buffer_t ain = { ins, NULL, in_ch > 2 ? 2 : in_ch, 0, 0 };
  clap_audio_buffer_t aout = { outs, NULL, out_ch > 2 ? 2 : out_ch, 0, 0 };
  clap_process_t pr;
  memset(&pr, 0, sizeof pr);
  pr.steady_time = steady; pr.frames_count = 64;
  pr.audio_inputs = &ain; pr.audio_inputs_count = in_ch ? 1 : 0;
  pr.audio_outputs = &aout; pr.audio_outputs_count = 1;
  pr.in_events = &in_events; pr.out_events = &win_out;
  plugin->process(plugin, &pr);
  steady += 64;
  nevs = 0;
}

static void gui_open_req(out_t * w)
{
  char why[256];
  if (!plugin) { fail(w, "no plugin"); return; }
  if (gui_open) { put8(w, 0); return; }
  gui = plugin->get_extension(plugin, CLAP_EXT_GUI);
  ptimer = plugin->get_extension(plugin, CLAP_EXT_TIMER_SUPPORT);
  pfd = plugin->get_extension(plugin, CLAP_EXT_POSIX_FD_SUPPORT);
  if (!gui) { fail(w, "it has no window of its own"); return; }
  int floating = 0;
  if (!gui->is_api_supported(plugin, CLAP_WINDOW_API_X11, false)) {
    if (!gui->is_api_supported(plugin, CLAP_WINDOW_API_X11, true)) { fail(w, "its window is not an X11 one"); return; }
    floating = 1;
  }
  if (!gui->create(plugin, CLAP_WINDOW_API_X11, floating)) { fail(w, "its window could not be made"); return; }
  gui->set_scale(plugin, 1.0);
  uint32_t ww = 400, hh = 300;
  gui->get_size(plugin, &ww, &hh);
  if (!floating) {
    if (!xwin_open(plugin->desc->name, ww, hh, why, sizeof why)) { gui->destroy(plugin); fail(w, why); return; }
    clap_window_t cw = { CLAP_WINDOW_API_X11, { .x11 = xwin_id() } };
    if (!gui->set_parent(plugin, &cw)) { gui->destroy(plugin); xwin_close(); fail(w, "it did not take its window"); return; }
  }
  gui->show(plugin);
  /* (activated, for win_process: a window's instance is otherwise never) */
  if (!active && plugin->activate(plugin, rate, 1, 64)) { active = 1; processing = plugin->start_processing(plugin); }
  gui_open = 1; gui_closed = 0;
  callbacks();
  put8(w, 0);
}

static void gui_close(void)
{
  if (!gui_open) return;
  gui->hide(plugin);
  gui->destroy(plugin);
  xwin_close();
  gui_open = 0;
  for (int i = 0; i < TIMERS; i++) timers[i].on = 0;
  for (int i = 0; i < FDS; i++) fds[i].on = 0;
}

/* Euterpe's values in, the window's changes out */
static void exchange(in_t * r, out_t * w)
{
  uint32_t k = get32(r);
  nevs = 0;
  for (uint32_t i = 0; i < k; i++) {
    uint32_t idx = get32(r); double v = getf64(r);
    if (idx < nparams && nevs < MAX_EVENTS) {
      clap_event_param_value_t * e = &evs[nevs++];
      memset(e, 0, sizeof *e);
      e->header.size = sizeof *e; e->header.space_id = CLAP_CORE_EVENT_SPACE_ID; e->header.type = CLAP_EVENT_PARAM_VALUE;
      e->param_id = param_ids[idx]; e->note_id = -1; e->port_index = -1; e->channel = -1; e->key = -1; e->value = v;
    }
  }
  if (r->err) { fail(w, "exchange: short"); return; }
  if (nevs || want_flush) { want_flush = 0; if (active) win_process(); else win_flush(); }
  put8(w, 0);
  put8(w, gui_closed ? 1 : 0);
  put32(w, nwin);
  for (uint32_t i = 0; i < nwin; i++) { put32(w, win_changes[i]); putf64(w, win_values[i]); }
  nwin = 0;
}

/* between requests, the window kept alive: its timers, its fds, its X window */
static void tick(void)
{
  double t = now_ms();
  for (int i = 0; i < TIMERS; i++)
    if (timers[i].on && t >= timers[i].due) {
      timers[i].due = t + timers[i].period;
      if (ptimer) ptimer->on_timer(plugin, timers[i].id);
    }
  for (int i = 0; i < FDS; i++)
    if (fds[i].on && pfd) pfd->on_fd(plugin, fds[i].fd, fds[i].flags & (CLAP_POSIX_FD_READ | CLAP_POSIX_FD_WRITE));
  /* (flushed at each tick, asked or not: some plugins, DPF's, queue their
     window's changes until the host flushes, and never ask) */
  want_flush = 0;
  if (active) win_process(); else win_flush();
  if (xwin_poll()) { gui_close(); gui_closed = 1; }
  callbacks();
}

static void finish(void)
{
  gui_close();
  if (plugin) {
    if (processing) plugin->stop_processing(plugin);
    if (active) plugin->deactivate(plugin);
    plugin->destroy(plugin);
    plugin = NULL;
  }
  if (entry) entry->deinit();
}

/* denormals flushed to zero: a tail fading away would otherwise cost a
   plugin many times its usual time (FTZ and DAZ; AArch64's FZ) */
static void no_denormals(void)
{
#if defined(__x86_64__) || defined(__i386__)
  unsigned int csr;
  __asm__ volatile ("stmxcsr %0" : "=m"(csr));
  csr |= 0x8040;
  __asm__ volatile ("ldmxcsr %0" : : "m"(csr));
#elif defined(__aarch64__)
  unsigned long fpcr;
  __asm__ volatile ("mrs %0, fpcr" : "=r"(fpcr));
  fpcr |= 1UL << 24;
  __asm__ volatile ("msr fpcr, %0" : : "r"(fpcr));
#endif
}

int main(int argc, char ** argv)
{
  if (argc < 3) { fprintf(stderr, "usage: claphost FILE NAME\n"); return 2; }
  no_denormals();
  void * lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
  if (!lib) { fprintf(stderr, "claphost: %s: %s\n", argv[1], dlerror()); return 1; }
  entry = dlsym(lib, "clap_entry");
  if (!entry) { fprintf(stderr, "claphost: %s: no clap_entry\n", argv[1]); return 1; }
  if (!clap_version_is_compatible(entry->clap_version)) { fprintf(stderr, "claphost: %s: CLAP %u.%u, not ours\n", argv[1], entry->clap_version.major, entry->clap_version.minor); return 1; }
  if (!entry->init(argv[1])) { fprintf(stderr, "claphost: %s: its entry did not initialize\n", argv[1]); return 1; }
  factory = entry->get_factory(CLAP_PLUGIN_FACTORY_ID);
  int port = mynos_registryRegister(argv[2]);
  if (port < 0) { fprintf(stderr, "claphost: %s not registered (%d)\n", argv[2], port); finish(); return 1; }
  int ch = mynos_listenPort(port);
  if (ch < 0) { finish(); return 1; }
  out_t w = { 0 };
  for (;;) {
    mynos_msg_t * m;
    int e = mynos_recv(ch, &m, 0, gui_open ? 15 : 2000);
    if (e == MYNOS_ERR_EXPIRED) { if (gui_open) tick(); continue; }
    if (e < 0) break;                              /* the client gone */
    in_t r = { m->start, m->size, 1, 0 };
    char op = m->size ? ((const char *)m->start)[0] : 0;
    w.n = 0;
    switch (op) {
      case 'D': list(&w); break;
      case 'C': create(&r, &w); break;
      case 'I': info(&w); break;
      case 'A': activate(&r, &w); break;
      case 'P': process(&r, &w); break;
      case 'S': save(&w); break;
      case 'L': load(&r, &w); break;
      case 'G': gui_open_req(&w); break;
      case 'E': exchange(&r, &w); break;
      case 'H': gui_close(); put8(&w, 0); break;
      case 'Q': put8(&w, 0); break;
      default: fail(&w, "a request unknown");
    }
    mynos_freeMsg(&m);
    if (mynos_send(ch, w.b, w.n, 0) < 0 || op == 'Q') break;
  }
  finish();
  return 0;
}
