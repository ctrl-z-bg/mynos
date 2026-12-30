/* The futex's times (mynos-7wqy.54), in nanoseconds, the median of 9 rounds:

     wake, private       FUTEX_WAKE of a word nobody waits on, and
     wake, shared        without FUTEX_PRIVATE, on memory processes share
     wake among 100      the same, private, with 100 threads asleep elsewhere
     two threads         a turn and back between two threads, by semaphores
     two processes       the same between a process and its child (needs the
                         kernel of 2026-12-30: before, it waits for ever, so
                         only with an argument)

   Run as a module: tools/run-qemu.sh services/registry/registry
   services/fs/memrofs/memrofsd "tests/bench/futexes /futexes" ... */
#include <pthread.h>
#include <semaphore.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define WAIT 0
#define WAKE 1
#define PRIVATE 128
#define ROUNDS 9

static int words[1024] __attribute__((aligned(4096)));
static struct { sem_t a, b; int n; } * p;

static double now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e9 + t.tv_nsec;
}

static int by_value(const void * a, const void * b)
{
  double x = *(const double *)a, y = *(const double *)b;
  return x < y ? -1 : x > y;
}

static double wakes(int * w, int flag)
{
  int i, n = 200000;
  double t;
  *w = 0;                    /* (its page there) */
  t = now();
  for (i = 0; i < n; i++) syscall(SYS_futex, w, WAKE | flag, 1, NULL, NULL, 0);
  return (now() - t) / n;
}

static void * other(void * v)
{
  int i;
  (void)v;
  for (i = 0; i < p->n; i++) { sem_wait(&p->a); sem_post(&p->b); }
  return NULL;
}

static double turns(int process)
{
  pthread_t th;
  pid_t pid = 0;
  double t;
  int i;
  p->n = 20000;
  sem_init(&p->a, process, 0); sem_init(&p->b, process, 0);
  if (process) { if ((pid = fork()) == 0) { other(NULL); _exit(0); } }
  else pthread_create(&th, NULL, other, NULL);
  t = now();
  for (i = 0; i < p->n; i++) { sem_post(&p->a); sem_wait(&p->b); }
  t = (now() - t) / p->n;
  if (process) waitpid(pid, NULL, 0); else pthread_join(th, NULL);
  return t;
}

static void * asleep(void * v) { syscall(SYS_futex, v, WAIT | PRIVATE, 0, NULL, NULL, 0); return NULL; }

static void say(const char * what, double (*f)(void))
{
  double r[ROUNDS];
  int i;
  for (i = 0; i < ROUNDS; i++) r[i] = f();
  qsort(r, ROUNDS, sizeof *r, by_value);
  fprintf(stderr, "futexes: %-18s %8.0f ns\n", what, r[ROUNDS / 2]);
}

static double wake_private(void) { return wakes(words, PRIVATE); }
static double wake_shared(void) { return wakes(&p->n, 0); }
static double two_threads(void) { return turns(0); }
static double two_processes(void) { return turns(1); }

int main(int argc, char ** argv)
{
  pthread_t th;
  pthread_attr_t a;
  int i;
  p = mmap(NULL, sizeof *p, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
  if (p == MAP_FAILED) { fprintf(stderr, "futexes: no shared memory\n"); return 1; }
  say("wake, private", wake_private);
  say("wake, shared", wake_shared);
  say("two threads", two_threads);
  if (argc > 1) say("two processes", two_processes);
  pthread_attr_init(&a);
  pthread_attr_setstacksize(&a, 16384);
  for (i = 0; i < 100; i++) if (pthread_create(&th, &a, asleep, &words[8 + i])) break;
  usleep(200000);
  say("wake among 100", wake_private);
  say("  two threads", two_threads);
  fprintf(stderr, "futexes: over (%d threads asleep)\n", i);
  _exit(0);
}
