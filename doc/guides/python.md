# MyNOS from Python

**What you get:** every service of MyNOS (the network, the clock, the screen, the language model) as a Python
object, and a Python class of yours as a service that every program of MyNOS can call. On MyNOS itself; and from a
Linux PC, where the same lines reach a MyNOS through `ssh`, open a window on its screen, or give it something that only the PC has.

**What you need:**

- inside MyNOS (parts 1 and 2): some 320 MB free on the disk, for Python;
- from Linux (parts 3 and 4): Python 3.10 or later and OpenSSH on the PC; on MyNOS the package `nettools`,
  1.24 or later. MyNOS needs no Python for this.

**How long:** five minutes for part 1, ten more to pair a PC.

What a service is, and how one is written in OCaml: manual, chapter 17. How two machines trust each other: manual 9.10,
and [the decisions](../decisions/ipc-link.md). The suite runs the blocks of this page as they are
(`tests/guides/python.py`); numbers and addresses will be others on your machine.

## 1. Five minutes inside MyNOS

<!-- not run: the packages come from the network; tests/pymynos installs them from a repository of its own -->
```
mynos:/home/user$ pkg install python313
mynos:/home/user$ pkg install py313-mynos
```

*Today `py313-mynos` is not published yet. From a PC with MyNOS's sources, copy the library beside your programs:
`scp -r python/mynos user@ADDRESS:` (MyNOS's `sshd` on). Python finds it when you start it in your home folder, or for a program that is there; for one elsewhere,
`export PYTHONPATH=/home/user`.*

What is there, without writing a line:

<!-- run: mynos -->
```
mynos:/home/user$ python3.13 -m mynos
clipboard
display
llm
net
sound
time
mynos:/home/user$ python3.13 -m mynos time
time (time/1): The time from the network (timed): the clock set by NTP servers when the network is up...
  status() -> ...  (only reads)
      Whether a server set the clock or found it right, which, how far behind it was...
  sync() -> ...
      Ask the servers now, and set the clock: the status after.
mynos:/home/user$ python3.13 -m mynos time status
{
 "synchronized": ...,
 "server": ...,
 "offset": ...,
 "age": ...,
 "error": ...
}
```

The first command lists the services (yours has more), the second says what one can do, the third asks it.
The same from Python:

<!-- run: python on mynos -->
```
>>> import mynos
>>> net = mynos.service("net")
>>> net
<mynos service net (net/1)>
>>> net.config()
(mac='52:54:00:12:34:56', address='192.168.1.40', netmask='255.255.255.0', gateway='192.168.1.1', dns='192.168.1.1')
>>> net.config().address
'192.168.1.40'
```

Each request of the service is a method. What comes back is a Python value: a number, a string, a list, a record with names
(which is a tuple too: `net.config()[1]` is the address). `help` says what the service itself says of the request:

<!-- run: python on mynos -->
```
>>> import mynos
>>> help(mynos.service("net").resolve)
Help on function resolve in module mynos._system:
resolve(name: ...) -> ...
    A host name's IPv4 address (DNS).
    (only reads)
>>> "net" in [name for name, pid in mynos.services()]
True
```

## 2. A service of your own

A class with a line that says what it is, methods whose arguments and results have a type:

<!-- run: file notes.py on mynos -->
```python
import mynos, threading

class Notes:
    "Notes, kept while this program runs."
    def __init__(self):
        self.kept = []

    def add(self, text: str) -> int:
        "Keep a note. How many there are now."
        self.kept.append((mynos.caller().program or "?", text))
        return len(self.kept)

    @mynos.safe
    def read(self, containing: str) -> list[tuple[str, str]]:
        "The notes with these words in them, and which program wrote each."
        return [n for n in self.kept if containing in n[1]]

mynos.serve("notes", Notes())
threading.Event().wait()              # until Ctrl-C
```

Start it, and call it from the shell:

<!-- run: mynos -->
```
mynos:/home/user$ python3.13 notes.py &
mynos:/home/user$ python3.13 -m mynos notes
notes (notes/1): Notes, kept while this program runs.
  add(text: ...) -> ...
      Keep a note. How many there are now.
  read(containing: ...) -> ...  (only reads)
      The notes with these words in them, and which program wrote each.
mynos:/home/user$ python3.13 -m mynos notes add "buy bread"
1
```

It is a service as any other, for programs in OCaml too. In the toplevel (`ocaml`):

<!-- run: ocaml -->
```
# (Ipc.describe "notes").Ipc.summary;;
- : string = "Notes, kept while this program runs."
# Tools.call (Tools.find (Tools.of_service "notes") "notes_add") {|{"text": "from OCaml"}|};;
- : string = "2"
```

- **Types.** `int`, `float`, `bool`, `str`, `bytes`, `list[T]`, `tuple[...]`, `T | None`, an `Enum`, a `NamedTuple`, a
  dataclass. A method without them, or with another one, is an error when you serve the class, not at the first call.
- **`@mynos.safe`** marks a request that only reads: the assistant calls it without asking you.
- **`mynos.caller()`**, inside a method, says who asks: the program, its user, the machine when it is another one. Elsewhere it is `None`.
- **Who sees it.** The programs of your user. `mynos.serve("notes", Notes(), open=True)`: the other users of this MyNOS
  too, as `notes@user`.
- **An error** raised in a method (`raise ValueError("no such note")`) reaches the caller as `mynos.RemoteError`,
  with those words. If the first word is `not_found:` or `denied:`, as `mynos.NotFound` or `mynos.Denied`.
- **Threads.** Methods run in threads, 16 requests at once (`workers=`): what they share needs a lock.
- **Its end.** The name goes when the program ends: Ctrl-C, or `kill %1` for the one started with `&`. In a program that goes on:
  `s = mynos.serve(...)`, then `s.close()`.
- **Its version.** The protocol is called `notes/1`. When a method's arguments change, `mynos.serve(..., protocol="notes/2")`: a
  program that knew the old one gets a `ProtocolError` that says so, not a wrong answer.

## 3. From a Linux PC

### Install

<!-- not run: not published yet -->
```
you@pc:~$ pip install pymynos
```

*Not on PyPI yet. Today, from MyNOS's sources: `pip install ./python`, or start Python in the folder `python`.*

### On MyNOS: say what the PC may use

<!-- run: setup on mynos -->
```
mynos:/home/user$ mkdir /etc/ipc
mynos:/home/user$ echo pi400 > /etc/ipc/name
mynos:/home/user$ echo net read-only > /etc/ipc/exports
mynos:/home/user$ echo time read-only >> /etc/ipc/exports
mynos:/home/user$ echo notes full >> /etc/ipc/exports
mynos:/home/user$ echo display windows >> /etc/ipc/exports
mynos:/home/user$ sshd &
mynos:/home/user$ ipcd &
```

`read-only`: only the requests that read. `windows`: the PC may open windows of its own, not look at the screen nor type
in others'. What is not in the file cannot be reached.

### Pair them, once

The PC needs an Ed25519 key (`ssh-keygen -t ed25519`, if `~/.ssh/id_ed25519` is not there). On the PC, then on MyNOS:

<!-- run: trust on linux -->
```
you@pc:~$ python3 -m mynos trust pi400
Waiting for pi400, two minutes at most. There, type: ipc trust pc
code: 845 438
pi400 must show the same code. The same (yes/no)? yes
pi400 trusted (/home/you/.config/mynos/machines)
```

<!-- run: trust on mynos -->
```
mynos:/home/user$ ipc trust pc
Waiting for pc, two minutes at most. There, type: ipc trust pi400
code: 845 438
pc must show the same code. The same (yes/no)? yes
pc trusted (/etc/ipc/peers)
```

The code appears when both have asked. **Look at the two screens**: the same six digits, and you answer `yes` on both. If they differ,
somebody is between the two: `no` on both.

![MyNOS's side of the pairing](images/python-trust.png)

### Call it

<!-- run: python on linux -->
```
>>> import mynos
>>> pi = mynos.connect("pi400")
>>> [name for name, _ in pi.services()]
['net', 'time', 'notes', 'display']
>>> pi.service("net").config().address
'192.168.1.40'
>>> pi.service("notes").add("from the PC")
3
>>> pi.service("notes").read("PC")
[('python', 'from the PC')]
```

The same objects, the same `help`. The first call opens one `ssh` connection, which the others use.

### A window on MyNOS's screen, drawn by the PC

With MyNOS's desktop on (`gui`):

<!-- run: file window.py on linux -->
```python
import mynos

W, H = 320, 200
screen = mynos.connect("pi400").service("display")
win = screen.create("Drawn by a PC", W, H)
screen.attach_copy(win)

def draw(cx, cy):
    rows = []
    for y in range(H):
        for x in range(W):
            d = (x - cx) ** 2 + (y - cy) ** 2
            rows.append((0xFFB000 if d < 900 else (x * 255 // W) << 8 | y * 255 // H).to_bytes(4, "little"))
    screen.put(win, [((0, 0), (W, H), b"".join(rows))])

draw(W // 2, H // 2)
while True:
    event = screen.next_event(win, 0)
    if event == "close":
        break
    if event[0] == "mouse" and event[1][2]:         # a button pressed: the sun goes there
        draw(event[1][0], event[1][1])
screen.destroy(win)
```

<!-- run: window -->
```
you@pc:~$ python3 window.py
```

![A window on MyNOS's screen, drawn by a Python program of the PC](images/python-window.png)

Click in it: the sun goes where you clicked. The program runs on the PC, and reads MyNOS's mouse.

## 4. Something of the PC's, given to MyNOS

The other way: a service that runs on Linux, called by MyNOS's programs. This one tells how busy the PC is:

<!-- run: file busy.py on linux -->
```python
import mynos, os, threading

class Busy:
    "How busy the PC is."
    @mynos.safe
    def load(self) -> float:
        "The programs that want its processors, on average, in the last minute."
        return os.getloadavg()[0]

    @mynos.safe
    def disk(self, folder: str) -> int:
        "The bytes free where this folder is."
        s = os.statvfs(folder)
        return s.f_bavail * s.f_frsize

mynos.serve("busy", Busy(), to=["pi400"])
threading.Event().wait()
```

<!-- run: offer on linux -->
```
you@pc:~$ python3 busy.py
mynos.serve busy: pi400 knows of it, and waits for a yes. There: ipc import pc busy
```

A PC cannot put a name in MyNOS by itself: a person there says yes, once.

<!-- run: mynos -->
```
mynos:/home/user$ ipc import pc busy
pc/busy (offered by a program of pc's: kept in /etc/ipc/imports)
mynos:/home/user$ python3.13 -m mynos pc/busy load
1.27
mynos:/home/user$ python3.13 -m mynos pc/busy disk /
752745926656
```

From then on `pc/busy` is a service of MyNOS's, for its programs and its assistant, while `busy.py` runs. Start it again tomorrow: it is back,
with nothing to say yes to. To take the yes back: `ipc unimport pc busy`.

**Think of what you give.** Everybody at that MyNOS can call it, and it runs as you, on your PC. Give a class that does one thing, not one that
runs commands.

## 5. When it fails

Every error is a `mynos.Error`; its kind says what to do. From the PC of part 3:

<!-- run: python on linux -->
```
>>> import mynos
>>> pi = mynos.connect("pi400")
>>> pi.service("sound")
mynos._errors.NotFound: pi400/sound: not_found: sound is not exported
>>> pi.service("time").sync()
mynos._errors.Denied: time: read_only: time is exported read-only; sync changes things
>>> mynos.connect("pi500").services()
mynos._errors.NotFound: pi500 is not among this user's machines: python3 -m mynos trust pi500
```

And on MyNOS, when `busy.py` has ended or the PC is off:

<!-- run: mynos, busy.py ended -->
```
mynos:/home/user$ python3.13 -m mynos pc/busy load
mynos: pc/busy: lost: pc is not connected, or offers no busy now
```

| What you see | What it means, what to do |
|---|---|
| `NotFound: NAME` | no service has that name now. `python3.13 -m mynos` lists them; the program that serves it may have ended |
| `NotFound: ... is not among this user's machines` | this user of the PC is not paired with it: `python3 -m mynos trust NAME` |
| `NotFound: ... is not exported`, `Denied: ... not_allowed` | the service is not in `/etc/ipc/exports`, or not for this machine; `pi.services()` says what is |
| `Denied: ... read_only`, `denied` | it is exported `read-only`, or for `windows`, and the request changes something. `full` in place of `read-only`, if you want that |
| `Denied: ... does not let this key in` | MyNOS does not know the PC: pair them. If it did, look for the PC's line in its `/etc/ipc/peers` |
| `Denied: ... has not the key it is known by` | another machine answers at that address, or MyNOS was installed again. If it was, take its line out of `~/.config/mynos/machines` and pair them again; if not, find out who it is |
| `Lost` | the request left and the answer never came: the service ended, or the link fell. **It may have been done.** Look, before you ask again for something that must happen once |
| `Expired` | no answer in the time you gave (`mynos.service("llm", timeout=30)`) |
| `RemoteError` | the service itself said no: its words |
| `trust` waits, and nothing comes | is `ipcd` on there? A Wi-Fi of guests, or another network, stops the announcements: `--host ADDRESS`. MyNOS sees the PC, but the PC not MyNOS: the PC's firewall, UDP port 7419 |
| `trust` says that the other *has an older version*, and shows two long keys | its `nettools` is older than 1.24: best is `pkg upgrade` there; else compare the two lines whole ([Using one MyNOS from another](remote-ipc.md), step 4) |
| `pkg: python313: no room for it` | it takes some 320 MB with what it needs, and more on a FAT disk of large clusters. From a PC (part 3) MyNOS needs no Python |
| the editor knows no `net.config` | `python3.13 -m mynos stubs` writes in `typings/` what the services running now can do, for pyright and VS Code. Run it on MyNOS, and copy the folder beside your program |

## 6. Take it back

- A PC that must not enter any more: its line out of MyNOS's `/etc/ipc/peers`.
- A service of the PC's: `ipc unimport pc busy`.
- A service of MyNOS's: its line out of `/etc/ipc/exports`; `ipcd` reads it at each call.
