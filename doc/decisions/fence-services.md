# Which services a confined program reaches

- **Issues:** mynos-belk; found with mynos-bn4n (the raw disk)
- **Date:** 2026-12-24
- **Status:** accepted: the three choices as proposed (the owner, 2026-12-24).
  Written, and checked by the whole suite; the kernel's part is to be read by
  Alessandro
- **Before it:** `filesystem.md`, *Step 4 as built* (the fence of an agent's task)

## The question

An agent's task runs in a fence: its folder, the system read only, each
secret asked of a person. The fence is made by the services: each looks at who
calls. A program may connect to any service whose name it knows, so a service
that does not look is a hole. The disks' drivers did not (mynos-bn4n, closed).
Who else?

Read in the code on 2026-12-24, then tried in a machine (`fencetry`, below):
all the 30 services of a running system answered, by name and by port, a
signal went to a process outside, and the recorder started.

| A confined program can | because |
|---|---|
| turn the machine off, stop services that are not essential, turn drivers off for the next boots | `power/1`, `supervisor/1` answer anybody |
| read and change what the person copied, the last 20 things too | `clipboard/1`: the same |
| end processes outside the fence, if they have no privileges (`fatfs`, `secretsd`, the person's programs) | the kernel's `kill` looks at privileges, not at namespaces |
| ask a USB device, a camera, the microphone, the display, the network, the phone | `usb`, `uvcd`, `soundd`, `displayd`, `netd`, `telegramd` do not look at the namespace. What each then allows is still to be read |

The network is another matter: the owner never said that a task has none, and
an agent uses it.

## The profile names the services

A profile (`/etc/profiles/task`) says what a program sees of the files. It
would say what it sees of the services too, one word a line:

```
service $CONSOLE
service mount pager approvals net time
```

The file services come by themselves from the lines that mount them. All the
others are not there.

**Who refuses.** Not the services, and not the registry alone: a port is a
number, and who guesses it connects without asking for the name. The kernel
does, when a program connects:

- mountd marks a namespace as confined when it makes it, and tells the
  registry its services.
- The registry answers a confined program only for the names of its profile,
  and with the answer *grants* that port to the namespace.
- The kernel lets a confined program connect to the ports granted to its
  namespace and to those of its own namespace's processes. To any other the
  answer is that there is no such port.
- A signal from a confined namespace reaches only that namespace.

A new service is then outside every fence until a profile names it. The checks
of the services that are inside stay: which folders, which secrets.

It costs a list of ports for each confined namespace in the kernel, looked at
once a connection and only for a confined program: the others pay one test.

**The other way:** each service refuses by itself, through one helper, and
those for a fence say so. No change in the kernel; but the C services are
one by one, a package's service that does not know the helper is open, and
`kill` still needs the kernel.

## The choices

1. **The network.** *Chosen:* as today, there for a task, as a line of the
   profile that can be taken away; and a second profile, `task-offline`,
   without it. A task that reads the files of its project and has the network
   can send them out: that is so today.
2. **What is not in the profile: refused, or asked of a person?** *Chosen:*
   refused, and a line in the log with the service's name. A question for each
   service that a program tries (the display, the sound) would teach people to
   say yes.
3. **When.** *Chosen:* before ext2's step 3: this is a fence that is said to
   hold, and does not. The kernel's part is small (connect, signal, a table),
   but it is the kernel, so Alessandro should read it.

## As built (2026-12-24)

- **Kernel** (`process.c`, *fences*): `MYNOS_NS_CONFINE` puts a process in a
  namespace and in its fence, for good, and its children after it. `connect`
  asks `fenceReaches`: the registry's port, a process of the same namespace,
  or one granted (`MYNOS_NS_GRANT`). A port with a name is granted by that
  name (`MYNOS_NS_NAMED`, the registry's); one without is reached if its
  process is, since a service hands out ports of its own (soundd's streams).
  At first all went by process, and the probe found `keys` open to who had
  `console`: consoled has both. 32 fences, a bit for each process, 4 KB. `signal` reaches the namespace and
  those come from it; the recorder's calls are refused, but for marks. (The
  recorder was not in the table above: it gives everybody's messages to
  whoever starts it.)
- **Registry**: `allow` (mountd only) and the grants, those of the services
  already there at once: a program that confines itself has their ports in
  its memory and does not look them up again.
- **mountd**: `service NAME...` in a profile. A fence inside a fence keeps
  only what both have, services and whole file services (`tmpfs /tmp` gave
  back the whole `/tmp` to a task that had a folder of it).
- **`/etc/fences`** on the disk, `PROFILE SERVICE...`, adds services: the
  profiles are on the RAM disk, where nobody changes them.
- **`task-offline`**: by hand (`ns -p`); agentd's tasks use `task`.

Found on the way, in mountd: a process that ended was "not confined", and a
file service that asked just then kept the answer for the whole namespace;
and after a mountd started again a confined process had the system's table.

**Tried** by `tests/mounts/fencetry.c`, in lane b: each service by its name
and by its port's number, a signal outside, the recorder; the same in
`task-offline`, with a line of `/etc/fences`, and in a fence made inside
another.

## Not here

Limits of memory and processor time for a task; users; what an unconfined
program can do; the list of the processes and the kernel's log, which a
confined program reads; a semaphore of another program, whose number it
guesses (it can disturb, not read).
