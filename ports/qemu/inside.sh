#!/bin/sh
# ports/qemu/build.sh's part in the mynos-dosbox container: the libraries,
# then QEMU, with musl-cross-make's gcc for ARCH, static, linked with
# libmynos.
# Usage: inside.sh ARCH TREE (TREE: where that architecture's MyNOS was
# built, relative to /mynos)
set -eu
arch=$1
tree=/mynos/$2
t=$arch-linux-musl
w=/mynos/build/qemu-$arch
deps=$w/deps
stage=$w/stage
log=$w/log
jobs=${JOBS:-$(nproc)}
mkdir -p $deps/lib $deps/mynos $log $stage/bin $stage/bios/keymaps

run() {     # NAME COMMAND...: its output in log/NAME.log, the end shown if it fails
    n=$1; shift
    if ("$@") >$log/$n.log 2>&1; then echo "inside.sh: $n"
    else echo "inside.sh: $n failed"; tail -40 $log/$n.log; exit 1; fi
}
tools() {
    apt-get update -qq &&
    apt-get install -y -qq --no-install-recommends meson ninja-build flex bison \
        python3-venv python3-packaging gettext libglib2.0-dev-bin pkg-config xz-utils ca-certificates
}
run tools tools

export PKG_CONFIG_LIBDIR=$deps/lib/pkgconfig PKG_CONFIG_PATH=
cat > $deps/cross.ini <<X
[binaries]
c='$t-gcc'
cpp='$t-g++'
ar='$t-ar'
strip='$t-strip'
pkg-config='pkg-config'
[built-in options]
c_args=['-D__MYNOS__','-I$tree/mynos-lib/include']
c_link_args=['-static']
[properties]
needs_exe_wrapper=$([ "$arch" = "$(uname -m)" ] && echo false || echo true)
[host_machine]
system='linux'
cpu_family='$arch'
cpu='$arch'
endian='little'
X

# libmynos before the C library wherever that is linked: a libc.a of ours,
# found first, a linker script that names both
echo "GROUP ( $tree/mynos-lib/lib/libmynos.a $($t-gcc -print-file-name=libc.a) )" > $deps/mynos/libc.a
# (libslirp's test programs are linked with it too, without the probes of the
# other libraries finding calls that only libmynos has)
sed "s|c_link_args=.*|c_link_args=['-L$deps/mynos','-static']|" $deps/cross.ini > $deps/cross-mynos.ini

# ---- the libraries: static, into deps ----
autotools() { cd $w/$1 && shift && "$@" && make -j$jobs && make install; }
zlib() { cd $w/zlib && CC=$t-gcc AR=$t-ar RANLIB=$t-ranlib ./configure --static --prefix=$deps && make -j$jobs install; }
mesonlib() {
    cd $w/$1 && shift &&
    meson setup _b $([ -d _b ] && echo --wipe) -Dprefer_static=true --cross-file ${CROSS:-$deps/cross.ini} --prefix=$deps --libdir=lib \
        --default-library=static --buildtype=release "$@" && ninja -j$jobs -C _b install
}
[ -f $deps/lib/libz.a ] || run zlib zlib
[ -f $deps/lib/libffi.a ] || run libffi autotools libffi ./configure --host=$t --disable-shared \
    --prefix=$deps --libdir=$deps/lib --disable-multi-os-directory
[ -f $deps/lib/libpcre2-8.a ] || run pcre2 autotools pcre2 ./configure --host=$t --disable-shared --prefix=$deps
[ -f $deps/lib/libglib-2.0.a ] || run glib mesonlib glib -Dtests=false -Dintrospection=disabled \
    -Dselinux=disabled -Dlibmount=disabled -Dnls=disabled -Dxattr=false -Dglib_debug=disabled
# (GLib names libatomic, whose shared library meson then takes: the static)
sed -i "s|[^ ]*libatomic\.so|-latomic|; s|-latomic|$($t-gcc -print-file-name=libatomic.a)|" $deps/lib/pkgconfig/glib-2.0.pc
[ -f $deps/lib/libpixman-1.a ] || run pixman mesonlib pixman -Dtests=disabled -Ddemos=disabled
[ -f $deps/lib/libslirp.a ] || CROSS=$deps/cross-mynos.ini run libslirp mesonlib libslirp

# ---- QEMU ----
# as MyNOS's programs (mynos.mk): static, at 0x40000000, libmynos's stdio
# in place of musl's
ldflags="-L$deps/mynos -static -no-pie -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none \
 -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write -Wl,-u,__stdio_seek \
 -Wl,-u,__stdio_close -Wl,-u,__mynos_linux_calls"
q=$w/qemu
mkdir -p $q/_b
cd $q/_b
# (its configure takes a Python package of its own, qemu.qmp, from PyPI)
configure() {
    PKG_CONFIG="pkg-config --static" ../configure --cross-prefix=$t- --static --disable-pie --cpu=$arch \
        --target-list=x86_64-softmmu --without-default-features \
        --extra-cflags="-I$tree/mynos-lib/include" --extra-ldflags="$ldflags" \
        --enable-system --enable-tcg --enable-pixman --enable-vnc --enable-slirp --enable-tools \
        --enable-vdi --enable-vmdk --enable-vpc --enable-vhdx --enable-vvfat --enable-hmp \
        --disable-fdt --disable-werror --disable-docs \
        --prefix=/usr/local/pkg/qemu
}
[ -f build.ninja ] || run configure configure
# linked again every time: libmynos may have changed, which ninja does not know
rm -f qemu-system-x86_64 qemu-img
run qemu ninja -j$jobs qemu-system-x86_64 qemu-img
for p in qemu-system-x86_64 qemu-img; do $t-strip -o $stage/bin/$p $p; done
# the PC's firmware (SeaBIOS, its VGA BIOSes, iPXE for the network cards,
# QEMU's own option ROMs), from QEMU's sources, as its authors ship it
for f in bios-256k.bin kvmvapic.bin linuxboot_dma.bin multiboot_dma.bin pvh.bin \
         vgabios.bin vgabios-stdvga.bin vgabios-cirrus.bin vgabios-vmware.bin vgabios-virtio.bin \
         vgabios-bochs-display.bin vgabios-ramfb.bin vgabios-ati.bin \
         efi-e1000.rom efi-e1000e.rom efi-rtl8139.rom efi-ne2k_pci.rom efi-pcnet.rom \
         efi-virtio.rom efi-vmxnet3.rom efi-eepro100.rom; do
    cp $q/pc-bios/$f $stage/bios/
done
cp $q/pc-bios/keymaps/en-us $stage/bios/keymaps/
# UEFI (edk2's OVMF, built by QEMU's authors), one flash of 4 MB: its variables'
# store, blank (528 KB: QEMU has no file of it for x86-64 any more; its microvm
# image begins with it, the same bytes as Debian's OVMF_VARS_4M.fd), then the code
python3 - $q/pc-bios $stage/bios/uefi.fd <<'P'
import bz2, sys
f = lambda n: bz2.open(sys.argv[1] + '/edk2-x86_64-' + n + '.fd.bz2').read()
v, c = f('microvm')[:540672], f('code')
assert v[40:44] == b'_FVH' and len(v) + len(c) == 4 << 20
open(sys.argv[2], 'wb').write(v + c)
P
cp $q/pc-bios/edk2-licenses.txt $stage/bios/uefi-licenses.txt
cp $q/COPYING $stage/COPYING
echo "inside.sh: qemu-system-x86_64, $(wc -c < $stage/bin/qemu-system-x86_64) bytes"
