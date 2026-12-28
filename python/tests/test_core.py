"""The core on any machine, through a transport in memory (loop.py): a
class served and called back, its description read, the encodings, the
rule that a request is never sent twice, errors."""
import dataclasses
import enum
import os
import sys
import threading
import typing
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import mynos  # noqa: E402
from mynos import _wire  # noqa: E402
from loop import LoopTransport  # noqa: E402


class Colour(enum.Enum):
    red = 1
    green = 2


class Point(typing.NamedTuple):
    x: int
    y: int


@dataclasses.dataclass
class Box:
    name: str
    size: float


class Kv:
    "A table of strings."

    def __init__(self):
        self.t = {}
        self.calls = 0

    def set(self, key: str, value: str) -> None:
        "Give KEY a VALUE."
        self.calls += 1
        self.t[key] = value

    @mynos.safe
    def get(self, key: str) -> str:
        "The value of KEY."
        return self.t[key]

    def keys(self) -> list[str]:
        return sorted(self.t)

    def move(self, p: Point, by: tuple[int, int]) -> Point:
        return Point(p.x + by[0], p.y + by[1])

    def maybe(self, n: int | None) -> int | None:
        return None if n is None else n * 2

    def colour(self, c: Colour) -> Colour:
        return Colour.green if c is Colour.red else Colour.red

    def box(self, b: Box) -> Box:
        return Box(b.name.upper(), b.size * 2)

    def raw(self, b: bytes) -> bytes:
        return b[::-1]

    def fail(self) -> int:
        raise ValueError("no, not now")

    def who(self) -> str:
        c = mynos.caller()
        return "%s %s %s" % (c.pid, c.uid, c.program)

    def wait(self, ev: str) -> str:
        Kv.gate.wait(5)
        return ev

    def _hidden(self) -> int:
        return 1


Kv.gate = threading.Event()


class Core(unittest.TestCase):
    def setUp(self):
        self.t = LoopTransport()
        self.sys = mynos.System(self.t)
        self.kv = Kv()
        self.sys.serve("kv", self.kv)
        self.s = self.sys.service("kv", timeout=5)

    def tearDown(self):
        Kv.gate.set()
        self.sys.close()

    def test_describe(self):
        s = self.s
        self.assertEqual(s._protocol, "kv/1")
        self.assertEqual(s.__doc__, "A table of strings.")
        self.assertNotIn("_hidden", s._requests)
        self.assertEqual(str(__import__("inspect").signature(s.set)), "(key: 'str', value: 'str') -> 'None'")
        self.assertTrue(s.get.safe)
        self.assertFalse(s.set.safe)
        self.assertIn("The value of KEY.", s.get.__doc__)

    def test_calls(self):
        s = self.s
        s.set("a", "uno")
        s.set(key="b", value="dué")
        self.assertEqual(s.get("b"), "dué")
        self.assertEqual(s.keys(), ["a", "b"])
        r = s.move((1, 2), (10, 20))
        self.assertEqual((r.x, r.y), (11, 22))
        self.assertEqual(s.move({"x": 1, "y": 1}, (0, 1)), (1, 2))
        self.assertIsNone(s.maybe(None))
        self.assertEqual(s.maybe(4), 8)
        self.assertEqual(s.colour("red"), "green")
        self.assertEqual(s.box(("ab", 1.5)), ("AB", 3.0))
        self.assertEqual(s.raw(b"\x00\xffab"), "ba\udcff\x00")
        self.assertEqual(s.who(), "42 1000 test")

    def test_errors(self):
        with self.assertRaises(mynos.RemoteError) as e:
            self.s.fail()
        self.assertEqual(e.exception.message, "no, not now")
        with self.assertRaises(mynos.RemoteError):
            self.s.get("nothing")
        with self.assertRaises(TypeError):
            self.s.set("only one")
        with self.assertRaises(TypeError):
            self.s.set(1, 2)
        with self.assertRaises(mynos.NotFound):
            self.sys.service("nobody")
        with self.assertRaises(AttributeError):
            self.s.nosuch

    def test_never_twice(self):
        s = self.s
        s.keys()
        # (not delivered: once more, on a new channel; done once)
        self.t.faults["refuse"] = 1
        n = self.kv.calls
        s.set("x", "1")
        self.assertEqual(self.kv.calls, n + 1)
        # (delivered, the reply lost: Lost, and never sent again)
        self.t.faults["lose"] = 1
        sends = len([m for c, m in self.t.sent if c == "kv"])
        with self.assertRaises(mynos.Lost):
            s.set("y", "2")
        self.assertEqual(len([m for c, m in self.t.sent if c == "kv"]), sends + 1)
        self.assertEqual(s.get("y"), "2")      # (it was done; the next call works)

    def test_timeout_frees_channel(self):
        Kv.gate.clear()
        s = self.sys.service("kv", timeout=0.2)
        with self.assertRaises(mynos.Expired):
            s.wait("late")
        Kv.gate.set()
        self.assertEqual(s.keys(), [])          # (not the late reply)

    def test_threads(self):
        Kv.gate.clear()
        out = []
        th = threading.Thread(target=lambda: out.append(self.s.wait("ev")))
        th.start()
        self.s.set("k", "v")                   # (not held by the waiting thread)
        self.assertEqual(self.s.get("k"), "v")
        Kv.gate.set()
        th.join(5)
        self.assertEqual(out, ["ev"])

    def test_restarted(self):
        self.s.keys()
        for x in self.sys._served:
            x.close()

        class Other:
            def keys(self) -> int:
                return 1
        self.sys.serve("kv", Other(), protocol="kv/2")
        with self.assertRaises(mynos.ProtocolError) as e:
            self.s.keys()
        self.assertIn("another protocol", str(e.exception))
        self.assertEqual(self.sys.service("kv").keys(), 1)

    def test_bad_annotations(self):
        class Bad:
            def f(self, x) -> int:
                return 1

        class Bad2:
            def f(self, x: dict) -> int:
                return 1
        for k in Bad, Bad2:
            with self.assertRaises(TypeError):
                self.sys.serve("bad", k())


class Names(unittest.TestCase):
    def test_python_names(self):
        self.assertEqual(_wire.python_names(["from", "to", "a b", "to", "__x"]), ["from_", "to", "_2", "_3", "_4"])

    def test_odd_service(self):
        # (a description with a keyword, a name twice, no identifier: usable)
        t = LoopTransport()
        sy = mynos.System(t)
        l = t.listen("odd")
        w = _wire.Writer()
        w.int(0); w.string("odd/1"); w.string("odd"); w.int(3)
        for case, n, args in ((0, "copy", ("tuple", [("named", "from", ("string",)), ("named", "to", ("string",))])),
                              (1, "copy", ("named", "x y", ("int",))), (2, "a-b", _wire.UNIT)):
            w.int(case); w.string(n); w.string(""); _wire.write_shape(w, args); _wire.write_shape(w, ("int",)); w.bool(False)
        desc = w.bytes()

        def server():
            while True:
                try:
                    ch, _ = l.accept()
                except mynos.Error:
                    return
                m = ch.recv()
                if m == _wire.encode(("string",), "describe"):
                    ch.send(desc)
                else:
                    r = _wire.Reader(m); r.string(); case = r.int()
                    ch.send(_wire.encode(("tuple", [("int",), ("int",)]), (0, case)))
                    try:
                        while True:
                            m = ch.recv()
                            r = _wire.Reader(m); r.string(); case = r.int()
                            ch.send(_wire.encode(("tuple", [("int",), ("int",)]), (0, case)))
                    except mynos.Error:
                        pass
        threading.Thread(target=server, daemon=True).start()
        s = sy.service("odd", timeout=5)
        self.assertEqual(sorted(s._requests), ["_1", "_2", "copy"])
        self.assertEqual(s.copy(from_="a", to="b"), 0)
        self.assertEqual(s._1(3), 1)
        self.assertEqual(s._2(), 2)
        l.close()


class Wire(unittest.TestCase):
    def test_round_trip(self):
        tree = ("rec", "t", ("variant", [(0, "leaf", ("unit",)), (1, "node", ("list", ("var", "t")))]))
        for s, v in [(("int",), -(2 ** 62)), (("string",), "é"), (("float",), -0.5), (("list", ("bool",)), [True, False]),
                     (tree, ("node", ["leaf", ("node", [])]))]:
            self.assertEqual(_wire.decode(s, _wire.encode(s, v)), v)
        with self.assertRaises(mynos.ProtocolError):
            _wire.decode(("int",), b"\x80")
        with self.assertRaises(mynos.ProtocolError):
            _wire.decode(("int",), b"\x00\x00")


if __name__ == "__main__":
    unittest.main()
