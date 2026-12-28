#!/bin/bash
# sh's mkdir and rmdir (sh/mkdir.ml, sh/rmdir.ml) next to GNU's: each case
# run by both, in a folder of its own (a file f, a setgid folder sg, a
# read-only one ro with an empty folder and a full one, folders full and
# empty, links), under umasks 022, 077 and 002: what they write, their
# status, and the folders there after, with their modes, compared. GNU's:
# gnumkdir and gnurmdir (Ubuntu's uutils systems), or mkdir and rmdir if
# they are GNU's. Called by tests/sh/run.sh.
set -u
cd "$(dirname "$0")/../.." || exit 1
gnu_of() {
  if command -v "gnu$1" >/dev/null; then command -v "gnu$1"
  elif "$1" --version 2>/dev/null | grep -q 'GNU coreutils'; then command -v "$1"; fi
}
gmkdir=$(gnu_of mkdir) grmdir=$(gnu_of rmdir)
if [ -z "$gmkdir" ] || [ -z "$grmdir" ]; then echo "sh: mkdir, rmdir: no GNU coreutils here, not compared"; exit 0; fi
w=$(mktemp -d) && [ -d "$w" ] || exit 1
trap 'chmod -R u+rwx "$w"; rm -rf "$w"' EXIT
cp sh/gnu.ml sh/mkdir.ml sh/rmdir.ml "$w"
cat > "$w/main.ml" <<'ML'
(* called mkdir or rmdir *)
let () =
  let run = match Filename.basename Sys.argv.(0) with
    | "rmdir" -> Rmdir.run | _ -> Mkdir.run in
  exit (run ~out:print_string ~err:prerr_endline ~version:"test" (List.tl (Array.to_list Sys.argv)))
ML
(cd "$w" && ocamlfind ocamlopt -package unix -linkpkg gnu.ml mkdir.ml rmdir.ml main.ml -o ours 2>/dev/null \
   || ocamlc -I +unix unix.cma gnu.ml mkdir.ml rmdir.ml main.ml -o ours) || exit 1
# both called "mkdir" and "rmdir", for their messages to say so
mkdir "$w/gnu" "$w/our"
ln -s "$gmkdir" "$w/gnu/mkdir"; ln -s "$grmdir" "$w/gnu/rmdir"
ln -s "$w/ours" "$w/our/mkdir"; ln -s "$w/ours" "$w/our/rmdir"

mkdir_cases=(
  "a" "a b c" "-v a" "-pv x/y/z" "-p x/y/z x/y" "-p ./g1//g2/" "-pv x/y/w/../v" "-p /" "-p ."
  "f" "-p f" "-p f/x" "-pv f/" "''" "-p ''" "-v a a" "-v -- -m" "-- -p -v" "a -p b/c" "-"
  "-v \"a'b\"" "-v 'a b'" "-v \$'n\\nl'" "-v 'a\"b'" "-v 'a\$b'" "-v \$'\\303\\251'" "-v \"a'\\\$b\""
  "-p ro/a/b" "ro/a" "-pv ro" "-p -m 700 ro"
  "-m 755 m" "-m 700 -p h/i/j" "-pm =,u+w h" "-m 1777 m" "-m 7777 m" "-m 4 m" "-m 0 m" "-m 00755 m"
  "-m 0755 sg/m" "-m 00755 sg/m" "-m 2755 sg/m" "-m 4755 sg/m" "-m 04755 sg/m" "sg/m" "-p sg/m/n"
  "-m g-s sg/m" "-m =755 sg/m" "-m +755 sg/m" "-m -2000 sg/m" "-m -0 sg/m" "-m g=rx sg/m" "-m a=rwx sg/m"
  "-m g+s,g-s sg/m" "-m u+w sg/m" "-m =rwx sg/m" "-m +t sg/m" "-m u+s,g-s sg/m" "-m 1777 sg/m" "-pm +t sg/n/o"
  "-m +t m" "-m g-s m" "-m g+s m" "-m +s m" "-m u+s m" "-m o+s m" "-m ug+t m" "-m u-x+t m" "-m u+rws,o=t m" "-m +s,=rwx m"
  "-m g=rx,g+s m" "-m =rx m" "-m u=g m" "-m a+ m" "-m + m" "-m = m" "-m =0 m" "-m +X m" "-m o=u-w m"
  "-m u=rwx,g=u-w,o= m" "-m -w m" "-m -755 m" "-m u+r,-w m" "-m go-rwx m" "-m u=,g=,o= m" "-m +w m"
  "-m a=rwx m" "-m =x m" "-m o+=r m" "-m go=u m" "-m g=o m" "-m ua+r m" "-m u+rwX-w m" "-m u=rw+x m"
  "-m +7,o-r m" "-m =755,u+s m" "-m 7 m" "-pvm 711 k/l"
  "-m 9 m" "-m 08 m" "-m 77777 m" "-m u+q m" "-m ,u+w m" "-m u+w, m" "-m '' m" "-m rw m"
  "-m a m" "-m u=755 m" "-m =7u m" "-m +755x m" "-m u+wu m" "-m \"a'b\" m" "-m 'a\\b' m" "-m \$'\\n' m"
  "" "-p" "-v" "-q a" "-pq a" "-m" "--mode" "-p -m" "--foo a" "--foo=1 a" "--ver a" "--v a"
  "--parents=1 a" "--verbose=x a" "--mode=700 a" "--mode 700 a" "--mo=700 a" "-m700 a" "-pm700 a"
  "--par --verb a/b" "--context=x a" "--context a" "--cont a" "-Z a" "-Zpv a/b" "-m 700 -m 755 a"
)

rmdir_cases=(
  "e" "-v e" "n" "f" "nope" "l" "l/" "lf/" "f/" "e/" "-v l/" "-p l/" "e e" "-v e e" "-p e" "''" "-v \"a'b\""
  "-p a/b/c" "-pv a/b/c" "-pv a/b/c/" "-pv a//b//c//" "-p q/w/e" "-pv q/w/e" "-pv q/w/e x/y" "-p a/b"
  "a/b/c a/b a" "-v a/b a/b/c" "--verbose --parents a/b/c" "-pv x/y/../y" "-v ." "-v .." "-pv /"
  "--ignore-fail-on-non-empty n" "--ignore-fail-on-non-empty -pv q/w/e" "--ignore-fail-on-non-empty -v n f"
  "--ignore-fail-on-non-empty l/" "ro/in" "--ignore-fail-on-non-empty ro/in" "--ignore-fail-on-non-empty ro/nn"
  "--ignore-fail-on-non-empty -p ro/in" "-p ro/in" "-pv ro/nn/z" "--ig n" "--i -v n e"
  "-v" "" "-p" "--v e" "--verb e" "--ver e" "-q e" "-pq e" "--parents=1 e" "--ignore-fail-on-non-empty=1 n"
  "--foo e" "--foo=1 e" "-- -p" "-- -v e" "e -v" "-m e"
)
bad=0 n=0
for cmd in mkdir rmdir; do
  if [ $cmd = mkdir ]; then cases=("${mkdir_cases[@]}"); else cases=("${rmdir_cases[@]}"); fi
  for um in 022 077 002; do
    for c in "${cases[@]}"; do
      for who in gnu our; do
        d=$w/run-$who; rm -rf "$d" 2>/dev/null || { chmod -R u+rwx "$d"; rm -rf "$d"; }
        mkdir "$d" && cd "$d" && touch f && mkdir sg ro ro/in ro/nn e n a a/b a/b/c q q/w q/w/e x x/y \
          && touch ro/nn/z n/x q/z && ln -s e l && ln -s f lf && chmod g+s sg && chmod 555 ro || exit 1
        (umask $um; PATH=$w/$who:$PATH LC_ALL=C eval "$cmd $c" > "$w/$who.out" 2> "$w/$who.err"
         echo "status $?" >> "$w/$who.out")
        find . -printf '%p %M\n' 2>&1 | LC_ALL=C sort >> "$w/$who.out"
        chmod -R u+rwx "$d"; cd "$w" || exit 1
      done
      n=$((n + 1))
      if ! cmp -s "$w/gnu.out" "$w/our.out" || ! cmp -s "$w/gnu.err" "$w/our.err"; then
        bad=1; echo "sh: $cmd: umask $um, $cmd $c: FAIL (< GNU, > ours)"
        diff "$w/gnu.out" "$w/our.out" | head -10; diff "$w/gnu.err" "$w/our.err" | head -6
      fi
    done
  done
  # --help and --version: ours, not GNU's words
  for o in --help --he --version; do
    PATH=$w/our:$PATH $cmd $o > "$w/o.out" 2>&1 && grep -q "$cmd" "$w/o.out" \
      || { bad=1; echo "sh: $cmd $o: FAIL"; cat "$w/o.out"; }
  done
done
[ $bad = 0 ] && echo "sh: mkdir, rmdir: as GNU's ($n cases)"
exit $bad
