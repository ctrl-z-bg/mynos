"""A Python class as a MyNOS service: its public methods its requests,
their annotations the protocol, checked when it is served (a type the wire
cannot carry is an error then, not at the first call). An exception in a
method goes to the caller as its message; its trace to the service's log
(stderr)."""

import dataclasses
import enum
import inspect
import queue
import sys
import threading
import time
import traceback
import types
import typing

from . import _wire
from ._errors import Closed, Error, Expired
from ._system import DESCRIBE

from ._calls import caller, current as _current, safe  # noqa: F401


_SIMPLE = {int: ("int",), str: ("string",), bytes: ("string",), bool: ("bool",),
           float: ("float",), None: _wire.UNIT, type(None): _wire.UNIT}


def shape_of(t, where):
    """The shape of a Python annotation, or TypeError saying where."""
    if t is inspect.Parameter.empty or t is inspect.Signature.empty:
        raise TypeError("%s: no annotation (every argument and the reply need one)" % where)
    if t in _SIMPLE:
        return _SIMPLE[t]
    origin, args = typing.get_origin(t), typing.get_args(t)
    if origin in (typing.Union, types.UnionType):
        rest = [a for a in args if a is not type(None)]
        if len(rest) == 1 and len(args) == 2:
            return ("option", shape_of(rest[0], where))
        raise TypeError("%s: %s: only X | None of the unions" % (where, t))
    if origin in (list, tuple) and origin is list:
        return ("list", shape_of(args[0], where)) if args else _bad(t, where)
    if origin is tuple:
        if len(args) == 2 and args[1] is Ellipsis:
            return ("list", shape_of(args[0], where))
        return ("tuple", [shape_of(a, where) for a in args])
    if isinstance(t, type) and issubclass(t, enum.Enum):
        return ("variant", [(i, m.name, _wire.UNIT) for i, m in enumerate(t)])
    if isinstance(t, type) and issubclass(t, tuple) and hasattr(t, "_fields"):
        hints = typing.get_type_hints(t)
        return ("tuple", [("named", f, shape_of(hints.get(f, inspect.Parameter.empty), where + "." + f)) for f in t._fields])
    if dataclasses.is_dataclass(t):
        hints = typing.get_type_hints(t)
        return ("tuple", [("named", f.name, shape_of(hints.get(f.name), where + "." + f.name)) for f in dataclasses.fields(t)])
    return _bad(t, where)


def _bad(t, where):
    raise TypeError("%s: %s: not a type the wire carries (int, float, bool, str, bytes, None, "
                    "list[T], tuple[...], T | None, an Enum, a NamedTuple or a dataclass)" % (where, t))


def _hints_of(f):
    """A method's annotations. On Python 3.14 they are evaluated late, in
    the class's scope: a method called list hides the builtin from every
    "list[str]" of the class; then they are read as text and evaluated in
    the module's scope, where list is Python's."""
    try:
        return typing.get_type_hints(f)
    except Exception:
        try:
            import annotationlib
        except ImportError:
            raise
        texts = annotationlib.get_annotations(f, format=annotationlib.Format.STRING)
        scope = dict(vars(__import__("builtins")), **getattr(f, "__globals__", {}))
        return {k: eval(v, scope) for k, v in texts.items()}


_hints = {}


def _fields(t):
    """A NamedTuple's or a dataclass's fields and their annotations."""
    h = _hints.get(t)
    if h is None:
        hints = typing.get_type_hints(t)
        names = [f.name for f in dataclasses.fields(t)] if dataclasses.is_dataclass(t) else list(t._fields)
        h = _hints[t] = [(n, hints.get(n)) for n in names]
    return h


def _record(t):
    return isinstance(t, type) and (dataclasses.is_dataclass(t) or (issubclass(t, tuple) and hasattr(t, "_fields")))


def _to_wire(t, v):
    """A method's value, of annotation t, as the wire module writes it: by
    the annotation all the way down (an Enum in a list, a dataclass in a
    NamedTuple)."""
    if v is None or t is None:
        return v
    origin, args = typing.get_origin(t), typing.get_args(t)
    if origin in (typing.Union, types.UnionType):
        inner = next(a for a in args if a is not type(None))
        return _to_wire(inner, v)
    if isinstance(t, type) and issubclass(t, enum.Enum):
        return v.name if isinstance(v, enum.Enum) else v
    if _record(t):
        fs = _fields(t)
        if isinstance(v, dict):
            vals = [v[n] for n, _ in fs]
        elif isinstance(v, tuple):
            vals = list(v)
        else:
            vals = [getattr(v, n) for n, _ in fs]
        return tuple(_to_wire(h, x) for (_, h), x in zip(fs, vals))
    if origin is list or (origin is tuple and len(args) == 2 and args[1] is Ellipsis):
        return [_to_wire(args[0], x) for x in v]
    if origin is tuple:
        return tuple(_to_wire(a, x) for a, x in zip(args, v))
    return v


def _of_wire(t, v):
    """A value read off the wire as the annotation t wants it, all the way
    down."""
    if v is None or t is None:
        return v
    origin, args = typing.get_origin(t), typing.get_args(t)
    if origin in (typing.Union, types.UnionType):
        inner = next(a for a in args if a is not type(None))
        return _of_wire(inner, v)
    if isinstance(t, type) and issubclass(t, enum.Enum):
        return t[v]
    if _record(t):
        return t(*[_of_wire(h, x) for (_, h), x in zip(_fields(t), v)])
    if origin is list:
        return [_of_wire(args[0], x) for x in v]
    if origin is tuple and len(args) == 2 and args[1] is Ellipsis:
        return tuple(_of_wire(args[0], x) for x in v)
    if origin is tuple:
        return tuple(_of_wire(a, x) for a, x in zip(args, v))
    if t is bytes and isinstance(v, str):
        return v.encode("utf-8", "surrogateescape")
    return v


FIRST_WAIT = 1.0      # (seconds a new channel's first request may take, as Ipc's)
NEXT_WAIT = 300.0     # (and the next one, for a client that keeps a session)
WORKERS = 16          # (requests at work at once by default; the others wait their turn)
CHANNELS = 256        # (channels open at once: past it the one idle longest is closed)


class Served:
    """A service of Python's, being served (System.serve's result):
    close() ends it. Each channel has a thread (kept for the next channel
    when it ends), and at most `workers` requests are at work at once, the
    others waiting their turn: what is counted is the requests, not the
    channels, so that clients that keep a session open and idle hold no
    one's turn (agent1's case). A channel whose first request does not come
    in FIRST_WAIT, or the next in NEXT_WAIT, is freed."""

    def __init__(self, transport, name, obj, protocol=None, open=False, workers=WORKERS, channels=CHANNELS):
        self.name, self.obj = name, obj
        self.protocol = protocol or name.split("@")[0] + "/1"
        self.summary = inspect.getdoc(type(obj)) or ""
        self.requests = []          # (case, name, doc, args, reply, safe, method, [types])
        names = []
        for klass in reversed(type(obj).__mro__):
            if klass is object:
                continue
            for n, f in vars(klass).items():
                if not n.startswith("_") and n not in names and (
                        inspect.isfunction(f) or isinstance(f, (staticmethod, classmethod))):
                    names.append(n)
        for n in names:
            f = getattr(obj, n)
            try:
                hints = _hints_of(f)
            except Exception as e:
                raise TypeError("%s.%s: its annotations: %s" % (name, n, e)) from None
            try:
                sig = inspect.signature(f)
            except Exception:           # (3.14's late annotations, as above: only the names are wanted)
                import annotationlib
                sig = inspect.signature(f, annotation_format=annotationlib.Format.STRING)
            ps = [p for p in sig.parameters.values() if p.kind in (p.POSITIONAL_ONLY, p.POSITIONAL_OR_KEYWORD)]
            if len(ps) != len(sig.parameters):
                raise TypeError("%s.%s: *args, **kwargs and keyword-only arguments cannot be served" % (name, n))
            ts = [hints.get(p.name, inspect.Parameter.empty) for p in ps]
            parts = [("named", p.name, shape_of(t, "%s.%s(%s)" % (name, n, p.name))) for p, t in zip(ps, ts)]
            args = _wire.UNIT if not parts else parts[0] if len(parts) == 1 else ("tuple", parts)
            reply = shape_of(hints.get("return", inspect.Signature.empty), "%s.%s's reply" % (name, n))
            self.requests.append((len(self.requests), n, inspect.getdoc(f) or "", args, reply,
                                  bool(getattr(f, "__mynos_safe__", False)), f, ts, hints.get("return")))
        w = _wire.Writer()
        w.int(0)
        w.string(self.protocol)
        w.string(self.summary)
        w.int(len(self.requests))
        for case, n, doc, args, reply, sf, _, _, _ in self.requests:
            w.int(case)
            w.string(n)
            w.string(doc)
            _wire.write_shape(w, args)
            _wire.write_shape(w, reply)
            w.bool(sf)
        self._description = w.bytes()
        self.listener = transport.listen(name, open=open)
        self._sessions = set()
        self._lock = threading.Lock()
        # (a channel for each call, as the core's clients make them: served
        # by threads kept for the next ones, a new one only when all are busy)
        self._queue = queue.SimpleQueue()
        # (each channel accepted goes to a free thread, or to a new one)
        self._free = 0
        self._threads = 0
        self.workers = max(1, int(workers))
        self._turn = threading.BoundedSemaphore(self.workers)
        self.busy = 0                       # (requests at work now)
        self.channels = max(1, int(channels))
        self._idle_since = {}               # (channel -> when it began waiting; absent: at work)
        self._room = threading.Condition(self._lock)   # (a channel ended, or one began to wait)
        self._closed = False
        self.thread = threading.Thread(target=self._accept, name="mynos.serve " + name, daemon=True)
        self.thread.start()

    def _accept(self):
        errors = 0
        while True:
            # (past `channels`, with none idle: no channel taken until one is,
            # or ends; the kernel keeps the others waiting meanwhile)
            with self._room:
                while len(self._sessions) >= self.channels and not self._idle_since and not self._closed:
                    self._room.wait(1.0)
            try:
                ch, who = self.listener.accept()
                errors = 0
            except Closed:
                if self._closed or self.listener.over:
                    break
                continue            # (one client gone at the wrong moment)
            except Exception as e:
                if self._closed:
                    break
                errors += 1
                print("mynos.serve %s: %s" % (self.name, e), file=sys.stderr)
                if errors >= 10:
                    time.sleep(1.0)     # (many in a row: a pause, then on)
                continue
            oldest = None
            with self._lock:
                if len(self._sessions) >= self.channels and self._idle_since:
                    # (too many: the one idle longest goes, never one at work)
                    oldest = min(self._idle_since, key=self._idle_since.get)
                    del self._idle_since[oldest]
                self._sessions.add(ch)
                start = self._free == 0
                if start:
                    self._threads += 1
                else:
                    self._free -= 1
            if oldest is not None:
                oldest.close()
            self._queue.put((ch, who))
            if start:
                threading.Thread(target=self._worker, name="mynos.serve " + self.name, daemon=True).start()
        self._queue.put(None)

    def _worker(self):
        while True:
            job = self._queue.get()
            if job is None:
                self._queue.put(None)
                return
            self._session(*job)
            with self._lock:
                self._free += 1

    def _error(self, m):
        w = _wire.Writer()
        w.int(1)
        w.string(m)
        return w.bytes()

    def answer(self, msg, who=None):
        """The reply to one request message."""
        r = _wire.Reader(msg)
        try:
            pid = r.string()
            if pid == DESCRIBE and r.at_end():
                return self._description
            if pid != self.protocol:
                return self._error("protocol %r, expected %r" % (pid, self.protocol))
            case = r.int()
            if not 0 <= case < len(self.requests):
                return self._error("no request %d" % case)
            _, n, _, args, reply, _, f, ts, rt = self.requests[case]
            parts = [] if args == _wire.UNIT else args[1] if args[0] == "tuple" else [args]
            values = [_of_wire(t, _wire.read(r, p)) for p, t in zip(parts, ts)]
            r.end()
        except Error as e:
            return self._error("malformed request: %s" % e)
        _current.caller = who
        try:
            v = f(*values)
        except Exception as e:
            print("mynos.serve %s.%s:" % (self.name, n), file=sys.stderr)
            traceback.print_exc()
            return self._error(str(e) or type(e).__name__)
        finally:
            _current.caller = None
        w = _wire.Writer()
        w.int(0)
        try:
            _wire.write(w, reply, _to_wire(rt, v))
        except (TypeError, Error) as e:
            print("mynos.serve %s.%s: its reply %r: %s" % (self.name, n, v, e), file=sys.stderr)
            return self._error("cannot encode the reply: %s" % e)
        return w.bytes()

    def _session(self, ch, who):
        wait = FIRST_WAIT
        try:
            while True:
                with self._lock:
                    self._idle_since[ch] = time.monotonic()
                    self._room.notify_all()
                try:
                    msg = ch.recv(wait)
                except (Closed, Expired):
                    return
                with self._lock:
                    if self._idle_since.pop(ch, None) is None:
                        return              # (closed for another, as the one idle longest)
                wait = NEXT_WAIT
                with self._turn:            # (at most `workers` requests at work)
                    with self._lock:
                        self.busy += 1
                    try:
                        reply = self.answer(msg, who)
                    finally:
                        with self._lock:
                            self.busy -= 1
                try:
                    ch.send(reply)
                except Closed:
                    return
        except Error as e:
            print("mynos.serve %s: a session: %s" % (self.name, e), file=sys.stderr)
        finally:
            with self._lock:
                self._sessions.discard(ch)
                self._idle_since.pop(ch, None)
                self._room.notify_all()
            ch.close()

    def close(self):
        self._closed = True
        self.listener.close()
        with self._lock:
            ss, self._sessions = list(self._sessions), set()
        for ch in ss:
            ch.close()
