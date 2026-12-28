#!/bin/sh
# No new "/home/user" in the code (mynos-t6ra.13): a home is /home/NAME, in the
# list of /etc/users; a program asks HOME (Users.home ()), and /home/user is a
# second name of it, for the programs from before. Those that still have it
# written in are in tools/homes.txt, with how many lines (comments left out):
# the counts only go down.
# Usage: tools/check-homes.sh          (exit 1: a new one, said where)
# (host/: copies that "make test" makes)
#        tools/check-homes.sh -w       tools/homes.txt written again, after one is removed
cd "$(dirname "$0")/.." || exit 1
count() {
  grep -rn --exclude-dir=host --include=*.ml --include=*.c '"[^"]*/home/user' gui sh shell init pkg services mynos-lib packages euterpe orpheus ariadne displayinfo |
    grep -v '^[^:]*:[0-9]*: *\((\*\|/\*\|\*\)' | cut -d: -f1 | sort | uniq -c | awk '{ print $2, $1 }'
}
[ "$1" = -w ] && { count > tools/homes.txt; exit; }
count | awk 'NR == FNR { had[$1] = $2; next }
  $2 > had[$1] + 0 { print $1 ": /home/user written in " $2 " lines (it was " had[$1] + 0 "): use HOME, Users.home ()"; bad = 1 }
  END { exit bad }' tools/homes.txt -
