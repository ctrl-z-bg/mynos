"""The library's exceptions (mynos-r0g0, RFC "MyNOS da Python").

Every error the library raises is a mynos.Error. The transports
(mynos._local, the kernel's; mynos._ssh, another machine's) raise these
same ones; Closed is theirs alone, the core never lets a program see it.
"""


class Error(Exception):
    """Something the library could not do."""


class RemoteError(Error):
    """The service refused the request: its message."""

    def __init__(self, service, message):
        super().__init__("%s: %s" % (service, message))
        self.service = service
        self.message = message


class ProtocolError(Error):
    """A message that does not read as its shape says, or a service whose
    protocol is no longer the one described (restarted, another version)."""


class NotFound(Error, LookupError):
    """No service of that name (or not exported to this machine)."""


class Denied(Error, PermissionError):
    """Not allowed: the kernel, the service or the other machine said no."""


class Expired(Error, TimeoutError):
    """No reply in time."""


class Lost(Error, ConnectionError):
    """The request left, and its reply never came (the service ended, the
    link fell): it may have been done. Never sent again by the library."""


class Closed(Error):
    """A transport's: the channel's other end is gone. From Channel.send:
    the message was NOT delivered (the core may send it once more, on a new
    channel). From Channel.recv: the core turns it into Lost."""
