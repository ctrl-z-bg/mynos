# Guides

Each guide leads to one result, step by step: what you get, what you
need, the steps in order, how to check that it worked, what to do when
it did not. They point to the manual (`doc/manual`) for the details
instead of repeating them, and to `doc/decisions` for the reasons.
Where a guide's steps are what a section of `tools/run-tests.sh` runs,
it says so: the suite keeps it true.

| Guide | What you get |
|---|---|
| [Using one MyNOS from another](remote-ipc.md) | a Pi's files read from a PC, a PC's program with its window on the Pi's screen (remote IPC) |
| [MyNOS from Python](python.md) | every service of MyNOS a Python object, a Python class a service of MyNOS's; the same from a Linux PC: a window on MyNOS's screen drawn there, something of the PC's given to MyNOS; the suite's lane f runs its blocks (x86-64) |
| [A MyNOS network between houses](mynos-network.md) | MyNOS machines in different houses reaching each other by name over WireGuard, joined with a code (a hub, `net join`, the MyNOS network window); `tools/wg-join-test.sh` runs its steps against a hub in a container |
| [Mounting a stick or another machine](mounts.md) | a USB stick at `/mnt/usb0`, another computer's folder at `/net/NAME` (sshfs), another MyNOS's disk at `/net/NAME/disk`; the suite's lanes b and j run its steps |
| [Two people on one MyNOS](two-people.md) | somebody else on your MyNOS, by `ssh` or at the same screen, with files and a desktop of their own; the screen locked; a folder, a program, the microphone shared (branch `users`); the suite's lane k runs its steps |
| [An agent in its fence](agent-fence.md) | an agent's task that sees only its folder; a folder or a key given when you say yes (`ns -p`, `bind`, `approve`, secretsd's rules); the suite's lane b runs its steps |
| [A card ready to start: the MyNOS Imager](imager.md) | a Pi's card or a PC's stick that starts set up (name, keyboard, Wi-Fi, ssh keys, packages, services) from a profile of a few lines (`tools/mynos-imager.sh`); `tests/imager/run.sh` runs its steps |
| [Moving a MyNOS to the new hierarchy](new-hierarchy.md) | an old disk, a Pi's card, converted to `/etc`, `/home/user`, `/var`, `/usr/local` (`tools/disk-convert.sh`), the packages again for generation 2.1; `tests/diskconvert/run.sh` runs its steps |

| [Building a program for MyNOS with pkgsrc](pkgsrc.md) | a program of pkgsrc's collection (zlib, Lua, less, git, Emacs with and without X, tmux, SQLite, Tcl) cross-built for MyNOS x86-64 as a package, and tried in MyNOX; what to do when one does not build, and when its build runs what it builds (Emacs) |
| [MyNOX: a Unix-like system on MyNOS](mynox.md) | MyNOX started in QEMU: BusyBox's shell, an SSH login from your PC, a program compiled inside, git over https, X, on MyNOS's kernel and services; the suite's lane c runs most of its steps |
| [Claude Code on MyNOS](claude-code.md) | Anthropic's Claude Code (its Linux musl build, unmodified) started on MyNOS x86-64; bash and BusyBox for its Bash tool, BusyBox's commands at the end of bash's `PATH` only; `claude -p` and its full screen in the Terminal, with your own account; a memory telling it it is on MyNOS |
