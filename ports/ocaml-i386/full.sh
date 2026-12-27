#!/bin/sh
# full.sh: fresh work tree, build everything, run the testsuite
cd "$(dirname "$0")/.."
sh strand/apply.sh || exit 1
for st in world opt opt.opt; do
  sh strand/build.sh $st
  grep -q "make: \*\*\*" build-$st.log && { echo "build $st failed"; exit 1; }
done
sh strand/tests.sh
