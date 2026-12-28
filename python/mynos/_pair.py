"""Pairing with a MyNOS (mynos-r0g0.2; doc/decisions/remote-ipc.md, "Names of
machines"): the two find each other by signed datagrams, a person compares the
code on the two screens, and only then each writes the other's key down. Here,
python3 -m mynos trust NAME; there, ipc trust THIS-MACHINE."""

import argparse
import base64
import hashlib
import hmac
import os
import re
import select
import socket
import struct
import sys
import tempfile
import threading
import time

from . import _ssh
from ._errors import Denied, Error, Expired

MAGIC, PORT, NAMESPACE = b"mynos-ipc-disc/1", 7419, "mynos-ipc-disc"
_NAME = re.compile(r"[A-Za-z0-9._-]{1,40}\Z")


def this_machine():
    name = re.sub(r"[^A-Za-z0-9._-]+", "-", socket.gethostname().split(".")[0]).strip("-")[:40]
    return name or "linux"


def group():
    """(name, secret), as MyNOS's /etc/ipc/group, or None"""
    try:
        with open(os.path.join(_ssh.config_dir(), "group"), encoding="utf-8") as f:
            for line in f:
                w = line.split("#", 1)[0].split()
                if len(w) == 2:
                    return w[0], w[1].encode()
    except FileNotFoundError:
        pass
    return None


BOUND = b"mynos-ipc-pair/1"
PATIENCE = 8.0


def bound(key, number):
    return hashlib.sha256(BOUND + key + number).digest()


def code(key, number, key2, number2):
    """what both screens show: from the two keys, the smaller first, and their numbers"""
    (k1, n1), (k2, n2) = sorted([(key, number), (key2, number2)])
    n = int.from_bytes(hashlib.sha256(BOUND + k1 + k2 + n1 + n2).digest()[:3], "big") % 1_000_000
    return "%03d %03d" % (n // 1000, n % 1000)


def fingerprint(key):
    """a key as MyNOS and ssh show it"""
    return "SHA256:" + base64.b64encode(hashlib.sha256(_ssh.blob(key)).digest()).decode().rstrip("=")


class Pairing:
    """One pairing, as packages/nettools/ipc_disc.ml's: each side first says a hash that binds
    it to its key and to a number made for this time (commit), and the number (reveal) only
    to who has bound itself, and says that it has our hash of now (a commit says the hash it
    answers): a datagram left from a pairing of before gets nothing. So nobody can choose
    their part after seeing the other's, and six digits are enough. Without I/O."""

    def __init__(self, who, key, number=None):
        self.who, self.key, self.number = who, key, number or os.urandom(32)
        self.theirs = self.their_number = self.before = self.ended = None
        self.where, self.answered, self.revealed = None, False, False
        self.past, self.news = [], True              # (the hashes another took the place of; something to say at once)

    def heard(self, h, now):
        if h.name != self.who or h.key == self.key or self.ended:
            return
        ours = bound(self.key, self.number)
        if h.kind == b"commit":
            if self.theirs == (h.key, h.hash):
                if h.number == ours and not self.answered:
                    self.answered = self.news = True
                return
            if h.hash in self.past:
                return
            if self.theirs and self.revealed:        # our number is out: who binds themselves now has seen it
                self.ended = "another pairing began under the name %s, or another machine uses it" % self.who
            else:
                if self.theirs:
                    self.past = [self.theirs[1]] + self.past[:15]
                self.theirs, self.their_number, self.where = (h.key, h.hash), None, h
                self.answered, self.news = h.number == ours, True
        elif h.kind == b"reveal" and self.theirs and self.theirs[0] == h.key and h.hash == ours:
            if bound(h.key, h.number) == self.theirs[1]:
                self.their_number = h.number
                if not self.answered:                # (it answers ours by this too)
                    self.answered = self.news = True
            else:
                self.ended = "the number of %s is not the one it was bound to: somebody may be in the middle" % self.who
        elif h.kind == b"pair" and self.theirs is None and self.before is None:
            self.before, self.where = (now, h.key), h

    def says(self):
        """what to send now, and again every two seconds, or at once when there is news:
        (kind, hash, number; a commit's: the hash it answers)"""
        self.news = False
        if self.ended:
            return []
        out = [(b"commit", bound(self.key, self.number), self.theirs[1] if self.theirs else b"")]
        if self.theirs and self.answered:
            self.revealed = True
            out.append((b"reveal", self.theirs[1], self.number))
        return out

    def state(self, now):
        """("ended", why), ("code", code, key), ("before", key): one that binds itself to nothing, of
        an older version or somebody who hides it, for whom there is no code; or None"""
        if self.ended:
            return "ended", self.ended
        if self.theirs and self.their_number and self.revealed:
            return "code", code(self.key, self.number, self.theirs[0], self.their_number), self.theirs[0]
        if self.theirs is None and self.before and now - self.before[0] > PATIENCE:
            return "before", self.before[1]
        return None


def datagrams(identity, name, kind=b"pair", hash=b"", number=b""):
    """this machine's, ready to send: signed by the key itself where that can be done (an
    ipcd of before knows no other), and as ssh-keygen signs"""
    g, s = group(), _ssh._string
    body = (s(MAGIC) + s(kind) + s(name.encode()) + struct.pack(">I", 22) + s(identity.public)
            + s(g[0].encode() if g else b"") + s(b"")
            + (s(hash) if kind in (b"commit", b"reveal") else b"") + (s(number) if kind in (b"commit", b"reveal") else b""))
    mac = s(hmac.new(g[1], body, hashlib.sha256).digest() if g else b"")
    signed = [identity.raw_signature(body), identity.ssh_signature(body, NAMESPACE)]
    out = [body + s(x) + mac for x in signed if x]
    if not out:
        raise Error("%s cannot be signed with: ssh-keygen -Y sign did not work" % identity.file)
    return out


class Heard:
    def __init__(self, name, key, kind=b"here", ssh_port=22, address=None, group="", hash=b"", number=b""):
        self.name, self.key, self.kind, self.ssh_port, self.address, self.group = name, key, kind, ssh_port, address, group
        self.hash, self.number = hash, number


def heard(data, address):
    """a datagram read; None if it is not one, or not signed by the key in it (looked at
    if the package cryptography is there: what counts is what a person compares, and
    later the host's key, which ssh checks)"""
    at = 0

    def string():
        nonlocal at
        n = int.from_bytes(data[at:at + 4], "big")
        if n > len(data) - at - 4 or len(data) - at < 4:
            raise ValueError
        at += 4 + n
        return data[at - n:at]
    try:
        magic, kind, name = string(), string(), string().decode("ascii")
        port, at = int.from_bytes(data[at:at + 4], "big"), at + 4
        key, g, _ = string(), string().decode("utf-8", "replace"), string()
        h = string() if kind in (b"commit", b"reveal") else b""
        n = string() if kind in (b"commit", b"reveal") else b""
        body = data[:at]
        signature, mac = string(), string()
    except ValueError:
        return None
    if (at != len(data) or magic != MAGIC or kind not in (b"here", b"pair", b"commit", b"reveal") or len(key) != 32
            or not _NAME.match(name) or (h and len(h) != 32) or (n and len(n) != 32) or (kind == b"reveal" and not (h and n)) or (kind == b"commit" and not h)):
        return None
    ours = group()
    if ours and g == ours[0] and not hmac.compare_digest(mac, hmac.new(ours[1], body, hashlib.sha256).digest()):
        return None
    try:
        from cryptography.exceptions import InvalidSignature
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
        s, wrapped = _ssh._string, None
        wrapped = b"SSHSIG" + s(NAMESPACE.encode()) + s(b"") + s(b"sha512") + s(hashlib.sha512(body).digest())
        for signed in body, wrapped:
            try:
                Ed25519PublicKey.from_public_bytes(key).verify(signature, signed)
                break
            except InvalidSignature:
                pass
        else:
            return None
    except ImportError:
        pass
    return Heard(name, key, kind, port, address, g, h, n)


class Session(threading.Thread):
    """The datagrams of one pairing, sent and heard until it is closed: the other side may
    need ours after we have its."""

    def __init__(self, name, identity, me, host=None, port=PORT, listen=PORT):
        super().__init__(daemon=True)
        self.pairing, self.identity, self.me, self.host, self.port = Pairing(name, identity.public), identity, me, host, port
        self.error, self.done, self.lock = None, threading.Event(), threading.Lock()
        self._made = {}
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            self.sock.bind(("", listen))
        except OSError as e:
            self.sock.close()
            raise Error("UDP port %d cannot be listened to: %s" % (listen, e)) from None
        self.start()

    def _datagrams(self, what):
        if what not in self._made:                   # (each asks ssh-keygen to sign)
            self._made[what] = datagrams(self.identity, self.me, *what)
        return self._made[what]

    def run(self):
        to, again = self.host, 0.0
        try:
            while not self.done.is_set():
                if to and time.monotonic() >= again:
                    again = time.monotonic() + 2
                    with self.lock:
                        says = self.pairing.says()
                    # (the plain asking last: one of before asks its person by it)
                    for what in says + ([(b"pair", b"", b"")] if says else []):
                        for d in self._datagrams(what):
                            self.sock.sendto(d, (to, self.port))
                if not select.select([self.sock], [], [], 0.2)[0]:
                    continue
                data, (address, _) = self.sock.recvfrom(4096)
                h = heard(data, self.host or address)
                if h is None or h.name != self.pairing.who or h.key == self.identity.public:
                    continue
                g = group()
                if h.group != (g[0] if g else ""):
                    raise Denied("%s is of the group %r: its name and secret go in %s" % (h.name, h.group, os.path.join(_ssh.config_dir(), "group"))
                                 if h.group else "%s is in no group, this machine is in %s" % (h.name, g[0]))
                with self.lock:
                    self.pairing.heard(h, time.monotonic())
                    if to is None or self.pairing.news:
                        to, again = to or address, 0.0
        except (Error, OSError) as e:
            self.error = e if isinstance(e, Error) else Error("%s: %s" % (to, e))

    def wait(self, seconds):
        end = time.monotonic() + seconds
        while True:
            with self.lock:
                s = self.pairing.state(time.monotonic())
            if self.error:
                raise self.error
            if s or time.monotonic() > end:
                return s
            time.sleep(0.1)

    def close(self):
        self.done.set()
        self.join(5)
        self.sock.close()


def remember(machine):
    """the machine written down, in place of nobody: another key for a name is a person's
    to take out"""
    for m in _ssh.machines():
        if m.name == machine.name and m.key != machine.key:
            raise Error("%s is there already, with another key: take its line out of %s first"
                        % (m.name, os.path.join(_ssh.config_dir(), "machines")))
    folder = _ssh.config_dir()
    os.makedirs(folder, mode=0o700, exist_ok=True)
    file = os.path.join(folder, "machines")
    try:
        with open(file, encoding="utf-8") as f:
            lines = [x for x in f.read().splitlines() if (_ssh.Machine.of_line(x) or machine).name != machine.name or x.lstrip().startswith("#")]
    except FileNotFoundError:
        lines = []
    fd, new = tempfile.mkstemp(dir=folder)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write("\n".join(lines + [machine.line()]) + "\n")
    os.replace(new, file)
    return file


def trust(argv=None, ask=input):
    p = argparse.ArgumentParser(prog="python3 -m mynos trust", description="Pair this user with a MyNOS: the same code on both screens, then yes.")
    p.add_argument("machine", help="its name (there: ipc peers says it)")
    p.add_argument("--host", help="its address, where its announcements do not come")
    p.add_argument("--ssh-port", type=int, help="its sshd's port, if not the one it says")
    p.add_argument("--key", help="this user's Ed25519 key (default: %s/id_ed25519, else ~/.ssh/id_ed25519)" % _ssh.config_dir())
    p.add_argument("--name", default=this_machine(), help="what this machine is called there (default: %(default)s)")
    p.add_argument("--port", type=int, default=PORT, help=argparse.SUPPRESS)
    a = p.parse_args(argv)
    for n in a.machine, a.name:
        if not _NAME.match(n):
            p.error("not a machine's name: %s" % n)
    identity = _ssh.Identity(a.key)
    print("Waiting for %s, two minutes at most. There, type: ipc trust %s" % (a.machine, a.name), flush=True)
    session = Session(a.machine, identity, a.name, host=a.host, port=a.port)
    try:
        s = session.wait(120.0)
        if s is None:
            raise Expired("%s did not answer. It must run ipcd on this network, and export something or be asked with --host ADDRESS; "
                          "there, type: ipc trust %s%s" % (a.machine, a.name, "" if identity.raw_signature(b"") else
                          ". (If its nettools is older than 1.24 it cannot hear this machine: pkg upgrade there, or here the "
                          "Python package cryptography, and a key with no passphrase)"))
        if s[0] == "ended":
            raise Denied("%s. Nothing is trusted; to try again, begin again on both" % s[1])
        key, h = s[-1], session.pairing.where        # (what is asked about now is what is trusted, whatever comes)
        if s[0] == "code":
            print("code: %s" % s[1], flush=True)
            question = "%s must show the same code. The same (yes/no)? " % a.machine
        else:
            print("%s has an older version of ipcd, or somebody makes it look so. Its six digits prove\n"
                  "nothing: do not look at them. Compare the two keys, whole:\n"
                  "  %s's:  %s\n    (there, ipc peers, the first line)\n"
                  "  this one's:  %s\n    (there, ipc trust %s says it, after \"key\")"
                  % (a.machine, a.machine, fingerprint(key), fingerprint(identity.public), a.name), flush=True)
            question = "Both the same (yes/no)? "
        try:
            answer = ask(question)
        except EOFError:
            answer = ""
        if session.pairing.ended:
            raise Denied("%s. Nothing is trusted; to try again, begin again on both" % session.pairing.ended)
        if answer.strip().lower() != "yes":
            print("not trusted")
            return 1
        port = a.ssh_port or h.ssh_port
        file = remember(_ssh.Machine(a.machine, key, h.address, port if port != 22 else None))
        print("%s trusted (%s)" % (a.machine, file), flush=True)
        if s[0] == "code":                           # (the other side may still be without our number)
            time.sleep(3)
    finally:
        session.close()
    if a.key:
        print("(its key is asked for with key=%r at each connect, or put in %s)" % (a.key, _ssh.config_dir()))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(trust(sys.argv[1:]))
    except Error as e:
        sys.exit("mynos trust: %s" % e)
