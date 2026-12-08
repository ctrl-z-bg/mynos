# redirections, pipes, read, test, printf, file names
d=$(mktemp -d); cd $d
echo one > a; echo two >> a; cat a; cat < a
{ echo x; echo y; } > b; cat b
for i in 1 2 3; do echo $i; done > c; cat c
for i in 1 2 3; do echo $i; done | while read n; do echo "got $n"; done
echo "a b c" | { read x y; echo "$x-$y"; }
printf 'a:b:c\n' | { IFS=: read x y z; echo "$x $y $z"; }
printf '  lead  and trail  \n' | { read l; echo "[$l]"; }
printf 'back\\slash cont\\\ninued\n' | { read l; echo "[$l]"; }
printf 'back\\slash\n' | { read -r l; echo "[$l]" | tr '\\' /; }
printf 'no newline' | { read l; echo "$? [$l]"; }
while read a b; do echo "$b $a"; done < a
while read a; do echo "$a"; cat > /dev/null; done < c
cat c | sort -r | head -n 2
echo err 2>/dev/null >&2
sh -c 'echo o; echo e >&2' > o 2>&1; sort o
sh -c 'echo o; echo e >&2' 2>&1 >/dev/null | cat
ls nothere 2>/dev/null || echo "ls failed"
false | true; echo $?; true | false; echo $?
! echo x | grep -q y; echo $?
touch f1.c f2.c .hidden 'sp ace.c'; mkdir sub; touch sub/z.c
echo *.c; echo f?.c; echo [f]1*; echo */*.c; echo no*match; echo "*.c"; echo *.'c'; echo .h*
for f in *.c; do echo "<$f>"; done
[ -f a ] && [ -d sub ] && [ ! -e none ] && [ -s a ] && echo files
[ "" ] || echo empty; [ x ]; echo $?; [ -n "" ]; echo $?; [ -z "" ]; echo $?
[ 3 -gt 2 -a 2 -gt 1 ]; echo $?; [ a = b -o a = a ]; echo $?; test ! a = b; echo $?
[ -n = ]; echo $?; [ "(" = "(" ]; echo $?
printf '%s-%s\n' a b c; printf '%5d|%-5d|%05d|%x\n' 42 42 42 255; printf '%5s|%-5s|%.2s\n' ab ab abcd
printf 'tab\tnl\\n %% %c\n' xyz; printf '%b\n' 'a\tb'; printf 'none\n'; printf '%s\n'; printf '%d\n' 0x10
X=1 sh -c 'echo "env $X"'; echo "[$X]"
echo a > 'sp f'; n='sp f'; cat "$n"; cat < "$n"
if cat nothere 2>/dev/null; then echo no; else echo else; fi
(echo sub; exit 3) | cat; (exit 3); echo $?
echo to 1>one; cat one; : > one; [ -s one ] || echo emptied
cd /; rm -r $d
