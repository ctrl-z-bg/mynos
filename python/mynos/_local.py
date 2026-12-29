"""The kernel's transport: this machine's services, through libmynos
(libc.mynos.2.so, which a MyNOS Python is linked with), by ctypes. The
only module that loads ctypes: from Linux it is never imported."""

import ctypes as C
import threading

from . import _wire
from ._errors import Closed, Denied, Error, Expired, NotFound
from ._transport import Caller, Channel, Listener, Transport

FULL, BUSY, INVALID, DENY, BROKEN, EXPIRED, INTR = -1, -2, -3, -4, -5, -6, -7
USER_CALLER = 1
GROUPS_MAX = 32
IDENTITY_CONFINED = 0x100
SHARED = 0x1          # (MYNOS_IPC_SHARED)


class _Msg(C.Structure):
    _fields_ = [("start", C.c_void_p), ("size", C.c_uint), ("short", C.c_int)]


class _Entry(C.Structure):
    _fields_ = [("name", C.c_char * 64), ("port", C.c_int), ("owner", C.c_int)]


class _Process(C.Structure):
    _fields_ = [("pid", C.c_int), ("ppid", C.c_int), ("privileges", C.c_uint),
                ("threads", C.c_uint), ("name", C.c_char * 16)]


class _Identity(C.Structure):
    _fields_ = [("pid", C.c_int), ("user", C.c_uint), ("flags", C.c_uint),
                ("ngroups", C.c_uint), ("groups", C.c_uint * GROUPS_MAX)]


_lib = None
_lib_lock = threading.Lock()


def lib():
    global _lib
    if _lib is None:
        with _lib_lock:
            if _lib is None:
                l = C.CDLL(None)
                if not hasattr(l, "mynos_send"):
                    raise Error("not a MyNOS: no mynos_send in this process (mynos.connect reaches one from here)")
                l.mynos_send.argtypes = [C.c_int, C.c_char_p, C.c_uint, C.c_uint]
                l.mynos_recv.argtypes = [C.c_int, C.POINTER(C.POINTER(_Msg)), C.c_uint, C.c_uint]
                l.mynos_freeMsg.argtypes = [C.POINTER(C.POINTER(_Msg))]
                for f in ("registryLookUp", "registryRegister"):
                    getattr(l, "mynos_" + f).argtypes = [C.c_char_p]
                l.mynos_registryList.argtypes = [C.POINTER(_Entry), C.c_int]
                l.mynos_processes.argtypes = [C.POINTER(_Process), C.c_int]
                l.mynos_user.argtypes = [C.c_int, C.c_int, C.POINTER(_Identity)]
                _lib = l
    return _lib


def _check(n, what):
    if n >= 0:
        return n
    if n in (BROKEN, INTR):
        raise Closed(what)
    if n == EXPIRED:
        raise Expired(what)
    if n == DENY:
        raise Denied(what)
    raise Error("%s: error %d" % (what, n))


class LocalChannel(Channel):
    def __init__(self, ch, what):
        self.ch, self.what, self._lock = ch, what, threading.Lock()

    def send(self, data):
        ch = self.ch
        if ch < 0:
            raise Closed(self.what)
        _check(lib().mynos_send(ch, bytes(data), len(data), 0), self.what)

    def recv(self, timeout=None):
        ch = self.ch
        if ch < 0:
            raise Closed(self.what)
        ms = 0 if timeout is None else max(1, int(timeout * 1000))
        p = C.POINTER(_Msg)()
        _check(lib().mynos_recv(ch, C.byref(p), 0, ms), self.what)
        try:
            return C.string_at(p.contents.start, p.contents.size)
        finally:
            lib().mynos_freeMsg(C.byref(p))

    def send_shared(self, address, size):
        """Send memory as a shared message (MYNOS_IPC_SHARED): it stays
        shared with the receiver (a window's pixels, displayd's). address
        page-aligned."""
        ch = self.ch
        if ch < 0:
            raise Closed(self.what)
        f = lib().mynos_send
        r = C.CFUNCTYPE(C.c_int, C.c_int, C.c_void_p, C.c_uint, C.c_uint)(C.cast(f, C.c_void_p).value)(ch, address, size, SHARED)
        _check(r, self.what)

    def close(self):
        with self._lock:
            ch, self.ch = self.ch, -1
        if ch >= 0:
            lib().mynos_freeChannel(ch)

    def __del__(self):          # (a thread's channels, when it ends)
        try:
            self.close()
        except Exception:
            pass


def _processes():
    b = (_Process * 512)()
    n = lib().mynos_processes(b, 512)
    return {p.pid: p for p in b[:max(n, 0)]}


def _registered():
    b = (_Entry * 512)()
    n = lib().mynos_registryList(b, 512)
    return [(e.name.decode(errors="replace"), e.port, e.owner) for e in b[:max(n, 0)]]


_REMOTE = ("tuple", [("tuple", [("named", "machine", ("string",)), ("named", "key", ("string",))]),
                     ("tuple", [("named", "pid", ("int",)), ("named", "program", ("string",))])])


def _remote(ch):
    """caller/1, from ipcd ("ipc-caller"): who on another machine is behind
    the channel ch (the service's end) the bridge opened; None if none."""
    port = lib().mynos_registryLookUp(b"ipc-caller")
    if port < 0:
        return None
    c = lib().mynos_connectToPort(port)
    if c < 0:
        return None
    w = LocalChannel(c, "ipc-caller")
    try:
        m = _wire.Writer()
        m.string("caller/1")
        m.int(0)
        m.int(ch)
        w.send(m.bytes())
        r = _wire.Reader(w.recv(10.0))
        if r.int() != 0:
            return None
        return _wire.read(r, ("option", _REMOTE))
    except Error:
        return None
    finally:
        w.close()


class LocalListener(Listener):
    def __init__(self, name, port):
        self.name, self.port = name, port
        self._bridge = None

    def accept(self):
        if self.port < 0:
            raise Closed(self.name)
        ch = _check(lib().mynos_listenPort(self.port), self.name)
        pid = lib().mynos_channelPeer(ch)
        ident = _Identity()
        uid, gids, confined = None, (), False
        if lib().mynos_user(USER_CALLER, ch, C.byref(ident)) >= 0:
            uid, gids = ident.user, tuple(ident.groups[:min(ident.ngroups, GROUPS_MAX)])
            confined = bool(ident.flags & IDENTITY_CONFINED)
        procs = _processes()
        p = procs.get(pid)
        program = p.name.decode(errors="replace") if p else None
        machine, bridged = None, False
        # (the bridge, or a program it started to make a user's calls,
        # remote-users.md: a child of its; Ipc.of_bridge's rule)
        bridge = next((o for n, _, o in _registered() if n == "ipc-caller"), -1)
        if pid >= 0 and bridge >= 0 and (pid == bridge or (p is not None and p.ppid == bridge)):
            bridged = True
            rem = _remote(ch)
            if rem is not None:            # (a record: machine, key, pid, program)
                machine, pid, program = rem.machine, rem.pid, rem.program
            else:
                pid, program = None, None       # (the bridge's, not the caller's: not said)
        return LocalChannel(ch, self.name), Caller(pid if pid is None or pid >= 0 else None, uid, gids, machine,
                                                   program, None, confined, bridged)

    def close(self):
        port, self.port = self.port, -1
        if port < 0:
            return
        # (registry/1's unregister: the name given back, then the port freed)
        try:
            c = LocalChannel(_check(lib().mynos_connectToPort(0), "registry"), "registry")
            try:
                m = _wire.Writer()
                m.string("registry/1")
                m.int(4)
                m.string(self.name)
                c.send(m.bytes())
                c.recv(5.0)
            finally:
                c.close()
        except Error:
            pass
        lib().mynos_freePort(port)


_TRACE_START, _TRACE_STOP, _TRACE_READ, _TRACE_INFO, _TRACE_FREE, _TRACE_MARK = 0, 1, 2, 3, 4, 5
_EVENT = 96


class LocalTransport(Transport):
    name = ""
    shares_memory = True        # (its channels send shared messages: a window's pixels)

    def trace(self, what, label=b""):
        """The kernel's recorder (native call 32, as Tracer): "start";
        "stop": (raw events, the clock's kHz, events lost), the recorder
        freed; "mark": a label in the recording, if one is on."""
        l = lib()
        l.mynos_trace.argtypes = [C.c_int, C.c_void_p, C.c_uint]
        if what == "start":
            n = l.mynos_trace(_TRACE_START, None, 0)
            if n == BUSY:
                raise Error("trace: the recorder is busy: another program is recording")
            _check(n, "trace")
            return None
        if what == "mark":
            b = label if isinstance(label, bytes) else label.encode()
            l.mynos_trace(_TRACE_MARK, C.c_char_p(b), len(b))
            return None
        l.mynos_trace(_TRACE_STOP, None, 0)
        parts, buf = [], C.create_string_buffer(512 * _EVENT)
        while True:
            n = l.mynos_trace(_TRACE_READ, buf, 512)
            if n <= 0:
                break
            parts.append(buf.raw[:n * _EVENT])
            if n < 512:
                break
        w = (C.c_uint * 10)()
        got = l.mynos_trace(_TRACE_INFO, w, 10)
        word = list(w)
        tsc0, tsc1 = word[3] + word[4] * 4294967296, word[6] + word[7] * 4294967296
        ticks = word[8] - word[5]
        measured = word[9] if got >= 0 else 0
        khz = measured if measured > 0 else ((tsc1 - tsc0) / (ticks * 10.0) if ticks > 0 else 1e6)
        l.mynos_trace(_TRACE_FREE, None, 0)
        return b"".join(parts), float(khz), word[2]

    def connect(self, service):
        port = lib().mynos_registryLookUp(service.encode())
        if port < 0:
            raise NotFound(service)
        try:
            return LocalChannel(_check(lib().mynos_connectToPort(port), service), service)
        except Closed:
            raise NotFound(service) from None

    def services(self):
        return sorted((n, o) for n, _, o in _registered())

    def processes(self):
        """(pid, ppid, name, threads, uid, privileges) of each live process."""
        out = []
        for p in sorted(_processes().values(), key=lambda p: p.pid):
            ident = _Identity()
            uid = ident.user if lib().mynos_user(0, p.pid, C.byref(ident)) >= 0 else None
            out.append((p.pid, p.ppid, p.name.decode(errors="replace"), p.threads, uid, p.privileges))
        return out

    def kill(self, pid):
        _check(lib().mynos_kill(pid), "kill %d" % pid)

    def listen(self, name, open=False):
        port = lib().mynos_registryRegister(name.encode())
        if port < 0:
            raise (Denied if port == DENY else Error)("%s: the name cannot be had (taken?)" % name)
        listener = LocalListener(name, port)
        if open:
            try:
                _check(lib().mynos_openPort(port, 1), name)
            except Error:
                listener.close()            # (the name given back)
                raise
        return listener
