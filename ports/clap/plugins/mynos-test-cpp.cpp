// A C++ CLAP plugin of MyNOS's own (ports/clap): proof that C++ plugins
// load in claphost, with libstdc++ and libgcc_s beside them (musl's,
// shared). An echo: its delay line a std::vector, its name a std::string,
// an exception thrown and caught when it is created (the unwinder through
// libgcc_s).
#include <clap/clap.h>
#include <cmath>
#include <cstring>
#include <cstdio>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

struct Echo {
  clap_plugin_t plugin;
  std::vector<float> line_l, line_r;
  size_t w = 0;
  double time_ms = 250, feedback = 0.4, mix = 0.35;
  double rate = 48000;
};

const char * features[] = { CLAP_PLUGIN_FEATURE_AUDIO_EFFECT, CLAP_PLUGIN_FEATURE_DELAY, nullptr };
const clap_plugin_descriptor_t desc = {
  CLAP_VERSION_INIT, "org.mynos.test.cpp-echo", "MyNOS Test C++ Echo", "MyNOS", "https://github.com/ctrl-z-bg/mynos",
  "", "", "1.0", "An echo in C++ (claphost's C++ test)", features };

Echo * me(const clap_plugin_t * p) { return static_cast<Echo *>(p->plugin_data); }

void event(Echo * m, const clap_event_header_t * h) {
  if (h->space_id == CLAP_CORE_EVENT_SPACE_ID && h->type == CLAP_EVENT_PARAM_VALUE) {
    auto e = reinterpret_cast<const clap_event_param_value_t *>(h);
    if (e->param_id == 0) m->time_ms = e->value;
    else if (e->param_id == 1) m->feedback = e->value;
    else if (e->param_id == 2) m->mix = e->value;
  }
}

clap_process_status process(const clap_plugin_t * p, const clap_process_t * pr) {
  Echo * m = me(p);
  uint32_t n = pr->frames_count, ne = pr->in_events->size(pr->in_events), ei = 0;
  float ** in = pr->audio_inputs[0].data32, ** out = pr->audio_outputs[0].data32;
  size_t len = m->line_l.size();
  for (uint32_t f = 0; f < n; f++) {
    while (ei < ne) {
      auto h = pr->in_events->get(pr->in_events, ei);
      if (h->time > f) break;
      event(m, h); ei++;
    }
    size_t d = std::min(len - 1, size_t(m->time_ms * 0.001 * m->rate));
    size_t r = (m->w + len - d) % len;
    float dl = m->line_l[r], dr = m->line_r[r];
    m->line_l[m->w] = in[0][f] + float(m->feedback) * dl;
    m->line_r[m->w] = in[1][f] + float(m->feedback) * dr;
    m->w = (m->w + 1) % len;
    out[0][f] = float(in[0][f] * (1 - m->mix) + dl * m->mix);
    out[1][f] = float(in[1][f] * (1 - m->mix) + dr * m->mix);
  }
  for (; ei < ne; ei++) event(m, pr->in_events->get(pr->in_events, ei));
  return CLAP_PROCESS_CONTINUE;
}

struct PInfo { const char * name; double lo, hi, def; };
const PInfo pinfo[3] = { { "Time (ms)", 10, 1000, 250 }, { "Feedback", 0, 0.9, 0.4 }, { "Mix", 0, 1, 0.35 } };

uint32_t p_count(const clap_plugin_t *) { return 3; }
bool p_info(const clap_plugin_t *, uint32_t i, clap_param_info_t * info) {
  if (i >= 3) return false;
  std::memset(info, 0, sizeof *info);
  info->id = i; info->flags = CLAP_PARAM_IS_AUTOMATABLE;
  info->min_value = pinfo[i].lo; info->max_value = pinfo[i].hi; info->default_value = pinfo[i].def;
  std::string nm = pinfo[i].name;                      // (a std::string: libstdc++ at work)
  std::snprintf(info->name, sizeof info->name, "%s", nm.c_str());
  return true;
}
bool p_value(const clap_plugin_t * p, clap_id id, double * v) {
  Echo * m = me(p);
  if (id == 0) *v = m->time_ms; else if (id == 1) *v = m->feedback; else if (id == 2) *v = m->mix; else return false;
  return true;
}
bool p_to_text(const clap_plugin_t *, clap_id, double v, char * b, uint32_t s) { std::snprintf(b, s, "%.2f", v); return true; }
bool p_from_text(const clap_plugin_t *, clap_id, const char * t, double * v) { *v = std::atof(t); return true; }
void p_flush(const clap_plugin_t * p, const clap_input_events_t * in, const clap_output_events_t *) {
  for (uint32_t i = 0; i < in->size(in); i++) event(me(p), in->get(in, i));
}
const clap_plugin_params_t params = { p_count, p_info, p_value, p_to_text, p_from_text, p_flush };

uint32_t a_count(const clap_plugin_t *, bool) { return 1; }
bool a_get(const clap_plugin_t *, uint32_t i, bool is_input, clap_audio_port_info_t * info) {
  if (i) return false;
  std::memset(info, 0, sizeof *info);
  info->id = is_input ? 0 : 1;
  std::snprintf(info->name, sizeof info->name, "%s", is_input ? "in" : "out");
  info->flags = CLAP_AUDIO_PORT_IS_MAIN; info->channel_count = 2;
  info->port_type = CLAP_PORT_STEREO; info->in_place_pair = CLAP_INVALID_ID;
  return true;
}
const clap_plugin_audio_ports_t aports = { a_count, a_get };

bool init(const clap_plugin_t *) { return true; }
void destroy(const clap_plugin_t * p) { delete me(p); }
bool activate(const clap_plugin_t * p, double rate, uint32_t, uint32_t) {
  Echo * m = me(p);
  m->rate = rate;
  m->line_l.assign(size_t(rate * 1.1) + 2, 0.f);
  m->line_r.assign(size_t(rate * 1.1) + 2, 0.f);
  m->w = 0;
  return true;
}
void deactivate(const clap_plugin_t *) {}
bool start_processing(const clap_plugin_t *) { return true; }
void stop_processing(const clap_plugin_t *) {}
void reset(const clap_plugin_t * p) { Echo * m = me(p); std::fill(m->line_l.begin(), m->line_l.end(), 0.f); std::fill(m->line_r.begin(), m->line_r.end(), 0.f); }
const void * get_extension(const clap_plugin_t *, const char * id) {
  if (!std::strcmp(id, CLAP_EXT_PARAMS)) return &params;
  if (!std::strcmp(id, CLAP_EXT_AUDIO_PORTS)) return &aports;
  return nullptr;
}
void on_main_thread(const clap_plugin_t *) {}

const clap_plugin_t * create(const clap_plugin_factory_t *, const clap_host_t *, const char * id) {
  if (std::strcmp(id, desc.id)) return nullptr;
  // the unwinder: an exception thrown and caught here (a plugin that
  // throws inside itself must not take claphost down)
  try { throw std::runtime_error("unwinding works"); } catch (const std::exception &) {}
  Echo * m = new Echo();
  m->plugin = { &desc, m, init, destroy, activate, deactivate, start_processing, stop_processing,
                reset, process, get_extension, on_main_thread };
  return &m->plugin;
}
uint32_t count(const clap_plugin_factory_t *) { return 1; }
const clap_plugin_descriptor_t * descriptor(const clap_plugin_factory_t *, uint32_t i) { return i == 0 ? &desc : nullptr; }
const clap_plugin_factory_t factory = { count, descriptor, create };

bool entry_init(const char *) { return true; }
void entry_deinit() {}
const void * entry_factory(const char * id) { return std::strcmp(id, CLAP_PLUGIN_FACTORY_ID) ? nullptr : &factory; }

}  // namespace

extern "C" CLAP_EXPORT const clap_plugin_entry_t clap_entry = { CLAP_VERSION_INIT, entry_init, entry_deinit, entry_factory };
