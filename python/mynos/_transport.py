"""What the core asks of a transport (agreed with step 2, mynos-r0g0.2).

A transport reaches the services of one machine: the kernel's own here
(mynos._local, the default), another machine's through ssh and ipcd
(mynos._ssh). It knows nothing of protocols: a message is the bytes the
wire format gives (mynos._wire), the same on every transport; describe,
the encoding and the methods are the core's.

One channel is used by one thread at a time (the core keeps one for each
thread and service: a request may wait long, a window's next event); a
transport has many channels open at once.

Exceptions (mynos._errors): NotFound, Denied, Expired, Lost, Closed.
Closed from send means the message was not delivered, and only then does
the core send it again, once, on a new channel; Closed or Lost from recv
after a send means it may have been done: the core says Lost and never
sends it again.
"""

class Caller(tuple):
    """Who is at the other end of a served channel, as the kernel (or, from
    another machine, ipcd) says it, not as the caller claims: pid, uid,
    gids, machine, program, user (the user's name: from another machine
    the bridge says a name, not a number), confined (in a fence: an
    agent's task), bridged (the call came through the IPC bridge, ipcd:
    from another machine, machine its name, None if the bridge could not
    say it). Local: bridged False and machine None. None or () where it is
    not known."""
    __slots__ = ()
    _fields = ("pid", "uid", "gids", "machine", "program", "user", "confined", "bridged")

    def __new__(cls, pid=None, uid=None, gids=(), machine=None, program=None, user=None,
                confined=False, bridged=False):
        return tuple.__new__(cls, (pid, uid, tuple(gids), machine, program, user, bool(confined),
                                   bool(bridged or machine is not None)))

    @property
    def local(self):
        """A caller of this machine's: not through the bridge."""
        return not self[7]

    pid = property(lambda s: s[0])
    uid = property(lambda s: s[1])
    gids = property(lambda s: s[2])
    machine = property(lambda s: s[3])
    program = property(lambda s: s[4])
    user = property(lambda s: s[5])
    confined = property(lambda s: s[6])
    bridged = property(lambda s: s[7])

    def __repr__(self):
        return "Caller(%s)" % ", ".join("%s=%r" % kv for kv in zip(self._fields, self))


class Channel:
    def send(self, data: bytes) -> None:
        """Send one whole message. Closed: not delivered."""
        raise NotImplementedError

    def recv(self, timeout: "float | None" = None) -> bytes:
        """The next whole message; timeout in seconds, None for ever.
        Expired; Closed when the other end is gone; Lost when the link fell."""
        raise NotImplementedError

    def close(self) -> None:
        """Free the channel; a recv waiting in another thread wakes (Closed)."""
        raise NotImplementedError


class Listener:
    over = False       # nobody will come any more, though who serves has not closed it (an offer refused)

    def accept(self) -> "tuple[Channel, Caller]":
        """The next client's channel, and who it is."""
        raise NotImplementedError

    def close(self) -> None:
        """No more clients; the name is free again."""
        raise NotImplementedError


class Transport:
    name = ""          # "" here; the other machine's name ("pi400") there

    def connect(self, service: str) -> Channel:
        """A channel to the service. NotFound, Denied, Lost."""
        raise NotImplementedError

    def services(self) -> "list[tuple[str, int | None]]":
        """The services one can name: (name, the pid of the process that
        registered it, or None). From another machine, those it exports."""
        raise NotImplementedError

    def listen(self, name: str, open: bool = False) -> Listener:
        """Offer a service of this name; open: other users find it too
        (name@user). NotFound/Denied when the name cannot be had."""
        raise NotImplementedError

    def close(self) -> None:
        """Close every channel and listener of this transport."""
