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
Start at http://HOST:PORT/__next; /__state: done, left, the current test."""
import http.server, json, os, re, sys, threading, time, urllib.parse

ROOT, PORT, LIST, RESULTS = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
TESTS = [l.strip() for l in open(LIST) if l.strip() and not l.startswith("#")]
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
        body = self.rfile.read(n).decode("utf-8", "replace")
        path = urllib.parse.urlparse(self.path).path
        if path == "/__result":
            try: r = json.loads(body)
            except ValueError: r = {"url": "?", "harness": 3, "message": "bad report", "tests": []}
            test = r.get("url", "?").split("?")[0]
            self.record(test, r)
            return self.send(200, b"ok", "text/plain")
        # a test's own POSTs (echo services and the like): their body back
        self.send(200, body.encode(), "text/plain")

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        path = urllib.parse.unquote(u.path)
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
        if os.path.isdir(fs): fs = os.path.join(fs, "index.html")
        if not os.path.isfile(fs): return self.send(404, b"not found", "text/plain")
        data = open(fs, "rb").read()
        ext = os.path.splitext(fs)[1].lower()
        ctype = {".html": "text/html; charset=utf-8", ".htm": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8",
                 ".css": "text/css", ".json": "application/json", ".svg": "image/svg+xml", ".png": "image/png",
                 ".gif": "image/gif", ".jpg": "image/jpeg", ".txt": "text/plain", ".xml": "application/xml",
                 ".xhtml": "application/xhtml+xml"}.get(ext, "application/octet-stream")
        extra = []
        if os.path.exists(fs + ".headers"):
            for line in open(fs + ".headers"):
                if ":" in line:
                    k, v = line.split(":", 1)
                    if k.strip().lower() == "content-type": ctype = v.strip()
                    else: extra.append((k.strip(), v.strip()))
        # .sub. files: the server's substitutions (one host, one port here)
        if ".sub." in os.path.basename(fs):
            host = (self.headers.get("Host") or "localhost").split(":")[0]
            t = data.decode("utf-8", "replace")
            t = re.sub(r"\{\{host\}\}", host, t)
            t = re.sub(r"\{\{domains\[[^\]]*\]\}\}", host, t)
            t = re.sub(r"\{\{ports\[http\]\[\d\]\}\}", str(PORT), t)
            t = re.sub(r"\{\{location\[host\]\}\}", host + ":" + str(PORT), t)
            data = t.encode()
        self.send(200, data, ctype, extra)

http.server.ThreadingHTTPServer.allow_reuse_address = True
http.server.ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
