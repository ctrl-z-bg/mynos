# 26. Python

MyNOS's services describe themselves: every request's name, its
arguments and its reply as shapes, whether it only reads, what it does
(chapter 17). The Python library `mynos` reads those descriptions and
makes every service an object of Python, its requests methods; and a
class of Python a service that every program of MyNOS can call. No
module is written for a service: the one written tomorrow is usable the
day it runs.

This chapter is the library's reference. To begin, the guide
(`doc/guides/python.md`) shows the same in a quarter of an hour; why it
is made as it is: `doc/decisions/python.md`.

> **THE MyNOS FACTOR.** A system's services usually reach a language by
> bindings written for each: a module that knows each request. Here the
> protocol says what it is, so one library of a few hundred lines speaks
> to all of them, and to the ones not yet written; the same descriptions
> give a language model its tools (chapter 21).

## 26.1 Installing it

```
mynos:/home/user$ pkg install python313
mynos:/home/user$ pkg install py313-mynos
```

`py313-mynos` puts the library in `/usr/local/lib/python3.13/site-packages/mynos`.
It is Python alone: the same package on the three processors, nothing
to build again when the system changes. On Linux (3.10 or later) the same
library is `pymynos`, to reach a MyNOS from there (26.8).

## 26.2 Calling a service

```python
import mynos
net = mynos.service("net")      # described once, kept
net.config()                    # (mac='52:54:...', address='10.0.2.15', ...)
net.config().address
help(net.resolve)               # resolve(name: str) -> str
mynos.services()                # [(name, pid of who registered it), ...]
```

Values, both ways:

```
int, bool, float          as they are
string                    str (UTF-8; bytes not lost: surrogateescape); bytes taken too
option                    None or the value
list                      list (any iterable written)
a record                  a tuple with names: r.address, r[1], r._asdict(); a record
                          of more than three fields (OCaml's pairs of triples) is one
                          record, flat; written from a tuple, a dict, or nested
a variant                 its case's name ("tick"), or (name, value)
```

Arguments are named as the protocol names them (`from` becomes `from_`,
a name that is no identifier `_N`), flat as records are:
`display.damage(window, x, y, width, height)`.

A call is one message and its reply on a channel of its own (as
`Ipc.call`): a call that waits blocks no one else's. A request is never
sent twice; only when the kernel says it was not delivered (the service
restarted) does it go once more. `mynos.service(name, timeout=5)`
bounds each call's wait.

From the shell, with no code:

```
mynos:/home/user$ python3.13 -m mynos                    the services
mynos:/home/user$ python3.13 -m mynos net                its requests
mynos:/home/user$ python3.13 -m mynos net resolve example.com
mynos:/home/user$ python3.13 -m mynos stubs              .pyi files for editors (typings/)
```

## 26.3 Errors

```
mynos.RemoteError     the service refused: e.message is its words
mynos.NotFound        no such service, or its refusal began with not_found (a LookupError)
mynos.Denied          not allowed: the kernel, the service, another machine (PermissionError)
mynos.Expired         no reply in time (TimeoutError)
mynos.Lost            the request left and no reply came: it may have been done (ConnectionError)
mynos.ProtocolError   a reply that does not read; a service restarted with another protocol
```

All are `mynos.Error`.

## 26.4 Serving a class

```python
class Notes:
    "Notes, kept while this program runs."
    def add(self, text: str) -> int: ...
    @mynos.safe
    def read(self, containing: str) -> list[str]: ...

s = mynos.serve("notes", Notes())      # protocol "notes/1"; protocol= to version it
s.close()                              # the name given back (or the program's end)
```

- Its public methods are its requests, their annotations the protocol:
  `int`, `float`, `bool`, `str`, `bytes`, `None`, `list[T]`, `tuple[...]`,
  `T | None`, an `Enum`, a `NamedTuple`, a dataclass, nested as deep as
  one likes. A method without them is an error at `serve`, not at the
  first call.
- An exception goes to the caller as its message (`RemoteError`); its
  trace to the program's stderr.
- `mynos.caller()`, in a method: `pid`, `uid`, `gids`, `program`,
  `confined` (an agent's task, in a fence), and `bridged` with `machine`
  and `user` when the call came from another machine through `ipcd`.
  What the kernel says, not what the caller claims.
- `open=True`: the other users find it, as `notes@user`.
- Each channel has a thread; at most `workers` requests at work at
  once (16), the others waiting their turn; at most `channels` open
  (256): past it, the one idle longest is closed. A new channel's first
  request must come within a second.

## 26.5 The recorder and the system

```python
with mynos.trace() as t:               # the kernel's recorder (chapter 22)
    net.config()
for c in t.calls():                    # c.client, c.service, c.request, c.reply, c.ms, c.depth
    print(c.client, "->", c.service, c.request, c.ms)
t.measure()                            # by service and request: count, total, mean, longest
mynos.trace.mark("now")                # a label in a recording that is on; t.marks()
t.save("/tmp/x.trace")                 # trace calls /tmp/x.trace; mynos.trace.load(path)
```

The calls are rebuilt as `Tracer.calls` rebuilds them, each request
named from its first bytes and its service's description
(`net/1 config`). An administrator records everybody; another user
their own programs.

`mynos.system`: `processes()` (pid, ppid, name, threads, uid,
privileges), `kill(pid)`, `services()` and `details()` (init's),
`start`, `stop`, `restart`, `users()`, `groups()`, `log(service, n)`,
`logged()`. Thin over supervisor/1, users/1 and svclog/1: what they
refuse your user, they refuse Python.

## 26.6 Windows, pictures and sound

```python
with mynos.window("Python", 320, 200) as w:
    w.fill(0x2266AA); w.fill(0xFFCC00, (100, 60, 120, 80)); w.show()
    for e in w.events():               # e.kind: key, key_up, mouse, wheel, resize, focus, close...
        if e.kind == "close": break
```

`w.pixels` is the window's memory, shared with the display (display/1's
`attach`: a shared message on its channel); `w.show(rect=...)` sends
one `damage`. A pixel is four bytes, blue, green, red, one unused.
`w.show(x)` copies from bytes, a PIL image, a function `(x, y) ->
0xRRGGBB` or a picture. From another machine the pixels cannot be
shared: `attach_copy`, and `show` sends the 16 x 16 tiles that changed.
`w.fullscreen()`, `w.move(x, y)`, `w.title`; `mynos.clipboard()`.

`mynos.media`: `picture(path_or_bytes, width, height)` (imaged: JPEG,
PNG, GIF, BMP, SVG), `encode(picture_or_window, "png")`, `tone(hz, ms)`,
`play_samples(samples, rate)`, `record(seconds)` (soundd), `play(file)`
(mediad).

## 26.7 Models and agents

```python
mynos.ai.ask("Say hello")
a = mynos.agent(tools=["net", "notes"], budget_tokens=20000)
a.run("Is the network up? Keep a note of the address.")
```

A tool is a service's request (named `SERVICE_REQUEST`, its arguments a
JSON Schema made from its shapes, as `Tools` makes them, chapter 21) or
a Python function with annotations. The rules are agentd's:

1. A tool that only reads is called when the model asks. Any other only
   after a person answers yes (approvals: the Approvals window,
   `approve`), whatever the model wrote; no answer is no; a yes to all
   lasts one `run()`. With `confirm=False` such tools are not offered.
2. The person sees what they say yes to: whole, or its beginning and end
   with the number of characters between and the whole text in a file of
   `/tmp`; controls and right-to-left marks as escapes.
3. What a tool answers goes back to the model as data, and it is told so.
4. A budget always: `budget_tokens` (20000), `budget_cost`;
   `mynos.ai.BudgetSpent`, `mynos.ai.StepsSpent`.
5. "Only reads" is the service's word: give an agent only services you
   trust. An agent in your program has your user's rights; for fewer,
   `mynos.ai.delegate(goal, budget_tokens=...)` gives the task to
   agentd, in a fence (chapter 21).

## 26.8 From another machine

`mynos.connect("pi400")` gives a machine's services through `ssh` and
its `ipcd`, with the same functions: `service`, `services`, `trace`
(that machine's traced), `window`, `media`, `system` (its processes
excepted: the kernel's list is this machine's only). A machine is paired once (`python3 -m mynos
trust pi400`, the code compared on both screens), and reaches only what
the other exports. `mynos.serve(name, obj, to=["pi400"])` offers a
service of Linux to MyNOS. The guide, parts 6 and 7, shows both;
`doc/decisions/ipc-link.md` the protocol.

## 26.9 A complete program: who talks to whom

`python/mynos/talkers.py`, installed with the library:

```
mynos:/home/user$ python3.13 -m mynos.talkers
```

Each second it records the machine (26.5), counts the calls by caller
and service, and draws them: programs and services on a circle, a line
between two that talked, as thick as they talked, fading when they
stop (`doc/guides/images/python-talkers.png`). The whole program is a
loop of four steps:

```python
with mynos.window("Who talks to whom", W, H) as w:
    while True:
        with mynos.trace() as t:
            e = w.next_event(1.0)              # a second of the machine
        if e is not None and e.kind == "close":
            break
        for c in t.calls():                    # counted by caller and server, by pid
            if c.client_pid != me and c.service_pid != me:
                links[(c.client_pid, c.service_pid)] += 1
        ...                                    # nodes on a circle, lines, names
        w.show()
```

Each process is one node, found by its pid and named by the service it
registered (`displayd` is `display`), else by its program. Its letters
are drawn by the program itself, from a font of 5 x 7 pixels in its
source: the library gives pixels, not text. Its own calls (the window,
the recorder) are left out by its pid. The recorder is one for the
machine: while `talkers` runs, `trace` finds it busy (an administrator's
recording takes it from a user's).
