#!/usr/bin/env python3
"""WPT's reftests under directories of a checkout: a line each, the test,
its reference and the kind ("==" the same rendering, "!=" another), as
the test's first <link rel=match> or <link rel=mismatch> says (paths from
the checkout's root; a reference's href relative to its test).

  reflist.py WPT_ROOT DIR... > LIST"""
import os, re, sys, urllib.parse

root = os.path.abspath(sys.argv[1])
LINK = re.compile(r"<link\b[^>]*\brel\s*=\s*[\"']?(match|mismatch)[\"']?[^>]*>", re.I)
HREF = re.compile(r"\bhref\s*=\s*(\"[^\"]*\"|'[^']*'|[^\s>]+)", re.I)

for d in sys.argv[2:]:
    for dirpath, dirnames, files in os.walk(os.path.join(root, d)):
        dirnames[:] = sorted(x for x in dirnames if x not in ("support", "resources", "reference"))
        for f in sorted(files):
            if not f.endswith((".html", ".htm", ".xht", ".xhtml", ".svg")) or "-ref." in f or f.endswith("-notref.html"):
                continue
            path = os.path.join(dirpath, f)
            try:
                text = open(path, encoding="utf-8", errors="replace").read(20000)
            except OSError:
                continue
            m = LINK.search(text)
            if not m:
                continue
            h = HREF.search(m.group(0))
            if not h:
                continue
            href = h.group(1).strip("\"'")
            url = "/" + os.path.relpath(path, root).replace(os.sep, "/")
            ref = urllib.parse.urljoin(url, href).split("#")[0]
            print("%s\t%s\t%s" % (url, ref, "==" if m.group(1).lower() == "match" else "!="))
