"""A transport in memory, for the core's tests on any machine: channels are
pairs of queues, a listener a queue of channels. Faults can be asked for:
the next send refused (Closed, not delivered), the reply lost (Closed from
recv)."""
import queue
import threading

from mynos._errors import Closed, Error, Expired, NotFound
from mynos._transport import Caller, Channel, Listener, Transport

_GONE = object()


class LoopChannel(Channel):
    def __init__(self, inbox, outbox, transport, name):
        self.inbox, self.outbox, self.t, self.name, self.closed = inbox, outbox, transport, name, False
        self.peer = None

    def send(self, data):
        if self.closed or (self.peer is not None and self.peer.closed):
            raise Closed(self.name)
        f = self.t.faults
        if f.get("refuse", 0) > 0 and self.name != "-server":
            f["refuse"] -= 1
            raise Closed(self.name)
        self.t.sent.append((self.name, bytes(data)))
        self.outbox.put(bytes(data))

    def recv(self, timeout=None):
        if self.closed:
            raise Closed(self.name)
        try:
            m = self.inbox.get(timeout=timeout)
        except queue.Empty:
            raise Expired(self.name) from None
        if m is _GONE:
            raise Closed(self.name)
        if self.t.faults.get("lose", 0) > 0 and self.name != "-server":
            self.t.faults["lose"] -= 1
            raise Closed(self.name)
        return m

    def close(self):
        if not self.closed:
            self.closed = True
            if self.peer is not None:
                self.peer.inbox.put(_GONE)


class LoopListener(Listener):
    def __init__(self, t, name):
        self.t, self.name, self.q = t, name, queue.Queue()

    def accept(self):
        c = self.q.get()
        if c is _GONE:
            raise Closed(self.name)
        if self.t.faults.get("accept", 0) > 0:      # (a client gone at the wrong moment)
            self.t.faults["accept"] -= 1
            c.close()
            raise Error("accept: the client is gone")
        return c, Caller(pid=42, uid=1000, gids=(1000,), program="test")

    def close(self):
        self.t.listeners.pop(self.name, None)
        self.q.put(_GONE)


class LoopTransport(Transport):
    name = ""

    def __init__(self):
        self.listeners, self.faults, self.sent, self.connects = {}, {}, [], 0
        self.lock = threading.Lock()

    def connect(self, service):
        l = self.listeners.get(service)
        if l is None:
            raise NotFound(service)
        self.connects += 1
        a, b = queue.Queue(), queue.Queue()
        client = LoopChannel(a, b, self, service)
        server = LoopChannel(b, a, self, "-server")
        client.peer, server.peer = server, client
        l.q.put(server)
        return client

    def services(self):
        return sorted((n, 1) for n in self.listeners)

    def listen(self, name, open=False):
        if name in self.listeners:
            raise NotFound("%s: taken" % name)
        l = self.listeners[name] = LoopListener(self, name)
        return l
