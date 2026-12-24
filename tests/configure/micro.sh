#!/bin/sh
# What configure's operations cost one by one (mynos-7wqy.3), each N times
# in BusyBox's ash, in /tmp: the time of each, in microseconds. Run by
# tools/configure-time.sh on MyNOX and on Linux alike.
n=${1:-500}
cd /tmp
t() {   # NAME COMMAND-LOOP
  s=$( { /usr/bin/time -p sh -c "$2" > /dev/null; } 2>&1 | sed -n 's/^real //p')
  echo "cfg: micro $1: $(echo "$s $n" | awk '{printf "%d us", $1 * 1000000 / $2}')"
}
loop="i=0; while [ \$i -lt $n ]; do"
t "fork (a subshell)"        "$loop ( : ); i=\$((i+1)); done"
t "fork and exec (true)"     "$loop /bin/true; i=\$((i+1)); done"
t "a pipe of two programs"   "$loop echo x | /bin/cat; i=\$((i+1)); done"
t "create, write, close"     "$loop echo x > f\$i; i=\$((i+1)); done"
t "stat (test -e)"           "$loop [ -e f\$i ]; i=\$((i+1)); done"
t "open, read, close (read)" "$loop read l < f\$i; i=\$((i+1)); done"
t "unlink (rm, one program)" "/bin/rm -f f*"
t "sh -c, nothing to do"     "$loop sh -c :; i=\$((i+1)); done"
