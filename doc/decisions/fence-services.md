# Which services a confined program reaches

- **Issues:** mynos-belk; found with mynos-bn4n (the raw disk)
- **Date:** 2026-12-24
- **Status:** accepted: the three choices as proposed (the owner, 2026-12-24).
  Being written, in the order at the end
- **Before it:** `filesystem.md`, *Step 4 as built* (the fence of an agent's task)

## The question

An agent's task runs in a fence: its folder, the system read only, each
secret asked of a person. The fence is made by the services: each looks at who
calls. A program may connect to any service whose name it knows, so a service
that does not look is a hole. The disks' drivers did not (mynos-bn4n, closed).
Who else?

Read in the code on 2026-12-24, **not tried in a machine**:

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
service registry mount pager approvals console
service net            # (choice 1)
```

The file services come by themselves from the lines that mount them. All the
others are not there.

**Who refuses.** Not the services, and not the registry alone: a port is a
number, and who guesses it connects without asking for the name. The kernel
does, when a program connects:

- mountd marks a namespace as confined when it makes it.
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

## Order of the work

1. A program that tries each service of the table from inside a fence, and
   says what it got: the list above seen, not read; kept as the test.
2. Which services a task's tools really use: the recorder, on the lanes that
   run agents.
3. The kernel's table, the registry's grant, `service` in the profiles.
4. Signals inside the namespace only.

## Not here

Limits of memory and processor time for a task; users; what an unconfined
program can do.
