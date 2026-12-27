/* vst3host: one VST3 plugin for Euterpe, in a process of its own
   (doc/decisions/daw.md, Plugins; mynos-lggz). The VST3 SDK 3.8 (MIT)
   hosts it; the messages are claphost's (ports/clap/host/claphost.c), so
   Euterpe treats CLAP, LV2 and VST3 plugins alike:

     vst3host BUNDLE NAME

   BUNDLE: NAME.vst3, its library in Contents/ARCH-linux/NAME.so. D lists
   its audio effects and instruments (id: the class's UID), C creates one
   (component and controller, connected), I gives its parameters in their
   plain values (the controller's normalizedParamToPlain), P runs a block
   (Euterpe's changes as each parameter's queue, sample-accurate), S and L
   save and load the component's and the controller's states, G E H its
   window (an X11 embedded view, IPlugView, in xwin.c's window; the run
   loop it asks for: its fds and timers kept between requests). */

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <cmath>
#include <ctime>
#include <string>
#include <vector>
#include <dlfcn.h>

#include "pluginterfaces/base/funknown.h"
#include "pluginterfaces/base/ipluginbase.h"
#include "pluginterfaces/gui/iplugview.h"
#include "pluginterfaces/vst/ivstaudioprocessor.h"
#include "pluginterfaces/vst/ivstcomponent.h"
#include "pluginterfaces/vst/ivsteditcontroller.h"
#include "pluginterfaces/vst/ivstparameterchanges.h"
#include "pluginterfaces/vst/ivstprocesscontext.h"
#include "public.sdk/source/vst/hosting/module.h"
#include "public.sdk/source/vst/hosting/plugprovider.h"
#include "public.sdk/source/vst/hosting/hostclasses.h"
#include "public.sdk/source/vst/hosting/parameterchanges.h"
#include "public.sdk/source/vst/hosting/eventlist.h"
#include "public.sdk/source/vst/utility/stringconvert.h"
#include "public.sdk/source/common/memorystream.h"

extern "C" {
#include <mynos.h>
#include <mynos_registry.h>
#include "../../clap/host/xwin.h"
}

using namespace Steinberg;
using namespace Steinberg::Vst;

#define MAX_FRAMES 4096
#define MAX_EVENTS 512

/* ---- messages (claphost's) ---- */
struct Out {
  std::vector<unsigned char> b;
  void put(const void * p, size_t n) { const unsigned char * c = (const unsigned char *)p; b.insert(b.end(), c, c + n); }
  void u8(uint8_t v) { put(&v, 1); }
  void u32(uint32_t v) { unsigned char x[4] = { (unsigned char)v, (unsigned char)(v >> 8), (unsigned char)(v >> 16), (unsigned char)(v >> 24) }; put(x, 4); }
  void f64(double d) { uint64_t v; memcpy(&v, &d, 8); u32((uint32_t)v); u32((uint32_t)(v >> 32)); }
  void f32(float f) { uint32_t v; memcpy(&v, &f, 4); u32(v); }
  void str(const std::string & s) { size_t n = s.size() > 65535 ? 65535 : s.size(); unsigned char x[2] = { (unsigned char)n, (unsigned char)(n >> 8) }; put(x, 2); put(s.data(), n); }
  void fail(const std::string & why) { b.clear(); u8(1); str(why); }
};
struct In {
  const unsigned char * p; uint32_t n, at; int err;
  bool need(uint32_t k) { if (at + k > n) { err = 1; return false; } return true; }
  uint32_t u32() { if (!need(4)) return 0; const unsigned char * c = p + at; at += 4; return c[0] | c[1] << 8 | c[2] << 16 | (uint32_t)c[3] << 24; }
  double f64() { uint64_t lo = u32(), hi = u32(); uint64_t v = lo | hi << 32; double d; memcpy(&d, &v, 8); return d; }
  float f32() { uint32_t v = u32(); float f; memcpy(&f, &v, 4); return f; }
  std::string str() { uint32_t k = 0; if (need(2)) { k = p[at] | p[at + 1] << 8; at += 2; } if (!need(k)) return ""; std::string s((const char *)p + at, k); at += k; return s; }
};

/* ---- the module: the bundle's library ---- */
#if defined(__x86_64__)
#define ARCH_DIR "x86_64-linux"
#elif defined(__aarch64__)
#define ARCH_DIR "aarch64-linux"
#elif defined(__i386__)
#define ARCH_DIR "i386-linux"              /* (VST3's name for 32-bit x86; mynos-dchy.34) */
#endif

static void * lib;
static VST3::Hosting::PluginFactory * factory;
static HostApplication * hostApp;

static bool load_module(const std::string & bundle, std::string & why)
{
  std::string b = bundle;
  while (b.size() > 1 && b.back() == '/') b.pop_back();
  std::string name = b.substr(b.find_last_of('/') + 1);
  if (name.size() > 5 && name.compare(name.size() - 5, 5, ".vst3") == 0) name.resize(name.size() - 5);
  std::string so = b + "/Contents/" ARCH_DIR "/" + name + ".so";
  lib = dlopen(so.c_str(), RTLD_NOW | RTLD_LOCAL);
  if (!lib) { const char * e = dlerror(); why = so + ": " + (e ? e : "not loaded"); return false; }
  auto entry = (bool (*)(void *))dlsym(lib, "ModuleEntry");
  auto get = (IPluginFactory * (*)())dlsym(lib, "GetPluginFactory");
  if (!entry || !get) { why = "not a VST3 module (no ModuleEntry or GetPluginFactory)"; return false; }
  if (!entry(lib)) { why = "its ModuleEntry failed"; return false; }
  IPluginFactory * f = get();
  if (!f) { why = "no plugin factory"; return false; }
  factory = new VST3::Hosting::PluginFactory(owned(f));
  return true;
}

/* ---- the plugin ---- */
static IPtr<PlugProvider> provider;
static IPtr<IComponent> component;
static IPtr<IAudioProcessor> processor;
static IPtr<IEditController> controller;
static std::vector<ParamID> pids;              /* Euterpe's parameters by index: the shown ones */
static uint32_t in_ch = 2, out_ch = 2, rate = 48000, max_frames = MAX_FRAMES;
static bool active, processing, has_input;
static int64_t steady;

static uint32_t index_of(ParamID id)
{
  for (uint32_t i = 0; i < pids.size(); i++) if (pids[i] == id) return i;
  return UINT32_MAX;
}
static double plain(ParamID id, double norm) { return controller ? controller->normalizedParamToPlain(id, norm) : norm; }
static double norm(ParamID id, double pl)
{
  double v = controller ? controller->plainParamToNormalized(id, pl) : pl;
  return v < 0 ? 0 : v > 1 ? 1 : v;
}

/* the window's edits (IComponentHandler), kept for E's reply */
static std::vector<std::pair<uint32_t, double>> win_changes;
static bool restart_wanted;
class Handler : public IComponentHandler {
public:
  tresult PLUGIN_API beginEdit(ParamID) override { return kResultOk; }
  tresult PLUGIN_API performEdit(ParamID id, ParamValue v) override
  {
    uint32_t i = index_of(id);
    if (i == UINT32_MAX) return kResultOk;
    double p = plain(id, v);
    for (auto & c : win_changes) if (c.first == i) { c.second = p; return kResultOk; }
    win_changes.push_back({ i, p });
    return kResultOk;
  }
  tresult PLUGIN_API endEdit(ParamID) override { return kResultOk; }
  tresult PLUGIN_API restartComponent(int32 flags) override { if (flags & kLatencyChanged) restart_wanted = true; return kResultOk; }
  tresult PLUGIN_API queryInterface(const TUID iid, void ** obj) override
  {
    if (FUnknownPrivate::iidEqual(iid, IComponentHandler::iid) || FUnknownPrivate::iidEqual(iid, FUnknown::iid)) { *obj = this; return kResultOk; }
    *obj = nullptr; return kNoInterface;
  }
  uint32 PLUGIN_API addRef() override { return 1; }
  uint32 PLUGIN_API release() override { return 1; }
};
static Handler handler;

static void list(Out & w)
{
  if (!factory) { w.fail("no plugin factory"); return; }
  std::vector<VST3::Hosting::ClassInfo> fx;
  for (auto & c : factory->classInfos()) if (c.category() == kVstAudioEffectClass) fx.push_back(c);
  std::string vendor = factory->info().vendor();
  w.u8(0);
  w.u32(fx.size());
  for (auto & c : fx) {
    /* (its subcategories, "Fx|Delay", "Instrument|Synth": as CLAP's features, lowercase) */
    std::string feats;
    for (auto & s : c.subCategories()) {
      std::string l = s;
      for (auto & ch : l) ch = tolower((unsigned char)ch);
      if (l == "fx") l = "audio-effect";
      if (!feats.empty()) feats += ",";
      feats += l;
    }
    w.str(c.ID().toString()); w.str(c.name()); w.str(c.vendor().empty() ? vendor : c.vendor());
    w.str(c.version()); w.str(c.subCategoriesString()); w.str(feats);
  }
}

static uint32_t bus_channels(BusDirection dir)
{
  if (component->getBusCount(kAudio, dir) == 0) return 0;
  BusInfo bi;
  if (component->getBusInfo(kAudio, dir, 0, bi) != kResultOk) return 2;
  return bi.channelCount;
}

static void create(In & r, Out & w)
{
  std::string id = r.str();
  if (component) { w.fail("a plugin already"); return; }
  auto uid = VST3::UID::fromString(id);
  if (!uid) { w.fail("not a class id: " + id); return; }
  for (auto & c : factory->classInfos())
    if (c.ID() == *uid) {
      provider = owned(new PlugProvider(*factory, c, true));
      break;
    }
  if (!provider) { w.fail("no such plugin in the module"); return; }
  if (!provider->initialize()) { w.fail("the plugin did not initialize"); provider = nullptr; return; }
  component = provider->getComponentPtr();
  controller = provider->getControllerPtr();
  processor = U::cast<IAudioProcessor>(component);
  if (!processor) { w.fail("no audio processor"); return; }
  if (controller) {
    controller->setComponentHandler(&handler);
    /* the controller told the processor's state, as hosts must (its
       parameters' values come from it) */
    MemoryStream st;
    if (component->getState(&st) == kResultOk) {
      int64 pos; st.seek(0, IBStream::kIBSeekSet, &pos);
      controller->setComponentState(&st);
    }
  }
  /* stereo in and out, if it takes them; else what it has */
  int32 nin = component->getBusCount(kAudio, kInput), nout = component->getBusCount(kAudio, kOutput);
  std::vector<SpeakerArrangement> ins(nin, SpeakerArr::kStereo), outs(nout, SpeakerArr::kStereo);
  if (nin + nout > 0 && processor->setBusArrangements(ins.data(), nin, outs.data(), nout) != kResultTrue) {
    for (int32 i = 0; i < nin; i++) processor->getBusArrangement(kInput, i, ins[i]);
    for (int32 i = 0; i < nout; i++) processor->getBusArrangement(kOutput, i, outs[i]);
  }
  for (int32 i = 0; i < nin; i++) component->activateBus(kAudio, kInput, i, i == 0);
  for (int32 i = 0; i < nout; i++) component->activateBus(kAudio, kOutput, i, i == 0);
  in_ch = bus_channels(kInput); out_ch = bus_channels(kOutput);
  has_input = nin > 0;
  pids.clear();
  if (controller)
    for (int32 i = 0; i < controller->getParameterCount(); i++) {
      ParameterInfo pi;
      if (controller->getParameterInfo(i, pi) != kResultOk) continue;
      if (pi.flags & (ParameterInfo::kIsReadOnly | ParameterInfo::kIsBypass)) continue;
      pids.push_back(pi.id);
    }
  w.u8(0);
}

static void info(Out & w)
{
  if (!component) { w.fail("no plugin"); return; }
  w.u8(0);
  w.u32(pids.size());
  for (uint32_t k = 0; k < pids.size(); k++) {
    ParameterInfo pi;
    memset(&pi, 0, sizeof pi);
    for (int32 i = 0; i < controller->getParameterCount(); i++)
      if (controller->getParameterInfo(i, pi) == kResultOk && pi.id == pids[k]) break;
    uint32_t flags = 0;
    if (pi.stepCount > 0) flags |= 1;                     /* (CLAP's stepped) */
    double lo = plain(pi.id, 0), hi = plain(pi.id, 1);
    if (lo > hi) { double t = lo; lo = hi; hi = t; }
    std::string name = VST3::StringConvert::convert(pi.title);
    std::string units = VST3::StringConvert::convert(pi.units);
    if (!units.empty()) name += " (" + units + ")";
    w.u32(pi.id); w.u32(flags);
    w.f64(lo); w.f64(hi); w.f64(plain(pi.id, pi.defaultNormalizedValue)); w.f64(plain(pi.id, controller->getParamNormalized(pi.id)));
    w.str(name); w.str("");
  }
  w.u32(in_ch); w.u32(out_ch);
  w.u32(active ? processor->getLatencySamples() : 0);
}

static bool start(void)
{
  ProcessSetup ps{ kRealtime, kSample32, (int32)max_frames, (SampleRate)rate };
  if (processor->setupProcessing(ps) != kResultOk) return false;
  if (component->setActive(true) != kResultOk) return false;
  active = true;
  processor->setProcessing(true);
  processing = true;
  return true;
}
static void stop(void)
{
  if (processing) processor->setProcessing(false);
  if (active) component->setActive(false);
  processing = active = false;
}

static void activate(In & r, Out & w)
{
  rate = r.u32(); max_frames = r.u32();
  if (r.err || !component) { w.fail("activate: rate and frames, after a plugin"); return; }
  if (max_frames > MAX_FRAMES) max_frames = MAX_FRAMES;
  stop();
  if (!start()) { w.fail("the plugin did not activate"); return; }
  w.u8(0);
}

static float ibuf[2][MAX_FRAMES], obuf[2][MAX_FRAMES];
static ParameterChanges inchanges(MAX_EVENTS), outchanges(MAX_EVENTS);
static EventList events;

static void process(In & r, Out & w)
{
  uint32_t n = r.u32(), k = r.u32();
  if (r.err || n > max_frames || !active) { w.fail("process: frames past the most, or not active"); return; }
  if (restart_wanted) { restart_wanted = false; stop(); if (!start()) { w.fail("the plugin did not activate again"); return; } }
  inchanges.clearQueue();
  for (uint32_t i = 0; i < k; i++) {
    uint32_t idx = r.u32(), off = r.u32();
    double v = r.f64();
    if (idx < pids.size()) {
      int32 qi, pi;
      ParamID id = pids[idx];
      double nv = norm(id, v);
      if (IParamValueQueue * q = inchanges.addParameterData(id, qi)) q->addPoint(off < n ? off : (n ? n - 1 : 0), nv, pi);
      if (controller) controller->setParamNormalized(id, nv);
    }
  }
  for (uint32_t f = 0; f < n; f++) { ibuf[0][f] = r.f32(); ibuf[1][f] = r.f32(); }
  if (r.err) { w.fail("process: the input short"); return; }
  if (in_ch == 1) for (uint32_t f = 0; f < n; f++) ibuf[0][f] = 0.5f * (ibuf[0][f] + ibuf[1][f]);
  float * ins[2] = { ibuf[0], ibuf[1] }, * outs[2] = { obuf[0], obuf[1] };
  AudioBusBuffers ain, aout;
  memset(&ain, 0, sizeof ain); memset(&aout, 0, sizeof aout);
  ain.numChannels = in_ch > 2 ? 2 : in_ch; ain.channelBuffers32 = ins;
  aout.numChannels = out_ch > 2 ? 2 : out_ch; aout.channelBuffers32 = outs;
  memset(obuf, 0, sizeof obuf);
  ProcessContext ctx;
  memset(&ctx, 0, sizeof ctx);
  ctx.sampleRate = rate; ctx.projectTimeSamples = steady; ctx.continousTimeSamples = steady;
  ctx.tempo = 120; ctx.timeSigNumerator = 4; ctx.timeSigDenominator = 4;
  ctx.state = ProcessContext::kPlaying | ProcessContext::kTempoValid | ProcessContext::kTimeSigValid | ProcessContext::kContTimeValid;
  ProcessData pd;
  pd.processMode = kRealtime; pd.symbolicSampleSize = kSample32; pd.numSamples = n;
  pd.numInputs = has_input ? 1 : 0; pd.inputs = has_input ? &ain : nullptr;
  pd.numOutputs = out_ch ? 1 : 0; pd.outputs = &aout;
  pd.inputParameterChanges = &inchanges; pd.outputParameterChanges = &outchanges;
  events.clear();
  pd.inputEvents = &events; pd.outputEvents = nullptr;
  pd.processContext = &ctx;
  outchanges.clearQueue();
  processor->process(pd);
  steady += n;
  w.u8(0);
  for (uint32_t f = 0; f < n; f++) { w.f32(obuf[0][f]); w.f32(out_ch > 1 ? obuf[1][f] : obuf[0][f]); }
  /* its own changes (meters, a parameter it moved): the last point of each */
  std::vector<std::pair<uint32_t, double>> mine;
  for (int32 i = 0; i < outchanges.getParameterCount(); i++) {
    IParamValueQueue * q = outchanges.getParameterData(i);
    if (!q || q->getPointCount() == 0) continue;
    int32 off; ParamValue v;
    q->getPoint(q->getPointCount() - 1, off, v);
    if (controller) controller->setParamNormalized(q->getParameterId(), v);
    uint32_t idx = index_of(q->getParameterId());
    if (idx != UINT32_MAX) mine.push_back({ idx, plain(q->getParameterId(), v) });
  }
  w.u32(mine.size());
  for (auto & m : mine) { w.u32(m.first); w.f64(m.second); }
}

/* S: component's state, then the controller's: u32 length, bytes, twice */
static void save(Out & w)
{
  if (!component) { w.fail("no plugin"); return; }
  MemoryStream cs, es;
  if (component->getState(&cs) != kResultOk) { w.fail("no state to save"); return; }
  if (controller) controller->getState(&es);
  w.u8(0);
  w.u32((uint32_t)cs.getSize()); w.put(cs.getData(), cs.getSize());
  w.u32((uint32_t)es.getSize()); w.put(es.getData(), es.getSize());
}

static void load(In & r, Out & w)
{
  if (!component) { w.fail("no plugin"); return; }
  uint32_t n = r.u32();
  if (!r.need(n)) { w.fail("the state short"); return; }
  MemoryStream cs((void *)(r.p + r.at), n);
  r.at += n;
  if (component->setState(&cs) != kResultOk) { w.fail("the state not loaded"); return; }
  if (controller) {
    int64 pos; cs.seek(0, IBStream::kIBSeekSet, &pos);
    controller->setComponentState(&cs);
    uint32_t m = r.u32();
    if (!r.err && r.need(m) && m) { MemoryStream es((void *)(r.p + r.at), m); controller->setState(&es); }
  }
  w.u8(0);
}

/* ---- its window: an embedded X11 view, the run loop it asks for ---- */
static double now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
struct Fd { Linux::IEventHandler * h; int fd; };
struct Timer { Linux::ITimerHandler * h; double period, due; };
static std::vector<Fd> fds;
static std::vector<Timer> timers;
static IPtr<IPlugView> view;
static bool win_open, win_closed;

class Frame : public IPlugFrame, public Linux::IRunLoop {
public:
  tresult PLUGIN_API resizeView(IPlugView * v, ViewRect * r) override
  {
    xwin_resize(r->getWidth(), r->getHeight());
    v->onSize(r);
    return kResultOk;
  }
  tresult PLUGIN_API registerEventHandler(Linux::IEventHandler * h, Linux::FileDescriptor fd) override { fds.push_back({ h, fd }); return kResultOk; }
  tresult PLUGIN_API unregisterEventHandler(Linux::IEventHandler * h) override
  { for (size_t i = 0; i < fds.size(); ) if (fds[i].h == h) fds.erase(fds.begin() + i); else i++; return kResultOk; }
  tresult PLUGIN_API registerTimer(Linux::ITimerHandler * h, Linux::TimerInterval ms) override
  { timers.push_back({ h, (double)(ms ? ms : 30), now_ms() + (ms ? ms : 30) }); return kResultOk; }
  tresult PLUGIN_API unregisterTimer(Linux::ITimerHandler * h) override
  { for (size_t i = 0; i < timers.size(); ) if (timers[i].h == h) timers.erase(timers.begin() + i); else i++; return kResultOk; }
  tresult PLUGIN_API queryInterface(const TUID iid, void ** obj) override
  {
    if (FUnknownPrivate::iidEqual(iid, IPlugFrame::iid) || FUnknownPrivate::iidEqual(iid, FUnknown::iid)) { *obj = static_cast<IPlugFrame *>(this); return kResultOk; }
    if (FUnknownPrivate::iidEqual(iid, Linux::IRunLoop::iid)) { *obj = static_cast<Linux::IRunLoop *>(this); return kResultOk; }
    *obj = nullptr; return kNoInterface;
  }
  uint32 PLUGIN_API addRef() override { return 1; }
  uint32 PLUGIN_API release() override { return 1; }
};
static Frame frame;

static void win_close(void)
{
  if (!win_open) return;
  view->removed();
  view->setFrame(nullptr);
  view = nullptr;
  xwin_close();
  fds.clear(); timers.clear();
  win_open = false;
}

static void win_open_req(Out & w)
{
  char why[256];
  if (!controller) { w.fail("no plugin"); return; }
  if (win_open) { w.u8(0); return; }
  view = owned(controller->createView(ViewType::kEditor));
  if (!view) { w.fail("it has no window of its own"); return; }
  if (view->isPlatformTypeSupported(kPlatformTypeX11EmbedWindowID) != kResultTrue) { view = nullptr; w.fail("its window is not an X11 one"); return; }
  ViewRect r(0, 0, 400, 300);
  view->getSize(&r);
  std::string title = provider ? provider->getClassInfo().name() : "plugin";
  if (!xwin_open(title.c_str(), r.getWidth(), r.getHeight(), why, sizeof why)) { view = nullptr; w.fail(why); return; }
  view->setFrame(&frame);
  if (view->attached((void *)(uintptr_t)xwin_id(), kPlatformTypeX11EmbedWindowID) != kResultOk) {
    view->setFrame(nullptr); view = nullptr; xwin_close(); w.fail("it did not take its window"); return;
  }
  win_open = true; win_closed = false;
  win_changes.clear();
  w.u8(0);
}

static void exchange(In & r, Out & w)
{
  uint32_t k = r.u32();
  for (uint32_t i = 0; i < k; i++) {
    uint32_t idx = r.u32(); double v = r.f64();
    if (!r.err && idx < pids.size() && controller) controller->setParamNormalized(pids[idx], norm(pids[idx], v));
  }
  if (r.err) { w.fail("exchange: short"); return; }
  w.u8(0);
  w.u8(win_closed ? 1 : 0);
  w.u32(win_changes.size());
  for (auto & c : win_changes) { w.u32(c.first); w.f64(c.second); }
  win_changes.clear();
}

static void tick(void)
{
  double t = now_ms();
  std::vector<Timer> ts = timers;
  for (auto & tm : ts)
    if (t >= tm.due) {
      for (auto & x : timers) if (x.h == tm.h) x.due = t + x.period;
      tm.h->onTimer();
    }
  std::vector<Fd> fs = fds;
  for (auto & f : fs) f.h->onFDIsSet(f.fd);
  if (xwin_poll()) { win_close(); win_closed = true; }
}

static void finish(void)
{
  win_close();
  if (component) { stop(); }
  processor = nullptr; controller = nullptr; component = nullptr;
  provider = nullptr;
  delete factory; factory = nullptr;
  if (lib) { auto ex = (bool (*)())dlsym(lib, "ModuleExit"); if (ex) ex(); }
}

static void no_denormals(void)
{
#if defined(__x86_64__)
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
  if (argc < 3) { fprintf(stderr, "usage: vst3host BUNDLE NAME\n"); return 2; }
  no_denormals();
  hostApp = new HostApplication();
  PluginContextFactory::instance().setPluginContext(hostApp);
  std::string why;
  if (!load_module(argv[1], why)) { fprintf(stderr, "vst3host: %s: %s\n", argv[1], why.c_str()); return 1; }
  factory->setHostContext(hostApp);
  int port = mynos_registryRegister(argv[2]);
  if (port < 0) { fprintf(stderr, "vst3host: %s not registered (%d)\n", argv[2], port); finish(); return 1; }
  int ch = mynos_listenPort(port);
  if (ch < 0) { finish(); return 1; }
  Out w;
  for (;;) {
    mynos_msg_t * m;
    int e = mynos_recv(ch, &m, 0, win_open ? 15 : 2000);
    if (e == MYNOS_ERR_EXPIRED) { if (win_open) tick(); continue; }
    if (e < 0) break;
    In r = { (const unsigned char *)m->start, (uint32_t)m->size, 1, 0 };
    char op = m->size ? ((const char *)m->start)[0] : 0;
    w.b.clear();
    switch (op) {
      case 'D': list(w); break;
      case 'C': create(r, w); break;
      case 'I': info(w); break;
      case 'A': activate(r, w); break;
      case 'P': process(r, w); break;
      case 'S': save(w); break;
      case 'L': load(r, w); break;
      case 'G': win_open_req(w); break;
      case 'E': exchange(r, w); break;
      case 'H': win_close(); w.u8(0); break;
      case 'Q': w.u8(0); break;
      default: w.fail("a request unknown");
    }
    mynos_freeMsg(&m);
    if (mynos_send(ch, w.b.data(), w.b.size(), 0) < 0 || op == 'Q') break;
  }
  finish();
  return 0;
}
