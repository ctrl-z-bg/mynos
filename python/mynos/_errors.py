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


# (a refusal's first word, for programs: ipcd's, and the registry's own)
_KINDS = {"not_found": "NotFound", "denied": "Denied", "not_allowed": "Denied", "read_only": "Denied",
          "lost": "Lost"}      # (lost: the bridge, the other machine not connected)


def refusal(service, message):
    """The exception for a service's error message: NotFound, Denied or Lost
    when its first word says so (not_found, denied, not_allowed, read_only;
    lost: ipcd, the other machine not connected), else RemoteError."""
    kind = _KINDS.get(message.split(":", 1)[0].split(" ", 1)[0])
    if kind is None:
        return RemoteError(service, message)
    e = globals()[kind]("%s: %s" % (service, message))
    e.service, e.message = service, message
    return e


class Closed(Error):
    """A transport's: the channel's other end is gone. From Channel.send:
    the message was NOT delivered (the core may send it once more, on a new
    channel). From Channel.recv: the core turns it into Lost."""
