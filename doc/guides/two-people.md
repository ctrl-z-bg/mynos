# Two people on one MyNOS

**What you get:** a second person on your MyNOS, with a password, files and a desktop
of their own, at your screen or from another computer; what you both want to share,
shared, and nothing else.

**What you need:**

- a MyNOS built from `next` (this is not on `main` yet), with a disk;
- to let them in from another computer, `nettools` 1.23 or later (`pkg upgrade`);
- a password of your own, if you want to leave the screen locked.

**How long:** ten minutes. To try it first without touching your disk:
`tools/two-users.sh` starts a MyNOS in a window with two people already in it.

The details are in the manual: 6.14 (the users, `sudo`, who may do what), 10.19 (their
desktop, the screen), 9.9 (`ssh`). Why it works this way: `doc/decisions/users.md`.
In the steps you are the first user, called `user` (with another name, chosen at the
first start, your home is `/home/NAME`), and the other person is `ale`.

## 1. Add them, and give yourself a password

```
mynos:/home/user$ user add ale
New password:
Again:
ale, 1001: /home/ale. It may enter by ssh, or with: su ale
mynos:/home/user$ user password
```

**Check:** `user` lists you both; `admin` is among your groups and not among theirs.

## 2. Let them in from another computer

```
mynos:/home/user$ service on sshd
mynos:/home/user$ service start sshd
```

From their computer: `ssh ale@MYNOS`, with their password.

**Check:** `ls` there shows their files, not yours; `pwd` says `/home/ale`,
and `/home/ale` from your shell says `Permission denied`: an administrator too.

## 3. A desktop of their own

From their `ssh`, `gui`: it says which port the desktop is on and what to type on their
computer to see it with a VNC viewer (10.19). `gui stop` ends it.

At your screen instead: **Ctrl-Alt-Home**, `ale` with the arrows, their password, Enter.
Your desktop goes on behind. The same key, your name and your password bring it back.

**Check:** what they open does not appear on your desktop, nor what you open on theirs.

## 4. Lock the screen

Ctrl-Alt-Home is the lock too: it asks who is there and for the password. It comes by
itself after the screensaver (`screensaver 5 15`: after five minutes, the screen off after
fifteen), if you have a password.

**Check:** `screensaver`, then a key: the names, not your desktop.

## 5. Share files

`/home/shared` is there from the second person on, for all who are in the group `shared`
(who is added is in it):

```
mynos:/home/user$ cp photo.jpg /home/shared
```

**Check:** they read it, and may change it.

## 6. Share a program

A program that serves others opens its port with one line; nobody has to allow it. Ale
writes `chat.ml`:

```ocaml
let port = Mynos.register "chat"
let () = if not (Identity.open_port port) then prerr_endline "the port stays closed"
let () =
  while true do
    let ch = Mynos.listen port in
    let user = (Identity.of_channel ch).user in
    (try Mynos.send ch (Printf.sprintf "hello, user %d" user);
         ignore (Mynos.recv ~timeout:2. ch) with Mynos.Error _ -> ());
    Mynos.free_channel ch
  done
```

and starts it with `ocaml chat.ml &`. You ask for it by its name and theirs, `ask.ml`:

```ocaml
let ch = Mynos.connect (Mynos.lookup "chat@ale")
let () = print_endline (Mynos.recv ~timeout:5. ch); Mynos.free_channel ch
```

**Check:** `user open` lists `chat@ale`; `ocaml ask.ml` says `hello, user 1000`. `chat` alone
is never theirs: a plain name is one's own, or the system's.

## 7. The microphone and the camera

They follow who is at the screen, and need nothing. To let ale use them from afar, or
while you have the screen:

```
mynos:/home/user$ user groups ale shared room
```

It counts from their next login. `user groups` says all the groups: those left out are
taken away, and without `room` what was recording ends.

**Check:** `record a.wav 3` from their `ssh`: before, `denied`; after, it records. Nothing on
the screen says that somebody is listening.

## 8. Do something as the system, for a moment

`sudo COMMAND`, for administrators, with your own password: for instance
`sudo ls /home/ale`. What ale may not do alone, `pkg install` or, from afar, `shutdown`,
is asked of you: `approve` in a shell, or the Approvals window.

At the screen, ale's menu turns the machine off at once if you have nothing open; if you
have, it says so to ale and takes your password.

## 9. Take somebody away

`user remove ale` ends their programs and leaves their files in `/home/ale`; `user delete
ale` deletes the files too, and always asks first.

**Check:** `user` no longer has them, and their `ssh` is refused.

## If something does not work

- **`ssh`: Permission denied.** The name and the password: `user` lists the names, `user
  password ale` gives another. *Connection refused*: `service status sshd`, then
  `service log sshd`.
- **Only the first user gets in.** A `nettools` from before the users: `pkg list` says the
  version, 1.22 (published) is needed.
- **Ctrl-Alt-Home does nothing.** There is only one user, or no graphical session
  (`gui`); a person just added appears within 15 seconds. In a virtual machine's
  window the key may be taken by the host.
- **Somebody without a password does not get the screen.** `user password NAME`.
- **`chat@ale` is not found.** The program has ended, or did not open its port (`user
  open`): the answer is the same, on purpose. An agent in a fence needs the name in its
  profile, with the number: `chat@1001`.
- **`room` given, and still `denied`.** They have to log in again.
- **The microphone is busy.** One program at a time: `record -i` says which.

## Not done yet

- On a FAT disk what is closed is each home, whole; on an ext2 one `chmod` counts, but a
  program runs without its x (mynos-t6ra.11).
- All of this has run in QEMU only: not yet on a PC or a Raspberry, nor with a real
  microphone or camera.

The suite runs these steps in its lane k: 1, 2 and 9 in `tests/users/two.py` and
`doors.py`, 3 in `desks.py` and `switch.py`, 4 in `lock.py`, 5 and 6 in `openings.py`,
which takes the two programs from this page, 7 in `calls.py`, 8 in `doors.py`.
