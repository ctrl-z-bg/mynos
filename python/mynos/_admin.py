"""mynos.system (mynos-r0g0.3): the machine itself, from Python: its
processes, the services init supervises (start, stop, restart), its users
and groups, what each service wrote to its log. Thin over the services
that keep them (supervisor/1, users/1, svclog/1) and, for the processes,
the kernel's list (here only)."""

from ._errors import Error


class Process(tuple):
    """A live process: pid, ppid, name (the program's), threads, uid (its
    user, None if not known), privileges (the kernel's MYNOS_PRIV_* bits)."""
    __slots__ = ()
    _fields = ("pid", "ppid", "name", "threads", "uid", "privileges")
    pid = property(lambda s: s[0])
    ppid = property(lambda s: s[1])
    name = property(lambda s: s[2])
    threads = property(lambda s: s[3])
    uid = property(lambda s: s[4])
    privileges = property(lambda s: s[5])

    def __repr__(self):
        return "Process(%s)" % ", ".join("%s=%r" % kv for kv in zip(self._fields, self))


class Machine:
    """A machine's system (mynos.system here; mynos.connect(m).system there)."""

    def __init__(self, system):
        self._system = system

    def _svc(self, name):
        return self._system.service(name)

    # {1 Processes}

    def processes(self):
        """The live processes (the kernel's list: this machine only)."""
        tr = self._system.transport
        if not hasattr(tr, "processes"):
            raise Error("processes: this machine's only (the kernel's list), not %s's" % tr.name)
        return [Process(p) for p in tr.processes()]

    def kill(self, pid):
        """End a process, as killed: not init, nor one with privileges the
        caller lacks; another user's not (the kernel's rules). Here only."""
        tr = self._system.transport
        if not hasattr(tr, "kill"):
            raise Error("kill: this machine's only")
        tr.kill(pid)

    # {1 Services (init's, supervisor/1)}

    def services(self):
        """Every service init supervises: name, command line, package, pid
        (0: not running), state."""
        return self._svc("supervisor").list()

    def details(self):
        """Every service with what it needs and what needs it, whether it
        starts at boot, since when it runs, its restarts."""
        return self._svc("supervisor").details()

    def start(self, name):
        """Start a service, if it is not running: when it is ready."""
        return self._svc("supervisor").start(name)

    def stop(self, name):
        """End a service that is not essential, until started again."""
        return self._svc("supervisor").stop(name)

    def restart(self, name):
        """End a service and start it again, from its file as it is now."""
        return self._svc("supervisor").restart(name)

    # {1 Users (users/1)}

    def users(self):
        """Every user."""
        return self._svc("users").list()

    def groups(self):
        """Every group and its number."""
        return self._svc("users").groups()

    # {1 The services' log (svclog/1)}

    def log(self, service, n=0):
        """A service's last n lines (0: all that are kept), the oldest first."""
        return self._svc("svclog").lines(service, n)

    def logged(self):
        """The services that wrote something, this boot."""
        return self._svc("svclog").names()
