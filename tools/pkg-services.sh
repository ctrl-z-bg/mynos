# Sourced by tools/pkg-build.sh and tools/pkg-build-native.sh for a spec
# (doc/decisions/package-services.md): svcs, its SERVICES as JSON strings;
# scripts, its ON_INSTALL and ON_REMOVE as package.json's "scripts" line
# (empty without them), the files copied into the package, $d.
svcs=
while IFS= read -r l; do
    [ -n "$l" ] && svcs=${svcs:+$svcs, }"\"$(json "$l")\""
done <<EOF
$SERVICES
EOF
scripts=
for s in "install:$ON_INSTALL" "remove:$ON_REMOVE"; do
    f=${s#*:} s=${s%%:*}
    [ -n "$f" ] || continue
    cp "$f" "$d/$s.sh"
    scripts=${scripts:+$scripts, }"\"$s\": \"$s.sh\""
done
[ -z "$scripts" ] || scripts=$(printf '\n  "scripts": {%s},' "$scripts")
