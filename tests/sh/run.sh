#!/bin/sh
# The shell's language (sh/syntax.ml, sh/script.ml) next to dash: each script
# of tests/sh/scripts run by both, their output and status compared. In the
# dev container: tools/in-container.sh dev tests/sh/run.sh
set -u
cd "$(dirname "$0")/../.."
root=$PWD
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
cp sh/syntax.mli sh/syntax.ml sh/script.ml tests/sh/host.ml "$w"
# (Save: MyNOS's, of its services; on the host, Out_channel's)
echo 'let with_open_bin = Out_channel.with_open_bin' > "$w/save.ml"
cd "$w" || exit 1
ocamlc -w +a-4-9-32-40-41-42-44-45-70 -I +unix unix.cma syntax.mli syntax.ml save.ml script.ml host.ml -o host || exit 1
bad=0
for s in "$root"/tests/sh/scripts/*.sh; do
    n=$(basename "$s" .sh)
    cp "$s" s.sh
    dash s.sh A "B C" > "$n.want" 2> "$n.want2" < /dev/null; echo "status $?" >> "$n.want"
    timeout 60 ocamlrun ./host s.sh A "B C" > "$n.got" 2> "$n.got2" < /dev/null; echo "status $?" >> "$n.got"
    if cmp -s "$n.want" "$n.got"; then
        echo "sh: $n: as dash ($(wc -l < "$n.want") lines)"
    else
        bad=1
        echo "sh: $n: FAIL (< dash, > ours)"
        diff "$n.want" "$n.got" | head -40
        head -5 "$n.got2"
    fi
done
# mkdir and rmdir, built into sh: next to GNU's
bash "$root/tests/sh/coreutils.sh" || bad=1
exit $bad
