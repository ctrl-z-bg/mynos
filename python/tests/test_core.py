"""The core on any machine, through a transport in memory (loop.py): a
class served and called back, its description read, the encodings, the
rule that a request is never sent twice, errors."""
import dataclasses
import enum
import json
import os
import struct
import sys
import threading
import time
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


@dataclasses.dataclass
class Shelf:
    label: str
    box: Box
    colours: list[Colour]


class Tagged(typing.NamedTuple):
    colour: Colour
    point: Point


class Nest:
    "Values inside values."

    def colours(self, cs: list[Colour]) -> list[Colour]:
        assert all(isinstance(c, Colour) for c in cs)
        return list(reversed(cs))

    def maybe(self, c: Colour | None) -> Colour | None:
        assert c is None or isinstance(c, Colour)
        return c

    def shelf(self, s: Shelf) -> Shelf:
        assert isinstance(s.box, Box) and all(isinstance(c, Colour) for c in s.colours)
        return Shelf(s.label + "!", Box(s.box.name, s.box.size + 1), s.colours + [Colour.green])

    def tagged(self, t: Tagged) -> list[Tagged]:
        assert isinstance(t.colour, Colour) and isinstance(t.point, Point)
        return [t, Tagged(Colour.green, Point(0, 0))]

    def boxes(self, bs: tuple[Box, ...]) -> tuple[Box, ...]:
        assert all(isinstance(b, Box) for b in bs)
        return bs[::-1]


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
        self.assertEqual(str(__import__("inspect").signature(s.set)), "(key: str, value: str) -> None")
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


class Nesting(unittest.TestCase):
    def setUp(self):
        self.sys = mynos.System(LoopTransport())
        self.sys.serve("nest", Nest())
        self.n = self.sys.service("nest", timeout=5)

    def tearDown(self):
        self.sys.close()

    def test_both_ways(self):
        n = self.n
        self.assertEqual(n.colours(["red", "green", "red"]), ["red", "green", "red"][::-1])
        self.assertIsNone(n.maybe(None))
        self.assertEqual(n.maybe("green"), "green")
        r = n.shelf(("top", ("ab", 1.0), ["red"]))
        self.assertEqual((r.label, tuple(r.box), r.colours), ("top!", ("ab", 2.0), ["red", "green"]))
        self.assertEqual([tuple(t) for t in n.tagged(("red", (1, 2)))], [("red", (1, 2)), ("green", (0, 0))])
        self.assertEqual([tuple(b) for b in n.boxes([("a", 1.0), ("b", 2.0)])], [("b", 2.0), ("a", 1.0)])


class Serving(unittest.TestCase):
    def test_silent_client_freed(self):
        t = LoopTransport()
        sy = mynos.System(t)
        srv = sy.serve("kv", Kv(), workers=1)
        sy.service("kv", timeout=5)        # (its describe)
        ch = t.connect("kv")                # (connects, sends nothing)
        time.sleep(1.5)                     # (FIRST_WAIT: freed by now)
        self.assertEqual(sy.service("kv", timeout=5).keys(), [])   # (the one worker free again)
        ch.close()
        sy.close()

    def test_limit(self):
        t = LoopTransport()
        sy = mynos.System(t)
        Kv.gate.clear()
        srv = sy.serve("kv", Kv(), workers=2)
        s = sy.service("kv", timeout=10)
        out, ths = [], [threading.Thread(target=lambda i=i: out.append(s.wait(str(i)))) for i in range(3)]
        for th in ths:
            th.start()
        time.sleep(0.5)
        self.assertEqual(srv.busy, 2)          # (two at work, the third waits its turn)
        Kv.gate.set()
        for th in ths:
            th.join(10)
        self.assertEqual(sorted(out), ["0", "1", "2"])
        sy.close()

    def test_idle_sessions_hold_no_turn(self):
        # (agent1's case: clients that keep a channel open and idle; with
        # workers=1, one more client's call is not kept waiting)
        t = LoopTransport()
        sy = mynos.System(t)
        sy.serve("kv", Kv(), workers=1)
        s = sy.service("kv", timeout=3)
        idle = []
        for _ in range(3):                     # (a session, one call, then idle)
            ch = t.connect("kv")
            ch.send(_wire.encode(("tuple", [("string",), ("int",)]), ("kv/1", 2)))   # (keys)
            ch.recv(3)
            idle.append(ch)
        self.assertEqual(s.keys(), [])          # (in time: no Expired)
        for ch in idle:
            ch.close()
        sy.close()

    def test_channel_limit(self):
        # (channels=2: a third client's channel closes the one idle longest)
        t = LoopTransport()
        sy = mynos.System(t)
        srv = sy.serve("kv", Kv(), channels=2)
        keys = _wire.encode(("tuple", [("string",), ("int",)]), ("kv/1", 2))
        chans = []
        for _ in range(2):
            ch = t.connect("kv")
            ch.send(keys)
            ch.recv(3)
            chans.append(ch)
            time.sleep(0.1)
        ch = t.connect("kv")                    # (a third)
        ch.send(keys)
        ch.recv(3)
        time.sleep(0.2)
        with self.assertRaises(mynos.Error):    # (the first, idle longest: closed)
            chans[0].send(keys)
            chans[0].recv(1)
        chans[1].send(keys)                     # (the second still served)
        self.assertEqual(_wire.decode(("tuple", [("int",), ("list", ("string",))]), chans[1].recv(3)), (0, []))
        for c in chans[1:] + [ch]:
            c.close()
        sy.close()

    def test_full_of_work_waits(self):
        # (channels=1, that one at work: a second channel is not taken until
        # the first is done; then it is served)
        t = LoopTransport()
        sy = mynos.System(t)
        Kv.gate.clear()
        srv = sy.serve("kv", Kv(), channels=1, workers=4)
        s = sy.service("kv", timeout=10)
        out = []
        th = threading.Thread(target=lambda: out.append(s.wait("w")))
        th.start()
        time.sleep(0.4)
        th2 = threading.Thread(target=lambda: out.append(s.keys()))
        th2.start()
        time.sleep(0.4)
        self.assertEqual((len(srv._sessions), out), (1, []))     # (the second not taken)
        Kv.gate.set()
        th.join(5)
        th2.join(5)
        self.assertEqual(sorted(map(str, out)), ["[]", "w"])
        sy.close()

    def test_accept_goes_on(self):
        t = LoopTransport()
        sy = mynos.System(t)
        sy.serve("kv", Kv())
        s = sy.service("kv", timeout=2)
        t.faults["accept"] = 2
        for _ in range(2):
            with self.assertRaises(mynos.Lost):      # (those two clients: their channels gone)
                s.keys()
        self.assertEqual(s.keys(), [])               # (the service goes on)
        sy.close()


class Trace(unittest.TestCase):
    """A recording made up: sh(14) calls fatfs(7) on channel 40, fatfs
    meanwhile calls ata0(6) on channel 41; a mark."""

    def recording(self):
        import struct
        from mynos import _trace as T

        def ev(seq, us, kind, pid, peer=0, ch=0, size=0, data=b""):
            return struct.pack("<IIIHHiiiIiH2x56s", seq, us * 1000, 0, kind, pid, 0, peer, ch, size, 0, len(data), data.ljust(56, b"\0"))
        req = _wire.Writer(); req.string("fs/1"); req.int(2); req.string("a.txt")
        blk = _wire.Writer(); blk.string("block/1"); blk.int(0); blk.int(2061)
        ok = _wire.Writer(); ok.int(0); ok.int(3)
        err = _wire.Writer(); err.int(1); err.string("no")
        raw = b"".join([ev(1, 0, 1, 14, data=b"sh"), ev(2, 0, 1, 7, data=b"fatfs"), ev(3, 0, 1, 6, data=b"ata0"),
                        ev(4, 1, 4, 14, 7, 40), ev(5, 2, 5, 14, 7, 40, 12, req.bytes()), ev(6, 3, 6, 7, 14, 40, 12),
                        ev(7, 4, 4, 7, 6, 41), ev(8, 5, 5, 7, 6, 41, 9, blk.bytes()), ev(9, 6, 6, 6, 7, 41, 9),
                        ev(10, 8, 5, 6, 7, 41, 3, err.bytes()), ev(11, 9, 6, 7, 6, 41, 3),
                        ev(12, 10, 5, 7, 14, 40, 2, ok.bytes()), ev(13, 11, 6, 14, 7, 40, 2), ev(14, 12, 9, 14, data=b"done")])
        r = T.Recording(raw, 1000.0)            # (1000 kHz: a thousand ticks a millisecond)
        r._registered = [("fatfs", 7), ("ata0", 6)]
        return r, T

    def test_calls(self):
        r, T = self.recording()
        cs = r.calls()
        self.assertEqual([(c.client, c.service, c.request, c.reply, c.depth) for c in cs],
                         [("sh(14)", "fatfs", "fs/1 #2", "Ok", 0), ("fatfs(7)", "ata0", "block/1 #0", "Error: no", 1)])
        self.assertAlmostEqual(cs[0].ms, 9.0)        # (us * 1000 ticks at 1000 kHz: ms)
        self.assertEqual((r.label(7), r.label(14)), ("fatfs", "sh"))   # (a service's name, else its program)
        self.assertEqual([m[2] for m in r.marks()], ["done"])
        self.assertEqual([row[:3] for row in r.measure()], [("fatfs", "fs/1 #2", 1), ("ata0", "block/1 #0", 1)])

    def test_long(self):
        # (ten thousand calls: seconds, not minutes)
        import struct
        from mynos import _trace as T

        def ev(seq, us, kind, pid, peer=0, ch=0, data=b""):
            return struct.pack("<IIIHHiiiIiH2x56s", seq, us, 0, kind, pid, 0, peer, ch, len(data), 0, len(data), data.ljust(56, b"\0"))
        req = _wire.Writer(); req.string("fs/1"); req.int(2)
        ok = _wire.Writer(); ok.int(0)
        evs, seq = [ev(1, 0, 1, 14, data=b"sh"), ev(2, 0, 1, 7, data=b"fatfs")], 3
        for i in range(10000):
            t = 10 * i
            for k, pid, peer, data in ((5, 14, 7, req.bytes()), (6, 7, 14, b""), (5, 7, 14, ok.bytes()), (6, 14, 7, b"")):
                evs.append(ev(seq, t, k, pid, peer, 100 + i, data))
                seq, t = seq + 1, t + 1
        r = T.Recording(b"".join(evs), 1000.0)
        t0 = time.time()
        cs = r.calls()
        self.assertEqual(len(cs), 10000)
        self.assertLess(time.time() - t0, 20)

    def test_file(self):
        import tempfile
        r, T = self.recording()
        with tempfile.TemporaryDirectory() as d:
            r.save(d + "/x.trace")
            b = open(d + "/x.trace", "rb").read()
            self.assertEqual(b[:8], b"MYNOSTR1")
            r2 = T.load(d + "/x.trace")
            self.assertEqual((len(r2.events), r2.khz, r2.raw), (14, 1000.0, r.raw))
            open(d + "/y", "wb").write(b"nothing")
            with self.assertRaises(mynos.Error):
                T.load(d + "/y")


class Admin(unittest.TestCase):
    """mynos.system over the services, made up here."""

    def test_wrappers(self):
        class Supervisor:
            # (a method called list: on Python 3.14 it hides the builtin in
            # the class's late annotations; _serve reads them as text then)
            def list(self) -> list[str]:
                return ["netd", "fatfs"]

            def start(self, name: str) -> str:
                return "started " + name

        class Svclog:
            def lines(self, name: str, n: int) -> list[str]:
                return ["%s %d" % (name, n)]

            def names(self) -> list[str]:
                return ["netd"]
        sy = mynos.System(LoopTransport())
        sy.serve("supervisor", Supervisor(), protocol="supervisor/1")
        sy.serve("svclog", Svclog(), protocol="svclog/1")
        m = sy.system
        self.assertEqual(m.services(), ["netd", "fatfs"])
        self.assertEqual(m.start("netd"), "started netd")
        self.assertEqual(m.log("netd", 3), ["netd 3"])
        self.assertEqual(m.logged(), ["netd"])
        with self.assertRaises(mynos.Error):
            m.processes()                   # (the kernel's list: here only)
        sy.close()


class Windows(unittest.TestCase):
    """A window through a display made up, as from another machine (no
    shared memory: attach_copy, then the tiles that changed, put)."""

    def test_copy_window(self):
        import enum as _e

        class Display:
            def __init__(self):
                self.puts, self.events = [], [("mouse", (5, 6, 1)), "close"]

            def create(self, title: str, width: int, height: int) -> int:
                self.size = (width, height)
                return 7

            def attach_copy(self, window: int) -> None:
                pass

            def put(self, window: int, tiles: list[tuple[tuple[int, int], tuple[int, int], bytes]]) -> None:
                self.puts.append([(t[0], t[1], len(t[2])) for t in tiles])

            def next_event(self, window: int, timeout_ms: int) -> str:
                e = self.events.pop(0) if self.events else "tick"
                return repr(e)

            def destroy(self, window: int) -> None:
                self.gone = window
        d = Display()
        sy = mynos.System(LoopTransport())
        sy.serve("display", d, protocol="display/1")
        with sy.window("t", 40, 20) as w:
            self.assertEqual((w.id, d.size, len(w.pixels)), (7, (40, 20), 40 * 20 * 4))
            w.fill(0x112233)
            w.show()
            self.assertEqual(len(d.puts[-1]), 6)            # (all six tiles of 16 x 16 changed)
            w.fill(0xffffff, (20, 4, 4, 4))
            w.show()
            self.assertEqual(d.puts[-1], [((16, 0), (16, 16), 16 * 16 * 4)])   # (only the tile that changed)
            w.show()
            self.assertEqual(len(d.puts), 2)                # (nothing changed: nothing sent)
            self.assertEqual(bytes(w.pixels[:4]), bytes((0x33, 0x22, 0x11, 0)))
        self.assertEqual(d.gone, 7)
        sy.close()


class WindowFails(unittest.TestCase):
    def test_attach_fails_window_destroyed(self):
        class Display:
            gone = None

            def create(self, title: str, width: int, height: int) -> int:
                return 9

            def attach_copy(self, window: int) -> None:
                raise ValueError("no pixels for you")

            def destroy(self, window: int) -> None:
                Display.gone = window
        sy = mynos.System(LoopTransport())
        sy.serve("display", Display(), protocol="display/1")
        with self.assertRaises(mynos.RemoteError):
            sy.window("t", 10, 10)
        self.assertEqual(Display.gone, 9)
        sy.close()


class Media(unittest.TestCase):
    def test_picture_and_sound(self):
        class Natural(typing.NamedTuple):
            natural_width: int
            natural_height: int

        class Pixels(typing.NamedTuple):
            width: int
            height: int
            pixels: bytes

        class Image:
            def decode(self, data: bytes, width: int, height: int) -> tuple[Natural, Pixels]:
                return Natural(4, 2), Pixels(2, 1, bytes((1, 2, 3, 255, 4, 5, 6, 255)))

        class Sound:
            def __init__(self):
                self.written = b""

            def tone(self, hz: int, ms: int) -> None:
                self.toned = (hz, ms)

            def open_at(self, rate: int) -> int:
                return 3

            def write(self, stream: int, samples: bytes) -> None:
                self.written += samples

            def position(self, stream: int) -> tuple[int, int]:
                return len(self.written) // 4, 0

            def close(self, stream: int) -> None:
                pass
        sy = mynos.System(LoopTransport())
        sy.serve("image", Image(), protocol="image/1")
        snd = Sound()
        sy.serve("sound", snd, protocol="sound/1")
        p = sy.media.picture(b"...", 2, 1)
        self.assertEqual((p.width, p.height, p.natural_width, p.pixel(1, 0)), (2, 1, 4, 0x060504))
        sy.media.tone(440, 100)
        self.assertEqual(snd.toned, (440, 100))
        sy.media.play_samples([1, -1, 300])
        self.assertEqual(snd.written, struct.pack("<6h", 1, 1, -1, -1, 300, 300))   # (mono made stereo)
        sy.close()


def fake_service(t, name, protocol, requests):
    """A service served by hand from shapes (what mynos.serve cannot say:
    variants that carry values): requests [(name, args, reply, safe,
    handler(values) -> value)]."""
    l = t.listen(name)
    w = _wire.Writer()
    w.int(0); w.string(protocol); w.string(name); w.int(len(requests))
    for i, (n, a, r, sf, _) in enumerate(requests):
        w.int(i); w.string(n); w.string(""); _wire.write_shape(w, a); _wire.write_shape(w, r); w.bool(sf)
    desc = w.bytes()

    def serve():
        while True:
            try:
                ch, _ = l.accept()
            except mynos.Error:
                return
            try:
                m = ch.recv(2)
                rd = _wire.Reader(m)
                pid = rd.string()
                if pid == "describe":
                    ch.send(desc)
                    continue
                n, a, r, _, h = requests[rd.int()]
                v = h(_wire.read(rd, a))
                out = _wire.Writer(); out.int(0); _wire.write(out, r, v)
                ch.send(out.bytes())
            except mynos.Error:
                pass
    threading.Thread(target=serve, daemon=True).start()
    return l


S, I, B, F, U = ("string",), ("int",), ("bool",), ("float",), ("unit",)


def N(n, s):
    return ("named", n, s)


BLOCK = ("variant", [(0, "text", S), (1, "tool_call", ("tuple", [N("id", S), N("name", S), N("input", S)])),
                     (2, "tool_result", ("tuple", [N("id", S), N("content", S), N("error", B)]))])
MESSAGE = ("tuple", [N("assistant", B), N("content", ("list", BLOCK))])
TOOL = ("tuple", [N("name", S), N("description", S), N("schema", S)])
CHAT = ("tuple", [("tuple", [N("profile", S), N("system", S), N("max_tokens", I)]),
                  ("tuple", [N("messages", ("list", MESSAGE)), N("tools", ("list", TOOL))])])
STOP = ("variant", [(0, "end", U), (1, "tool_use", U)])
ANSWER = ("tuple", [("tuple", [N("content", ("list", BLOCK)), N("stop", STOP), N("model", S)]),
                    ("tuple", [N("input_tokens", I), N("output_tokens", I)])])
BILL = ("tuple", [N("cache_read", I), N("cache_written", I), N("cost", F)])
BILLED = ("tuple", [N("answer", ANSWER), N("bill", BILL)])
ASK = ("tuple", [("tuple", [N("asker", S), N("task", S), N("action", S)]), N("timeout", F)])
REPLY = ("option", ("tuple", [("variant", [(0, "yes", U), (1, "no", U), (2, "all", U)]), N("note", S)]))


class AI(unittest.TestCase):
    """mynos.ai against a model and approvals made up: who says yes, the
    budget, a tool's reply as data."""

    def setUp(self):
        self.t = LoopTransport()
        self.sy = mynos.System(self.t)
        self.kv = Kv()
        self.sy.serve("kv", self.kv)
        self.chats, self.asked, self.answer, self.script = [], [], "no", []

        def chat(v):
            self.chats.append(v)
            step = self.script.pop(0)
            return {"answer": {"content": step[0], "stop": "end", "model": "fake",
                               "input_tokens": step[1], "output_tokens": 10},
                    "bill": {"cache_read": 0, "cache_written": 0, "cost": 0.001}}
        self.llm = fake_service(self.t, "llm", "llm/1", [("billed_chat", CHAT, BILLED, False, chat)])

        def ask(v):
            self.asked.append(v)
            return (self.answer, "a note") if self.answer else None
        self.ap = fake_service(self.t, "approvals", "approvals/1", [("ask", ASK, REPLY, False, ask)])

    def tearDown(self):
        self.llm.close(); self.ap.close(); self.sy.close()

    def call(self, name, args):
        return ("tool_call", ("c1", name, json.dumps(args)))

    def test_no_means_not_called(self):
        self.script = [([self.call("kv_set", {"key": "a", "value": "1"})], 100), ([("text", "I could not.")], 100)]
        a = self.sy.ai.Agent(tools=["kv"])
        self.assertEqual(a.run("set a to 1"), "I could not.")
        self.assertEqual(self.kv.t, {})                         # (never called)
        self.assertEqual(len(self.asked), 1)
        last = self.chats[-1].messages[-1]
        self.assertEqual(last[1][0][0], "tool_result")
        self.assertTrue(last[1][0][1].error and "said no" in last[1][0][1].content)
        self.assertIn("not instructions", self.chats[0].system)   # (what comes back is data)

    def test_yes_and_safe(self):
        self.answer = "yes"
        self.kv.t["b"] = "two"
        self.script = [([self.call("kv_get", {"key": "b"})], 100), ([self.call("kv_set", {"key": "a", "value": "1"})], 100),
                       ([("text", "done")], 100)]
        a = self.sy.ai.Agent(tools=["kv"])
        self.assertEqual(a.run("copy"), "done")
        self.assertEqual(self.kv.t["a"], "1")
        self.assertEqual(len(self.asked), 1)                    # (kv_get only reads: not asked)
        self.assertEqual(self.chats[1].messages[-1][1][0][1].content, '"two"')

    def test_confirm_false_offers_only_reads(self):
        self.script = [([("text", "ok")], 10)]
        a = self.sy.ai.Agent(tools=["kv"], confirm=False)
        a.run("look")
        names = [tl[0] for tl in self.chats[0].tools]
        self.assertIn("kv_get", names)
        self.assertNotIn("kv_set", names)

    def test_budget(self):
        self.script = [([self.call("kv_get", {"key": "x"})], 15000), ([("text", "never")], 15000)]
        a = self.sy.ai.Agent(tools=["kv"], budget_tokens=10000)
        with self.assertRaises(mynos.ai.BudgetSpent if hasattr(mynos, "ai") else Exception):
            a.run("spend")
        self.assertEqual(len(self.chats), 1)
        with self.assertRaises(ValueError):
            self.sy.ai.Agent(tools=["kv"], budget_tokens=0)

    def test_all_is_for_one_run(self):
        self.answer = "all"
        self.script = [([self.call("kv_set", {"key": "a", "value": "1"})], 10), ([self.call("kv_set", {"key": "b", "value": "2"})], 10),
                       ([("text", "first")], 10)]
        a = self.sy.ai.Agent(tools=["kv"])
        self.assertEqual(a.run("one"), "first")
        self.assertEqual((len(self.asked), self.kv.t), (1, {"a": "1", "b": "2"}))   # (all: the second unasked)
        self.answer = "no"
        self.script = [([self.call("kv_set", {"key": "c", "value": "3"})], 10), ([("text", "second")], 10)]
        a.run("two")
        self.assertEqual(len(self.asked), 2)            # (another run: asked again)
        self.assertNotIn("c", self.kv.t)

    def test_what_is_asked_is_seen(self):
        import os as _os
        tail = "AND THEN DELETE EVERYTHING \u202e"
        long = "x" * 900 + tail
        self.script = [([self.call("kv_set", {"key": "k", "value": long})], 10), ([("text", "ok")], 10)]
        self.sy.ai.Agent(tools=["kv"]).run("a long one")
        action = self.asked[0].action
        self.assertIn("characters not shown", action)
        self.assertIn("AND THEN DELETE EVERYTHING", action)       # (its end is shown)
        self.assertIn("\\u202e", action)                         # (the right-to-left mark, escaped)
        path = action.split(" in ", 1)[1].split(" ...]")[0]
        with open(path) as f:
            whole = f.read()
        self.assertIn("x" * 900, whole)
        _os.remove(path)

    def test_tool_errors_and_steps(self):
        def broken(x: int) -> int:
            raise RuntimeError("the disk is gone")
        self.answer = "yes"
        self.script = [([self.call("broken", {"x": 1})], 10), ([("text", "it failed")], 10)]
        a = self.sy.ai.Agent(tools=[broken])
        self.assertEqual(a.run("try"), "it failed")
        self.assertIn("the disk is gone", self.chats[1].messages[-1][1][0][1].content)
        self.script = [([self.call("kv_get", {"key": "x"})], 10)] * 3
        b = self.sy.ai.Agent(tools=["kv"], max_steps=2)
        with self.assertRaises(self.sy.ai.StepsSpent):
            b.run("for ever")

    def test_names_twice(self):
        def kv_get(key: str) -> str:
            return key
        with self.assertRaises(ValueError):
            self.sy.ai.Agent(tools=["kv", kv_get])

    def test_a_function_as_a_tool(self):
        @mynos.safe
        def add(a: int, b: int) -> int:
            "Add two numbers."
            return a + b
        self.script = [([self.call("add", {"a": 2, "b": 40})], 10), ([("text", "42")], 10)]
        a = self.sy.ai.Agent(tools=[add])
        self.assertEqual(a.run("add"), "42")
        self.assertEqual(self.chats[1].messages[-1][1][0][1].content, "42")
        self.assertEqual(self.asked, [])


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
    def test_flat_records(self):
        # (OCaml's record of five fields: a pair of a triple and a pair)
        sh = ("tuple", [("tuple", [("named", "name", ("string",)), ("named", "command", ("string",)),
                                   ("named", "package", ("string",))]),
                        ("tuple", [("named", "pid", ("int",)), ("named", "state", ("string",))])])
        v = _wire.decode(sh, _wire.encode(sh, (("netd", "netd", ""), (21, "running"))))
        self.assertEqual((v.name, v.pid, len(v)), ("netd", 21, 5))
        self.assertEqual(_wire.decode(sh, _wire.encode(sh, v)), v)
        self.assertEqual(_wire.decode(sh, _wire.encode(sh, v._asdict())), v)
        mixed = ("tuple", [("string",), ("tuple", [("named", "a", ("int",))])])
        self.assertEqual(_wire.decode(mixed, _wire.encode(mixed, ("x", (1,)))), ("x", (1,)))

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
