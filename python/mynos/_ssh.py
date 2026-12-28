"""Another machine's services, through the user's own ssh (mynos-r0g0.2;
doc/decisions/ipc-link.md). The login, the cipher and the host's key are ssh's; what
may be called is decided there, by that MyNOS.

The machines this user has paired with are in ~/.config/mynos/machines, a line each,
as MyNOS's /etc/ipc/peers: NAME ssh-ed25519 KEY ADDRESS [PORT]."""

import base64
import os
import queue
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time

from . import _link
from ._errors import Closed, Denied, Error, Lost, NotFound
from ._transport import Caller, Listener, Transport

ALG = "ssh-ed25519"


def config_dir():
    return os.environ.get("MYNOS_CONFIG") or os.path.join(
        os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config"), "mynos")


class Machine:
    """A line of the machines file."""

    def __init__(self, name, key, host=None, port=None):
        self.name, self.key, self.host, self.port = name, key, host, port

    @classmethod
    def of_line(cls, line):
        w = line.split("#", 1)[0].split()
        if len(w) < 3 or w[1] != ALG:
            return None
        return cls(w[0], public(w[2]), w[3] if len(w) > 3 else None, int(w[4]) if len(w) > 4 else None)

    def line(self):
        return " ".join([self.name, ALG, base64.b64encode(blob(self.key)).decode()]
                        + [str(x) for x in (self.host, self.port if self.host else None) if x])


def machines():
    try:
        with open(os.path.join(config_dir(), "machines"), encoding="utf-8") as f:
            return [m for m in map(Machine.of_line, f) if m]
    except FileNotFoundError:
        return []


# ---- keys (OpenSSH's: strings with their length before)

def _string(b):
    return struct.pack(">I", len(b)) + b


def _strings(b):
    out = []
    while b:
        n = int.from_bytes(b[:4], "big")
        out.append(b[4:4 + n])
        b = b[4 + n:]
    return out


def blob(key):
    return _string(ALG.encode()) + _string(key)


def public(text):
    """the 32 bytes of a public key, from its base64"""
    try:
        alg, key = _strings(base64.b64decode(text))
    except ValueError:
        alg, key = b"", b""
    if alg != ALG.encode() or len(key) != 32:
        raise Error("not an Ed25519 key: %s" % text)
    return key


class Identity:
    """This user's key: a file, its public half beside it. Never read here if ssh-keygen
    can sign with it (it may be in an agent, or ask for its passphrase)."""

    def __init__(self, file=None):
        own = os.path.join(config_dir(), "id_ed25519")
        self.file = os.path.expanduser(file) if file else own if os.path.exists(own + ".pub") else os.path.expanduser("~/.ssh/id_ed25519")
        try:
            with open(self.file + ".pub", encoding="utf-8") as f:
                alg, text = f.read().split()[:2]
        except (OSError, ValueError):
            raise NotFound("no key %s.pub: make one with ssh-keygen -t ed25519" % self.file) from None
        if alg != ALG:
            raise Error("%s: MyNOS takes Ed25519 keys only" % self.file)
        self.public = public(text)

    def ssh_signature(self, message, namespace):
        """the 64 bytes in what ssh-keygen -Y sign makes, or None"""
        keygen = shutil.which("ssh-keygen")
        if not keygen:
            return None
        r = subprocess.run([keygen, "-Y", "sign", "-n", namespace, "-f", self.file],
                           input=message, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if r.returncode:
            return None
        text = r.stdout.decode("ascii", "replace").split("-----")
        try:
            # SSHSIG, a version, then: key, namespace, reserved, hash, signature
            signature = _strings(base64.b64decode(text[2])[10:])[4]
            return _strings(signature)[1]
        except (IndexError, ValueError):
            return None

    def raw_signature(self, message):
        """the key's own, by the package cryptography; None without it"""
        try:
            from cryptography.hazmat.primitives.serialization import load_ssh_private_key
        except ImportError:
            return None
        try:
            with open(self.file, "rb") as f:
                return load_ssh_private_key(f.read(), None).sign(message)
        except (OSError, ValueError, TypeError):
            return None

    def prove(self, message, abilities):
        if "sshsig" in abilities:
            s = self.ssh_signature(message, "mynos-ipc-who")
            if s:
                return _link.PROOF_SSH, self.public + s
        s = self.raw_signature(message)
        return (_link.PROOF, self.public + s) if s else None


class Pipe:
    """ssh -W as a stream of bytes."""

    def __init__(self, argv, machine):
        self.machine, self._lock = machine, threading.Lock()
        self._errors = tempfile.TemporaryFile()
        self._p = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self._errors, bufsize=0,
                                   start_new_session=False)

    def read(self, n):
        return self._p.stdout.read(n)

    def write(self, data):
        view = memoryview(data)
        while view:
            view = view[self._p.stdin.write(view):]

    def shut(self):
        """ssh ended; what it said, as an exception if it is about who may enter"""
        with self._lock:
            if self._errors is None:
                return None
            try:
                self._p.wait(0.5)
            except subprocess.TimeoutExpired:
                self._p.terminate()
                try:
                    self._p.wait(2)
                except subprocess.TimeoutExpired:
                    self._p.kill()
                    self._p.wait()
            self._errors.seek(0)
            said = " ".join(self._errors.read().decode("utf-8", "replace").split())
            self._errors.close()
            self._errors = None
        if "Permission denied" in said:
            return Denied("%s does not let this key in. If it does not know this machine yet: python3 -m mynos trust %s" % (self.machine, self.machine))
        if "Host key verification failed" in said or "HOST IDENTIFICATION HAS CHANGED" in said:
            return Denied("%s: the machine at its address has not the key it is known by" % self.machine)
        return said or None


class Offer(Listener):
    """A service of this program's offered to the other machine: accept() goes on through a
    link that fell and came back."""

    def __init__(self, transport, name):
        self._transport, self.name, self.state = transport, name, None
        self._queue = queue.SimpleQueue()

    def accept(self):
        x = self._queue.get()
        if isinstance(x, Exception):
            self._queue.put(x)
            raise x
        return x, Caller(pid=x.pid, machine=self._transport.name, program=x.program, user=x.user)

    def close(self):
        self._transport._withdraw(self, Closed("%s: closed here" % self.name))


class Offers:
    """All that a transport offers, for its link (Link's `serving`)."""

    def __init__(self, transport):
        self._transport, self.all, self.lock = transport, {}, threading.Lock()

    def has(self, name):
        return name in self.all

    def accept(self, channel):
        o = self.all.get(channel.service)
        if o:
            o._queue.put(channel)

    def offered(self, link, name, state, why):
        """what the other machine says of a name"""
        o, there = self.all.get(name), self._transport.name
        if o is None or o.state == (state, why):
            return
        first, o.state = o.state is None, (state, why)
        me = link.known or "THIS-MACHINE"
        if state == "no":
            self._transport._withdraw(o, Denied("%s does not take it: %s" % (there, why)))
        elif state == "waits":
            say(name, "%s knows of it, and waits for a yes. There: %s" % (there, why or "ipc import %s %s" % (me, name)))
        elif state == "yes" and not first:
            say(name, "%s has it, as %s/%s" % (there, me, name))


def say(name, text):
    print("mynos.serve %s: %s" % (name, text), file=sys.stderr, flush=True)


class SSHTransport(Transport):
    """The services of a machine. The connection is made at the first need, and made
    again after it fell, for the next call only."""

    def __init__(self, machine, host=None, port=None, user=None, key=None, ssh="ssh", options=(), timeout=30.0):
        self.name, self._timeout = machine, timeout
        self._lock, self._link, self._closed = threading.Lock(), None, False
        self._offers, self._keeper, self._wake = Offers(self), None, threading.Event()
        known = next((m for m in machines() if m.name == machine), None)
        if known is None and user is None:
            raise NotFound("%s is not among this user's machines: python3 -m mynos trust %s" % (machine, machine))
        self._key = known.key if known else None
        host = host or (known.host if known else None) or machine
        port = port or (known.port if known else None)
        argv = [ssh, "-T", "-o", "ConnectTimeout=%d" % max(1, int(timeout)), "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
                "-o", "ClearAllForwardings=no", "-W", "127.0.0.1:7419", "-l", user or "ipc"]
        if user is None:
            self._identity = Identity(key)
            # (the host's key is the one of the pairing, not ~/.ssh/known_hosts's)
            self._known_hosts = tempfile.NamedTemporaryFile("w", prefix="mynos-", suffix=".known")
            self._known_hosts.write("mynos-%s %s %s\n" % (machine, ALG, base64.b64encode(blob(known.key)).decode()))
            self._known_hosts.flush()
            argv += ["-i", self._identity.file, "-o", "IdentitiesOnly=yes", "-o", "HostKeyAlias=mynos-" + machine,
                     "-o", "UserKnownHostsFile=" + self._known_hosts.name, "-o", "GlobalKnownHostsFile=/dev/null",
                     "-o", "StrictHostKeyChecking=yes", "-o", "PreferredAuthentications=publickey", "-o", "ControlPath=none"]
        else:
            # a login of the person's own there: a link that is nobody's machine's
            # until it proves a key that is known there
            try:
                self._identity = Identity(key)
            except Error:
                self._identity = None
            if key:
                argv += ["-i", os.path.expanduser(key)]
        if port:
            argv += ["-p", str(port)]
        self._argv = argv + list(options) + ["--", host]

    def link(self):
        with self._lock:
            if self._closed:
                raise Lost("%s: closed here" % self.name)
            if self._link is None or self._link.down is not None:
                try:
                    pipe = Pipe(self._argv, self.name)
                except FileNotFoundError:
                    raise NotFound("no ssh on this machine") from None
                self._link = _link.Link(self.name, pipe.read, pipe.write, pipe.shut, key=self._key,
                                        prove=self._identity.prove if self._identity else None, timeout=self._timeout, serving=self._offers)
            return self._link

    def connect(self, service):
        return _link.LinkChannel(self.link(), service)

    def services(self):
        from . import _wire
        shape = ("list", ("tuple", [("string",), ("string",), ("string",)]))
        return [(s[0], None) for s in _wire.decode(shape, self.link().services())]

    # ---- offering (doc/decisions/ipc-link.md, 8)

    def listen(self, name, open=False):
        """Offer a service to that machine, which calls it once a person has said yes there. The
        link is kept, and made again by itself when it falls."""
        if not name or not all(c.isascii() and (c.isalnum() or c in "-_.") for c in name):
            raise Error("%r: a service offered to another machine has letters, digits, - _ and . in its name" % name)
        o = Offer(self, name)
        with self._offers.lock:
            if name in self._offers.all:
                raise Denied("%s is offered to %s by this program already" % (name, self.name))
            self._offers.all = {**self._offers.all, name: o}
            if self._keeper is None:
                self._keeper = threading.Thread(target=self._keep, name="mynos offers to " + self.name, daemon=True)
                self._keeper.start()
                return o
        self._say_offers()
        return o

    def _withdraw(self, o, why):
        with self._offers.lock:
            if self._offers.all.get(o.name) is o:
                self._offers.all = {n: x for n, x in self._offers.all.items() if x is not o}
        # (who serves goes on through any error but Closed: why it ends is said here)
        if not isinstance(why, Closed):
            say(o.name, str(why))
        o.over = True
        o._queue.put(Closed(str(why)))
        self._say_offers()

    def _say_offers(self):
        link = self._link
        if link is not None and link.down is None and "offers" in link.abilities:
            try:
                link.write(_link.frame(_link.OFFER, 0, " ".join(self._offers.all).encode()))
            except Error:
                pass

    def _keep(self):
        """the link kept for as long as something is offered"""
        wait = 1.0
        while True:
            with self._offers.lock:
                if self._closed or not self._offers.all:
                    self._keeper = None
                    return
            since = time.monotonic()
            try:
                link = self.link()
                if "offers" not in link.ready() and link.down is None:
                    raise Denied("%s does not take services from another machine: its nettools is of before" % self.name)
                self._say_offers()
                link.wait_down()
                why = link.down
            except (Denied, NotFound) as e:              # it may not come in: no use in asking again
                for o in list(self._offers.all.values()):
                    self._withdraw(o, e)
                continue
            except Error as e:
                why = e
            if isinstance(why, Denied) or self._closed:
                continue
            if time.monotonic() - since > 60:
                wait = 1.0
            for o in list(self._offers.all.values()):
                if o.state != "lost":
                    o.state = "lost"
                    say(o.name, "%s; trying again" % why)
            self._wake.wait(wait)
            wait = min(30.0, wait * 2)

    def close(self):
        for o in list(self._offers.all.values()):
            o.close()
        with self._lock:
            self._closed, link = True, self._link
        self._wake.set()
        if link is not None:
            link.close()


class ServedThere:
    """What serve(..., to=[...]) gives: one object served on several machines."""

    def __init__(self, name, obj, machines, protocol=None, workers=None, **ssh):
        from ._serve import WORKERS, Served
        self.name, self._transports, self._served = name, [], []
        try:
            for m in [machines] if isinstance(machines, str) else list(machines):
                t = m.transport if hasattr(m, "transport") else SSHTransport(m, **ssh)
                if not hasattr(m, "transport"):
                    self._transports.append(t)
                self._served.append(Served(t, name, obj, protocol=protocol, workers=workers or WORKERS))
        except BaseException:
            self.close()
            raise

    def close(self):
        for x in self._served + self._transports:
            x.close()

    def wait(self):
        """until none of the machines is served any more"""
        for s in self._served:
            s.thread.join()
