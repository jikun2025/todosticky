"""Minimal WebDAV server for sync-engine integration testing (no deps).
Serves GET/PUT/PROPFIND/MKCOL under /TodoSticky/. Basic auth: user/pass = dav/davpass.
"""
import base64
import os
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.join(os.path.dirname(__file__), "webroot")
USERS = {"dav": "davpass"}


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _auth(self):
        h = self.headers.get("Authorization", "")
        if not h.startswith("Basic "):
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="d"')
            self.end_headers()
            return False
        u, p = base64.b64decode(h[6:]).decode().split(":", 1)
        if USERS.get(u) != p:
            self.send_response(401)
            self.end_headers()
            return False
        return True

    def _path(self):
        rel = self.path.strip("/").replace("..", "_")
        return os.path.join(ROOT, rel)

    def _read_body(self):
        n = int(self.headers.get("Content-Length", 0) or 0)
        return self.rfile.read(n) if n else b""

    def do_GET(self):
        if not self._auth():
            return
        p = self._path()
        if os.path.isfile(p):
            data = open(p, "rb").read()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        elif os.path.isdir(p):
            self.send_response(200)
            self.end_headers()
        else:
            self.send_response(404)
            self.end_headers()

    def do_PUT(self):
        if not self._auth():
            return
        body = self._read_body()
        p = self._path()
        if not os.path.isdir(os.path.dirname(p)):
            self.send_response(409)
            self.end_headers()
            return
        open(p, "wb").write(body)
        self.send_response(201)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_MKCOL(self):
        if not self._auth():
            return
        self._read_body()
        p = self._path()
        if os.path.isdir(p):
            self.send_response(405)
        else:
            os.makedirs(p, exist_ok=True)
            self.send_response(201)
        self.end_headers()

    def do_PROPFIND(self):
        if not self._auth():
            return
        self._read_body()
        p = self._path()
        if not os.path.isdir(p) and not os.path.isfile(p):
            self.send_response(404)
            self.end_headers()
            return
        xml = ('<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">'
               '<d:response><d:href>%s</d:href><d:propstat><d:prop>'
               '<d:displayname>test</d:displayname></d:prop></d:propstat></d:response>'
               "</d:multistatus>") % self.path
        data = xml.encode()
        self.send_response(207)
        self.send_header("Content-Type", "application/xml")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


if __name__ == "__main__":
    os.makedirs(ROOT, exist_ok=True)
    srv = ThreadingHTTPServer(("127.0.0.1", 8877), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    print("webdav listening on 8877", flush=True)
    import time
    while True:
        time.sleep(1)
