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
| [A MyNOS network between houses](mynos-network.md) | MyNOS machines in different houses reaching each other by name over WireGuard, joined with a code (a hub, `net join`, the MyNOS network window); `tools/wg-join-test.sh` runs its steps against a hub in a container |
