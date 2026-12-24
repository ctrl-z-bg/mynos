# What several processors cost, and gain (mynos-er6r)

The programs of the measures made on 2026-12-24 on this branch, x86-64 under
KVM, each machine on processors of its own; run by hand (each `*init.ml` is
the init of a RAM disk with mountd, tmpfs, BusyBox and what it names).

- `ipinit.ml`: pipes of small writes (`bc | bc`, `seq | dd bs=1`), a hundred
  short pipelines, then `tests/bench/bench`.
- `fan.c`, `fninit.ml`: one to four programs told together, each with 200 us
  or 2 ms of work: the case the first prototype made twice as slow, and no
  check of the suite sees.
- `stinit.ml`: streams (`cat | gzip | md5sum`...). Today's kernel gives the
  same one 0.21 or 0.41 s from one run to the next: compare medians, with the
  kernels exchanged between the processors.
- `ssinit.ml`, `pp.ml`: a minute of all of it at once, four processors on
  one of the host's: whether a wake-up is lost.
