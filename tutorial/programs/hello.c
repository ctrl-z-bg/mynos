/*
 * hello: the tutorial's program for step 7, the system calls. An ordinary
 * C program, built with musl for Linux i386: every library call below
 * ends in an int $0x80, which MyNOS's kernel answers as Linux would.
 *
 * printf      writev (146), after ioctl (54) to see if stdout is a terminal
 * getpid      getpid (20), getppid (64)
 * the clock   clock_gettime64 (403)
 * fork        fork (2): a copy of the process, its pages shared until written
 * waitpid     wait4 (114): the parent waits for the child's end
 * a thread    clone (120), and futex (240) for pthread_join
 * sleeping    clock_nanosleep64 (407)
 * exit        exit_group (252)
 *
 * Between them, both processes compute for a while (work), so that the
 * scheduler switches between them: musl's memmove of a buffer onto
 * itself, one byte up, copies backwards, with the direction flag set.
 */

#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static char buf[65536];

static void work(void) {
  int i;
  for (i = 0; i < 300; i++)
    memmove(buf + 1, buf, sizeof buf - 1);
  printf("hello: pid %d has moved 64 KB 300 times\n", getpid());
}

static void * thread(void * arg) {
  printf("hello: a thread of pid %d says %s\n", getpid(), (char *)arg);
  return NULL;
}

int main(int argc, char ** argv) {
  struct timespec now, nap = { 0, 50 * 1000000 };
  pthread_t t;
  pid_t child;
  int status;

  clock_gettime(CLOCK_REALTIME, &now);
  printf("hello: pid %d, %d arguments, %lld seconds since 1970\n",
         getpid(), argc, (long long)now.tv_sec);

  pthread_create(&t, NULL, thread, "hi");
  pthread_join(t, NULL);

  child = fork();
  if (child == 0) {
    printf("hello: the child, pid %d, of pid %d\n", getpid(), getppid());
    work();
    printf("hello: the child sleeps 50 ms\n");
    nanosleep(&nap, NULL);
    return 7;
  }
  work();
  waitpid(child, &status, 0);
  printf("hello: child %d ended with %d\n", child, WEXITSTATUS(status));
  return 0;
}
