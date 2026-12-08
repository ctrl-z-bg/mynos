# $? wherever it is used (s=$? and if [ $? ... ] saw 0 until 2026-12-08)
false; s=$?; echo "assigned $s"
false; s="$? twice $?"; echo "$s"
f() { return 5; }
f; s=$? t=$?; echo "$s $t"
f; if [ $? -eq 5 ]; then echo "if: yes"; else echo "if: no"; fi
f; while [ $? -eq 5 ]; do echo "while: once"; done
f; until [ $? -ne 5 ]; do echo "until: once"; done
f; { echo "group $?"; }
f; (echo "subshell $?")
f; for x in a b; do echo "for $x $?"; done
f; case $? in 5) echo "case $?" ;; *) echo "case: no" ;; esac
f; echo "substituted $(echo $?)"
f; eval 'echo "eval $?"'
f; g() { echo "function $?"; }; f; g
f; x=$(true); echo "after true $?"
f; x=$(f); echo "after f $?"
f; x=plain; echo "after plain $?"
f; x=$(f)$?; echo "$x"
f || echo "or $?"
f && echo no; echo "and $?"
if f; then :; else echo "else $?"; fi
if false; then :; fi; echo "no branch $?"
f; if true; then :; fi; echo "colon $?"
f; for x in; do :; done; echo "no turns $?"
for x in 1 2; do f; done; echo "last turn $?"
i=0; while [ $i -lt 2 ]; do i=$((i + 1)); f; done; echo "while's $?"
case x in y) ;; esac; echo "no case $?"
f; case x in x) ;; esac; echo "empty case $?"
h() { f; }; h; echo "through $?"
k() { f; return; }; k; echo "return $?"
(f); echo "left $?"; (f; exit); echo "exit $?"
f | true; echo "pipe $?"; true | f; echo "pipe $?"
! f; echo "not $?"
trap 'echo "trap $?"' EXIT
f
