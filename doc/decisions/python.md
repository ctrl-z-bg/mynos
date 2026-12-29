# Decision: the Python library `mynos`

Status: being built (mynos-r0g0; step 1, the core, mynos-r0g0.1). The RFC
"MyNOS da Python" (Claude Docs, Cesare's, 2026-12-28) and its decisions;
this file says how it was made and why, step by step.

## Why

Python is there (pkgsrc's python313, mynos-7wqy.40), and MyNOS's services
describe themselves already (the request `describe`, for the models' tools:
llm.md): a library of Python alone, with ctypes on libmynos, makes every
service an object and a Python class a service, with no module written for
each.

## Cesare's decisions (2026-12-28)

- `import mynos` everywhere; the package `py313-mynos` on MyNOS, `pymynos` on
  PyPI (each publication asked of him).
- Python 3.13 on MyNOS; 3.10 and later on Linux.
- The steps in the RFC's order: the core; from Linux (agent1, mynos-r0g0.2);
  the recorder and the system; windows and sound; models and agents; the
  manual's chapter, a guide and the example (a window showing live which
  programs talk).
- No byte type in the protocol for now: a string carries bytes (UTF-8 read
  with surrogateescape, nothing lost; bytes are taken where a string goes).

## The core (step 1)

In `python/mynos`:

| File | What |
|---|---|
| `_errors.py` | Error, RemoteError, ProtocolError, NotFound, Denied, Expired, Lost; Closed (the transports'); a refusal's first word (not_found, denied, not_allowed, read_only) as NotFound or Denied |
| `_transport.py` | what the core asks of a transport: connect, services, listen; a channel's send, recv, close; Caller. Agreed with agent1 for step 2 |
| `_wire.py` | the wire format (wire.mli's) and its shapes, both ways; protocol names made Python's |
| `_local.py` | the kernel's transport: ctypes on libc.mynos.2.so, the only module that loads ctypes (from Linux it is never imported) |
| `_system.py` | System (a machine's services) and its Service objects |
| `_serve.py`, `_calls.py` | a class served; caller(), safe |
| `__main__.py` | `python -m mynos`: the services, a service's requests, a call, stubs, trust |

Choices, and why:

1. **The transport apart from the first file.** A message is the bytes the
   wire format gives, the same here and through ssh to ipcd; a transport
   knows nothing of protocols. `Closed` from send means not delivered.
2. **A channel for each call**, as `Ipc.call`. The prototype kept one for
   each thread; but many services free a channel after one answer (Ipc's
   `serve`: time, clipboard, the file services) and a description does not
   say which: a request sent on a channel the service is freeing is taken by
   no one, and its caller would see Lost for what was never done (agent1
   found it). A channel for each call costs one connect: net.config 37 us a
   call on x86-64 under KVM.
3. **A request is never sent twice**: only when the transport says it was
   not delivered (send's Closed: the service restarted) does it go once
   more, on a new channel; a reply that does not come is Lost (or Expired),
   and the program decides. The prototype sent again after any error.
4. **Described once**, kept for each System; a service restarted with
   another protocol answers "protocol ..., expected ..." and the call raises
   a ProtocolError that says so (mynos.service(name) again describes it
   anew).
5. **Names**: a keyword gets `_` (from -> from_), what is not an
   identifier, or a name met twice, `_N` (its place): a service with odd
   names is usable, not broken.
6. **A class served**: its public methods, their annotations checked when it
   is served (int, float, bool, str, bytes, None, list[T], tuple[...],
   T | None, an Enum, a NamedTuple, a dataclass), and values converted by
   them all the way down, both ways (an Enum in a list, a dataclass in a
   dataclass); the protocol `NAME/1` unless given; an exception goes to the
   caller as its message, its trace to the service's stderr. Served by
   threads kept for the next channels, at most `workers` (16) at once, the
   others waiting their turn; a channel whose first request does not come
   in 1 s (as Ipc's), or the next in 300 s, is freed; a failed accept (a
   client gone at the wrong moment) does not end the service, many in a row
   make it pause.
6a. **Who calls** (`mynos.caller()`): pid, uid, gids, program, as the kernel
   says; confined (the kernel's flag: an agent's task); bridged and machine
   when the call came through ipcd, the bridge itself or a child of its that
   makes a user's calls (remote-users.md; Ipc.of_bridge's rule), its
   machine asked of ipc-caller, and if that cannot say, bridged with no
   machine: never taken for a local caller.
7. **The import's cost**: 24 ms on MyNOS (the prototype's 300): inspect,
   typing, dataclasses and traceback are loaded only by what needs them
   (help and signatures, serve).
8. **The package**: `py313-mynos` is of pkgsrc's kind (+CONTENTS, needs
   python313), mynos/ in /usr/local/lib/python3.13/site-packages, the same
   bytes for each processor but MACHINE_ARCH (`python/package/make.py`);
   `python/pyproject.toml` for pymynos.

rtc did not describe itself: rtcd answers describe now (its two requests).

7a. **Records flat**: OCaml writes a record of more than three fields as
   pairs of triples; when every leaf has a name, Python reads one record
   with all of them (`s.pid`, `s.state`), and takes it back the same way
   (the nested form too).
7b. **Python 3.14**: a method's annotations are evaluated late, in the
   class's scope, where a method called `list` hides the builtin; `serve`
   then reads them as text and evaluates them in the module's scope.

## The recorder and the system (step 3, mynos-r0g0.3)

`mynos.trace()` records what the machine's programs and services say to
each other: here the kernel's recorder itself (native call 32, as the
trace program: an administrator's recording has everybody's events,
another user's its own programs'), on another machine (mynos.connect)
its traced, the service `trace` (trace/1: start, stop, chunk). The
Recording (`_trace.py`) has the events (96 bytes each, trace.h's
layout), the calls rebuilt from them as Tracer.calls does (a channel's
request and reply; calls a server makes meanwhile nested in its), each
request named from its first bytes and the service's description
(`net/1 config`), measures by service and request, the marks
(`mynos.trace.mark`), and `save`: the file the trace program reads
(MYNOSTR1: `trace show`, `trace calls`, `trace json`); `mynos.trace.load`
reads one back.

`mynos.system` (`_admin.py`): the processes (the kernel's list, with
each one's user: here only), kill; the services init supervises (list,
details, start, stop, restart: supervisor/1); the users and groups
(users/1); the services' log (svclog/1: a service's lines, who wrote).
Thin over those services: what they refuse (an administrator's
requests) they refuse to Python too.

## Windows and sound (step 4, mynos-r0g0.4)

`mynos.window(title, width, height)` (`_window.py`): a window of the
graphical session. Here its pixels are shared with the display, as
OCaml's Display does: memory of this process, page-aligned (an anonymous
mmap), sent as a shared message on the channel of `attach` (`send_shared`,
the kernel transport's alone: `shares_memory`); showing a change is then
one `damage` of its rectangle. From another machine (mynos.connect) they
cannot be shared: `attach_copy`, and `show` sends the 16 x 16 tiles that
changed since the last time (`put`), from a copy of what was sent. A pixel
is BGRX (0xRRGGBB little endian); `show` takes bytes, a PIL Image, a
function (x, y) -> colour, or a Picture of mynos.media. Events
(`next_event`, `events`) as display/1's variant, a resize giving the window
its new pixels first; `fullscreen`, `move`, `title`; `mynos.clipboard()`.

`mynos.media` (`_media.py`): pictures through imaged (image/1: decode at a
size, its own size, encode PNG or JPEG: a window's pixels too); sound
through soundd (sound/1: a tone, samples played, mono made stereo, the
microphone recorded) and mediad (media/1: a file of sound or video fed,
played, waited for).

Request parameters are flat as replies are (7a): `display.damage(window,
x, y, width, height)`, the same bytes as the nested form.

## Models and agents (step 5, mynos-r0g0.5)

`mynos.ai` (`_ai.py`): llmd's models (llm/1: `models`, `usage`, `ask` a
question), an agent in the program (`mynos.agent(tools=[...])`), a
person's yes (approvals/1), and tasks given to agentd (agent/1:
`delegate`). The rules, as agentd's:

1. **Who says yes.** A tool is a service's request (named
   SERVICE_REQUEST, its arguments a JSON Schema made from its shape, as
   OCaml's Tools does) or a Python function with annotations. One that
   only reads (the description's `safe`, `@mynos.safe`) is called when the
   model asks; any other only once a person answered yes (approvals' ask;
   `all`: yes to the rest of the task), whatever the model wrote; no answer
   in `approve_timeout` is no. With `confirm=False` they are not offered at
   all: there is no way to let them run unasked.
2. **What comes back is data.** A tool's reply goes to the model as its
   tool_result, and the system prompt says such results are not
   instructions.
2a. **What is asked is seen**: the action (and the task) whole when
   short; else their beginning and end, the number of characters between,
   and the whole text in a file of /tmp named in the question; controls
   and right-to-left marks (Unicode Cc, Cf) as escapes. A yes to all lasts
   one run(). (The next session's review: four hundred harmless characters
   before the rest was the way past a cut.)
3. **A budget always**: `budget_tokens` (20000 by default; 0 refused) and,
   if given, `budget_cost` (the profile's prices, through billed_chat);
   spent, the agent stops before it asks the model again (BudgetSpent).
3a. **"Only reads" is the service's word**: give an agent only services
   one trusts, above all another machine's or another user's.
4. **Whose rights.** An agent in a Python program has its user's rights.
   For fewer, a task given to agentd (`mynos.ai.delegate`) runs in a fence
   with the services its profile allows (fence-services.md), its own
   budget.

## The manual and the example (step 6, mynos-r0g0.6)

The manual's chapter 26 is the library's reference (after the printed
edition, as 25); the guide (agent1's, with parts 3 to 5 of mine) is
where one begins. The example, Cesare's choice: a window showing live
which programs talk to which services, `mynos/talkers.py`, installed with
the library (`python3.13 -m mynos.talkers`): a second of the recorder at a
time, the calls counted by caller and service, nodes on a circle and
lines as thick as the talk, fading; its own calls left out by its pid;
its letters from a 5 x 7 font of its own (the library gives pixels, not
text).

## Checks

- `python/tests` (any machine, a transport in memory): never twice, Lost,
  timeouts, threads, a restarted service, odd names, the encodings.
- `tests/pymynos/run.py` (on MyNOS; the suite's `sec_pymynos`, lane f,
  x86-64): python313 from the release pkgsrc-2.1 (fetched once, its disk
  with it installed kept by the archives' hashes), py313-mynos built from
  the tree and installed by pkg, then every service described and each
  request's shapes written and read back with a value of their own (a new
  service unusable from Python is seen), real calls, a class served and
  called from another process and from a fence, a recording (its calls
  named, a mark, its file read by the trace program), the system's
  processes, services, log and users; a window, its pixels shared and read
  on the screen from the host (tests/pymynos/run.py), a picture encoded and
  decoded, a tone, samples and a WAV played; with the fake model of
  tests/ipc/fakellm.ml, a question, an agent's tool that reads called
  unasked, one that changes not called without a person's yes, confirm=False
  offering only what reads, its tokens counted; the example, its window
  read on the screen and the calls it saw (python3 -> net, made by
  another program meanwhile); the times; `tests/pymynos/bridge.py`:
  a caller from another machine through ipcd's child.
