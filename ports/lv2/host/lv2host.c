/* lv2host: one LV2 plugin for Euterpe, in a process of its own
   (doc/decisions/daw.md, LV2 plugins). It speaks claphost's messages
   (ports/clap/host/claphost.c), so Euterpe treats both alike:

     lv2host BUNDLE NAME

   reads BUNDLE (a folder NAME.lv2: its Turtle, with lilv), registers NAME
   and serves one client on one channel kept open.

     D        the plugins in the bundle (id: the plugin's URI; features:
              "instrument" for an instrument, its class's label)
     C uri    that one chosen (its features checked)
     I        its parameters: the control input ports (id: the port's
              index; stepped: integer, enumeration, toggled); its audio
              ins and outs; latency 0
     A rate max   instantiated, its ports connected, activated
     P ...    as claphost's: the changes set before the block (LV2's
              controls are a block's), the block run, the worker's jobs
              done after it, their answers given before the next
     G        its UI opened (an X11UI, its library loaded, in a top-level X
              window: ../clap/host/xwin.c)
     E k changes   Euterpe's values to the UI (index u32, value f64) ->
              closed u8, count u32, the UI's own changes (index, value)
     H        its UI closed
     Q        the end

   The DSP alone: an LV2 plugin's UI is a library of its own, not loaded.
   Features given: URID map and unmap, options (rate, block lengths),
   bounded block length, worker, log. */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stdarg.h>
#include <math.h>
#include <mynos.h>
#include <mynos_registry.h>
#include <lilv/lilv.h>
#include <lv2/core/lv2.h>
#include <lv2/urid/urid.h>
#include <lv2/options/options.h>
#include <lv2/buf-size/buf-size.h>
#include <lv2/worker/worker.h>
#include <lv2/log/log.h>
#include <lv2/atom/atom.h>
#include <lv2/state/state.h>
#include <lv2/parameters/parameters.h>
#include <lv2/port-props/port-props.h>
#include <lv2/ui/ui.h>
#include <dlfcn.h>
#include "../../clap/host/xwin.h"

#define MAX_FRAMES 4096
#define MAX_PORTS 512

static LilvWorld * world;
static const LilvPlugins * plugins;
static const LilvPlugin * plugin;
static LilvInstance * instance;
static uint32_t nports;
static int kind[MAX_PORTS];          /* 0 other, 1 audio in, 2 audio out, 3 control in, 4 control out, 5 atom in, 6 atom out */
static float control[MAX_PORTS];     /* the control ports' values */
static uint32_t params[MAX_PORTS], nparams;   /* the control inputs, by parameter number */
static uint32_t ains[2], aouts[2], nain, naout;
static double rate = 48000;
static uint32_t max_frames = MAX_FRAMES;
static const LV2_Worker_Interface * worker;

/* ---- messages (as claphost's) ---- */
typedef struct { unsigned char * b; uint32_t n, cap; } out_t;
static void put(out_t * w, const void * p, uint32_t n)
{
  if (w->n + n > w->cap) {
    uint32_t cap = w->cap ? w->cap : 4096;
    while (cap < w->n + n) cap *= 2;
    unsigned char * b = realloc(w->b, cap);
    if (!b) { fprintf(stderr, "lv2host: out of memory\n"); exit(1); }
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

/* ---- URIDs: a table, both ways ---- */
static char * urids[1024];
static uint32_t nurids;
static LV2_URID urid_map(LV2_URID_Map_Handle h, const char * uri)
{
  (void)h;
  for (uint32_t i = 0; i < nurids; i++) if (!strcmp(urids[i], uri)) return i + 1;
  if (nurids == 1024) return 0;
  urids[nurids] = strdup(uri);
  return ++nurids;
}
static const char * urid_unmap(LV2_URID_Unmap_Handle h, LV2_URID u) { (void)h; return u && u <= nurids ? urids[u - 1] : NULL; }
static LV2_URID_Map map = { NULL, urid_map };
static LV2_URID_Unmap unmap = { NULL, urid_unmap };

/* ---- log ---- */
static int log_vprintf(LV2_Log_Handle h, LV2_URID type, const char * fmt, va_list ap)
{
  (void)h; (void)type;
  fprintf(stderr, "lv2host: ");
  return vfprintf(stderr, fmt, ap);
}
static int log_printf(LV2_Log_Handle h, LV2_URID type, const char * fmt, ...)
{
  va_list ap; va_start(ap, fmt);
  int r = log_vprintf(h, type, fmt, ap);
  va_end(ap);
  return r;
}
static LV2_Log_Log logger = { NULL, log_printf, log_vprintf };

/* ---- the worker: jobs asked for in run, done after it, their answers
   given before the next run ---- */
#define JOBS 64
typedef struct { uint32_t size; unsigned char data[4096]; } job_t;
static job_t jobs[JOBS], answers[JOBS];
static int njobs, nanswers;
static LV2_Worker_Status schedule(LV2_Worker_Schedule_Handle h, uint32_t size, const void * data)
{
  (void)h;
  if (njobs == JOBS || size > sizeof jobs[0].data) return LV2_WORKER_ERR_NO_SPACE;
  jobs[njobs].size = size; memcpy(jobs[njobs].data, data, size); njobs++;
  return LV2_WORKER_SUCCESS;
}
static LV2_Worker_Schedule schedule_feature = { NULL, schedule };
static LV2_Worker_Status respond(LV2_Worker_Respond_Handle h, uint32_t size, const void * data)
{
  (void)h;
  if (nanswers == JOBS || size > sizeof answers[0].data) return LV2_WORKER_ERR_NO_SPACE;
  answers[nanswers].size = size; memcpy(answers[nanswers].data, data, size); nanswers++;
  return LV2_WORKER_SUCCESS;
}
static void work_done(void)
{
  if (!worker || !instance) { njobs = 0; return; }
  LV2_Handle h = lilv_instance_get_handle(instance);
  for (int i = 0; i < njobs; i++) worker->work(h, respond, NULL, jobs[i].size, jobs[i].data);
  njobs = 0;
}
static void answers_given(void)
{
  if (!worker || !instance) { nanswers = 0; return; }
  LV2_Handle h = lilv_instance_get_handle(instance);
  for (int i = 0; i < nanswers; i++) worker->work_response(h, answers[i].size, answers[i].data);
  nanswers = 0;
}

/* ---- the features ---- */
static int32_t opt_min = 1, opt_max = MAX_FRAMES, opt_nominal = 1024;
static float opt_rate = 48000;
static LV2_Options_Option options[5];
static LV2_Feature f_map = { LV2_URID__map, &map }, f_unmap = { LV2_URID__unmap, &unmap };
static LV2_Feature f_options = { LV2_OPTIONS__options, options };
static LV2_Feature f_bounded = { LV2_BUF_SIZE__boundedBlockLength, NULL };
static LV2_Feature f_schedule = { LV2_WORKER__schedule, &schedule_feature };
static LV2_Feature f_log = { LV2_LOG__log, &logger };
static const LV2_Feature * features[] = { &f_map, &f_unmap, &f_options, &f_bounded, &f_schedule, &f_log, NULL };

static int supported(const char * uri)
{
  for (int i = 0; features[i]; i++) if (!strcmp(features[i]->URI, uri)) return 1;
  return !strcmp(uri, LV2_CORE__isLive) || !strcmp(uri, LV2_CORE__inPlaceBroken) || !strcmp(uri, LV2_CORE__hardRTCapable);
}

/* ---- atom ports: an empty sequence in, room out ---- */
static union { LV2_Atom_Sequence seq; unsigned char room[8192]; } atom_in[16], atom_out[16];

static float abuf_in[2][MAX_FRAMES], abuf_out[2][MAX_FRAMES];

static LilvNode * n_type;
static LilvNode * n_audio, * n_control, * n_input, * n_output, * n_atom, * n_integer, * n_toggled, * n_enum, * n_instrument, * n_optional;

/* ---- the requests ---- */
static void list(out_t * w)
{
  put8(w, 0);
  put32(w, lilv_plugins_size(plugins));
  LILV_FOREACH (plugins, i, plugins) {
    const LilvPlugin * p = lilv_plugins_get(plugins, i);
    LilvNode * name = lilv_plugin_get_name(p), * author = lilv_plugin_get_author_name(p);
    /* its types as its Turtle says them (a lv2:DistortionPlugin...): the
       part after #, "instrument" for an instrument (lilv knows LV2's class
       tree only from LV2's own Turtle, not loaded here) */
    char feats[512] = "";
    LilvNodes * types = lilv_plugin_get_value(p, n_type);
    LILV_FOREACH (nodes, t, types) {
      const char * u = lilv_node_as_uri(lilv_nodes_get(types, t));
      const char * h = u ? strrchr(u, '#') : NULL;
      if (!h || !strcmp(h + 1, "Plugin")) continue;
      if (!strcmp(h + 1, "InstrumentPlugin")) strncat(feats, "instrument,", sizeof feats - strlen(feats) - 1);
      strncat(feats, h + 1, sizeof feats - strlen(feats) - 1);
      strncat(feats, ",", sizeof feats - strlen(feats) - 1);
    }
    lilv_nodes_free(types);
    putstr(w, lilv_node_as_uri(lilv_plugin_get_uri(p)));
    putstr(w, name ? lilv_node_as_string(name) : "");
    putstr(w, author ? lilv_node_as_string(author) : "");
    putstr(w, ""); putstr(w, ""); putstr(w, feats);
    lilv_node_free(name); lilv_node_free(author);
  }
}

static void choose(in_t * r, out_t * w)
{
  char uri[1024];
  getstr(r, uri, sizeof uri);
  LilvNode * u = lilv_new_uri(world, uri);
  plugin = lilv_plugins_get_by_uri(plugins, u);
  lilv_node_free(u);
  if (!plugin) { fail(w, "no such plugin in the bundle"); return; }
  LilvNodes * req = lilv_plugin_get_required_features(plugin);
  LILV_FOREACH (nodes, i, req) {
    const char * f = lilv_node_as_uri(lilv_nodes_get(req, i));
    if (!supported(f)) {
      char why[1200];
      snprintf(why, sizeof why, "it needs %s, which Euterpe does not give", f);
      lilv_nodes_free(req); plugin = NULL; fail(w, why); return;
    }
  }
  lilv_nodes_free(req);
  nports = lilv_plugin_get_num_ports(plugin);
  if (nports > MAX_PORTS) { plugin = NULL; fail(w, "too many ports"); return; }
  float mins[MAX_PORTS], maxs[MAX_PORTS], defs[MAX_PORTS];
  lilv_plugin_get_port_ranges_float(plugin, mins, maxs, defs);
  nparams = nain = naout = 0;
  for (uint32_t i = 0; i < nports; i++) {
    const LilvPort * p = lilv_plugin_get_port_by_index(plugin, i);
    int in = lilv_port_is_a(plugin, p, n_input), out = lilv_port_is_a(plugin, p, n_output);
    kind[i] = 0;
    if (lilv_port_is_a(plugin, p, n_audio)) {
      if (in) { kind[i] = 1; if (nain < 2) ains[nain] = i; nain++; }
      else if (out) { kind[i] = 2; if (naout < 2) aouts[naout] = i; naout++; }
    } else if (lilv_port_is_a(plugin, p, n_control)) {
      float d = isnan(defs[i]) ? (isnan(mins[i]) ? 0 : mins[i]) : defs[i];
      control[i] = d;
      if (in) { kind[i] = 3; params[nparams++] = i; } else kind[i] = 4;
    } else if (lilv_port_is_a(plugin, p, n_atom)) kind[i] = in ? 5 : 6;
  }
  put8(w, 0);
}

static void info(out_t * w)
{
  if (!plugin) { fail(w, "no plugin"); return; }
  float mins[MAX_PORTS], maxs[MAX_PORTS], defs[MAX_PORTS];
  lilv_plugin_get_port_ranges_float(plugin, mins, maxs, defs);
  put8(w, 0);
  put32(w, nparams);
  for (uint32_t k = 0; k < nparams; k++) {
    uint32_t i = params[k];
    const LilvPort * p = lilv_plugin_get_port_by_index(plugin, i);
    int stepped = lilv_port_has_property(plugin, p, n_integer) || lilv_port_has_property(plugin, p, n_toggled)
                  || lilv_port_has_property(plugin, p, n_enum);
    float lo = isnan(mins[i]) ? 0 : mins[i], hi = isnan(maxs[i]) ? 1 : maxs[i];
    if (lilv_port_has_property(plugin, p, n_toggled)) { lo = 0; hi = 1; }
    LilvNode * name = lilv_port_get_name(plugin, p);
    put32(w, i); put32(w, stepped ? 1 : 0);
    putf64(w, lo); putf64(w, hi); putf64(w, control[i]); putf64(w, control[i]);
    putstr(w, name ? lilv_node_as_string(name) : lilv_node_as_string(lilv_port_get_symbol(plugin, p)));
    putstr(w, "");
    lilv_node_free(name);
  }
  put32(w, nain > 2 ? 2 : nain); put32(w, naout > 2 ? 2 : naout); put32(w, 0);
}

static void connect_all(void)
{
  float * dummy = calloc(MAX_FRAMES, sizeof(float));
  int ai = 0, ao = 0;
  for (uint32_t i = 0; i < nports; i++) {
    switch (kind[i]) {
      case 1: lilv_instance_connect_port(instance, i, (i == ains[0]) ? abuf_in[0] : (i == ains[1]) ? abuf_in[1] : dummy); break;
      case 2: lilv_instance_connect_port(instance, i, (i == aouts[0]) ? abuf_out[0] : (i == aouts[1]) ? abuf_out[1] : dummy); break;
      case 3: case 4: lilv_instance_connect_port(instance, i, &control[i]); break;
      case 5: if (ai < 16) lilv_instance_connect_port(instance, i, &atom_in[ai++]); break;
      case 6: if (ao < 16) lilv_instance_connect_port(instance, i, &atom_out[ao++]); break;
      default: {
        const LilvPort * p = lilv_plugin_get_port_by_index(plugin, i);
        if (!lilv_port_has_property(plugin, p, n_optional)) lilv_instance_connect_port(instance, i, dummy);
        else lilv_instance_connect_port(instance, i, NULL);
      }
    }
  }
}

static void atoms_ready(void)
{
  LV2_URID seq = urid_map(NULL, LV2_ATOM__Sequence), chunk = urid_map(NULL, LV2_ATOM__Chunk);
  for (int i = 0; i < 16; i++) {
    atom_in[i].seq.atom.type = seq; atom_in[i].seq.atom.size = sizeof(LV2_Atom_Sequence_Body);
    atom_in[i].seq.body.unit = 0; atom_in[i].seq.body.pad = 0;
    atom_out[i].seq.atom.type = chunk; atom_out[i].seq.atom.size = sizeof atom_out[i].room - sizeof(LV2_Atom);
  }
}

static void restore_pending(void);

static void activate(in_t * r, out_t * w)
{
  rate = get32(r);
  max_frames = get32(r);
  if (r->err || !plugin) { fail(w, "activate: rate and frames, after a plugin"); return; }
  if (max_frames > MAX_FRAMES) max_frames = MAX_FRAMES;
  if (instance) { lilv_instance_deactivate(instance); lilv_instance_free(instance); instance = NULL; }
  opt_rate = (float)rate; opt_max = max_frames; opt_nominal = max_frames;
  LV2_URID t_int = urid_map(NULL, LV2_ATOM__Int), t_float = urid_map(NULL, LV2_ATOM__Float);
  options[0] = (LV2_Options_Option){ LV2_OPTIONS_INSTANCE, 0, urid_map(NULL, LV2_BUF_SIZE__minBlockLength), sizeof(int32_t), t_int, &opt_min };
  options[1] = (LV2_Options_Option){ LV2_OPTIONS_INSTANCE, 0, urid_map(NULL, LV2_BUF_SIZE__maxBlockLength), sizeof(int32_t), t_int, &opt_max };
  options[2] = (LV2_Options_Option){ LV2_OPTIONS_INSTANCE, 0, urid_map(NULL, LV2_BUF_SIZE__nominalBlockLength), sizeof(int32_t), t_int, &opt_nominal };
  options[3] = (LV2_Options_Option){ LV2_OPTIONS_INSTANCE, 0, urid_map(NULL, LV2_PARAMETERS__sampleRate), sizeof(float), t_float, &opt_rate };
  options[4] = (LV2_Options_Option){ LV2_OPTIONS_INSTANCE, 0, 0, 0, 0, NULL };
  instance = lilv_plugin_instantiate(plugin, rate, features);
  if (!instance) { fail(w, "the plugin could not be instantiated"); return; }
  worker = lilv_instance_get_extension_data(instance, LV2_WORKER__interface);
  atoms_ready();
  connect_all();
  restore_pending();                    /* (its state, given before: mynos-dchy.10) */
  lilv_instance_activate(instance);
  put8(w, 0);
}

static void process(in_t * r, out_t * w)
{
  uint32_t n = get32(r), k = get32(r);
  if (r->err || n > max_frames || !instance) { fail(w, "process: frames past the most, or not active"); return; }
  for (uint32_t i = 0; i < k; i++) {
    uint32_t idx = get32(r); (void)get32(r);
    double v = getf64(r);
    if (idx < nparams) control[params[idx]] = (float)v;
  }
  for (uint32_t f = 0; f < n; f++) { abuf_in[0][f] = getf32(r); abuf_in[1][f] = getf32(r); }
  if (r->err) { fail(w, "process: the input short"); return; }
  if (nain == 1) for (uint32_t f = 0; f < n; f++) abuf_in[0][f] = 0.5f * (abuf_in[0][f] + abuf_in[1][f]);
  answers_given();
  atoms_ready();
  lilv_instance_run(instance, n);
  work_done();
  if (worker && worker->end_run) worker->end_run(lilv_instance_get_handle(instance));
  put8(w, 0);
  for (uint32_t f = 0; f < n; f++) {
    float lo = naout ? abuf_out[0][f] : 0, ro = naout > 1 ? abuf_out[1][f] : lo;
    uint32_t a, b;
    memcpy(&a, &lo, 4); memcpy(&b, &ro, 4);
    put32(w, a); put32(w, b);
  }
  put32(w, 0);
}

/* ---- its UI (an X11UI library), which speaks to the plugin by its ports ---- */
static const LV2UI_Descriptor * uidesc;
static LV2UI_Handle uih;
static const LV2UI_Idle_Interface * uiidle;
static int ui_open, ui_closed;
static uint32_t ui_changes[MAX_PORTS];
static double ui_values[MAX_PORTS];
static uint32_t nui;
static LilvNode * n_x11ui;

static void ui_write(LV2UI_Controller c, uint32_t port, uint32_t size, uint32_t protocol, const void * buf)
{
  (void)c;
  if (protocol != 0 || size != sizeof(float) || port >= nports || kind[port] != 3) return;
  float v; memcpy(&v, buf, sizeof v);
  control[port] = v;
  for (uint32_t k = 0; k < nparams; k++)
    if (params[k] == port) {
      uint32_t j = 0;
      while (j < nui && ui_changes[j] != k) j++;
      ui_changes[j] = k; ui_values[j] = v;
      if (j == nui) nui++;
    }
}
static int ui_resize_cb(LV2UI_Feature_Handle h, int w, int hh) { (void)h; xwin_resize(w, hh); return 0; }
static LV2UI_Resize ui_resize = { NULL, ui_resize_cb };

static void ui_open_req(out_t * w)
{
  char why[512];
  if (!plugin) { fail(w, "no plugin"); return; }
  if (ui_open) { put8(w, 0); return; }
  const LilvUI * ui = NULL;
  LilvUIs * uis = lilv_plugin_get_uis(plugin);
  LILV_FOREACH (uis, i, uis) { const LilvUI * u = lilv_uis_get(uis, i); if (lilv_ui_is_a(u, n_x11ui)) { ui = u; break; } }
  if (!ui) { lilv_uis_free(uis); fail(w, "it has no X11 window of its own"); return; }
  char * bin = lilv_file_uri_parse(lilv_node_as_uri(lilv_ui_get_binary_uri(ui)), NULL);
  char * bundle = lilv_file_uri_parse(lilv_node_as_uri(lilv_ui_get_bundle_uri(ui)), NULL);
  const char * uri = lilv_node_as_uri(lilv_ui_get_uri(ui));
  void * lib = bin ? dlopen(bin, RTLD_NOW | RTLD_LOCAL) : NULL;
  if (!lib) { snprintf(why, sizeof why, "its window's library: %s", dlerror()); lilv_free(bin); lilv_free(bundle); lilv_uis_free(uis); fail(w, why); return; }
  LV2UI_DescriptorFunction df = (LV2UI_DescriptorFunction)dlsym(lib, "lv2ui_descriptor");
  uidesc = NULL;
  for (uint32_t i = 0; df && (uidesc = df(i)); i++) if (!strcmp(uidesc->URI, uri)) break;
  if (!uidesc) { lilv_free(bin); lilv_free(bundle); lilv_uis_free(uis); fail(w, "its window's library has not its UI"); return; }
  LilvNode * name = lilv_plugin_get_name(plugin);
  if (!xwin_open(name ? lilv_node_as_string(name) : "plugin", 400, 300, why, sizeof why)) {
    lilv_node_free(name); lilv_free(bin); lilv_free(bundle); lilv_uis_free(uis); fail(w, why); return;
  }
  lilv_node_free(name);
  LV2_Feature f_parent = { LV2_UI__parent, (void *)(uintptr_t)xwin_id() };
  LV2_Feature f_resize = { LV2_UI__resize, &ui_resize };
  LV2_Feature f_idle = { LV2_UI__idleInterface, NULL };
  const LV2_Feature * uif[] = { &f_parent, &f_resize, &f_idle, &f_map, &f_unmap, &f_log, &f_options, NULL };
  LV2UI_Widget widget = NULL;
  uih = uidesc->instantiate(uidesc, lilv_node_as_uri(lilv_plugin_get_uri(plugin)), bundle, ui_write, NULL, &widget, uif);
  lilv_free(bin); lilv_free(bundle); lilv_uis_free(uis);
  if (!uih) { xwin_close(); fail(w, "its window could not be made"); return; }
  uiidle = uidesc->extension_data ? uidesc->extension_data(LV2_UI__idleInterface) : NULL;
  /* the controls as they are, told to it */
  if (uidesc->port_event)
    for (uint32_t k = 0; k < nparams; k++) uidesc->port_event(uih, params[k], sizeof(float), 0, &control[params[k]]);
  ui_open = 1; ui_closed = 0; nui = 0;
  put8(w, 0);
}

static void ui_close(void)
{
  if (!ui_open) return;
  if (uidesc->cleanup) uidesc->cleanup(uih);
  xwin_close();
  ui_open = 0; uih = NULL;
}

static void ui_exchange(in_t * r, out_t * w)
{
  uint32_t k = get32(r);
  for (uint32_t i = 0; i < k; i++) {
    uint32_t idx = get32(r); double v = getf64(r);
    if (idx < nparams && !r->err) {
      float f = (float)v;
      control[params[idx]] = f;
      if (ui_open && uidesc->port_event) uidesc->port_event(uih, params[idx], sizeof f, 0, &f);
    }
  }
  if (r->err) { fail(w, "exchange: short"); return; }
  put8(w, 0);
  put8(w, ui_closed ? 1 : 0);
  put32(w, nui);
  for (uint32_t i = 0; i < nui; i++) { put32(w, ui_changes[i]); putf64(w, ui_values[i]); }
  nui = 0;
}

static void ui_tick(void)
{
  if (uiidle && uiidle->idle(uih)) { ui_close(); ui_closed = 1; return; }
  if (xwin_poll()) { ui_close(); ui_closed = 1; }
}

/* ---- its state (LV2's state extension, through lilv: mynos-dchy.10): its
   control ports and whatever it keeps of its own, as Turtle text ---- */
static const void * port_value(const char * symbol, void * data, uint32_t * size, uint32_t * type)
{
  (void)data;
  LilvNode * sym = lilv_new_string(world, symbol);
  const LilvPort * p = lilv_plugin_get_port_by_symbol(plugin, sym);
  lilv_node_free(sym);
  if (!p) return NULL;
  uint32_t i = lilv_port_get_index(plugin, p);
  if (i >= nports || kind[i] != 3) return NULL;
  *size = sizeof(float);
  *type = urid_map(NULL, LV2_ATOM__Float);
  return &control[i];
}

static void set_port(const char * symbol, void * data, const void * value, uint32_t size, uint32_t type)
{
  (void)data;
  LilvNode * sym = lilv_new_string(world, symbol);
  const LilvPort * p = lilv_plugin_get_port_by_symbol(plugin, sym);
  lilv_node_free(sym);
  if (!p || size != sizeof(float) || type != urid_map(NULL, LV2_ATOM__Float)) return;
  uint32_t i = lilv_port_get_index(plugin, p);
  if (i < nports && kind[i] == 3) memcpy(&control[i], value, sizeof(float));
}

/* the state last given (L): restored into each instance made (activate
   makes a new one) */
static char * pending_state;
static void restore_pending(void)
{
  if (!pending_state || !instance) return;
  LilvState * st = lilv_state_new_from_string(world, &map, pending_state);
  if (st) { lilv_state_restore(st, instance, set_port, NULL, 0, features); lilv_state_free(st); }
}

static void state_save(out_t * w)
{
  if (!plugin) { fail(w, "no plugin"); return; }
  /* (a window's instance is never activated: one made for this) */
  if (!instance) {
    instance = lilv_plugin_instantiate(plugin, rate > 0 ? rate : 48000, features);
    if (!instance) { fail(w, "the plugin could not be instantiated"); return; }
    restore_pending();
  }
  LilvState * st = lilv_state_new_from_instance(plugin, instance, &map, NULL, NULL, NULL, NULL,
                                                port_value, NULL, LV2_STATE_IS_POD | LV2_STATE_IS_PORTABLE, features);
  if (!st) { fail(w, "no state to save"); return; }
  char * txt = lilv_state_to_string(world, &map, &unmap, st, "urn:mynos:euterpe:state", NULL);
  lilv_state_free(st);
  if (!txt) { fail(w, "the state not written"); return; }
  put8(w, 0);
  put(w, txt, strlen(txt));
  lilv_free(txt);
}

static void state_load(in_t * r, out_t * w)
{
  if (!plugin) { fail(w, "no plugin"); return; }
  uint32_t n = r->n - r->at;
  char * txt = malloc(n + 1);
  if (!txt) { fail(w, "out of memory"); return; }
  memcpy(txt, r->p + r->at, n); txt[n] = 0;
  LilvState * st = lilv_state_new_from_string(world, &map, txt);
  if (!st) { free(txt); fail(w, "the state not read"); return; }
  lilv_state_free(st);
  free(pending_state);
  pending_state = txt;
  restore_pending();                    /* (now if there is an instance; else when one is made) */
  put8(w, 0);
}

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
  if (argc < 3) { fprintf(stderr, "usage: lv2host BUNDLE NAME\n"); return 2; }
  no_denormals();
  world = lilv_world_new();
  n_type = lilv_new_uri(world, "http://www.w3.org/1999/02/22-rdf-syntax-ns#type");
  n_audio = lilv_new_uri(world, LV2_CORE__AudioPort);
  n_control = lilv_new_uri(world, LV2_CORE__ControlPort);
  n_input = lilv_new_uri(world, LV2_CORE__InputPort);
  n_output = lilv_new_uri(world, LV2_CORE__OutputPort);
  n_atom = lilv_new_uri(world, LV2_ATOM__AtomPort);
  n_integer = lilv_new_uri(world, LV2_CORE__integer);
  n_toggled = lilv_new_uri(world, LV2_CORE__toggled);
  n_enum = lilv_new_uri(world, LV2_CORE__enumeration);
  n_optional = lilv_new_uri(world, LV2_CORE__connectionOptional);
  n_instrument = lilv_new_uri(world, LV2_CORE__InstrumentPlugin);
  n_x11ui = lilv_new_uri(world, LV2_UI__X11UI);
  char path[2048];
  snprintf(path, sizeof path, "%s%s", argv[1], argv[1][strlen(argv[1]) - 1] == '/' ? "" : "/");
  LilvNode * bundle = lilv_new_file_uri(world, NULL, path);
  lilv_world_load_bundle(world, bundle);
  lilv_node_free(bundle);
  plugins = lilv_world_get_all_plugins(world);
  if (lilv_plugins_size(plugins) == 0) { fprintf(stderr, "lv2host: %s: no plugin in it\n", argv[1]); return 1; }
  int port = mynos_registryRegister(argv[2]);
  if (port < 0) { fprintf(stderr, "lv2host: %s not registered (%d)\n", argv[2], port); return 1; }
  int ch = mynos_listenPort(port);
  if (ch < 0) return 1;
  out_t w = { 0 };
  for (;;) {
    mynos_msg_t * m;
    int e = mynos_recv(ch, &m, 0, ui_open ? 15 : 2000);
    if (e == MYNOS_ERR_EXPIRED) { if (ui_open) ui_tick(); continue; }
    if (e < 0) break;
    in_t r = { m->start, m->size, 1, 0 };
    char op = m->size ? ((const char *)m->start)[0] : 0;
    w.n = 0;
    switch (op) {
      case 'D': list(&w); break;
      case 'C': choose(&r, &w); break;
      case 'I': info(&w); break;
      case 'A': activate(&r, &w); break;
      case 'P': process(&r, &w); break;
      case 'S': state_save(&w); break;
      case 'L': state_load(&r, &w); break;
      case 'G': ui_open_req(&w); break;
      case 'E': ui_exchange(&r, &w); break;
      case 'H': ui_close(); put8(&w, 0); break;
      case 'Q': put8(&w, 0); break;
      default: fail(&w, "a request unknown");
    }
    mynos_freeMsg(&m);
    if (mynos_send(ch, w.b, w.n, 0) < 0 || op == 'Q') break;
  }
  ui_close();
  if (instance) { lilv_instance_deactivate(instance); lilv_instance_free(instance); }
  return 0;
}
