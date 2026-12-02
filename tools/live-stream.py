#!/usr/bin/env python3
# A live stream for testing internet radio (doc/decisions/media.md, A3): a
# media file served again and again, without end, at a fixed byte rate, as
# Icecast serves a station: a 200 with no Content-Length and no
# Accept-Ranges, the bytes as they "air". Each client starts at the file's
# start; an Ogg file loops as a chain of its links (RFC 3533, 4).
#
# Usage: tools/live-stream.py FILE PORT RATE [--icy]
#   RATE   bytes a second (a 128 kbit/s MP3: 16000)
#   --icy  the status line SHOUTcast sends, "ICY 200 OK"
# Any path serves the stream; the Content-Type is the file's (by its name).
import socketserver, sys, time

TYPES = {".mp3": "audio/mpeg", ".ogg": "audio/ogg", ".opus": "audio/ogg",
         ".aac": "audio/aac", ".flac": "audio/flac"}

def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__ or "usage: live-stream.py FILE PORT RATE [--icy]")
    path, port, rate = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    icy = "--icy" in sys.argv[4:]
    data = open(path, "rb").read()
    ext = path[path.rfind("."):].lower() if "." in path else ""
    ctype = TYPES.get(ext, "application/octet-stream")

    class Handler(socketserver.StreamRequestHandler):
        def handle(self):
            # the request's head, read and ignored (any path, any Range)
            while self.rfile.readline() not in (b"\r\n", b"\n", b""):
                pass
            status = "ICY 200 OK" if icy else "HTTP/1.0 200 OK"
            self.wfile.write(("%s\r\nContent-Type: %s\r\nicy-name: MyNOS test radio\r\n"
                              "Cache-Control: no-cache\r\nConnection: close\r\n\r\n"
                              % (status, ctype)).encode())
            # a second's bytes at a time, on the clock: a client that reads
            # slower is not waited for longer than the socket's buffer
            piece, at, start, sent = max(1, rate // 10), 0, time.monotonic(), 0
            try:
                while True:
                    chunk = data[at:at + piece]
                    if len(chunk) < piece:
                        chunk += data[:piece - len(chunk)]
                    at = (at + piece) % len(data)
                    self.wfile.write(chunk)
                    sent += len(chunk)
                    due = start + sent / rate
                    delay = due - time.monotonic()
                    if delay > 0:
                        time.sleep(delay)
            except (BrokenPipeError, ConnectionResetError):
                pass

    class Server(socketserver.ThreadingTCPServer):
        allow_reuse_address = True
        daemon_threads = True

    with Server(("", port), Handler) as srv:
        print("live-stream: %s at %d bytes/s on port %d%s" % (path, rate, port, " (ICY)" if icy else ""),
              flush=True)
        srv.serve_forever()

if __name__ == "__main__":
    main()
