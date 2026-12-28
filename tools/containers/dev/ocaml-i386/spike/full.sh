#!/bin/sh
# full.sh: fresh work tree, build everything, run the testsuite
cd "$(dirname "$0")/.."
rm -rf work && cp -a src-5.5.2 work && sh strand/apply.sh work || exit 1
for st in world opt opt.opt; do
  sh strand/build.sh $st
  grep -q "make: \*\*\*" build-$st.log && { echo "build $st failed"; exit 1; }
done
sh strand/tests.sh
