# The Open POSIX Test Suite for MyNOS (mynos-7wqy.27)

LTP's `testcases/open_posix_testsuite` (release 20260930): conformance tests
of threads, signals, timers, clocks, semaphores, message queues, shared
memory, `mmap`, asynchronous I/O, scheduling; each a program that answers
with a code. Fetched and its hash checked, never kept here (GPL 2).

    ports/posixtest/build.sh [ARCH]     its programs, with MyNOS's compilers
    ports/posixtest/test.sh             run in MyNOX x86-64 (KVM if it can)

`run.sh` runs in MyNOX: each program with a time limit (30 s), a line per
test on the console, `ops: RESULT NAME`; the codes are the suite's
(`Documentation/HOWTO_ResultCodes`): PASS, FAIL, UNRESOLVED (the test could
not set up what it needed), UNSUPPORTED (an optional part MyNOS does not
say it has), UNTESTED; TIMEOUT, killed by the limit; CRASH, any other end.

## The first run (2026-12-26, next 1ae0b141, MyNOX x86-64, KVM)

1,609 programs built (a dozen did not: glibc's extensions, POSIX options
MyNOS does not declare); the whole run 50 minutes.

| | PASS | FAIL | UNRESOLVED | CRASH | TIMEOUT | UNSUPPORTED | UNTESTED |
|---|---|---|---|---|---|---|---|
| all | 1002 | 231 | 249 | 39 | 28 | 29 | 31 |
| sigaction | 393 | 80 | 2 | 26 | | | |
| pthread_* | 247 | 24 | 52 | 8 | 18 | 10 | 20 |
| mq_* (message queues) | 5 | 42 | 80 | | | | |
| clock*, timer_* | 64 | 20 | 17 | | | | |
| sched_* | 11 | 20 | 18 | 1 | | 15 | 2 |
| sem_*, shm_* | 57 | 10 | 38 | | | | 3 |
| mmap, munmap, mlock* | 29 | 11 | 14 | 2 | | 1 | |
| aio_*, lio_listio | 40 | 8 | 7 | | 8 | 3 | 6 |

The strings, times and signal sets pass whole. Where it does not, what
MyNOS has not (message queues, memory locks, scheduling policies, setting
the clock) and what it does otherwise (signals: `sigaction`'s flags and
their order with handlers) are told apart in the beads opened from it.
