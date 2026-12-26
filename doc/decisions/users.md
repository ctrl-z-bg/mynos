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

## Step 1: who is who

**userd** (`services/users/userd.ml`, `users/1`) has `/etc/users` (name, number,
home, groups; one line each, and `group NAME NUMBER` for groups of one's own)
and `/etc/secrets/users`, the passwords as bcrypt's hashes (musl's `crypt`,
2^10 rounds). init gives it the privilege (`users` in init.rc) and nobody
else. Without `/etc/users` there is one user: `user`, 1000, `/home/user`,
administrator. The groups with a meaning: `admin` 10, `shared` 100.

- To become a user: `Login` with the password, for anybody; `Become` without,
  for a process of user 0 only. The process that asks is the one that changes.
- A wrong password takes a second and one is tried at a time; a name that is not
  there takes as long and gets the same answer.
- There is always one administrator. A number is never given twice.
- A user is removed with its programs; its files stay (to delete them is
  irreversible: step 2).

**login** and **su** (`services/users/login.c`): ask userd, then mountd for the
user's session, then `execve`: the pid and the console stay. `login -f` is for
the system's programs: init's console (`-`: the first user), sshd, displayd.

**A session is a namespace**, one for each user, shared by all of its programs
(`MOUNT_SESSION`): the system's table with the user's home at `/home/user` and
its secrets at `/etc/secrets`. The first user's is the system's own
namespace, so that nothing changes for it. What is mounted for all later (a USB
stick) is there in the sessions too.

**What is checked, and where** (the namespace hides, it does not protect):

| Where | What |
|---|---|
| fatfs, ext2fs (`Homes`) | a home is its user's alone, an administrator's programs refused too; `/home/shared` for the group; the rest of the disk read by all, changed by administrators. The list is read from the disk's own `etc/users`, not asked of userd, which reads it from there |
| tmpfs | what a user makes in `/tmp` is that user's: not listed, read or changed by another |
| secretsd | the system's secrets for administrators, then its rules as before; each user's own in `user-NUMBER/` |
| pagerd | a user's program may only map a file it lends, not one it names |
| registry | a name registered by a user's program is found by that user's programs only, and by none of the system's, which would take it for a service |
| mountd | the system's table changed by administrators only |
| sshd | the session's program, its sftp and its X bridge are that user's; no other user's program reads or writes a session's console |

**Fields of `Ipc.caller`.** The RFC gives it `user` and `groups`. They are in a
module of their own, `Identity`, asked by the service that wants them: a
package that contains `Ipc` would not start on MyNOS 2.1, whose runtime has not
the primitive. A pid is not used again, and the call gives all in one.

**Who may answer** (`approve`, secrets for `sh`): a program that became another
(`execve`) was no person's. One exception: what the system's login became,
once, started by a program of user 0.

### Chosen here, easy to undo

- The first user keeps the name `user`, 1000, `/home/user`; `user rename`
  changes the name alone. Cesare wants it asked at the first start (his
  comment on the RFC, question 4): to do.
- `/home/shared` is made with the second user, for the group `shared` (Cesare: yes,
  question 6).
- An account in `/etc/secrets/ssh/passwd` (from before the users) still enters,
  as the first user, if its name is nobody else's; so do the keys of
  `/etc/secrets/ssh/authorized_keys`. The others' are in their
  `~/.ssh/authorized_keys`.
- On ext2 a new file is its maker's; one the system makes in a home, that
  home's user's; elsewhere 0. It was 1000 for all.
