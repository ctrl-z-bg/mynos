#!/bin/sh
# Ours over a BusyBox .config: CONFIG (ports/busybox/config) says, one a
# line, NAME=VALUE or "# NAME is not set"; each replaces that NAME's line.
set -eu
cfg=$1 ours=$2
grep -v '^\s*$' "$ours" | grep -v '^##' | while IFS= read -r l; do
    case $l in
        "# CONFIG_"*" is not set") n=${l#\# }; n=${n%% *} ;;
        CONFIG_*=*) n=${l%%=*} ;;
        *) echo "configure.sh: $ours: '$l'?" >&2; exit 1 ;;
    esac
    grep -v "^$n=\|^# $n is not set" "$cfg" > "$cfg.new" || true
    echo "$l" >> "$cfg.new"
    mv "$cfg.new" "$cfg"
done
