#!/bin/sh
# In the mynos-test container, /mynos the mynox tree: a MyNOX disk whose
# /usr/local has a repository of pkgsrc's python313 and what it needs
# (mynos-7wqy.40), and pkg.byte, for tryboot-python.sh
set -eu
W=/t/try-py; rm -rf $W; mkdir -p $W/from $W/repo
cd /mynos
mcopy -s -n -i tests/fat/fat16.img ::/* $W/from/ 2>/dev/null || true
A=/t/pkgsrc/packages.MyNOS-2.0-x86_64/All
want="python313"; have=
while [ -n "$want" ]; do
  set -- $want; p=$1; shift; want="$*"
  case " $have " in *" $p "*) continue ;; esac
  f=$(ls $A/$p-[0-9]*.tgz | head -1); have="$have $p"
  for d in $(tar -xOzf $f +CONTENTS | sed -n 's/^@pkgdep //p' | sed 's/[<>=].*//; s/-\[.*//; s/-[0-9][^-]*{.*//; s/^{\([^,}]*\).*/\1/'); do want="$want $d"; done
done
echo "packages:$have"
tools/pkg-build-pkgsrc.sh $W/repo $(for p in $have; do ls $A/$p-[0-9]*.tgz | head -1; done) | tail -1
cp build/x86_64/tree/pkg/pkg.byte $W/repo/; cp /mynos/ports/pkgsrc/python-check.py $W/repo/t.py
mkdir -p $W/from/local; cp -a $W/repo $W/from/local/repo
du -sh $W/from/local/repo
tools/ext2-disk.py make $W/disk.img 768 $W/from | tail -1
