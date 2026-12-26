# Several users on one MyNOS

- **Status:** being built on the branch `users` (epic mynos-t6ra; Cesare,
  2026-12-26). The text it follows is the RFC «più utenti in MyNOS»
  (https://claude.ai/artifact/1r7jtMf2Rv6PX43qv5sbLV), its suggestions
  included. **Alessandro's opinion is still to come** on the kernel's part
  below and on the screen: the kernel's change is in commits of its own, to
  be discussed, and changed, alone. Nothing of this is on `next`.

It takes the place of `identity-and-permissions.md`'s "one user", which was
a choice of November 2026.

## The kernel: a number and a short list

Each process has a **user**, a number, 0 the system, and at most 32
**groups**, numbers too. The parent's at spawn and fork, kept by exec. The
kernel says them, and holds four things to them; names, passwords, what a
group is for, who is an administrator are userd's and the services'.

One native call, 52 (`mynos_user`, `mynos.h`):

| Operation | What | Who |
|---|---|---|
| `OF pid`, `CALLER channel` | pid, user, groups, whether it is in a fence: all in one call | anybody |
| `SET pid` | that process's user and groups; its privileges go | userd (`MYNOS_PRIV_USERS`) |
| `DROP` | the caller's groups, fewer: the kernel checks that they are among its own | anybody |
| `REVOKE user group` | no process of that user is in that group any more | userd |
| `WATCHERS group` | who is in it may use the recorder and read the kernel's log | userd |

What the kernel holds to them:

1. **Signals** (kill, stop, continue): a process signals only those of its
   own user; the system signals all. The rules of before stay (init, the
   drivers, a fence).
2. **Ports**: a process connects to the ports of the system's processes and of
   its own user's. Another user's port is one that does not exist, as beyond a
   fence.
3. **The recorder and the kernel's log**, which have everybody's messages: the
   system, and the group userd names (the administrators).
4. **`getuid`** and its kin: the user. The user's own group has the same
   number, and is not in the list (`getgroups` puts it first).

**Not in the RFC: the ports.** The RFC names the signals only. Without 2, a
terminal window, which serves its shell's keys and text on a port, would be
open to every user who finds the number (they are small and guessed in a
moment). The alternative is a check in each program that has a port, forgotten
in the first new one. It is four lines, in `fenceReaches`.

**Not in the RFC: the watchers.** The kernel does not know who is an
administrator, and the recorder is in the kernel. userd tells it a group's
number at start; what the group means stays userd's.

Changing user takes the privileges away: user 0 by `sudo` is not a driver.
