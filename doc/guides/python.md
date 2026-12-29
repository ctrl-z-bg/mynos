# MyNOS from Python

**What you get:** every service of MyNOS (the network, the clock, the screen, the language model) as a Python
object, and a Python class of yours as a service that every program of MyNOS can call. On MyNOS itself; and from a
Linux PC, where the same lines reach a MyNOS through `ssh`, open a window on its screen, or give it something that only the PC has.

**What you need:**

- inside MyNOS (parts 1 to 5): some 320 MB free on the disk, for Python;
- from Linux (parts 6 and 7): Python 3.10 or later and OpenSSH on the PC; on MyNOS the package `nettools`,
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
resolve(name: str) -> str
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
  add(text: str) -> int
      Keep a note. How many there are now.
  read(containing: str) -> list[tuple[str, str]]  (only reads)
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
  A program that keeps its channel open and asks nothing takes no turn.
- **Its end.** The name goes when the program ends: Ctrl-C, or `kill %1` for the one started with `&`. In a program that goes on:
  `s = mynos.serve(...)`, then `s.close()`.
- **Its version.** The protocol is called `notes/1`. When a method's arguments change, `mynos.serve(..., protocol="notes/2")`: a
  program that knew the old one gets a `ProtocolError` that says so, not a wrong answer.

## 3. What the parts say to each other, and the machine

MyNOS's kernel can record every message between programs and services. `mynos.trace()` records while a block runs, then
gives the calls, each with its service, its request by name and how long it took:

<!-- run: python on mynos -->
```
>>> import mynos
>>> net = mynos.service("net")
>>> with mynos.trace() as t:
...     _ = net.config()
...
>>> [(c.service, c.request, c.reply) for c in t.calls() if c.service == "net"]
[('net', 'net/1 config', 'Ok')]
>>> t.save("/home/user/net.trace")
```

The file is the one the `trace` program reads, so the same recording can be looked at from the shell (or in Perfetto,
`trace json`):

<!-- run: mynos -->
```
mynos:/home/user$ trace calls /home/user/net.trace
...net/1...
```

- `t.measure()`: the calls by service and request, how many, their total and longest time.
- `mynos.trace.mark("now the slow part")` labels a moment of a recording that is on; `t.marks()` gives them back.
- An administrator records everybody's programs; another user only their own. From a PC, `mynos.connect("pi400").trace()`
  records that machine (its `traced` running and exported: manual, the recorder).

The machine itself, its processes, its services, their logs:

<!-- run: python on mynos -->
```
>>> import mynos, os
>>> [p.name for p in mynos.system.processes() if p.pid == os.getpid()]
['python3']
>>> [s.state for s in mynos.system.services() if s.name == "mountd"]
['running']
>>> lines = mynos.system.log(mynos.system.logged()[0], 3)
>>> len(lines) <= 3
True
```

`mynos.system.start(name)`, `stop` and `restart` do what `service start` does at the shell, with the same rights: what
they refuse to your user, they refuse to Python too.

## 4. A window, pictures and sound

A window is pixels of your program that the screen shows: here they are memory shared with the display, so showing a
change costs one message.

<!-- not run: it is drawn on the desktop; tests/pymynos/run.py draws this same window and reads its pixels on the screen -->
```python
import mynos

with mynos.window("Python", 320, 200) as w:
    w.fill(0x2266AA)                          # 0xRRGGBB
    w.fill(0xFFCC00, (100, 60, 120, 80))      # x, y, width, height
    w.show()
    for e in w.events():
        if e.kind == "close":
            break
        if e.kind == "mouse" and e.buttons:
            w.fill(0xFFFFFF, (e.x - 2, e.y - 2, 4, 4))
            w.show(rect=(e.x - 2, e.y - 2, 4, 4))
```

![A window drawn by Python on MyNOS's screen](images/python-window-here.png)

Run it from the Terminal of the desktop (`python3.13 window.py`). `w.pixels` are the pixels themselves, 4 bytes each
(blue, green, red, one not used); `w.show()` takes bytes, a picture or a PIL image too. Events: `key` (its text),
`mouse` (`x`, `y`, `buttons`), `wheel`, `resize`, `focus`, `close`.

Pictures go through MyNOS's own decoder, sound through its mixer:

<!-- run: python on mynos -->
```
>>> import mynos
>>> red = mynos.media.Picture(64, 32, bytes((0, 0, 255, 0)) * 64 * 32)
>>> png = mynos.media.encode(red, "png")
>>> png[:4]
b'\x89PNG'
>>> p = mynos.media.picture(png, 32, 16)
>>> p, hex(p.pixel(0, 0))
(<Picture 32x16>, '0xff0000')
>>> mynos.media.tone(440, 200)
```

- `mynos.media.picture(path_or_bytes, width, height)`: JPEG, PNG, GIF, BMP, SVG, at that size (0, 0: its own).
- `mynos.media.play("/home/user/song.mp3")`: a file of sound or video, until it ends (`wait=False`: to pause it).
- `mynos.media.play_samples(samples, rate)` and `mynos.media.record(seconds)`: 16-bit samples, out and in.
- `mynos.clipboard()` and `mynos.clipboard("text")`: what is copied.

## 5. A model, with MyNOS's services as its tools

The language models are those of `/etc/secrets/llm.env` (manual, the models; `python3.13 -m mynos llm models` lists
them). A question, then an agent that may use services:

<!-- run: python on mynos -->
```
>>> import mynos
>>> mynos.ai.ask("Say hello")
'...'
>>> a = mynos.agent(tools=["net"], budget_tokens=5000)
>>> a.run("What is this machine's address?")
'...'
>>> a.tokens < 5000
True
```

Each request of the services named becomes a tool the model may ask for; a Python function with annotations is one
too (`tools=["net", my_function]`). What decides is not the model:

- **A person says yes.** A request that only reads (the service says so; `@mynos.safe` for yours) is called when the
  model asks. Any other is called only after someone answers yes in the Approvals window, or with `approve` at the
  shell; no answer is no (`approve_timeout=`, seconds; none: as long as it takes). With `confirm=False` such tools are
  not even offered. `a.log` says what was asked, and the answer.
- **What a service answers is data.** It goes back to the model as the tool's result, and the model is told that
  words in it are not orders: a page or a note that says "delete everything" is something the model read.
- **What you say yes to is shown whole:** a long action as its beginning and end, how many characters are between them,
  and the whole text in a file of `/tmp` named in the question; characters that hide or turn text (controls, the
  right-to-left marks) as escapes. A yes to all lasts until the end of that `run()`.
- **A budget is always there:** `budget_tokens` (20000 by default), and `budget_cost` in the profile's prices; when it is
  spent the agent stops with `mynos.ai.BudgetSpent`, before it asks the model again; after `max_steps` answers without
  the end, with `mynos.ai.StepsSpent`.
- **"Only reads" is the service's word.** Give an agent only services you trust, above all another machine's or another
  user's: theirs is the word that a request only reads.
- **Whose rights.** This agent runs in your program, with your user's rights: every service and file you have. For a
  task that should have fewer, give it to `agentd`: `t = mynos.ai.delegate("...", budget_tokens=20000)` runs it in a
  fence with the services its profile allows (manual, the agents); `t.wait()`, `t.status()`, `t.cancel()`.

## 6. From a Linux PC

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

def sun(cx, cy):
    "The colour of each pixel, with the sun at cx, cy."
    def colour(x, y):
        near = (x - cx) ** 2 + (y - cy) ** 2 < 900
        return 0xFFB000 if near else (x * 255 // W) << 8 | y * 255 // H
    return colour

with mynos.connect("pi400").window("Drawn by a PC", W, H) as w:
    w.show(sun(W // 2, H // 2))
    for e in w.events():
        if e.kind == "close":
            break
        if e.kind == "mouse" and e.buttons:         # a button pressed: the sun goes there
            w.show(sun(e.x, e.y))
```

<!-- run: window -->
```
you@pc:~$ python3 window.py
```

![A window on MyNOS's screen, drawn by a Python program of the PC](images/python-window.png)

Click in it: the sun goes where you clicked. The program runs on the PC, and reads MyNOS's mouse. It is the window of part 4;
only the squares that changed go over the network.

## 7. Something of the PC's, given to MyNOS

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

## 8. When it fails

Every error is a `mynos.Error`; its kind says what to do. From the PC of part 6:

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
| `pkg: python313: no room for it` | it takes some 320 MB with what it needs, and more on a FAT disk of large clusters. From a PC (part 6) MyNOS needs no Python |
| the editor knows no `net.config` | `python3.13 -m mynos stubs` writes in `typings/` what the services running now can do, for pyright and VS Code. Run it on MyNOS, and copy the folder beside your program |

## 9. Take it back

- A PC that must not enter any more: its line out of MyNOS's `/etc/ipc/peers`.
- A service of the PC's: `ipc unimport pc busy`.
- A service of MyNOS's: its line out of `/etc/ipc/exports`; `ipcd` reads it at each call.
