# Sourced by tools/pkg-build.sh and tools/pkg-build-native.sh for a spec
# (doc/decisions/package-services.md): provides; svcs, its SERVICES as JSON strings;
# scripts, its ON_INSTALL and ON_REMOVE as package.json's "scripts" line
# (empty without them), the files copied into the package, $d.
svcs=
while IFS= read -r l; do
    [ -n "$l" ] && svcs=${svcs:+$svcs, }"\"$(json "$l")\""
done <<EOF
$SERVICES
EOF
# its PROVIDES (NAME PROGRAM ARGS, one per line; doc/decisions/
# service-providers.md), as package.json's "provides" line
provides=
while IFS= read -r l; do
    [ -n "$l" ] && provides=${provides:+$provides, }"\"$(json "$l")\""
done <<EOF
$PROVIDES
EOF
[ -z "$provides" ] || provides=$(printf '\n  "provides": [%s],' "$provides")
# its MANUAL_SERVICES (NAME PROGRAM ARGS, one per line: off at boot unless
# turned on; doc/decisions/service-management.md, 4), as package.json's
# "manual_services" line, after provides (a field the pkgs before it do not
# read)
manual=
while IFS= read -r l; do
    [ -n "$l" ] && manual=${manual:+$manual, }"\"$(json "$l")\""
done <<EOF
$MANUAL_SERVICES
EOF
[ -z "$manual" ] || provides=$provides$(printf '\n  "manual_services": [%s],' "$manual")
scripts=
for s in "install:$ON_INSTALL" "remove:$ON_REMOVE"; do
    f=${s#*:} s=${s%%:*}
    [ -n "$f" ] || continue
    cp "$f" "$d/$s.sh"
    scripts=${scripts:+$scripts, }"\"$s\": \"$s.sh\""
done
[ -z "$scripts" ] || scripts=$(printf '\n  "scripts": {%s},' "$scripts")
