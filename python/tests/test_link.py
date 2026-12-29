"""The link's own rules, without a MyNOS: the accepting side is played here, frame by
frame (doc/decisions/ipc-link.md). python3 -m unittest discover -s python/tests"""
import os, socket, struct, sys, threading, time, unittest
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from mynos import _link as L
from mynos._errors import Closed, Denied, Error, Expired, Lost, NotFound

KEY = bytes(range(32))


class Side:
    """the accepting side: said, the frames received; answer(kind, channel, payload)
    gives the frames to send"""
    def __init__(self, answer, hello=L.VERSION, can=b"sshsig known"):
        self.ours, self.theirs = socket.socketpair()
        self.said, self.answer = [], answer
        first = L.frame(L.HELLO, 0, hello) + (L.frame(L.CAN, 0, can) if can else b"") + L.frame(L.CHALLENGE, 0, bytes(32) + KEY)
        self.theirs.sendall(first)
        threading.Thread(target=self.run, daemon=True).start()

    def run(self):
        try: self.serve()
        except OSError: pass                       # (the test is over)
        finally: self.theirs.close()

    def serve(self):
        f = self.theirs.makefile("rb")
        while True:
            h = f.read(4)
            if len(h) < 4: return
            b = f.read(int.from_bytes(h, "big")); fr = (b[0], int.from_bytes(b[1:5], "big"), b[5:])
            self.said.append(fr)
            for out in self.answer(*fr) or []:
                if out is None: self.theirs.shutdown(socket.SHUT_RDWR); return
                self.theirs.sendall(out)

    def shut(self):
        try: self.ours.shutdown(socket.SHUT_RDWR)
        except OSError: pass                       # (closed when it goes)

    def link(self, **more):
        return L.Link("pi", self.ours.recv, self.ours.sendall, self.shut, timeout=5, **more)

    def of(self, kind): return [f for f in self.said if f[0] == kind]


def soon(what, s=5):
    end = time.time() + s
    while not what() and time.time() < end: time.sleep(0.01)
    return what()


class Links(unittest.TestCase):
    def call(self, side, message=b"q", timeout=5):
        c = L.LinkChannel(side.link(), "s"); c.send(message); return c, c.recv(timeout)

    def test_a_call(self):
        s = Side(lambda k, c, p: [L.frame(L.MESSAGE, c, b"r:" + p)] if k == L.MESSAGE else [])
        c, r = self.call(s); self.assertEqual(r, b"r:q")
        self.assertEqual([f[0] for f in s.said], [L.HELLO, L.CAN, L.OPEN, L.FROM, L.MESSAGE])
        self.assertEqual(s.of(L.OPEN)[0][2], b"s"); c.close(); self.assertTrue(soon(lambda: s.of(L.CLOSE)))
        self.assertRaises(Closed, c.send, b"more")

    def test_what_was_not_taken_goes_again_once(self):
        def answer(k, c, p):
            if k == L.MESSAGE: return [L.frame(L.CLOSE, c, struct.pack(">I", 0))] if c == 1 else [L.frame(L.MESSAGE, c, b"ok")]
        s = Side(answer); _, r = self.call(s); self.assertEqual(r, b"ok"); self.assertEqual([f[1] for f in s.of(L.MESSAGE)], [1, 2])

    def test_only_what_was_not_taken(self):
        got = []
        def answer(k, c, p):
            if k != L.MESSAGE: return
            got.append((c, p))
            if c == 1: return [L.frame(L.MESSAGE, c, b"1")] if len(got) == 1 else [L.frame(L.CLOSE, c, struct.pack(">I", 1))]
            return [L.frame(L.MESSAGE, c, b"2")]
        s = Side(answer); c, r = self.call(s, b"a"); self.assertEqual(r, b"1"); c.send(b"b"); self.assertEqual(c.recv(5), b"2")
        self.assertEqual(got, [(1, b"a"), (1, b"b"), (2, b"b")])

    def test_what_was_answered_is_not_kept(self):
        def answer(k, c, p):
            if k == L.MESSAGE and p == b"last": return [L.frame(L.CLOSE, c, struct.pack(">I", 200))] if c == 1 else [L.frame(L.MESSAGE, c, b"again")]
            if k == L.MESSAGE: return [L.frame(L.MESSAGE, c, b"ok")]
        s = Side(answer); c = L.LinkChannel(s.link(), "s")
        for i in range(200): c.send(bytes(10000)); self.assertEqual(c.recv(5), b"ok"); self.assertEqual(len(c._sent), 0)
        c.send(b"last"); self.assertEqual(c.recv(5), b"again"); self.assertEqual([f[1] for f in s.of(L.MESSAGE)][-2:], [1, 2])
        s = Side(lambda k, c, p: []); c = L.LinkChannel(s.link(), "s")         # one that never answers
        for i in range(300): c.send(bytes(100000))
        self.assertLessEqual(sum(map(len, c._sent)), L.KEPT); self.assertEqual(c._first + len(c._sent), 300)

    def test_two_answers_for_one_message(self):
        # a, b sent; two answers to a; closed with one taken: b was not, but it looks answered: in doubt, not sent again
        def answer(k, c, p):
            if k == L.MESSAGE and p == b"b": return [L.frame(L.MESSAGE, c, b"1"), L.frame(L.MESSAGE, c, b"2"), L.frame(L.CLOSE, c, struct.pack(">I", 1))]
        s = Side(answer); c = L.LinkChannel(s.link(), "s"); c.send(b"a"); c.send(b"b")
        self.assertEqual([c.recv(5), c.recv(5)], [b"1", b"2"]); self.assertRaises(Closed, c.recv, 5); self.assertEqual(len(s.of(L.MESSAGE)), 2)

    def test_taken_or_not_known_never_goes_again(self):
        for said in struct.pack(">I", 1), struct.pack(">I", 2), b"", b"\0":
            s = Side(lambda k, c, p: [L.frame(L.CLOSE, c, said)] if k == L.MESSAGE else [])
            with self.assertRaises(Closed): self.call(s)
            time.sleep(0.05); self.assertEqual(len(s.of(L.MESSAGE)), 1, said)

    def test_never_taken_does_not_go_on_for_ever(self):
        s = Side(lambda k, c, p: [L.frame(L.CLOSE, c, bytes(4))] if k == L.MESSAGE else [])
        with self.assertRaises(Closed): self.call(s)
        self.assertEqual(len(s.of(L.MESSAGE)), 4)

    def test_the_link_falls(self):
        s = Side(lambda k, c, p: [None] if k == L.MESSAGE else []); l = s.link(); c, d = L.LinkChannel(l, "s"), L.LinkChannel(l, "t")
        c.send(b"q"); self.assertRaises(Lost, c.recv, 5); self.assertRaises(Closed, d.send, b"never left"); self.assertEqual(len(s.of(L.MESSAGE)), 1)

    def test_refusals(self):
        for why, kind in (b"not_found: s is not exported", NotFound), (b"denied: no", Denied), (b"something else", Error):
            s = Side(lambda k, c, p: [L.frame(L.REFUSED, c, why)] if k == L.OPEN else [])
            with self.assertRaises(kind) as e: self.call(s)
            self.assertIn(why.decode(), str(e.exception))

    def test_time_and_threads(self):
        s = Side(lambda k, c, p: [L.frame(L.MESSAGE, c, p)] if k == L.MESSAGE and p != b"wait" else []); l = s.link()
        c = L.LinkChannel(l, "s"); c.send(b"wait"); t = time.time(); self.assertRaises(Expired, c.recv, 0.2); self.assertLess(time.time() - t, 2)
        woken = []; th = threading.Thread(target=lambda: woken.append(self.assertRaises(Closed, c.recv))); th.start(); time.sleep(0.1); c.close(); th.join(5); self.assertFalse(th.is_alive())
        out = {}
        def many(i):
            for j in range(50):
                d = L.LinkChannel(l, "s"); m = b"%d.%d" % (i, j) + bytes(3000 * (j % 3)); d.send(m); out[i, j] = d.recv(10) == m; d.close()
        ts = [threading.Thread(target=many, args=(i,)) for i in range(8)]
        for t in ts: t.start()
        for t in ts: t.join()
        self.assertEqual(len(out), 400); self.assertTrue(all(out.values())); self.assertEqual(l._channels, {})

    # ---- the other way: services offered here (section 8)
    def served(self, act, names=("s",)):
        """a link that offers; act(side) after it is up. The other side opens R, R+1..."""
        class Serving:
            def __init__(me): me.got, me.said = [], []
            def has(me, n): return n in names
            def accept(me, c): me.got.append(c)
            def offered(me, link, *a): me.said.append(a)
        s, me = Side(lambda k, c, p: []), Serving(); l = s.link(serving=me); act(s); return s, me, l

    def test_a_call_from_there(self):
        R = L.REVERSE
        def act(s): s.theirs.sendall(L.frame(L.OPEN, R, b"s") + L.frame(L.FROM, R, b"12 prog") + L.frame(L.USER, R, b"ale first") + L.frame(L.MESSAGE, R, b"q1") + L.frame(L.MESSAGE, R, b"q2") + L.frame(L.OPEN, R + 1, b"t"))
        s, me, l = self.served(act); self.assertTrue(soon(lambda: me.got and s.of(L.REFUSED))); c = me.got[0]
        self.assertEqual((c.pid, c.program, c.user), (12, "prog", "ale")); self.assertEqual(c.recv(5), b"q1"); c.send(b"a1"); self.assertEqual(c.recv(5), b"q2"); c.close()
        self.assertTrue(soon(lambda: s.of(L.CLOSE))); self.assertEqual(s.of(L.CLOSE), [(L.CLOSE, R, struct.pack(">I", 2))]); self.assertEqual(s.of(L.MESSAGE), [(L.MESSAGE, R, b"a1")])
        self.assertEqual(s.of(L.REFUSED)[0][1], R + 1); self.assertEqual(l._served, {}); self.assertEqual(len(me.got), 1)

    def test_what_is_not_taken_is_not_kept(self):
        R = L.REVERSE
        s, me, l = self.served(lambda s: s.theirs.sendall(L.frame(L.OPEN, R, b"s") + b"".join(L.frame(L.MESSAGE, R, b"%d" % i) for i in range(L.WAITING + 1))))
        self.assertTrue(soon(lambda: s.of(L.CLOSE))); self.assertEqual(s.of(L.CLOSE)[0][2], bytes(4)); self.assertRaises(Closed, me.got[0].recv, 1)
        s, me, l = self.served(lambda s: s.theirs.sendall(b"".join(L.frame(L.OPEN, R + i, b"s") for i in range(L.CHANNELS + 1))))
        self.assertTrue(soon(lambda: s.of(L.REFUSED))); self.assertEqual(s.of(L.REFUSED)[0][1], R + L.CHANNELS); self.assertIn(b"busy: ", s.of(L.REFUSED)[0][2])

    def test_a_client_that_goes(self):
        R = L.REVERSE
        s, me, l = self.served(lambda s: s.theirs.sendall(L.frame(L.OPEN, R, b"s") + L.frame(L.MESSAGE, R, b"q") + L.frame(L.CLOSE, R)))
        self.assertTrue(soon(lambda: me.got)); c = me.got[0]; time.sleep(0.1); self.assertEqual(c.recv(5), b"q"); self.assertRaises(Closed, c.send, b"a"); self.assertRaises(Closed, c.recv, 5)

    def test_silence(self):
        was = L.SILENCE, L.DEAD
        try:
            L.SILENCE, L.DEAD = 0.5, 4
            s = Side(lambda k, c, p: [], can=b"ping"); l = s.link(); c = L.LinkChannel(l, "s"); c.send(b"q"); t = time.time(); self.assertRaises(Lost, c.recv, 20)
            self.assertLess(time.time() - t, 12); self.assertTrue(s.of(L.PING)); self.assertIn("nothing heard", str(l.down))
            s = Side(lambda k, c, p: [L.frame(L.PONG, 0)] if k == L.PING else [], can=b"ping"); l = s.link()
            t = Side(lambda k, c, p: [], can=b""); m = t.link(); time.sleep(7); self.assertIsNone(l.down); self.assertIsNone(m.down)      # one of before is not asked, nor judged
        finally: L.SILENCE, L.DEAD = was

    def test_the_first_words(self):
        with self.assertRaises(Error) as e: Side(lambda *a: [], hello=b"mynos-ipc/9").link()
        self.assertIn("mynos-ipc/9", str(e.exception))
        s = Side(lambda k, c, p: [L.frame(L.REFUSED, 0, b"this side speaks mynos-ipc/0"), None] if k == L.HELLO else [], hello=b"")
        with self.assertRaises(Error): s.link()
        s = Side(lambda k, c, p: [struct.pack(">I", 2) + b"xx"] if k == L.MESSAGE else []); l = s.link(); c = L.LinkChannel(l, "s"); c.send(b"q")
        self.assertRaises(Lost, c.recv, 5)

    def test_the_proof(self):
        asked = []
        def prove(m, can): asked.append((m, can)); return L.PROOF_SSH, b"p" * 96
        def known(k, c, p): return [L.frame(L.KNOWN, 0, b"pc")] if k == L.PROOF_SSH else [L.frame(99, 3, b"of the future")] if k == L.CAN else []
        s = Side(known); l = s.link(prove=prove, key=KEY); self.assertTrue(soon(lambda: l.known == "pc"))
        self.assertEqual(asked, [(b"mynos-ipc-who/1" + bytes(32) + KEY, {"sshsig", "known"})])
        for more in {}, {"key": None}:                 # no key known for the machine: no proof, whoever asks
            s = Side(known); l = s.link(prove=prove, **more); time.sleep(0.1); self.assertEqual(len(asked), 1); self.assertFalse(s.of(L.PROOF_SSH) + s.of(L.PROOF))
        s = Side(known); l = s.link(prove=prove, key=b"another machine's key, 32 bytes.."[:32]); time.sleep(0.1); self.assertEqual(len(asked), 1); self.assertFalse(s.of(L.PROOF_SSH))


if __name__ == "__main__": unittest.main()
