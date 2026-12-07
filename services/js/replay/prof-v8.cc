/* A sampler for jsd-v8's replay on Linux (rr.c, -DPROF): a timer of the
   serving thread's, and at each tick V8's own walk of the stack
   (GetStackSample); the names of the code by V8's JIT events. Not V8's
   --prof: its log reads the clock, which the replay answers from the
   recording, and the page then goes another way (52 of 349 answers the
   same, errors that never were). Believe a profile only with all the
   answers the same.
   JSD_PROF: the file written, lines of
     A SEQ START LEN NAME      code made (JS:..., a builtin, a stub)
     M SEQ FROM TO LEN         code moved
     S SEQ REQUEST STATE PC FRAME...
   (SEQ: events before it), read by prof-v8.py. */
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>
#include <string>
#include <vector>
#include "v8.h"
#include "v8-unwinder.h"

extern "C" { int js_prof_on; int js_prof_request; void js_prof_start(void); void js_prof_dump(const char *); }

namespace {
const int DEPTH = 100, ROOM = 200000;
struct Event { char k; uintptr_t a, b; size_t len; std::string name; };
struct Sample { int seq, request, state, n; void * pc; void * f[DEPTH]; };
std::vector<Event> events;
volatile int nevents;
Sample * samples;
volatile int nsamples;

void on_code(const v8::JitCodeEvent * e)
{
  if (e->type == v8::JitCodeEvent::CODE_ADDED)
    events.push_back({ 'A', (uintptr_t)e->code_start, 0, e->code_len, std::string(e->name.str, e->name.len) });
  else if (e->type == v8::JitCodeEvent::CODE_MOVED)
    events.push_back({ 'M', (uintptr_t)e->code_start, (uintptr_t)e->new_code_start, e->code_len, "" });
  nevents = (int)events.size();
}

void tick(int, siginfo_t *, void * u)
{
  if (!js_prof_on || nsamples >= ROOM) return;
  const greg_t * g = ((ucontext_t *)u)->uc_mcontext.gregs;
  Sample * s = &samples[nsamples];
  s->seq = nevents; s->request = js_prof_request; s->pc = (void *)g[REG_RIP]; s->n = 0; s->state = -1;
  v8::Isolate * iso = v8::Isolate::TryGetCurrent();
  if (iso) {
    v8::RegisterState r;
    v8::SampleInfo i;
    r.pc = (void *)g[REG_RIP]; r.sp = (void *)g[REG_RSP]; r.fp = (void *)g[REG_RBP];
    iso->GetStackSample(r, s->f, DEPTH, &i);
    s->n = (int)i.frames_count; s->state = (int)i.vm_state;
  }
  nsamples = nsamples + 1;
}
}

/* (jsd-v8's call of v8::Isolate::New, its name changed by objcopy) */
extern "C" v8::Isolate * rr_isolate_new(const v8::Isolate::CreateParams & p)
{
  v8::Isolate::CreateParams & q = const_cast<v8::Isolate::CreateParams &>(p);
  q.code_event_handler = on_code;
  return v8::Isolate::New(q);
}

void js_prof_start(void)
{
  struct { union { int i; void * p; } value; int signo, notify, tid; char pad[64]; } ev;
  struct sigaction a;
  struct itimerspec t;
  const char * us = getenv("JSD_US");
  int id;
  samples = (Sample *)malloc(ROOM * sizeof *samples);
  memset(&a, 0, sizeof a);
  a.sa_sigaction = tick; a.sa_flags = SA_SIGINFO | SA_RESTART;
  sigaction(SIGPROF, &a, nullptr);
  memset(&ev, 0, sizeof ev);
  ev.signo = SIGPROF; ev.notify = 4 /* SIGEV_THREAD_ID */; ev.tid = (int)syscall(SYS_gettid);
  if (syscall(SYS_timer_create, CLOCK_MONOTONIC, &ev, &id)) { perror("timer_create"); exit(1); }
  t.it_interval.tv_sec = 0; t.it_interval.tv_nsec = (us ? atol(us) : 200) * 1000; t.it_value = t.it_interval;
  if (syscall(SYS_timer_settime, id, 0, &t, nullptr)) { perror("timer_settime"); exit(1); }
}

void js_prof_dump(const char * name)
{
  js_prof_on = 0;
  FILE * f = name ? fopen(name, "w") : nullptr;
  if (!f) return;
  for (size_t i = 0; i < events.size(); i++) {
    const Event & e = events[i];
    if (e.k == 'A') {
      std::string n = e.name;
      for (char & c : n) if (c == '\n' || c == '\r') c = ' ';
      fprintf(f, "A %zu %lx %zu %s\n", i, (unsigned long)e.a, e.len, n.c_str());
    } else fprintf(f, "M %zu %lx %lx %zu\n", i, (unsigned long)e.a, (unsigned long)e.b, e.len);
  }
  for (int i = 0; i < nsamples; i++) {
    fprintf(f, "S %d %d %d %lx", samples[i].seq, samples[i].request, samples[i].state, (unsigned long)samples[i].pc);
    for (int k = 0; k < samples[i].n; k++) fprintf(f, " %lx", (unsigned long)samples[i].f[k]);
    fputc('\n', f);
  }
  fclose(f);
  printf("sampled %d times, %d code events, in %s\n", nsamples, nevents, name);
}
