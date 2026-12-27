#!/bin/bash
# In the mynos-dosbox container, after full.sh: pkgsrc's packages for
# another processor (mynos-7wqy.38). The build machine's tools (/t/pkg)
# are the same; MyNOS's side has its own tool folder, cross root, work
# folders and packages: /t/tooldir-ARCH, /t/cross-destdir-ARCH,
# work.MyNOS-2.0-ARCH, packages.MyNOS-2.0-ARCH. Shared (the default:
# mynos-7wqy.39), or static with SHARED=no.
#
# Usage: arch.sh ARCH [PKGPATH...]     ARCH: i386 or aarch64; default lang/lua54
set -u
arch=$1; shift; pkgs=${*:-lang/lua54}
cd /t
export PATH=/t/pkg/bin:/t/pkg/sbin:$PATH TAR_OPTIONS=--no-same-owner
# (the settings as ports/pkgsrc has them now: the bootstrap's own, a
# MYNOS_SHARED line if there is one, then mk.conf.mynos)
n=$(grep -n -F -x "$(head -1 /mynos/ports/pkgsrc/mk.conf.mynos)" pkg/etc/mk.conf | head -1 | cut -d: -f1)
keep=$(grep '^MYNOS_SHARED=' pkg/etc/mk.conf || true)
shared=${SHARED:-yes}
# (in mk.conf, for this run: what pkgsrc builds as a dependency, the cross
# libtool too, reads it there, not from bmake's command line; the line of
# before put back at the end)
conf() {
  { head -n $((n - 1)) pkg/etc/mk.conf | grep -v '^MYNOS_SHARED='; echo "$1"; cat /mynos/ports/pkgsrc/mk.conf.mynos; } > pkg/etc/mk.conf.new
  mv pkg/etc/mk.conf.new pkg/etc/mk.conf
}
conf "MYNOS_SHARED=	$shared"
trap 'conf "${keep:-MYNOS_SHARED=	yes}"' EXIT
cp -r /mynos/ports/pkgsrc/mk/. pkgsrc/mk/
cp -r /mynos/ports/pkgsrc/pkgs/. pkgsrc/     # (MyNOS's own packages: devel/sdl2-compat)
sh /mynos/ports/pkgsrc/localpatches.sh /t/localpatches > /dev/null
# (a run of the other kind before: its cross libtool and work folders go)
if [ "$(cat /t/arch-kind-$arch 2>/dev/null)" != "$shared" ]; then
  pkg_delete cross-libtool-base-MyNOS-2.0-$arch > /dev/null 2>&1
  rm -rf pkgsrc/cross/cross-libtool-base/work.MyNOS-2.0-$arch pkgsrc/*/*/work.MyNOS-2.0-$arch \
    /t/cross-destdir-$arch pkgsrc/packages.MyNOS-2.0-$arch
  echo "$shared" > /t/arch-kind-$arch
fi
t0=$(date +%s)
MYNOS_ARCH=$arch MYNOS_SHARED=$shared sh /mynos/ports/pkgsrc/tooldir.sh /t/tooldir-$arch /t/cross-destdir-$arch > /dev/null
echo "$arch tooldir exit $?" >> /t/arch.times
for p in $pkgs; do
  (cd pkgsrc/$p && bmake CROSS_MACHINE_ARCH=$arch MYNOS_SHARED=$shared package > /t/arch-$arch-$(basename $p).log 2>&1)
  echo "$arch $p exit $? $(( $(date +%s) - t0 )) s" >> /t/arch.times
done
