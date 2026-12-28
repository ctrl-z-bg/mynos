"""MyNOS's wire format, in Python (mynos-lib/ocaml/wire.mli says it; C:
mynos_wire.h): int zigzag then LEB128; bool one byte 0 or 1; unit nothing;
string its length then its bytes; float 8 bytes, IEEE 754 little endian;
option a bool then the value; list the count then the elements; tuples
their components in order; variants the case number then its value;
result case 0 Ok, case 1 Error.

Shapes, as a service's description gives them, are tuples:
("unit",) ("bool",) ("int",) ("float",) ("string",) ("option", s)
("list", s) ("tuple", [s, ...]) ("named", name, s)
("variant", [(case, name, s), ...]) ("rec", name, s) ("var", name).

In Python: string is str (UTF-8, bytes not lost: surrogateescape; bytes
are taken too); option None or the value; list a list (any iterable
written); a tuple of named components a Record (its names, a tuple too);
others a tuple; a variant its case's name if it carries nothing, else
(name, value).
"""

import keyword
import struct

from ._errors import ProtocolError

KINDS = ("unit", "bool", "int", "float", "string", "option", "list", "tuple",
         "named", "variant", "rec", "var")
UNIT = ("unit",)
_F = struct.Struct("<d")


class Writer:
    __slots__ = ("b",)

    def __init__(self):
        self.b = bytearray()

    def int(self, v):
        z = (v << 1) if v >= 0 else ((-v << 1) - 1)
        while z > 127:
            self.b.append((z & 127) | 128)
            z >>= 7
        self.b.append(z)

    def bool(self, v):
        self.b.append(1 if v else 0)

    def string(self, v):
        if isinstance(v, str):
            v = v.encode("utf-8", "surrogateescape")
        elif not isinstance(v, (bytes, bytearray, memoryview)):
            raise TypeError("a string, not %s" % type(v).__name__)
        self.int(len(v))
        self.b += v

    def float(self, v):
        self.b += _F.pack(v)

    def bytes(self):
        return bytes(self.b)


class Reader:
    __slots__ = ("b", "i")

    def __init__(self, b):
        self.b, self.i = b, 0

    def _need(self, n):
        if self.i + n > len(self.b):
            raise ProtocolError("a message cut short")

    def int(self):
        z = k = 0
        while True:
            self._need(1)
            c = self.b[self.i]
            self.i += 1
            z |= (c & 127) << k
            k += 7
            if c < 128:
                return (z >> 1) ^ -(z & 1)
            if k > 70:
                raise ProtocolError("an int too long")

    def bool(self):
        self._need(1)
        c = self.b[self.i]
        self.i += 1
        if c > 1:
            raise ProtocolError("a bool of %d" % c)
        return c == 1

    def raw(self):
        n = self.int()
        if n < 0:
            raise ProtocolError("a negative length")
        self._need(n)
        self.i += n
        return bytes(self.b[self.i - n:self.i])

    def string(self):
        return self.raw().decode("utf-8", "surrogateescape")

    def float(self):
        self._need(8)
        self.i += 8
        return _F.unpack_from(self.b, self.i - 8)[0]

    def at_end(self):
        return self.i == len(self.b)

    def end(self):
        if not self.at_end():
            raise ProtocolError("%d bytes left over" % (len(self.b) - self.i))


# {1 Shapes, read and written (Wire.shape_codec)}

def read_shape(r, depth=0):
    if depth > 200:
        raise ProtocolError("a shape too deep")
    n = r.int()
    if not 0 <= n < len(KINDS):
        raise ProtocolError("a shape of kind %d" % n)
    k = KINDS[n]
    if k in ("option", "list"):
        return (k, read_shape(r, depth + 1))
    if k == "tuple":
        return (k, [read_shape(r, depth + 1) for _ in range(r.int())])
    if k in ("named", "rec"):
        return (k, r.string(), read_shape(r, depth + 1))
    if k == "variant":
        return (k, [(r.int(), r.string(), read_shape(r, depth + 1)) for _ in range(r.int())])
    if k == "var":
        return (k, r.string())
    return (k,)


def write_shape(w, s):
    k = s[0]
    w.int(KINDS.index(k))
    if k in ("option", "list"):
        write_shape(w, s[1])
    elif k == "tuple":
        w.int(len(s[1]))
        for x in s[1]:
            write_shape(w, x)
    elif k in ("named", "rec"):
        w.string(s[1])
        write_shape(w, s[2])
    elif k == "variant":
        w.int(len(s[1]))
        for case, name, x in s[1]:
            w.int(case)
            w.string(name)
            write_shape(w, x)
    elif k == "var":
        w.string(s[1])


# {1 Names: a protocol's in Python}

def python_names(names):
    """Identifiers for names as a protocol gives them: a keyword gets "_"
    after it (from -> from_), what is no identifier "_N" (its place), a
    name met twice the second time "_N" too."""
    out, seen = [], set()
    for i, n in enumerate(names):
        p = n + "_" if keyword.iskeyword(n) else n
        if not p.isidentifier() or p in seen or p.startswith("__"):
            p = "_%d" % i
        seen.add(p)
        out.append(p)
    return out


class Record(tuple):
    """A tuple whose components have names (a reply's fields): r.address,
    r[0], r._asdict(). The names are the protocol's, as python_names
    makes them."""
    __slots__ = ()
    _fields = ()

    def __new__(cls, values):
        return tuple.__new__(cls, values)

    def __getattr__(self, name):
        try:
            return self[type(self)._fields.index(name)]
        except ValueError:
            raise AttributeError(name) from None

    def _asdict(self):
        return dict(zip(type(self)._fields, self))

    def __repr__(self):
        return "(%s)" % ", ".join("%s=%r" % kv for kv in zip(type(self)._fields, self))

    def __reduce__(self):
        return (tuple, (tuple(self),))


_records = {}


def record_type(names):
    t = _records.get(names)
    if t is None:
        t = _records[names] = type("Record", (Record,), {"__slots__": (), "_fields": tuple(python_names(names))})
    return t


def _named(parts):
    return bool(parts) and all(p[0] == "named" for p in parts)


_flat = {}


def flat(s):
    """A tuple's named components, through the unnamed tuples between
    them (OCaml writes a record of more than three fields as pairs of
    triples): [("named", name, shape)...] in the wire's order, or None if
    some component has no name."""
    k = id(s)
    got = _flat.get(k)
    if got is not None and got[0] is s:
        return got[1]
    out = []
    for p in s[1]:
        if p[0] == "named":
            out.append(p)
        elif p[0] == "tuple" and p[1]:
            f = flat(p)
            if f is None:
                out = None
                break
            out += f
        else:
            out = None
            break
    if out is not None and not out:
        out = None
    _flat[k] = (s, out)
    return out


# {1 Values}

def write(w, s, v, env=None):
    k = s[0]
    if k == "unit":
        if v is not None and v != ():
            raise TypeError("nothing (None), not %r" % (v,))
    elif k == "bool":
        if not isinstance(v, bool):
            raise TypeError("a bool, not %s" % type(v).__name__)
        w.bool(v)
    elif k == "int":
        if isinstance(v, bool) or not isinstance(v, int):
            raise TypeError("an int, not %s" % type(v).__name__)
        w.int(v)
    elif k == "float":
        if isinstance(v, bool) or not isinstance(v, (int, float)):
            raise TypeError("a float, not %s" % type(v).__name__)
        w.float(float(v))
    elif k == "string":
        w.string(v)
    elif k == "option":
        w.bool(v is not None)
        if v is not None:
            write(w, s[1], v, env)
    elif k == "list":
        if isinstance(v, (str, bytes, dict)):
            raise TypeError("a list, not %s" % type(v).__name__)
        v = list(v)
        w.int(len(v))
        for x in v:
            write(w, s[1], x, env)
    elif k == "tuple":
        parts = s[1]
        leaves = flat(s)
        if leaves is not None and len(leaves) != len(parts) and (isinstance(v, dict) or len(tuple(v)) == len(leaves)):
            parts = leaves                  # (a record's fields, flat: as read)
        if isinstance(v, dict) and _named(parts):
            names = python_names([p[1] for p in parts])
            missing = [n for n, p in zip(names, parts) if n not in v and p[1] not in v]
            if missing:
                raise TypeError("missing %s" % ", ".join(missing))
            v = [v[n] if n in v else v[p[1]] for n, p in zip(names, parts)]
        else:
            v = tuple(v)
        if len(v) != len(parts):
            raise TypeError("%d values, not %d" % (len(parts), len(v)))
        for p, x in zip(parts, v):
            write(w, p, x, env)
    elif k == "named":
        write(w, s[2], v, env)
    elif k == "rec":
        write(w, s[2], v, dict(env or {}, **{s[1]: s}))
    elif k == "var":
        write(w, (env or {})[s[1]], v, env)
    elif k == "variant":
        name, x = (v, None) if isinstance(v, str) else v
        for case, n, cs in s[1]:
            if n == name:
                w.int(case)
                write(w, cs, x, env)
                return
        raise TypeError("no case %r (%s)" % (name, ", ".join(c[1] for c in s[1])))
    else:
        raise ProtocolError("a shape of kind %r" % (k,))


def read(r, s, env=None):
    k = s[0]
    if k == "unit":
        return None
    if k == "bool":
        return r.bool()
    if k == "int":
        return r.int()
    if k == "float":
        return r.float()
    if k == "string":
        return r.string()
    if k == "option":
        return read(r, s[1], env) if r.bool() else None
    if k == "list":
        n = r.int()
        if n < 0 or n > len(r.b) - r.i + 1 and s[1] != UNIT:
            raise ProtocolError("a list of %d" % n)
        return [read(r, s[1], env) for _ in range(n)]
    if k == "tuple":
        leaves = flat(s)
        if leaves is not None:
            return record_type(tuple(p[1] for p in leaves))([read(r, p, env) for p in leaves])
        return tuple(read(r, p, env) for p in s[1])
    if k == "named":
        return read(r, s[2], env)
    if k == "rec":
        return read(r, s[2], dict(env or {}, **{s[1]: s}))
    if k == "var":
        try:
            return read(r, env[s[1]], env)
        except (KeyError, TypeError):
            raise ProtocolError("a shape's variable %r unbound" % s[1]) from None
    if k == "variant":
        case = r.int()
        for c, n, cs in s[1]:
            if c == case:
                return n if cs == UNIT else (n, read(r, cs, env))
        raise ProtocolError("a variant's case %d" % case)
    raise ProtocolError("a shape of kind %r" % (k,))


def encode(s, v):
    w = Writer()
    write(w, s, v)
    return w.bytes()


def decode(s, b):
    r = Reader(b)
    v = read(r, s)
    r.end()
    return v
