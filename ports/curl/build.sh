#!/bin/sh
# curl 8.24.0 for MyNOS (mynos-7wqy.17; doc/decisions/mynox-toolchain.md),
# over mbedTLS 3.6.8 (third_party/mbedtls, netd's): libcurl for git's
# https, and the curl command. curl's licence (MIT-like): its sources
# fetched from curl.se and their hash checked, never kept here (the hash
# of the release whose signature, Daniel Stenberg's key 27EDEAF2...
# B71E12C2, was checked when it was written here). The certificate
# authorities are Mozilla's, third_party/ca-certificates, on the RAM disk
# as /share/cacert.pem (netd's too): curl verifies a server by them
# unless told another file (GIT_SSL_CAINFO, curl --cacert).
#
# Usage: ports/curl/build.sh [ARCH]     (x86_64, the default; i386; aarch64)
# Output: build/curl-ARCH/prefix (lib/libcurl.a, libmbed*.a, include/: for
# ports/git) and build/curl-ARCH/root/usr/bin/curl
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
case $arch in
    x86_64) tree=build/x86_64/tree; image=dev-x86_64; host=x86_64-linux-musl ;;
    i386)   tree=.;                 image=dev;        host=i386-linux-musl ;;
    aarch64) tree=build/aarch64/tree; image=dev-aarch64; host=aarch64-linux-musl ;;
    *) echo "build.sh: x86_64, i386 or aarch64, not $arch" >&2; exit 2 ;;
esac
[ -f $tree/mynos-lib/lib/libmynos.a ] ||
    { echo "build.sh: build MyNOS (at least libmynos) for $arch first" >&2; exit 1; }
v=8.24.0
src=build/curl-src
w=build/curl-$arch
mkdir -p $src
[ -f $src/curl-$v.tar.xz ] || {
    curl -fsSL -o $src/curl-$v.tar.xz.part https://curl.se/download/curl-$v.tar.xz
    mv $src/curl-$v.tar.xz.part $src/curl-$v.tar.xz; }
echo "fc2186817a3966cc99567da5d7284bcd5ed0538d654a634f666ebeeeebe4b174  $src/curl-$v.tar.xz" | sha256sum -c --quiet
rm -rf $w; mkdir -p $w/curl $w/prefix/lib $w/prefix/include $w/mbed $w/root/usr/bin
tar -xJf $src/curl-$v.tar.xz -C $w/curl --strip-components=1
tools/in-container.sh $image sh -euc "
  T=/mynos/$tree; W=/mynos/$w; K=\$W/.kh
  . /mynos/ports/target.sh
  # mbedTLS, its default configuration (files and sockets: libmynos's;
  # entropy: getrandom, the kernel's), one archive under its three names
  M=/mynos/third_party/mbedtls
  cd \$W/mbed
  for f in \$M/library/*.c; do
    \$TARGET_CC -O2 -w \$TARGET_CPPFLAGS -I\$M/include -I\$M/library -c \$f -o \$(basename \$f .c).o
  done
  \$TARGET_AR rcs \$W/prefix/lib/libmbedcrypto.a *.o
  cp \$W/prefix/lib/libmbedcrypto.a \$W/prefix/lib/libmbedx509.a
  cp \$W/prefix/lib/libmbedcrypto.a \$W/prefix/lib/libmbedtls.a
  cp -r \$M/include/mbedtls \$M/include/psa \$W/prefix/include/
  # curl: http(s) and ftp, a blocking resolver (libmynos's getaddrinfo),
  # IPv4 (MyNOS's network)
  cd \$W/curl
  ./configure --host=$host --prefix=/usr --disable-shared --enable-static \
    --with-mbedtls=\$W/prefix --with-ca-bundle=/share/cacert.pem --without-ca-path \
    --without-libpsl --without-zlib --without-brotli --without-zstd --without-nghttp2 \
    --without-libidn2 --without-librtmp --without-libssh2 --disable-ipv6 \
    --disable-threaded-resolver --disable-ldap --disable-ldaps --disable-rtsp \
    --disable-dict --disable-telnet --disable-tftp --disable-pop3 --disable-imap \
    --disable-smtp --disable-gopher --disable-mqtt --disable-smb --disable-docs \
    --disable-manual \
    AR=\$TARGET_AR RANLIB=\$TARGET_RANLIB CC=\"\$TARGET_CC\" CPPFLAGS=\"\$TARGET_CPPFLAGS\" LDFLAGS=\"\$TARGET_LDFLAGS\" LIBS=\"\$TARGET_LIBS\" > ../configure.log 2>&1
  # (libtool drops -static from a program's link: -all-static is its own)
  make -j6 LDFLAGS=\"\$TARGET_LDFLAGS -L\$W/prefix/lib -all-static\" > ../make.log 2>&1
  cp lib/.libs/libcurl.a \$W/prefix/lib/
  cp -r include/curl \$W/prefix/include/
  \$TARGET_STRIP src/curl -o \$W/root/usr/bin/curl
" || { tail -n 25 $w/configure.log $w/make.log 2>/dev/null; exit 1; }
ls -l $w/root/usr/bin/curl $w/prefix/lib/libcurl.a
