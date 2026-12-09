# QEmacs

QEmacs (Quick Emacs, by Fabrice Bellard and Charlie Gordon; MIT licence)
on MyNOS (mynos-gk8b), in the Terminal window: `qe FILE`. An Emacs in C,
about 1.3 MB, without Lisp: Emacs's keys, buffers and windows (`C-x 2`,
`C-x o`), `M-x`, keyboard macros, search and replace, a directory browser
(`C-x C-d`), Unicode; syntax highlighting for some 55 languages (OCaml, C,
Python, sh, Makefiles, Lua, Rust...) and for Zeta, MyNOS's language for
games (`.zt`).

`ports/qemacs/build.sh [ARCH]` fetches its source (a commit, its hash
fixed) and builds the terminal version (no X11, HTML, PNG, plugins) with
MyNOS's own compilers (musl-gcc in the dev containers), linked with
libmynos, as JOE (ports/joe). Nothing of MyNOS's changed for it.

`files/zeta.c` is MyNOS's own: Zeta's mode, from its lexer
(packages/zeta/src/syntax.ml) and SPEC: comments, strings, characters,
numbers, and the words: control, the commands and the vocabulary
(keywords' colour), the declarations' heads (functions' colour), the
types. build.sh compiles it in (QEmacs's modes are part of
the program: its plugins need dynamic loading, which MyNOS has not).

`qe` saves with `C-x C-s`, quits with `C-x C-c`; `F1` or `C-h` for help.
Checked 2026-12-09 on x86-64: OCaml, C and Zeta highlighted, a line typed
and saved, another file opened.
