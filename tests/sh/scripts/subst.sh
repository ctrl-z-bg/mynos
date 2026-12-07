# $(...), `...`, $((...)), <<
echo $(echo hi) "$(echo 'a  b')" $(echo 'a  b')
echo "$(echo "nested $(echo "deep 'er'")")"
echo `echo back \`echo quotes\``
X=$(printf 'line\n\n\n'); echo "[$X]"
X=$(false); echo "status $?"
X=$(exit 3); echo "status $?"
echo "$(for i in 1 2 3; do echo $i; done)"
echo $(case x in x) echo paren;; esac)
Y=1; (Y=2; echo in $Y); echo out $Y
Z=$(Y=5; echo $Y); echo $Z $Y
echo $((1 + 2 * 3)) $(( (1+2)*3 )) $((7/2)) $((7%3)) $((-7/2)) $((1<<10)) $((0x1f)) $((010))
n=5; echo $((n)) $(($n + 1)) $((n*n)) $((n > 3 && n < 6)) $((n == 5 ? 10 : 20)) $((!n)) $((~n))
echo $((n += 3)) $n $((n -= 1))
echo $((n = 2)) $n $((unset_one + 1))
echo $((2147483648 * 4)) $((0 && 1/0)) $((1 || 1/0)) $((5 & 3)) $((5 | 3)) $((5 ^ 3)) $((1 <= 1)) $((2 != 2))
echo "$((n + $(echo 3)))"
cat <<END
value $n, $(echo command), $((n+1)), \$n, "quotes" 'kept'
	tab
END
cat <<'END'
value $n, $(echo command)
END
cat <<-END
	no tab
	END
cat <<A; cat <<B
first
A
second
B
cat <<C | cat
z
a
C
