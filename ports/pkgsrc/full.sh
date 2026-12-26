#!/bin/bash
# In the mynos-dosbox container: the trial from scratch, timed (the sources
# already in distfiles). pkgsrc's tree keeps its patches (mk/, curl,
# editline); the old bootstrap and cross root are moved aside.
set -u
cd /t
t0=$(date +%s); stamp() { echo "$1 $(( $(date +%s) - t0 )) s" >> /t/full.times; }
: > /t/full.times
rm -rf old; mkdir old; mv pkg bootwork cross-destdir tooldir old/ 2>/dev/null
cd pkgsrc; rm -rf */*/work */*/work.MyNOS-2.0-x86_64 packages packages.MyNOS-2.0-x86_64; cd ..
(cd pkgsrc/bootstrap && ./bootstrap --unprivileged --prefix /t/pkg --workdir /t/bootwork --make-jobs 16 > /t/full-bootstrap.log 2>&1)
stamp "bootstrap exit $?"
{ echo; cat mk.conf.mynos; } >> pkg/etc/mk.conf
sh tooldir.sh /t/tooldir /t/cross-destdir > /dev/null; stamp "tooldir exit $?"
export PATH=/t/pkg/bin:/t/pkg/sbin:$PATH TAR_OPTIONS=--no-same-owner
for p in devel/zlib lang/lua54 misc/less devel/git-base; do
  (cd pkgsrc/$p && bmake package > /t/full-$(basename $p).log 2>&1); stamp "$p exit $?"
done
du -sh pkgsrc/distfiles pkg cross-destdir/usr/local pkgsrc/packages pkgsrc/packages.MyNOS-2.0-x86_64 >> /t/full.times 2>&1
du -sch pkgsrc/*/*/work pkgsrc/*/*/work.MyNOS-2.0-x86_64 2>/dev/null | tail -1 >> /t/full.times
ls pkgsrc/packages/All | wc -l >> /t/full.times; ls pkgsrc/packages.MyNOS-2.0-x86_64/All | wc -l >> /t/full.times
echo done >> /t/full.times
