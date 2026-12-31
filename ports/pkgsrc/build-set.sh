#!/bin/bash
# In the trial's container (/t, /mynos MyNOS's tree): the packages to
# publish (mynos-7wqy.47), built again from nothing for a processor, shared,
# with ports/pkgsrc as /mynos has it: no package of an earlier run left (its
# REQUIRES, its names), then each of SET with what it needs, MAKE_JOBS at a
# time. The packages in /t/pkgsrc/packages.MyNOS-2.0-ARCH/All, the times in
# /t/set-ARCH.times, each package's log /t/set-ARCH-NAME.log.
#
# Usage: build-set.sh ARCH [PKGPATH...]     ARCH: x86_64, i386, aarch64
# The default set: ports/pkgsrc/set, what the trial built and tried
# (doc/decisions/pkgsrc.md), Emacs aside (its build needs its dump made in
# MyNOX: emacs.sh); ports/pkgsrc/categories reads it too.
set -u
arch=${1:?usage: build-set.sh ARCH [PKGPATH...]}; shift
set_=${*:-$(grep -v '^#' /mynos/ports/pkgsrc/set | tr '\n' ' ')}
export MAKE_JOBS=${MAKE_JOBS:-16}
cd /t
export PATH=/t/pkg/bin:/t/pkg/sbin:$PATH TAR_OPTIONS=--no-same-owner
t0=$(date +%s); stamp() { echo "$arch $1 $(( $(date +%s) - t0 )) s" >> /t/set-$arch.times; }
: > /t/set-$arch.times
# a package for some processors only (its ONLY_FOR_PLATFORM: wine-mynos,
# x86_64) is left out for the others, said in the times
for_arch() {
    m=/mynos/ports/pkgsrc/pkgs/$1/Makefile; [ -f "$m" ] || m=/t/pkgsrc/$1/Makefile
    o=$(sed -n 's/^ONLY_FOR_PLATFORM[+?]*=[[:space:]]*//p' "$m" 2>/dev/null)
    [ -n "$o" ] || return 0
    for w in $o; do case "MyNOS-2.0-$arch" in $w) return 0 ;; esac; done
    return 1
}
s=
for p in $set_; do
    if for_arch "$p"; then s="$s $p"; else echo "$arch $p not for this processor" >> /t/set-$arch.times; fi
done
set_=$s
if [ "$arch" = x86_64 ]; then
    # (as arch.sh does for the others: the settings as ports/pkgsrc has
    # them, a cross root, tool folder, packages and work folders of nothing)
    n=$(grep -n -F -x "$(head -1 /mynos/ports/pkgsrc/mk.conf.mynos)" pkg/etc/mk.conf | head -1 | cut -d: -f1)
    if [ -n "$n" ]; then
        { head -n $((n - 1)) pkg/etc/mk.conf | grep -v '^MYNOS_SHARED='; echo "MYNOS_SHARED=	yes"; cat /mynos/ports/pkgsrc/mk.conf.mynos; } > pkg/etc/mk.conf.new
        mv pkg/etc/mk.conf.new pkg/etc/mk.conf
    fi
    cp -r /mynos/ports/pkgsrc/mk/. pkgsrc/mk/
    cp -r /mynos/ports/pkgsrc/pkgs/. pkgsrc/
    sh /mynos/ports/pkgsrc/localpatches.sh /t/localpatches > /dev/null
    pkg_delete cross-libtool-base-MyNOS-2.0-x86_64 > /dev/null 2>&1
    rm -rf cross-destdir tooldir pkgsrc/packages.MyNOS-2.0-x86_64 pkgsrc/*/*/work.MyNOS-2.0-x86_64
    MYNOS_SHARED=yes sh /mynos/ports/pkgsrc/tooldir.sh /t/tooldir /t/cross-destdir > /dev/null
    stamp "tooldir exit $?"
    for p in $set_; do
        (cd pkgsrc/$p && bmake package > /t/set-$arch-$(basename $p).log 2>&1)
        stamp "$p exit $?"
    done
else
    # (arch.sh: a run of another kind before clears its folders; made to)
    rm -f /t/arch-kind-$arch
    bash /mynos/ports/pkgsrc/arch.sh "$arch" $set_
    cp /t/arch.times /t/set-$arch.times 2>/dev/null
    for p in $set_; do cp /t/arch-$arch-$(basename $p).log /t/set-$arch-$(basename $p).log 2>/dev/null; done
fi
ls pkgsrc/packages.MyNOS-2.0-$arch/All | wc -l | sed "s/^/$arch packages: /" >> /t/set-$arch.times
