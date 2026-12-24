#!/usr/bin/env python3
"""The host's side of the network test (tools/run-tests.sh).

  net-peer.py echo PORT          answer each connection's first line in
                                 capitals, then close (until killed)
  net-peer.py fetch PORT FILE    connect to localhost:PORT (QEMU forwards it
                                 to MyNOS) until it answers, send an HTTP
                                 request, write the answer to FILE
  net-peer.py udpecho PORT       answer each UDP datagram with its bytes in
                                 capitals (until killed)
  net-peer.py https PORT CERT KEY
                                 an HTTPS server with that certificate:
                                 answers each request with "METHOD PATH
                                 BODY-IN-CAPITALS", chunked (until killed)
  net-peer.py telegram PORT      a fake of Telegram's Bot API (telegramd's tests)
  net-peer.py llm PORT           a fake language model provider over HTTP
                                 (llmd's tests, doc/decisions/llm.md): both
                                 Claude's Messages API (POST /v1/messages)
                                 and Chat Completions (POST
                                 /v1/chat/completions), with their headers
                                 and request shapes checked
  net-peer.py ntp PORT SECONDS   an NTP server, its clock SECONDS ahead of
                                 the host's (timed)
  net-peer.py files PORT DIR     the files of DIR over HTTP (GET), as the
                                 packages' repository on GitHub serves
                                 them to pkg (until killed); /redirect/PATH
                                 answers 302 to /PATH, and /redirect2/PATH
                                 302 to /redirect/PATH, as GitHub's
                                 release assets answer with a redirect
  net-peer.py dhcp GROUP PORT    a DHCP server on QEMU's segment
                                 -netdev socket,mcast=GROUP:PORT (Ethernet
                                 frames in UDP datagrams to a multicast
                                 group): 10.0.9.10, .11... to each MAC, in
                                 10.0.9.0/24, no router (until killed)
"""
import json
import re
import socket
import ssl
import sys
import time


def echo(port):
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", port))
    srv.listen(4)
    while True:
        conn, _ = srv.accept()
        with conn:
            data = b""
            while not data.endswith(b"\n"):
                chunk = conn.recv(4096)
                if not chunk:
                    break
                data += chunk
            conn.sendall(data.upper())


def fetch(port, out, seconds=60):
    # QEMU takes the connection before MyNOS is there to, and hands it over
    # later: waited for, not given up and made again. With 5 s an attempt,
    # MyNOS's server, which serves one, now and then took one that had just
    # been given up, and answered nobody (13 boots in 224, 2026-12-24)
    end = time.time() + seconds
    while time.time() < end:
        try:
            with socket.create_connection(("127.0.0.1", port),
                                          timeout=max(1, end - time.time())) as s:
                s.sendall(b"GET / HTTP/1.0\r\n\r\n")
                answer = b""
                while True:
                    chunk = s.recv(4096)
                    if not chunk:
                        break
                    answer += chunk
                if answer:
                    open(out, "wb").write(answer)
                    return
        except OSError:
            pass
        time.sleep(0.5)


def https(port, cert, key):
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key)
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", port))
    srv.listen(4)
    while True:
        raw, _ = srv.accept()
        raw.settimeout(20)
        try:
            with ctx.wrap_socket(raw, server_side=True) as conn:
                data = b""
                while b"\r\n\r\n" not in data:
                    chunk = conn.recv(4096)
                    if not chunk:
                        break
                    data += chunk
                head, _, body = data.partition(b"\r\n\r\n")
                lines = head.decode("latin-1").split("\r\n")
                length = 0
                for line in lines[1:]:
                    name, _, value = line.partition(":")
                    if name.strip().lower() == "content-length":
                        length = int(value)
                while len(body) < length:
                    chunk = conn.recv(4096)
                    if not chunk:
                        break
                    body += chunk
                method, path = (lines[0].split(" ") + ["", ""])[:2]
                answer = ("%s %s " % (method, path)).encode() + body.upper()
                half = len(answer) // 2
                out = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n" \
                      b"Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
                for part in (answer[:half], answer[half:]):
                    out += b"%x\r\n%s\r\n" % (len(part), part)
                conn.sendall(out + b"0\r\n\r\n")
        except (OSError, ssl.SSLError):
            pass                        # a refused handshake: the next one


def udpecho(port):
    srv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    srv.bind(("127.0.0.1", port))
    while True:
        data, peer = srv.recvfrom(65536)
        srv.sendto(data.upper(), peer)


def ntp(port, offset):
    """an NTP server whose clock is [offset] seconds ahead of the host's; to
    each question a forged answer first (another originate time), which a
    client must not take"""
    import struct
    import time
    srv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    srv.bind(("127.0.0.1", port))
    while True:
        data, peer = srv.recvfrom(256)
        if len(data) < 48:
            continue
        def ts(t):
            t += 2208988800
            return struct.pack("!II", int(t), int((t % 1) * 2**32))
        now = time.time() + offset
        head = bytes([0x24, 2, 6, 0xEC]) + bytes(8) + b"TEST" + ts(now)
        srv.sendto(head + b"forgedxx" + ts(now + 1e6) + ts(now + 1e6), peer)
        srv.sendto(head + data[40:48] + ts(now) + ts(time.time() + offset), peer)


KEY = "test-key"


class Bad(Exception):
    """a request a real provider would refuse: (status, kind, message)"""


def read_request(conn):
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = conn.recv(65536)
        if not chunk:
            raise OSError("closed")
        data += chunk
    head, _, body = data.partition(b"\r\n\r\n")
    lines = head.decode("latin-1").split("\r\n")
    headers = {}
    for line in lines[1:]:
        name, _, value = line.partition(":")
        headers[name.strip().lower()] = value.strip()
    length = int(headers.get("content-length", "0"))
    while len(body) < length:
        chunk = conn.recv(65536)
        if not chunk:
            break
        body += chunk
    method, path = (lines[0].split(" ") + ["", ""])[:2]
    return method, path, headers, body


def need(cond, message, status=400, kind="invalid_request_error"):
    if not cond:
        raise Bad(status, kind, message)


def pick(tools, text, name_of):
    """the tool to call: the one named by a "[name] " at the start of the
    request (then the rest is the text), or the first"""
    if text.startswith("["):
        name, _, rest = text[1:].partition("] ")
        for t in tools:
            if name_of(t) == name:
                return t, rest
    return tools[0], text


def fill(schema, text):
    """a tool's input: the request's text if it is a JSON object (each
    property its own value), else each property of the schema set to it"""
    try:
        given = json.loads(text)
        if isinstance(given, dict):
            return given
    except ValueError:
        pass
    return {k: text for k in schema.get("properties", {})}


def last_text(blocks):
    return "".join(b["text"] for b in blocks if b.get("type") == "text")


IMAGE_TYPES = ("image/png", "image/jpeg", "image/gif", "image/webp")


def image_bytes(media, data):
    """a picture's bytes from its Base64, checked; " [TYPE N]" says it"""
    import base64
    need(media in IMAGE_TYPES, "image media type %r" % media)
    try:
        raw = base64.b64decode(data, validate=True)
    except ValueError:
        raise Bad(400, "invalid_request_error", "image data: not Base64")
    need(raw, "image data: empty")
    return " [%s %d]" % (media, len(raw))


def anthropic_image(b):
    src = b.get("source", {})
    need(src.get("type") == "base64", "image source: base64")
    return image_bytes(src.get("media_type"), src.get("data", ""))


def result_text(content):
    """a tool_result's content: a string, or text and image blocks"""
    if isinstance(content, str):
        return content
    need(isinstance(content, list), "tool_result content: a string or a list")
    out = ""
    for b in content:
        need(b.get("type") in ("text", "image"), "tool_result block %r" % b.get("type"))
        out += b["text"] if b["type"] == "text" else anthropic_image(b)
    return out


def anthropic(headers, req):
    """Claude's Messages API: a text that echoes the last user text (and
    the system prompt); with tools, a call of the first one (each
    property of its input set to the last user text), after a
    thinking block that must come back unchanged; after a tool result, a
    text that quotes it"""
    need(headers.get("x-api-key") == KEY, "invalid x-api-key", 401,
         "authentication_error")
    need(headers.get("anthropic-version") == "2026-10-21",
         "anthropic-version missing or unknown")
    need(isinstance(req.get("model"), str), "model: a string")
    need(isinstance(req.get("max_tokens"), int) and req["max_tokens"] > 0,
         "max_tokens: a positive integer")
    if "cache_control" in req:
        need(req["cache_control"] == {"type": "ephemeral"}, "cache_control")
    if isinstance(req.get("system"), list):
        # text blocks, the last one marked for the cache (llmd, mynos-xz8z)
        need(all(b.get("type") == "text" and isinstance(b.get("text"), str)
                 for b in req["system"]), "system: text blocks")
        need(all(b.get("cache_control", {"type": "ephemeral"}) == {"type": "ephemeral"}
                 for b in req["system"]), "system: cache_control")
        req["system"] = "".join(b["text"] for b in req["system"])
    if "fallbacks" in req:
        need("server-side-fallback-2026-07-01" in headers.get("anthropic-beta", ""),
             "fallbacks needs its beta header")
    msgs = req.get("messages")
    need(isinstance(msgs, list) and msgs, "messages: a non-empty list")
    for m in msgs:
        need(m.get("role") in ("user", "assistant"), "role: user or assistant")
        need(isinstance(m.get("content"), list), "content: a list of blocks")
        for b in m["content"]:
            t = b.get("type")
            need(t in ("text", "tool_use", "tool_result", "thinking", "image"),
                 "unknown block type %r" % t)
            if t == "image":
                need(m["role"] == "user", "images in user messages only")
                anthropic_image(b)
            if t == "tool_result":
                result_text(b.get("content"))
            if t == "text":
                need(b.get("text"), "text blocks must be non-empty")
            if t == "tool_use":
                need(isinstance(b.get("input"), dict), "tool_use input: an object")
    for t in req.get("tools", []):
        need(set(t) == {"name", "description", "input_schema"}, "tool fields")
        need(t["input_schema"].get("type") == "object", "input_schema: an object")
    last = msgs[-1]
    need(last["role"] == "user", "the last message must be the user's")
    results = [b for b in last["content"] if b["type"] == "tool_result"]
    if results:
        before = msgs[-2]["content"]
        need({"type": "thinking", "thinking": "", "signature": "sig-1"} in before,
             "thinking blocks must be passed back unchanged")
        uses = [b["id"] for b in before if b["type"] == "tool_use"]
        need(results[0]["tool_use_id"] in uses, "tool_result for an unknown tool_use")
        content = [{"type": "text", "text": "tool said: " + result_text(results[0]["content"])
                    + "".join(anthropic_image(b) for b in last["content"]
                              if b["type"] == "image")}]
        stop = "end_turn"
    elif req.get("tools"):
        tool, text = pick(req["tools"], last_text(last["content"]), lambda t: t["name"])
        content = [{"type": "thinking", "thinking": "", "signature": "sig-1"},
                   {"type": "tool_use", "id": "toolu_1", "name": tool["name"],
                    "input": fill(tool["input_schema"], text)}]
        stop = "tool_use"
    else:
        text = "echo: " + last_text(last["content"]) + "".join(
            anthropic_image(b) for b in last["content"] if b["type"] == "image")
        if req.get("system"):
            text += " (system: %s)" % req["system"]
        content = [{"type": "text", "text": text}]
        stop = "end_turn"
    return {"id": "msg_1", "type": "message", "role": "assistant",
            "model": req["model"], "content": content, "stop_reason": stop,
            "usage": {"input_tokens": 11, "output_tokens": 7}}


def openai_image(part):
    url = part.get("image_url", {}).get("url", "")
    need(url.startswith("data:") and ";base64," in url, "image_url: a data URL")
    media, _, data = url[5:].partition(";base64,")
    return image_bytes(media, data)


def openai(headers, req):
    """Chat Completions, the same answers"""
    auth = headers.get("authorization")
    need(auth is None or auth == "Bearer " + KEY, "Incorrect API key provided",
         401, "invalid_api_key")
    need(isinstance(req.get("model"), str), "model: a string")
    need(isinstance(req.get("max_tokens"), int), "max_tokens: an integer")
    msgs = req.get("messages")
    need(isinstance(msgs, list) and msgs, "messages: a non-empty list")
    for i, m in enumerate(msgs):
        need(m.get("role") in ("system", "user", "assistant", "tool"),
             "unknown role %r" % m.get("role"))
        if m["role"] == "tool":
            need(isinstance(m.get("tool_call_id"), str), "tool: tool_call_id")
            prev = [x for x in msgs[:i] if x["role"] != "tool"][-1]
            need(any(c["id"] == m["tool_call_id"] for c in prev.get("tool_calls", [])),
                 "a tool message must answer the assistant's tool_calls")
        if m["role"] == "user" and isinstance(m.get("content"), list):
            for part in m["content"]:
                need(part.get("type") in ("text", "image_url"), "part %r" % part.get("type"))
                if part["type"] == "image_url":
                    openai_image(part)
        if m["role"] == "assistant":
            for c in m.get("tool_calls", []):
                need(c.get("type") == "function", "tool_calls: functions")
                json.loads(c["function"]["arguments"])
    for t in req.get("tools", []):
        need(t.get("type") == "function", "tools: functions")
        need(t["function"]["parameters"].get("type") == "object", "parameters: object")
    last = msgs[-1]
    message = {"role": "assistant", "content": None}
    # pictures after tool results: a user message of parts, the tool's
    if (last["role"] == "user" and isinstance(last["content"], list)
            and len(msgs) > 1 and msgs[-2]["role"] == "tool"):
        message["content"] = "tool said: " + msgs[-2]["content"] + "".join(
            openai_image(part) if part["type"] == "image_url" else ""
            for part in last["content"])
        finish = "stop"
    elif last["role"] == "tool":
        message["content"] = "tool said: " + last["content"]
        finish = "stop"
    elif isinstance(last["content"], list):
        message["content"] = "echo: " + "".join(
            part["text"] if part["type"] == "text" else openai_image(part)
            for part in last["content"])
        finish = "stop"
    elif req.get("tools"):
        tool, text = pick(req["tools"], last["content"], lambda t: t["function"]["name"])
        message["tool_calls"] = [{
            "id": "call_1", "type": "function",
            "function": {"name": tool["function"]["name"],
                         "arguments": json.dumps(fill(
                             tool["function"]["parameters"], text))}}]
        finish = "tool_calls"
    else:
        message["content"] = "echo: " + last["content"]
        if msgs[0]["role"] == "system":
            message["content"] += " (system: %s)" % msgs[0]["content"]
        finish = "stop"
    return {"id": "chatcmpl-1", "object": "chat.completion", "model": req["model"],
            "choices": [{"index": 0, "message": message, "finish_reason": finish}],
            "usage": {"prompt_tokens": 13, "completion_tokens": 5}}


def llm(port):
    srv = socket.socket()
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", port))
    srv.listen(4)
    while True:
        conn, _ = srv.accept()
        conn.settimeout(20)
        with conn:
            try:
                method, path, headers, body = read_request(conn)
                try:
                    need(method == "POST", "POST only", 405)
                    need(headers.get("content-type") == "application/json",
                         "content-type: application/json")
                    req = json.loads(body)
                    if path == "/v1/messages":
                        status, answer = 200, anthropic(headers, req)
                    elif path == "/v1/chat/completions":
                        status, answer = 200, openai(headers, req)
                    else:
                        raise Bad(404, "not_found_error", "no such path " + path)
                except Bad as e:
                    status, kind, message = e.args
                    answer = {"type": "error",
                              "error": {"type": kind, "message": message}}
                except (ValueError, KeyError, TypeError, IndexError) as e:
                    status = 400
                    answer = {"type": "error", "error": {
                        "type": "invalid_request_error", "message": repr(e)}}
                out = json.dumps(answer).encode()
                conn.sendall(b"HTTP/1.1 %d X\r\nContent-Type: application/json\r\n"
                             b"Content-Length: %d\r\nConnection: close\r\n\r\n"
                             % (status, len(out)) + out)
            except OSError:
                pass


def telegram(port):
    """a fake of Telegram's Bot API, for telegramd (mynos-hhmr.8), token
    "test-token": getUpdates (long polling, at most 3 s here), sendMessage,
    editMessageText, answerCallbackQuery, setMyCommands. The test drives it:
    POST /control/update queues an update (its update_id given here), GET
    /control/calls the methods called so far, with their JSON"""
    import http.server
    import threading
    lock = threading.Condition()
    updates, calls = [], []
    next_id = [100]
    message_id = [1000]

    class Bot(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def answer(self, status, obj):
            out = json.dumps(obj).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(out)))
            self.end_headers()
            self.wfile.write(out)

        def do_GET(self):
            if self.path == "/control/calls":
                with lock:
                    self.answer(200, calls)
            else:
                self.answer(404, {"ok": False, "description": "Not Found"})

        def do_POST(self):
            n = int(self.headers.get("Content-Length", "0"))
            body = json.loads(self.rfile.read(n) or b"{}")
            if self.path == "/control/update":
                with lock:
                    next_id[0] += 1
                    body["update_id"] = next_id[0]
                    updates.append(body)
                    lock.notify_all()
                return self.answer(200, {"ok": True})
            prefix = "/bottest-token/"
            if not self.path.startswith(prefix):
                return self.answer(401, {"ok": False, "description": "Unauthorized"})
            method = self.path[len(prefix):]
            if method == "getUpdates":
                offset = body.get("offset", 0)
                with lock:
                    lock.wait_for(lambda: any(u["update_id"] >= offset for u in updates),
                                  timeout=min(3, body.get("timeout", 0)))
                    result = [u for u in updates if u["update_id"] >= offset]
                return self.answer(200, {"ok": True, "result": result})
            with lock:
                calls.append({"method": method, "body": body})
            if method == "sendMessage":
                if not isinstance(body.get("chat_id"), (int, float)):
                    return self.answer(400, {"ok": False, "description": "chat_id: a number"})
                with lock:
                    message_id[0] += 1
                    calls[-1]["message_id"] = message_id[0]
                    return self.answer(200, {"ok": True, "result": {"message_id": message_id[0]}})
            if method in ("editMessageText", "answerCallbackQuery", "setMyCommands"):
                return self.answer(200, {"ok": True, "result": True})
            return self.answer(404, {"ok": False, "description": "Not Found: method " + method})

    http.server.ThreadingHTTPServer(("127.0.0.1", port), Bot).serve_forever()


def files(port, root):
    import functools
    import http.server

    class Quiet(http.server.SimpleHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            for prefix, to in (("/redirect2/", "/redirect/"), ("/redirect/", "/")):
                if self.path.startswith(prefix):
                    self.send_response(302)
                    self.send_header("Location", to + self.path[len(prefix):])
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
            # an index older than the repository's (pkg's 404 recovery):
            # 2048's archive under a name the repository no longer has
            if re.fullmatch(r"/stale/index(-[0-9.]+)?\.json", self.path):
                import os
                try:
                    with open(os.path.join(root, self.path[len("/stale/"):])) as f:
                        index = json.load(f)
                except OSError:
                    self.send_error(404)
                    return
                for e in index["packages"]:
                    if e["name"] == "2048" and "archive" in e:
                        e["archive"] = "packages/2048-1.0-000000000000.tar"
                body = json.dumps(index).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            super().do_GET()

    handler = functools.partial(Quiet, directory=root)
    http.server.ThreadingHTTPServer(("127.0.0.1", port), handler).serve_forever()


def dhcp(group, port):
    import struct
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind((group, port))
    s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP,
                 socket.inet_aton(group) + socket.inet_aton("127.0.0.1"))
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton("127.0.0.1"))
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_LOOP, 1)
    me_mac = bytes.fromhex("525400000001")
    me_ip = socket.inet_aton("10.0.9.1")
    given = {}

    def csum(b):
        if len(b) % 2:
            b += b"\0"
        t = sum(struct.unpack("!%dH" % (len(b) // 2), b))
        while t >> 16:
            t = (t & 0xFFFF) + (t >> 16)
        return ~t & 0xFFFF

    while True:
        f, _ = s.recvfrom(2048)
        # Ethernet, IPv4, UDP to port 67, BOOTREQUEST with option 53
        if len(f) < 14 + 20 + 8 + 240 or f[12:14] != b"\x08\x00" or f[23] != 17:
            continue
        ihl = (f[14] & 15) * 4
        u = 14 + ihl
        if struct.unpack("!H", f[u + 2:u + 4])[0] != 67:
            continue
        d = f[u + 8:]
        if d[0] != 1 or d[236:240] != b"\x63\x82\x53\x63":
            continue
        xid, chaddr = d[4:8], d[28:34]
        opts, i, kind = d[240:], 0, None
        while i < len(opts) and opts[i] != 255:
            if opts[i] == 0:
                i += 1
                continue
            if opts[i] == 53:
                kind = opts[i + 2]
            i += 2 + opts[i + 1]
        if kind not in (1, 3):              # DISCOVER, REQUEST
            continue
        if chaddr not in given:
            given[chaddr] = socket.inet_aton("10.0.9.%d" % (10 + len(given)))
        yours = given[chaddr]
        options = (bytes([53, 1, 2 if kind == 1 else 5]) + bytes([54, 4]) + me_ip
                   + bytes([51, 4]) + struct.pack("!I", 86400)
                   + bytes([1, 4]) + socket.inet_aton("255.255.255.0") + b"\xff")
        reply = (bytes([2, 1, 6, 0]) + xid + b"\0\0\x80\0" + b"\0" * 4 + yours + me_ip
                 + b"\0" * 4 + chaddr + b"\0" * 10 + b"\0" * 192 + b"\x63\x82\x53\x63" + options)
        udp = struct.pack("!HHHH", 67, 68, 8 + len(reply), 0) + reply
        ip = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(udp), 0, 0, 64, 17, 0,
                         me_ip, b"\xff" * 4)
        ip = ip[:10] + struct.pack("!H", csum(ip)) + ip[12:]
        s.sendto(b"\xff" * 6 + me_mac + b"\x08\x00" + ip + udp, (group, port))
        print("dhcp: %s is %s" % (chaddr.hex(":"), socket.inet_ntoa(yours)), flush=True)


if __name__ == "__main__":
    if sys.argv[1] == "echo":
        echo(int(sys.argv[2]))
    elif sys.argv[1] == "udpecho":
        udpecho(int(sys.argv[2]))
    elif sys.argv[1] == "ntp":
        ntp(int(sys.argv[2]), float(sys.argv[3]))
    elif sys.argv[1] == "llm":
        llm(int(sys.argv[2]))
    elif sys.argv[1] == "telegram":
        telegram(int(sys.argv[2]))
    elif sys.argv[1] == "files":
        files(int(sys.argv[2]), sys.argv[3])
    elif sys.argv[1] == "dhcp":
        dhcp(sys.argv[2], int(sys.argv[3]))
    elif sys.argv[1] == "https":
        https(int(sys.argv[2]), sys.argv[3], sys.argv[4])
    else:
        fetch(int(sys.argv[2]), sys.argv[3])
