"""mynos.trace (mynos-r0g0.3): the messages a piece of code exchanged with
the services, from the kernel's event recorder (doc/decisions/tracer.md).

    with mynos.trace() as t:
        open("/etc/services").read()
    for c in t.calls():
        print(c.client, "->", c.service, c.request, c.ms)
    t.save("/tmp/mine.trace")          # trace show / trace calls read it

This machine's recording comes from the kernel itself (what the trace
program does: an administrator's has everybody's events, another user's
its own programs'); another machine's (mynos.connect) from its traced,
the service "trace" (trace/1), which it must run and export.

A call is rebuilt from its channel, as Tracer.calls does: the client's
message, the server's reply on the same channel; calls a server makes
meanwhile are nested in it. A request is named from its first bytes (the
protocol and the case) and the service's description.
"""

import math
import struct
import threading

from . import _wire
from ._errors import Error, ProtocolError

EVENT = 96
_EV = struct.Struct("<IIIHHiiiIiH2x56s")   # seq, tsc lo, tsc hi, kind, pid, tid, peer, channel, size, arg, data's length, data
KINDS = {1: "process", 2: "spawn", 3: "exit", 4: "connect", 5: "send", 6: "recv", 7: "free", 8: "irq", 9: "mark"}
MAGIC = b"MYNOSTR1"


class Event(tuple):
    """One of the recorder's events: seq, time (ms from the first), kind
    ("send", "recv", "connect", "free", "spawn", "exit", "process",
    "irq", "mark"), pid, tid, peer, channel, size, arg, data (its first
    56 bytes)."""
    __slots__ = ()
    _fields = ("seq", "time", "kind", "pid", "tid", "peer", "channel", "size", "arg", "data")
    seq = property(lambda s: s[0])
    time = property(lambda s: s[1])
    kind = property(lambda s: s[2])
    pid = property(lambda s: s[3])
    tid = property(lambda s: s[4])
    peer = property(lambda s: s[5])
    channel = property(lambda s: s[6])
    size = property(lambda s: s[7])
    arg = property(lambda s: s[8])
    data = property(lambda s: s[9])

    def __repr__(self):
        return "Event(%s)" % ", ".join("%s=%r" % kv for kv in zip(self._fields, self))


class Call:
    """A call: client and service (names: "sh(14)", "fatfs"), their pids,
    request ("fs/1 open" or what its first bytes say), reply ("Ok",
    "Error: ..."), start and ms (from the client's message to its receiving
    the reply; nan if the reply is not in the recording), depth (nesting:
    0 for a call nobody's was serving), the bytes' sizes."""
    __slots__ = ("client", "service", "client_pid", "service_pid", "request", "reply", "start", "finish",
                 "depth", "server_start", "server_finish", "request_bytes", "reply_bytes",
                 "request_size", "reply_size", "_channel")

    @property
    def ms(self):
        return self.finish - self.start

    def __repr__(self):
        return "<call %s -> %s %s %s %.3f ms>" % (self.client, self.service, self.request, self.reply, self.ms)


def _parse(raw, khz):
    n = len(raw) // EVENT
    out = []
    t0 = None
    for k in range(n):
        seq, lo, hi, kind, pid, tid, peer, ch, size, arg, nd, data = _EV.unpack_from(raw, k * EVENT)
        tsc = lo + hi * 4294967296
        if t0 is None:
            t0 = tsc
        out.append(Event((seq, (tsc - t0) / khz, KINDS.get(kind, "other %d" % kind), pid, tid, peer, ch, size, arg,
                          bytes(data[:min(nd, 56)]))))
    return out


def _words(protocol_names, data):
    """A message's first bytes in words: a request's protocol and request,
    or a reply's Ok / Error."""
    r = _wire.Reader(data)
    try:
        p = r.string()
        case = r.int()
    except ProtocolError:
        return None
    if not p or not all(32 < ord(c) < 127 for c in p):
        return None
    if p == "describe":
        return "describe"
    names = protocol_names(p)
    return "%s %s" % (p, names.get(case, "#%d" % case) if names else "#%d" % case)


def _reply_words(data):
    r = _wire.Reader(data)
    try:
        case = r.int()
        if case == 0:
            return "Ok"
        if case == 1:
            try:
                return "Error: " + r.string()
            except ProtocolError:
                return "Error"
    except ProtocolError:
        pass
    return "%d bytes" % len(data) if data else ""


class Recording:
    """A recording: its events, the calls rebuilt from them, measures, and
    the file the trace program reads."""

    def __init__(self, raw, khz, dropped=0, system=None):
        self.raw, self.khz, self.dropped = bytes(raw), float(khz), int(dropped)
        self._events = None
        self._named = None
        self._system = system
        self._registered = None       # (name, pid) at its end, for the services' names
        self._protocols = {}

    @property
    def events(self):
        if self._events is None:
            self._events = _parse(self.raw, self.khz or 1e6)
        return self._events

    def program(self, pid, seq=None):
        """The program pid ran, as the recording names it ("?" if not)."""
        if pid == 0:
            return "kernel"
        if self._named is None:             # (pid -> [(seq, name)], once)
            self._named = {}
            for e in self.events:
                if e.kind in ("process", "spawn"):
                    p = e.pid if e.kind == "process" else e.peer
                    self._named.setdefault(p, []).append((e.seq, e.data.split(b"\0")[0].decode(errors="replace")))
        best = None
        for sq, n in self._named.get(pid, ()):
            if seq is None or sq <= seq:
                best = n
        return best or "?"

    def name(self, pid, seq=None):
        return "%s(%d)" % (self.program(pid, seq), pid) if pid >= 0 else "-"

    def label(self, pid):
        """A process's name: the service it registered ("display" for
        displayd), else its program ("sh")."""
        for n, owner in self._registered or ():
            if owner == pid:
                return n
        return self.program(pid)

    def _service_name(self, pid):
        for n, owner in self._registered or ():
            if owner == pid:
                return n
        return self.name(pid)

    def _names_of(self, protocol):
        """protocol id -> {case: request name}, from the services' own
        descriptions (a recording made here, or by mynos.connect's)."""
        if protocol in self._protocols:
            return self._protocols[protocol]
        names = {}
        sy = self._system
        if sy is not None:
            for n, _ in self._registered or ():
                try:
                    s = sy.service(n)
                except Error:
                    continue
                if s._protocol == protocol:
                    names = {q.case: q.name for q in s._requests.values()}
                    break
        self._protocols[protocol] = names
        return names

    def calls(self):
        """The calls, in the order they began (Tracer.calls's rule)."""
        channels, current, built = {}, {}, []
        for e in self.events:
            if e.kind == "connect":
                channels[e.channel] = (e.pid, e.peer)
                current.pop(e.channel, None)
            elif e.kind == "send":
                ends = channels.setdefault(e.channel, (e.pid, e.peer))
                client, server = ends
                cur = current.get(e.channel)
                if e.pid == client:
                    if cur is not None and math.isnan(cur.finish) and cur.reply == "":
                        continue                       # (more of the request)
                    c = Call()
                    c.client_pid, c.service_pid = client, server
                    c.client, c.service = self.name(client, e.seq), None
                    c.request = _words(self._names_of, e.data) or "(%d bytes)" % e.size
                    c.reply, c.start, c.finish = "", e.time, float("nan")
                    c.server_start = c.server_finish = float("nan")
                    c.request_bytes, c.request_size = e.data, e.size
                    c.reply_bytes, c.reply_size, c.depth, c._channel = b"", 0, 0, e.channel
                    current[e.channel] = c
                    built.append(c)
                elif cur is not None:
                    cur.server_finish = e.time
                    if cur.reply == "":
                        cur.reply = _reply_words(e.data) or "(%d bytes)" % e.size
                        cur.reply_bytes, cur.reply_size = e.data, e.size
            elif e.kind == "recv":
                ends = channels.setdefault(e.channel, (e.peer, e.pid))
                c = current.get(e.channel)
                if c is not None and e.pid == ends[1] and math.isnan(c.server_start):
                    c.server_start = e.time
                elif c is not None and e.pid == ends[0] and c.reply != "":
                    c.finish = e.time
            elif e.kind == "free":
                ends = channels.get(e.channel)
                if ends is not None and ends[0] == e.pid:
                    current.pop(e.channel, None)
        # (nesting: a call is inside the call its client was serving; the
        # calls each pid serves kept by pid, those over dropped as the
        # calls go by in the order they began: a long recording in
        # seconds, not minutes)
        serving = {}
        names = {}
        for c in built:
            sn = names.get(c.service_pid)
            if sn is None:
                sn = names[c.service_pid] = self._service_name(c.service_pid)
            c.service = sn
            parent = None
            mine = serving.get(c.client_pid)
            if mine:
                mine[:] = [p for p in mine if math.isnan(p.server_finish) or c.start <= p.server_finish]
                for p in reversed(mine):
                    if not math.isnan(p.server_start) and p.server_start <= c.start:
                        parent = p
                        break
            c.depth = parent.depth + 1 if parent is not None else 0
            serving.setdefault(c.service_pid, []).append(c)
        return built

    def measure(self):
        """The calls by service and request: [(service, request, count,
        total ms, mean ms, longest ms)], the most time first."""
        by = {}
        for c in self.calls():
            if math.isnan(c.finish):
                continue
            k = (c.service, c.request)
            n, total, top = by.get(k, (0, 0.0, 0.0))
            by[k] = (n + 1, total + c.ms, max(top, c.ms))
        rows = [(s, r, n, t, t / n, top) for (s, r), (n, t, top) in by.items()]
        return sorted(rows, key=lambda x: -x[3])

    def marks(self):
        """The marks programs made: [(ms, pid, label)]."""
        return [(e.time, e.pid, e.data.split(b"\0")[0].decode(errors="replace")) for e in self.events if e.kind == "mark"]

    def save(self, path):
        """The file the trace program reads (trace show, trace calls,
        trace json): MYNOSTR1, the clock's rate, the events lost, the
        events as the kernel wrote them."""
        with open(path, "wb") as f:
            f.write(MAGIC + struct.pack("<di", self.khz, self.dropped) + self.raw)

    def __repr__(self):
        return "<mynos recording: %d events, %d lost>" % (len(self.raw) // EVENT, self.dropped)


def load(path):
    """A recording saved by Recording.save or the trace program."""
    b = open(path, "rb").read()
    if len(b) < 20 or b[:8] != MAGIC:
        raise Error("%s: not a recording of one machine (MYNOSTR1)" % path)
    khz, dropped = struct.unpack_from("<di", b, 8)
    return Recording(b[20:], khz, dropped)


class Recorder:
    """A recording being made (mynos.trace(): a context manager); .result
    is the Recording once it stopped."""

    def __init__(self, system, seconds=None):
        self.system, self.seconds, self.result = system, seconds, None
        self._lock = threading.Lock()
        self._local = system.transport.name == "" and hasattr(system.transport, "trace")

    def start(self):
        if self._local:
            self.system.transport.trace("start")
        else:
            self._svc = self.system.service("trace")
            self._svc.start(float(self.seconds or 600))
        return self

    def stop(self):
        if self._local:
            raw, khz, dropped = self.system.transport.trace("stop")
        else:
            size, khz, dropped = self._svc.stop()
            parts, off = [], 0
            while off < size:
                b = self._svc.chunk(off).encode("utf-8", "surrogateescape")
                if not b:
                    break
                parts.append(b)
                off += len(b)
            raw = b"".join(parts)
        r = Recording(raw, khz, dropped, self.system)
        try:
            r._registered = [(n, o) for n, o in self.system.services() if o is not None]
        except Error:
            r._registered = []
        self.result = r
        return r

    def __enter__(self):
        self.start()
        return self

    def __exit__(self, *exc):
        self.stop()
        return False

    def __getattr__(self, name):          # (once stopped: the recording's)
        if name.startswith("_") or self.result is None:
            raise AttributeError(name)
        return getattr(self.result, name)
