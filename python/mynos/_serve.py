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
import traceback
import types
import typing

from . import _wire
from ._errors import Closed, Error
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


def _to_wire(t, v):
    """A method's value as the wire module writes it (enums, dataclasses)."""
    if isinstance(v, enum.Enum):
        return v.name
    if dataclasses.is_dataclass(v) and not isinstance(v, type):
        return tuple(getattr(v, f.name) for f in dataclasses.fields(v))
    if isinstance(v, (list, tuple)) and not hasattr(v, "_fields"):
        return type(v)(_to_wire(None, x) for x in v) if any(isinstance(x, enum.Enum) or dataclasses.is_dataclass(x) for x in v) else v
    return v


def _of_wire(t, v):
    """An argument as the method's annotation wants it."""
    if isinstance(t, type) and issubclass(t, enum.Enum):
        return t[v]
    if isinstance(t, type) and dataclasses.is_dataclass(t):
        return t(*v)
    if isinstance(t, type) and issubclass(t, tuple) and hasattr(t, "_fields"):
        return t(*v)
    if t is bytes and isinstance(v, str):
        return v.encode("utf-8", "surrogateescape")
    return v


class Served:
    """A service of Python's, being served (System.serve's result):
    close() ends it."""

    def __init__(self, transport, name, obj, protocol=None, open=False):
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
                hints = typing.get_type_hints(f)
            except Exception as e:
                raise TypeError("%s.%s: its annotations: %s" % (name, n, e)) from None
            sig = inspect.signature(f)
            ps = [p for p in sig.parameters.values() if p.kind in (p.POSITIONAL_ONLY, p.POSITIONAL_OR_KEYWORD)]
            if len(ps) != len(sig.parameters):
                raise TypeError("%s.%s: *args, **kwargs and keyword-only arguments cannot be served" % (name, n))
            ts = [hints.get(p.name, inspect.Parameter.empty) for p in ps]
            parts = [("named", p.name, shape_of(t, "%s.%s(%s)" % (name, n, p.name))) for p, t in zip(ps, ts)]
            args = _wire.UNIT if not parts else parts[0] if len(parts) == 1 else ("tuple", parts)
            reply = shape_of(hints.get("return", inspect.Signature.empty), "%s.%s's reply" % (name, n))
            self.requests.append((len(self.requests), n, inspect.getdoc(f) or "", args, reply,
                                  bool(getattr(f, "__mynos_safe__", False)), f, ts))
        w = _wire.Writer()
        w.int(0)
        w.string(self.protocol)
        w.string(self.summary)
        w.int(len(self.requests))
        for case, n, doc, args, reply, sf, _, _ in self.requests:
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
        self._idle = 0
        self.thread = threading.Thread(target=self._accept, name="mynos.serve " + name, daemon=True)
        self.thread.start()

    def _accept(self):
        while True:
            try:
                ch, who = self.listener.accept()
            except Closed:
                break
            except Error as e:
                print("mynos.serve %s: %s" % (self.name, e), file=sys.stderr)
                break
            with self._lock:
                self._sessions.add(ch)
                start = self._idle == 0
                if not start:
                    self._idle -= 1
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
                self._idle += 1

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
            _, n, _, args, reply, _, f, ts = self.requests[case]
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
            _wire.write(w, reply, _to_wire(None, v))
        except (TypeError, Error) as e:
            print("mynos.serve %s.%s: its reply %r: %s" % (self.name, n, v, e), file=sys.stderr)
            return self._error("cannot encode the reply: %s" % e)
        return w.bytes()

    def _session(self, ch, who):
        try:
            while True:
                try:
                    msg = ch.recv()
                except Closed:
                    return
                try:
                    ch.send(self.answer(msg, who))
                except Closed:
                    return
        except Error as e:
            print("mynos.serve %s: a session: %s" % (self.name, e), file=sys.stderr)
        finally:
            with self._lock:
                self._sessions.discard(ch)
            ch.close()

    def close(self):
        self.listener.close()
        with self._lock:
            ss, self._sessions = list(self._sessions), set()
        for ch in ss:
            ch.close()
