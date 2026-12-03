# An event stream for Ariadne's EventSource tests: ?mode=basic (fields,
# comments, CRLF and CR line ends), lastid (the Last-Event-ID asked with,
# as data), badtype (text/plain), status (a 204)
import time

def main(request, response):
    mode = request.GET.first(b"mode", b"basic")
    if mode == b"slow":
        # (pieces apart in time, the connection kept open)
        response.writer.write_status(200)
        response.writer.write_header(b"Content-Type", b"text/event-stream")
        response.writer.write_header(b"Cache-Control", b"no-store")
        response.writer.end_headers()
        response.writer.write_content(b"data: one\n\n")
        time.sleep(1)
        response.writer.write_content(b"data: tw")
        time.sleep(0.5)
        response.writer.write_content(b"o\n\n")
        time.sleep(20)
        return
    if mode == b"cors":
        allow = request.GET.first(b"allow", b"")
        hs = [(b"Content-Type", b"text/event-stream")]
        if allow:
            hs.append((b"Access-Control-Allow-Origin", allow))
        return (200, hs, b"data: hi " + request.headers.get(b"origin", b"(none)") + b"\n\n")
    last = request.headers.get(b"last-event-id", b"")
    headers = [(b"Content-Type", b"text/event-stream; charset=utf-8"), (b"Cache-Control", b"no-store")]
    if mode == b"badtype":
        return (200, [(b"Content-Type", b"text/plain")], b"data: x\n\n")
    if mode == b"status":
        return (204, headers, b"")
    if mode == b"lastid":
        if last:
            return (200, headers, b"data: again " + last + b"\n\n")
        return (200, headers, b"retry: 200\nid: seven\ndata: first\n\n")
    body = (b"\xef\xbb\xbfdata: a\n\n"
            b": a comment\n"
            b"id: 7\nevent: ping\ndata: b\ndata:c\n\n"
            b"data: d\r\n\r\n"
            b"data: e\rdata\r\r"
            b"data: f\xc3\xa9\n\n"
            b"data: never dispatched")
    return (200, headers, body)
