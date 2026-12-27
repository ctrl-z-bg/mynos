/* A dynamic program with no thread-local data of its own, for tests/dyn
   (mynos-7wqy.39): the libc's own TLS is then its only module. It opens
   argv[1] (a symbolic link), has a handler run in the signal thread (a
   signal from its child while it is busy), sets an alternate stack.
   0 if all went right, else which did not. */
#include <fcntl.h>
#include <signal.h>
#include <time.h>
#include <unistd.h>
#include <sys/wait.h>

static volatile sig_atomic_t came;
static void on(int sig) { (void)sig; came = 1; }

int main(int argc, char ** argv)
{
  static char alt[16384];
  stack_t ss = { .ss_sp = alt, .ss_size = sizeof alt }, was;
  struct timespec t0, t;
  char b[4] = { 0 };
  int fd, pid, st;
  if (argc < 2 || (fd = open(argv[1], O_RDONLY)) < 0 || read(fd, b, 4) != 4 || b[1] != 'E') return 1;
  close(fd);
  signal(SIGUSR1, on);
  if ((pid = fork()) == 0) { usleep(50000); kill(getppid(), SIGUSR1); _exit(0); }
  clock_gettime(CLOCK_MONOTONIC, &t0);
  do clock_gettime(CLOCK_MONOTONIC, &t); while (!came && t.tv_sec - t0.tv_sec < 3);
  waitpid(pid, &st, 0);
  if (!came) return 2;
  if (sigaltstack(&ss, NULL) != 0 || sigaltstack(NULL, &was) != 0 || was.ss_sp != alt) return 3;
  return 0;
}
