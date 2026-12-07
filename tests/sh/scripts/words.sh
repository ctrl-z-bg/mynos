# quotes, splitting, "$@", ${...}
LIST="a b  c"
for x in $LIST; do printf '<%s>' "$x"; done; echo
for x in "$LIST"; do printf '<%s>' "$x"; done; echo
for x in pre$LIST'post'; do printf '<%s>' "$x"; done; echo
set -- one "two three" '' four
echo $# "$1" "$2"
for x in "$@"; do printf '<%s>' "$x"; done; echo
for x in $@; do printf '<%s>' "$x"; done; echo
for x in "$*"; do printf '<%s>' "$x"; done; echo
for x in "a$@b"; do printf '<%s>' "$x"; done; echo
shift 2; echo $# "$1:$2"
set --; for x in "$@"; do echo never; done; echo "none $#"
E=; printf '<%s>' $E x "$E" ; echo
IFS=:; P=a:b::c; for x in $P; do printf '<%s>' "$x"; done; echo
set -- x y; echo "$*"; unset IFS
IFS=' :'; P='a : b:c '; for x in $P; do printf '<%s>' "$x"; done; echo; unset IFS
V=value
echo ${V:-d} ${N:-d} ${N-d} "${N:-a b}" ${V:+set} "${N:+set}"
EMPTY=; echo "<${EMPTY:-d}><${EMPTY-d}><${EMPTY:+s}><${EMPTY+s}>"
echo ${N:=now}; echo $N
echo ${#V} ${#EMPTY}
F=/a/b/file.tar.gz
echo ${F##*/} ${F#*/} ${F%.*} ${F%%.*} ${F%/*} "${F%'.gz'}"
S='*'; echo "${S}" "$S" '$S' \$S "a\"b" 'it'\''s'
printf '%s\n' "back\\slash" "\n" "a\b"
echo "${V}x" $V$V "$V"'$V'
echo "${V:-'single'}" "${UNSET:-'single'}"
for x in ${UNSET:-a b "c d"}; do printf '<%s>' "$x"; done; echo
echo a\
b
echo one # a comment
echo not#one
X=~; [ "$X" = "$HOME" ] && echo tilde
echo "~" '~'
echo "$#-$0"
