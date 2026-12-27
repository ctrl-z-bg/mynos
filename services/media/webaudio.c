/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * webaudio.c: the Web Audio API's graph (W3C Web Audio API 1.0, the
 * Recommendation of 2021, as the editor's draft keeps it), rendered here:
 * see webaudio.h. The script's side (the interfaces, their checks, their
 * events) is Ariadne's prelude; this is the rendering: AudioParams'
 * timelines (1.6.3, "Computation of Value"), the channels' up- and
 * down-mixing (6, "Channel Up-Mixing and Down-Mixing"), each node's
 * processing as its section says, in render quanta of 128 frames.
 *
 * Objects (contexts, nodes, buffers) are numbered, the numbers the
 * script's handles; each belongs to its owner (the process that made it:
 * jsd). The graph is pulled from the destination, each node processed
 * once a quantum; a cycle without a DelayNode reads the last quantum's
 * output of the node it comes back to (the specification mutes such a
 * cycle; a delay in it is at least a quantum, as it says).
 */

#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <stdio.h>
#include <pthread.h>
#include "webaudio.h"
#include "media.h"
#include "../../mynos-lib/include/mynos.h"
#include "../../mynos-lib/include/mynos_sound.h"
#include "../rtc/rtc_ring.h"

#define Q WA_QUANTUM
#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif
#define FLT_BIG 3.4028234663852886e38   /* the most positive float */

/* ---- objects ---- */

enum { O_CTX = 1, O_NODE, O_BUF };

struct obj {
  int id, type, owner, group;
  struct obj * next;                    /* the hash chain */
};

#define NHASH 4096
static struct obj * table[NHASH];
static int next_id = 1;

static int cur_group;                   /* the call's (objects made: theirs) */

static void obj_add(struct obj * o, int type, int owner)
{
  o->group = cur_group;
  o->id = next_id++;
  o->type = type;
  o->owner = owner;
  o->next = table[o->id % NHASH];
  table[o->id % NHASH] = o;
}

static void obj_remove(struct obj * o)
{
  struct obj ** p = &table[o->id % NHASH];
  while (*p && *p != o) p = &(*p)->next;
  if (*p) *p = o->next;
}

static struct obj * obj_find(int id, int type, int owner)
{
  struct obj * o;
  if (id <= 0) return NULL;
  for (o = table[id % NHASH]; o; o = o->next)
    if (o->id == id) return o->type == type && o->owner == owner ? o : NULL;
  return NULL;
}

/* ---- PCM: an AudioBuffer's samples, shared by the sources that
   acquired them (a write to a buffer whose samples a source holds makes
   the buffer new ones: "acquire the content", 1.4.3) ---- */

struct pcm {
  int refs, nch;
  long len;
  double rate;
  float * ch[WA_MAXCH];
};

static struct pcm * pcm_new(int nch, long len, double rate)
{
  struct pcm * p = calloc(1, sizeof *p);
  int i;
  if (!p) return NULL;
  p->refs = 1;
  p->nch = nch;
  p->len = len;
  p->rate = rate;
  for (i = 0; i < nch; i++)
    if (!(p->ch[i] = calloc(len > 0 ? (size_t)len : 1, sizeof (float)))) {
      while (i-- > 0) free(p->ch[i]);
      free(p);
      return NULL;
    }
  return p;
}

static void pcm_drop(struct pcm * p)
{
  int i;
  if (!p || --p->refs > 0) return;
  for (i = 0; i < p->nch; i++) free(p->ch[i]);
  free(p);
}

struct buffer {
  struct obj o;
  struct pcm * pcm;
};

/* ---- mixing (6): speakers' layouts of 1, 2, 4 and 6 channels (mono;
   L R; L R SL SR; L R C LFE SL SR), else discrete ---- */

enum { MIX_SPEAKERS, MIX_DISCRETE };

static void mix_into(float * dst, int dn, const float * src, int sn, int interp)
{
  /* channel c of a bus of n: b + c * Q */
#define D(c) (dst + (c) * Q)
#define S(c) (src + (c) * Q)
  int i, c;
  const float r = (float)sqrt(0.5);
  if (sn == dn || interp == MIX_DISCRETE
      || !((sn == 1 || sn == 2 || sn == 4 || sn == 6) && (dn == 1 || dn == 2 || dn == 4 || dn == 6))) {
    int m = sn < dn ? sn : dn;
    for (c = 0; c < m; c++) for (i = 0; i < Q; i++) D(c)[i] += S(c)[i];
    return;
  }
  if (sn < dn) {                                   /* up-mixing */
    if (sn == 1) {
      if (dn == 6) for (i = 0; i < Q; i++) D(2)[i] += S(0)[i];
      else for (i = 0; i < Q; i++) { D(0)[i] += S(0)[i]; D(1)[i] += S(0)[i]; }
    }
    else if (sn == 2) for (i = 0; i < Q; i++) { D(0)[i] += S(0)[i]; D(1)[i] += S(1)[i]; }
    else for (i = 0; i < Q; i++) {                 /* 4 to 6 */
      D(0)[i] += S(0)[i]; D(1)[i] += S(1)[i]; D(4)[i] += S(2)[i]; D(5)[i] += S(3)[i];
    }
    return;
  }
  /* down-mixing */
  if (dn == 1) {
    if (sn == 2) for (i = 0; i < Q; i++) D(0)[i] += 0.5f * (S(0)[i] + S(1)[i]);
    else if (sn == 4) for (i = 0; i < Q; i++) D(0)[i] += 0.25f * (S(0)[i] + S(1)[i] + S(2)[i] + S(3)[i]);
    else for (i = 0; i < Q; i++)
      D(0)[i] += r * (S(0)[i] + S(1)[i]) + S(2)[i] + 0.5f * (S(4)[i] + S(5)[i]);
  }
  else if (dn == 2) {
    if (sn == 4) for (i = 0; i < Q; i++) {
      D(0)[i] += 0.5f * (S(0)[i] + S(2)[i]); D(1)[i] += 0.5f * (S(1)[i] + S(3)[i]);
    }
    else for (i = 0; i < Q; i++) {
      D(0)[i] += S(0)[i] + r * (S(2)[i] + S(4)[i]); D(1)[i] += S(1)[i] + r * (S(2)[i] + S(5)[i]);
    }
  }
  else for (i = 0; i < Q; i++) {                   /* 6 to 4 */
    D(0)[i] += S(0)[i] + r * S(2)[i]; D(1)[i] += S(1)[i] + r * S(2)[i];
    D(2)[i] += S(4)[i]; D(3)[i] += S(5)[i];
  }
#undef D
#undef S
}

/* ---- AudioParam (1.6) ---- */

enum { EV_SET, EV_LINEAR, EV_EXP, EV_TARGET, EV_CURVE };

struct event {
  int type;
  double time, value;
  double tau;                           /* setTarget's time constant */
  double duration;                      /* setValueCurve's */
  float * curve;
  int ncurve;
  /* a ramp's start, when not the previous event's end (a ramp after a
     setTarget already started: 1.6.2, linearRampToValueAtTime) */
  int has_start;
  double t0, v0;
};

struct node;

/* an input of a node, or an AudioParam's: what is connected to it, and
   the bus its signals are mixed into */
struct conn { struct node * from; int out; };
struct input {
  struct conn * c;
  int n, cap;
  float * bus;                          /* ch * Q */
  int ch, buscap;
};

struct param {
  double defval, minv, maxv;
  double value;                         /* [[current value]]: the
                                           intrinsic value at the start of
                                           the last quantum rendered */
  double base;                          /* the value before any event */
  int arate;                            /* a-rate (else k-rate) */
  struct event * ev;
  int nev, cap;
  struct input in;
  float out[Q];                         /* the computed values of this
                                           quantum (k-rate: all the same) */
};

static int ev_add(struct param * p, const struct event * e)
{
  int i;
  if (p->nev == p->cap) {
    int cap = p->cap ? 2 * p->cap : 8;
    struct event * ev = realloc(p->ev, (size_t)cap * sizeof *ev);
    if (!ev) return -1;
    p->ev = ev;
    p->cap = cap;
  }
  /* after the events at the same time (1.6.2: inserted after them) */
  for (i = p->nev; i > 0 && p->ev[i - 1].time > e->time; i--) p->ev[i] = p->ev[i - 1];
  p->ev[i] = *e;
  p->nev++;
  return i;
}

static void ev_free(struct event * e) { free(e->curve); e->curve = NULL; }

static double curve_at(const struct event * e, double t)
{
  double x;
  long k;
  int n = e->ncurve;
  if (n == 0) return 0;
  if (n == 1 || e->duration <= 0 || t >= e->time + e->duration) return e->curve[n - 1];
  x = (double)(n - 1) / e->duration * (t - e->time);
  if (x <= 0) return e->curve[0];
  k = (long)floor(x);
  if (k >= n - 1) return e->curve[n - 1];
  return e->curve[k] + (e->curve[k + 1] - e->curve[k]) * (x - (double)k);
}

/* the automation in effect after an event (1.6.3): a constant since a
   time, a setTarget from its start's value, or a curve */
struct state {
  int kind;                             /* EV_SET (constant), EV_TARGET, EV_CURVE */
  double time, v;                       /* since when; the constant, or the
                                           value at the target's start */
  const struct event * e;
};

static double state_at(const struct state * st, double t)
{
  switch (st->kind) {
  case EV_TARGET:
    if (st->e->tau <= 0) return st->e->value;
    return st->e->value + (st->v - st->e->value) * exp(-(t - st->time) / st->e->tau);
  case EV_CURVE: return curve_at(st->e, t);
  default: return st->v;
  }
}

/* the timeline's value at time t (1.6.3): its events in order, each
   changing what is in effect; a ramp acts from the previous event's end
   (its time and value) to its own time */
static double timeline(const struct param * p, double t)
{
  struct state st = { EV_SET, 0, 0, NULL };
  int i;
  st.v = p->base;
  for (i = 0; i < p->nev; i++) {
    const struct event * e = &p->ev[i];
    if (e->type == EV_LINEAR || e->type == EV_EXP) {
      double t0, v0;
      if (e->has_start) { t0 = e->t0; v0 = e->v0; }
      else if (st.kind == EV_CURVE) {
        t0 = st.e->time + st.e->duration;
        v0 = st.e->ncurve ? st.e->curve[st.e->ncurve - 1] : 0;
      }
      else { t0 = st.time; v0 = st.v; }     /* (a setTarget not started: replaced) */
      if (t < e->time) {
        if (t < t0) return state_at(&st, t);
        if (e->type == EV_LINEAR) return v0 + (e->value - v0) * (t - t0) / (e->time - t0);
        if (v0 == 0 || (v0 > 0) != (e->value > 0)) return v0;
        return v0 * pow(e->value / v0, (t - t0) / (e->time - t0));
      }
      st.kind = EV_SET; st.time = e->time; st.v = e->value; st.e = e;
      continue;
    }
    if (t < e->time) break;
    {
      double v0 = state_at(&st, e->time);
      st.time = e->time;
      st.e = e;
      if (e->type == EV_SET) { st.kind = EV_SET; st.v = e->value; }
      else { st.kind = e->type; st.v = v0; }
    }
  }
  return state_at(&st, t);
}

/* the events wholly past at t replaced by the constant they leave (a
   realtime context's: a game's setValueAtTime each frame) */
static void ev_compact(struct param * p, double t)
{
  struct state st = { EV_SET, 0, 0, NULL };
  int i, j = -1;
  st.v = p->base;
  for (i = 0; i < p->nev; i++) {
    const struct event * e = &p->ev[i];
    if (e->time > t) break;
    if (e->type == EV_LINEAR || e->type == EV_EXP) { st.kind = EV_SET; st.time = e->time; st.v = e->value; }
    else if (e->type == EV_SET) { st.kind = EV_SET; st.time = e->time; st.v = e->value; }
    else break;                         /* (a target, a curve: kept) */
    j = i;
  }
  if (j < 1) return;
  for (i = 0; i < j; i++) ev_free(&p->ev[i]);
  p->ev[j].type = EV_SET;
  p->ev[j].time = st.time;
  p->ev[j].value = st.v;
  p->ev[j].has_start = 0;
  memmove(p->ev, p->ev + j, (size_t)(p->nev - j) * sizeof *p->ev);
  p->nev -= j;
}

/* ---- nodes ---- */

enum {
  K_DEST, K_GAIN, K_BUFSRC, K_OSC, K_CONST, K_STEREO, K_DELAY, K_MERGER, K_SPLITTER,
  K_BIQUAD, K_WAVESHAPER, K_IIR, K_ANALYSER, K_COMPRESSOR, K_PANNER, K_LISTENER, K_MEDIASRC, K_CONVOLVER, K_SCRIPT,
  K_MICSRC, K_RTCSRC, K_STREAMDST, K_KINDS
};
enum { MODE_MAX, MODE_CLAMPED, MODE_EXPLICIT };
enum { OSC_SINE, OSC_SQUARE, OSC_SAW, OSC_TRIANGLE, OSC_CUSTOM };
#define MAXPARAM 9
#define MAXIO    32

struct ctx;

struct output {
  float * buf;                          /* ch * Q */
  int ch, cap;
};

struct node {
  struct obj o;
  struct ctx * ctx;
  int kind;
  int nin, nout;
  int count, mode, interp;              /* channelCount, its mode, interpretation */
  struct input in[MAXIO];
  struct output out[MAXIO];
  struct param * param[MAXPARAM];
  int nparam;
  long long done;                       /* the quantum last processed */
  int busy;                             /* being processed (a cycle meets it) */
  int muted;                            /* in a cycle without a DelayNode */
  int in_cycle;                         /* a DelayNode in a cycle */
  int scc_index, scc_low, scc_on;       /* (Tarjan's, finding cycles) */
  struct node * all;                    /* the context's nodes */
  /* a scheduled source (1.10): its start and stop, in seconds; started
     (the frame it began), finished (ended told) */
  double start, stop, offset, duration;
  int scheduled, playing, finished, told;
  /* AudioBufferSourceNode (1.9) */
  struct pcm * pcm;
  int loop;
  double loop_start, loop_end;
  double buffer_time, elapsed;
  int started_play, entered_loop;
  /* OscillatorNode (1.24) */
  int osc_type;
  double phase;
  struct wave * cwave;                  /* a custom PeriodicWave's tables */
  /* DelayNode (1.18) */
  float * line;                         /* ch lines of len frames */
  long line_len, line_at;
  int line_ch;
  unsigned char * line_chs;             /* the channels written, a quantum
                                           each (0: none), line_nb of them */
  long line_nb;
  long long line_total;                 /* the frames written before this quantum */
  int write_pending;                    /* read this quantum, its input not yet written */
  double max_delay;
  /* BiquadFilterNode (1.13): its type, each channel's state */
  int filter_type;
  double (*bq)[4];                      /* x1 x2 y1 y2, a channel each */
  int bq_ch;
  /* AnalyserNode (1.11): the last frames (mono), the smoothed spectrum
     and the quantum it was made in */
  float * an_ring;
  long long an_written, an_quantum;
  double * an_smooth;
  float * an_db;
  int an_size;
  /* WaveShaperNode (1.32): its curve (NULL: none), its oversampling
     (1, 2, 4) and each channel's filters' past (os_ch of them) */
  float * curve;
  int ncurve;
  int oversample;
  double * os_past;
  int os_ch, os_at;
  /* IIRFilterNode (1.21): b, a (normalized by a0), each channel's past */
  double iir_b[20], iir_a[20];
  int iir_nb, iir_na;
  double (*iir_x)[20], (*iir_y)[20];
  int iir_ch;
  /* PannerNode (1.28): its models and their numbers */
  int pan_model, dist_model;
  double ref_dist, max_dist, rolloff, cone_in, cone_out, cone_gain;
  /* DynamicsCompressorNode (1.20): its look-ahead, envelope, reduction */
  float * look;                         /* ch lines of look_len frames */
  long look_len, look_at;
  int look_ch;
  double env_db, reduction;
  /* MediaElementAudioSourceNode (1.22): its feed */
  struct wa_feed * feed;
  double rtc_token;                                /* (K_RTCSRC's ring) */
  /* MediaStreamAudioDestinationNode (1.25): where its 48 kHz samples are,
     in its input's frames since the last one of the quantum before, and
     that one */
  double sd_at;
  float sd_last;
  /* ConvolverNode (1.19): its response's partitions, its state */
  struct conv * conv;
  int conv_normalize;
  /* ScriptProcessorNode (1.29): its buffer's frames, its channels; the
     input gathered (sp_fill frames of it), the buffers full waiting for
     the script (sp_nq of them from sp_qh); the script's outputs, a ring
     of sp_ring frames (a frame's slot: its number modulo sp_ring),
     played sp_delay frames after their input; sp_read the next frame it
     plays; sp_listen: the script listens (else its buffers not kept) */
  int sp_size, sp_nin, sp_nout, sp_fill, sp_qh, sp_nq, sp_listen;
  long sp_delay, sp_ring;
  long long sp_read;
  float * sp_in, * sp_out;
  struct sp_chunk * sp_q[16];
};

/* a ScriptProcessorNode's input buffer, full: its first frame's number,
   its channels' frames */
struct sp_chunk {
  long long frame;
  float x[];
};

struct ctx {
  struct obj o;
  double rate;
  int channels;
  long long length;                     /* offline: its frames; 0 realtime */
  long long quantum;                    /* quanta rendered */
  struct node * dest;
  struct node * listener;               /* its AudioListener (a node of no input) */
  struct node * nodes;
  int * ended;                          /* sources ended since last told */
  int nended, capended;
  struct pcm * rendered;                /* offline: what it rendered */
  int closed;
  int graph_changed;                    /* its cycles to be found again */
  int script_ready;                     /* a ScriptProcessorNode's buffer
                                           filled (offline: rendering stops) */
  /* realtime: running (resumed), its sink, the list of them */
  int running;
  void * sink;
  struct ctx * rt_next;
};

static const struct wa_sink_ops * sink_ops;
static struct ctx * rt_list;

void wa_set_sink(const struct wa_sink_ops * ops) { sink_ops = ops; }

static void bus_size(struct input * in, int ch)
{
  if (ch > WA_MAXCH) ch = WA_MAXCH;
  if (ch > in->buscap) {
    float * b = realloc(in->bus, (size_t)ch * Q * sizeof (float));
    if (!b) ch = in->buscap;
    else { in->bus = b; in->buscap = ch; }
  }
  in->ch = ch;
  if (ch > 0) memset(in->bus, 0, (size_t)ch * Q * sizeof (float));
}

static void out_size(struct output * o, int ch)
{
  if (ch > WA_MAXCH) ch = WA_MAXCH;
  if (ch < 1) ch = 1;
  if (ch > o->cap) {
    float * b = realloc(o->buf, (size_t)ch * Q * sizeof (float));
    if (!b) ch = o->cap;
    else { o->buf = b; o->cap = ch; }
  }
  o->ch = ch;
}

static void out_silence(struct output * o, int ch)
{
  out_size(o, ch);
  memset(o->buf, 0, (size_t)o->ch * Q * sizeof (float));
}

static void pull(struct node * n);

/* an input's signals mixed (1.5.4, 6): its computed number of channels
   from the connections' and the node's count and mode (none: one of
   silence) */
static void input_mix(struct node * n, struct input * in, int count, int mode, int interp)
{
  int i, ch = 0;
  for (i = 0; i < in->n; i++) {
    pull(in->c[i].from);
    if (in->c[i].from->out[in->c[i].out].ch > ch) ch = in->c[i].from->out[in->c[i].out].ch;
  }
  if (ch == 0) ch = 1;
  if (mode == MODE_EXPLICIT) ch = count;
  else if (mode == MODE_CLAMPED && ch > count) ch = count;
  bus_size(in, ch);
  for (i = 0; i < in->n; i++) {
    const struct output * o = &in->c[i].from->out[in->c[i].out];
    mix_into(in->bus, in->ch, o->buf, o->ch, interp);
  }
  (void)n;
}

/* a param's values for this quantum: its timeline at each frame (a-rate)
   or at the first (k-rate), plus its input's signal (mixed to one
   channel), clamped to its nominal range (1.6.3) */
/* a frame's time: its number over the rate, one division (as a script
   computes it: an event at k * 0.03 s is at the frame it says) */
#define FRAME_TIME(c, i) ((double)((c)->quantum * Q + (i)) / (c)->rate)

static void param_compute(struct node * n, struct param * p)
{
  int i, k = p->arate ? Q : 1;
  if (p->nev == 0) for (i = 0; i < k; i++) p->out[i] = (float)p->base;
  else for (i = 0; i < k; i++) p->out[i] = (float)timeline(p, FRAME_TIME(n->ctx, i));
  p->value = p->out[0];
  if (p->in.n > 0) {
    input_mix(n, &p->in, 1, MODE_EXPLICIT, MIX_SPEAKERS);
    for (i = 0; i < k; i++) p->out[i] += p->in.bus[i];
  }
  for (i = 0; i < k; i++) {
    double v = p->out[i];
    if (isnan(v)) v = p->defval;                   /* (1.6.3: NaN is the default) */
    if (v < p->minv) v = p->minv;
    if (v > p->maxv) v = p->maxv;
    p->out[i] = (float)v;
  }
  if (!p->arate) for (i = 1; i < Q; i++) p->out[i] = p->out[0];
}

/* ---- an FFT (radix 2, in place; inverse without the 1/n) ---- */

static void fft(double * re, double * im, int n, int inverse)
{
  int i, j, k, len;
  for (i = 1, j = 0; i < n; i++) {
    int bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) { double t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
  }
  for (len = 2; len <= n; len <<= 1) {
    double a = 2 * M_PI / len * (inverse ? 1 : -1), wr = cos(a), wi = sin(a);
    for (i = 0; i < n; i += len) {
      double cr = 1, ci = 0;
      for (k = 0; k < len / 2; k++) {
        double ur = re[i + k], ui = im[i + k];
        double vr = re[i + k + len / 2] * cr - im[i + k + len / 2] * ci;
        double vi = re[i + k + len / 2] * ci + im[i + k + len / 2] * cr;
        double t;
        re[i + k] = ur + vr; im[i + k] = ui + vi;
        re[i + k + len / 2] = ur - vr; im[i + k + len / 2] = ui - vi;
        t = cr * wr - ci * wi; ci = cr * wi + ci * wr; cr = t;
      }
    }
  }
}

/* ---- PeriodicWave (1.27): a waveform's tables, band-limited, one a
   third of an octave (the harmonics under the Nyquist frequency at that
   pitch); normalized by the whole waveform's peak unless asked not ---- */

#define WAVE_N 4096
#define WAVE_RANGES 36

struct wave {
  float * tab[WAVE_RANGES];
  int nh[WAVE_RANGES];
  int ntab;
};

static struct wave builtin[4];

/* a table of the coefficients' first nh harmonics, times scale */
static float * wave_table(const double * a, const double * b, int ncoef, int nh, double scale)
{
  static double re[WAVE_N], im[WAVE_N];
  float * t = malloc(WAVE_N * sizeof (float));
  int k;
  if (!t) return NULL;
  memset(re, 0, sizeof re);
  memset(im, 0, sizeof im);
  for (k = 1; k <= nh && k < ncoef && k < WAVE_N / 2; k++) {
    re[k] = a[k]; im[k] = -b[k];
    re[WAVE_N - k] = a[k]; im[WAVE_N - k] = b[k];
  }
  fft(re, im, WAVE_N, 1);
  for (k = 0; k < WAVE_N; k++) t[k] = (float)(0.5 * re[k] * scale);
  return t;
}

static void wave_free(struct wave * w)
{
  int i;
  for (i = 0; i < w->ntab; i++) free(w->tab[i]);
  w->ntab = 0;
}

static int wave_make(struct wave * w, const double * a, const double * b, int ncoef, int normalize)
{
  double scale = 1;
  int r, nh = WAVE_N / 2;
  if (normalize) {
    float * full = wave_table(a, b, ncoef, WAVE_N / 2, 1);
    double peak = 0;
    int i;
    if (!full) return -1;
    for (i = 0; i < WAVE_N; i++) if (fabs(full[i]) > peak) peak = fabs(full[i]);
    free(full);
    if (peak > 0) scale = 1 / peak;
  }
  w->ntab = 0;
  for (r = 0; r < WAVE_RANGES && nh >= 1; r++) {
    if (!(w->tab[r] = wave_table(a, b, ncoef, nh, scale))) { wave_free(w); return -1; }
    w->nh[r] = nh;
    w->ntab++;
    nh = (int)floor(nh / pow(2, 1.0 / 3));
  }
  return 0;
}

static const struct wave * builtin_wave(int type)
{
  struct wave * w = &builtin[type];
  if (!w->ntab) {
    static double a[WAVE_N / 2], b[WAVE_N / 2];
    int n;
    for (n = 1; n < WAVE_N / 2; n++) {
      a[n] = 0;
      switch (type) {
      case OSC_SINE: b[n] = n == 1; break;
      case OSC_SQUARE: b[n] = 2.0 / (n * M_PI) * (1 - ((n & 1) ? -1 : 1)); break;
      case OSC_SAW: b[n] = ((n & 1) ? 2.0 : -2.0) / (n * M_PI); break;
      default: b[n] = 8 * sin(n * M_PI / 2) / ((M_PI * n) * (M_PI * n)); break;
      }
    }
    wave_make(w, a, b, WAVE_N / 2, 1);
  }
  return w;
}

/* a waveform's sample at phase ph (0 to 1), for a pitch of f Hz at rate */
static float wave_at(const struct wave * w, double ph, double f, double rate)
{
  double maxh = fabs(f) > 0 ? rate / 2 / fabs(f) : WAVE_N / 2, x, frac;
  int r = 0, i;
  const float * t;
  if (w->ntab == 0) return 0;
  while (r < w->ntab - 1 && w->nh[r] > maxh) r++;
  if (w->nh[r] > maxh) return 0;                   /* above the Nyquist frequency */
  t = w->tab[r];
  x = ph * WAVE_N;
  i = (int)x;
  frac = x - i;
  i &= WAVE_N - 1;
  return (float)(t[i] + (t[(i + 1) & (WAVE_N - 1)] - t[i]) * frac);
}

/* ---- processing ---- */

static void ended(struct node * n)
{
  struct ctx * c = n->ctx;
  if (n->finished) return;
  n->finished = 1;
  n->playing = 0;
  if (c->nended == c->capended) {
    int cap = c->capended ? 2 * c->capended : 16;
    int * e = realloc(c->ended, (size_t)cap * sizeof *e);
    if (!e) return;
    c->ended = e;
    c->capended = cap;
  }
  c->ended[c->nended++] = n->o.id;
}

/* a scheduled source's frames of this quantum that play (1.10: from its
   start's frame to its stop's); 0 if none */
static int playing_frames(struct node * n, unsigned char * on)
{
  double end = FRAME_TIME(n->ctx, Q);
  int i, any = 0;
  for (i = 0; i < Q; i++) {
    double t = FRAME_TIME(n->ctx, i);
    on[i] = n->scheduled && t >= n->start && t < n->stop;
    any |= on[i];
  }
  /* (ended once its last frame is rendered: the quantum its stop is in) */
  if (n->scheduled && !n->finished && n->stop <= end) ended(n);
  return any;
}

static void process_osc(struct node * n)
{
  unsigned char on[Q];
  float * o;
  const struct wave * w = n->osc_type == OSC_CUSTOM ? n->cwave : builtin_wave(n->osc_type);
  int i, any;
  out_silence(&n->out[0], 1);
  any = playing_frames(n, on);
  param_compute(n, n->param[0]);
  param_compute(n, n->param[1]);
  if (!any || !w) return;
  o = n->out[0].buf;
  for (i = 0; i < Q; i++) {
    double f;
    if (!on[i]) continue;
    f = n->param[0]->out[i] * pow(2, n->param[1]->out[i] / 1200.0);
    if (!(fabs(f) < n->ctx->rate / 2)) o[i] = 0;    /* (at Nyquist's or above: silent) */
    else if (n->osc_type == OSC_SINE) o[i] = (float)sin(2 * M_PI * n->phase);
    else o[i] = wave_at(w, n->phase, f, n->ctx->rate);
    if (isfinite(f)) { n->phase += f / n->ctx->rate; n->phase -= floor(n->phase); }
  }
}

static void process_const(struct node * n)
{
  unsigned char on[Q];
  int i;
  out_silence(&n->out[0], 1);
  playing_frames(n, on);
  param_compute(n, n->param[0]);
  for (i = 0; i < Q; i++) if (on[i]) n->out[0].buf[i] = n->param[0]->out[i];
}

static void process_gain(struct node * n)
{
  struct input * in = &n->in[0];
  int c, i;
  input_mix(n, in, n->count, n->mode, n->interp);
  param_compute(n, n->param[0]);
  out_size(&n->out[0], in->ch);
  for (c = 0; c < in->ch; c++)
    for (i = 0; i < Q; i++) n->out[0].buf[c * Q + i] = in->bus[c * Q + i] * n->param[0]->out[i];
}

/* AudioBufferSourceNode (1.9.5, "Playback of AudioBuffer Contents"): the
   specification's algorithm, its playhead counted in the buffer's frames
   (a rate of 0.5 an exact half frame a frame); a place between frames
   linearly interpolated, the frame after the loop's end its start's */
static float buf_sample(const struct node * n, int c, double x, double loop_s, double loop_e)
{
  const struct pcm * p = n->pcm;
  double frac;
  long k = (long)floor(x), k1;
  float a, b;
  if (k < 0 || k >= p->len) return 0;
  frac = x - k;
  a = p->ch[c][k];
  if (frac == 0) return a;
  k1 = k + 1;
  if (n->entered_loop && n->loop && (double)k1 >= loop_e) k1 = (long)ceil(loop_s);
  if (k1 >= 0 && k1 < p->len) b = p->ch[c][k1];
  /* (past the last frame, before the buffer's end: extrapolated from the
     last two, WPT's buffer-resampling) */
  else if (k1 == p->len) b = k > 0 ? 2 * a - p->ch[c][k - 1] : a;
  else b = 0;
  return (float)(a + (b - a) * frac);
}

static void process_bufsrc(struct node * n)
{
  struct ctx * cx = n->ctx;
  double t, step, len = 0, prate = 1;
  double loop_s = 0, loop_e = 0, offset;
  int nch = n->pcm ? n->pcm->nch : 1, i, c;
  float * o;
  param_compute(n, n->param[0]);
  param_compute(n, n->param[1]);
  /* (a source not playing has one channel of silence: 1.5.4) */
  out_silence(&n->out[0], n->scheduled && !n->finished && n->pcm && FRAME_TIME(cx, Q) > n->start ? nch : 1);
  if (!n->scheduled || n->finished) return;
  if (!n->pcm) { ended(n); return; }               /* (no buffer: ended at once) */
  /* (the frames of the buffer a frame of the context moves the playhead) */
  step = n->param[0]->out[0] * pow(2, n->param[1]->out[0] / 1200.0);
  if (n->pcm) {
    prate = n->pcm->rate;
    len = (double)n->pcm->len;
    step *= prate / cx->rate;
    if (n->loop) {
      /* (a loopStart before 0 is 0's, as WPT's playbackrate-negative
         expects and the engines do) */
      double ls = n->loop_start > 0 ? n->loop_start : 0;
      if (n->loop_end > 0 && ls < n->loop_end) {
        loop_s = ls * prate;
        loop_e = n->loop_end * prate < len ? n->loop_end * prate : len;
      }
      else { loop_s = 0; loop_e = len; }
    }
    else n->entered_loop = 0;
  }
  offset = n->offset * prate;
  o = n->out[0].buf;
  for (i = 0; i < Q; i++) {
    double stop;
    t = FRAME_TIME(cx, i);
    stop = n->pcm ? n->stop : t;
    if (t < n->start || t >= stop || n->elapsed >= n->duration * prate) continue;
    if (!n->started_play) {
      if (offset > len) offset = len;              /* (clamped to the buffer) */
      if (n->loop && step >= 0 && offset >= loop_e) offset = loop_e;
      if (step < 0 && n->loop && offset < loop_s) offset = loop_s;
      /* sub-sample accurate: the playhead where the start time would
         have put it at this frame */
      n->buffer_time = offset + (t - n->start) * cx->rate * step;
      /* (and the grain's duration counted from the start time: WPT's
         sub-sample-scheduling) */
      n->elapsed = fabs((t - n->start) * cx->rate * step);
      if (n->elapsed >= n->duration * prate) continue;
      n->started_play = 1;
      n->playing = 1;
    }
    if (n->loop) {
      if (!n->entered_loop) {
        if (offset < loop_e && n->buffer_time >= loop_s) n->entered_loop = 1;
        if (offset >= loop_e && n->buffer_time < loop_e) n->entered_loop = 1;
      }
      if (n->entered_loop && loop_e > loop_s) {
        while (n->buffer_time >= loop_e) n->buffer_time -= loop_e - loop_s;
        while (n->buffer_time < loop_s) n->buffer_time += loop_e - loop_s;
      }
    }
    if (n->buffer_time >= 0 && n->buffer_time < len)
      for (c = 0; c < nch; c++) o[c * Q + i] = buf_sample(n, c, n->buffer_time, loop_s, loop_e);
    n->buffer_time += step;
    n->elapsed += fabs(step);
  }
  /* the end: its stop passed, its duration played, or (not looping) the
     buffer's end gone past */
  t = FRAME_TIME(cx, Q);
  if (t >= n->stop || n->elapsed >= n->duration * prate
      || (n->started_play && !n->loop && (n->buffer_time >= len || n->buffer_time < 0)))
    if (t > n->start) ended(n);
}

/* StereoPannerNode (1.31.1): equal-power */
static void process_stereo(struct node * n)
{
  struct input * in = &n->in[0];
  float * l, * r;
  int i;
  input_mix(n, in, n->count, n->mode, n->interp);
  param_compute(n, n->param[0]);
  out_silence(&n->out[0], 2);
  l = n->out[0].buf;
  r = l + Q;
  for (i = 0; i < Q; i++) {
    double pan = n->param[0]->out[i], x, gl, gr;
    if (in->ch == 1) {
      x = (pan + 1) / 2;
      gl = cos(x * M_PI / 2); gr = sin(x * M_PI / 2);
      l[i] = (float)(in->bus[i] * gl); r[i] = (float)(in->bus[i] * gr);
    }
    else {
      float il = in->bus[i], ir = in->bus[Q + i];
      x = pan <= 0 ? pan + 1 : pan;
      gl = cos(x * M_PI / 2); gr = sin(x * M_PI / 2);
      if (pan <= 0) { l[i] = (float)(il + ir * gl); r[i] = (float)(ir * gr); }
      else { l[i] = (float)(il * gl); r[i] = (float)(ir + il * gr); }
    }
  }
}

/* DelayNode (1.18): a line of max_delay (and a quantum), read linearly
   interpolated; read before its input is pulled when its delay is at
   least a quantum (so that a cycle through it sees this quantum's
   output), else after */
static void delay_read(struct node * n)
{
  double pos[Q];
  int c, i, ch = 0;
  long long cur = n->line_total / Q;
  /* the places read (in frames written, from the first), and the most
     channels written there: the output's (1.18: the delayed input's) */
  for (i = 0; i < Q; i++) {
    double d = n->param[0]->out[i] * n->ctx->rate, p;
    long long k;
    int j;
    if (d < 0) d = 0;
    if (n->in_cycle && d < Q) d = Q;  /* (in a cycle: a quantum at least, 1.18) */
    pos[i] = p = (double)(n->line_total + i) - d;
    k = (long long)floor(p);
    for (j = 0; j < 2; j++, k++) {
      long long b = k < 0 ? -1 : k / Q;
      if (b < 0 || b > cur || b <= cur - n->line_nb || !n->line_chs) continue;
      if (n->line_chs[b % n->line_nb] > ch) ch = n->line_chs[b % n->line_nb];
    }
  }
  out_silence(&n->out[0], ch > 0 ? ch : 1);
  if (!n->line) return;
  for (c = 0; c < ch && c < n->line_ch; c++)
    for (i = 0; i < Q; i++) {
      double p = pos[i], frac;
      long long k = (long long)floor(p);
      long at;
      float a, b;
      const float * line = n->line + (size_t)c * n->line_len;
      frac = p - (double)k;
      if (k < 0) { n->out[0].buf[c * Q + i] = 0; continue; }
      at = (long)(k % n->line_len);
      a = line[at];
      b = line[(at + 1) % n->line_len];
      n->out[0].buf[c * Q + i] = (float)(a + (b - a) * frac);
    }
}

static void delay_write(struct node * n, const struct input * in)
{
  int c, i;
  if (!n->line_chs) {
    n->line_nb = n->line_len / Q + 3;
    if (!(n->line_chs = calloc((size_t)n->line_nb, 1))) return;
  }
  n->line_chs[(n->line_total / Q) % n->line_nb] = (unsigned char)(in->ch < 255 ? in->ch : 255);
  if (in->ch > n->line_ch) {
    float * line = realloc(n->line, (size_t)in->ch * n->line_len * sizeof (float));
    if (!line) return;
    memset(line + (size_t)n->line_ch * n->line_len, 0, (size_t)(in->ch - n->line_ch) * n->line_len * sizeof (float));
    n->line = line;
    n->line_ch = in->ch;
  }
  for (c = 0; c < n->line_ch; c++)
    for (i = 0; i < Q; i++)
      n->line[(size_t)c * n->line_len + (long)((n->line_total + i) % n->line_len)] = c < in->ch ? in->bus[c * Q + i] : 0;
}

static void process_delay(struct node * n, int * early)
{
  struct input * in = &n->in[0];
  int i, read_first = 1;
  param_compute(n, n->param[0]);
  /* (in a cycle, a quantum at least: delay_read) */
  if (!n->in_cycle) for (i = 0; i < Q; i++) if (n->param[0]->out[i] * n->ctx->rate < Q) { read_first = 0; break; }
  if (read_first) {
    /* its output this quantum's now; its input written once the quantum
       is rendered (render_quantum: a cycle through it has then computed
       what it feeds back) */
    delay_read(n);
    *early = 1;
    n->write_pending = 1;
    return;
  }
  else {
    input_mix(n, in, n->count, n->mode, n->interp);
    delay_write(n, in);
    /* (the frames written are read at this quantum's places) */
    delay_read(n);
  }
  n->line_total += Q;
}

/* a delay read first: its input now, written (render_quantum) */
static void delay_finish(struct node * n)
{
  struct input * in = &n->in[0];
  n->write_pending = 0;
  input_mix(n, in, n->count, n->mode, n->interp);
  delay_write(n, in);
  n->line_total += Q;
}

static void process_merger(struct node * n)
{
  int k;
  out_silence(&n->out[0], n->nin);
  for (k = 0; k < n->nin; k++) {
    input_mix(n, &n->in[k], 1, MODE_EXPLICIT, MIX_SPEAKERS);
    memcpy(n->out[0].buf + k * Q, n->in[k].bus, Q * sizeof (float));
  }
}

static void process_splitter(struct node * n)
{
  int k;
  input_mix(n, &n->in[0], n->nout, MODE_EXPLICIT, MIX_DISCRETE);
  for (k = 0; k < n->nout; k++) {
    out_silence(&n->out[k], 1);
    if (k < n->in[0].ch) memcpy(n->out[k].buf, n->in[0].bus + k * Q, Q * sizeof (float));
  }
}

static void process_dest(struct node * n)
{
  input_mix(n, &n->in[0], n->count, MODE_EXPLICIT, n->interp);
  out_size(&n->out[0], n->in[0].ch);
  memcpy(n->out[0].buf, n->in[0].bus, (size_t)n->in[0].ch * Q * sizeof (float));
}

/* BiquadFilterNode (1.13.1): the Audio EQ Cookbook's coefficients, as
   the specification gives them, at a frequency normalized to Nyquist's
   (0 to 1), its edges (0, 1, a Q of 0) the filters' limits there;
   normalized by a0: b0 b1 b2 a1 a2 */
enum { BQ_LOWPASS, BQ_HIGHPASS, BQ_BANDPASS, BQ_LOWSHELF, BQ_HIGHSHELF, BQ_PEAKING, BQ_NOTCH, BQ_ALLPASS };

static void bq_set(double * c, double b0, double b1, double b2, double a0, double a1, double a2)
{
  c[0] = b0 / a0; c[1] = b1 / a0; c[2] = b2 / a0; c[3] = a1 / a0; c[4] = a2 / a0;
}

static void bq_coef(int type, double f, double q, double gain, double * c)
{
  double A = pow(10, gain / 40), w0 = M_PI * f, k = cos(w0), alpha;
  if (f < 0) f = 0;
  if (f > 1) f = 1;
  switch (type) {
  case BQ_LOWPASS:
    if (f == 1) { bq_set(c, 1, 0, 0, 1, 0, 0); break; }
    alpha = sin(w0) / (2 * pow(10, q / 20));
    bq_set(c, (1 - k) / 2, 1 - k, (1 - k) / 2, 1 + alpha, -2 * k, 1 - alpha);
    break;
  case BQ_HIGHPASS:
    if (f == 1) { bq_set(c, 0, 0, 0, 1, 0, 0); break; }
    if (f == 0) { bq_set(c, 1, 0, 0, 1, 0, 0); break; }
    alpha = sin(w0) / (2 * pow(10, q / 20));
    bq_set(c, (1 + k) / 2, -(1 + k), (1 + k) / 2, 1 + alpha, -2 * k, 1 - alpha);
    break;
  case BQ_BANDPASS:
    if (f > 0 && f < 1) {
      if (q > 0) { alpha = sin(w0) / (2 * q); bq_set(c, alpha, 0, -alpha, 1 + alpha, -2 * k, 1 - alpha); }
      else bq_set(c, 1, 0, 0, 1, 0, 0);
    }
    else bq_set(c, 0, 0, 0, 1, 0, 0);
    break;
  case BQ_LOWSHELF:
    if (f == 1) bq_set(c, A * A, 0, 0, 1, 0, 0);
    else if (f == 0) bq_set(c, 1, 0, 0, 1, 0, 0);
    else {
      double k2;
      alpha = 0.5 * sin(w0) * sqrt((A + 1 / A) * (1 / 1.0 - 1) + 2);
      k2 = 2 * sqrt(A) * alpha;
      bq_set(c, A * ((A + 1) - (A - 1) * k + k2), 2 * A * ((A - 1) - (A + 1) * k), A * ((A + 1) - (A - 1) * k - k2),
             (A + 1) + (A - 1) * k + k2, -2 * ((A - 1) + (A + 1) * k), (A + 1) + (A - 1) * k - k2);
    }
    break;
  case BQ_HIGHSHELF:
    if (f == 1) bq_set(c, 1, 0, 0, 1, 0, 0);
    else if (f > 0) {
      double k2;
      alpha = 0.5 * sin(w0) * sqrt((A + 1 / A) * (1 / 1.0 - 1) + 2);
      k2 = 2 * sqrt(A) * alpha;
      bq_set(c, A * ((A + 1) + (A - 1) * k + k2), -2 * A * ((A - 1) + (A + 1) * k), A * ((A + 1) + (A - 1) * k - k2),
             (A + 1) - (A - 1) * k + k2, 2 * ((A - 1) - (A + 1) * k), (A + 1) - (A - 1) * k - k2);
    }
    else bq_set(c, A * A, 0, 0, 1, 0, 0);
    break;
  case BQ_PEAKING:
    if (f > 0 && f < 1) {
      if (q > 0) { alpha = sin(w0) / (2 * q); bq_set(c, 1 + alpha * A, -2 * k, 1 - alpha * A, 1 + alpha / A, -2 * k, 1 - alpha / A); }
      else bq_set(c, A * A, 0, 0, 1, 0, 0);
    }
    else bq_set(c, 1, 0, 0, 1, 0, 0);
    break;
  case BQ_NOTCH:
    if (f > 0 && f < 1) {
      if (q > 0) { alpha = sin(w0) / (2 * q); bq_set(c, 1, -2 * k, 1, 1 + alpha, -2 * k, 1 - alpha); }
      else bq_set(c, 0, 0, 0, 1, 0, 0);
    }
    else bq_set(c, 1, 0, 0, 1, 0, 0);
    break;
  default:                                         /* allpass */
    if (f > 0 && f < 1) {
      if (q > 0) { alpha = sin(w0) / (2 * q); bq_set(c, 1 - alpha, -2 * k, 1 + alpha, 1 + alpha, -2 * k, 1 - alpha); }
      else bq_set(c, -1, 0, 0, 1, 0, 0);
    }
    else bq_set(c, 1, 0, 0, 1, 0, 0);
    break;
  }
}

static int param_moves(const struct param * p) { return p->nev > 0 || p->in.n > 0; }

static void process_biquad(struct node * n)
{
  struct input * in = &n->in[0];
  double nyq = n->ctx->rate / 2, c[5] = { 0, 0, 0, 0, 0 };
  int i, ch, per_frame, k;
  input_mix(n, in, n->count, n->mode, n->interp);
  for (k = 0; k < 4; k++) param_compute(n, n->param[k]);
  out_size(&n->out[0], in->ch);
  if (in->ch > n->bq_ch) {
    double (*bq)[4] = realloc(n->bq, (size_t)in->ch * sizeof *bq);
    if (!bq) { out_silence(&n->out[0], in->ch); return; }
    memset(bq + n->bq_ch, 0, (size_t)(in->ch - n->bq_ch) * sizeof *bq);
    n->bq = bq;
    n->bq_ch = in->ch;
  }
  per_frame = param_moves(n->param[0]) || param_moves(n->param[1]) || param_moves(n->param[2]) || param_moves(n->param[3]);
  for (i = 0; i < Q; i++) {
    if (i == 0 || per_frame) {
      double f = n->param[0]->out[i] * pow(2, n->param[1]->out[i] / 1200.0) / nyq;
      bq_coef(n->filter_type, f, n->param[2]->out[i], n->param[3]->out[i], c);
    }
    for (ch = 0; ch < in->ch; ch++) {
      double * s = n->bq[ch], x = in->bus[ch * Q + i];
      double y = c[0] * x + c[1] * s[0] + c[2] * s[1] - c[3] * s[2] - c[4] * s[3];
      s[1] = s[0]; s[0] = x; s[3] = s[2]; s[2] = y;
      n->out[0].buf[ch * Q + i] = (float)y;
    }
  }
}

/* AnalyserNode (1.11): its input passed on as it is, and kept (down-
   mixed to mono) for the script */
#define AN_MAX 32768

static void process_analyser(struct node * n)
{
  struct input * in = &n->in[0];
  float mono[Q];
  int i;
  input_mix(n, in, n->count, n->mode, n->interp);
  out_size(&n->out[0], in->ch);
  memcpy(n->out[0].buf, in->bus, (size_t)in->ch * Q * sizeof (float));
  if (!n->an_ring && !(n->an_ring = calloc(AN_MAX, sizeof (float)))) return;
  memset(mono, 0, sizeof mono);
  mix_into(mono, 1, in->bus, in->ch, MIX_SPEAKERS);
  for (i = 0; i < Q; i++) n->an_ring[(n->an_written + i) % AN_MAX] = mono[i];
  n->an_written += Q;
}

/* the last size frames */
static void an_frames(const struct node * n, float * x, int size)
{
  int i;
  for (i = 0; i < size; i++) {
    long long k = n->an_written - size + i;
    x[i] = k >= 0 && n->an_ring ? n->an_ring[k % AN_MAX] : 0;
  }
}

/* the spectrum in dB (1.11.4): a Blackman window, the FFT, |X[k]| / N,
   smoothed with the last; once a quantum */
static int an_spectrum(struct node * n, int size, double tau)
{
  static double re[AN_MAX], im[AN_MAX];
  static float x[AN_MAX];
  int k;
  if (n->an_db && n->an_quantum == n->ctx->quantum && n->an_size == size) return 0;
  if (n->an_size != size) {
    free(n->an_smooth); free(n->an_db);
    n->an_smooth = calloc((size_t)size / 2, sizeof (double));
    n->an_db = calloc((size_t)size / 2, sizeof (float));
    n->an_size = size;
    if (!n->an_smooth || !n->an_db) { n->an_size = 0; return -1; }
  }
  an_frames(n, x, size);
  for (k = 0; k < size; k++) {
    double w = 0.42 - 0.5 * cos(2 * M_PI * k / size) + 0.08 * cos(4 * M_PI * k / size);
    re[k] = x[k] * w;
    im[k] = 0;
  }
  fft(re, im, size, 0);
  for (k = 0; k < size / 2; k++) {
    double mag = sqrt(re[k] * re[k] + im[k] * im[k]) / size;
    double v = tau * n->an_smooth[k] + (1 - tau) * mag;
    if (!isfinite(v)) v = 0;
    n->an_smooth[k] = v;
    n->an_db[k] = (float)(20 * log10(v));
  }
  n->an_quantum = n->ctx->quantum;
  return 0;
}

/* WaveShaperNode (1.32): each sample through the curve, linearly
   interpolated across it (-1 to 1); no curve: as it is. (Oversampling
   not yet: as "none") */
/* a value through the curve (1.32.3) */
static double shape(const struct node * n, double x)
{
  double v = (n->ncurve - 1) / 2.0 * (x + 1), f;
  long k;
  if (!n->curve) return x;
  if (!(v > 0)) return n->curve[0];
  if (v >= n->ncurve - 1) return n->curve[n->ncurve - 1];
  k = (long)v; f = v - k;
  return n->curve[k] * (1 - f) + n->curve[k + 1] * f;
}

/* oversampling (1.32: "2x", "4x"): the input up-sampled (zeros between
   its frames, then a low-pass filter), shaped at that rate, low-passed
   again and down-sampled. The filters: windowed sincs (a Blackman
   window), cut off at 0.45 of the input's rate, OS_HALF * L taps a side */
#define OS_HALF 12
#define OS_TAPS(L) (2 * OS_HALF * (L) + 1)

static const double * os_filter(int L)
{
  static double h2[OS_TAPS(2)], h4[OS_TAPS(4)];
  static int made2, made4;
  double * h = L == 2 ? h2 : h4;
  int * made = L == 2 ? &made2 : &made4, T = OS_TAPS(L), j;
  if (!*made) {
    double fc = 0.45 / L;                          /* (cycles a frame, at L times the rate) */
    for (j = 0; j < T; j++) {
      double x = j - (T - 1) / 2.0, w = 0.42 - 0.5 * cos(2 * M_PI * j / (T - 1)) + 0.08 * cos(4 * M_PI * j / (T - 1));
      h[j] = (x == 0 ? 2 * fc : sin(2 * M_PI * fc * x) / (M_PI * x)) * w;
    }
    *made = 1;
  }
  return h;
}

static void process_shaper(struct node * n)
{
  struct input * in = &n->in[0];
  int c, i, L = n->curve ? n->oversample : 1;
  input_mix(n, in, n->count, n->mode, n->interp);
  out_size(&n->out[0], in->ch);
  if (L == 1) {
    for (c = 0; c < in->ch; c++)
      for (i = 0; i < Q; i++) n->out[0].buf[c * Q + i] = (float)shape(n, in->bus[c * Q + i]);
    return;
  }
  {
    const double * h = os_filter(L);
    int T = OS_TAPS(L), at = n->os_at, j, m;
    if (in->ch > n->os_ch) {                       /* (each channel: the two filters' rings) */
      double * past = realloc(n->os_past, (size_t)in->ch * 2 * T * sizeof (double));
      if (!past) { out_silence(&n->out[0], in->ch); return; }
      memset(past + (size_t)n->os_ch * 2 * T, 0, (size_t)(in->ch - n->os_ch) * 2 * T * sizeof (double));
      n->os_past = past;
      n->os_ch = in->ch;
    }
    for (c = 0; c < in->ch; c++) {
      double * up = n->os_past + (size_t)c * 2 * T, * down = up + T;
      int a = at;
      for (i = 0; i < Q; i++) {
        double y = 0;
        for (m = 0; m < L; m++) {
          double z = 0;
          /* up: the zero-stuffed input (L times its frames), filtered */
          up[a] = m == 0 ? L * (double)in->bus[c * Q + i] : 0;
          for (j = 0; j < T; j++) z += h[j] * up[(a - j + T) % T];
          /* shaped, then into the down filter's ring */
          down[a] = shape(n, z);
          if (m == 0)                              /* (the frame's own place: a whole latency) */
            for (j = 0; j < T; j++) y += h[j] * down[(a - j + T) % T];
          a = (a + 1) % T;
        }
        n->out[0].buf[c * Q + i] = (float)y;
      }
    }
    n->os_at = (at + Q * L) % T;
  }
}

/* IIRFilterNode (1.21): y[n] = sum b[k] x[n-k] - sum a[k] y[n-k] (k >= 1) */
static void process_iir(struct node * n)
{
  struct input * in = &n->in[0];
  int c, i, k;
  input_mix(n, in, n->count, n->mode, n->interp);
  out_size(&n->out[0], in->ch);
  if (in->ch > n->iir_ch) {
    double (*x)[20] = realloc(n->iir_x, (size_t)in->ch * sizeof *x);
    double (*y)[20] = x ? realloc(n->iir_y, (size_t)in->ch * sizeof *y) : NULL;
    if (x) n->iir_x = x;
    if (!x || !y) { out_silence(&n->out[0], in->ch); return; }
    n->iir_y = y;
    memset(n->iir_x + n->iir_ch, 0, (size_t)(in->ch - n->iir_ch) * sizeof *x);
    memset(n->iir_y + n->iir_ch, 0, (size_t)(in->ch - n->iir_ch) * sizeof *y);
    n->iir_ch = in->ch;
  }
  for (c = 0; c < in->ch; c++) {
    double * xs = n->iir_x[c], * ys = n->iir_y[c];
    for (i = 0; i < Q; i++) {
      double x = in->bus[c * Q + i], y = n->iir_b[0] * x;
      for (k = 1; k < n->iir_nb; k++) y += n->iir_b[k] * xs[k - 1];
      for (k = 1; k < n->iir_na; k++) y -= n->iir_a[k] * ys[k - 1];
      memmove(xs + 1, xs, 19 * sizeof *xs); xs[0] = x;
      memmove(ys + 1, ys, 19 * sizeof *ys); ys[0] = y;
      n->out[0].buf[c * Q + i] = (float)y;
    }
  }
}

/* ConvolverNode (1.19): the response cut into partitions of a quantum,
   each's spectrum (an FFT of two quanta) kept; each quantum's input's
   spectrum kept as long as the response, multiplied by theirs and
   summed (uniformly partitioned overlap-add): the output a quantum's
   inverse FFT, its second half the next quantum's to add. Its channels
   (1.19.5): a mono input and response, mono; else the input as stereo,
   and a response of 1 channel for both, 2 one each, 4 a matrix (L: in L
   by 0 and in R by 2; R: in L by 1 and in R by 3) */
#define CONV_N (2 * Q)
#define CONV_B (Q + 1)                  /* the bins kept (the rest mirror them) */

struct conv {
  int rch, parts;                       /* the response's channels, partitions */
  double * hre, * him;                  /* [rch][parts][CONV_B] */
  double * xre, * xim;                  /* [2][parts][CONV_B], a ring */
  int at;                               /* the ring's newest */
  int stereo_left;                      /* quanta a stereo input still sounds in */
  double over[2][Q];                    /* the overlap still to add */
};

static void conv_free(struct conv * v)
{
  if (!v) return;
  free(v->hre); free(v->him); free(v->xre); free(v->xim);
  free(v);
}

/* the response's spectra (scaled), or NULL */
static struct conv * conv_new(const struct pcm * h, double scale)
{
  struct conv * v = calloc(1, sizeof *v);
  double re[CONV_N], im[CONV_N];
  size_t cells;
  int c, p, k;
  if (!v) return NULL;
  v->rch = h->nch;
  v->parts = (int)((h->len + Q - 1) / Q);
  if (v->parts < 1) v->parts = 1;
  cells = (size_t)v->parts * CONV_B;
  v->hre = calloc(cells * v->rch, sizeof (double));
  v->him = calloc(cells * v->rch, sizeof (double));
  v->xre = calloc(cells * 2, sizeof (double));
  v->xim = calloc(cells * 2, sizeof (double));
  if (!v->hre || !v->him || !v->xre || !v->xim) { conv_free(v); return NULL; }
  for (c = 0; c < v->rch; c++)
    for (p = 0; p < v->parts; p++) {
      for (k = 0; k < CONV_N; k++) {
        long at = (long)p * Q + k;
        re[k] = k < Q && at < h->len ? h->ch[c][at] * scale : 0;
        im[k] = 0;
      }
      fft(re, im, CONV_N, 0);
      memcpy(v->hre + ((size_t)c * v->parts + p) * CONV_B, re, CONV_B * sizeof (double));
      memcpy(v->him + ((size_t)c * v->parts + p) * CONV_B, im, CONV_B * sizeof (double));
    }
  return v;
}

/* 1.19's normalization: the response's RMS power, calibrated */
static double conv_scale(const struct pcm * h)
{
  double power = 0;
  long j;
  int c;
  for (c = 0; c < h->nch; c++)
    for (j = 0; j < h->len; j++) power += (double)h->ch[c][j] * h->ch[c][j];
  power = sqrt(power / ((double)h->nch * h->len));
  if (!isfinite(power) || power < 0.000125) power = 0.000125;
  return 1 / power * 0.00125 * (44100 / h->rate) * (h->nch == 4 ? 0.5 : 1);
}

/* the sum over the partitions of the inputs' spectra (channel xc) by the
   response's (channel hc), added into (yre, yim) */
static void conv_mac(const struct conv * v, int xc, int hc, double * yre, double * yim)
{
  int p, k;
  for (p = 0; p < v->parts; p++) {
    int slot = ((v->at - p) % v->parts + v->parts) % v->parts;
    const double * xr = v->xre + ((size_t)xc * v->parts + slot) * CONV_B, * xi = v->xim + ((size_t)xc * v->parts + slot) * CONV_B;
    const double * hr = v->hre + ((size_t)hc * v->parts + p) * CONV_B, * hi = v->him + ((size_t)hc * v->parts + p) * CONV_B;
    for (k = 0; k < CONV_B; k++) {
      yre[k] += xr[k] * hr[k] - xi[k] * hi[k];
      yim[k] += xr[k] * hi[k] + xi[k] * hr[k];
    }
  }
}

static void process_convolver(struct node * n)
{
  struct input * in = &n->in[0];
  struct conv * v = n->conv;
  int c, k, i, och;
  input_mix(n, in, n->count, n->mode, n->interp);
  if (!v) { out_silence(&n->out[0], 1); return; }
  /* this quantum's input spectra, a channel each: a mono input up-mixed
     as its interpretation says (speakers: both; discrete: left only).
     Both convolved always, so that the output is the convolution of the
     up-mixed input (linear: WPT's convolver-upmixing); mono while the
     input and the response are, and no stereo input sounds still */
  v->at = (v->at + 1) % v->parts;
  if (in->ch > 1) v->stereo_left = v->parts + 1;
  else if (v->stereo_left > 0) v->stereo_left--;
  for (c = 0; c < 2; c++) {
    double re[CONV_N], im[CONV_N];
    const float * x = in->bus + (size_t)(c < in->ch ? c : 0) * Q;
    int silent = c >= in->ch && n->interp == MIX_DISCRETE;
    for (k = 0; k < CONV_N; k++) { re[k] = k < Q && !silent ? x[k] : 0; im[k] = 0; }
    fft(re, im, CONV_N, 0);
    memcpy(v->xre + ((size_t)c * v->parts + v->at) * CONV_B, re, CONV_B * sizeof (double));
    memcpy(v->xim + ((size_t)c * v->parts + v->at) * CONV_B, im, CONV_B * sizeof (double));
  }
  och = in->ch == 1 && v->rch == 1 && v->stereo_left == 0 ? 1 : 2;
  out_silence(&n->out[0], och);
  for (c = 0; c < 2; c++) {
    double re[CONV_N], im[CONV_N];
    memset(re, 0, sizeof re); memset(im, 0, sizeof im);
    if (v->rch == 4) { conv_mac(v, 0, c, re, im); conv_mac(v, 1, 2 + c, re, im); }
    else conv_mac(v, c, v->rch == 2 ? c : 0, re, im);
    for (k = CONV_B; k < CONV_N; k++) { re[k] = re[CONV_N - k]; im[k] = -im[CONV_N - k]; }
    fft(re, im, CONV_N, 1);
    for (i = 0; i < Q; i++) {
      if (c < och) n->out[0].buf[c * Q + i] = (float)(re[i] / CONV_N + v->over[c][i]);
      v->over[c][i] = re[Q + i] / CONV_N;
    }
  }
}

/* PannerNode (1.28): the source's azimuth and elevation from the
   listener (1.28.4), equal-power panning (1.28.5; HRTF: the same), the
   distance (1.28.6) and cone (1.28.7) gains */
static double dot3(const double * a, const double * b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
static void cross3(const double * a, const double * b, double * c)
{
  c[0] = a[1] * b[2] - a[2] * b[1]; c[1] = a[2] * b[0] - a[0] * b[2]; c[2] = a[0] * b[1] - a[1] * b[0];
}
static int norm3(double * a)
{
  double l = sqrt(dot3(a, a));
  if (!(l > 0)) return 0;
  a[0] /= l; a[1] /= l; a[2] /= l;
  return 1;
}
static double clampd(double x, double a, double b) { return x < a ? a : x > b ? b : x; }

static double panner_azimuth(const double * src, const double * lpos, const double * fwd, const double * up)
{
  double sl[3] = { src[0] - lpos[0], src[1] - lpos[1], src[2] - lpos[2] }, right[3], f[3] = { fwd[0], fwd[1], fwd[2] }, u[3], proj[3];
  double upj, az, fb;
  if (!norm3(sl)) return 0;
  cross3(fwd, up, right);
  if (!norm3(right)) return 0;
  norm3(f);
  cross3(right, f, u);
  upj = dot3(sl, u);
  proj[0] = sl[0] - upj * u[0]; proj[1] = sl[1] - upj * u[1]; proj[2] = sl[2] - upj * u[2];
  if (!norm3(proj)) return 0;
  az = 180 * acos(clampd(dot3(proj, right), -1, 1)) / M_PI;
  fb = dot3(proj, f);
  if (fb < 0) az = 360 - az;
  if (az >= 0 && az <= 270) az = 90 - az; else az = 450 - az;
  return az;
}

static double panner_distance_gain(const struct node * n, double d)
{
  double ref = n->ref_dist, mx = n->max_dist, ro = n->rolloff;
  switch (n->dist_model) {
  case 0:                                          /* linear */
    if (mx == ref) return 1 - clampd(ro, 0, 1);
    d = clampd(d, ref < mx ? ref : mx, ref < mx ? mx : ref);
    return 1 - clampd(ro, 0, 1) * (d - ref) / (mx - ref);
  case 2:                                          /* exponential */
    if (ref == 0) return 0;
    return pow((d > ref ? d : ref) / ref, -ro);
  default:                                         /* inverse */
    if (ref == 0 && d == 0) return 1;
    return ref / (ref + ro * ((d > ref ? d : ref) - ref));
  }
}

static double panner_cone_gain(const struct node * n, const double * src, const double * orient, const double * lpos)
{
  double o[3] = { orient[0], orient[1], orient[2] }, sl[3] = { lpos[0] - src[0], lpos[1] - src[1], lpos[2] - src[2] };
  double ang, in, out;
  if ((n->cone_in == 360 && n->cone_out == 360) || !norm3(o)) return 1;
  if (!norm3(sl)) return 1;
  ang = fabs(180 * acos(clampd(dot3(sl, o), -1, 1)) / M_PI);
  in = fabs(n->cone_in) / 2; out = fabs(n->cone_out) / 2;
  if (ang <= in) return 1;
  if (ang >= out) return n->cone_gain;
  return (1 - (ang - in) / (out - in)) + n->cone_gain * (ang - in) / (out - in);
}

static void process_panner(struct node * n)
{
  struct input * in = &n->in[0];
  struct node * L = n->ctx->listener;
  float * l, * r;
  int i, k, per_frame = 0;
  input_mix(n, in, n->count, n->mode, n->interp);
  for (k = 0; k < 6; k++) { param_compute(n, n->param[k]); per_frame |= param_moves(n->param[k]); }
  if (L->done != n->ctx->quantum) {                /* (the listener's, once a quantum) */
    for (k = 0; k < 9; k++) param_compute(L, L->param[k]);
    L->done = n->ctx->quantum;
  }
  for (k = 0; k < 9; k++) per_frame |= param_moves(L->param[k]);
  out_silence(&n->out[0], 2);
  l = n->out[0].buf;
  r = l + Q;
  {
    double az = 0, gain = 1;
    for (i = 0; i < Q; i++) {
      double x, gl, gr;
      if (i == 0 || per_frame) {
        double src[3], ori[3], lp[3], fw[3], up[3], d[3];
        for (k = 0; k < 3; k++) {
          src[k] = n->param[k]->out[i]; ori[k] = n->param[3 + k]->out[i];
          lp[k] = L->param[k]->out[i]; fw[k] = L->param[3 + k]->out[i]; up[k] = L->param[6 + k]->out[i];
          d[k] = src[k] - lp[k];
        }
        az = panner_azimuth(src, lp, fw, up);
        gain = panner_distance_gain(n, sqrt(dot3(d, d))) * panner_cone_gain(n, src, ori, lp);
        az = clampd(az, -180, 180);
        if (az < -90) az = -180 - az; else if (az > 90) az = 180 - az;
      }
      if (in->ch == 1) {
        x = (az + 90) / 180;
        gl = cos(x * M_PI / 2); gr = sin(x * M_PI / 2);
        l[i] = (float)(in->bus[i] * gl * gain); r[i] = (float)(in->bus[i] * gr * gain);
      }
      else {
        float il = in->bus[i], ir = in->bus[Q + i];
        x = az <= 0 ? (az + 90) / 90 : az / 90;
        gl = cos(x * M_PI / 2); gr = sin(x * M_PI / 2);
        if (az <= 0) { l[i] = (float)((il + ir * gl) * gain); r[i] = (float)(ir * gr * gain); }
        else { l[i] = (float)(il * gl * gain); r[i] = (float)((ir + il * gr) * gain); }
      }
    }
  }
}

/* DynamicsCompressorNode (1.20): the compression curve (a knee from the
   threshold, then 1/ratio), a peak detector with attack and release (in
   dB), a look-ahead of 6 ms, the makeup gain (the full range's gain's
   inverse, to the 0.6) */
static double comp_curve_db(double x, double t, double knee, double ratio)
{
  if (x <= t) return x;
  if (knee > 0 && x < t + knee) {
    /* a soft knee: the slope from 1 down to 1/ratio across it */
    double d = x - t;
    return x + (1 / ratio - 1) * d * d / (2 * knee);
  }
  return t + (knee > 0 ? knee * (1 + 1 / ratio) / 2 : 0) + (x - t - knee) / ratio;
}

static void process_compressor(struct node * n)
{
  struct input * in = &n->in[0];
  double rate = n->ctx->rate, t, knee, ratio, attack, release, makeup;
  int c, i, k;
  input_mix(n, in, n->count, n->mode, n->interp);
  for (k = 0; k < 5; k++) param_compute(n, n->param[k]);
  t = n->param[0]->out[0]; knee = n->param[1]->out[0]; ratio = n->param[2]->out[0];
  attack = n->param[3]->out[0]; release = n->param[4]->out[0];
  makeup = pow(1 / pow(10, comp_curve_db(0, t, knee, ratio) / 20), 0.6);
  out_size(&n->out[0], in->ch);
  if (!n->look) {
    n->look_len = (long)(0.006 * rate) + 1;
    if (!(n->look = calloc((size_t)WA_MAXCH * n->look_len, sizeof (float)))) { out_silence(&n->out[0], in->ch); return; }
    n->look_ch = WA_MAXCH;
  }
  for (i = 0; i < Q; i++) {
    double peak = 0, want, coef, g;
    for (c = 0; c < in->ch; c++) { double x = fabs(in->bus[c * Q + i]); if (x > peak) peak = x; }
    /* the gain the curve wants for this peak, then towards it */
    want = peak > 1e-9 ? comp_curve_db(20 * log10(peak), t, knee, ratio) - 20 * log10(peak) : 0;
    coef = want < n->env_db ? (attack > 0 ? exp(-1 / (attack * rate)) : 0) : (release > 0 ? exp(-1 / (release * rate)) : 0);
    n->env_db = want + (n->env_db - want) * coef;
    g = pow(10, n->env_db / 20) * makeup;
    for (c = 0; c < in->ch; c++) {
      float * line = n->look + (size_t)c * n->look_len;
      float delayed = line[n->look_at];
      line[n->look_at] = in->bus[c * Q + i];
      n->out[0].buf[c * Q + i] = (float)(delayed * g);
    }
    n->look_at = (n->look_at + 1) % n->look_len;
  }
  n->reduction = n->env_db;
}

/* ---- a media session's feed (MediaElementAudioSourceNode) ---- */

struct wa_feed {
  short * buf;                          /* stereo frames, a ring of cap */
  unsigned int cap;
  long long wr, rd;                     /* frames written, taken (whole) */
  double frac;                          /* the place between rd and rd + 1 */
  int rate, paused, refs, node_gone;
};

static struct wa_feed * feed_new(void)
{
  struct wa_feed * f = calloc(1, sizeof *f);
  if (f) f->refs = 1;
  return f;
}

struct wa_feed * wa_feed_of(int node_id)
{
  struct obj * o;
  for (o = table[node_id % NHASH]; o; o = o->next)
    if (o->id == node_id && o->type == O_NODE) {
      struct node * n = (struct node *)o;
      if (n->kind != K_MEDIASRC || !n->feed) return NULL;
      n->feed->refs++;
      return n->feed;
    }
  return NULL;
}

void wa_feed_start(struct wa_feed * f, int rate)
{
  unsigned int cap = (unsigned int)rate / 2;        /* half a second */
  if (!f->buf || f->rate != rate) {
    free(f->buf);
    f->buf = calloc((size_t)cap * 2, sizeof (short));
    f->cap = f->buf ? cap : 0;
    f->rate = rate;
  }
  f->wr = f->rd = 0;                               /* (a ring opened again: from 0) */
  f->frac = 0;
}

unsigned int wa_feed_held(struct wa_feed * f) { return (unsigned int)(f->wr - f->rd); }

unsigned int wa_feed_room(struct wa_feed * f)
{
  if (f->node_gone) return f->cap ? f->cap : 4096;   /* (a sink that takes all) */
  return f->cap - wa_feed_held(f);
}

void wa_feed_write(struct wa_feed * f, const short * pcm, unsigned int n)
{
  unsigned int i;
  if (f->node_gone || !f->buf) { f->wr += n; f->rd = f->wr; return; }
  if (n > f->cap - wa_feed_held(f)) n = f->cap - wa_feed_held(f);
  for (i = 0; i < n; i++) {
    unsigned int k = (unsigned int)((f->wr + i) % f->cap);
    f->buf[2 * k] = pcm[2 * i];
    f->buf[2 * k + 1] = pcm[2 * i + 1];
  }
  f->wr += n;
}

long long wa_feed_consumed(struct wa_feed * f) { return f->rd; }
void wa_feed_pause(struct wa_feed * f, int paused) { f->paused = paused; }

void wa_feed_release(struct wa_feed * f)
{
  if (!f || --f->refs > 0) return;
  free(f->buf);
  free(f);
}

/* ---- the microphone (Media Capture and Streams' audio, a
   MediaStreamAudioSourceNode's: Web Audio 1.24): mediad records it from
   soundd (one program at a time: mediad, for every page) while a node
   hears it, each node's feed given what it records; the recording ends
   with the last node ---- */

#define MIC_RATE 48000
#define MIC_MAX 32
static pthread_mutex_t mic_lock = PTHREAD_MUTEX_INITIALIZER;
static struct wa_feed * mic_feeds[MIC_MAX];
static int mic_who[MIC_MAX], mic_user[MIC_MAX];   /* (whose page each is: its program, mynos_roomUser of it) */
static int mic_users, mic_running;
/* who is at the screen (mynos_atScreen): the others' nodes hear nothing meanwhile,
   and with nobody else hearing, the microphone is off */
static int mic_at = -2, mic_asks;
void wa_mic_for(int who) { mic_asks = who; }

/* (under mic_lock) */
static int mic_heard(void)
{
  int i;
  for (i = 0; i < MIC_MAX; i++) if (mic_feeds[i] && !mynos_isAway(mic_user[i], mic_at)) return 1;
  return 0;
}

/* the calls' rings (rtcd's, rtc_ring.h): a peer connection's microphone
   out, its remote track in; changed under the requests' lock and
   mic_lock, read by the graph (the requests' lock) and the microphone's
   thread (mic_lock) */
#define RTC_MAX 64
struct node;
/* (fed: the MediaStreamAudioDestinationNode that writes the ring's out,
   the microphone not; webrtc.js: rtc.feed) */
static struct { double token; struct rtc_ring * ring; struct node * fed; } rtc_rings[RTC_MAX];

/* (whether a call wants the microphone's sound: none fed by a node) */
static int rtc_wanting(void)
{
  int i;
  for (i = 0; i < RTC_MAX; i++)
    if (rtc_rings[i].ring && !rtc_rings[i].fed && __atomic_load_n(&rtc_rings[i].ring->want_mic, __ATOMIC_ACQUIRE)) return 1;
  return 0;
}

static struct rtc_ring * rtc_ring_of(double token)
{
  int i;
  for (i = 0; i < RTC_MAX; i++) if (rtc_rings[i].ring && rtc_rings[i].token == token) return rtc_rings[i].ring;
  return NULL;
}

static void * mic_thread(void * arg)
{
  static short pcm[2 * MIC_RATE / 50];             /* 20 ms */
  int rec = -1, i;
  char why[96];
  (void)arg;
  for (;;) {
    int n, lost;
    pthread_mutex_lock(&mic_lock);
    if (!mic_heard() && !rtc_wanting()) {
      mic_running = 0;
      pthread_mutex_unlock(&mic_lock);
      if (rec >= 0) { mynos_sound_stop(rec); mynos_log("mediad: the microphone off\n"); }
      return NULL;
    }
    pthread_mutex_unlock(&mic_lock);
    if (rec < 0 && (rec = mynos_sound_record(MIC_RATE, why, sizeof why)) < 0) {
      /* (no microphone, or another program records: its nodes silent; tried
         again in a second) */
      static int told;
      if (!told) { told = 1; mynos_log("mediad: the microphone: %s\n", why); }
      mynos_sleep(1000000);
      continue;
    }
    {
      static int on_told = -1;
      if (on_told != rec) { on_told = rec; mynos_log("mediad: recording from the microphone (soundd's %d)\n", rec); }
    }
    n = mynos_sound_read(rec, pcm, MIC_RATE / 50, &lost);
    if (n < 0) { rec = -1; continue; }             /* (ended: its source unplugged) */
    pthread_mutex_lock(&mic_lock);
    for (i = 0; i < MIC_MAX; i++)
      if (mic_feeds[i] && !mynos_isAway(mic_user[i], mic_at) && wa_feed_room(mic_feeds[i]) >= (unsigned int)n) wa_feed_write(mic_feeds[i], pcm, (unsigned int)n);
    /* (and the calls that send it: mono) */
    for (i = 0; i < RTC_MAX; i++)
      if (rtc_rings[i].ring && !rtc_rings[i].fed && __atomic_load_n(&rtc_rings[i].ring->want_mic, __ATOMIC_ACQUIRE)) {
        static int16_t mono[MIC_RATE / 50];
        int k;
        for (k = 0; k < n && k < MIC_RATE / 50; k++) mono[k] = (int16_t)((pcm[2 * k] + pcm[2 * k + 1]) / 2);
        rtc_write(&rtc_rings[i].ring->out, mono, (uint32_t)k);
      }
    pthread_mutex_unlock(&mic_lock);
  }
}

static void mic_start(void)
{
  pthread_t t;
  if ((mic_heard() || rtc_wanting()) && !mic_running) {
    mic_running = 1;
    if (pthread_create(&t, NULL, mic_thread, NULL) == 0) pthread_detach(t);
    else mic_running = 0;
  }
}

int wa_mic_used(void) { return mic_users > 0; }

/* (and who may hear from anywhere: given or taken meanwhile) */
void wa_mic_at(int at)
{
  int i;
  pthread_mutex_lock(&mic_lock);
  if (at != -2) mic_at = at;
  for (i = 0; i < MIC_MAX; i++) if (mic_feeds[i]) mic_user[i] = mynos_roomUser(mic_who[i]);
  mic_start();
  pthread_mutex_unlock(&mic_lock);
}

int wa_rtc_attach(double token, void * mem, unsigned long size)
{
  struct rtc_ring * r = mem;
  int i;
  if (size < sizeof *r || r->magic != RTC_RING_MAGIC || rtc_ring_of(token)) return -1;
  pthread_mutex_lock(&mic_lock);
  for (i = 0; i < RTC_MAX && rtc_rings[i].ring; i++) ;
  if (i < RTC_MAX) { rtc_rings[i].token = token; rtc_rings[i].ring = r; rtc_rings[i].fed = NULL; }
  pthread_mutex_unlock(&mic_lock);
  return i < RTC_MAX ? 0 : -1;
}

void wa_rtc_detach(double token)
{
  int i;
  pthread_mutex_lock(&mic_lock);
  for (i = 0; i < RTC_MAX; i++) if (rtc_rings[i].ring && rtc_rings[i].token == token) { rtc_rings[i].ring = NULL; rtc_rings[i].fed = NULL; }
  pthread_mutex_unlock(&mic_lock);
}

/* a ring's out written by node n (on), or by the microphone again (the
   requests' lock held) */
static int rtc_feed(struct node * n, double token, int on)
{
  int i, found = 0;
  pthread_mutex_lock(&mic_lock);
  for (i = 0; i < RTC_MAX; i++)
    if (rtc_rings[i].ring && rtc_rings[i].token == token) {
      found = 1;
      if (on) rtc_rings[i].fed = n;
      else if (rtc_rings[i].fed == n) rtc_rings[i].fed = NULL;
    }
  pthread_mutex_unlock(&mic_lock);
  return found ? 0 : -1;
}

/* (a node gone: the rings it wrote, silent until another feeds them) */
static void rtc_unfeed(struct node * n)
{
  int i;
  pthread_mutex_lock(&mic_lock);
  for (i = 0; i < RTC_MAX; i++) if (rtc_rings[i].fed == n) rtc_rings[i].fed = NULL;
  pthread_mutex_unlock(&mic_lock);
}

void wa_rtc_mic(void)
{
  pthread_mutex_lock(&mic_lock);
  mic_start();
  pthread_mutex_unlock(&mic_lock);
}

static void mic_attach(struct wa_feed * f)
{
  int i, user = mynos_roomUser(mic_asks), at = mynos_atScreen();
  wa_feed_start(f, MIC_RATE);
  pthread_mutex_lock(&mic_lock);
  if (at != -2) mic_at = at;
  for (i = 0; i < MIC_MAX && mic_feeds[i]; i++) ;
  if (i < MIC_MAX) { mic_feeds[i] = f; mic_user[i] = user; mic_who[i] = mic_asks; f->refs++; mic_users++; }
  mic_start();
  pthread_mutex_unlock(&mic_lock);
}

static void mic_detach(struct wa_feed * f)
{
  int i;
  pthread_mutex_lock(&mic_lock);
  for (i = 0; i < MIC_MAX; i++)
    if (mic_feeds[i] == f) { mic_feeds[i] = NULL; mic_users--; wa_feed_release(f); }
  pthread_mutex_unlock(&mic_lock);
}

/* MediaElementAudioSourceNode (1.22): the feed's frames at the context's
   rate (linearly interpolated), stereo; silence while it waits or the
   media pauses */
static void process_mediasrc(struct node * n)
{
  struct wa_feed * f = n->feed;
  float * l, * r;
  int i;
  out_silence(&n->out[0], 2);
  if (!f || !f->buf || f->paused || !f->rate) return;
  l = n->out[0].buf;
  r = l + Q;
  {
    double step = (double)f->rate / n->ctx->rate;
    for (i = 0; i < Q; i++) {
      unsigned int k0, k1;
      if (f->wr - f->rd < 1) break;                /* (ran dry: the rest silent) */
      k0 = (unsigned int)(f->rd % f->cap);
      /* (the last frame there is: as it is, and taken, so that the media
         ends when all of it is played) */
      k1 = f->wr - f->rd >= 2 ? (unsigned int)((f->rd + 1) % f->cap) : k0;
      l[i] = (float)((f->buf[2 * k0] + (f->buf[2 * k1] - f->buf[2 * k0]) * f->frac) / 32768.0);
      r[i] = (float)((f->buf[2 * k0 + 1] + (f->buf[2 * k1 + 1] - f->buf[2 * k0 + 1]) * f->frac) / 32768.0);
      f->frac += step;
      while (f->frac >= 1) { f->frac -= 1; f->rd++; }
    }
  }
}

/* MediaStreamAudioSourceNode (1.24), the microphone's: as a media
   element's, but live: more than 100 ms behind (a context suspended, a
   slow graph), skipped to the last 20 ms */
static void process_micsrc(struct node * n)
{
  struct wa_feed * f = n->feed;
  if (f && f->rate && f->wr - f->rd > (long long)(f->rate / 10)) { f->rd = f->wr - f->rate / 50; f->frac = 0; }
  process_mediasrc(n);
}

/* MediaStreamAudioSourceNode (1.24), a call's remote track: its ring's
   samples (rtcd's jitter buffer's, mono) into the node's feed, then as
   the microphone's; only what is played next (20 ms): the graph's pace,
   the card's, is the pace rtcd takes them at */
#define RTC_FEED 960
static void process_rtcsrc(struct node * n)
{
  struct rtc_ring * r = rtc_ring_of(n->rtc_token);
  struct wa_feed * f = n->feed;
  if (r && f) {
    int16_t mono[256];
    short st[512];
    uint32_t got, k;
    while (wa_feed_held(f) < RTC_FEED && wa_feed_room(f) >= 256 && (got = rtc_read(&r->in, mono, 256)) > 0) {
      for (k = 0; k < got; k++) st[2 * k] = st[2 * k + 1] = mono[k];
      wa_feed_write(f, st, got);
    }
  }
  process_micsrc(n);
}

/* MediaStreamAudioDestinationNode (1.25): its input (mixed to one
   channel, the speakers' way) into the rings it feeds while their calls
   send, at the rings' rate (48 kHz; the context's another: linear
   steps between its frames) */
static void process_streamdst(struct node * n)
{
  struct input * in = &n->in[0];
  float mono[Q + 1];
  int16_t o[256];
  double step;
  int i, k, used = 0;
  input_mix(n, in, n->count, n->mode, n->interp);
  memset(mono, 0, sizeof mono);
  mono[0] = n->sd_last;
  mix_into(mono + 1, 1, in->bus, in->ch, MIX_SPEAKERS);
  n->sd_last = mono[Q];
  for (i = 0; i < RTC_MAX; i++)
    if (rtc_rings[i].fed == n && __atomic_load_n(&rtc_rings[i].ring->want_mic, __ATOMIC_ACQUIRE)) { used = 1; break; }
  if (!used) { n->sd_at = 0; return; }
  step = n->ctx->rate / 48000.0;
  for (;;) {
    int m = 0;
    while (m < 256 && n->sd_at < Q) {
      int j = (int)n->sd_at;
      double f = n->sd_at - j, v = mono[j] * (1 - f) + mono[j + 1] * f;
      v = v > 1 ? 1 : v < -1 ? -1 : v;
      o[m++] = (int16_t)lrint(v * 32767);
      n->sd_at += step;
    }
    if (m == 0) break;
    for (k = 0; k < RTC_MAX; k++)
      if (rtc_rings[k].fed == n && __atomic_load_n(&rtc_rings[k].ring->want_mic, __ATOMIC_ACQUIRE))
        rtc_write(&rtc_rings[k].ring->out, o, (uint32_t)m);
  }
  n->sd_at -= Q;
}

/* ScriptProcessorNode (1.29): its input gathered a buffer at a time
   for the script (its audioprocess event, jsd's: script.take), the
   script's output (script.put) played sp_delay frames after it: two
   buffers offline, as WPT's simple-input-output has it; a realtime
   context's more (the script is reached through jsd's polls, the graph
   rendered ahead): a fifth of a second at least */
#define SP_MAXQ 16
static void sp_release(struct node * n)
{
  int i;
  for (i = 0; i < n->sp_nq; i++) free(n->sp_q[(n->sp_qh + i) % SP_MAXQ]);
  n->sp_nq = n->sp_qh = 0;
  free(n->sp_in); free(n->sp_out);
  n->sp_in = n->sp_out = NULL;
  n->sp_fill = 0;
}

static void process_script(struct node * n)
{
  struct ctx * c = n->ctx;
  long long f = c->quantum * Q;
  int B = n->sp_size, nin = n->sp_nin, nout = n->sp_nout, ch, i;
  struct input * in = &n->in[0];
  input_mix(n, in, nin > 0 ? nin : 1, MODE_EXPLICIT, n->interp);
  out_silence(&n->out[0], nout);
  if (!n->sp_out) {
    long blocks = c->length ? 2 : (long)ceil(0.2 * c->rate / B) + 1;
    if (blocks < 2) blocks = 2;
    n->sp_delay = blocks * B;
    n->sp_ring = n->sp_delay + B;
    n->sp_out = calloc((size_t)nout * (size_t)n->sp_ring, sizeof (float));
    n->sp_in = calloc((size_t)(nin > 0 ? nin : 1) * (size_t)B, sizeof (float));
    if (!n->sp_out || !n->sp_in) { sp_release(n); return; }
    n->sp_read = f;
  }
  /* (not pulled for a while: what it held is stale) */
  if (n->sp_read != f) { memset(n->sp_out, 0, (size_t)nout * (size_t)n->sp_ring * sizeof (float)); n->sp_read = f; }
  for (ch = 0; ch < nin; ch++) memcpy(n->sp_in + (size_t)ch * B + n->sp_fill, in->bus + ch * Q, Q * sizeof (float));
  n->sp_fill += Q;
  if (n->sp_fill >= B) {
    n->sp_fill = 0;
    if (n->sp_listen) {
      struct sp_chunk * k = malloc(sizeof *k + (size_t)nin * (size_t)B * sizeof (float));
      if (k) {
        k->frame = f + Q - B;
        memcpy(k->x, n->sp_in, (size_t)nin * (size_t)B * sizeof (float));
        if (n->sp_nq == SP_MAXQ) { free(n->sp_q[n->sp_qh]); n->sp_qh = (n->sp_qh + 1) % SP_MAXQ; n->sp_nq--; }   /* (the oldest dropped) */
        n->sp_q[(n->sp_qh + n->sp_nq++) % SP_MAXQ] = k;
        c->script_ready = 1;
      }
    }
  }
  for (ch = 0; ch < nout; ch++) {
    float * r = n->sp_out + (size_t)ch * n->sp_ring, * o = n->out[0].buf + ch * Q;
    for (i = 0; i < Q; i++) {
      long at = (long)((f + i) % n->sp_ring);
      o[i] = r[at];
      r[at] = 0;
    }
  }
  n->sp_read = f + Q;
}

static void pull(struct node * n)
{
  int early = 0;
  if (n->done == n->ctx->quantum || n->busy) return;   /* (a cycle: last quantum's) */
  if (n->muted) {
    int k;
    for (k = 0; k < n->nout; k++) out_silence(&n->out[k], 1);
    n->done = n->ctx->quantum;
    return;
  }
  n->busy = 1;
  switch (n->kind) {
  case K_DEST: process_dest(n); break;
  case K_GAIN: process_gain(n); break;
  case K_BUFSRC: process_bufsrc(n); break;
  case K_OSC: process_osc(n); break;
  case K_CONST: process_const(n); break;
  case K_STEREO: process_stereo(n); break;
  case K_DELAY: process_delay(n, &early); break;
  case K_MERGER: process_merger(n); break;
  case K_SPLITTER: process_splitter(n); break;
  case K_BIQUAD: process_biquad(n); break;
  case K_ANALYSER: process_analyser(n); break;
  case K_WAVESHAPER: process_shaper(n); break;
  case K_IIR: process_iir(n); break;
  case K_PANNER: process_panner(n); break;
  case K_COMPRESSOR: process_compressor(n); break;
  case K_MEDIASRC: process_mediasrc(n); break;
  case K_MICSRC: process_micsrc(n); break;
  case K_RTCSRC: process_rtcsrc(n); break;
  case K_STREAMDST: process_streamdst(n); break;
  case K_CONVOLVER: process_convolver(n); break;
  case K_SCRIPT: process_script(n); break;
  default: out_silence(&n->out[0], 1); break;
  }
  (void)early;
  n->done = n->ctx->quantum;
  n->busy = 0;
}

/* ---- making, freeing ---- */

static struct param * param_new(double def, double minv, double maxv, int arate)
{
  struct param * p = calloc(1, sizeof *p);
  if (!p) return NULL;
  p->defval = p->base = p->value = def;
  p->minv = minv;
  p->maxv = maxv;
  p->arate = arate;
  return p;
}

static void param_free(struct param * p)
{
  int i;
  if (!p) return;
  for (i = 0; i < p->nev; i++) ev_free(&p->ev[i]);
  free(p->ev);
  free(p->in.c);
  free(p->in.bus);
  free(p);
}

static void input_drop_from(struct input * in, const struct node * from, int out)
{
  int i, j = 0;
  for (i = 0; i < in->n; i++)
    if (!(in->c[i].from == from && (out < 0 || in->c[i].out == out))) in->c[j++] = in->c[i];
  in->n = j;
}

/* a node's own parts freed, and it */
static void node_parts_free(struct node * n)
{
  int i;
  for (i = 0; i < MAXIO; i++) { free(n->in[i].c); free(n->in[i].bus); free(n->out[i].buf); }
  for (i = 0; i < n->nparam; i++) param_free(n->param[i]);
  pcm_drop(n->pcm);
  if (n->cwave) { wave_free(n->cwave); free(n->cwave); }
  free(n->line); free(n->line_chs); conv_free(n->conv); free(n->os_past);
  free(n->bq);
  free(n->an_ring); free(n->an_smooth); free(n->an_db);
  free(n->curve); free(n->iir_x); free(n->iir_y); free(n->look);
  sp_release(n);
  if (n->feed && n->kind == K_MICSRC) mic_detach(n->feed);
  if (n->kind == K_STREAMDST) rtc_unfeed(n);
  if (n->feed) { n->feed->node_gone = 1; wa_feed_release(n->feed); }
  obj_remove(&n->o);
  free(n);
}

static void node_free(struct node * n)
{
  int i;
  struct node * m;
  /* (no one keeps a connection from it) */
  for (m = n->ctx->nodes; m; m = m->all) {
    for (i = 0; i < m->nin; i++) input_drop_from(&m->in[i], n, -1);
    for (i = 0; i < m->nparam; i++) input_drop_from(&m->param[i]->in, n, -1);
  }
  node_parts_free(n);
}

static struct node * node_new(struct ctx * c, int kind, double arg, int owner)
{
  struct node * n = calloc(1, sizeof *n);
  double nyq = c->rate / 2, detune_max = 1200 * log2(FLT_BIG);
  if (!n) return NULL;
  n->ctx = c;
  n->kind = kind;
  n->nin = n->nout = 1;
  n->count = 2; n->mode = MODE_MAX; n->interp = MIX_SPEAKERS;
  n->done = -1;
  n->start = n->stop = INFINITY;
  n->duration = INFINITY;
  switch (kind) {
  case K_DEST:
    n->count = c->channels; n->mode = MODE_EXPLICIT;
    break;
  case K_GAIN:
    n->param[n->nparam++] = param_new(1, -FLT_BIG, FLT_BIG, 1);
    break;
  case K_BUFSRC:
    n->nin = 0;
    n->param[n->nparam++] = param_new(1, -FLT_BIG, FLT_BIG, 0);        /* playbackRate */
    n->param[n->nparam++] = param_new(0, -FLT_BIG, FLT_BIG, 0);        /* detune */
    break;
  case K_OSC:
    n->nin = 0;
    n->param[n->nparam++] = param_new(440, -nyq, nyq, 1);              /* frequency */
    n->param[n->nparam++] = param_new(0, -detune_max, detune_max, 1);  /* detune */
    break;
  case K_CONST:
    n->nin = 0;
    n->param[n->nparam++] = param_new(1, -FLT_BIG, FLT_BIG, 1);        /* offset */
    break;
  case K_STEREO:
    n->mode = MODE_CLAMPED;
    n->param[n->nparam++] = param_new(0, -1, 1, 1);                    /* pan */
    break;
  case K_DELAY:
    n->max_delay = arg > 0 ? arg : 1;
    n->param[n->nparam++] = param_new(0, 0, n->max_delay, 1);          /* delayTime */
    n->line_len = (long)ceil(n->max_delay * c->rate) + 2 * Q;
    break;
  case K_MERGER:
    n->nin = arg >= 1 && arg <= MAXIO ? (int)arg : 6;
    n->count = 1; n->mode = MODE_EXPLICIT;
    break;
  case K_SPLITTER:
    n->nout = arg >= 1 && arg <= MAXIO ? (int)arg : 6;
    n->count = n->nout; n->mode = MODE_EXPLICIT; n->interp = MIX_DISCRETE;
    break;
  case K_ANALYSER:
    n->an_quantum = -1;
    break;
  case K_WAVESHAPER:
    n->oversample = 1;
    break;
  case K_IIR:
    break;
  case K_PANNER:
    n->mode = MODE_CLAMPED;
    n->pan_model = 0; n->dist_model = 1;
    n->ref_dist = 1; n->max_dist = 10000; n->rolloff = 1;
    n->cone_in = 360; n->cone_out = 360; n->cone_gain = 0;
    {
      static const double def[6] = { 0, 0, 0, 1, 0, 0 };
      int k;
      for (k = 0; k < 6; k++) n->param[n->nparam++] = param_new(def[k], -FLT_BIG, FLT_BIG, 1);
    }
    break;
  case K_COMPRESSOR:
    n->mode = MODE_CLAMPED;
    n->param[n->nparam++] = param_new(-24, -100, 0, 0);                /* threshold */
    n->param[n->nparam++] = param_new(30, 0, 40, 0);                   /* knee */
    n->param[n->nparam++] = param_new(12, 1, 20, 0);                   /* ratio */
    n->param[n->nparam++] = param_new(0.003, 0, 1, 0);                 /* attack */
    n->param[n->nparam++] = param_new(0.25, 0, 1, 0);                  /* release */
    break;
  case K_MEDIASRC:
    n->nin = 0;
    if (!(n->feed = feed_new())) { free(n); return NULL; }
    break;
  case K_MICSRC:
    n->nin = 0;
    if (!(n->feed = feed_new())) { free(n); return NULL; }
    mic_attach(n->feed);
    break;
  case K_RTCSRC:                                   /* (arg: the call's ring's token) */
    n->nin = 0;
    if (!(n->feed = feed_new())) { free(n); return NULL; }
    wa_feed_start(n->feed, 48000);
    n->rtc_token = arg;
    break;
  case K_STREAMDST:                                /* (1.25: no output) */
    n->nout = 0; n->mode = MODE_EXPLICIT;
    break;
  case K_CONVOLVER:
    n->mode = MODE_CLAMPED;
    n->conv_normalize = 1;
    break;
  case K_SCRIPT:                                   /* (arg: its buffer's frames) */
    n->sp_size = arg >= 256 && arg <= 16384 && ((int)arg & ((int)arg - 1)) == 0 ? (int)arg : 1024;
    n->sp_nin = n->sp_nout = 2;
    n->mode = MODE_EXPLICIT;
    break;
  case K_LISTENER:
    n->nin = 0; n->nout = 0;
    {
      static const double def[9] = { 0, 0, 0, 0, 0, -1, 0, 1, 0 };
      int k;
      for (k = 0; k < 9; k++) n->param[n->nparam++] = param_new(def[k], -FLT_BIG, FLT_BIG, 1);
    }
    break;
  case K_BIQUAD:
    n->param[n->nparam++] = param_new(350, 0, nyq, 1);                  /* frequency */
    n->param[n->nparam++] = param_new(0, -detune_max, detune_max, 1);  /* detune */
    n->param[n->nparam++] = param_new(1, -FLT_BIG, FLT_BIG, 1);        /* Q */
    n->param[n->nparam++] = param_new(0, -FLT_BIG, (float)(40 * (float)log10(FLT_BIG)), 1);   /* gain */
    break;
  default:
    free(n);
    return NULL;
  }
  {
    int i;
    for (i = 0; i < n->nparam; i++) if (!n->param[i]) { n->nparam = i; node_free(n); return NULL; }
  }
  obj_add(&n->o, O_NODE, owner);
  n->all = c->nodes;
  c->nodes = n;
  c->graph_changed = 1;
  return n;
}

static void ctx_free(struct ctx * c)
{
  while (c->nodes) {
    struct node * n = c->nodes;
    c->nodes = n->all;
    n->all = NULL;
    /* (the others go too: no connections to clear) */
    node_parts_free(n);
  }
  pcm_drop(c->rendered);
  free(c->ended);
  if (!c->length) {
    struct ctx ** p = &rt_list;
    while (*p && *p != c) p = &(*p)->rt_next;
    if (*p) *p = c->rt_next;
    if (c->sink && sink_ops) sink_ops->close(c->sink);
  }
  obj_remove(&c->o);
  free(c);
}

/* ---- cycles (1.5.1.1, "Processing model"): a cycle without a
   DelayNode is muted, its nodes silent; found again when the
   connections change (Tarjan's strongly connected components over the
   inputs, a DelayNode's not counted) ---- */

static int scc_counter;
static struct node ** scc_stack;
static int scc_top, scc_cap;

static int scc_push(struct node * n)
{
  if (scc_top == scc_cap) {
    int cap = scc_cap ? 2 * scc_cap : 64;
    struct node ** st = realloc(scc_stack, (size_t)cap * sizeof *st);
    if (!st) return -1;
    scc_stack = st;
    scc_cap = cap;
  }
  scc_stack[scc_top++] = n;
  n->scc_on = 1;
  return 0;
}

static int scc_cut = 1;                 /* delays' inputs not counted */

static void scc_visit(struct node * n)
{
  int i, k;
  n->scc_index = n->scc_low = ++scc_counter;
  if (scc_push(n) < 0) return;
  for (k = 0; k < n->nin + n->nparam; k++) {
    const struct input * in;
    if (scc_cut && n->kind == K_DELAY && k < n->nin) continue;   /* (a delay breaks a cycle) */
    in = k < n->nin ? &n->in[k] : &n->param[k - n->nin]->in;
    for (i = 0; i < in->n; i++) {
      struct node * m = in->c[i].from;
      if (m == n) { if (scc_cut) n->muted = 1; else n->in_cycle = 1; }   /* (fed by itself) */
      if (!m->scc_index) { scc_visit(m); if (m->scc_low < n->scc_low) n->scc_low = m->scc_low; }
      else if (m->scc_on && m->scc_index < n->scc_low) n->scc_low = m->scc_index;
    }
  }
  if (n->scc_low == n->scc_index) {
    int size = 0, j = scc_top;
    struct node * m;
    do { m = scc_stack[--j]; size++; } while (m != n);
    do {
      m = scc_stack[--scc_top]; m->scc_on = 0;
      if (size > 1) { if (scc_cut) m->muted = 1; else m->in_cycle = 1; }
    } while (m != n);
  }
}

static void find_cycles(struct ctx * c)
{
  struct node * n;
  /* the cycles without a delay (muted), then those with one (its delay
     a quantum at least) */
  for (scc_cut = 1; scc_cut >= 0; scc_cut--) {
    for (n = c->nodes; n; n = n->all) {
      n->scc_index = 0; n->scc_on = 0;
      if (scc_cut) { n->muted = 0; n->in_cycle = 0; }
    }
    scc_counter = 0;
    scc_top = 0;
    for (n = c->nodes; n; n = n->all) if (!n->scc_index) scc_visit(n);
  }
  scc_cut = 1;
  c->graph_changed = 0;
}

/* ---- rendering ---- */

/* a quantum: the graph pulled from the destination; its output (the
   context's channels) */
static const float * render_quantum(struct ctx * c)
{
  struct node * n;
  if (c->graph_changed) find_cycles(c);
  pull(c->dest);
  /* (analysers and media sources process whether the destination reaches
     them or not: a media element routed into a graph plays on; script
     processors whose script listens: their events; and so do
     the sources scheduled, to end: their ended events, WPT's
     constant-source-onended-not-connected) */
  for (n = c->nodes; n; n = n->all)
    if (n->kind == K_ANALYSER || n->kind == K_MEDIASRC || n->kind == K_MICSRC || n->kind == K_RTCSRC || n->kind == K_STREAMDST || (n->kind == K_SCRIPT && n->sp_listen)
        || ((n->kind == K_BUFSRC || n->kind == K_OSC || n->kind == K_CONST) && n->scheduled && !n->finished)) pull(n);
  /* the delays read first: their inputs written (which may pull nodes
     only they reach, and so other delays) */
  for (;;) {
    int any = 0;
    for (n = c->nodes; n; n = n->all) if (n->write_pending && n->done == c->quantum) { delay_finish(n); any = 1; }
    if (!any) break;
  }
  c->quantum++;
  return c->dest->out[0].buf;
}

/* an offline context rendered up to frame `until` (its length at most),
   or until a ScriptProcessorNode's buffer is full (its event first) */
static int render_offline(struct ctx * c, long long until)
{
  if (until < 0 || until > c->length) until = c->length;
  if (!c->rendered && !(c->rendered = pcm_new(c->channels, (long)c->length, c->rate))) return -1;
  c->script_ready = 0;
  while (c->quantum * Q < until && !c->script_ready) {
    long long at = c->quantum * Q;
    const float * o = render_quantum(c);
    int k = c->dest->out[0].ch, ch, n = (int)(c->length - at < Q ? c->length - at : Q);
    for (ch = 0; ch < c->channels; ch++)
      memcpy(c->rendered->ch[ch] + at, ch < k ? o + ch * Q : o, (size_t)n * sizeof (float));
  }
  return 0;
}

/* ---- decodeAudioData (1.1.8): a file's bytes decoded by mediad's own
   decoders (media.c), every channel as floats (their tap: not the
   stereo 16-bit the players take), resampled to the context's rate with
   a windowed sinc (16 taps a side, a Blackman window, cut off below the
   lower of the two Nyquist frequencies) ---- */

#define SINC_HALF 16

static double sincw(double x, double fc)
{
  double w, y = x * fc;
  if (fabs(x) >= SINC_HALF) return 0;
  w = 0.42 + 0.5 * cos(M_PI * x / SINC_HALF) + 0.08 * cos(2 * M_PI * x / SINC_HALF);
  return (y == 0 ? 1 : sin(M_PI * y) / (M_PI * y)) * fc * w;
}

static void resample(const float * in, long n, double from, float * out, long m, double to)
{
  double step = from / to, fc = to < from ? to / from : 1;
  long i, k;
  for (i = 0; i < m; i++) {
    double t = i * step, acc = 0;
    long c = (long)floor(t);
    for (k = c - SINC_HALF + 1; k <= c + SINC_HALF; k++)
      if (k >= 0 && k < n) acc += in[k] * sincw(t - k, fc);
    out[i] = (float)acc;
  }
}

/* the most an AudioBuffer decodeAudioData makes may hold (its samples,
   at the context's rate): larger, EncodingError (WPT's
   decodeAudioData-oversized-resample: no truncation) */
#define DECODE_MAX ((double)(256 << 20))

/* the decoded frames, each channel apart; ratio: the context's rate over
   the file's */
struct taken {
  float * ch[WA_MAXCH];
  int nch;
  long n, cap;
  double ratio;
  int failed;                           /* 1: out of memory, 2: too large */
};

static void take(void * arg, const float * f, int frames, int channels)
{
  struct taken * t = arg;
  long k;
  int c;
  if (t->failed || frames <= 0) return;
  if (!t->nch) t->nch = channels < WA_MAXCH ? channels : WA_MAXCH;
  if ((double)(t->n + frames) * t->ratio * t->nch * sizeof (float) > DECODE_MAX) { t->failed = 2; return; }
  if (t->n + frames > t->cap) {
    long ncap = t->cap ? 2 * t->cap : 65536;
    while (ncap < t->n + frames) ncap *= 2;
    for (c = 0; c < t->nch; c++) {
      float * x = realloc(t->ch[c], (size_t)ncap * sizeof (float));
      if (!x) { t->failed = 1; return; }
      t->ch[c] = x;
    }
    t->cap = ncap;
  }
  /* (a chained stream's later part with other channels: those there are) */
  for (c = 0; c < t->nch; c++)
    for (k = 0; k < frames; k++) t->ch[c][t->n + k] = c < channels ? f[(size_t)k * channels + c] : 0;
  t->n += frames;
}

static struct pcm * decode(const char * bytes, size_t len, double rate, const char ** err)
{
  struct source src;
  struct media * m = calloc(1, sizeof *m);
  struct taken t;
  int r, c;
  struct pcm * p = NULL;
  *err = "the data is not audio mediad decodes";
  if (!m) { *err = "out of memory"; return NULL; }
  memset(&src, 0, sizeof src);
  memset(&t, 0, sizeof t);
  if (source_feed(&src, bytes, len) < 0) { *err = "the data is too large"; free(m); return NULL; }
  src.ended = 1;
  m->src = &src;
  m->tap = take;
  m->tap_arg = &t;
  if (media_open(m, "") != MEDIA_OK) goto done;
  t.ratio = rate / m->rate;
  /* (a length the file states, too large: refused before decoding) */
  if (m->duration > 0 && (double)m->duration * t.ratio * m->channels * sizeof (float) > DECODE_MAX) {
    *err = "the audio is too long to decode";
    goto done;
  }
  for (;;) {
    int frames;
    r = media_decode(m);
    if (r == MEDIA_ERROR) goto done;
    if (t.failed) { *err = t.failed == 2 ? "the audio is too long to decode" : "out of memory"; goto done; }
    frames = m->pcm_len - m->pcm_at;
    m->pcm_at = m->pcm_len = 0;                 /* (the stereo: not wanted) */
    if (r == MEDIA_END || (r == MEDIA_MORE && frames == 0)) break;
  }
  if (t.n == 0) { *err = "no audio in the data"; goto done; }
  {
    long out = (long)ceil(t.n * rate / m->rate);
    if (!(p = pcm_new(t.nch, out, rate))) { *err = "out of memory"; goto done; }
    for (c = 0; c < t.nch; c++) {
      if (rate == m->rate) memcpy(p->ch[c], t.ch[c], (size_t)t.n * sizeof (float));
      else resample(t.ch[c], t.n, m->rate, p->ch[c], out, rate);
    }
  }
done:
  for (c = 0; c < WA_MAXCH; c++) free(t.ch[c]);
  media_close(m);
  source_free(&src);
  free(m);
  return p;
}

/* ---- the calls (webaudio/1's: see mediad.c's description) ---- */

static int fail(struct wa_out * o, const char * m)
{
  o->error = m;
  return -1;
}

static int put_n(struct wa_out * o, double v)
{
  if (o->nn < (int)(sizeof o->n / sizeof o->n[0])) o->n[o->nn++] = v;
  return 0;
}

static int put_b(struct wa_out * o, const void * p, size_t len)
{
  char * b;
  if (o->nb >= WA_MAXCH + 2) return -1;
  if (!(b = malloc(len ? len : 1))) return -1;
  memcpy(b, p, len);
  o->b[o->nb] = b;
  o->blen[o->nb++] = (unsigned int)len;
  return 0;
}

void wa_out_free(struct wa_out * o)
{
  int i;
  for (i = 0; i < o->nb; i++) free(o->b[i]);
  o->nb = 0;
}

static void tell_ended(struct ctx * c, struct wa_out * o)
{
  int i;
  for (i = 0; i < c->nended && o->nn < (int)(sizeof o->n / sizeof o->n[0]); i++) put_n(o, c->ended[i]);
  /* (those not told this time: next) */
  memmove(c->ended, c->ended + i, (size_t)(c->nended - i) * sizeof *c->ended);
  c->nended -= i;
}

#define NEED(k) do { if (a->nn < (k)) return fail(o, "webaudio: too few arguments"); } while (0)
#define CTX(i) struct ctx * c = (struct ctx *)obj_find((int)a->n[i], O_CTX, owner); \
  if (!c) return fail(o, "webaudio: no such context")
#define NODE(var, i) struct node * var = (struct node *)obj_find((int)a->n[i], O_NODE, owner); \
  if (!var) return fail(o, "webaudio: no such node")
#define PARAM(var, ni, pi) NODE(var##_n, ni); struct param * var; \
  if ((int)a->n[pi] < 0 || (int)a->n[pi] >= var##_n->nparam) return fail(o, "webaudio: no such param"); \
  var = var##_n->param[(int)a->n[pi]]
#define BUF(var, i) struct buffer * var = (struct buffer *)obj_find((int)a->n[i], O_BUF, owner); \
  if (!var) return fail(o, "webaudio: no such buffer")

static int add_conn(struct input * in, struct node * from, int out)
{
  int i;
  for (i = 0; i < in->n; i++) if (in->c[i].from == from && in->c[i].out == out) return 0;
  if (in->n == in->cap) {
    int cap = in->cap ? 2 * in->cap : 4;
    struct conn * cc = realloc(in->c, (size_t)cap * sizeof *cc);
    if (!cc) return -1;
    in->c = cc;
    in->cap = cap;
  }
  in->c[in->n].from = from;
  in->c[in->n++].out = out;
  return 0;
}

static struct buffer * buffer_of(struct pcm * p, int owner)
{
  struct buffer * b = calloc(1, sizeof *b);
  if (!b) return NULL;
  b->pcm = p;
  obj_add(&b->o, O_BUF, owner);
  return b;
}

static void forget(int owner, int group);

int wa_call(int owner, int group, const char * op, const struct wa_args * a, struct wa_out * o)
{
  memset(o, 0, sizeof *o);
  cur_group = group;
  if (!strcmp(op, "forget")) { forget(owner, group); return 0; }
  if (!strcmp(op, "ctx.new")) {                    /* rate, channels, length (0: realtime) */
    struct ctx * c;
    NEED(3);
    if (a->n[0] < 3000 || a->n[0] > 768000) return fail(o, "webaudio: a rate of 3000 to 768000 Hz");
    if (a->n[1] < 1 || a->n[1] > WA_MAXCH) return fail(o, "webaudio: 1 to 32 channels");
    if (!(c = calloc(1, sizeof *c))) return fail(o, "webaudio: out of memory");
    c->rate = a->n[0];
    c->channels = (int)a->n[1];
    c->length = (long long)a->n[2];
    obj_add(&c->o, O_CTX, owner);
    if (!c->length) { c->rt_next = rt_list; rt_list = c; }
    if (!(c->dest = node_new(c, K_DEST, 0, owner)) || !(c->listener = node_new(c, K_LISTENER, 0, owner))) {
      ctx_free(c);
      return fail(o, "webaudio: out of memory");
    }
    put_n(o, c->o.id);
    put_n(o, c->dest->o.id);
    put_n(o, c->listener->o.id);
    return 0;
  }
  if (!strcmp(op, "ctx.close")) {
    NEED(1);
    { CTX(0); ctx_free(c); }
    return 0;
  }
  if (!strcmp(op, "ctx.render")) {                 /* ctx, until frame (-1: its end) */
    NEED(2);
    {
      CTX(0);
      if (!c->length) return fail(o, "webaudio: a realtime context renders by itself");
      if (render_offline(c, (long long)a->n[1]) < 0) return fail(o, "webaudio: out of memory");
      put_n(o, (double)(c->quantum * Q));         /* (whole quanta: currentTime's) */
      if (c->quantum * Q >= c->length) {
        struct buffer * b = buffer_of(c->rendered, owner);
        if (!b) return fail(o, "webaudio: out of memory");
        c->rendered = NULL;
        put_n(o, b->o.id);
      }
      else put_n(o, 0);
      tell_ended(c, o);
    }
    return 0;
  }
  if (!strcmp(op, "ctx.resume") || !strcmp(op, "ctx.suspend")) {   /* ctx: a realtime one */
    NEED(1);
    {
      CTX(0);
      if (c->length) return fail(o, "webaudio: an offline context");
      c->running = op[4] == 'r';
      if (c->sink && sink_ops) sink_ops->pause(c->sink, !c->running);
    }
    return 0;
  }
  if (!strcmp(op, "ctx.time")) {                   /* ctx: frames rendered, ended sources */
    NEED(1);
    { CTX(0); put_n(o, (double)(c->quantum * Q)); tell_ended(c, o); }
    return 0;
  }
  if (!strcmp(op, "node.new")) {                   /* ctx, kind, its argument */
    NEED(3);
    {
      CTX(0);
      struct node * n;
      if (a->n[1] < 1 || a->n[1] >= K_KINDS) return fail(o, "webaudio: no such kind of node");
      if (!(n = node_new(c, (int)a->n[1], a->n[2], owner))) return fail(o, "webaudio: this node is not made here");
      put_n(o, n->o.id);
    }
    return 0;
  }
  if (!strcmp(op, "node.set")) {                   /* node, attribute, value */
    NEED(3);
    {
      NODE(n, 0);
      double v = a->n[2];
      switch ((int)a->n[1]) {
      case 0: n->count = (int)v; break;
      case 1: n->mode = (int)v; break;
      case 2: n->interp = (int)v; break;
      case 3: n->osc_type = n->filter_type = (int)v; break;
      case 4: n->loop = v != 0; break;
      case 5: n->loop_start = v; break;
      case 6: n->loop_end = v; break;
      case 8: n->pan_model = (int)v; break;
      case 9: n->dist_model = (int)v; break;
      case 10: n->ref_dist = v; break;
      case 11: n->max_dist = v; break;
      case 12: n->rolloff = v; break;
      case 13: n->cone_in = v; break;
      case 14: n->cone_out = v; break;
      case 15: n->cone_gain = v; break;
      case 16: n->conv_normalize = v != 0; break;
      case 18:                                     /* a script processor's channels: in * 64 + out */
        if (n->kind != K_SCRIPT) return fail(o, "webaudio: not a script processor");
        sp_release(n);
        n->sp_nin = (int)v / 64; n->sp_nout = (int)v % 64;
        if (n->sp_nin > WA_MAXCH) n->sp_nin = WA_MAXCH;
        if (n->sp_nout < 1) n->sp_nout = 1;
        if (n->sp_nout > WA_MAXCH) n->sp_nout = WA_MAXCH;
        n->count = n->sp_nin > 0 ? n->sp_nin : 1;
        break;
      case 19: n->sp_listen = v != 0; break;       /* (its script listens) */
      case 17:                                     /* oversample: 1, 2, 4 */
        n->oversample = v == 4 ? 4 : v == 2 ? 2 : 1;
        free(n->os_past); n->os_past = NULL; n->os_ch = 0; n->os_at = 0;
        break;
      case 7: {                                    /* buffer: its samples acquired */
        struct buffer * b = (struct buffer *)obj_find((int)v, O_BUF, owner);
        if (n->kind == K_CONVOLVER) {              /* (its spectra made now: 1.19) */
          struct conv * cv = NULL;
          if (b && !(cv = conv_new(b->pcm, n->conv_normalize ? conv_scale(b->pcm) : 1))) return fail(o, "webaudio: out of memory");
          conv_free(n->conv);
          n->conv = cv;
          break;
        }
        pcm_drop(n->pcm);
        n->pcm = b ? b->pcm : NULL;
        if (n->pcm) n->pcm->refs++;
        break;
      }
      default: return fail(o, "webaudio: no such attribute");
      }
    }
    return 0;
  }
  if (!strcmp(op, "node.wave")) {                  /* node, normalize; real, imag (Float32) */
    NEED(2);
    {
      NODE(n, 0);
      int k, len;
      double * re, * im;
      struct wave * w;
      if (a->nb < 2 || a->blen[0] != a->blen[1]) return fail(o, "webaudio: a wave's real and imag");
      len = (int)(a->blen[0] / 4);
      re = calloc((size_t)len + 1, sizeof *re);
      im = calloc((size_t)len + 1, sizeof *im);
      w = calloc(1, sizeof *w);
      if (!re || !im || !w) { free(re); free(im); free(w); return fail(o, "webaudio: out of memory"); }
      for (k = 0; k < len; k++) {
        float x, y;
        memcpy(&x, a->b[0] + 4 * k, 4);
        memcpy(&y, a->b[1] + 4 * k, 4);
        re[k] = x; im[k] = y;
      }
      if (wave_make(w, re, im, len, a->n[1] != 0) < 0) { free(w); w = NULL; }
      free(re); free(im);
      if (!w) return fail(o, "webaudio: out of memory");
      if (n->cwave) { wave_free(n->cwave); free(n->cwave); }
      n->cwave = w;
      n->osc_type = OSC_CUSTOM;
    }
    return 0;
  }
  if (!strcmp(op, "connect") || !strcmp(op, "connect.param")) {   /* from, output, to, input or param */
    NEED(4);
    {
      NODE(from, 0);
      NODE(to, 2);
      int out = (int)a->n[1], k = (int)a->n[3];
      struct input * in;
      if (from->ctx != to->ctx) return fail(o, "webaudio: nodes of two contexts");
      if (out < 0 || out >= from->nout) return fail(o, "webaudio: no such output");
      if (op[7] == '.') {
        if (k < 0 || k >= to->nparam) return fail(o, "webaudio: no such param");
        in = &to->param[k]->in;
      }
      else {
        if (k < 0 || k >= to->nin) return fail(o, "webaudio: no such input");
        in = &to->in[k];
      }
      if (add_conn(in, from, out) < 0) return fail(o, "webaudio: out of memory");
      from->ctx->graph_changed = 1;
    }
    return 0;
  }
  if (!strcmp(op, "disconnect")) {                 /* from, output, to, input (-1: any): how many */
    NEED(4);
    {
      NODE(from, 0);
      int out = (int)a->n[1], to = (int)a->n[2], k = (int)a->n[3], gone = 0, i;
      struct node * m;
      for (m = from->ctx->nodes; m; m = m->all) {
        if (to > 0 && m->o.id != to) continue;
        for (i = 0; i < m->nin; i++) {
          int before = m->in[i].n;
          if (k >= 0 && i != k) continue;
          input_drop_from(&m->in[i], from, out);
          gone += before - m->in[i].n;
        }
        if (to <= 0) for (i = 0; i < m->nparam; i++) {
          int before = m->param[i]->in.n;
          input_drop_from(&m->param[i]->in, from, out);
          gone += before - m->param[i]->in.n;
        }
      }
      put_n(o, gone);
      from->ctx->graph_changed = 1;
    }
    return 0;
  }
  if (!strcmp(op, "disconnect.param")) {           /* from, output (-1), node, param: how many */
    NEED(4);
    {
      NODE(from, 0);
      PARAM(p, 2, 3);
      int before = p->in.n;
      input_drop_from(&p->in, from, (int)a->n[1]);
      put_n(o, before - p->in.n);
      from->ctx->graph_changed = 1;
    }
    return 0;
  }
  if (!strcmp(op, "param.event")) {                /* node, param, type, time, value, tau or
                                                      duration, the context's time now;
                                                      (a curve's values, Float32) */
    NEED(7);
    {
      PARAM(p, 0, 1);
      struct event e;
      memset(&e, 0, sizeof e);
      e.type = (int)a->n[2];
      e.time = a->n[3];
      e.value = a->n[4];
      e.tau = e.duration = a->n[5];
      if (e.type < EV_SET || e.type > EV_CURVE) return fail(o, "webaudio: no such event");
      if (e.type == EV_CURVE) {
        int k;
        if (a->nb < 1 || a->blen[0] < 4) return fail(o, "webaudio: a curve's values");
        e.ncurve = (int)(a->blen[0] / 4);
        if (!(e.curve = malloc((size_t)e.ncurve * sizeof (float)))) return fail(o, "webaudio: out of memory");
        for (k = 0; k < e.ncurve; k++) memcpy(&e.curve[k], a->b[0] + 4 * k, 4);
      }
      if (e.type == EV_LINEAR || e.type == EV_EXP) {
        /* after a setTarget already started (now past its start): from now,
           its value now (1.6.2) */
        double now = a->n[6];
        int i;
        for (i = p->nev - 1; i >= 0 && p->ev[i].time > e.time; i--) ;
        if (i >= 0 && p->ev[i].type == EV_TARGET && p->ev[i].time < now) {
          e.has_start = 1;
          e.t0 = now;
          e.v0 = timeline(p, now);
        }
        /* none before it: as if setValueAtTime(value, now) (1.6.2) */
        if (i < 0) { e.has_start = 1; e.t0 = now; e.v0 = p->base; }
      }
      if (ev_add(p, &e) < 0) { ev_free(&e); return fail(o, "webaudio: out of memory"); }
    }
    return 0;
  }
  if (!strcmp(op, "param.cancel")) {               /* node, param, time, hold */
    NEED(4);
    {
      PARAM(p, 0, 1);
      double t = a->n[2], v;
      int i, j = 0, hold = a->n[3] != 0, ramp = -1, held = -1;
      /* (holding: a curve that starts at t has no time left, gone; the
         value held a float, as an AudioParam's are) */
      if (hold)
        for (i = j = 0; i < p->nev; i++) {
          if (p->ev[i].type == EV_CURVE && p->ev[i].time >= t) { ev_free(&p->ev[i]); continue; }
          p->ev[j++] = p->ev[i];
        }
      if (hold) p->nev = j;
      j = 0;
      v = hold ? (float)timeline(p, t) : timeline(p, t);
      if (hold) {
        for (i = 0; i < p->nev; i++) {
          if (p->ev[i].time > t && ramp < 0 && (p->ev[i].type == EV_LINEAR || p->ev[i].type == EV_EXP)) ramp = i;
          if (p->ev[i].time <= t) held = i;
        }
      }
      for (i = 0; i < p->nev; i++) {
        if (i == ramp) { p->ev[i].time = t; p->ev[i].value = v; p->ev[j++] = p->ev[i]; continue; }
        if (hold ? p->ev[i].time > t : p->ev[i].time >= t) { ev_free(&p->ev[i]); continue; }
        /* (a curve still going at t: cancelled too, 1.6.2) */
        if (!hold && p->ev[i].type == EV_CURVE && p->ev[i].time + p->ev[i].duration > t) { ev_free(&p->ev[i]); continue; }
        p->ev[j++] = p->ev[i];
      }
      p->nev = j;
      if (hold && ramp < 0 && held >= 0 && (p->ev[held].type == EV_TARGET || p->ev[held].type == EV_CURVE)) {
        struct event e;
        memset(&e, 0, sizeof e);
        e.type = EV_SET; e.time = t; e.value = v;
        if (ev_add(p, &e) < 0) return fail(o, "webaudio: out of memory");
      }
    }
    return 0;
  }
  if (!strcmp(op, "param.base")) {                 /* node, param, value (no event yet) */
    NEED(3);
    { PARAM(p, 0, 1); p->base = p->value = a->n[2]; }
    return 0;
  }
  if (!strcmp(op, "param.rate")) {                 /* node, param, a-rate */
    NEED(3);
    { PARAM(p, 0, 1); p->arate = a->n[2] != 0; }
    return 0;
  }
  if (!strcmp(op, "param.range")) {                /* node, param, min, max (a DelayNode's) */
    NEED(4);
    { PARAM(p, 0, 1); p->minv = a->n[2]; p->maxv = a->n[3]; }
    return 0;
  }
  if (!strcmp(op, "param.value")) {                /* node, param: [[current value]] */
    NEED(2);
    { PARAM(p, 0, 1); put_n(o, p->value); }
    return 0;
  }
  if (!strcmp(op, "start")) {                      /* node, when, offset, duration (-1: all) */
    NEED(4);
    {
      NODE(n, 0);
      n->scheduled = 1;
      n->start = a->n[1];
      n->offset = a->n[2];
      n->duration = a->n[3] < 0 ? INFINITY : a->n[3];
    }
    return 0;
  }
  if (!strcmp(op, "stop")) {                       /* node, when */
    NEED(2);
    { NODE(n, 0); n->stop = a->n[1]; }
    return 0;
  }
  if (!strcmp(op, "mic.mute")) {                   /* node, muted: a microphone node's track
                                                      disabled (silence), enabled again */
    NEED(2);
    { NODE(n, 0); if ((n->kind == K_MICSRC || n->kind == K_RTCSRC) && n->feed) wa_feed_pause(n->feed, a->n[1] != 0); }
    return 0;
  }
  if (!strcmp(op, "mic.end")) {                    /* node: its track ended (stop()): the
                                                      microphone no more its, at once */
    NEED(1);
    { NODE(n, 0); if (n->kind == K_MICSRC && n->feed) { mic_detach(n->feed); wa_feed_pause(n->feed, 1); }
      if (n->kind == K_RTCSRC && n->feed) wa_feed_pause(n->feed, 1); }
    return 0;
  }
  if (!strcmp(op, "rtc.feed")) {                   /* node (a MediaStreamAudioDestinationNode),
                                                      a call's ring's token, on: the
                                                      node's sound sent in that call */
    NEED(3);
    { NODE(n, 0); if (n->kind != K_STREAMDST) return -1; if (rtc_feed(n, a->n[1], a->n[2] != 0) < 0) return -1; }
    return 0;
  }
  if (!strcmp(op, "buffer.new")) {                 /* channels, length, rate */
    struct pcm * p;
    struct buffer * b;
    NEED(3);
    if (a->n[0] < 1 || a->n[0] > WA_MAXCH || a->n[1] < 1 || a->n[1] > (1 << 28))
      return fail(o, "webaudio: a buffer of 1 to 32 channels");
    if (!(p = pcm_new((int)a->n[0], (long)a->n[1], a->n[2]))) return fail(o, "webaudio: out of memory");
    if (!(b = buffer_of(p, owner))) { pcm_drop(p); return fail(o, "webaudio: out of memory"); }
    put_n(o, b->o.id);
    return 0;
  }
  if (!strcmp(op, "buffer.info")) {                /* buffer: channels, length, rate */
    NEED(1);
    { BUF(b, 0); put_n(o, b->pcm->nch); put_n(o, (double)b->pcm->len); put_n(o, b->pcm->rate); }
    return 0;
  }
  if (!strcmp(op, "buffer.read")) {                /* buffer, channel, start, count: Float32 */
    NEED(4);
    {
      BUF(b, 0);
      int ch = (int)a->n[1];
      long at = (long)a->n[2], n = (long)a->n[3];
      if (ch < 0 || ch >= b->pcm->nch) return fail(o, "webaudio: no such channel");
      if (at < 0) at = 0;
      if (at > b->pcm->len) at = b->pcm->len;
      if (n < 0 || n > b->pcm->len - at) n = b->pcm->len - at;
      if (put_b(o, b->pcm->ch[ch] + at, (size_t)n * sizeof (float)) < 0) return fail(o, "webaudio: out of memory");
    }
    return 0;
  }
  if (!strcmp(op, "buffer.write")) {               /* buffer, channel, start; Float32 */
    NEED(3);
    {
      BUF(b, 0);
      int ch = (int)a->n[1];
      long at = (long)a->n[2], n;
      if (ch < 0 || ch >= b->pcm->nch) return fail(o, "webaudio: no such channel");
      if (a->nb < 1) return fail(o, "webaudio: no samples");
      if (b->pcm->refs > 1) {                      /* (a source holds these: new ones) */
        struct pcm * p = pcm_new(b->pcm->nch, b->pcm->len, b->pcm->rate);
        int k;
        if (!p) return fail(o, "webaudio: out of memory");
        for (k = 0; k < p->nch; k++) memcpy(p->ch[k], b->pcm->ch[k], (size_t)p->len * sizeof (float));
        pcm_drop(b->pcm);
        b->pcm = p;
      }
      if (at < 0) at = 0;
      n = (long)(a->blen[0] / 4);
      if (at > b->pcm->len) at = b->pcm->len;
      if (n > b->pcm->len - at) n = b->pcm->len - at;
      memcpy(b->pcm->ch[ch] + at, a->b[0], (size_t)n * sizeof (float));
    }
    return 0;
  }
  if (!strcmp(op, "buffer.free")) {
    NEED(1);
    { BUF(b, 0); pcm_drop(b->pcm); obj_remove(&b->o); free(b); }
    return 0;
  }
  if (!strcmp(op, "analyser.time") || !strcmp(op, "analyser.freq")) {   /* node, size, smoothing */
    NEED(2);
    {
      NODE(n, 0);
      int size = (int)a->n[1];
      if (n->kind != K_ANALYSER) return fail(o, "webaudio: not an analyser");
      if (size < 32 || size > AN_MAX || (size & (size - 1))) return fail(o, "webaudio: an fftSize");
      if (op[9] == 't') {
        static float x[AN_MAX];
        an_frames(n, x, size);
        if (put_b(o, x, (size_t)size * sizeof (float)) < 0) return fail(o, "webaudio: out of memory");
      }
      else {
        if (an_spectrum(n, size, a->nn > 2 ? a->n[2] : 0.8) < 0) return fail(o, "webaudio: out of memory");
        if (put_b(o, n->an_db, (size_t)size / 2 * sizeof (float)) < 0) return fail(o, "webaudio: out of memory");
      }
    }
    return 0;
  }
  if (!strcmp(op, "node.reduction")) {             /* node: a compressor's reduction, dB */
    NEED(1);
    { NODE(n, 0); put_n(o, n->reduction); }
    return 0;
  }
  if (!strcmp(op, "node.curve")) {                 /* node; the curve (Float32; none: none) */
    NEED(1);
    {
      NODE(n, 0);
      float * c = NULL;
      int len = a->nb > 0 ? (int)(a->blen[0] / 4) : 0;
      if (len > 0) {
        if (!(c = malloc((size_t)len * sizeof (float)))) return fail(o, "webaudio: out of memory");
        memcpy(c, a->b[0], (size_t)len * sizeof (float));
      }
      free(n->curve);
      n->curve = c;
      n->ncurve = len;
    }
    return 0;
  }
  if (!strcmp(op, "node.iir")) {                   /* node; feedforward, feedback (Float64) */
    NEED(1);
    {
      NODE(n, 0);
      int nb, na, k;
      double a0;
      if (a->nb < 2) return fail(o, "webaudio: an IIR filter's coefficients");
      nb = (int)(a->blen[0] / 8); na = (int)(a->blen[1] / 8);
      if (nb < 1 || nb > 20 || na < 1 || na > 20) return fail(o, "webaudio: 1 to 20 coefficients");
      memcpy(&a0, a->b[1], 8);
      if (a0 == 0) return fail(o, "webaudio: feedback[0] is 0");
      for (k = 0; k < nb; k++) { memcpy(&n->iir_b[k], a->b[0] + 8 * k, 8); n->iir_b[k] /= a0; }
      for (k = 0; k < na; k++) { memcpy(&n->iir_a[k], a->b[1] + 8 * k, 8); n->iir_a[k] /= a0; }
      n->iir_nb = nb; n->iir_na = na;
    }
    return 0;
  }
  if (!strcmp(op, "decode")) {                     /* rate; the file's bytes: a buffer */
    NEED(1);
    {
      const char * err;
      struct pcm * p;
      struct buffer * b;
      if (a->nb < 1) return fail(o, "webaudio: no data");
      if (!(p = decode(a->b[0], a->blen[0], a->n[0], &err))) {
        snprintf(o->errbuf, sizeof o->errbuf, "%s", err);
        return fail(o, o->errbuf);
      }
      if (!(b = buffer_of(p, owner))) { pcm_drop(p); return fail(o, "webaudio: out of memory"); }
      put_n(o, b->o.id);
    }
    return 0;
  }
  if (!strcmp(op, "script.take")) {                /* ctx: a script processor's buffer
                                                      (the earliest): node, its output's
                                                      frame, channels, frames; its
                                                      channels (Float32). None: nothing */
    NEED(1);
    {
      CTX(0);
      struct node * n, * best = NULL;
      struct sp_chunk * k;
      int ch;
      for (n = c->nodes; n; n = n->all)
        if (n->kind == K_SCRIPT && n->sp_nq && (!best || n->sp_q[n->sp_qh]->frame < best->sp_q[best->sp_qh]->frame)) best = n;
      if (!best) { c->script_ready = 0; return 0; }
      k = best->sp_q[best->sp_qh];
      best->sp_qh = (best->sp_qh + 1) % SP_MAXQ;
      best->sp_nq--;
      put_n(o, best->o.id);
      put_n(o, (double)(k->frame + best->sp_delay));
      put_n(o, best->sp_nin);
      put_n(o, best->sp_size);
      for (ch = 0; ch < best->sp_nin; ch++)
        if (put_b(o, k->x + (size_t)ch * best->sp_size, (size_t)best->sp_size * sizeof (float)) < 0) { free(k); return fail(o, "webaudio: out of memory"); }
      free(k);
    }
    return 0;
  }
  if (!strcmp(op, "script.put")) {                 /* node, frame; its output's channels (Float32) */
    NEED(2);
    {
      NODE(n, 0);
      long long at = (long long)a->n[1], i, from, to;
      int ch;
      if (n->kind != K_SCRIPT) return fail(o, "webaudio: not a script processor");
      if (!n->sp_out) return 0;
      /* (frames already played, or past the ring: not kept) */
      from = at > n->sp_read ? at : n->sp_read;
      to = at + n->sp_size;
      if (to > n->sp_read + n->sp_ring) to = n->sp_read + n->sp_ring;
      for (ch = 0; ch < a->nb && ch < n->sp_nout; ch++) {
        long long len = a->blen[ch] / sizeof (float);
        float * r = n->sp_out + (size_t)ch * n->sp_ring;
        for (i = from; i < to && i - at < len; i++) memcpy(&r[i % n->sp_ring], a->b[ch] + 4 * (i - at), 4);
      }
    }
    return 0;
  }
  if (!strcmp(op, "node.free")) {                  /* (the script dropped it) */
    NEED(1);
    { NODE(n, 0); if (n != n->ctx->dest) { struct node ** pp = &n->ctx->nodes; while (*pp && *pp != n) pp = &(*pp)->all; if (*pp) *pp = n->all; node_free(n); } }
    return 0;
  }
  snprintf(o->errbuf, sizeof o->errbuf, "webaudio: no operation %s", op);
  o->error = o->errbuf;
  return -1;
}

/* a group's contexts and buffers freed (its page gone) */
static void forget(int owner, int group)
{
  int i;
  for (i = 0; i < NHASH; i++) {
    struct obj ** p = &table[i];
    while (*p) {
      struct obj * x = *p;
      if (x->owner == owner && x->group == group && x->type == O_CTX) { ctx_free((struct ctx *)x); p = &table[i]; continue; }
      p = &x->next;
    }
  }
  for (i = 0; i < NHASH; i++) {
    struct obj ** p = &table[i];
    while (*p) {
      struct obj * x = *p;
      if (x->owner == owner && x->group == group && x->type == O_BUF) {
        *p = x->next;
        pcm_drop(((struct buffer *)x)->pcm);
        free(x);
        continue;
      }
      p = &x->next;
    }
  }
}

/* the realtime contexts that run: quanta rendered while their sink has
   room, as 16-bit stereo (1.2: rendering ahead of the output by the
   sink's room, its latency) */
int wa_turn(void)
{
  struct ctx * c;
  int any = 0;
  for (c = rt_list; c; c = c->rt_next) {
    unsigned int room;
    if (!c->running || !sink_ops) continue;
    any = 1;
    if (!c->sink && !(c->sink = sink_ops->open((int)c->rate))) continue;
    room = sink_ops->room(c->sink);
    while (room >= Q) {
      short pcm[2 * Q];
      const float * out = render_quantum(c);
      int k = c->dest->out[0].ch, i;
      for (i = 0; i < Q; i++) {
        float l = out[i], r = k > 1 ? out[Q + i] : l;
        l = l > 1 ? 1 : l < -1 ? -1 : l;
        r = r > 1 ? 1 : r < -1 ? -1 : r;
        pcm[2 * i] = (short)lrintf(l * 32767);
        pcm[2 * i + 1] = (short)lrintf(r * 32767);
      }
      sink_ops->write(c->sink, pcm, Q);
      room -= Q;
    }
    /* (the events wholly past, a game's thousands, folded) */
    {
      struct node * n;
      double t = (double)c->quantum * Q / c->rate;
      int i;
      for (n = c->nodes; n; n = n->all) for (i = 0; i < n->nparam; i++) if (n->param[i]->nev > 8) ev_compact(n->param[i], t);
    }
  }
  return any;
}
