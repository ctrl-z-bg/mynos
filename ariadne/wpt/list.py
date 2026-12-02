#!/usr/bin/env python3
"""The testharness tests of web-platform-tests' directories, as serve.py
serves them: a test path a line.

  list.py WPT_ROOT DIR...    (DIR: dom/nodes, url...: each with its subdirectories)

HTML tests (.html, .htm, .xhtml) that load testharness.js (not reftests,
nor manual ones); X.any.js as X.any.html (the window's scope), X.window.js
as X.window.html. Not in resources/, support/, common/ directories."""
import os, sys

root = sys.argv[1]
out = []
for d in sys.argv[2:]:
    for dirpath, dirnames, files in os.walk(os.path.join(root, d)):
        dirnames[:] = sorted(x for x in dirnames if x not in ("resources", "support", "common", "tools"))
        for f in sorted(files):
            path = os.path.join(dirpath, f)
            rel = "/" + os.path.relpath(path, root)
            if f.endswith(".any.js"): out.append(rel[:-3] + ".html")
            elif f.endswith(".window.js"): out.append(rel[:-3] + ".html")
            elif f.endswith((".html", ".htm", ".xhtml")) and "-manual" not in f and "-ref." not in f:
                try: text = open(path, encoding="utf-8", errors="replace").read()
                except OSError: continue
                if "/resources/testharness.js" in text: out.append(rel)
print("\n".join(out))
