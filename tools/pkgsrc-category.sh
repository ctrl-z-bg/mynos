#!/bin/sh
# A pkgsrc package's categories in the index (mynos-uu03): its "category"
# and its "pkgsrc_category", as ports/pkgsrc/categories says (read it).
# Usage: tools/pkgsrc-category.sh NAME PKGPATH   (from the repository's top)
# prints CATEGORY PKGSRC_CATEGORY; exit 1 if pkgsrc's category is not in
# the table (a package asked for by name needs it)
set -eu
name=$1 path=$2 here=$(dirname "$0")/..
t=$here/ports/pkgsrc/categories s=$here/ports/pkgsrc/set
pc=${path%%/*}
c=$(awk -v n="$name" '$1 == "name" && $2 == n { print $3 }' "$t")
if [ -z "$c" ]; then
    if grep -v '^#' "$s" | grep -qxF "$path"; then
        c=$(awk -v p="$pc" '$1 == "pkgsrc" && $2 == p { print $3 }' "$t")
        [ -n "$c" ] || { echo "pkgsrc-category.sh: $name ($path): pkgsrc's category $pc not in ports/pkgsrc/categories" >&2; exit 1; }
    else
        c=libraries
    fi
fi
echo "$c $pc"
