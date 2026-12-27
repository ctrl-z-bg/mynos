#!/bin/sh
# Two packages as pkgsrc makes them (a .tgz, its +CONTENTS first; pax
# headers), for pkg's tests of pkgsrc's archives (mynos-7wqy.37):
#   pkgone-1.0: a library and its name, a symbolic link
#     (lib/libone.so.1.0, lib/libone.so.1 -> libone.so.1.0)
#   pkgtwo-1.0: needs pkgone (@pkgdep pkgone>=1.0); a program (pkghello,
#     native) and a hard link to it, bin/pkgtwo and bin/pkgtwo-too; a
#     configuration's example and the install script's line that puts it in
#     place (# FILE: etc/pkgtwo.conf c ...); a file of a long path (a pax
#     header)
#   pkgclash-1.0: bin/pkghello, the command of a package of MyNOS's
#     (tests/pkgnative/package): refused while that one is installed
# Usage: tests/pkgsrc/make.sh OUTDIR PROGRAM ARCH
set -eu
out=$1 prog=$2 arch=$3
mkdir -p "$out"; out=$(cd "$out" && pwd)
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
long=share/pkgtwo/a-file-whose-path-is-longer-than-the-hundred-bytes-of-a-tar-header-has-room-for-in-its-name.txt
info() {  # NAME COMMENT
  printf '%s\n' "$2" > "$t/$1/+COMMENT"
  printf '%s\n' "$2." > "$t/$1/+DESC"
  printf 'MACHINE_ARCH=%s\nOPSYS=MyNOS\nLICENSE=gnu-gpl-v2\nPKGPATH=mynos/%s\n' "$arch" "${1%-*}" > "$t/$1/+BUILD_INFO"
}
pack() {  # NAME FILES...: +CONTENTS first, then the rest
  n=$1; shift
  (cd "$t/$n" && tar --format=pax --owner=0 --group=0 --numeric-owner --mtime=@0 -cf - \
     +CONTENTS +COMMENT +DESC +BUILD_INFO $( [ -f +INSTALL ] && echo +INSTALL ) "$@") | gzip -n > "$out/$n.tgz"
}
mkdir -p "$t/pkgone-1.0/lib"
printf 'not a real library\n' > "$t/pkgone-1.0/lib/libone.so.1.0"
ln -s libone.so.1.0 "$t/pkgone-1.0/lib/libone.so.1"
info pkgone-1.0 "A test of pkgsrc's packages: a library"
cat > "$t/pkgone-1.0/+CONTENTS" <<C
@name pkgone-1.0
@cwd /usr/local
@ignore
+BUILD_INFO
lib/libone.so.1
lib/libone.so.1.0
C
pack pkgone-1.0 lib/libone.so.1 lib/libone.so.1.0
d=$t/pkgtwo-1.0
mkdir -p "$d/bin" "$d/share/examples/pkgtwo" "$d/share/pkgtwo"
cp "$prog" "$d/bin/pkgtwo"; chmod 755 "$d/bin/pkgtwo"
ln "$d/bin/pkgtwo" "$d/bin/pkgtwo-too"
printf "pkgtwo's configuration\n" > "$d/share/examples/pkgtwo/pkgtwo.conf"
printf 'long\n' > "$d/$long"
info pkgtwo-1.0 "A test of pkgsrc's packages: a program, its links, its configuration"
cat > "$d/+INSTALL" <<C
#!/bin/sh
# (pkgsrc's install script, as far as pkg reads it)
# DIR: share/pkgtwo m 0755
# FILE: etc/pkgtwo.conf c share/examples/pkgtwo/pkgtwo.conf 0644
C
cat > "$d/+CONTENTS" <<C
@name pkgtwo-1.0
@pkgdep pkgone>=1.0
@cwd /usr/local
@ignore
+BUILD_INFO
bin/pkgtwo
bin/pkgtwo-too
share/examples/pkgtwo/pkgtwo.conf
$long
@dirrm share/pkgtwo
C
pack pkgtwo-1.0 bin/pkgtwo bin/pkgtwo-too share/examples/pkgtwo/pkgtwo.conf "$long"
d=$t/pkgclash-1.0
mkdir -p "$d/bin"
cp "$prog" "$d/bin/pkghello"; chmod 755 "$d/bin/pkghello"
info pkgclash-1.0 "A test of pkgsrc's packages: a file that is another package's command"
cat > "$d/+CONTENTS" <<C
@name pkgclash-1.0
@cwd /usr/local
@ignore
+BUILD_INFO
bin/pkghello
C
pack pkgclash-1.0 bin/pkghello
