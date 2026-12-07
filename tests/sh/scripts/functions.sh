# functions, local, return, shift, eval, set -e, trap
greet() { echo "greet $1, $# of them"; }
greet world; greet a b c
add() { local x=$1; y=$(( x + $2 )); return 0; }
x=outer; add 2 3; echo "$x $y"
f() { return 3; }; f; echo $?
g() { false; }; g; echo $?
fact() { if [ $1 -le 1 ]; then echo 1; else echo $(( $1 * $(fact $(($1 - 1))) )); fi; }
fact 10
args() { while [ $# -gt 0 ]; do printf '(%s)' "$1"; shift; done; echo; }
args a "b c" d
outer() { inner() { echo inner "$@"; }; inner "$@" "$#"; }; outer 1 2
set -- p q; greet z; echo "$1 $2"
h() ( V=changed; echo $V ); V=kept; h; echo $V
out() { echo to file; echo to error >&2; }
out > f.txt 2> e.txt; cat f.txt e.txt; rm f.txt e.txt
eval 'A=1; echo "eval $A"'
N=V; eval "echo \$$N"
(set -e; false; echo not here); echo "e $?"
(set -e; false || true; if false; then :; fi; ! true; while false; do :; done; echo here; false; echo not here); echo "e $?"
(set -e; k() { false; echo in k; }; k || echo handled; k; echo not here); echo "e $?"
(set -u; echo "${NOPE-ok}"; echo $NOPE; echo not here) 2>/dev/null; echo "u $?"
(trap 'echo bye $?' EXIT; echo work; exit 4); echo "t $?"
command echo plain; command -v greet >/dev/null && echo known
unset -f greet; command -v greet >/dev/null || echo unknown
i=0; while :; do i=$((i+1)); case $i in 3) continue;; 5) break;; esac; echo "i $i"; done
r() { for i in 1 2 3; do [ $i = 2 ] && return 5; echo "r $i"; done; }; r; echo $?
exit 7
echo never
