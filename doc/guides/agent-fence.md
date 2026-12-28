# An agent in its fence

**What you get:** an agent's task that sees only its own folder, the
system and the configuration read-only, and none of your keys; more of
your files, or a key, when you say yes, from wherever your approvals
reach you (the `approve` command, the Approvals window, Telegram).

**What you need:**

- MyNOS from the branch `fs` of 2026-12-12 or later (confined
  namespaces and secretsd: doc/decisions/filesystem.md, proposals A and
  D);
- for agentd's tasks: a language model configured (manual 12) and
  `agentd`, started by hand (`agentd.byte &`; manual 12.10).

**How long:** ten minutes.

The details are in the manual: 7.10 (namespaces, confined, secrets),
13 (`ns`, `bind`, `approve`), E.19 (mountd: `confine`, `view`). Why it
works this way: `doc/decisions/filesystem.md`, *Step 4 as built*.

## 1. What a task sees

agentd runs each task confined, in the profile `task`
(`/etc/profiles/task` on the RAM disk): its folder
`~/agents/task-N` read and written; `/`, `/usr/local` and
`/etc` read-only; a `/tmp` of its own (`/tmp/task-USER-N` outside, with your number); and
`/etc/secrets`, each read asked of you.
To see it for yourself, a shell in the same fence:

```
mynos:/home/user$ mkdir /home/user/proj
mynos:/home/user$ ns -p task PROJECT=/home/user/proj
ns: namespace 3 (exit: back to the one before)
mynos:/home/user$ ns
namespace 3
memrofs on / (ro)
fatfs:etc on /etc (ro)
secrets on /etc/secrets (ro)
fatfs:local on /usr/local (ro)
fatfs:home/user/proj on /home/user/proj
tmpfs on /tmp
mynos:/home/user$ ls /home/user/notes.txt
sh: ls: /home/user/notes.txt: No such file or directory
mynos:/home/user$ echo x > /etc/hosts
sh: /etc/hosts: Read-only file system
```

It is a fence, not a view: a program that asks `fatfs` for
`home/user/notes.txt` directly, past the mount table, is refused too
(the file services check who asks).

The same holds for the other services. A task has its console, the
network, the clock and the questions it asks you; it does not have what
you copied (the clipboard), the machine's power, the services' start and
stop, the display, the sound, the USB devices, the disk's sectors. For it
they do not exist: the kernel refuses their ports, also to a program that
guesses the number. It cannot end your programs either, nor record what
the others say. When it tries, `log` says so, once a service:

```
registry: clipboard: not for namespace 3 (pid 41): its profile does not name it
```

**Without the network.** What a task reads in its folder, it can send
out. For one that must not, the profile `task-offline`:
`ns -p task-offline PROJECT=/home/user/proj`. (agentd's tasks use `task`.)

**One service more.** If a task needs one, write it in `/etc/fences`: a
line for each profile, its name and the services. It is read when a fence
is made:

```
mynos:/home/user$ echo 'task clipboard' >> /etc/fences
```

## 2. Give it a folder

From inside, ask:

```
mynos:/home/user$ bind -r /home/user/photos /home/user/photos
```

`bind` waits: the question is yours, as an agent's actions are. Answer
it from another shell (a terminal window, ssh) or the Approvals window:

```
mynos:/home/user$ approve
1	pid 41, confined (profile task, namespace 3)	bind /home/user/photos at /home/user/photos, read-only
	task: its mount table (mountd)
mynos:/home/user$ approve 1 y
```

Then `ls /home/user/photos` works in the fence, read-only (`-r`); only
there.

## 3. Give it a key

```
mynos:/home/user$ cat /etc/secrets/llm.env
```

waits too: `approve` shows `read /etc/secrets/llm.env` from a confined
program; `y` lets this one read through, `n` refuses it. Each read asks
again.

Outside a fence, the keys go to the programs `secretsd`'s rules name:
`llm.env` to `llmd`, `wifi.env` to `wifid`, `ssh/` to `ssh` and `sshd`,
all of them to your shells. To change them, write
`/etc/secrets/rules`, one secret a line and who may read it:

```
mynos:/home/user$ echo 'llm.env llmd@init sh@init' > /etc/secrets/rules
```

(`PROGRAM@init`: a program init started; a program that only calls
itself llmd is not one.)

## 4. Leave the fence

`exit`: the shell before is in the system's namespace again; what was
bound in the fence goes with it.

## 5. Check

- `ns` inside says `namespace N` and the profile's table; outside,
  `namespace 0`.
- An agentd task's files are in `~/agents/task-N`, in the home of who started
  that agentd: its tasks from other machines too.
- `log` says `mountd: pid ... confined, profile task` for each task, and
  `secretsd: refused: ...` for each key not given.

- `log` says `registry: NAME: not for namespace N` for each service a
  task looked for and does not have.

`tools/run-tests.sh` runs these steps in lane b (`sec_ipc`): a confined
command reads its folder and not a key, a key given by `approve 1 y`
and refused by `approve 2 n`, a folder bound after `approve 3 y`, and a
program speaking fs/1 to fatfs directly refused outside its folder. If
this guide stops working, the suite says so.

## If something does not work

| You see | What to do |
|---|---|
| `bind` waits for ever | nobody answered: `approve` lists what waits; without approvalsd running, it is refused at once |
| `denied: not allowed (approvals)` | the answer was no |
| `denied: only a person answers` | `approve` was run by a program, inside the fence too: run it in a shell of yours, the Approvals window |
| a program in the fence says that a service is not there | `log`: `registry: NAME: not for namespace ...`; if it is right that it has it, `/etc/fences` |
| `not_found: no such profile` | the profile is not in `/etc/profiles` (the RAM disk's) |
| `umount /etc/...` refused inside: `hidden by the namespace's profile` | a fence's hiding stays |
| a program outside the fence gets `denied` on `/etc/secrets/...` | `secretsd`'s rules do not name it: `/etc/secrets/rules`, or run it from your shell |
| `ns` says `namespace 0` inside an agent's task | the task was started by an agent of before (an `agent` you run yourself is not confined: it is yours) |
