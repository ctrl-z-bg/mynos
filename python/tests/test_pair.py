"""The pairing's rules, and who stands in the middle (mynos-cog0; doc/decisions/ipc-link.md, 7), without a
MyNOS; tests/nettools/disctest.ml has the same for ipcd's."""
import os, sys, tempfile, unittest
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from mynos import _pair as P
from mynos._pair import Heard, Pairing

A, B, M = b"a" * 32, b"b" * 32, b"m" * 32


def give(name, frm, to, now=0.0, key=None):
    for kind, h, n in frm.says(): to.heard(Heard(name, key or frm.key, kind, hash=h, number=n), now)


def talk(a, b, times=3):
    for _ in range(times): give("a", a, b); give("b", b, a)


def code(p): s = p.state(0.0); return s[1] if s and s[0] == "code" else None


class Pairings(unittest.TestCase):
    def test_two_sides(self):
        a, b = Pairing("b", A), Pairing("a", B)
        self.assertEqual([k for k, _, _ in a.says()], [b"commit"]); give("a", a, b); self.assertEqual([k for k, _, _ in b.says()], [b"commit"])      # (a's does not answer ours yet)
        give("b", b, a); self.assertEqual([k for k, _, _ in a.says()], [b"commit", b"reveal"]); self.assertIsNone(code(a) or code(b)); talk(a, b); self.assertTrue(code(a)); self.assertEqual(code(a), code(b))
        a2, b2 = Pairing("b", A), Pairing("a", B)
        talk(a2, b2)
        self.assertEqual(code(a2), code(b2)); self.assertNotEqual((a.number, code(a)), (a2.number, code(a2)))
        self.assertEqual(P.code(A, b"1" * 32, B, b"2" * 32), "397 682"); self.assertEqual(P.code(B, b"2" * 32, A, b"1" * 32), "397 682")

    def test_people_in_a_hurry(self):
        # what the first attempt still says is heard by the second
        a1, b1 = Pairing("b", A), Pairing("a", B); talk(a1, b1); b2 = Pairing("a", B); give("a", a1, b2); b2.says()
        a2 = Pairing("b", A); talk(a2, b2); self.assertTrue(code(a2)); self.assertEqual(code(a2), code(b2)); give("a", a1, b2); self.assertEqual(code(a2), code(b2))
        # one begins again while the other is still asked about the first
        a1, b1 = Pairing("b", A), Pairing("a", B); talk(a1, b1); a2 = Pairing("b", A); give("b", b1, a2); self.assertEqual([k for k, _, _ in a2.says()], [b"commit"])
        give("a", a2, b1); self.assertEqual(b1.state(0)[0], "ended"); b2 = Pairing("a", B); talk(a2, b2); self.assertTrue(code(a2)); self.assertEqual(code(a2), code(b2))

    def test_the_middle_changes_the_commit(self):
        a, m1, m2 = Pairing("b", A), Pairing("a", M), Pairing("a", M); give("b", m1, a); give("b", m2, a); self.assertIsNone(a.state(0))   # before our number is out: the last counts
        self.assertEqual(a.theirs[1], P.bound(M, m2.number)); give("a", a, m2); give("b", m2, a); a.says(); was = a.theirs; give("b", Pairing("a", M), a); self.assertEqual(a.theirs, was); self.assertEqual(a.state(0)[0], "ended"); self.assertEqual(a.says(), [])

    def test_the_middle_reveals_another_number(self):
        a, m = Pairing("b", A), Pairing("a", M); mine = P.bound(A, a.number); a.heard(Heard("b", M, b"commit", hash=P.bound(M, m.number), number=mine), 0); self.assertEqual(len(a.says()), 2)
        a.heard(Heard("b", B, b"reveal", hash=mine, number=m.number), 0); a.heard(Heard("b", M, b"reveal", hash=b"x" * 32, number=m.number), 0); self.assertIsNone(a.state(0))
        a.heard(Heard("b", M, b"reveal", hash=mine, number=b"9" * 32), 0); self.assertEqual(a.state(0)[0], "ended"); self.assertIn("middle", a.state(0)[1])

    def test_the_middle_hides_the_commits(self):
        a = Pairing("b", A); a.heard(Heard("b", M, b"pair"), 0.0); self.assertIsNone(a.state(1.0)); self.assertEqual(a.state(P.PATIENCE + 1), ("before", M))

    def test_the_middle_on_both_sides(self):
        for i in range(500):
            n = lambda c: P.bound(c, b"%d" % i)              # (numbers that are the same at each run)
            a, b, ma, mb = Pairing("b", A, n(b"1")), Pairing("a", B, n(b"2")), Pairing("a", M, n(b"3")), Pairing("b", M, n(b"4"))
            for _ in range(3): give("b", ma, a); give("a", a, ma); give("a", mb, b); give("b", b, mb)
            self.assertTrue(code(a) and code(b)); self.assertNotEqual(code(a), code(b))

    def test_datagrams(self):
        import subprocess
        from mynos import _ssh
        with tempfile.TemporaryDirectory() as d:
            os.environ["MYNOS_CONFIG"] = d; subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", d + "/id_ed25519"], check=True); i = _ssh.Identity()
            for what in (b"pair", b"", b""), (b"commit", b"h" * 32, b""), (b"commit", b"h" * 32, b"o" * 32), (b"reveal", b"h" * 32, b"n" * 32):
                for x in P.datagrams(i, "pc", *what):
                    h = P.heard(x, "addr"); self.assertEqual((h.kind, h.hash, h.number, h.name, h.key), (*what, "pc", i.public))
                    for bad in x[:-3], x + b"x", b"", bytes(300), x[:40]: self.assertIsNone(P.heard(bad, "addr"))
            self.assertIsNone(P.heard(P.datagrams(i, "pc", b"commit", b"short", b"")[0], "addr"))
            self.assertTrue(P.fingerprint(i.public) in subprocess.run(["ssh-keygen", "-lf", d + "/id_ed25519.pub"], stdout=subprocess.PIPE, text=True).stdout)


if __name__ == "__main__": unittest.main()
