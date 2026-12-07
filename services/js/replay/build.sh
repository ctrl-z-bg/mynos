#!/bin/sh
# In the dev-x86_64 container: QuickJS's jsd with the recorder (jsd-rec, for
# MyNOS) and the replay (jsd-replay for MyNOS, jsd-replay-linux), from the
# objects services/js/Makefile made in TREE. Usage: build.sh TREE OUT
set -eu
tree=$1; out=$2; here=$(dirname "$0"); mkdir -p $out/rec $out/rep
CC=${MYNOS_CC:-musl-gcc}; js=$tree/services/js; lib=$tree/mynos-lib
rec="mynos_listenPort mynos_recv mynos_send clock_gettime getrandom"
rep="$rec mynos_registryRegister mynos_registryLookUp mynos_connectToPort mynos_channelPeer mynos_processInfo mynos_freeChannel mynos_freeMsg mynos_sleep mynos_log mynos_threadCreate fopen"
names() { for s in $1; do printf ' --redefine-sym %s=rr_%s' $s $s; done; }
for k in rec rep; do
  eval "n=\$$k"
  for o in jsd.o webcrypto.o jscache.o qjs-quickjs.o qjs-libregexp.o qjs-libunicode.o qjs-dtoa.o; do
    objcopy $(names "$n") --redefine-sym gettimeofday=rr_gettimeofday $js/$o $out/$k/$o
  done
done
m="-static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none"
u="-Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls"
c="-Wl,-u,memcpy -Wl,-u,memmove"
$CC -O2 -g -Wall ${SECONDS_:+-DSECONDS=$SECONDS_} -I$lib/include -c $here/rr.c -o $out/rec.o
$CC -O2 -g -Wall -DREPLAY -I$lib/include -c $here/rr.c -o $out/rep.o
$CC $out/rec.o $out/rec/*.o $js/libmbedcrypto.a -o $out/jsd-rec -lm -L$lib/lib -lmynos $m $u $c
$CC $out/rep.o $out/rep/*.o $js/libmbedcrypto.a -o $out/jsd-replay -lm -L$lib/lib -lmynos $m $u $c
(cd $out && ar x $(cd $OLDPWD && cd $lib/lib && pwd)/libmynos.a wire.o memcpy.o)
$CC $out/rep.o $out/rep/*.o $js/libmbedcrypto.a $out/wire.o $out/memcpy.o -o $out/jsd-replay-linux -lm -static
