# Several users on one MyNOS

- **Status:** being built on the branch `users` (epic mynos-t6ra; Cesare,
  2026-12-26). The text it follows is the RFC «più utenti in MyNOS»
  (https://claude.ai/artifact/1r7jtMf2Rv6PX43qv5sbLV), its suggestions
  included. **Alessandro's opinion is still to come** on the kernel's part
  below and on the screen: the kernel's change is in commits of its own, to
  be discussed, and changed, alone. Nothing of this is on `next`.

It takes the place of `identity-and-permissions.md`'s "one user", which was
a choice of November 2026.

## To try it

In this worktree, built: `tools/two-users.sh`. A window opens, cesare's; the disk
is its own, `tmp/two-users.img`. Then, from terminals of this machine:

    ssh -p 2222 ale@127.0.0.1            (password ale-demo)
      ls                                 her file; her home, /home/ale
      cat /home/cesare/cesare.txt        Permission denied
      kill clipboard                     denied; so is: service stop httpd
      sudo ls                            denied: ale is not an administrator
      shutdown                           asked of cesare (she is not at the screen), who answers: approve
                                         (the list), approve 1 n
      gui                                a desktop of her own; it says the port

    ssh -p 2222 cesare@127.0.0.1         (password cesare-demo)
      cat /home/ale/ale.txt              Permission denied: an administrator too
      sudo cat /home/ale/ale.txt         with cesare-demo: a file of ale's
      user                               who there is; user add NAME

Ale's desktop, seen from here: `ssh -p 2222 -L 5901:127.0.0.1:5901 ale@127.0.0.1`,
and a VNC viewer on `127.0.0.1:5901`. In the window, `gui` starts cesare's; 15 seconds later Ctrl-Alt-Home
asks who sits there: choose ale with the arrows, her password, Enter.

To share a program between the two, `chat@ale`: the guide's step 6
(`doc/guides/two-people.md`). `trace ls`, as ale: her own programs only. To lock:
`screensaver` in the window, then a key. (This machine has no sound card nor camera:
the group `room` changes nothing here.)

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
| `WATCHERS group` | who is in it may record everybody and read the kernel's log | userd |
| `OPEN port` | the port is for the other users too, or no more; or: is it? | its owner; the question, anybody |

What the kernel holds to them:

1. **Signals** (kill, stop, continue): a process signals only those of its
   own user; the system signals all. The rules of before stay (init, the
   drivers, a fence).
2. **Ports**: a process connects to the ports of the system's processes, of
   its own user's, and to those another user's program **opened**. Any other is one
   that does not exist, as beyond a fence.
3. **The recorder**: the system and the group userd names (the administrators)
   record everybody; another user its own programs. **The kernel's log** has
   everybody's messages: the system and that group.
4. **`getuid`** and its kin: the user. The user's own group has the same
   number, and is not in the list (`getgroups` puts it first).

**Not in the RFC: the ports.** The RFC names the signals only. Without 2, a
terminal window, which serves its shell's keys and text on a port, would be
open to every user who finds the number (they are small and guessed in a
moment). The alternative is a check in each program that has a port, forgotten
in the first new one. It is a few lines, in `fenceReaches`; to open one is said in the
program, once, for that port.

**Not in the RFC: the watchers.** The kernel does not know who is an
administrator, and the recorder is in the kernel. userd tells it a group's
number at start; what the group means stays userd's.

Changing user takes the privileges away: user 0 by `sudo` is not a driver.

**Open ports** (Cesare, 2026-12-26: what is a user's stays private, but can be shared
without asking an administrator). A port is closed when it is made. Its owner's
process opens it, and nobody else, the system included. It is closed again when it
passes to another process, when its process becomes another user's (the mark is the
user's number, compared at each connection), and while its process is in a fence,
where nothing can be opened. A fence holds who calls as before: an open port is
reached from inside only if it was granted. To open a port gives nothing else: no
signals, no files. The service asks who calls (`CALLER`).

**One's own recording.** The kernel keeps an event only if the process that did it, or
the one it was done to, is that user's at that moment: a program that becomes
another's by `sudo` leaves the recording there.

- The processes at the start are all there, as in `ps`. The interrupts are not: their
  "peer" is whoever was running, and their times would show another's keys.
- One recording at a time, as before. An administrator's takes the place of a
  user's, not the reverse. What an ended program left is read by its user's
  programs and by administrators; another user may only begin a new one.
- To read is allowed or not at each read: who left the administrators meanwhile
  reads no more.
- The system may record for one user (`TRACE_START`'s second argument): traced does.
- The counters (`TRACE_COUNTERS`, the processors' idle time) are for all but who is in
  a fence: totals, nothing by user. If one by interrupt line is ever added, it is
  not for all.

## Step 1: who is who

**userd** (`services/users/userd.ml`, `users/1`) has `/etc/users` (name, number,
home, groups; one line each, and `group NAME NUMBER` for groups of one's own)
and `/etc/secrets/users`, the passwords as bcrypt's hashes (musl's `crypt`,
2^10 rounds). init gives it the privilege (`users` in init.rc) and nobody
else. Without `/etc/users` there is one user: `user`, 1000, `/home/user`,
administrator. The groups with a meaning: `admin` 10, `shared` 100, `llm` 101, `room` 102.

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
(`MOUNT_SESSION`): the system's table with the user's home at `/home/user` too and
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
| registry | a name registered by a user's program is found by that user's programs only, and by none of the system's, which would take it for a service; opened, by the others as `NAME@USER` |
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

- The first user is number 1000, `/home/user`; its name is asked at a new disk's
  first start, with a password (Cesare's comment on the RFC, question 4). The disk says
  so: `/etc/firstuser` is `ask`, or the name to take without asking; without the
  file, `user`, as before, so that a disk in use, the suites and the demos never
  wait. The card scripts write `ask`, or `FIRSTUSER=NAME`. The home made with
  the disk, `/home/user`, takes the name then: `/home/cesare` (below).
- `/home/shared` is made with the second user, for the group `shared` (Cesare: yes,
  question 6).
- An account in `/etc/secrets/ssh/passwd` (from before the users) still enters,
  as the first user, if its name is nobody else's; so do the keys of
  `/etc/secrets/ssh/authorized_keys`. The others' are in their
  `~/.ssh/authorized_keys`.
- On ext2 a new file is its maker's; one the system makes in a home, that
  home's user's; elsewhere 0. It was 1000 for all.

### A home is /home/NAME (Cesare, 2026-12-27; mynos-t6ra.13)

At first every user's home was seen at `/home/user`, since the programs had that
path written in them. Trying the demo, Cesare found two people both "in
`/home/user`": the prompt did not say whose, and a path told to another person was
another folder for them. Now:

- **The list says it** (`/etc/users`), login sets `HOME` from it and starts there;
  `getpwnam` says the same. The first user's too: `/home/user` is the home of who is
  called `user`, and at a new disk's first start it is renamed with its user. After
  that a home keeps its name (`user rename` changes the user's only: paths are
  written in files). A disk in use stays as it is: its list says `/home/user`.
- **A program asks `HOME`** (`Users.home ()` in OCaml). `/home/user` remains as a
  second name of one's own home, for the programs from before: a bind in each
  session; in the system's table, the first user's, made by userd. A listing of
  `/home` leaves it out. It goes when nobody uses it.
- `tools/check-homes.sh`, in the suite: no new `/home/user` in the code. The
  applications and the packages ask `HOME` since mynos-t6ra.14 (published each at
  its next version), with a line of their own and not `Users.home ()`: a package's
  sources are compiled on the MyNOS that installs it, whose library may be from
  before. Left with it, on purpose: Minotaur (a story, and a file's contents in
  it), and sshd, which runs for no user.
- **A package's `config`** (mynos-t6ra.16): `/home/user/X` in a package is X in the home of
  who installs, `HOME`; the first user's when the system does (a card's first boot, `sudo`
  without a `HOME`, a package asked for by who is no administrator). Never in the home
  of who asked: the system would follow a link left there. The other users' files are for the
  program to make at their first start. The native DOSBox was the only package with one: its
  revision 2 did so, but was not published, as pkgsrc's DOSBox-X took its place
  (mynos-sn31), whose C: is the folder it is started with: `dosbox-x -fastlaunch ~/dos`.
- **The second name stays for now**: packages published before still have it written in, and
  so have disks in use (DOSBox's `mount c /home/user/dos`). It can go once the
  packages are published again.
- **An agent's task** has its files in the home of who asks, `~/agents/task-N`
  (2026-12-28, Cesare); those from other machines stay with the user whose agentd it
  is, the first one's as a rule. agentd is started by hand and is its user's, found by
  no other user, so its `HOME` is the answer. Its `/tmp` has the user's number in the
  name (`/tmp/task-1001-1`): two users' first tasks had the same folder, and the second
  one's commands did not run. The name can be guessed: a folder that is not this user's is
  left, and another name taken.
- **The drivers' switches** (`noradeon`, `igfxwindows`, `athnoht`, `rtobsd`...) are the
  machine's and not a person's: `/etc/drivers/NAME`, an administrator's to write
  (2026-12-28, Cesare). A disk from before may have them in the first user's home:
  **`/etc/drivers` is read first, then `/home/user`**, and one found there is said in
  the log, once. So of two files of a name the one in `/etc/drivers` counts (its word,
  for `igfxvideo`), and one that is turned on by being there is off only when it is in
  neither place. One function for all: `mynos_switch` (libmynos, `switch.c`). The
  Settings window writes them there, for an administrator, and turning one off
  removes both. One is read in `/etc/drivers` only: `ahciwrite`, the serials of
  the SATA disks that ahcid may write (mynos-85gq); without it a PC's own disk
  is read only.
- The first user is known by the number, 1000, not by the home's path. A second user
  cannot be called `user`.

## Step 2: closed doors, confirmations, sudo

| Door | Who | Where |
|---|---|---|
| a disk's sectors | the system: not an administrator either, without `sudo` | the drivers (`mynos_fromSystem`; ata) |
| the recorder | administrators; another user, for its own programs | the kernel, traced |
| the kernel's log | administrators | the kernel (`WATCHERS`) |
| power | administrators at once; another user too, at the machine and with nobody else in; else an administrator's password, or one is asked (below) | init |
| services: start, stop, on, off | administrators | init |
| a process of the system ended | administrators, through userd (`kill`, as before) | `users/1` signal |
| packages | administrators at once; for another user one is asked, then pkg runs as the system and its words come back | pkg, userd |
| the screen | who the console is for | displayd |
| the console | who the console is for, and who that user became there (`su`) | consoled |
| the clipboard | one each | clipboard |
| microphone, camera | who is at the screen (step 4), and the group `room` from anywhere | soundd, uvcd, mediad, rtcd; jsd says for whom |
| the network's settings (Wi-Fi, the VPN), ports below 1024 | administrators | wifid, iwmd, athd and the others, netd |
| the model (llmd) | administrators and the group `llm`: it is paid for | llmd |
| answers to what is asked | administrators, and a person as before; others see only their own questions | approvalsd |
| `/svc`'s requests | administrators: svcfs asks as the system | svcfs |

**An agent** has the user of who starts it. In a fence (`confined`) it is no
administrator for any of the services above (`Identity.admin`), whatever its
groups.

**To delete a user with its files** (`user delete`) is always asked of a person, of
an administrator too: it cannot be undone. `user remove` leaves the files.

**sudo** (`login.c`): a program like any other. userd looks that the user is an
administrator (in the list, and the process in the group), asks for the
password, and makes that process user 0; it then chooses its environment itself
and becomes the command. The password holds five minutes for the shell it was
typed in (the parent of `sudo`: its pid belongs to no other). Without a password
set, a person says yes (approvals). User 0 made so has no privilege: it is no
driver.

- It stays in the caller's namespace: paths mean the same with and without it.
- `sudo ls`, `sudo cat`: sh's own, run by a sh.
- In a window of the screen the console is a program of the user's, whose name
  the system's programs do not find: sudo gives the command its port
  (`MYNOS_CONSOLE=port:N`).

**Ctrl-C.** The kernel refuses the terminal's signal to a command that is
another user's. userd sends INT, STOP and CONT for a program to what descends
from it (a terminal and what was started in it), as Unix's terminals do; no
exception in the kernel. The console's and sshd's are the system's already.

**`su` in a window** (mynos-t6ra.7). A window of the desktop is a program of its user's,
and the kernel keeps its port from every other user: the user one becomes could not
read a key there. No exception for it. userd, given the password, starts a program of
the system's (`login -t`) that holds a pty; in it login makes the shell the other
user's, as in a session of sshd's. `su` stays the first user's, at its window, and
carries keys, text and the window's size between the two. The system's port is one for all, so
that pty answers its user, the system, and who descends from it (a `su` inside), nobody
else (`mynos_forkptyFor`). And as the system reaches every port, `login -t` says nothing on one
that is not of the process that asked. The window closed, the terminal hangs up. Who has the window sees what is
done in it, as with any `su`.

**Turning the machine off, for who is no administrator** (Cesare, 2026-12-27;
mynos-6f9x). On his Pi 500, ale's Shut down did nothing to be seen: an administrator
was asked, whose desktop was hidden behind hers. Now:

1. *Nobody else is in*, and she sits at the machine: at once. Who sits there could pull
   the plug; done by us, the disk is written first.
2. *Somebody else is in*: the menu's Shut down and Reboot open a window on her desktop
   (`gui/turnoff.ml`), with who would be interrupted and in what, and a password's
   field. An administrator's password: it goes on. Cancelled, or wrong: nothing
   happens, and it says so.
3. *By ssh*, or typed in a terminal while somebody is in: an administrator is asked, as
   before. The window seen from afar (her desktop by VNC) asks the password, alone too.

- **Who is in**: a user of the list with a program running, whatever started it: a
  desktop, ssh, a program left to run. What is there with nobody at it does not count:
  the console's shell (init knows its pid), and the first user's desktop with nothing
  opened in it (`gui`, the Welcome window, the screensaver's watch). That desktop is
  there whenever another user is at the screen, whose seat is inside it: if it counted,
  1. would never happen. One window opened in it, and the first user is in. Another
  user's desktop counts, empty too: it was opened with a password. `sudo`'s command at
  the console counts as the first user's.
- **Who sits at the machine**: displayd's `sitter`; without a graphical session, a
  program that descends from the console's shell (`su ale` there).
- **init decides all of it**, by the kernel's identities, not by what the caller says:
  `power/1`'s `people` tells the answer to who draws the window, and it is made again when
  the request comes.
- **The password** goes from the window to init (`allowed`), which has userd look at
  it: a system's program may ask for anybody's. The window has no right; who has an
  administrator's password could do as much with `su`. A wrong one takes a second, one at a
  time, and is in the log.
- **Several administrators**: the window has the list of those with a password, one who
  is in first; the arrows or a click choose. None has one: it says so.
- A program in a fence, and one of another machine's, get neither 1. nor 2.: asked, or
  refused, as before; and are not told who is in.

**Another machine**: its programs are here the user of the same name's, or, if an
administrator opened that machine, the system's (`remote-users.md`).

**An administrator's own services.** A name registered by an administrator's
program, not confined, is found by the system's programs where the system has
none by that name: an ipcd, an agentd started in the shell work as before the
users. No other user finds it.

## Openings: shared without an administrator

Cesare, 2026-12-26: the policy was too closed. What is a user's stays private, but its
user can share it (mynos-t6ra.6). The kernel's part is above.

**A service for the others.** One line opens its port, `Identity.open_port` or
`mynos_openPort`; terminals, displayd's windows and all the rest stay closed, as
nobody opens them. The others ask for `chat@ale`:

- **The plain name never finds another user's.** Else ale could open `clipboard`, or
  the name of a service of the system while it starts again, and whoever asked for
  their own while it is not running would give her what they copy. To ask for `chat@ale`
  is to know whose it is.
- The registry takes the number, `chat@1001`; libmynos turns the name into it, asking
  userd. A closed name and one that is not there have the same answer. A number is
  never given twice, so `chat@1001` is not another person's later.
- No name has an `@` in it. Who writes one today means something else and never meets
  the registry: libmynos's abstract Unix sockets (`@name`, files in `/tmp`) and the
  callers in `llm.env` (`claude@pi400`: a program and a machine). Another machine's
  service is `pc/chat`: the machine before a slash, the user after an `@`.
- In a fence, the profile names it as the registry has it, `service chat@1001`, and an
  agent's program looks it up with the number (it may not reach userd).
- `user open`, and the registry's `opened`, say what is open and whose. `list` does
  not: it has the names that a plain lookup finds.

**The list the system's programs get** had the first user's names too. A service's
process is known from there (the keeper of the secrets, the pager, the bridge): now
the system's name comes first, as in a lookup, and the file systems take for the keeper
and the pager only a process of user 0.

**traced** records for whoever asks, so in the kernel every recording is its own. It
holds them to who asked, by the kernel's rules: a user's gives way to an
administrator's, who asked is told why; nobody else stops or reads it; it is dropped
when who asked ends. One that was stopped is kept a minute from who may not read it,
who would otherwise begin a new one over it before it is fetched.

**The microphone and the camera from afar: the group `room`.** Off at the start. Who is
in it uses them when another has the screen, or by ssh; a program in a fence does not.
From the next login; taken away, what was going on ends or is silent within a second.
Who records first has the microphone, as among one's own programs: who sits at the
screen may find it busy, and nothing on the screen says who is listening. It is an
administrator who chose so.

**What was not shut** and is now, found on the way:

- a stream both ways (`duplex`) went on hearing after another user took the screen: it
  ends as a recording does. Euterpe, which records with it, keeps the take and says
  "Recording stopped: another user has the screen";
- mediad gave the microphone to any program that asked as rtcd does (`rtcring/1`): to
  the system's only;
- rtcd let any program act on another's call, by its number: a call is its maker's;
- a request refused by soundd before the shared ring that follows it: both waited for
  the other for ever, and soundd served nobody.

## Step 3: a desktop each

`gui`, typed by a user the screen is not for (by ssh, or after `su`), starts
that user's own displayd: `displayd -m 1280x800 -p PORT`, the same program
without hardware or privilege. It composes in memory, has the name `display` in
the user's session (so every program finds it as it is), and starts a vncd of
its own on port 5900 + (number - 1000) of this machine: ale, 1001, has 5901.
From another machine: `ssh -L 5901:127.0.0.1:5901 ale@MACHINE` and a VNC viewer on
127.0.0.1:5901.

- It stays when the ssh ends, with its windows; `gui` finds it again; `gui stop`,
  or the menu's Exit, ends it.
- vncd asks for no password, as before. Two checks take its place: vncd serves
  sshd and its own user's programs only; sshd takes nobody to a server of
  another user's on this machine.
- **Another user's `ssh -L` is that user's**: the connection is made by a program
  of the user (`nettools nc`, through the login), not by sshd. This machine's
  servers know a person by who connects, and from sshd they took anybody for the
  first user: httpd's page `/screen` gave ale the first user's screen and
  keyboard. The first user's own forwarding is sshd's, as before.
- Memory: the composed picture, W x H x 4 (4 MB at 1280x800), and the windows;
  the "screen" it would copy to is never touched.
- The first user's screen: what changed in its path is one test for each copy to
  it. Its speed was not measured.

## Step 4: two people at one screen

**Ctrl-Alt-Home**, or "Switch user" in the MyNOS menu where there are other users,
shows the **gate**: the names and a password. Who gives theirs has the screen, and
finds their desktop as they left it; the others' go on, unseen.

- One displayd touches the hardware, the system's. Another user's desktop is the
  displayd in memory of step 3, whose picture is, there, one window with the whole
  screen, on a workspace apart ("a seat"). If that user has one already, begun by
  ssh, it is that one, at the screen's size from then on.
- The gate is a workspace apart too, with no window. The system's displayd draws it
  and reads its keys itself; userd looks at the password. No program sees either.
- Such a desktop may make its one window there, and nothing else.
- **The keys** come to displayd from consoled. While a session is on they are
  displayd's alone: consoled gives the raw mode that a program of the system holds
  to nobody else until it is given back.
- **The microphone and the camera** are for who is at the screen, whoever it is
  (`sitter`, asked of displayd). A recording begun before is stopped; a call sends
  silence and no picture, and a page hears and sees nothing, until its user is back;
  the devices are free for the other meanwhile. Pages ask through jsd, a program of
  the system: it says for which browser (`call_for`, webaudio/1 and rtc/1), and
  mediad and rtcd take that word from the system's programs only.
- **After the screensaver** the gate, where the first user has a password: the first
  key, or the pointer moved, shows it, and that key is not typed into the password.
  Another user's desktop left alone goes to the gate too, after the time the first
  user's screensaver waits (ten minutes if it never waited), a film in it or not.
- While a seat or the gate is shown, the first user's viewers (vncd, a screenshot)
  get black and type nothing, and that user's programs neither end the session
  nor change the screen's size or workspace: ending it would leave who sits there
  at the first user's text console.
- The first user without a password enters by Enter, as at the start. Another user
  without one does not. Alone and without a password there is no gate.

**Otherwise than in the RFC.** There every user's displayd is a window of the main
one, the first user's too. Here the first user's windows are the main one's
own, as always: who is alone pays no copy, and nothing changes in their path. If
Alessandro prefers them all equal, it is the first user's session that moves.

**A video in a seat** goes on the display controller's planes (mynos-t6ra.9): the layer is
the main displayd's, for the seat's window; the seat's displayd asks for it, keeps it at
the program's window, and leaves the holes in its picture where nothing of its own covers
the video. The pictures go from mediad to the main one, as always. One for a desktop. A
VNC viewer of that desktop sees the hole black meanwhile.

**Not done:** at most four others at once. **Not measured:** the extra
copy on a Raspberry (each frame of a seat is copied once more). Never run on a real
machine.

## Step 5: Unix permissions on ext2

On an ext2 **system disk** each request is held to the owner, the group and the mode of
what it touches, by ext2fs, with the caller's user and groups as the kernel says them
(mynos-t6ra.5). Three checks, in this order, and whoever refuses wins:

1. the fence (Fsguard), for an agent's task: what its namespace does not show or shows
   read-only. A mode never opens what a fence hides;
2. `/etc/secrets`: secretsd's alone;
3. the owner's rule: the modes here; the homes (`Homes`, step 1) on FAT, and on an ext2
   disk not yet put in order. Never both: here `Homes` is silent.

- **A home is private by its mode**, 0700, and its user may open it with `chmod`, without
  asking anybody. Before, nobody could.
- **An administrator is as the owner of what is user 0's**, and of nothing else. Unix would
  want `sudo` to edit `/etc`; here one person alone never needed it, and must not now. What
  an administrator makes there, where only that rule lets them, is user 0's, or the
  next administrator could not change it. **Not `/home` itself**: whoever owns it could
  rename a home and put another in its place (found by the old test, `two.py`).
- The same for an administrator's agent, held by its fence, as with `Homes`. This is the one
  place where a program in a fence counts as an administrator's: the services do not take
  it for one (`Identity.admin`).
- **`/home/shared`** is 0:100, 2770: what is made there is of the group `shared`. For all to
  change it, the users' umask is 002 (login). It opens nothing elsewhere, as each user has
  a group of their own; a new file says 664 and not 644.
- Enforced: r and w at the open, x of each folder on the way, r to list, w and x of the folder
  to make, take away or rename; the sticky bit; `chmod` by the owner; `chown` by user 0,
  a group by the owner among their own. Set-user-id bits lend nothing.
- **x on a file does not stop it from being run.** Programs come without it: pkg's, scp's,
  a script just written; they start today. `access` and `ls` say what the bit says. To change it
  is to find all who write programs first (mynos-t6ra.11). A known difference from Unix.
- `access` asks the service (fs/1, 26), which answers as an open would, the administrator's
  rule included; pagerd asks it for the program that maps a file.
- **`/tmp` does not hold programs to the modes**: what a user makes there is that user's, whole
  (step 1), stricter than Unix towards the others and looser towards oneself. Two users share
  in `/home/shared`.
- Other ext2 drives, a USB stick's: modes kept and shown, nobody held to them. Their numbers
  are another machine's users.

**The disks of before** are put in order once, at their first start with this ext2fs, while
they are used, a folder at a time between the requests: 1000 becomes 0 in `/etc`, `/var` and
`/usr/local`, the homes 0700 and their users', `/home/shared` as above. Then the mark is
written, `/etc/permissions`, last: a power cut before it, and the next start does it again,
which changes nothing twice. 100000 files take about a minute (i386, KVM), ext2fs's memory
stays at 12 MB, and a command meanwhile takes as long as after. Until then the homes are held to `Homes`. A disk made by
`tools/ext2-disk.py` has the mark already. On a Linux machine a card's `/etc` then needs
`sudo` (`ext2-system-disk.md`, choice 4).

**Names.** `getpwnam`, `getgrgid` and their kin ask userd; a home is the list's, `/home/NAME`.

**`setuid`.** A program of the system's becomes any user with `setgroups`, `setgid`, `setuid`, as
Unix's root does, for good: libmynos asks userd (`users/1`, 16), which alone may change a
process. It gives root nothing it had not (`login -f`). The number need not be in
`/etc/users`. A user has the group of its own number: another given with `setgid` is one more of
its groups, and `getgid` says the user's. `setegid` is as `setgid`, for the `setuid` that
follows: until then what the program makes is still the system's. Not `seteuid`, which would
come back: refused. A
user's own calls are refused as before.
