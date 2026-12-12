#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""A local site for the in-app web view checks (host/src/test/kotlin/shukan/host/web/WebDeviceChecks.kt).

    python3 -I tools/web-fixture.py [port]      (default 18775; serves on 127.0.0.1 only)

Pages: /wv/page, /wv/bridge, /wv/echo-cookies, /wv/redirect-js, and /cf-test behind a check that
looks like Cloudflare's (403, Server: cloudflare, cf-mitigated: challenge) and passes itself after
1.5 s in a browser, setting a cf_clearance cookie tied to the browser's User-Agent.
"""

import hashlib
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

CHALLENGE = b"""<!DOCTYPE html><html><head><title>Just a moment...</title></head>
<body><p>Checking your browser</p><script>
setTimeout(function () {
  fetch('/cdn-cgi/solve', {method: 'POST', credentials: 'same-origin'}).then(function () { location.reload(); });
}, 1500);
</script></body></html>"""


def token(agent):
    return hashlib.sha256((agent or "").encode()).hexdigest()[:16]


class Handler(BaseHTTPRequestHandler):
    def send(self, body, status=200, content_type="text/html; charset=utf-8", headers=()):
        data = body if isinstance(body, bytes) else body.encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        for name, value in headers:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)

    def cookies(self):
        out = {}
        for part in (self.headers.get("Cookie") or "").split(";"):
            if "=" in part:
                name, value = part.strip().split("=", 1)
                out[name] = value
        return out

    def do_POST(self):
        if urlsplit(self.path).path == "/cdn-cgi/solve":
            agent = self.headers.get("User-Agent")
            return self.send("ok", headers=[("Set-Cookie", f"cf_clearance={token(agent)}; Path=/; Max-Age=3600; HttpOnly")])
        self.send("Not found", 404, "text/plain")

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/cf-test":
            if self.cookies().get("cf_clearance") != token(self.headers.get("User-Agent")):
                return self.send(CHALLENGE, 403, headers=[("Server", "cloudflare"), ("cf-mitigated", "challenge")])
            return self.send("cleared", content_type="text/plain")
        if path == "/wv/page":
            return self.send("<html><head><title>WebView Fixture</title></head><body>"
                             "<script>document.cookie='wvcookie=set-by-js; path=/';</script></body></html>",
                             headers=[("Set-Cookie", "wvserver=1; Path=/")])
        if path == "/wv/bridge":
            return self.send("<html><head><title>Bridge Fixture</title></head><body><script>"
                             "console.log('hello console');"
                             "window.addEventListener('load', function(){ ShukanTest.report(document.title, 42); });"
                             "</script></body></html>")
        if path == "/wv/echo-cookies":
            return self.send("<html><head><title>" + (self.headers.get("Cookie") or "none") + "</title></head></html>")
        if path == "/wv/redirect-js":
            return self.send("<html><head><title>Moving</title></head><body><script>"
                             "setTimeout(function(){ location.href = '/wv/page?moved=1'; }, 200);</script></body></html>")
        self.send("Not found", 404, "text/plain")

    def log_message(self, format, *args):
        sys.stderr.write("%s %s\n" % (self.command, self.path))


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18775
    print(f"web fixture on http://127.0.0.1:{port}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
