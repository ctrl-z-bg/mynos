#!/usr/bin/env python3
"""A folder over HTTP, on the host: GET gives a file, PUT writes one.
    putget.py FOLDER PORT      (127.0.0.1: QEMU's guests see it at 10.0.2.2)"""
import http.server
import os
import sys

folder, port = sys.argv[1], int(sys.argv[2])


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kw):
        super().__init__(*args, directory=folder, **kw)

    def do_PUT(self):
        data = self.rfile.read(int(self.headers["Content-Length"]))
        with open(os.path.join(folder, os.path.basename(self.path)), "wb") as f:
            f.write(data)
        self.send_response(204)
        self.end_headers()


http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
