/* A CLAP plugin of MyNOS's own, for claphost's tests (ports/clap): two
   effects in one file, as collections are.
     "org.mynos.test.gain"     Gain (dB, -24 to 24), Invert (a step: 0, 1)
     "org.mynos.test.tremolo"  Rate (Hz), Depth: a sine on the gain
     "org.mynos.test.crash"    passes the sound, then crashes at its 50th
                               block (the host's isolation tested)
   Parameter changes arrive as events at their frame. */

#include <math.h>
#include <string.h>
#include <stdlib.h>
#include <stdio.h>
#include <clap/clap.h>

typedef struct {
  clap_plugin_t plugin;
  const clap_host_t * host;
  int kind;                  /* 0 gain, 1 tremolo, 2 crash */
  int blocks;
  double p[2];               /* its parameters */
  double rate, phase;
} me_t;

static const char * gain_features[] = { CLAP_PLUGIN_FEATURE_AUDIO_EFFECT, CLAP_PLUGIN_FEATURE_UTILITY, NULL };
static const char * trem_features[] = { CLAP_PLUGIN_FEATURE_AUDIO_EFFECT, CLAP_PLUGIN_FEATURE_TREMOLO, NULL };

#define KINDS 3
static const clap_plugin_descriptor_t descs[KINDS] = {
  { CLAP_VERSION_INIT, "org.mynos.test.gain", "MyNOS Test Gain", "MyNOS", "https://github.com/ctrl-z-bg/mynos", "", "", "1.0",
    "A gain and a polarity switch (claphost's test)", gain_features },
  { CLAP_VERSION_INIT, "org.mynos.test.tremolo", "MyNOS Test Tremolo", "MyNOS", "https://github.com/ctrl-z-bg/mynos", "", "", "1.0",
    "A sine on the gain (claphost's test)", trem_features },
  { CLAP_VERSION_INIT, "org.mynos.test.crash", "MyNOS Test Crash", "MyNOS", "https://github.com/ctrl-z-bg/mynos", "", "", "1.0",
    "Crashes at its 50th block (claphost's test)", gain_features },
};

typedef struct { const char * name; double lo, hi, def; uint32_t flags; } pinfo;
static const pinfo pinfos[KINDS][2] = {
  { { "Gain", -24, 24, 0, CLAP_PARAM_IS_AUTOMATABLE }, { "Invert", 0, 1, 0, CLAP_PARAM_IS_AUTOMATABLE | CLAP_PARAM_IS_STEPPED } },
  { { "Rate", 0.1, 20, 4, CLAP_PARAM_IS_AUTOMATABLE }, { "Depth", 0, 1, 0.5, CLAP_PARAM_IS_AUTOMATABLE } },
  { { "Gain", -24, 24, 0, CLAP_PARAM_IS_AUTOMATABLE }, { "Invert", 0, 1, 0, CLAP_PARAM_IS_AUTOMATABLE | CLAP_PARAM_IS_STEPPED } },
};

static bool init(const clap_plugin_t * p) { (void)p; return true; }
static void destroy(const clap_plugin_t * p) { free(p->plugin_data); }
static bool activate(const clap_plugin_t * p, double rate, uint32_t a, uint32_t b) { (void)a; (void)b; ((me_t *)p->plugin_data)->rate = rate; return true; }
static void deactivate(const clap_plugin_t * p) { (void)p; }
static bool start_processing(const clap_plugin_t * p) { (void)p; return true; }
static void stop_processing(const clap_plugin_t * p) { (void)p; }
static void reset(const clap_plugin_t * p) { ((me_t *)p->plugin_data)->phase = 0; }

static void event(me_t * m, const clap_event_header_t * h)
{
  if (h->space_id == CLAP_CORE_EVENT_SPACE_ID && h->type == CLAP_EVENT_PARAM_VALUE) {
    const clap_event_param_value_t * e = (const clap_event_param_value_t *)h;
    if (e->param_id < 2) m->p[e->param_id] = e->value;
  }
}

static clap_process_status process(const clap_plugin_t * p, const clap_process_t * pr)
{
  me_t * m = p->plugin_data;
  uint32_t n = pr->frames_count, ne = pr->in_events->size(pr->in_events), ei = 0;
  float ** in = pr->audio_inputs[0].data32, ** out = pr->audio_outputs[0].data32;
  if (m->kind == 2 && ++m->blocks == 50) { volatile int * nowhere = NULL; *nowhere = 1; }
  for (uint32_t f = 0; f < n; f++) {
    while (ei < ne) {
      const clap_event_header_t * h = pr->in_events->get(pr->in_events, ei);
      if (h->time > f) break;
      event(m, h);
      ei++;
    }
    double g;
    if (m->kind != 1) g = pow(10., m->p[0] / 20.) * (m->p[1] >= 0.5 ? -1. : 1.);
    else {
      g = 1. - m->p[1] * 0.5 * (1. - sin(m->phase));
      m->phase += 2. * M_PI * m->p[0] / m->rate;
      if (m->phase > 2. * M_PI) m->phase -= 2. * M_PI;
    }
    out[0][f] = (float)(in[0][f] * g);
    out[1][f] = (float)(in[1][f] * g);
  }
  for (; ei < ne; ei++) event(m, pr->in_events->get(pr->in_events, ei));
  return CLAP_PROCESS_CONTINUE;
}

/* params */
static uint32_t p_count(const clap_plugin_t * p) { (void)p; return 2; }
static bool p_info(const clap_plugin_t * p, uint32_t i, clap_param_info_t * info)
{
  me_t * m = p->plugin_data;
  if (i >= 2) return false;
  memset(info, 0, sizeof *info);
  info->id = i;
  info->flags = pinfos[m->kind][i].flags;
  info->min_value = pinfos[m->kind][i].lo;
  info->max_value = pinfos[m->kind][i].hi;
  info->default_value = pinfos[m->kind][i].def;
  snprintf(info->name, sizeof info->name, "%s", pinfos[m->kind][i].name);
  return true;
}
static bool p_value(const clap_plugin_t * p, clap_id id, double * v) { me_t * m = p->plugin_data; if (id >= 2) return false; *v = m->p[id]; return true; }
static bool p_to_text(const clap_plugin_t * p, clap_id id, double v, char * buf, uint32_t size) { (void)p; (void)id; snprintf(buf, size, "%.2f", v); return true; }
static bool p_from_text(const clap_plugin_t * p, clap_id id, const char * s, double * v) { (void)p; (void)id; *v = atof(s); return true; }
static void p_flush(const clap_plugin_t * p, const clap_input_events_t * in, const clap_output_events_t * out)
{
  (void)out;
  for (uint32_t i = 0; i < in->size(in); i++) event(p->plugin_data, in->get(in, i));
}
static const clap_plugin_params_t params = { p_count, p_info, p_value, p_to_text, p_from_text, p_flush };

/* audio ports: one stereo in, one stereo out */
static uint32_t a_count(const clap_plugin_t * p, bool is_input) { (void)p; (void)is_input; return 1; }
static bool a_get(const clap_plugin_t * p, uint32_t i, bool is_input, clap_audio_port_info_t * info)
{
  (void)p;
  if (i) return false;
  memset(info, 0, sizeof *info);
  info->id = is_input ? 0 : 1;
  snprintf(info->name, sizeof info->name, "%s", is_input ? "in" : "out");
  info->flags = CLAP_AUDIO_PORT_IS_MAIN;
  info->channel_count = 2;
  info->port_type = CLAP_PORT_STEREO;
  info->in_place_pair = CLAP_INVALID_ID;
  return true;
}
static const clap_plugin_audio_ports_t aports = { a_count, a_get };

/* state: its two parameters */
static bool s_save(const clap_plugin_t * p, const clap_ostream_t * s) { me_t * m = p->plugin_data; return s->write(s, m->p, sizeof m->p) == sizeof m->p; }
static bool s_load(const clap_plugin_t * p, const clap_istream_t * s) { me_t * m = p->plugin_data; return s->read(s, m->p, sizeof m->p) == sizeof m->p; }
static const clap_plugin_state_t state = { s_save, s_load };

static const void * get_extension(const clap_plugin_t * p, const char * id)
{
  (void)p;
  if (!strcmp(id, CLAP_EXT_PARAMS)) return &params;
  if (!strcmp(id, CLAP_EXT_AUDIO_PORTS)) return &aports;
  if (!strcmp(id, CLAP_EXT_STATE)) return &state;
  return NULL;
}
static void on_main_thread(const clap_plugin_t * p) { (void)p; }

static const clap_plugin_t * create(const clap_plugin_factory_t * f, const clap_host_t * host, const char * id)
{
  (void)f;
  for (int k = 0; k < KINDS; k++)
    if (!strcmp(id, descs[k].id)) {
      me_t * m = calloc(1, sizeof *m);
      m->host = host; m->kind = k;
      m->p[0] = pinfos[k][0].def; m->p[1] = pinfos[k][1].def;
      m->plugin.desc = &descs[k];
      m->plugin.plugin_data = m;
      m->plugin.init = init; m->plugin.destroy = destroy;
      m->plugin.activate = activate; m->plugin.deactivate = deactivate;
      m->plugin.start_processing = start_processing; m->plugin.stop_processing = stop_processing;
      m->plugin.reset = reset; m->plugin.process = process;
      m->plugin.get_extension = get_extension; m->plugin.on_main_thread = on_main_thread;
      return &m->plugin;
    }
  return NULL;
}
static uint32_t count(const clap_plugin_factory_t * f) { (void)f; return KINDS; }
static const clap_plugin_descriptor_t * descriptor(const clap_plugin_factory_t * f, uint32_t i) { (void)f; return i < KINDS ? &descs[i] : NULL; }
static const clap_plugin_factory_t factory = { count, descriptor, create };

static bool entry_init(const char * path) { (void)path; return true; }
static void entry_deinit(void) { }
static const void * entry_factory(const char * id) { return !strcmp(id, CLAP_PLUGIN_FACTORY_ID) ? &factory : NULL; }

CLAP_EXPORT const clap_plugin_entry_t clap_entry = { CLAP_VERSION_INIT, entry_init, entry_deinit, entry_factory };
