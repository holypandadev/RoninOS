#!/usr/bin/python3
"""slow-debs.py <port> <file>: serves this folder; while <file> exists a .deb stops halfway."""
import http.server
import os
import sys
import time

port, slow = int(sys.argv[1]), sys.argv[2]


class Handler(http.server.SimpleHTTPRequestHandler):
    def copyfile(self, source, outputfile):
        data = source.read()
        if self.path.endswith(".deb") and os.path.exists(slow):
            outputfile.write(data[: len(data) // 2])
            outputfile.flush()
            while os.path.exists(slow):
                time.sleep(0.1)
            data = data[len(data) // 2 :]
        outputfile.write(data)


http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
