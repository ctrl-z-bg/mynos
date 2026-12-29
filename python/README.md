# mynos: MyNOS from Python

The Python library of MyNOS (mynos-r0g0; doc/decisions/python.md): every
service of the system an object, its requests methods, as the service
describes them; a Python class a service of MyNOS's.

```python
import mynos

net = mynos.service("net")
net.config()                 # address, netmask, gateway, DNS
help(net.resolve)

class Kv:
    "A table of strings."
    def get(self, key: str) -> str: ...

mynos.serve("kv", Kv())      # mynos.service("kv").get("a"), from any program
```

What the machine's parts say to each other, and the machine itself:

```python
with mynos.trace() as t:
    net.config()
for c in t.calls():
    print(c.client, "->", c.service, c.request, c.ms)
t.save("/tmp/net.trace")     # trace calls /tmp/net.trace

mynos.system.processes(); mynos.system.services(); mynos.system.log("netd", 10)
```

A window, and sound:

```python
with mynos.window("Python", 320, 200) as w:
    w.fill(0x2266AA); w.fill(0xFFCC00, (100, 60, 120, 80)); w.show()
    for e in w.events():
        if e.kind == "close": break

mynos.media.tone(440, 300)
p = mynos.media.picture("/home/user/cat.jpg", 400, 0)
```

A model, with services as its tools (a tool that changes something is called only after a person's yes):

```python
a = mynos.agent(tools=["net"], budget_tokens=5000)
print(a.run("What is this machine's address?"))
```

The guide: doc/guides/python.md; the reference: the manual's chapter 26; an
example: `python3.13 -m mynos.talkers`, a live window of who talks to whom.

From a terminal: `python3.13 -m mynos` (the services), `python3.13 -m mynos
net` (its requests), `python3.13 -m mynos net resolve example.com`,
`python3.13 -m mynos stubs` (.pyi files for editors).

On MyNOS: `pkg install py313-mynos` (it needs python313). From Linux (step
2, mynos-r0g0.2): `mynos.connect("pi400")`, through ssh and ipcd.

| | |
|---|---|
| `mynos/` | the library (Python alone) |
| `tests/` | its tests on any machine (`python3 -m unittest tests.test_core`, here), and `on_mynos.py`, which tests/pymynos/run.py runs on MyNOS |
| `package/make.py` | py313-mynos, the package for MyNOS |
| `pyproject.toml` | pymynos, for PyPI |
