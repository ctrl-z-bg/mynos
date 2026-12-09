#!/usr/bin/env python3
"""web-platform-tests for Ariadne: a small server for a WPT checkout (what
the tests need of WPT's own server: the .any.js and .window.js tests'
generated pages, .sub. substitutions, .headers files), and our own
testharnessreport.js: each test's results POSTed back here, then the
browser goes on to /__next, which redirects to the next test of the list
(each test the window's page, as WPT's runners have it: not a frame of a
runner's, whose agent it would share). A test that never reports is
moved past by the driver (run.sh), which asks for /__next itself: the
test that was running is then a timeout.

  serve.py WPT_ROOT PORT LIST RESULTS.jsonl
LIST: a file of test paths, one a line (/dom/nodes/Node-contains.html).
Start at http://HOST:PORT/__next; /__state: done, left, the current test.

WPT's own server, wptserve (the checkout's tools/wptserve, its third-party
modules), when the checkout has it: run beside this one (on PORT + 1000,
with its stash), and given the requests only it can answer: the tests'
Python handlers (.py), .asis files, ?pipe= URLs. This server passes them
on and their answers back."""
import http.client, http.server, json, os, re, sys, threading, time, urllib.parse

ROOT, PORT, LIST, RESULTS = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
TESTS = [l.strip() for l in open(LIST) if l.strip() and not l.startswith("#")]

# reftests (a list of "test<TAB>reference<TAB>kind" lines, reflist.py's):
# each test shown in turn; a script added to them
# says when it is ready (loaded, its fonts, no reftest-wait), the driver
# (reftest.sh) takes the screen then, and the page is sent on
REFTEST = bool(TESTS) and "\t" in TESTS[0]
# (the tests only: their references are rendered by a mainstream engine, gold.py)
PAGES = [line.split("\t")[0] for line in TESTS] if REFTEST else []
ref_state = {"index": 0, "ready": None}
# WPT's testdriver-vendor.js, Ariadne's: test_driver.click as the user's
# click on the element (its press, release and click, their user
# activation: the prelude's __ariadneClick, ARIADNE_TESTDRIVER=1, which
# run.sh sets); set_permission the microphone's (the origin's choice, as
# the window's Allow or Block: __ariadneSetPermission, applied by the
# window's next frame); the rest of testdriver not here (its defaults)
VENDOR_JS = r"""(function () {
  if (typeof window.__ariadneTestDriver !== "function" || !window.__ariadneTestDriver()) return;
  window.test_driver_internal.in_automation = true;
  window.test_driver_internal.click = function (element, coords) {
    return new Promise(function (resolve, reject) {
      try { window.__ariadneClick(element, coords.x, coords.y); } catch (e) { reject(e); return; }
      setTimeout(resolve, 0);
    });
  };
  window.test_driver_internal.set_permission = function (params, context) {
    return new Promise(function (resolve, reject) {
      try { window.__ariadneSetPermission(params.descriptor.name, params.state); } catch (e) { reject(e); return; }
      setTimeout(resolve, 100);
    });
  };
})();
"""
REFTEST_JS = r"""(function () {
  function ready() {
    if (document.documentElement.classList && document.documentElement.classList.contains("reftest-wait")) { setTimeout(ready, 100); return; }
    var go = function () { var x = new XMLHttpRequest(); x.open("POST", "/__ready", true); x.send(location.pathname); setTimeout(poll, 300); };
    var f = document.fonts && document.fonts.ready;
    (f ? f : Promise.resolve()).then(function () { setTimeout(go, 300); });
  }
  function poll() {
    var x = new XMLHttpRequest();
    x.open("GET", "/__wait?u=" + encodeURIComponent(location.pathname), true);
    x.onload = function () { if (x.status === 200 && x.responseText) location.href = x.responseText; else setTimeout(poll, 300); };
    x.onerror = function () { setTimeout(poll, 1000); };
    x.send();
  }
  if (document.readyState === "complete") ready(); else addEventListener("load", ready);
})();
"""

def inject(data, ctype):
    """a reftest's page, with the script that tells it is ready"""
    if not REFTEST or not ctype.startswith(("text/html", "application/xhtml+xml")): return data
    tag = b'<script src="/__reftest.js"></script>' if ctype.startswith("text/html") else \
          b'<script xmlns="http://www.w3.org/1999/xhtml" src="/__reftest.js"/>'
    i = data.lower().rfind(b"</body>")
    if i < 0: i = data.lower().rfind(b"</html>")
    return data[:i] + tag + data[i:] if i >= 0 else data + tag
lock = threading.Lock()
done = {}                      # test path -> its result
state = {"current": None}

REPORT = r"""
// Ariadne's report: as WPT's runners, no results drawn in the page (the
// harness's table: thousands of nodes made for no one); the harness's
// timeouts doubled (QuickJS, under emulation, is slower than the browsers
// they were set for); the results of the test, to the server that served it
setup({ output: false, timeout_multiplier: 2 });
add_completion_callback(function (tests, status) {
  var r = { url: location.pathname + location.search, harness: status.status, message: status.message || "",
            tests: tests.map(function (t) { return { name: t.name, status: t.status, message: t.message || "" }; }) };
  try {
    var x = new XMLHttpRequest();
    x.open("POST", "/__result", false);
    x.send(JSON.stringify(r));
  } catch (e) { console.log("wpt: could not report: " + e); }
  // the next test (a task later: the harness finishes its own work first)
  setTimeout(function () { location.href = "/__next"; }, 0);
});
"""


def any_page(js_path, url_path, kind):
    """the page WPT generates for X.any.js (window) or X.window.js"""
    src = open(js_path, encoding="utf-8", errors="replace").read()
    scripts, title, timeout = [], "", ""
    for line in src.splitlines():
        m = re.match(r"//\s*META:\s*(\w+)=(.*)$", line.strip())
        if not m:
            if line.strip() and not line.strip().startswith("//"): break
            continue
        k, v = m.group(1), m.group(2).strip()
        if k == "script": scripts.append(v)
        elif k == "title": title = v
        elif k == "timeout" and v == "long": timeout = '<meta name="timeout" content="long">'
    base = os.path.basename(js_path)
    inc = "".join('<script src="%s"></script>\n' % s for s in scripts)
    glob = "<script>self.GLOBAL = { isWindow: () => true, isWorker: () => false, isShadowRealm: () => false };</script>\n"
    return ("<!doctype html>\n<meta charset=utf-8>\n%s<title>%s</title>\n%s<script src=/resources/testharness.js></script>\n"
            "<script src=/resources/testharnessreport.js></script>\n%s<div id=log></div>\n<script src=\"%s\"></script>\n"
            % (timeout, title, glob, inc, base)).encode()

def worker_page(url_path):
    base = os.path.basename(url_path).replace(".any.worker.html", ".any.worker.js")
    return ("<!doctype html>\n<meta charset=utf-8>\n<script src=/resources/testharness.js></script>\n"
            "<script src=/resources/testharnessreport.js></script>\n<div id=log></div>\n"
            "<script>fetch_tests_from_worker(new Worker(\"%s\"));</script>\n" % base).encode()

def worker_js(js_path):
    src = open(js_path, encoding="utf-8", errors="replace").read()
    scripts = [m.group(1).strip() for m in re.finditer(r"//\s*META:\s*script=(.*)", src)]
    base = os.path.basename(js_path)
    return ("importScripts(\"/resources/testharness.js\");\n"
            "self.GLOBAL = { isWindow: () => false, isWorker: () => true, isShadowRealm: () => false };\n"
            + "".join("importScripts(\"%s\");\n" % s for s in scripts)
            + "importScripts(\"%s\");\ndone();\n" % base).encode()

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def send(self, code, body, ctype="text/html; charset=utf-8", extra=()):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        for k, v in extra: self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def record(self, test, result):
        with lock:
            if test in done: return
            done[test] = result
            with open(RESULTS, "a") as f: f.write(json.dumps(dict(result, test=test)) + "\n")

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n)
        body = raw.decode("utf-8", "replace")
        path = urllib.parse.urlparse(self.path).path
        if REFTEST and path == "/__ready":
            with lock:
                i = ref_state["index"]
                if i < len(PAGES) and body.strip() == PAGES[i]: ref_state["ready"] = PAGES[i]
            return self.send(200, b"ok", "text/plain")
        if path == "/__result":
            try: r = json.loads(body)
            except ValueError: r = {"url": "?", "harness": 3, "message": "bad report", "tests": []}
            test = r.get("url", "?").split("?")[0]
            self.record(test, r)
            return self.send(200, b"ok", "text/plain")
        if for_wptserve(urllib.parse.urlparse(self.path)):
            # (the body read already: given back to the stream)
            import io
            self.rfile = io.BytesIO(raw)
            return proxy(self, "POST")
        # a test's own POSTs (echo services and the like): their body back
        self.send(200, body.encode(), "text/plain")

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        path = urllib.parse.unquote(u.path)
        if path == "/resources/testdriver-vendor.js":
            return self.send(200, VENDOR_JS.encode(), "text/javascript; charset=utf-8")
        if REFTEST and path == "/__reftest.js":
            return self.send(200, REFTEST_JS.encode(), "text/javascript; charset=utf-8")
        if REFTEST and path == "/__next":
            with lock: i = ref_state["index"]
            return self.send(302, b"", "text/plain", [("Location", PAGES[i] if i < len(PAGES) else "/__done")])
        if REFTEST and path == "/__done":
            return self.send(200, b"<!doctype html><title>Reftests: all done</title><p>All done.")
        if REFTEST and path == "/__wait":
            u = urllib.parse.parse_qs(u.query).get("u", [""])[0]
            with lock:
                i = ref_state["index"]
                shot = u in PAGES[:i] and (i >= len(PAGES) or PAGES[i] != u)
            if not shot: return self.send(204, b"", "text/plain")
            return self.send(200, (PAGES[i] if i < len(PAGES) else "/__done").encode(), "text/plain")
        if REFTEST and path == "/__state":
            with lock:
                i = ref_state["index"]
                st = {"index": i, "total": len(PAGES), "current": PAGES[i] if i < len(PAGES) else None,
                      "ready": ref_state["ready"], "done": i >= len(PAGES)}
            return self.send(200, json.dumps(st).encode(), "application/json")
        if REFTEST and path == "/__shot":
            # the driver has the screen of the page now shown: the next
            with lock:
                ref_state["index"] += 1; ref_state["ready"] = None
            return self.send(200, b"ok", "text/plain")
        if path == "/__next":
            with lock:
                cur = state["current"]
            # the test running had no result: a timeout (the driver moved on)
            if cur is not None and cur not in done:
                self.record(cur, {"url": cur, "harness": 2, "message": "no result (the driver moved on)", "tests": []})
            with lock:
                left = [t for t in TESTS if t not in done]
                state["current"] = left[0] if left else None
            if not left: return self.send(200, b"<!doctype html><title>WPT: all done</title><p>All done.")
            return self.send(302, b"", "text/plain", [("Location", left[0])])
        if path == "/__state":
            with lock:
                left = [t for t in TESTS if t not in done]
            return self.send(200, json.dumps({"done": not left, "current": state["current"], "results": len(done),
                                               "left": len(left)}).encode(), "application/json")
        if path == "/resources/testharnessreport.js":
            return self.send(200, REPORT.encode(), "text/javascript; charset=utf-8")
        fs = os.path.normpath(os.path.join(ROOT, path.lstrip("/")))
        if not fs.startswith(os.path.normpath(ROOT)): return self.send(403, b"no")
        # the generated pages of .any.js and .window.js tests
        if path.endswith(".any.html") and os.path.exists(fs[:-5] + ".js"): return self.send(200, any_page(fs[:-5] + ".js", path, "any"))
        if path.endswith(".window.html") and os.path.exists(fs[:-5] + ".js"): return self.send(200, any_page(fs[:-5] + ".js", path, "window"))
        if path.endswith(".any.worker.html"): return self.send(200, worker_page(path))
        if path.endswith(".any.worker.js") and os.path.exists(fs.replace(".any.worker.js", ".any.js")):
            return self.send(200, worker_js(fs.replace(".any.worker.js", ".any.js")), "text/javascript; charset=utf-8")
        if for_wptserve(u): return proxy(self, "GET")
        if os.path.isdir(fs): fs = os.path.join(fs, "index.html")
        if not os.path.isfile(fs): return self.send(404, b"not found", "text/plain")
        data = open(fs, "rb").read()
        ext = os.path.splitext(fs)[1].lower()
        ctype = {".html": "text/html; charset=utf-8", ".htm": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8",
                 ".css": "text/css", ".json": "application/json", ".svg": "image/svg+xml", ".png": "image/png",
                 ".gif": "image/gif", ".jpg": "image/jpeg", ".txt": "text/plain", ".xml": "application/xml",
                 ".xhtml": "application/xhtml+xml", ".mp3": "audio/mpeg", ".oga": "audio/ogg", ".ogg": "audio/ogg",
                 ".opus": "audio/ogg", ".wav": "audio/wav", ".flac": "audio/flac", ".m4a": "audio/mp4", ".mp4": "video/mp4",
                 ".webm": "video/webm", ".vtt": "text/vtt", ".wasm": "application/wasm"}.get(ext, "application/octet-stream")
        extra = []
        if os.path.exists(fs + ".headers"):
            for line in open(fs + ".headers"):
                if ":" in line:
                    k, v = line.split(":", 1)
                    if k.strip().lower() == "content-type": ctype = v.strip()
                    else: extra.append((k.strip(), v.strip()))
        # .sub. files: the server's substitutions (one host, one port here)
        if ".sub." in os.path.basename(fs):
            data = substitute(data, self.headers.get("Host") or "localhost", self.path)
        # a Range of bytes (RFC 9110 14), as wptserve answers one: 206 and
        # Content-Range; past the end, 416
        rng = re.fullmatch(r"\s*bytes=(\d*)-(\d*)\s*", self.headers.get("Range") or "")
        if rng and (rng.group(1) or rng.group(2)) and ".sub." not in os.path.basename(fs):
            n = len(data)
            if rng.group(1):
                a = int(rng.group(1)); b = min(int(rng.group(2)), n - 1) if rng.group(2) else n - 1
            else:
                a = max(0, n - int(rng.group(2))); b = n - 1
            if a >= n or a > b:
                return self.send(416, b"", ctype, extra + [("Content-Range", "bytes */%d" % n)])
            return self.send(206, data[a:b + 1], ctype, extra + [("Content-Range", "bytes %d-%d/%d" % (a, b, n)), ("Accept-Ranges", "bytes")])
        media = ext in (".mp3", ".oga", ".ogg", ".wav", ".webm", ".mp4", ".m4a", ".flac", ".opus")
        self.send(200, inject(data, ctype.lower()), ctype, extra + ([("Accept-Ranges", "bytes")] if media else []))

def substitute(data, host_header, req_path):
    """wptserve's "sub" pipe, as far as one port and HTTP serve it: the
    request's location, the test domains (www., www1., www2.,
    xn--..., of web-platform.test and not-web-platform.test, which the
    guest's hosts file names), the ports, the query's values, uuid()"""
    import uuid as _uuid, urllib.parse as _up
    hostname = host_header.split(":")[0]
    base = "web-platform.test"
    for b in ("not-web-platform.test", "web-platform.test"):
        if hostname == b or hostname.endswith("." + b): base = b; break
    alt = "not-web-platform.test"
    subs = {"": "", "www": "www.", "www1": "www1.", "www2": "www2.", "天気の良い日": "xn--n8j6ds53lwwkrqhv28a.",
            "élève": "xn--lve-6lad."}
    path, _, query = req_path.partition("?")
    q = _up.parse_qs(query, keep_blank_values=True)
    loc = {"scheme": "http", "host": hostname + ":" + str(PORT), "hostname": hostname, "port": str(PORT),
           "server": "http://" + hostname + ":" + str(PORT), "path": path, "query": ("?" + query) if query else "",
           "pathname": path, "href": "http://" + hostname + ":" + str(PORT) + req_path}
    def one(m):
        e = m.group(1).strip()
        if e == "host": return base
        if e == "uuid()": return str(_uuid.uuid4())
        mm = re.fullmatch(r"location\[(\w+)\]", e)
        if mm: return loc.get(mm.group(1), "")
        mm = re.fullmatch(r"domains\[([^\]]*)\]", e)
        if mm and mm.group(1) in subs: return subs[mm.group(1)] + base
        mm = re.fullmatch(r"hosts\[(alt)?\]\[([^\]]*)\]", e)
        if mm and mm.group(2) in subs: return subs[mm.group(2)] + (alt if mm.group(1) else base)
        mm = re.fullmatch(r"ports\[(http|https|ws|wss|h2)\]\[(\d+)\]", e)
        if mm: return str(PORT)
        mm = re.fullmatch(r"GET\[([^\]]*)\]", e)
        if mm: return (q.get(mm.group(1)) or [""])[0]
        mm = re.fullmatch(r"headers\[([^\]]*)\]", e)
        if mm: return ""
        return m.group(0)
    t = data.decode("utf-8", "replace")
    t = re.sub(r"\{\{([^{}]+)\}\}", one, t)
    return t.encode()

def start_wptserve():
    """WPT's server, from the checkout (None: not there)"""
    tools = os.path.join(ROOT, "tools")
    paths = ([os.path.join(tools, "wptserve")] + [os.path.join(tools, "third_party", d) for d in ("pywebsocket3", "six")]
             + [os.path.join(tools, "third_party", d, "src") for d in ("h2", "hpack", "hyperframe")])
    if not all(os.path.isdir(p) for p in paths): return None
    sys.path[:0] = paths
    try:
        from wptserve import server as ws, stash
    except Exception as e:
        print("serve: wptserve not usable (%s): no Python handlers" % e, file=sys.stderr)
        return None
    # (its manager forked: a forkserver would import this file again)
    import multiprocessing
    global STASH
    STASH = stash.StashServer(("127.0.0.1", 0), authkey=os.urandom(16), mp_context=multiprocessing.get_context("fork"))
    STASH.__enter__()            # (kept: its manager lives while it does)
    # WPT's hosts (the guest's /disk/hosts names them, run.sh writes it):
    # web-platform.test, its subdomains, not-web-platform.test; one port
    from wptserve import config as wc
    import logging
    builder = wc.ConfigBuilder(logging.getLogger("wptserve"), subdomains={"www", "www1", "www2", "天気の良い日", "élève"},
                               not_subdomains={"nonexistent"}, browser_host="web-platform.test",
                               alternate_hosts={"alt": "not-web-platform.test"},
                               # (every scheme's port this one: those not HTTP's do not answer)
                               ports={k: [PORT, PORT] for k in ("http", "https", "http-private", "http-public", "https-private",
                                                                 "https-public", "h2", "ws", "wss", "webtransport-h3")},
                               doc_root=ROOT)
    global CONFIG
    CONFIG = builder.__enter__()
    # (without TLS the builder leaves https's and wss's out: ours, that do not answer)
    for k in ("https", "wss"): CONFIG.ports[k] = [PORT, PORT]
    port = PORT + 1000
    ws.WebTestHttpd(host="127.0.0.1", port=port, doc_root=ROOT, config=CONFIG).start()
    return port

WPTSERVE = start_wptserve()

def for_wptserve(u):
    """a request wptserve answers: all but this server's own (its pages for
    .any.js and .window.js tests, the report), when there is wptserve"""
    return WPTSERVE is not None

def proxy(h, method):
    """the request passed to wptserve, its answer back (as it is)"""
    n = int(h.headers.get("Content-Length") or 0)
    body = h.rfile.read(n) if n else None
    c = http.client.HTTPConnection("127.0.0.1", WPTSERVE, timeout=60)
    try:
        c.putrequest(method, h.path, skip_host=True, skip_accept_encoding=True)
        for k, v in h.headers.items():
            if k.lower() not in ("connection", "keep-alive", "proxy-connection"): c.putheader(k, v)
        c.endheaders(body)
        r = c.getresponse()
        # an event stream: passed on as it comes (EventSource's tests: the
        # events before the stream's end), the connection then closed
        if (r.getheader("Content-Type") or "").lower().startswith("text/event-stream"):
            h.send_response(r.status, r.reason)
            for k, v in r.getheaders():
                if k.lower() not in ("transfer-encoding", "connection", "content-length", "server", "date"): h.send_header(k, v)
            h.send_header("Connection", "close")
            h.end_headers()
            h.close_connection = True
            while True:
                piece = r.read1(65536)
                if not piece: break
                h.wfile.write(piece); h.wfile.flush()
            return
        data = r.read()
        data = inject(data, (r.getheader("Content-Type") or "").lower())
        h.send_response(r.status, r.reason)
        for k, v in r.getheaders():
            if k.lower() not in ("transfer-encoding", "connection", "content-length", "server", "date"): h.send_header(k, v)
        h.send_header("Content-Length", str(len(data)))
        h.end_headers()
        if method != "HEAD": h.wfile.write(data)
    except Exception as e:
        try: h.send_error(502, "wptserve: %s" % e)
        except Exception: pass
    finally:
        c.close()

# any other method (PUT, OPTIONS, a test's own: CHICKEN...): wptserve's
def other_method(self, name):
    if name.startswith("do_") and WPTSERVE is not None:
        return lambda: proxy(self, name[3:])
    raise AttributeError(name)
H.__getattr__ = other_method

http.server.ThreadingHTTPServer.allow_reuse_address = True
http.server.ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
