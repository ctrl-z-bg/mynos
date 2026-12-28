"""session.py FILE...: Python sessions of a guide (">>> " and what they print), each run as it is, on
the machine where this program is; tests/guides/python.py. "session: FILE: ok", or "FAIL" and what came."""
import contextlib, doctest, io, os, re, sys, traceback

def pattern(line):
    """A line of the page: its numbers may be others, "..." is anything."""
    out = []
    for part in re.split(r"(\.\.\.|0x[0-9a-f]+|\d+)", line.rstrip()):
        out.append(".*" if part == "..." else r"[0-9a-fx]+" if part[:1].isdigit() else re.escape(part))
    return "^" + "".join(out) + r"\s*$"

def missing(expected, got):
    """The first line of the page that did not come, in its order; None when all did."""
    lines, i = got.splitlines(), 0
    for e in expected.splitlines():
        if not e.strip(): continue
        p = re.compile(pattern(e))
        while i < len(lines) and not p.match(lines[i]): i += 1
        if i == len(lines): return e
        i += 1
    return None

def main(files):
    sys.path.insert(0, os.getcwd()); sys.argv[0] = ""         # (as in Python's own prompt)
    for f in files:
        names, bad = {"__name__": "__main__"}, None
        for ex in doctest.DocTestParser().get_examples(open(f, encoding="utf-8").read()):
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                try: exec(compile(ex.source, "<page>", "single"), names)
                except Exception as e: print("".join(traceback.format_exception_only(type(e), e)).strip())
            got, want = out.getvalue(), "\n".join(l for l in (ex.want or "").splitlines() if not l.startswith("Traceback"))
            print("| >>> " + "\n| ".join([ex.source.strip()] + got.splitlines()))
            no = missing(want, got)
            if (no is not None or (got.strip() and not want.strip())) and not bad: bad = "%s: the page says %r, it said %r" % (ex.source.strip(), no, got[-600:])
        print("session: %s: %s" % (os.path.basename(f), "FAIL " + bad if bad else "ok"), flush=True)

if __name__ == "__main__": main(sys.argv[1:])
