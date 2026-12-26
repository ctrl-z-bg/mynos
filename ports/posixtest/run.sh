#!/bin/sh
# In MyNOX: the Open POSIX Test Suite's programs, each with a time limit;
# a line per test on the console and in RESULTS (its result code:
# 0 PASS, 1 FAIL, 2 UNRESOLVED, 3 not used, 4 UNSUPPORTED, 5 UNTESTED;
# killed by the limit TIMEOUT, another code or a signal CRASH).
cd "$(dirname "$0")"; out=${1:-/home/user/ops-results.txt}; limit=${LIMIT:-30}
# ONLY=WORDS: the tests whose path has one of them (ONLY="sigaction mmap")
: > $out
for t in $(find conformance -name '*.run-test' | sort | if [ -n "${ONLY:-}" ]; then grep -E "$(echo "$ONLY" | tr ' ' '|')"; else cat; fi); do
  d=${t%/*}; n=${t#conformance/interfaces/}; n=${n%.run-test}
  (cd $d && timeout $limit ./${t##*/} > /dev/null 2>&1 < /dev/null); c=$?
  case $c in 0) r=PASS ;; 1) r=FAIL ;; 2) r=UNRESOLVED ;; 4) r=UNSUPPORTED ;; 5) r=UNTESTED ;;
    124|143|137) r=TIMEOUT ;; *) r=CRASH-$c ;; esac
  echo "ops: $r $n" | tee -a $out
done
sync
echo "ops-summary: $(cut -d' ' -f2 $out | sed 's/CRASH-.*/CRASH/' | sort | uniq -c | tr '\n' ' ')"
