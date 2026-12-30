# What is true of MyNOS for any program ported to it, whatever builds it
# (a recipe of ports/, later perhaps pkgsrc's files for MyNOS): sourced in
# the architecture's dev container, with T, that architecture's tree
# (/mynos/build/ARCH/tree, /mynos for the i386), and K, a directory of the
# port's own to put Linux's headers in. It sets:
#   TARGET_CC        the compiler (musl's)
#   TARGET_CPPFLAGS  libmynos's headers first; then the C library's; then
#                    Linux's (K), for the constants and structures of
#                    Linux's calls some programs name
#   TARGET_LDFLAGS   a static program of MyNOS's (mynos.mk's MYNOS_LDFLAGS:
#                    where it is loaded, musl's stdio and Linux's calls
#                    taken from libmynos), libmynos's directory
#   TARGET_LIBS      -lmynos, before the C library
#   TARGET_STRIP     the strip of the architecture, TARGET_AR, TARGET_RANLIB
#                    and TARGET_LD its ar (another's makes an archive without
#                    its index), ranlib and ld
TARGET_CC=${MYNOS_CC:-musl-gcc}
mkdir -p "$K"
for d in linux asm-generic mtd; do ln -sfn /usr/include/$d "$K/$d"; done
ln -sfn /usr/include/${MYNOS_ARCH:-i386}-linux-gnu/asm "$K/asm"
TARGET_CPPFLAGS="-I$T/mynos-lib/include -idirafter $K"
TARGET_LDFLAGS="$(printf 'include %s/mynos.mk\nall:\n\t@echo $(MYNOS_LDFLAGS)\n' "$T" | make -s -f - TOP="$T") -L$T/mynos-lib/lib"
TARGET_LIBS=-lmynos
case ${MYNOS_ARCH:-i386} in aarch64) c=aarch64-linux-gnu- ;; *) c= ;; esac
TARGET_STRIP=${c}strip TARGET_AR=${c}ar TARGET_RANLIB=${c}ranlib TARGET_LD=${c}ld
