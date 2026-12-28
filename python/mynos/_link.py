"""The link to another machine's bridge: mynos-ipc/1, the connecting side
(doc/decisions/ipc-link.md; mynos-r0g0.2). It knows of frames, not of how the
bytes travel (mynos._ssh) nor of what the messages say (the core)."""

import collections
import os
import queue
import struct
import sys
import threading
import time

from ._errors import Closed, Error, Expired, Lost, refusal
from ._transport import Channel

VERSION = b"mynos-ipc/1"
(HELLO, OPEN, MESSAGE, CLOSE, REFUSED, LIST, LISTED, CHALLENGE, PROOF, FROM, USER,
 CAN, PROOF_SSH, KNOWN, OFFER, OFFERED, PING, PONG) = range(18)
ABILITIES = b"known ping"
WHO = b"mynos-ipc-who/1"
MAX_FRAME = 64 << 20
KEPT = 1 << 20                        # bytes with no answer yet that may be sent again
_LAST = REVERSE = 1 << 29             # our channels' numbers are below; the other side's, from here
LONGEST = 16 << 20                    # a message on those, and what waits on one
WAITING, CHANNELS = 16, 64           # messages that wait on one; how many of them
SILENCE, DEAD, STUCK = 15.0, 45.0, 30.0


def frame(kind, channel, payload=b""):
    return struct.pack(">IBI", 5 + len(payload), kind, channel) + payload


class Link:
    """One connection. read(n): up to n bytes, b"" at the end; write(bytes): all of
    them; shut(): the connection ends, a read waiting too, and says why it did if it
    knows (a text). prove(message, abilities): the PROOF or PROOF_SSH frame's kind
    and payload, or None. It is asked only if the challenge has the key known for that
    machine, `key`: with none known there is no proof, or a machine that we log in to
    could pass on to us the challenge of another, and be us there."""

    def __init__(self, machine, read, write, shut, prove=None, key=None, timeout=30.0, serving=None):
        self.machine, self._write, self._shut, self._prove, self._key = machine, write, shut, prove, key
        self._lock = threading.Condition()           # all that follows
        self._wlock = threading.Lock()               # one frame, or a few, at a time
        self._channels, self._lists, self._next = {}, {}, 1
        self._serving, self._served = serving, {}    # (who serves what the other side opens: _ssh)
        self._errands = queue.SimpleQueue()          # what the reader has others do: it never writes
        self._heard, self._writing, self._challenged = time.monotonic(), None, False
        self.down = None                             # why, once it is
        self.known = None                            # our name there, "" none, None not said
        self.abilities = frozenset()
        self._hello, self._why = False, None
        self._read_all = threading.Event()           # the reader has come to the end
        self._thread = threading.Thread(target=self._reader, args=(read,), name="mynos " + machine, daemon=True)
        self._thread.start()
        threading.Thread(target=self._errand_boy, name="mynos %s, errands" % machine, daemon=True).start()
        self.write(frame(HELLO, 0, VERSION) + frame(CAN, 0, ABILITIES))
        with self._lock:
            self._lock.wait_for(lambda: self._hello or self.down is not None, timeout)
            if self._hello and self.down is None:
                return
            why = self.down
        self.close()
        raise why if why is not None else Expired("%s: no answer from its bridge" % machine)

    # ---- sending

    def write(self, data):
        with self._wlock:
            try:
                # (in pieces: the watch looks whether the other side goes on taking them)
                for i in range(0, len(data), 65536):
                    self._writing = time.monotonic()
                    self._write(data[i:i + 65536] if len(data) > 65536 else data)
                self._writing = None
            except (OSError, ValueError) as e:
                # (what the other side said before it ended is worth more: the reader
                # comes to it)
                if threading.current_thread() is not self._thread:
                    self._read_all.wait(2)
                self._fall("the connection ended (%s)" % e)
                raise self.down from None

    def fresh(self):
        """a number for a channel or a list, never used before (under the lock)"""
        n = self._next
        if n >= _LAST:
            raise Error("%s: too many channels on one connection" % self.machine)
        self._next = n + 1
        return n

    def services(self, timeout=30.0):
        """what the other machine exports, as LISTED gives it"""
        with self._lock:
            n = self.fresh()
            self._lists[n] = None
        try:
            self.write(frame(LIST, n))
            with self._lock:
                self._lock.wait_for(lambda: self._lists[n] is not None or self.down is not None, timeout)
                if self._lists[n] is not None:
                    return self._lists[n]
                raise self.down if self.down is not None else Expired("%s: no list in time" % self.machine)
        finally:
            with self._lock:
                del self._lists[n]

    def close(self):
        self._fall("closed here")

    def ready(self, timeout=30.0):
        """the abilities, once they are all said (the challenge comes after them)"""
        with self._lock:
            self._lock.wait_for(lambda: self._challenged or self.down is not None, timeout)
            return self.abilities

    def wait_down(self):
        with self._lock:
            self._lock.wait_for(lambda: self.down is not None)

    def _errand_boy(self):
        """writes for the reader; and watches a side that says nothing (a machine that lost
        its power) or takes nothing"""
        pinged = 0.0
        while self.down is None:
            try:
                self._errands.get(timeout=2.0)()
                continue
            except queue.Empty:
                pass
            except Error:
                return
            if "ping" not in self.abilities:
                continue
            now, writing = time.monotonic(), self._writing
            if writing is not None and now - writing > STUCK:
                self._fall("it takes nothing any more")
            elif now - self._heard > DEAD:
                self._fall("nothing heard for %d s" % DEAD)
            elif now - self._heard > SILENCE and now - pinged > SILENCE / 2 and writing is None:
                pinged = now
                try:
                    self.write(frame(PING, 0))
                except Error:
                    return

    def _later(self, *a):
        self._errands.put(lambda: self.write(frame(*a)))

    # ---- receiving

    def _fall(self, why):
        with self._lock:
            self._why = why = self._why or why       # (the first reason is the reason)
        said = self._shut()
        with self._lock:
            if self.down is None:
                if isinstance(said, Error):
                    self.down = said
                else:
                    self.down = Lost("%s: %s" % (self.machine, said or why))
            self._lock.notify_all()

    def _reader(self, read):
        why = "the connection ended"
        try:
            buf = bytearray()
            while True:
                data = read(65536)
                if not data:
                    break
                self._heard = time.monotonic()
                buf += data
                at = 0
                while len(buf) - at >= 4:
                    n = int.from_bytes(buf[at:at + 4], "big")
                    if not 5 <= n <= MAX_FRAME:
                        raise Error("a malformed frame")
                    if len(buf) - at - 4 < n:
                        break
                    kind, channel = struct.unpack_from(">BI", buf, at + 4)
                    self._frame(kind, channel, bytes(buf[at + 9:at + 4 + n]))
                    at += 4 + n
                del buf[:at]
        except (OSError, ValueError, Error) as e:
            why = str(e) or why
        self._fall(why)
        self._read_all.set()

    def _frame(self, kind, channel, payload):
        if kind == CHALLENGE:
            with self._lock:
                self._challenged = True
                self._lock.notify_all()
            if len(payload) == 64 and self._prove and self._key is not None and self._key == payload[32:]:
                # (a key's owner may be asked for a passphrase)
                def answer():
                    proof = self._prove(WHO + payload, self.abilities)
                    if proof:
                        self.write(frame(proof[0], 0, proof[1]))
                self._errands.put(answer)
            return
        if kind == PING:
            return self._later(PONG, 0)
        if kind == OFFERED:
            if self._serving:
                text = payload.decode("utf-8", "replace")
                self._errands.put(lambda: self._serving.offered(self, *(text.split(" ", 2) + ["", ""])[:3]))
            return
        if channel >= REVERSE:
            return self._incoming(kind, channel, payload)
        with self._lock:
            c = self._channels.get(channel)
            if kind == HELLO:
                if payload != VERSION:
                    raise Error("its bridge speaks %s, this library %s" % (payload.decode("utf-8", "replace"), VERSION.decode()))
                self._hello = True
            elif kind == CAN:
                self.abilities = frozenset(payload.decode("utf-8", "replace").split())
            elif kind == KNOWN:
                self.known = payload.decode("utf-8", "replace")
            elif kind == MESSAGE and c:
                c._messages.append(payload)
                c._answered()
            elif kind == CLOSE and c:
                c._ended = True
                c._taken = int.from_bytes(payload, "big") if len(payload) == 4 else None
            elif kind == REFUSED and channel == 0:
                raise Error(payload.decode("utf-8", "replace"))
            elif kind == REFUSED and c:
                c._refused = payload.decode("utf-8", "replace")
            elif kind == LISTED and channel in self._lists:
                self._lists[channel] = payload
            self._lock.notify_all()


    def _incoming(self, kind, n, payload):
        """a frame on a channel that the other side opened, to a service offered here"""
        with self._lock:
            c = self._served.get(n)
            if kind == OPEN:
                name = payload.decode("utf-8", "replace")
                if not self._serving or not self._serving.has(name):
                    self._later(REFUSED, n, ("not_found: %s is not offered here now" % name).encode())
                elif len(self._served) >= CHANNELS:
                    self._later(REFUSED, n, ("busy: %d calls to this program wait already" % CHANNELS).encode())
                else:
                    self._served[n] = ServedChannel(self, n, name)
            elif c is None:
                pass
            elif kind == FROM:
                pid, _, program = payload.decode("utf-8", "replace").partition(" ")
                c.pid, c.program = int(pid) if pid.lstrip("-").isdigit() else None, program or None
            elif kind == USER:
                c.user = payload.decode("utf-8", "replace").split(" ")[0] or None
            elif kind == CLOSE:
                c._ended = True                      # (what it had sent is served all the same)
                del self._served[n]
            elif kind == MESSAGE:
                if len(c._waiting) >= WAITING or sum(map(len, c._waiting)) + len(payload) > LONGEST:
                    # its service does not take them: no more is kept
                    c._waiting.clear()
                    c._ended = True
                    del self._served[n]
                    self._later(CLOSE, n, struct.pack(">I", c._taken))
                else:
                    c._waiting.append(payload)
                    if not c._given:                 # (who calls was said before the first message)
                        c._given = True
                        self._serving.accept(c)
            self._lock.notify_all()


class ServedChannel(Channel):
    """A channel that a program of the other machine opened to a service offered here."""

    def __init__(self, link, n, service):
        self._link, self._n, self.service = link, n, service
        self.pid = self.program = self.user = None
        self._waiting, self._taken, self._ended, self._freed, self._given = collections.deque(), 0, False, False, False

    def recv(self, timeout=None):
        link = self._link
        with link._lock:
            if not link._lock.wait_for(lambda: self._waiting or self._ended or self._freed or link.down is not None, timeout):
                raise Expired("%s: no request in time" % self.service)
            if self._freed or not self._waiting:
                raise Closed("%s: its client is gone" % self.service)
            self._taken += 1                         # (counted before it is given: too many is safe, too few is not)
            return self._waiting.popleft()

    def send(self, data):
        with self._link._lock:
            if self._ended or self._freed or self._link.down is not None:
                raise Closed("%s: its client is gone" % self.service)
        if len(data) > LONGEST:
            why = b"invalid: an answer of %d bytes: %d at most from another machine" % (len(data), LONGEST)
            data = b"\2" + bytes([len(why) * 2 & 127 | 128, len(why) * 2 >> 7]) + why      # (the wire's Error string)
        try:
            self._link.write(frame(MESSAGE, self._n, data))
        except Lost as e:
            raise Closed(str(e)) from None

    def close(self):
        link = self._link
        with link._lock:
            if self._freed:
                return
            self._freed = True
            tell = not self._ended and link.down is None
            link._served.pop(self._n, None)
            link._lock.notify_all()
        if tell:
            try:
                link.write(frame(CLOSE, self._n, struct.pack(">I", self._taken)))
            except Error:
                pass


class LinkChannel(Channel):
    """A channel to a service there. It opens with its first message, in one write:
    a call costs one journey there and one back."""

    def __init__(self, link, service, program=None, user=None):
        self._link, self.service = link, service
        self._who = (program or "%d %s" % (os.getpid(), os.path.basename(sys.argv[0] or "python") or "python"), user)
        self._n = None
        self._freed = False
        self._again = 3
        self._begin()

    def _begin(self):
        # (_sent: what may have to go again, from the message number _first on)
        self._messages, self._sent, self._first = collections.deque(), collections.deque(), 0
        self._ended, self._taken, self._refused = False, None, None

    def _answered(self):
        """an answer came (under the lock): all that was sent before it counts as taken,
        and is not kept. If it was not (two sent at once), the doubt falls on "it may
        have been done", never on doing it twice"""
        self._first += len(self._sent)
        self._sent.clear()

    def _left(self):
        """what the other side says it did not take, to be sent again"""
        n = None if self._taken is None else self._taken - self._first
        if n is None or n < 0:                       # not said, or among those not kept
            return []
        return list(self._sent)[n:]

    def send(self, data):
        link, data, head = self._link, bytes(data), b""
        with link._lock:
            if self._freed or self._ended or self._refused or link.down is not None:
                raise Closed("%s/%s: the channel is closed" % (link.machine, self.service))
            if self._n is None:
                self._n = link.fresh()
                link._channels[self._n] = self
                head = frame(OPEN, self._n, self.service.encode()) + frame(FROM, self._n, self._who[0].encode())
                if self._who[1]:
                    head += frame(USER, self._n, self._who[1].encode())
            self._sent.append(data)
            while len(self._sent) > 1 and (len(self._sent) > 64 or sum(map(len, self._sent)) > KEPT):
                self._sent.popleft()                 # (a service that never answers)
                self._first += 1
            n = self._n
        link.write(head + frame(MESSAGE, n, data))       # (Lost: it may have left)

    def recv(self, timeout=None):
        link, end = self._link, None if timeout is None else time.monotonic() + timeout
        while True:
            with link._lock:
                ready = link._lock.wait_for(
                    lambda: self._messages or self._ended or self._refused or self._freed or link.down is not None,
                    None if end is None else max(0.0, end - time.monotonic()))
                if self._messages:
                    return self._messages.popleft()
                if not ready:
                    raise Expired("%s/%s: no answer in time" % (link.machine, self.service))
                if self._freed:
                    raise Closed("%s/%s: closed here" % (link.machine, self.service))
                if self._refused:
                    raise refusal("%s/%s" % (link.machine, self.service), self._refused)
                if link.down is not None:
                    raise Lost(str(link.down))
                # the service ended the channel: what it had not taken, and only
                # that, goes again on another one
                left = self._left()
                if not left or self._again == 0:
                    raise Closed("%s/%s: the service closed the channel" % (link.machine, self.service))
                self._again -= 1
                link._channels.pop(self._n, None)
                self._n = None
                self._begin()
            for m in left:
                self.send(m)

    def close(self):
        link = self._link
        with link._lock:
            if self._freed:
                return
            self._freed = True
            n, tell = self._n, self._n is not None and not self._ended and link.down is None
            link._channels.pop(n, None)
            link._lock.notify_all()
        if tell:
            try:
                link.write(frame(CLOSE, n))
            except Error:
                pass
