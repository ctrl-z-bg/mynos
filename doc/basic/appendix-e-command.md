# Appendix E. The command `basic`

`pkg install basic` installs MyNOS BASIC; its files are in
`/disk/pkg/basic` (the program, `font.txt`, `palette.txt`, the tests),
its programs in `/disk/basic`.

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
machine on the whole screen, at `Ready.`. It is a service of the
package (`/disk/pkg/services/basic.rc`, which starts
`/disk/pkg/basic/boot.byte --full`; that copy starts the installed
`basic`, so an upgrade is never left behind). The shell is still there
on the text console, after `SYSTEM`. `basic --boot off` takes the
service away.

`basic -e` and `basic -p` need no graphical session: they write on the
Terminal (or wherever their output goes), and read `INPUT` from it.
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
mynos:/$ basic --test /disk/pkg/basic/tests/basic.md
basic examples: 51 passed, 0 failed, 2 for later
```

`basic -p /disk/pkg/basic/tests/measure.bas` measures how long the
longest operations take on this machine.
