# Sourced by tools/pkg-build*.sh and tools/pkg-publish.sh, from the tree's
# root (doc/decisions/binary-packages.md, mynos-dlno): generation, the
# system's native generation (pkg/pkgdb.ml's, the only place it is
# written); index_of GENERATION and release_of GENERATION, the index its
# pkgs read and the GitHub release that has its archives (1.0's is
# "native", the name it had before there were generations); marker_of GENERATION, the
# text every native program of it holds (mynos-lib's; none in 1.0's).
# PKG_GENERATION: another, for pkg's tests.
generation=${PKG_GENERATION:-$(sed -n 's/^let generation = "\([0-9][0-9.]*\)"$/\1/p' pkg/pkgdb.ml)}
[ -n "$generation" ] || { echo "pkg-generation.sh: no generation in pkg/pkgdb.ml" >&2; exit 1; }
index_of() { echo "index-$1.json"; }
release_of() { if [ "$1" = 1.0 ]; then echo native; else echo "native-$1"; fi; }
# (pkgsrc's packages: their own release, from 2.1; mynos-7wqy.47)
pkgsrc_release_of() { echo "pkgsrc-$1"; }
marker_of() { if [ "$1" = 1.0 ]; then echo; else echo "MyNOS native generation $1"; fi; }
# a MyNOS version pkg can compare: 2.0, 2.0.2, 1.0.1+977
is_version() { printf '%s\n' "$1" | grep -qxE '[0-9]+\.[0-9]+(\.[0-9]+)?(\+[0-9]+)?'; }
