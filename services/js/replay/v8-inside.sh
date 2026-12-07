#!/bin/sh
# jsd-v8 recorded and replayed (rr.c), linked as
# ports/v8's jsd: services/js/jsd-v8.cc (jsd on V8, mynos-85zk.7) built
# in the mynos-dosbox container against ports/v8's V8, for MyNOS: compiled
# with the defines and include paths V8 itself was built with (d8's, from
# gyp's d8.target.mk: an embedder must agree with V8 on them; jsd-v8 also
# reaches V8's internals, for private symbols), linked as d8 is (its link
# command, from gyp's d8.d) with jsd-v8's object in place of d8's own, and
# MyNOS's program flags and libmynos. Run by ports/v8/build.sh after d8.
# Usage: jsd-inside.sh ARCH TREE
set -eu
arch=$1
tree=/mynos/$2
case $arch in
    x86_64) t=x86_64-linux-musl ;;
esac
w=/mynos/build/v8-$arch
src=$w/node-v24.19.0
stage=$w/stage
mk=$src/out/tools/v8_gypfiles/d8.target.mk
defs=$(sed -n '/^DEFS_Release :=/,/^$/p' $mk | grep -o "'-D[^']*'" | tr -d "'" | tr '\n' ' ')
obj=$src/out/Release/obj
# (V8's own list, ICU's folders among them: make's $(srcdir), $(obj))
incs="$(sed -n '/^INCS_Release :=/,/^$/p' $mk | grep -o '\-I[^ ]*' | sed "s|\$(srcdir)|$src|; s|\$(obj)|$obj|" | tr '\n' ' ') -I$tree/mynos-lib/include"
mkdir -p $w/jsd
rec="mynos_listenPort mynos_recv mynos_send clock_gettime getrandom"
rep="$rec mynos_registryRegister mynos_registryLookUp mynos_connectToPort mynos_channelPeer mynos_processInfo mynos_freeChannel mynos_freeMsg mynos_sleep mynos_log fopen"
names() { for s in $1; do printf ' --redefine-sym %s=rr_%s' $s $s; done; }
o=$w/jsd
objcopy $(names "$rec") $o/jsd-v8.o $o/jsd-v8-rec.o
objcopy $(names "$rep") $o/jsd-v8.o $o/jsd-v8-rep.o
$t-gcc -O2 -g -Wall -DV8ENGINE ${SECONDS_:+-DSECONDS=$SECONDS_} -I$tree/mynos-lib/include -c /mynos/services/js/replay/rr.c -o $o/rec.o
$t-gcc -O2 -g -Wall -DV8ENGINE -DREPLAY -I$tree/mynos-lib/include -c /mynos/services/js/replay/rr.c -o $o/rep.o
(cd $o && ar x $tree/mynos-lib/lib/libmynos.a wire.o)
wc="$o/webcrypto-v8.o $o/webcrypto.o $o/libmbedcrypto.a"
cmd0=$(sed -n 's/^cmd_[^ ]* := //p' $src/out/Release/.deps$src/out/Release/d8.d | head -1)
m="-Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls"
one() { # NAME OBJECTS LIBS FLAGS
  c=$(printf '%s' "$cmd0" | sed "s| -o $src/out/Release/d8 | -o $stage/$1 |; s|$src/out/Release/obj.target/d8/[^ ]*\.o||g; s|-Wl,--start-group|-Wl,--start-group $2|; s|-Wl,--end-group| $3 -Wl,--end-group $4 -Wl,--wrap=clock_gettime|")
  (cd $src/out && eval "$c")
}
L="-L$tree/mynos-lib/lib -lmynos"
one jsd-v8-rec.full "$o/jsd-v8-rec.o $o/rec.o $wc" "$L" "$m"; $t-strip -o $stage/jsd-v8-rec $stage/jsd-v8-rec.full; rm $stage/jsd-v8-rec.full
one jsd-v8-replay.full "$o/jsd-v8-rep.o $o/rep.o $wc" "$L" "$m"; $t-strip -o $stage/jsd-v8-replay $stage/jsd-v8-replay.full; rm $stage/jsd-v8-replay.full
one jsd-v8-replay-linux "$o/jsd-v8-rep.o $o/rep.o $o/wire.o $wc" "" ""
# (and with a sampler: prof-v8.cc)
objcopy $(names "$rep") --redefine-sym _ZN2v87Isolate3NewERKNS0_12CreateParamsE=rr_isolate_new $o/jsd-v8.o $o/jsd-v8-prof.o
$t-gcc -O2 -g -Wall -DV8ENGINE -DREPLAY -DPROF -I$tree/mynos-lib/include -c /mynos/services/js/replay/rr.c -o $o/repprof.o
$t-g++ -std=gnu++20 -O2 -g -Wall -fno-exceptions -fno-rtti $defs $incs -c /mynos/services/js/replay/prof-v8.cc -o $o/prof-v8.o
one jsd-v8-prof-linux "$o/jsd-v8-prof.o $o/repprof.o $o/prof-v8.o $o/wire.o $wc" "" ""
ls -l $stage/jsd-v8-re* $stage/jsd-v8-prof-linux
