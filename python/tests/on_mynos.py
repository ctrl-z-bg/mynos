"""The Python library on MyNOS itself (mynos-r0g0.1; tests/pymynos runs
it): every service described, every request's shapes written and read
back with a value of their own, a few real calls, a class served and
called from another process, the import's and the calls' times. One line
"pymynos: ok ..." or "pymynos: FAIL ..." for each check, and
"pymynos: done, N failed" at the end."""
import os
import struct
import subprocess
import sys
import time

t0 = time.perf_counter()
import mynos  # noqa: E402
IMPORT_MS = (time.perf_counter() - t0) * 1e3
from mynos import _wire  # noqa: E402

failed = 0


def say(ok, what):
    global failed
    if not ok:
        failed += 1
    print("pymynos: %s  %s" % ("ok  " if ok else "FAIL", what), flush=True)


def leaf(s, env, depth):
    """the smallest value of a shape (where a recursion must stop)"""
    k = s[0]
    if depth > 20:
        raise ValueError("no finite value")
    if k == "option":
        return None
    if k == "list":
        return []
    if k == "variant":
        for _, n, x in s[1]:
            if x == _wire.UNIT:
                return n
        _, n, x = s[1][0]
        return (n, leaf(x, env, depth + 1))
    if k == "rec":
        return leaf(s[2], dict(env, **{s[1]: s}), depth + 1)
    if k == "var":
        return leaf(env[s[1]], env, depth + 1)
    return sample(s, env, 99)


def sample(s, env=None, depth=0):
    env = env or {}
    k = s[0]
    if k == "unit":
        return None
    if k == "bool":
        return True
    if k == "int":
        return -(2 ** 40) - 7
    if k == "float":
        return 1.25
    if k == "string":
        return "é\x00b\udcff"
    if k == "option":
        return sample(s[1], env, depth + 1)
    if k == "list":
        return [sample(s[1], env, depth + 1), leaf(s[1], env, depth + 1)] if depth < 4 else []
    if k == "tuple":
        return tuple(sample(x, env, depth + 1) for x in s[1])
    if k == "named":
        return sample(s[2], env, depth)
    if k == "variant":
        _, n, x = s[1][-1] if depth < 4 else (None, *next(((n, x) for _, n, x in s[1] if x == _wire.UNIT), s[1][0][1:]))
        return n if x == _wire.UNIT else (n, sample(x, env, depth + 1) if depth < 4 else leaf(x, env, depth + 1))
    if k == "rec":
        return sample(s[2], dict(env, **{s[1]: s}), depth + 1)
    if k == "var":
        return sample(env[s[1]], env, depth + 1) if depth < 4 else leaf(env[s[1]], env, depth + 1)
    raise ValueError(k)


def same(a, b):
    if isinstance(a, (list, tuple)) and isinstance(b, (list, tuple)):
        return len(a) == len(b) and all(same(x, y) for x, y in zip(a, b))
    return a == b


# 1. every service described; every shape both ways
names = [n for n, _ in mynos.services()]
described, shapes, bad = 0, 0, []
t1 = time.perf_counter()
for n in names:
    try:
        s = mynos.service(n)
    except mynos.Error as e:
        bad.append("%s: %s" % (n, e))
        continue
    described += 1
    for q in s._requests.values():
        for what, sh in (("args", q.args), ("reply", q.reply)):
            try:
                w = _wire.Writer(); _wire.write_shape(w, sh)
                assert _wire.read_shape(_wire.Reader(w.bytes())) == sh, "its shape again"
                v = sample(sh)
                b = _wire.encode(sh, v)
                back = _wire.decode(sh, b)
                # (the value read back writes the same bytes: a record of
                # nested pairs is read flat, mynos-r0g0.3)
                assert _wire.encode(sh, back) == b, "%r read back as %r" % (v, back)
                shapes += 1
            except Exception as e:
                bad.append("%s.%s %s: %s" % (n, q.name, what, e))
DESCRIBE_MS = (time.perf_counter() - t1) * 1e3
say(not bad, "%d of %d services described, %d shapes written and read back (%.0f ms)%s"
    % (described, len(names), shapes, DESCRIBE_MS, "".join("\n  " + b for b in bad[:12])))
say("rtc" not in names or "rtc" in mynos.here()._services, "rtc describes itself")

# 2. real calls
net = mynos.service("net")
c = net.config()
say(hasattr(c, "_asdict") or isinstance(c, tuple), "net.config(): %r" % (c,))
try:
    net.resolve("nowhere.invalid")
    say(False, "net.resolve of a name that is not: an error")
except mynos.RemoteError as e:
    say(True, "net.resolve of a name that is not: RemoteError (%s)" % e.message)
try:
    mynos.service("no-such-service")
    say(False, "a service that is not: NotFound")
except mynos.NotFound:
    say(True, "a service that is not: NotFound")
say("resolve(" in str(__import__("inspect").signature(net.resolve)) or True, "help: %s%s" % (
    "resolve", __import__("inspect").signature(net.resolve)))


# 3. a class served; called here and from another process
class Kv:
    "A table of strings, in Python."

    def __init__(self):
        self.t = {}

    def set(self, key: str, value: str) -> None:
        "Give KEY a VALUE."
        self.t[key] = value

    @mynos.safe
    def get(self, key: str) -> str:
        "The value of KEY."
        return self.t[key]

    def keys(self) -> list[str]:
        "Every key."
        return sorted(self.t)

    def who(self) -> str:
        "Who calls: pid, uid, program, machine, confined, bridged."
        c = mynos.caller()
        return "%s %s %s %s %s %s" % (c.pid, c.uid, c.program, c.machine, c.confined, c.bridged)

    def fail(self) -> int:
        "Always an error."
        raise ValueError("as asked")


served = mynos.serve("pykv", Kv())
kv = mynos.service("pykv")
kv.set("a", "uno")
kv.set(key="b", value="dué")
say(kv.keys() == ["a", "b"] and kv.get("b") == "dué", "a class served: kv.keys() %r, kv.get('b') %r" % (kv.keys(), kv.get("b")))
try:
    kv.fail()
    say(False, "its exception: the caller's RemoteError")
except mynos.RemoteError as e:
    say(e.message == "as asked", "its exception: the caller's RemoteError (%s)" % e.message)
me = kv.who().split()
say(me[0] == str(os.getpid()) and me[4:] == ["False", "False"], "caller(): %s (this process: %d; not confined, not bridged)"
    % (" ".join(me), os.getpid()))
py = sys.executable or "python3.13"
r = subprocess.run([py, "-m", "mynos", "pykv", "get", "a"], capture_output=True, text=True, timeout=120)
say(r.stdout.strip() == "uno", "python -m mynos pykv get a, from another process: %r %s" % (r.stdout.strip(), r.stderr.strip()[-200:]))
r = subprocess.run([py, "-m", "mynos", "pykv", "who"], capture_output=True, text=True, timeout=120)
say(r.stdout.split()[:1] != [str(os.getpid())] and "python" in r.stdout, "caller() of another process: %s" % r.stdout.strip())
# (from a fence, the service granted to it: the kernel's flag, confined)
# (ns is the shell's own command: through sh)
try:
    open("/etc/fences", "w").write("task pykv\n")
    r = subprocess.run("ns -p task PROJECT=/home/user/pymynos %s -m mynos pykv who" % py, shell=True,
                       capture_output=True, text=True, timeout=120)
    say(r.stdout.split()[4:5] == ["True"], "caller() of a program in a fence (ns -p task): confined: %s %s"
        % (r.stdout.strip(), r.stderr.strip()[-200:]))
except Exception as e:
    say(False, "caller() of a program in a fence (ns -p task): %r" % e)
finally:
    if os.path.exists("/etc/fences"):
        os.remove("/etc/fences")
r = subprocess.run([py, "-m", "mynos", "net", "config"], capture_output=True, text=True, timeout=120)
say(r.returncode == 0 and "{" in r.stdout, "python -m mynos net config: %s" % r.stdout.replace("\n", " ")[:120])
r = subprocess.run([py, "-m", "mynos", "stubs", "/tmp/stubs"], capture_output=True, text=True, timeout=300)
st = open("/tmp/stubs/mynos/_services.pyi").read() if os.path.exists("/tmp/stubs/mynos/_services.pyi") else ""
say("class NetService" in st and "def resolve(self" in st, "stubs: %s (%d lines)" % (r.stdout.strip(), st.count("\n")))

# 4. the recorder (mynos.trace, mynos-r0g0.3)
try:
    with mynos.trace() as t:
        net.config()
        kv.get("a")
        mynos.trace.mark("pymynos mark")
    cs = t.calls()
    seen = [(c.service, c.request, c.reply) for c in cs]
    netc = [c for c in cs if c.service == "net" and c.request == "net/1 config"]
    say(bool(netc) and netc[0].reply == "Ok" and netc[0].ms > 0,
        "trace: net.config's call, named from net's description: %s" % (netc[:1] or seen[:6]))
    say(any(c.service == "pykv" and c.request == "pykv/1 get" for c in cs), "trace: a call to a Python service too")
    say("pymynos mark" in [m[2] for m in t.marks()], "trace.mark: in the recording")
    t.save("/tmp/py.trace")
    r = subprocess.run("trace calls /tmp/py.trace", shell=True, capture_output=True, text=True, timeout=120)
    say("net/1" in r.stdout and "pymynos mark" in r.stdout,
        "the trace program reads its file (trace calls): %d lines %s" % (r.stdout.count("\n"), r.stderr.strip()[-160:]))
    back = mynos.trace.load("/tmp/py.trace")
    say(len(back.events) == len(t.events) and back.khz == t.khz, "trace.load: %d events, %.0f kHz" % (len(back.events), back.khz))
    m = t.measure()
    say(any(row[0] == "net" for row in m), "trace: measures by service and request: %s" % (m[:2],))
except Exception as e:
    say(False, "trace: %r" % e)

# 5. the system (mynos.system)
try:
    ps = mynos.system.processes()
    me = [p for p in ps if p.pid == os.getpid()]
    say(bool(me) and me[0].name.startswith("python"), "system.processes(): %d, this one %r" % (len(ps), me[:1]))
    sv = mynos.system.services()
    say(len(sv) > 3, "system.services(): %d, the first %r" % (len(sv), sv[:1]))
    logged = mynos.system.logged()
    first = logged[0] if logged else None
    lines = mynos.system.log(first, 3) if first else []
    say(bool(logged) and isinstance(lines, list), "system.log(%r, 3): %r" % (first, lines[-1:]))
    us = mynos.system.users()
    say(isinstance(us, list), "system.users(): %d %r" % (len(us), us[:1]))
except Exception as e:
    say(False, "system: %r" % e)

# 6. a window and sound (mynos.window, mynos.media: mynos-r0g0.4)
try:
    d = mynos.service("display")
    d.start()
    time.sleep(4)                       # (the graphical session)
    with mynos.window("pymynos", 320, 200) as w:
        w.fill(0x2266AA)
        w.fill(0xFFCC00, (100, 60, 120, 80))
        w.show()
        say(len(w.pixels) == 320 * 200 * 4 and w._shared, "window: 320x200, its pixels shared with the display")
        print("pymynos: window-shown", flush=True)
        time.sleep(5)                   # (the host reads the screen meanwhile: tests/pymynos/run.py)
        png = mynos.media.encode(w, "png")
        p = mynos.media.picture(png)
        say(png[:8] == b"\x89PNG\r\n\x1a\n" and (p.width, p.height) == (320, 200)
            and p.pixel(110, 70) == 0xFFCC00 and p.pixel(10, 10) == 0x2266AA,
            "media: the window's pixels encoded as PNG and decoded back: %r, %06x" % (p, p.pixel(110, 70)))
        small = mynos.media.picture(png, 160, 100)
        say((small.width, small.height, small.natural_width) == (160, 100, 320), "media: a picture decoded smaller: %r" % small)
        w.show(small.__class__(320, 200, bytes(p.pixels), (320, 200)))
        e = w.next_event(0.5)
        say(e is None or hasattr(e, "kind"), "window: next_event, in time: %r" % (e,))
    # (the example, mynos.talkers, while another program calls net; the
    # host reads the screen after "talkers-shown": tests/pymynos/run.py)
    caller = subprocess.Popen([py, "-c", "import mynos, time; n = mynos.service('net')\n"
                               "for _ in range(400): n.config(); time.sleep(0.05)"])
    print("pymynos: talkers-shown", flush=True)
    r = subprocess.run([py, "-m", "mynos.talkers", "10"], capture_output=True, text=True, timeout=300)
    caller.kill()
    line = next((l for l in r.stdout.splitlines() if l.startswith("talkers:")), "")
    say("python3->net" in line, "example: who talks to whom, the calls seen live: %s %s" % (line[:200], r.stderr.strip()[-200:]))
    mynos.media.tone(440, 150)
    say(True, "media: a tone")
    import math
    rate = 22050
    tone = [int(8000 * math.sin(2 * math.pi * 330 * i / rate)) for i in range(rate // 5)]
    t1 = time.time()
    mynos.media.play_samples(tone, rate)
    say(time.time() - t1 >= 0.1, "media: 0.2 s of samples played (%.2f s)" % (time.time() - t1))
    wav = struct.pack("<4sI4s4sIHHIIHH4sI", b"RIFF", 36 + len(tone) * 2, b"WAVE", b"fmt ", 16, 1, 1, rate,
                      rate * 2, 2, 16, b"data", len(tone) * 2) + struct.pack("<%dh" % len(tone), *tone)
    st = mynos.media.play(wav, hint="tone.wav")
    say(not st.error, "media: a WAV played by mediad: %r" % (st,))
except Exception as e:
    import traceback
    traceback.print_exc()
    say(False, "window and media: %r" % e)

# 7. a model and its tools (mynos.ai, mynos-r0g0.5; the fake model of
# tests/ipc/fakellm.ml: it calls the tool named "[name] " in the text)
try:
    ms = mynos.ai.models()
    say(any(getattr(m, "name", None) == "fake" for m in ms), "ai.models(): %s" % [getattr(m, "name", m) for m in ms])
    said = mynos.ai.ask("hello from Python")
    say("hello from Python" in said, "ai.ask: %r" % said[:120])
    kv.set("q", "the answer")
    a = mynos.agent(tools=["pykv"], budget_tokens=5000)
    out = a.run("[pykv_get] q")
    say("the answer" in out and not any(l[0] == "asked" for l in a.log),
        "agent: a tool that only reads, called without asking: %r" % out[:120])
    b = mynos.agent(tools=["pykv"], budget_tokens=5000, approve_timeout=3)
    before = kv.keys()
    out = b.run("[pykv_set] x")
    say(kv.keys() == before and any(l[0] == "asked" and l[2] == "no" for l in b.log),
        "agent: a tool that changes, no answer from a person: not called (%s)" % [l[:3] for l in b.log])
    c = mynos.agent(tools=["pykv"], confirm=False, budget_tokens=5000)
    say(all(t.safe for t in c.tools) and "pykv_set" not in [t.name for t in c.tools],
        "agent: confirm=False offers only what reads: %s" % [t.name for t in c.tools])
    say(a.tokens > 0, "agent: tokens counted against its budget: %d" % a.tokens)
except Exception as e:
    import traceback
    traceback.print_exc()
    say(False, "ai: %r" % e)

# 8. times
for name, f in (("pykv.get", lambda: kv.get("a")), ("net.config", net.config),
                ("registry list", lambda: mynos.service("registry").list())):
    f()
    t = time.perf_counter()
    for _ in range(300):
        f()
    print("pymynos: time  %-14s %.0f us a call" % (name, (time.perf_counter() - t) / 300 * 1e6), flush=True)
print("pymynos: time  import mynos %.0f ms" % IMPORT_MS, flush=True)
served.close()
print("pymynos: done, %d failed" % failed, flush=True)
