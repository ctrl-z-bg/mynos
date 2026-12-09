# GNU Emacs

GNU Emacs 31.1 on MyNOS (mynos-5irg), in a terminal: `emacs -nw`. Its own
Lisp and its packages run as they are.

`ports/emacs/build.sh` fetches Emacs's and ncurses' sources (their
hashes fixed; Emacs's signature is GNU's) and builds them in the
mynos-dosbox container: Emacs for Linux with musl first (it runs there, to
compile its Lisp), then the same objects linked with libmynos, as
MyNOS's programs. There is no dump yet: Emacs loads its Lisp at each start
(about 15 seconds under KVM), and needs
`EMACSLOADPATH=/disk/pkg/emacs/share/emacs/31.1/lisp:` and a `TERM`
(`linux` for colours, `vt100`).

What MyNOS gained for it: libmynos's directory descriptors (`open` of a
directory, `O_DIRECTORY`, `O_PATH`, `fdopendir`), the `*at` functions,
`/dev/tty`, `FIONREAD` and `fcntl` on the console and files, `chmod` and
`chown` (accepted: no permissions), `umask`; consoled's Alt as Meta (ESC
before the key) and Ctrl-H; the console's scrolling region (DECSTBM).

Not yet: the dump (a fast start), processes (shells, compilers, git),
timers on signals, Tetris's pieces drawn in the wrong columns, a package.
GPL 3 or later: Emacs's own licence.
