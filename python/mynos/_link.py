"""The link to another machine's bridge: mynos-ipc/1, the connecting side
(doc/decisions/ipc-link.md; mynos-r0g0.2). It knows of frames, not of how the
bytes travel (mynos._ssh) nor of what the messages say (the core)."""

import collections
import os
import struct
import sys
import threading
import time

from ._errors import Closed, Denied, Error, Expired, Lost, NotFound
from ._transport import Channel

VERSION = b"mynos-ipc/1"
(HELLO, OPEN, MESSAGE, CLOSE, REFUSED, LIST, LISTED, CHALLENGE, PROOF, FROM, USER,
 CAN, PROOF_SSH, KNOWN) = range(14)
ABILITIES = b"known"
WHO = b"mynos-ipc-who/1"
MAX_FRAME = 64 << 20
_LAST = 1 << 29                       # our channels' numbers are below


def frame(kind, channel, payload=b""):
    return struct.pack(">IBI", 5 + len(payload), kind, channel) + payload


def error_of(machine, text):
    """The exception for a refusal: its first word is for programs."""
    kind = {"not_found": NotFound, "denied": Denied, "not_allowed": Denied, "read_only": Denied}
    return kind.get(text.split(":", 1)[0], Error)("%s: %s" % (machine, text))


class Link:
    """One connection. read(n): up to n bytes, b"" at the end; write(bytes): all of
    them; shut(): the connection ends, a read waiting too, and says why it did if it
    knows (a text). prove(message, abilities): the PROOF or PROOF_SSH frame's kind
    and payload, or None; asked once the other side's key is the one of `key` (None:
    whichever it is)."""

    def __init__(self, machine, read, write, shut, prove=None, key=None, timeout=30.0):
        self.machine, self._write, self._shut, self._prove, self._key = machine, write, shut, prove, key
        self._lock = threading.Condition()           # all that follows
        self._wlock = threading.Lock()               # one frame, or a few, at a time
        self._channels, self._lists, self._next = {}, {}, 1
        self.down = None                             # why, once it is
        self.known = None                            # our name there, "" none, None not said
        self.abilities = frozenset()
        self._hello = False
        threading.Thread(target=self._reader, args=(read,), name="mynos " + machine, daemon=True).start()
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
                self._write(data)
            except (OSError, ValueError) as e:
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

    # ---- receiving

    def _fall(self, why):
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

    def _frame(self, kind, channel, payload):
        if kind == CHALLENGE:
            # (not under the lock: a key's owner may be asked for a passphrase)
            if len(payload) == 64 and self._prove and self._key in (None, payload[32:]):
                proof = self._prove(WHO + payload, self.abilities)
                if proof:
                    self.write(frame(proof[0], 0, proof[1]))
            return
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
        self._messages, self._sent = collections.deque(), []
        self._ended, self._taken, self._refused, self._answers = False, None, None, 0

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
                    self._answers += 1
                    return self._messages.popleft()
                if not ready:
                    raise Expired("%s/%s: no answer in time" % (link.machine, self.service))
                if self._freed:
                    raise Closed("%s/%s: closed here" % (link.machine, self.service))
                if self._refused:
                    raise error_of(link.machine, self._refused)
                if link.down is not None:
                    raise Lost(str(link.down))
                # the service ended the channel: what it had not taken, and only
                # that, goes again on another one
                left = self._sent[self._taken:] if self._taken is not None else []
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
