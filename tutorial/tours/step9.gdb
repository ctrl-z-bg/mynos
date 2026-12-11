# Step 9's tour: the whole system, booted (tour.sh let it run first),
# seen from the kernel's tables
set filename-display basename

echo \n== 1. Where the processor is: everything waits, and the idle thread\n
echo ==    (process 0, the end of main) halts until the next interrupt\n
printf "pid %d, at ", currThread->pid
info symbol $pc
printf "%u ticks since the PIT started: %u.%03u s\n", timerTicks, timerTicks / 1000, timerTicks % 1000

echo \n== 2. The processes: pid, program, threads, CPU time (ticks of 1 ms)\n
set $i = 0
while $i < numProcess
  if processTable[$i] && processTable[$i]->isAlive
    printf "%4d  %-12s %3u threads  %6u ticks\n", processTable[$i]->pid, processTable[$i]->name, processTable[$i]->numThreads, processTable[$i]->cpuTicks
  end
  set $i = $i + 1
end
echo == (pid 1 is ocamlrun running init.byte: init. pid 0's ticks are the\n
echo ==    idle time. The missing pids have ended: their service found no\n
echo ==    hardware, or its work was done)\n

echo \n== 3. The ports, and who owns them (0: the registry's, well known)\n
set $i = 0
while $i < 64
  set $port = 'port.c'::pTable.table[$i]
  if $port
    printf "port %3d  owner %3d %s\n", $port->id, $port->owner, processTable[$port->owner % 1000]->name
  end
  set $i = $i + 1
end

echo \n== 4. The channels open now: who talks to whom\n
set $i = 0
set $n = 0
while $i < 4096
  set $chan = 'channel.c'::cTable.table[$i]
  if $chan
    set $a = $chan->c1->receiver
    set $b = $chan->c2->receiver
    printf "ends %4d/%-4d  %-10s <-> %s\n", $chan->id, $chan->id + 1, $a > 0 ? processTable[$a % 1000]->name : "(freed)", $b > 0 ? processTable[$b % 1000]->name : "(freed)"
    set $n = $n + 1
  end
  set $i = $i + 1
end
printf "%d channels\n", $n
