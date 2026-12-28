"""Pairing with a MyNOS (mynos-r0g0.2; doc/decisions/remote-ipc.md, "Names of
machines"): the two find each other by signed datagrams, a person compares the
code on the two screens, and only then each writes the other's key down. Here,
python3 -m mynos trust NAME; there, ipc trust THIS-MACHINE."""

import argparse
import hashlib
import hmac
import os
import re
import select
import socket
import struct
import sys
import tempfile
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


def code(a, b):
    """what both screens show"""
    n = int.from_bytes(hashlib.sha256(min(a, b) + max(a, b)).digest()[:3], "big") % 1_000_000
    return "%03d %03d" % (n // 1000, n % 1000)


def datagrams(identity, name, kind=b"pair"):
    """this machine's, ready to send: signed by the key itself where that can be done (an
    ipcd of before knows no other), and as ssh-keygen signs"""
    g, s = group(), _ssh._string
    body = (s(MAGIC) + s(kind) + s(name.encode()) + struct.pack(">I", 22) + s(identity.public)
            + s(g[0].encode() if g else b"") + s(b""))
    mac = s(hmac.new(g[1], body, hashlib.sha256).digest() if g else b"")
    signed = [identity.raw_signature(body), identity.ssh_signature(body, NAMESPACE)]
    out = [body + s(x) + mac for x in signed if x]
    if not out:
        raise Error("%s cannot be signed with: ssh-keygen -Y sign did not work" % identity.file)
    return out


class Heard:
    def __init__(self, name, key, ssh_port, address, group):
        self.name, self.key, self.ssh_port, self.address, self.group = name, key, ssh_port, address, group


def heard(data, address):
    """a datagram read; None if it is not one, or not signed by the key in it (looked at
    if the package cryptography is there: what counts is the code, and later the
    host's key, which ssh checks)"""
    try:
        at, parts = 0, []
        for i in range(9):
            if i == 3:
                parts.append(int.from_bytes(data[at:at + 4], "big"))
                at += 4
            else:
                n = int.from_bytes(data[at:at + 4], "big")
                if n > len(data) - at - 4:
                    return None
                parts.append(data[at + 4:at + 4 + n])
                at += 4 + n
            if i == 6:
                body = data[:at]
        magic, kind, name, port, key, g, _, signature, mac = parts
        name = name.decode("ascii")
    except (ValueError, IndexError):
        return None
    if at != len(data) or magic != MAGIC or kind not in (b"here", b"pair") or len(key) != 32 or not _NAME.match(name):
        return None
    ours = group()
    if ours and g.decode("utf-8", "replace") == ours[0] and not hmac.compare_digest(mac, hmac.new(ours[1], body, hashlib.sha256).digest()):
        return None
    try:
        from cryptography.exceptions import InvalidSignature
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
        try:
            Ed25519PublicKey.from_public_bytes(key).verify(signature, body)
        except InvalidSignature:
            return None
    except ImportError:
        pass
    return Heard(name, key, port, address, g.decode("utf-8", "replace"))


def find(name, identity, me, host=None, port=PORT, listen=PORT, seconds=60.0, say=lambda text: None):
    """The machine of that name: heard announcing itself, or asked at [host]."""
    ours = datagrams(identity, me)
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    with sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            sock.bind(("", listen))
        except OSError as e:
            raise Error("UDP port %d cannot be listened to: %s" % (listen, e)) from None
        end, ask = time.monotonic() + seconds, 0.0
        while time.monotonic() < end:
            if host and time.monotonic() >= ask:
                ask = time.monotonic() + 3
                try:
                    for d in ours:
                        sock.sendto(d, (host, port))
                except OSError as e:
                    raise Error("%s: %s" % (host, e)) from None
                say("asked %s" % host)
            if not select.select([sock], [], [], 0.5)[0]:
                continue
            data, (address, _) = sock.recvfrom(4096)
            h = heard(data, host or address)
            if h is None or h.key == identity.public or h.name != name:
                continue
            g = group()
            if h.group != (g[0] if g else ""):
                raise Denied("%s is of the group %r: its name and secret go in %s" % (name, h.group, os.path.join(_ssh.config_dir(), "group"))
                             if h.group else "%s is in no group, this machine is in %s" % (name, g[0]))
            if not host:                              # so that it hears of us too
                for d in ours:
                    sock.sendto(d, (address, port))
            return h
    raise Expired("%s was not heard in %d s. It must run ipcd on this network, and export something or be asked with --host ADDRESS; "
                  "there, type: ipc trust %s" % (name, seconds, me))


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
    print("Looking for %s. There, type: ipc trust %s" % (a.machine, a.name), flush=True)
    h = find(a.machine, identity, a.name, host=a.host, port=a.port)
    print("%s, at %s\ncode: %s" % (h.name, h.address, code(identity.public, h.key)), flush=True)
    try:
        answer = ask("%s must show the same code. The same (yes/no)? " % h.name)
    except EOFError:
        answer = ""
    if answer.strip().lower() != "yes":
        print("not trusted")
        return 1
    port = a.ssh_port or h.ssh_port
    file = remember(_ssh.Machine(h.name, h.key, h.address, port if port != 22 else None))
    print("%s trusted (%s)" % (h.name, file))
    if a.key:
        print("(its key is asked for with key=%r at each connect, or put in %s)" % (a.key, _ssh.config_dir()))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(trust(sys.argv[1:]))
    except Error as e:
        sys.exit("mynos trust: %s" % e)
