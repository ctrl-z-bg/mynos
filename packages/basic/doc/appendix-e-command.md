# Appendix E. The command `basic`

`pkg install basic` installs MyNOS BASIC; its files are in
`/usr/local/pkg/basic` (the program, `font.txt`, `palette.txt`, the tests),
its programs in `/home/user/basic`.

```
basic                   the machine in a window, at Ready.
basic FILE.bas          the machine, with the program loaded and run
basic -e 'LINE'         a line run here, on standard output
basic -p FILE.bas       a program run here, on standard output
basic --test FILE.md    the examples of a Markdown file run as tests
basic --full [FILE.bas] the machine on the whole screen
basic --boot on         on the whole screen at every boot
basic --boot off        MyNOS's own start again
```

## The whole screen, at boot

`basic --full` starts the graphical session if it is not on, gives the
machine the whole screen (no desktop, no top bar, no frame), and ends
the session at `SYSTEM` if it started it. Ctrl-Alt-End ends the session
from anywhere, as always.

`basic --boot on` makes MyNOS start that way: after its services, the
machine on the whole screen, at `Ready.`. It writes `basic --full` in
`/etc/autostart`, the line the first shell of a boot runs as if it were
typed (so BASIC has the keys, as a command typed has); after `SYSTEM`,
the shell's prompt is there. `basic --boot off` deletes the file (it
leaves alone an `/etc/autostart` that runs something else). If you
press a key in the first seconds of the boot, before the disk is there,
the shell does not run it: type `basic --full`.

`basic -e` and `basic -p` need no graphical session: they write on the
Terminal (or wherever their output goes), and read `INPUT` from it.
Nobody is there to answer the questions of permission: `--allow
example.test,clipboard/set` names the hosts and the service requests
they may reach (`--allow '*'`: all), and the others are refused;
`links` lets another machine link with this one (`LINK`, waiting), and
an address lets `LINK` reach the machine waiting there.
`CLS`, `COLOR`, `BORDER`, `LOCATE`, `BEEP`, `SOUND` and `PLAY` do
nothing there; the drawing statements are an error (`PSET needs the
window`). The exit status is 1 when the line or the program stops on
an error.

```
mynos:/$ basic -e 'PRINT 2^100 / 3'
422550200076076467165567735125.3333333333…
mynos:/$ basic -e 'FOR i = 1 TO 3 : PRINT i; : NEXT'
123
```

`basic --test` runs a manual's examples, as the tests of MyNOS do with
this one and with `doc/decisions/basic.md`:

```
mynos:/$ basic --test /usr/local/pkg/basic/tests/basic.md
basic examples: 51 passed, 0 failed, 2 for later
```

`basic -p /usr/local/pkg/basic/tests/measure.bas` measures how long the
longest operations take on this machine.
