"""The core: a machine's services as Python objects (System.service), and
Python's classes as its services (System.serve, in mynos._serve).

A service is described once (the request "describe": its protocol, its
summary, each request's name, documentation, arguments' and reply's
shapes, whether it only reads), and each request becomes a method. A call
is one message and its reply, on a channel of its own, as Ipc.call: many
of MyNOS's services free a channel after one answer (Ipc's serve) and a
description does not say which, so a channel kept for the next call could
take a request no one reads; and a call that waits (a window's next event)
holds no one else's. A request is never sent twice: only when the
transport says it was not delivered (Closed from send) does it go once
more, on a new channel.
"""

import threading

from . import _wire
from ._errors import Closed, Error, Expired, Lost, NotFound, ProtocolError, RemoteError, refusal

DESCRIBE = "describe"
DESCRIBE_TIMEOUT = 5.0


def shape_text(s):
    """A shape as a Python annotation (help, stubs)."""
    k = s[0]
    if k == "unit":
        return "None"
    if k in ("bool", "int", "float"):
        return k
    if k == "string":
        return "str"
    if k == "option":
        return "%s | None" % shape_text(s[1])
    if k == "list":
        return "list[%s]" % shape_text(s[1])
    if k == "tuple":
        if not s[1]:
            return "tuple[()]"
        return "tuple[%s]" % ", ".join(shape_text(x) for x in s[1])
    if k == "named":
        return shape_text(s[2])
    if k == "variant":
        return " | ".join(repr(n) if x == _wire.UNIT else "tuple[%r, %s]" % (n, shape_text(x)) for _, n, x in s[1]) or "None"
    if k == "rec":
        return shape_text(s[2])
    return "object"           # (var: the recursive type)


class _Type(str):
    """A type as a signature shows it: its text, not its repr in quotes
    (add(text: str) -> int, not add(text: 'str') -> 'int')."""
    __slots__ = ()

    def __repr__(self):
        return str(self)


def parts_of(args):
    """A request's arguments: [(python name, shape to write)]."""
    if args == _wire.UNIT:
        return []
    if args[0] == "tuple":
        # (named all the way down, through the unnamed tuples between:
        # each leaf a parameter, written in the same order, the same bytes)
        parts = _wire.flat(args) or args[1]
    else:
        parts = [args]
    raw = [p[1] if p[0] == "named" else "arg%d" % i for i, p in enumerate(parts)]
    return list(zip(_wire.python_names(raw), parts))


class Request:
    """One of a service's requests, as described."""
    __slots__ = ("case", "name", "doc", "args", "reply", "safe", "pyname", "parts", "_sig")

    def __init__(self, case, name, doc, args, reply, safe, pyname):
        self.case, self.name, self.doc, self.args, self.reply, self.safe = case, name, doc, args, reply, safe
        self.pyname = pyname
        self.parts = parts_of(args)
        self._sig = None

    @property
    def signature(self):
        """Its inspect.Signature (help, stubs): inspect is loaded only now."""
        if self._sig is None:
            import inspect
            P = inspect.Parameter
            self._sig = inspect.Signature(
                [P(n, P.POSITIONAL_OR_KEYWORD, annotation=_Type(shape_text(s))) for n, s in self.parts],
                return_annotation=_Type(shape_text(self.reply)))
        return self._sig

    def bind(self, a, k):
        """The values in the order of its arguments, from a call's."""
        names = [n for n, _ in self.parts]
        if len(a) > len(names):
            raise TypeError("%d arguments, %d given" % (len(names), len(a)))
        values = dict(zip(names, a))
        for n, v in k.items():
            if n not in names:
                raise TypeError("no argument %r" % n)
            if n in values:
                raise TypeError("%r given twice" % n)
            values[n] = v
        missing = [n for n in names if n not in values]
        if missing:
            raise TypeError("missing %s" % ", ".join(missing))
        return [values[n] for n in names]


def read_description(b, service):
    r = _wire.Reader(b)
    if r.int() != 0:
        raise refusal(service, r.string())
    protocol, summary = r.string(), r.string()
    reqs = []
    for _ in range(r.int()):
        case, name, doc = r.int(), r.string(), r.string()
        args, reply, safe = _wire.read_shape(r), _wire.read_shape(r), r.bool()
        reqs.append((case, name, doc, args, reply, safe))
    r.end()
    names = _wire.python_names([q[1] for q in reqs])
    return protocol, summary, [Request(*q, pyname=n) for q, n in zip(reqs, names)]


class Service:
    """A service of a machine: each of its requests a method (help() says
    what it does). Made by mynos.service(name)."""

    def __init__(self, system, name, timeout=None):
        self._system, self._name, self._timeout = system, name, timeout
        b = system._describe(name)
        try:
            self._protocol, self._summary, reqs = read_description(b, name)
        except ProtocolError as e:
            raise ProtocolError("%s: its description: %s" % (name, e)) from None
        self._requests = {q.pyname: q for q in reqs}
        self.__doc__ = self._summary

    def __repr__(self):
        where = self._system.name
        return "<mynos service %s%s (%s)>" % (where + "/" if where else "", self._name, self._protocol)

    def __dir__(self):
        return sorted(set(object.__dir__(self)) | set(self._requests))

    def __getattr__(self, name):
        q = self.__dict__.get("_requests", {}).get(name)
        if q is None:
            raise AttributeError("%s has no request %s" % (self.__dict__.get("_name", "?"), name))
        f = self._method(q)
        setattr(self, name, f)
        return f

    def _method(self, q):
        def call(*a, **k):
            try:
                values = q.bind(a, k)
            except TypeError as e:
                raise TypeError("%s.%s%s: %s" % (self._name, q.pyname, q.signature, e)) from None
            return self._call(q, values)
        call.__name__ = call.__qualname__ = q.pyname
        call.__doc__ = q.doc + ("\n\n(only reads)" if q.safe else "")
        call.__signature__ = q.signature
        call.safe = q.safe
        call.request = q.name
        return call

    def _message(self, q, values):
        w = _wire.Writer()
        w.string(self._protocol)
        w.int(q.case)
        for (n, s), v in zip(q.parts, values):
            try:
                _wire.write(w, s, v)
            except TypeError as e:
                raise TypeError("%s.%s: %s: %s" % (self._name, q.pyname, n, e)) from None
        return w.bytes()

    def _call(self, q, values):
        msg = self._message(q, values)
        tr = self._system.transport
        ch = tr.connect(self._name)
        try:
            try:
                ch.send(msg)
            except Closed:
                # (not delivered: the service's end gone, restarted; once
                # more, on a new channel)
                ch.close()
                ch = tr.connect(self._name)
                try:
                    ch.send(msg)
                except Closed:
                    raise NotFound("%s: gone (the request not delivered)" % self._name) from None
            try:
                answer = ch.recv(self._timeout)
            except Closed:
                raise Lost("%s.%s: the service ended before its reply: it may have been done"
                           % (self._name, q.pyname)) from None
        finally:
            ch.close()
        return self._reply(q, answer)

    def _reply(self, q, answer):
        r = _wire.Reader(answer)
        try:
            case = r.int()
            if case == 0:
                v = _wire.read(r, q.reply)
                r.end()
                return v
            if case == 1:
                m = r.string()
                if m.startswith("protocol ") and ", expected " in m:
                    self._system._forget(self._name)
                    raise ProtocolError("%s: now speaks another protocol (%s; described as %s): "
                                        "mynos.service(%r) again" % (self._name, m, self._protocol, self._name))
                raise refusal(self._name, m)
        except ProtocolError as e:
            if "now speaks" in str(e):
                raise
            raise ProtocolError("%s.%s: its reply: %s" % (self._name, q.pyname, e)) from None
        raise ProtocolError("%s.%s: a reply of case %d" % (self._name, q.pyname, case))

    def _close(self):
        pass


class System:
    """A machine's services: this one's (mynos.service and the module's
    other functions), or another's (mynos.connect)."""

    def __init__(self, transport):
        self.transport = transport
        self._services = {}
        self._lock = threading.Lock()
        self._served = []

    @property
    def name(self):
        return self.transport.name

    def _describe(self, name):
        ch = self.transport.connect(name)
        try:
            w = _wire.Writer()
            w.string(DESCRIBE)
            ch.send(w.bytes())
            try:
                return ch.recv(DESCRIBE_TIMEOUT)
            except Expired:
                raise Expired("%s does not describe itself (no answer to describe in %g s)" % (name, DESCRIBE_TIMEOUT)) from None
            except Closed:
                raise Lost("%s ended before its description" % name) from None
        finally:
            ch.close()

    def _forget(self, name):
        with self._lock:
            self._services.pop(name, None)

    def service(self, name, timeout=None):
        """The service called name, its requests methods. Described once;
        timeout (seconds) bounds each call's wait for its reply (None: for
        ever)."""
        with self._lock:
            s = self._services.get(name)
        if s is None or (timeout is not None and s._timeout != timeout):
            s = Service(self, name, timeout)
            with self._lock:
                self._services.setdefault(name, s)
        return s

    def services(self):
        """The services' names (and who registered each)."""
        return self.transport.services()

    def serve(self, name, obj, protocol=None, open=False, to=None, workers=None, channels=None):
        """Offer obj's public methods as the service name (mynos._serve);
        workers: the requests served at once (16), the others waiting;
        channels: the channels open at once (256), past it the one idle
        longest closed."""
        from ._serve import WORKERS, Served
        if to is not None:
            from ._ssh import ServedThere
            s = ServedThere(name, obj, to, protocol=protocol, workers=workers)
            self._served.append(s)
            return s
        from ._serve import CHANNELS
        s = Served(self.transport, name, obj, protocol=protocol, open=open, workers=workers or WORKERS,
                   channels=channels or CHANNELS)
        self._served.append(s)
        return s

    def window(self, title, width, height, resizable=False):
        """A window of this machine's graphical session (mynos._window)."""
        from ._window import Window
        return Window(self, title, width, height, resizable=resizable)

    def clipboard(self, text=None):
        """The clipboard's text; given text, copied."""
        from ._window import clipboard
        return clipboard(self, text)

    @property
    def ai(self):
        """The machine's language models, its agents' tools, a person's yes (mynos._ai)."""
        from ._ai import AI
        return AI(self)

    @property
    def media(self):
        """The machine's sound and pictures (mynos._media)."""
        from ._media import Media
        return Media(self)

    @property
    def system(self):
        """The machine's processes, services, users and log (mynos._admin)."""
        from ._admin import Machine
        return Machine(self)

    def trace(self, seconds=None):
        """A recording of this machine (mynos.trace's): the kernel's here,
        another machine's traced (its service "trace") through mynos.connect."""
        from ._trace import Recorder
        return Recorder(self, seconds)

    def close(self):
        for s in self._served:
            s.close()
        with self._lock:
            ss, self._services = list(self._services.values()), {}
        for s in ss:
            s._close()
        self.transport.close()
