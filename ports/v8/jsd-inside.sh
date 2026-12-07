#!/bin/sh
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
eval "$t-g++ -c /mynos/services/js/jsd-v8.cc -o $w/jsd/jsd-v8.o -O2 -pthread -m64 -std=gnu++20 -fno-rtti \
 -fno-exceptions -fno-strict-aliasing -Wall -Wno-unused-parameter $defs $incs"
d=$src/out/Release/.deps$src/out/Release/d8.d
cmd=$(sed -n 's/^cmd_[^ ]* := //p' $d | head -1)
[ -n "$cmd" ] || { echo "jsd-inside.sh: no link command in $d" >&2; exit 1; }
cmd=$(printf '%s' "$cmd" | sed "s| -o $src/out/Release/d8 | -o $stage/jsd-v8.full |; s|$src/out/Release/obj.target/d8/[^ ]*\.o||g; s|-Wl,--start-group|-Wl,--start-group $w/jsd/jsd-v8.o|; s|-Wl,--end-group| -L$tree/mynos-lib/lib -lmynos -Wl,--end-group -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls|")
(cd $src/out && eval "$cmd")
$t-strip -o $stage/jsd-v8 $stage/jsd-v8.full
ls -l $stage/jsd-v8
