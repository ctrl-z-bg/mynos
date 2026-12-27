#!/bin/sh
# MyNOS's shared libc, libc.mynos.2.so: musl 1.2.5 built from its sources,
# its objects that define what libmynos defines left out for libmynos's
# (doc/decisions/posix.md, 5; loader.md). musl's loader is in it.
#
# Usage, in a dev container: loader/build-libc.sh OUT-DIR MUSL-TARBALL
#   -> OUT-DIR/libc.mynos.2.so, OUT-DIR/include, and Scrt1.o, crti.o, crtn.o
#      for the programs' link (mynos-dynamic.mk)
# The architecture is MYNOS_CC's (the container's compiler).
set -eu
here=$(cd "$(dirname "$0")" && pwd); lib=$(cd "$here/../mynos-lib" && pwd)
mkdir -p "$1"; out=$(cd "$1" && pwd)
tarball=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
so=libc.mynos.2.so
echo "a9a118bbe84d8764da0ea0d28b3ab3fae8477fc7e4085d90102b8596fc7c75e4  $tarball" | sha256sum -c - >/dev/null
case $(echo | ${MYNOS_CC:-musl-gcc} -dM -E - | grep -oE '__(i386|x86_64|aarch64)__ ' | head -1) in
    __aarch64__*) target=aarch64-linux-musl cross=aarch64-linux-gnu- m= fstat=fstat ours=-fsigned-char ;;
    # (32 bits: the headers' fstat is the one of 64-bit times)
    __i386__*)    target=i386-linux-musl cross= m=-m32 fstat=__fstat_time64 ours= ;;
    *)            target=x86_64-linux-musl cross= m= fstat=fstat ours= ;;
esac
cc="${cross}gcc $m"

# musl as it is
if [ ! -f "$out/musl/lib/libc.so" ] || [ "$0" -nt "$out/musl/lib/libc.so" ] || [ "$here/musl-ldso-tls.c" -nt "$out/musl/lib/libc.so" ]; then
    rm -rf "$out/musl"; mkdir "$out/musl"
    tar xzf "$tarball" -C "$out/musl" --strip-components=1
    # (its loader's one memory call made straight to the kernel, which has
    # none of Linux's: a library's relocated data, read-only again)
    grep -q '__syscall(SYS_mprotect, laddr(p, p->relro_start),' "$out/musl/ldso/dynlink.c"
    sed -i 's/__syscall(SYS_mprotect, laddr(p, p->relro_start),/mprotect(laddr(p, p->relro_start),/' "$out/musl/ldso/dynlink.c"
    # (__getauxval, which musl hides: AArch64's libgcc calls it from every
    # library with an atomic operation in it)
    grep -q '^hidden unsigned long __getauxval' "$out/musl/src/include/sys/auxv.h"
    sed -i 's/^hidden unsigned long __getauxval/unsigned long __getauxval/' "$out/musl/src/include/sys/auxv.h"
    # (its own thread-local data, libmynos's __thread: a module of the static
    # TLS, which musl's loader never gives its libc; mynos-7wqy.39)
    # (spliced in: the build container has neither patch nor git)
    d="$out/musl/ldso/dynlink.c"
    grep -q '^static void install_new_tls(void)$' "$d"; grep -q '^	decode_dyn(&app);$' "$d"; grep -q '^	void \*space\[16\];$' "$d"
    awk -v f="$here/musl-ldso-tls.c" '/^static void install_new_tls\(void\)$/ { while ((getline l < f) > 0) print l } { print }' "$d" > "$d.new"
    mv "$d.new" "$d"
    sed -i 's/^	decode_dyn(&app);$/	mynos_ldso_tls();\n	decode_dyn(\&app);/; s/^	void \*space\[16\];$/	void *space[16 + 512];	\/* MyNOS: libc.mynos.2.so'"'"'s own TLS too, early *\//' "$d"
    (cd "$out/musl" && CC="$cc" CROSS_COMPILE=$cross ./configure --target=$target --prefix="$out" \
        --includedir="$out/include" >/dev/null && make -j"$(nproc)" lib/libc.so lib/Scrt1.o lib/crti.o lib/crtn.o >/dev/null &&
        make install-headers >/dev/null)
    cp "$out/musl/lib/Scrt1.o" "$out/musl/lib/crti.o" "$out/musl/lib/crtn.o" "$out/"
fi

# libmynos, position-independent, on musl's headers. MYNOS_SHARED: what differs
# (the loader sets the main thread's TLS up itself)
rm -rf "$out/obj"; mkdir "$out/obj"
inc="-nostdinc -isystem $out/include -isystem $($cc -print-file-name=include) -I$lib/include -I$lib/src"
pids=
for f in "$lib"/src/*.c; do
    n=$(basename "$f" .c) x=
    [ "$n" = memcpy ] && x="-fno-builtin -fno-tree-loop-distribute-patterns"
    $cc -DMYNOS -DMYNOS_SHARED -O2 -w -fPIC $ours $x -ffunction-sections -fdata-sections $inc \
        -c "$f" -o "$out/obj/$n.lo" & pids="$pids $!"
done
for p in $pids; do wait "$p"; done

# musl's objects but those that define one of ours. (Two stay, their public
# names being weak and ours taken: lite_malloc.lo for __libc_malloc, which
# ours calls, and sigaction.lo for __libc_sigaction, which musl's threads do)
cd "$out/musl"
${cross}nm --defined-only -g "$out"/obj/*.lo | awk 'NF == 3 {print $3}' |
    grep -v '^__x86.get_pc_thunk' | sort -u > "$out/ours"          # (i386: gcc's, in every object)
# (obj/compat: the 32-bit processors' names of before 64-bit times, stat,
# time, mktime..., which a program never calls but a configure test that
# links "char stat();" looks for, as in musl's own libc; mynos-7wqy.38)
find obj/src obj/ldso $( [ -d obj/compat ] && echo obj/compat ) -name '*.lo' | sort > "$out/all"
${cross}nm -A --defined-only -g $(cat "$out/all") 2>/dev/null | awk '{split($1, a, ":"); print a[1], $NF}' |
    awk 'NR == FNR {o[$1] = 1; next} ($2 in o) {print $1}' "$out/ours" - |
    sort -u | grep -v 'malloc/lite_malloc.lo\|signal/sigaction.lo' > "$out/left-out" || true
grep -vxFf "$out/left-out" "$out/all" > "$out/kept"
$cc -shared -nostdlib -Wl,-e,_dlstart -Wl,--no-undefined -Wl,--sort-section,alignment \
    -Wl,--sort-common -Wl,--gc-sections -Wl,--hash-style=both -Wl,--exclude-libs=ALL \
    -Wl,--dynamic-list=./dynamic.list -Wl,-soname,$so -Wl,-z,max-page-size=4096 -Wl,--build-id=none \
    -Wl,--defsym=__fstat=$fstat -o "$out/$so" $(cat "$out/kept") "$out"/obj/*.lo \
    "$($cc -print-libgcc-file-name)"
${cross}strip --strip-unneeded "$out/$so"
echo "$so: $(wc -l < "$out/left-out") of musl's $(wc -l < "$out/all") objects are libmynos's; $(stat -c %s "$out/$so") bytes"
