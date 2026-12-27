#!/bin/bash
# In the mynos-dosbox container, after full.sh: the same packages again with
# shared libraries (MYNOS_SHARED=yes, mynos-7wqy.39), timed. The build
# machine's tools (/t/pkg) are kept; MyNOS's side is made again: the static
# run's cross root, tool folder and packages are moved to /t/static (once),
# its work folders removed. ./full-dyn.sh static puts the static run back.
set -u
cd /t
export PATH=/t/pkg/bin:/t/pkg/sbin:$PATH TAR_OPTIONS=--no-same-owner
# the cross libtool is a tool of the build machine's, made for MyNOS: made
# static-only by the static run, it would keep every library static
# (removed: the first package that needs it makes it again, as it is made,
# with MyNOS's machine named)
relibtool() {
  pkg_delete cross-libtool-base-MyNOS-2.0-x86_64 > /dev/null 2>&1
  rm -rf pkgsrc/cross/cross-libtool-base/work*
  ! pkg_info -e cross-libtool-base-MyNOS-2.0-x86_64
}
if [ "${1:-}" = static ]; then
  rm -rf cross-destdir tooldir pkgsrc/packages.MyNOS-2.0-x86_64
  mv static/cross-destdir static/tooldir static/packages.MyNOS-2.0-x86_64 . 2>/dev/null
  mv static/MyNOS.mk pkgsrc/mk/platform/MyNOS.mk; mv static/mk.conf pkg/etc/mk.conf
  rmdir static; relibtool; exit
fi
t0=$(date +%s); stamp() { echo "$1 $(( $(date +%s) - t0 )) s" >> /t/dyn.times; }
: > /t/dyn.times
if [ ! -d static ]; then
  mkdir static
  mv cross-destdir tooldir pkgsrc/packages.MyNOS-2.0-x86_64 static/
  cp pkgsrc/mk/platform/MyNOS.mk pkg/etc/mk.conf static/
else
  rm -rf cross-destdir tooldir pkgsrc/packages.MyNOS-2.0-x86_64     # (a shared run's, again)
fi
rm -rf pkgsrc/*/*/work.MyNOS-2.0-x86_64
# the platform file and the settings as ports/pkgsrc has them now, shared
cp /mynos/ports/pkgsrc/mk/platform/MyNOS.mk pkgsrc/mk/platform/
# (the bootstrap's own settings, then ours: what full.sh appended, from
# mk.conf.mynos's first line on, made again)
n=$(grep -n -F -x "$(head -1 /mynos/ports/pkgsrc/mk.conf.mynos)" static/mk.conf | tail -1 | cut -d: -f1)
{ head -n $((n - 1)) static/mk.conf; echo "MYNOS_SHARED=	yes"; cat /mynos/ports/pkgsrc/mk.conf.mynos; } > pkg/etc/mk.conf
MYNOS_SHARED=yes sh /mynos/ports/pkgsrc/tooldir.sh /t/tooldir /t/cross-destdir > /dev/null; stamp "tooldir exit $?"
# a first program and library, looked at before anything else
mkdir -p /t/dyn-try; cd /t/dyn-try
printf 'int twice(int x) { return 2 * x; }\n' > two.c
printf '#include <stdio.h>\nint twice(int);\nint main(void) { printf("dyn-try %%d\\n", twice(21)); return 0; }\n' > main.c
G=/t/tooldir/bin/x86_64-pc-linux-musl-gcc
$G --sysroot=/t/cross-destdir -shared -o libtwo.so two.c && $G --sysroot=/t/cross-destdir -o main main.c -L. -ltwo \
  && readelf -lWd main | grep -E 'interpreter|NEEDED|Type: *DYN|DYN \(' >> /t/dyn.times
stamp "first program exit $?"
cd /t
relibtool; stamp "cross libtool removed $?"
for p in devel/zlib lang/lua54 misc/less devel/git-base; do
  (cd pkgsrc/$p && bmake package > /t/dyn-$(basename $p).log 2>&1); stamp "$p exit $?"
  [ $p = devel/zlib ] && stamp "cross libtool: $(sh /t/pkg/cross-MyNOS-2.0-x86_64/bin/libtool --config | grep ^build_libtool_libs)"
done
du -sh pkgsrc/packages.MyNOS-2.0-x86_64 static/packages.MyNOS-2.0-x86_64 >> /t/dyn.times 2>&1
echo done >> /t/dyn.times
