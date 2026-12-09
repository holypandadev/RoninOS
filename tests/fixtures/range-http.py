#!/usr/bin/env python3
"""range-http.py <dir> <port> <log>: a static file server that honours one-range Range requests
(as zsync clients send) and appends "<path> <bytes sent>" to <log> for every response."""
import http.server, os, re, sys

root, port, log = sys.argv[1], int(sys.argv[2]), sys.argv[3]

class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **k):
        super().__init__(*a, directory=root, **k)

    def log_message(self, *a):
        pass

    def sent(self, n):
        with open(log, "a") as f:
            f.write(f"{self.path} {n}\n")

    def do_GET(self):
        path = self.translate_path(self.path)
        if not os.path.isfile(path):
            self.send_error(404)
            self.sent(0)
            return
        data = open(path, "rb").read()
        m = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if m:
            start = int(m.group(1))
            end = int(m.group(2)) if m.group(2) else len(data) - 1
            end = min(end, len(data) - 1)
            if start > end:
                self.send_error(416)
                return
            body = data[start:end + 1]
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(data)}")
        else:
            body = data
            self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
        self.wfile.write(body)
        self.sent(len(body))

http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
