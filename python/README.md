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
