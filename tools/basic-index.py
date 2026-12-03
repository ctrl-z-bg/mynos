#!/usr/bin/env python3
"""MyNOS BASIC's manual: its index (packages/basic/doc/appendix-f-index.md),
made from the manual itself.

Usage: tools/basic-index.py           write the index
       tools/basic-index.py --check   exit 1 if the index is not the one
                                      the manual makes (tests/basic/host.sh)

Two parts, as the old manuals' indexes: BASIC's words (the reference's
statements, commands and functions: the tutorial's chapters where they
are used, and their reference chapter), and the topics (the tutorial's
sections, by title).
"""
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
DOC = os.path.join(ROOT, "packages", "basic", "doc")
OUT = os.path.join(DOC, "appendix-f-index.md")


def read(name):
    with open(os.path.join(DOC, name), encoding="utf-8") as f:
        return f.read()


def chapters():
    """The tutorial's chapters: (number, file, title, text)."""
    out = []
    for f in sorted(os.listdir(DOC)):
        m = re.match(r"(\d\d)-.*\.md$", f)
        if m and int(m.group(1)) <= 13:
            text = read(f)
            title = text.split("\n", 1)[0].lstrip("# ").split(". ", 1)[1]
            out.append((int(m.group(1)), f, title, text))
    return out


def reference_file(prefix):
    return next(f for f in sorted(os.listdir(DOC)) if f.endswith(".md") and re.match(prefix, f))


def words():
    """BASIC's words: {name: (shown, reference chapter, its file)}."""
    out = {}
    st = reference_file(r"14-")
    for h in re.findall(r"^### (.+)$", read(st), re.M):
        shown = h.replace(" — Ready.", "").strip()
        name = shown.split(" … ")[0].split(",")[0].strip()
        out.setdefault(name, (shown, 14, st))
    fn = reference_file(r"15-")
    for row in read(fn).split("\n"):
        cells = row.split("|")
        if len(cells) > 2 and cells[1].strip().startswith("`"):
            for item in re.findall(r"`([A-Z$]+)", cells[1]):
                out.setdefault(item, (item, 15, fn))
    return out


def used_in(name, text):
    """Whether a chapter uses the word: in its code, or named in its text."""
    pat = re.compile(r"(?<![A-Za-z$])" + re.escape(name) + r"(?![A-Za-z$])")
    for block in re.findall(r"```(?:basic|session|output)?\n(.*?)```", text, re.S):
        if pat.search(block):
            return True
    return any(pat.search(code) for code in re.findall(r"`([^`\n]+)`", text))


def make():
    chs = chapters()
    lines = ["# Appendix F. Index", "",
             "Made from the manual itself (`tools/basic-index.py`): the numbers are",
             "chapters. In bold, the reference's: the statement's or the function's",
             "own entry.", "", "## BASIC's words", ""]
    ws = words()
    for name in sorted(ws, key=lambda n: n.replace("$", "").lower()):
        shown, ref, ref_file = ws[name]
        uses = [f"[{n}]({f})" for n, f, _, text in chs if used_in(name, text)]
        uses.append(f"**[{ref}]({ref_file})**")
        lines.append(f"- `{shown}` — " + ", ".join(uses))
    lines += ["", "## Topics", ""]
    topics = []
    for n, f, title, text in chs:
        topics.append((title, n, f))
        for h in re.findall(r"^## (.+)$", text, re.M):
            topics.append((h, n, f))
    for t, n, f in sorted(topics, key=lambda x: (x[0].lower().lstrip("`"), x[1])):
        lines.append(f"- {t.replace(chr(96), '')} — [{n}]({f})")
    return "\n".join(lines) + "\n"


def main():
    text = make()
    if "--check" in sys.argv:
        old = open(OUT, encoding="utf-8").read() if os.path.exists(OUT) else ""
        if old != text:
            print("FAIL basic index: packages/basic/doc/appendix-f-index.md is not the manual's (tools/basic-index.py)")
            sys.exit(1)
        print("basic index: ok")
    else:
        with open(OUT, "w", encoding="utf-8") as f:
            f.write(text)


if __name__ == "__main__":
    main()
