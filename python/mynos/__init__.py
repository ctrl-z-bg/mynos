"""mynos: MyNOS's services from Python, and Python's as MyNOS's
(mynos-r0g0, the RFC "MyNOS da Python").

    import mynos
    net = mynos.service("net")
    net.config()
    help(net.resolve)

    class Kv:
        "A table of strings."
        def get(self, key: str) -> str: ...
    mynos.serve("kv", Kv())

The module's functions are this machine's (the kernel's transport, made
at the first call: importing loads nothing heavy, and works on Linux);
mynos.connect(machine) gives another machine's, with the same functions.
"""

import threading as _threading

from ._errors import Error, RemoteError, ProtocolError, NotFound, Denied, Expired, Lost  # noqa: F401
from ._transport import Caller  # noqa: F401
from ._calls import caller, safe  # noqa: F401
from ._system import System, Service  # noqa: F401

__version__ = "0.1.0"

_here = None
_here_lock = _threading.Lock()


def here():
    """This machine's System (the kernel's transport)."""
    global _here
    if _here is None:
        with _here_lock:
            if _here is None:
                from ._local import LocalTransport
                _here = System(LocalTransport())
    return _here


def service(name, timeout=None):
    """The service called name ("net", "pi400/time"): each of its
    requests a method, as it describes them. timeout (seconds) bounds each
    call's wait for its reply; None, the default: for ever."""
    return here().service(name, timeout=timeout)


def services():
    """The services one can name here: (name, pid of who registered it)."""
    return here().services()


def serve(name, obj, protocol=None, open=False, to=None, workers=None, channels=None):
    """Offer obj's public methods as the service name, their annotations
    its protocol (by default "NAME/1"); open: other users find it too
    (name@user). Served by threads of this process until close() or its
    end, at most workers requests at once (16), the others waiting; at
    most channels open (256), past it the one idle longest closed. to:
    names of machines this one is paired with ("pi400"): the service is
    offered to those, as THIS-MACHINE/NAME there, once a person has said
    yes (ipc import THIS-MACHINE NAME)."""
    if to is not None:
        from ._ssh import ServedThere
        return ServedThere(name, obj, to, protocol=protocol, workers=workers)
    return here().serve(name, obj, protocol=protocol, open=open, to=to, workers=workers, channels=channels)


def trace(seconds=None):
    """Record what this machine's programs and services say to each other
    (the kernel's recorder; an administrator's has everybody's, another
    user's its own programs'): a context manager, the Recording within.

        with mynos.trace() as t:
            ...
        for c in t.calls(): print(c.client, "->", c.service, c.request, c.ms)
        t.save("/tmp/x.trace")                 # trace calls /tmp/x.trace

    trace.load(path) reads one back; trace.mark(label) labels this moment
    of a recording that is on. Another machine's: mynos.connect(m).trace()."""
    from ._trace import Recorder
    return Recorder(here(), seconds)


def window(title, width, height, resizable=False):
    """A window of the graphical session, its pixels Python's to draw
    (w.pixels, w.show(...)), its events (w.events()): a context manager.

        with mynos.window("Temperature", 400, 260) as w:
            w.fill(0x2266aa); w.show()
            for e in w.events():
                if e.kind == "close": break"""
    return here().window(title, width, height, resizable=resizable)


def clipboard(text=None):
    """The clipboard's text; given text, it is copied."""
    return here().clipboard(text)


def agent(tools=(), **how):
    """A language model with tools, in this program (mynos.ai.Agent): a
    tool that changes something is called only once a person said yes;
    a budget of tokens always.

        a = mynos.agent(tools=["net", "notes"], budget_tokens=20000)
        print(a.run("Is the network up? Keep a note of the address."))"""
    return here().ai.Agent(tools, **how)


def _load(path):
    from ._trace import load
    return load(path)


def _mark(label):
    here().transport.trace("mark", label)


trace.load = _load
trace.mark = _mark


def __getattr__(name):
    """mynos.system: this machine's processes, services, users and log
    (here().system), made at its first use."""
    if name == "system":
        return here().system
    if name == "media":
        return here().media
    if name == "ai":
        return here().ai
    raise AttributeError("module 'mynos' has no attribute %r" % name)


def connect(machine, host=None, port=None, user=None, key=None, options=(), timeout=30.0):
    """Another machine's services, as a System with these same functions,
    through ssh and its ipcd (mynos-r0g0.2): machine its name, as `ipc
    peers` says it there; host and port where ssh reaches it, if its
    announcements do not come; once paired (python3 -m mynos trust NAME)."""
    from ._ssh import SSHTransport      # (subprocess, tempfile: only here)
    return System(SSHTransport(machine, host=host, port=port, user=user, key=key, options=options, timeout=timeout))
