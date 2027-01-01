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
libmynos. Nothing of MyNOS's changed for it.

Its commands that run programs work since revision 8, on libmynos's
`execve` and pseudo-terminals (doc/decisions/exec.md, pty.md): `M-!`
runs a command and shows its output, `M-x compile` (`C-x C-e`) and
`make` (`C-x m`) theirs, `M-x shell` gives MyNOS's shell in a buffer
(`C-o` toggles between its input and moving in the buffer). QEmacs's own
code, unchanged: `fork`, `setsid`, `posix_openpt`, `ptsname`, the
terminal's path opened, `execv` of `$SHELL` or `/bin/sh`. One upstream
bug patched (`patches/`): its shell mode read `TERM` without asking
whether it is set (MyNOS's console sets none: the commands crashed).
Revision 8 also made its table of descriptors' callbacks (256) as large
as select's sets, since libmynos then numbered a terminal's master from
340. libmynos now gives the lowest number free, as POSIX asks
(mynos-5brs), and QEmacs's table is enough: revision 9 drops that patch.
libmynos is linked into `qe`, so this holds on any MyNOS 2.1 it runs on.

`files/zeta.c` is MyNOS's own: Zeta's mode, from its lexer
(packages/zeta/src/syntax.ml) and SPEC: comments, strings, characters,
numbers, and the words: control, the commands and the vocabulary
(keywords' colour), the declarations' heads (functions' colour), the
types. build.sh compiles it in (QEmacs's modes are part of
the program: its plugins need dynamic loading, which MyNOS has not).

`qe` saves with `C-x C-s`, quits with `C-x C-c`; `F1` or `C-h` for help.
Checked 2026-12-09 on x86-64: OCaml, C and Zeta highlighted, a line typed
and saved, another file opened.
Revision 8 checked 2026-12-23 (next 72d38e30) on the three architectures
(AArch64 on QEMU's virt, its console on the serial port): `M-! echo
from-sh; ls /`, `M-x shell` with commands typed and `exit`, then `C-x
C-c`, on MyNOS's console (no `TERM`); on i386 also `M-x compile`, and all
of it again with the Terminal window's `TERM=xterm-256color`.
Revision 9 checked 2026-12-24 (next 85c2e61e) the same way on the three
architectures, without the table's patch: `M-!`, `M-x compile`, `M-x shell`,
`exit`, `C-x C-c`; on i386 again with `TERM=xterm-256color`.
Revision 10 (Zeta's `stand` and `cells` coloured) checked 2027-01-01
(next 12164117) on the three architectures, installed by pkg in the
Terminal window: a Zeta buffer, `M-!`, `M-x shell`, `exit`, `C-x C-c`.
