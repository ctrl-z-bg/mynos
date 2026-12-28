"""python -m mynos: the services from a terminal (mynos-r0g0.1).

  python -m mynos                       the services, and their protocols
  python -m mynos SERVICE               its requests: arguments, reply, what they do
  python -m mynos SERVICE REQUEST ARG...   call it; each ARG an argument in
                                        order, or NAME=VALUE; a string as it
                                        is, a number, true/false, or a Python
                                        literal for lists, tuples and None
  python -m mynos trust NAME            pair this user with the MyNOS called NAME
                                        (mynos.connect: the same code on both screens)
  python -m mynos stubs [DIR]           .pyi files of the services running, for
                                        editors and type checkers (DIR:
                                        typings, which pyright reads)
"""

import ast
import json
import os
import sys

import mynos
from ._system import shape_text


def _value(s, text):
    k = s[0]
    if k == "named":
        return _value(s[2], text)
    if k == "string":
        return text
    if k == "int":
        return int(text, 0)
    if k == "float":
        return float(text)
    if k == "bool":
        if text.lower() in ("true", "yes", "1"):
            return True
        if text.lower() in ("false", "no", "0"):
            return False
        raise ValueError("%r: true or false" % text)
    if k == "option" and text in ("None", "none", ""):
        return None
    if k == "option":
        return _value(s[1], text)
    if k == "variant" and text.isidentifier() and any(c[1] == text for c in s[1]):
        return text
    return ast.literal_eval(text)


def _show(v):
    if isinstance(v, tuple) and hasattr(v, "_asdict"):
        return {k: _plain(x) for k, x in v._asdict().items()}
    return _plain(v)


def _plain(v):
    if isinstance(v, tuple) and hasattr(v, "_asdict"):
        return _show(v)
    if isinstance(v, (list, tuple)):
        return [_plain(x) for x in v]
    return v


def describe(name):
    s = mynos.service(name)
    print("%s (%s): %s" % (name, s._protocol, s._summary))
    for q in s._requests.values():
        print("  %s%s%s" % (q.pyname, q.signature, "  (only reads)" if q.safe else ""))
        if q.doc:
            print("      " + q.doc.replace("\n", "\n      "))


def call(name, req, args):
    s = mynos.service(name)
    q = s._requests.get(req)
    if q is None:
        sys.exit("%s has no request %s (python -m mynos %s lists them)" % (name, req, name))
    pos, kw = [], {}
    shapes = dict(q.parts)
    for a in args:
        k, eq, v = a.partition("=")
        if eq and k in shapes:
            kw[k] = _value(shapes[k], v)
        else:
            if len(pos) >= len(q.parts):
                sys.exit("%s.%s%s: too many arguments" % (name, req, q.signature))
            pos.append(_value(q.parts[len(pos)][1], a))
    v = getattr(s, req)(*pos, **kw)
    if v is not None:
        print(json.dumps(_show(v), ensure_ascii=False, indent=1, default=repr) if not isinstance(v, str) else v)


def _class_name(n):
    c = "".join(p.capitalize() for p in __import__("re").split(r"[^0-9A-Za-z]+", n) if p)
    return (c if c and not c[0].isdigit() else "S" + c) + "Service"


def stubs(dest):
    out = ["# The services running when `python -m mynos stubs` was run (mynos-r0g0.1).",
           "from typing import Literal, overload", "import mynos", ""]
    over = []
    for name, _ in mynos.services():
        try:
            s = mynos.service(name)
        except mynos.Error as e:
            print("stubs: %s: %s" % (name, e), file=sys.stderr)
            continue
        c = _class_name(name)
        out.append("class %s(mynos.Service):" % c)
        out.append("    %r" % (s._summary or name))
        for q in s._requests.values():
            ps = ", ".join("%s: %s" % (n, shape_text(sh)) for n, sh in q.parts)
            out.append("    def %s(self%s) -> %s:" % (q.pyname, ", " + ps if ps else "", shape_text(q.reply)))
            out.append("        %r" % (q.doc or q.name))
            out.append("        ...")
        out.append("")
        over.append((name, c))
    for name, c in over:
        out += ["@overload", "def service(name: Literal[%r], timeout: float | None = None) -> %s: ..." % (name, c)]
    out += ["@overload", "def service(name: str, timeout: float | None = None) -> mynos.Service: ...", ""]
    d = os.path.join(dest, "mynos")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "_services.pyi"), "w") as f:
        f.write("\n".join(out))
    real = os.path.join(os.path.dirname(os.path.abspath(__file__)), "__init__.py")
    with open(os.path.join(d, "__init__.pyi"), "w") as f:
        f.write("# mynos's own, the service() of the services that were running in _services.pyi\n")
        f.write("from ._services import service as service\n")
        f.write("from mynos._system import System as System, Service as Service\n")
        f.write("from mynos._errors import Error as Error, RemoteError as RemoteError, ProtocolError as ProtocolError, "
                "NotFound as NotFound, Denied as Denied, Expired as Expired, Lost as Lost\n")
        f.write("from mynos._serve import caller as caller, safe as safe\n")
        f.write("def services() -> list[tuple[str, int | None]]: ...\n")
        f.write("def serve(name: str, obj: object, protocol: str | None = None, open: bool = False, to: list[str] | None = None) -> object: ...\n")
        f.write("def here() -> System: ...\n")
        f.write("def connect(machine: str, **how: object) -> System: ...\n")
    del real
    print("stubs: %d services in %s" % (len(over), d))


def main(argv):
    if not argv:
        for name, owner in mynos.services():
            print(name)
        return
    if argv[0] in ("-h", "--help", "help"):
        print(__doc__.strip())
        return
    if argv[0] == "trust":
        from ._pair import trust
        sys.exit(trust(argv[1:]))
    if argv[0] == "stubs":
        stubs(argv[1] if len(argv) > 1 else "typings")
        return
    if len(argv) == 1:
        describe(argv[0])
        return
    call(argv[0], argv[1], argv[2:])


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except mynos.Error as e:
        sys.exit("mynos: %s" % e)
    except (ValueError, SyntaxError, TypeError) as e:
        sys.exit("mynos: %s" % e)
