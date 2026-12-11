#!/usr/bin/env python3
"""Ariadne's coverage of the web platform (see README in BROWSER-TODO.md's
"Web platform coverage"): the steps after extract.js.

  coverage.py probe CHECKLIST PROBE.js ITEMS.json
      the probe (for /home/user/ariadne-probe.js, run on about:test/js with
      ARIADNE_DEBUG) checking each item exposed on the window
  coverage.py bits LOG BITS.txt
      the probe's answer, from the serial log of that run
  coverage.py report ITEMS.json BITS.txt TITLES.json OUTDIR
      specs.csv and interfaces.csv (items all three engines ship)"""
import csv, collections, json, re, sys

CODES = {"interface": "i", "attribute": "a", "operation": "o", "const": "c", "static": "s", "namespace": "n",
         "nsmember": "m", "iterable": "o", "maplike": "o", "setlike": "o", "async_iterable": "o", "field": "a"}

# the document-and-scripting core (the rest: graphics, media and devices)
CORE = {"html", "dom", "cssom", "cssom-view", "fetch", "url", "encoding", "FileAPI", "xhr", "WebCryptoAPI", "streams",
        "console", "hr-time", "performance-timeline", "user-timing", "navigation-timing", "uievents", "pointerevents",
        "touch-events", "geometry", "intersection-observer", "resize-observer", "IndexedDB", "web-animations",
        "clipboard-apis", "selection-api", "DOM-Parsing", "compression", "css-conditional", "css-font-loading",
        "requestidlecallback", "webidl", "storage", "fullscreen", "css-animations", "css-transitions", "resource-timing",
        "beacon", "page-visibility", "css-fonts", "trusted-types"}

PROBE = """(function () {
  const log = console.log.bind(console);
  if (location.href !== "about:test/js") return;
  const L = %s;
  const inst = {};
  const tryMake = (k, f) => { try { inst[k] = f(); } catch (e) {} };
  tryMake("Document", () => document); tryMake("Window", () => window);
  const div = document.createElement("div");
  for (const k of ["HTMLElement", "HTMLDivElement", "Element", "Node", "EventTarget"]) inst[k] = div;
  tryMake("Text", () => document.createTextNode("x")); tryMake("CharacterData", () => document.createTextNode("x"));
  tryMake("Event", () => new Event("x")); tryMake("CustomEvent", () => new CustomEvent("x"));
  tryMake("MessageEvent", () => new MessageEvent("message"));
  tryMake("Response", () => new Response("")); tryMake("Headers", () => new Headers());
  tryMake("URL", () => new URL("https://a.org/")); tryMake("URLSearchParams", () => new URLSearchParams(""));
  tryMake("AbortController", () => new AbortController()); tryMake("AbortSignal", () => new AbortController().signal);
  tryMake("XMLHttpRequest", () => new XMLHttpRequest()); tryMake("Blob", () => new Blob([]));
  tryMake("File", () => new File([], "f")); tryMake("FormData", () => new FormData());
  tryMake("MessageChannel", () => new MessageChannel()); tryMake("MessagePort", () => new MessageChannel().port1);
  tryMake("Location", () => location); tryMake("History", () => history); tryMake("Navigator", () => navigator);
  tryMake("Performance", () => performance); tryMake("DOMRect", () => new DOMRect(0, 0, 1, 1));
  tryMake("TextEncoder", () => new TextEncoder()); tryMake("TextDecoder", () => new TextDecoder());
  tryMake("DOMParser", () => new DOMParser()); tryMake("Crypto", () => crypto);
  tryMake("IntersectionObserver", () => new IntersectionObserver(() => {}));
  tryMake("CSSStyleDeclaration", () => div.style); tryMake("DOMTokenList", () => div.classList);
  tryMake("Storage", () => localStorage);
  const ctor = n => { try { const c = self[n]; return (typeof c === "function" || (c && typeof c === "object")) ? c : null; } catch (e) { return null; } };
  // an instance of any other interface whose constructor takes a type (an
  // event) or nothing: members kept on the object count (not those whose
  // construction does something: a worker, a connection, a notification)
  const noMake = new Set(["Worker", "SharedWorker", "WebSocket", "EventSource", "Notification", "Audio", "Image", "Option",
                          "XMLHttpRequest", "BroadcastChannel", "AudioContext", "OfflineAudioContext", "RTCPeerConnection"]);
  const instanceOf = i => {
    if (i in inst) return inst[i];
    inst[i] = null;
    const c = ctor(i);
    if (typeof c !== "function" || noMake.has(i)) return null;
    for (const args of [["x"], []]) { try { const o = new c(...args); if (o) { inst[i] = o; break; } } catch (e) {} }
    return inst[i];
  };
  tryMake("UserActivation", () => navigator.userActivation);
  const has = (o, m) => { try { return o != null && m in o; } catch (e) { return false; } };
  const bits = L.map(([k, i, m, global]) => {
    if (k === "i" || k === "n") return ctor(i) ? "1" : "0";
    if (k === "m") return has(ctor(i), m) ? "1" : "0";
    if (global) return has(self, m) ? "1" : "0";
    const c = ctor(i);
    if (k === "c" || k === "s") return has(c, m) ? "1" : "0";
    const o = instanceOf(i);
    if (o && has(o, m)) return "1";
    return c && has(c.prototype, m) ? "1" : "0";
  }).join("");
  for (let i = 0; i < bits.length; i += 900) log("probe-bits " + (i / 900) + " " + bits.slice(i, i + 900));
  log("probe-bits end " + bits.length);
})();
"""

def probe(checklist, out_js, out_items):
    items = [x for x in json.load(open(checklist))["items"] if x["window"]]
    json.dump(items, open(out_items, "w"))
    lst = [[CODES.get(x["kind"], "o"), x["iface"], x["member"] or "", 1 if x.get("global") else 0] for x in items]
    open(out_js, "w").write(PROBE % json.dumps(lst, separators=(",", ":")))

def bits(log, out):
    joined, cur = [], None
    for l in open(log, "rb").read().decode("latin-1").split("\n"):
        m = re.match(r"ariadne +\d+: (\.\.\. )?(.*)", l)
        if not m: continue
        if m.group(1) and cur is not None: cur += m.group(2)
        else:
            if cur: joined.append(cur)
            cur = m.group(2)
    if cur: joined.append(cur)
    chunks = {int(m.group(1)): m.group(2) for j in joined for m in [re.search(r"probe-bits (\d+) ([01]+)$", j)] if m}
    open(out, "w").write("".join(chunks[k] for k in sorted(chunks)))

def report(items_f, bits_f, titles_f, out):
    items, b, titles = json.load(open(items_f)), open(bits_f).read(), json.load(open(titles_f))
    for x, c in zip(items, b): x["have"] = c == "1"
    interop = [x for x in items if x["browsers"] and len(x["browsers"]) == 3]
    area = lambda s: "Document and scripting" if s in CORE else "Graphics, media and devices"
    by_spec = collections.defaultdict(lambda: [0, 0])
    by_if = collections.defaultdict(lambda: {"spec": None, "exists": None, "members": 0, "missing": []})
    for x in interop:
        by_spec[x["spec"]][0] += x["have"]; by_spec[x["spec"]][1] += 1
        e = by_if[x["iface"]]; e["spec"] = e["spec"] or x["spec"]
        if x["kind"] in ("interface", "namespace"): e["exists"] = x["have"]
        else:
            e["members"] += 1
            if not x["have"]: e["missing"].append(x["member"])
    with open(out + "/specs.csv", "w", newline="") as f:
        w = csv.writer(f); w.writerow(["spec", "title", "area", "have", "total"])
        for s, (h, n) in sorted(by_spec.items(), key=lambda kv: -kv[1][1]): w.writerow([s, titles.get(s, s), area(s), h, n])
    with open(out + "/interfaces.csv", "w", newline="") as f:
        w = csv.writer(f); w.writerow(["interface", "spec", "area", "exists", "members", "missing_count", "missing"])
        for k, v in sorted(by_if.items()):
            txt = " ".join(v["missing"])
            if len(txt) > 300: txt = txt[:300].rsplit(" ", 1)[0] + " …"
            ex = "" if v["exists"] is None else ("yes" if v["exists"] else "no")
            w.writerow([k, v["spec"], area(v["spec"]), ex, v["members"], len(v["missing"]), txt])
    have = sum(x["have"] for x in interop)
    print(f"{have} of {len(interop)} ({100 * have / len(interop):.1f}%)")

if __name__ == "__main__":
    {"probe": probe, "bits": bits, "report": report}[sys.argv[1]](*sys.argv[2:])
