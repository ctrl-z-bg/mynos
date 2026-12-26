# Decision: whose a call from another machine is

- **Issue:** mynos-t6ra.8 (the epic of the users, `users.md`; the bridge,
  `remote-ipc.md`)
- **Date:** 2026-12-26
- **Status:** accepted by Cesare the same day, with his condition: light, and
  with the possibility to open everything, so that two MyNOS stay the ground
  for experiments that they are.

## The problem

ipcd, the bridge, makes the calls of another machine's programs. It is a
program of the system's, so a service here saw the system calling, whoever sat
there. With one user on each machine that was the same person. With two, ale at
the Pi would have read on the PC what is the first user's; and the bridge kept
out of the exported disk every home but the first's, her own too.

## What is done

**The same name is the same person.** The machine that calls says whose each
program is, by name. Here that name's user makes the call. Nothing to fill in.

| The program there is | Here it is |
|---|---|
| ale's, and there is an ale here | ale |
| the first user's, called `user` there or here | the first user |
| of the system's (a mount's, a service) | as that machine's first user |
| bob's, and there is no bob here | nobody: refused; ipcd's log here says how to go on |

**A machine may be open.** `ipc open pi400`: its programs may call every
service here, exported or not, in full, as this system's own do: every user's
files too. `ipc close pi400` ends it. An administrator says so, for a machine
trusted by its key, one by one (`/etc/ipc/open`). What stays out: the
secrets (`/etc/secrets`, and their keeper, unless it is exported by name).

**What does not change.** One user here: the calls are the bridge's, as before.
An ipcd of before on the other side, which does not say whose a program is: as
before too, with the first user's home only. The exports hold for everybody but
an open machine. Pairs already made go on as they are.

## How

The bridge starts, for each user of a link, a program of that user's (itself,
`ipcd --as PORT`, through `login -f`), and hands it the calls. So the kernel says
ale to every service, and the files, the ports, the screen, the microphone
follow from it with no line changed in any of them. The alternative, a field
"on behalf of" that each service looks at, is a check forgotten in the first
new service; it is also how the bridge worked for the homes.

- The helper connects back to a port made for it; the bridge takes the channel
  only from the process it started.
- `Ipc.remote` answers for a helper's calls as for the bridge's (machine, key,
  program): a service finds the caller to be a child of the bridge's.
  `Ipc.bridged` stays for the bridge itself: what it opened to a machine that
  proved its key (a whole recording, any answer of the approvals) is not a
  user's who comes from it.
- One helper for each user and link, not for each call. It ends with the link.
- A name is asserted by the other machine. **Who trusts a machine trusts who
  administers it**: they may make a user of any name there. It was so before:
  the machine as a whole was the first user.
- An ipcd started in a shell, not as a service, is a user's program and cannot
  become another: it does as before, with that user's rights.

## Not done

- A program of a user's on one machine called by the same user of another is
  found (the names of one's own); `chat@ale` through the bridge is not.
- A message goes through one more process where there are several users: not
  measured.
