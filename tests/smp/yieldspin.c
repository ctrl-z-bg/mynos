/* yieldspin: threads calling sched_yield in a loop (mynos-5xe5), on
   several processors. x86-64 answers a yield with every ready thread
   running already without the big lock: what it must not cost the
   others, and what it must still do.
     1. another thread's system calls, with one yielding flat out beside
        them, as fast as with it asleep (3 times slower at most; before,
        every one of them found the lock taken: many times slower)
     2. a signal sent to a thread yielding in a loop: handled at once
     3. a child whose threads all yield in a loop: ended by SIGKILL at once
     4. more threads yielding than processors: each gets its turns
   Booted on its own (tools/run-tests.sh, lane a). */
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>
#include <sys/wait.h>

static int failures;
static void check(const char * what, int ok)
{
  printf("%s %s\n", ok ? "ok  " : "FAIL", what);
  if (!ok) failures++;
}

static double now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

static volatile int stop, got, asleep_done;

static void * yielder(void * v)
{
  (void)v;
  while (!stop) sched_yield();
  return NULL;
}

static double calls(int n)
{
  double t0 = now();
  int k;
  for (k = 0; k < n; k++) getppid();
  return now() - t0;
}

static void on_usr1(int s) { (void)s; got = 1; }

static void * yield_till_signal(void * v)
{
  (void)v;
  while (!got && !stop) sched_yield();
  return NULL;
}

#define MANY 8
static struct { volatile unsigned long n; char pad[120]; } turns[MANY];
static void * counting_yielder(void * v)
{
  int i = (int)(long)v;
  while (!stop) { turns[i].n++; sched_yield(); }
  return NULL;
}

int main(void)
{
  pthread_t t[MANY];
  double alone, beside;
  int i, st;
  pid_t pid;
  long cpus = sysconf(_SC_NPROCESSORS_ONLN);
  setvbuf(stdout, NULL, _IOLBF, 0);
  printf("yieldspin: %ld processors\n", cpus);

  check("sched_yield: 0", sched_yield() == 0);

  /* 1 */
  calls(20000);
  alone = calls(200000);
  stop = 0;
  pthread_create(&t[0], NULL, yielder, NULL);
  usleep(50000);
  beside = calls(200000);
  stop = 1;
  pthread_join(t[0], NULL);
  printf("yieldspin: 200000 calls alone %.0f ms, beside a thread yielding %.0f ms\n", alone * 1000, beside * 1000);
  check("another thread's calls, one yielding flat out beside them: 3 times slower at most", beside < 3 * alone + 0.02);

  /* 2 */
  {
    struct sigaction a = { 0 };
    double t0, t1 = 0;
    a.sa_handler = on_usr1;
    sigaction(SIGUSR1, &a, NULL);
    got = 0; stop = 0;
    pthread_create(&t[0], NULL, yield_till_signal, NULL);
    usleep(50000);
    t0 = now();
    pthread_kill(t[0], SIGUSR1);
    while (!got && now() - t0 < 2) usleep(1000);
    if (got) t1 = now();
    stop = 1;
    pthread_join(t[0], NULL);
    printf("yieldspin: the signal handled after %.1f ms\n", got ? (t1 - t0) * 1000 : -1.0);
    check("a signal to a thread yielding in a loop: handled within 100 ms", got && t1 - t0 < 0.1);
  }

  /* 3 */
  if ((pid = fork()) == 0) {
    stop = 0;
    for (i = 0; i < 4; i++) pthread_create(&t[i], NULL, yielder, NULL);
    yielder(NULL);
    _exit(0);
  }
  {
    double t0, t1;
    usleep(200000);
    t0 = now();
    kill(pid, SIGKILL);
    t1 = waitpid(pid, &st, 0) == pid ? now() : 0;
    printf("yieldspin: the child ended after %.1f ms\n", t1 ? (t1 - t0) * 1000 : -1.0);
    check("a child whose threads all yield in a loop: ended by SIGKILL within 200 ms",
          t1 && WIFSIGNALED(st) && WTERMSIG(st) == SIGKILL && t1 - t0 < 0.2);
  }

  /* 4 */
  {
    unsigned long least = ~0UL, most = 0;
    stop = 0;
    for (i = 0; i < MANY; i++) pthread_create(&t[i], NULL, counting_yielder, (void *)(long)i);
    sleep(1);
    stop = 1;
    for (i = 0; i < MANY; i++) {
      pthread_join(t[i], NULL);
      if (turns[i].n < least) least = turns[i].n;
      if (turns[i].n > most) most = turns[i].n;
    }
    printf("yieldspin: %d threads yielding, turns from %lu to %lu\n", MANY, least, most);
    check("more threads yielding than processors: each had its turns (a twentieth of the most at least)",
          least > 0 && least * 20 >= most);
  }

  printf(failures ? "yieldspin: SOME CHECKS FAILED\n" : "yieldspin: all checks passed\n");
  return failures != 0;
}
