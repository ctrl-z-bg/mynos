# pipes whose commands run at the same time (mynos-nxzl): run inside MyNOS by
# run-tests.sh (sec_script)
{ echo one; sleep 2; echo two; } | {
    read a; date > /tmp/p1
    read b; date > /tmp/p2
    [ "$a$b" = onetwo ] && [ "$(cat /tmp/p1)" != "$(cat /tmp/p2)" ] &&
        echo "pipe: two lines, the first before the second was written"
}
# endless, but for who reads it
while :; do echo y; done | { read x; echo "pipe: enough read: 141 or so"; }
# 300000 bytes, more than a pipe holds
b=0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789
i=0; while [ $i -lt 100 ]; do printf %s $b; i=$((i + 1)); done > /tmp/k
i=0; while [ $i -lt 30 ]; do cat /tmp/k; i=$((i + 1)); done | cat | cat > /tmp/big
t=$(cat /tmp/big); echo "pipe: ${#t} bytes"
# read (the built-in) and a program take the same input in turn
printf 'a\nb\nc\n' | { read x; echo "pipe: first $x, then $(echo $(cat))"; }
true | true; s=$?; true | false; s="$s $?"; echo x | not-a-command 2>/dev/null; s="$s $?"
false | cat; echo "pipe: status $s $?"
cat /tmp/k /tmp/k > /dev/null
# a variable longer than a program can be given (t: 300000 bytes), a function
# longer too, "$@": a pipe's part in a sh of its own has them all
long() { [ ${#1} = 100 ] && echo "pipe: long ${#t} $# $2"; }
eval "longer() { : $(cat /tmp/k); long \"\$@\"; }"
longer $b "it's two" | { cat; } | cat
c=$(cat /tmp/k); cat $c 2>/dev/null | cat; echo "pipe: after it $?"
# 4000 arguments to a program
i=0; l=; while [ $i -lt 400 ]; do l="$l a b c d e f g h i j"; i=$((i + 1)); done
sh -c 'echo "pipe: $# arguments"' x $l
rm /tmp/k /tmp/big /tmp/p1 /tmp/p2
# a program stopped before it takes tmpfs's answer
/home/user/late.byte & p=$!
sleep 0.7; kill -STOP $p; ls /tmp > /dev/null; echo tmp-answers; kill -CONT $p; sleep 3
# nothing of sh's stays in /tmp (listed into a file: $(...) has one of its own)
ls -a /tmp > /tmp/list
n=0; while read f; do case $f in .sh*) n=$((n + 1)) ;; esac; done < /tmp/list; echo "left: $n"
echo pipes-end
