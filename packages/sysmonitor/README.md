# sysmonitor

The system at work, in a window, updated once a second:

- the processors' load (all of them together: on x86-64 and the
  Raspberry Pis MyNOS runs on several, and the title says how many) and
  the memory in use, each with a graph of its last two minutes; under
  the processors' graph, each one's load (`CPU0`, `CPU1`, ...) as a bar;
- the file systems, `/` (the RAM disk), `/tmp` and `/home/user`: used and
  total space;
- on a Raspberry Pi, its ARM clock (now, of its maximum), its temperature
  and whether it throttled: under-voltage, the clock capped, throttling,
  the temperature limit, now or since boot (in red: the Pi slowed itself,
  a weak power supply or heat). From the firmware, through pistatd;
- a table of the processes: pid, name, CPU (% of one processor in the
  last second), memory (its pages in memory, the RAM disk's apart),
  threads, page faults a second, and the services it serves. A process
  whose threads run on several processors at once can pass 100%. A click on
  a column's title sorts by it (CPU, memory, pid, name, faults).

A click on a row selects a process; **End process**, clicked twice,
ends it (as `kill`: not a driver, unless sysmonitor could start one).
Ending a service is allowed and shown: `init` starts it again.
With a driver selected, **Its devices** opens the system's Hardware
window on it: what it drives, its last lines (a MyNOS older than January
2027 has that window without the drivers, or not at all: then no button).

The numbers are the kernel's, through system call 38
(`Mynos.process_stats`): CPU time in ticks of 10 ms, memory in pages of
4 KB, page faults as `ps -f` counts them; each processor's load from
the kernel's counters of its idle time, in cycles (the module `Cpus`,
whose primitive came after MyNOS 1.0.2: sysmonitor 1.2 needs a MyNOS as
new, and `pkg` says so on an older one).

Start it from the menu's Applications, or with `sysmonitor &` in a
Terminal.
