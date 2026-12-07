# if, while, until, for, case, break, continue
if true; then echo yes; fi
if false; then echo no; elif [ 1 = 2 ]; then echo no; else echo other; fi
if false; then :; fi; echo "status $?"
i=0
while [ $i -lt 5 ]; do
    i=$((i + 1))
    [ $i = 2 ] && continue
    if [ $i = 4 ]; then break; fi
    echo "turn $i"
done
echo "after $i"
until [ $i -ge 7 ]; do i=$((i+1)); done; echo $i
for x in a "b c" d; do echo "<$x>"; done
for x in; do echo never; done
for x do echo "argument $x"; done
for a in 1 2 3; do for b in 1 2 3; do
  [ $b = 2 ] && continue 2
  [ $a = 3 ] && break 2
  echo $a$b
done; done
for f in x.c y.ml README z.tar.gz '*'; do
  case $f in
    *.c) echo "$f: C" ;;
    *.ml|*.mli) echo "$f: OCaml";;
    (README) echo "$f: read me" ;;
    '*') echo "a star" ;;
    *.[tz]*) echo "$f: t or z"
  esac
done
case "" in "") echo empty;; esac
case abc in [!a]*) echo no;; [a-c]bc) echo range;; esac
case nothing in x) ;; esac; echo "case $?"
true && echo and || echo or
false && echo and || echo or
! true; echo $?
! false; echo $?
{ echo group; echo two; }
while read l; do echo "[$l]"; done <<X
one
two words
X
while false; do :; done; echo "while $?"
if
  true   # a comment
then
  echo lines
fi
