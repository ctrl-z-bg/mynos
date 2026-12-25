#!/bin/sh
# This tree's last commit built and checked on another machine: the three
# architectures at once, some 13 minutes where this PC takes an hour. The
# sources go there by git, so what is not committed does not (nor keys,
# llm.env, disks). Results and logs come back to
# tmp/remote/HOST/NAME/.
#
# Usage: tools/remote-suite.sh [-m HOST] [-n NAME] [ARCH...]
#   -m HOST   that machine only (default: the first in the list that answers)
#   -n NAME   the tree's name there (default: the branch's); each branch
#             its own, so that several run at once without waiting
#   LANES="a k"   some lanes only
#   EXT2DISK=1    the system's disk an ext2 one (tools/run-tests.sh)
#
# The machines are listed in mynos-remotes in the repository's .git folder
# (all the worktrees see it, git never takes it): NAME USER@ADDRESS FOLDER a
# line. A machine needs git, tmux, and podman with the images mynos-test,
# mynos-dev, mynos-dev-x86_64 and mynos-dev-aarch64 (podman save | podman
# load); FOLDER/bin/podman, if there, is the podman used. They are shared
# with other people: look before starting several rounds.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
list=$(git rev-parse --path-format=absolute --git-common-dir)/mynos-remotes
only= name=$(git rev-parse --abbrev-ref HEAD | tr '/' '-')
while getopts m:n: o; do
    case $o in m) only=$OPTARG ;; n) name=$OPTARG ;; *) exit 2 ;; esac
done
shift $((OPTIND - 1))
case $name in ""|*[!A-Za-z0-9._-]*|.*) echo "remote-suite.sh: not a name for a tree: $name" >&2; exit 2 ;; esac
for a in "$@"; do case $a in i386|x86_64|aarch64) ;; *) echo "remote-suite.sh: no architecture $a" >&2; exit 2 ;; esac; done
[ -f "$list" ] || { echo "remote-suite.sh: no $list (NAME USER@ADDRESS FOLDER a line)" >&2; exit 1; }
[ -z "$(git status --porcelain --untracked-files=no)" ] || echo "remote-suite.sh: changes not committed are left out" >&2
ssh="ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=30"

host=
while read -r h to dir; do
    case $h in ""|"#"*) continue ;; esac
    [ -z "$only" ] || [ "$only" = "$h" ] || continue
    if $ssh "$to" true </dev/null 2>/dev/null; then host=$h; break; fi
    echo "remote-suite.sh: $h does not answer" >&2
done < "$list"
[ -n "$host" ] || { echo "remote-suite.sh: no machine to run on" >&2; exit 1; }
tree=$dir/$name logs=$dir/logs/$name session=mynos-$name
$ssh "$to" "tmux has-session -t '=$session' 2>/dev/null" </dev/null &&
    { echo "remote-suite.sh: $name runs on $host already (tmux $session)" >&2; exit 1; }

$ssh "$to" "[ -d '$tree/.git' ] || { git init -q '$tree' && cd '$tree' &&
    git config receive.denyCurrentBranch updateInstead && git symbolic-ref HEAD refs/heads/work; }" </dev/null
# (the tags: tools/version.sh counts from them)
GIT_SSH_COMMAND=$ssh git push -q "$to:$tree" +HEAD:refs/heads/work --tags
echo "remote-suite.sh: $(git log -1 --format='%h %s' | cut -c1-60) on $host, $($ssh "$to" uptime </dev/null | sed 's/.*load/load/')"
$ssh "$to" "mkdir -p '$logs' && rm -f '$logs'/* && cd '$tree' &&
    tmux new-session -d -s '$session' \"env PATH='$dir/bin':\$PATH LANES='${LANES:-}' EXT2DISK='${EXT2DISK:-}' tools/remote-round.sh '$logs' $*\"" </dev/null
# (a line that falls does not end the round there: asked again)
tries=0
until $ssh "$to" "sleep 5; while tmux has-session -t '=$session' 2>/dev/null; do sleep 10; done" </dev/null; do
    tries=$((tries + 1)); [ $tries -lt 20 ] || { echo "remote-suite.sh: $host lost; its logs are in $logs there" >&2; exit 1; }
    sleep 30
done
out=tmp/remote/$host/$name; rm -rf "$out"; mkdir -p "$out"
$ssh "$to" "tar -C '$logs' -cf - ." </dev/null | tar -C "$out" -xf -
cat "$out/round.txt"
grep -a '^FAIL' "$out"/tests-*.log | sed 's@.*/tests-@@' || true
grep -q '^finished [0-9]' "$out/round.txt" && ! grep -q ' exit [1-9]' "$out/round.txt"
