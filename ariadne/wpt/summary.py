#!/usr/bin/env python3
"""web-platform-tests' results (serve.py's JSON lines) summed up: per
directory, the subtests passed of those run, the tests whose harness did
not complete; and each test's line, for a diff between runs.

  summary.py RESULTS.jsonl [LIST]   (LIST: the tests asked, to count those with no result)"""
import collections, json, sys

STATUS = {0: "PASS", 1: "FAIL", 2: "TIMEOUT", 3: "NOTRUN", 4: "PRECONDITION_FAILED"}
HARNESS = {0: "OK", 1: "ERROR", 2: "TIMEOUT", 3: "PRECONDITION_FAILED"}
results = {}
for line in open(sys.argv[1]):
    try: r = json.loads(line)
    except ValueError: continue
    results[r["test"]] = r
asked = [l.strip() for l in open(sys.argv[2]) if l.strip() and not l.startswith("#")] if len(sys.argv) > 2 else list(results)
dirs = collections.OrderedDict()
lines = []
for t in asked:
    d = "/".join(t.split("/")[:-1]) or "/"
    s = dirs.setdefault(d, [0, 0, 0, 0])            # subtests passed, subtests, tests, tests not completed
    s[2] += 1
    r = results.get(t)
    if r is None:
        s[3] += 1; lines.append("%-70s NO RESULT" % t); continue
    passed = sum(1 for x in r["tests"] if x["status"] == 0)
    s[0] += passed; s[1] += len(r["tests"])
    if r["harness"] != 0: s[3] += 1
    lines.append("%-70s %s %d/%d%s" % (t, HARNESS.get(r["harness"], "?"), passed, len(r["tests"]),
                                         (" " + r["message"][:100].replace("\n", " ")) if r["harness"] != 0 and r.get("message") else ""))
tp = sum(v[0] for v in dirs.values()); tt = sum(v[1] for v in dirs.values())
print("web-platform-tests: %d of %d subtests pass (%.1f%%), %d tests" % (tp, tt, 100.0 * tp / max(tt, 1), len(asked)))
print()
for d, (p, n, k, bad) in dirs.items():
    print("%-50s %5d/%-5d %5.1f%%  %d tests%s" % (d, p, n, 100.0 * p / max(n, 1), k, (", %d not completed" % bad) if bad else ""))
print()
print("\n".join(lines))
