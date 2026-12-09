# mg

mg 7.3, the portable version (github.com/ibara/mg) of OpenBSD's Mg: a small
editor with Emacs's keys, buffers and windows, without Emacs Lisp. Public
domain, with BSD and ISC parts. 500 KB, it starts at once.

`ports/mg/build.sh [ARCH]` fetches it (its hash fixed) and builds it with
MyNOS's own compilers, linked with libmynos, as MyNOS's C programs. It brings
its own small curses and terminal database: no other library.

What it needed was not MyNOS's but musl's: BSD headers (`sys/queue.h`,
`sys/cdefs.h`, written here in `include/`), a few includes
(`include/mynos-prelude.h`), and `__unused`, a field's name in musl, taken
out of its sources (`patches/`).

On MyNOS: in a Terminal window, `TERM=vt100 mg FILE` (the Terminal sets no
`TERM` yet). Tried: opening, editing, saving, a new file, M-x with Escape
and with Alt, two windows, quitting. Not tried: what runs other programs
(`M-!`, compile, grep), batch mode (`-b`: a pseudo-terminal).
