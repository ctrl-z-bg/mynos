# xserver: X11 programs in MyNOS

X.Org's server, with a display part of MyNOS's: each window of an X11 program
is a window of MyNOS's, with its title, its place in the top bar, its menus
and its pointers. What is copied goes both ways between X programs and
MyNOS's, a text or a picture.

## Programs of another machine

With the package nettools (1.15 or later):

```
ssh -X alice@example.org gimp
ssh -X alice@example.org           a shell: X programs started there show here
```

The other machine needs `sshd` with `X11Forwarding yes` and the program
`xauth`, as most Linux systems have. `ssh -X` starts an X server for that
connection alone, and ends it: the programs of one machine do not see the
windows or the keys of another's, nor those of MyNOS's own programs.

## By hand

```
Xmynos :1 &
DISPLAY=:1 xeyes
```

Xmynos reaches no network: only this machine's programs connect to it
(`-listen tcp` changes that: anybody who can reach the machine could then
try). `-auth FILE` asks for a cookie, `-layout it` names the keyboard (MyNOS's
own without it), `-rooted` puts the whole X screen in one window, and
`-rooted -fullscreen` gives that window the whole screen, without MyNOS's
top bar (MyNOX's `startx`: X as the only view).

## An X desktop in a window

```
Xmynos :1 -rooted -geometry 1016x696 &
DISPLAY=:1 xeyes &
```

The whole X screen is one MyNOS window, among the others; an X window
manager, if one is started on it, manages the X programs inside it (this
package has none: twm and xterm are built by ports/mynox-x, for MyNOX,
whose `WINDOW=1 startx` is this mode). What is copied still goes both
ways, X's CLIPBOARD and MyNOS's, while that window has the keys: copied in
an X program, pasted in a MyNOS one, and back. The X screen keeps
the size it was started with. `ports/xserver/check.sh` checks it.

## Not there yet

GLX in the server, for programs of other machines (this machine's have OpenGL
from `ports/mesa`'s libGL); X's old bitmap fonts, but for `fixed`; a change of the
screen's size while the server runs; programs that move the pointer
themselves.
