#!/usr/bin/env python3
"""Fixtures and server of tools/java-bench (invented content only).

  fixtures.py make FOLDER    write the pages, API answers, images and TLS certificates
  fixtures.py serve FOLDER   serve them on http://127.0.0.1:18794 and https://localhost:18795
"""
import base64
import http.server
import json
import os
import random
import ssl
import subprocess
import sys
import threading

WORDS = ("moon river lantern paper crane winter garden iron silver quiet storm harbor violet "
         "ember glass forest signal letter crown shadow summer thread anchor comet").split()


def words(rng, count):
    return " ".join(rng.choice(WORDS) for _ in range(count))


def page(title, body):
    menu = "".join(f'<li class="menu-item menu-item-{i}"><a href="/genre/{w}" title="{w}">{w}</a></li>'
                   for i, w in enumerate(WORDS * 3))
    scripts = "".join(f"<script>window.widget{i}={{a:{i},b:'{'x' * 300}'}};</script>" for i in range(12))
    return (f"<!DOCTYPE html><html lang=en><head><meta charset=utf-8><title>{title}</title>"
            f"<style>{'.c{margin:0;padding:1px}' * 120}</style>{scripts}</head><body class='page'>"
            f"<nav><ul class=menu>{menu}</ul></nav><main>{body}</main><footer><p>{title}</p></footer></body></html>")


def make(folder):
    rng = random.Random(7)
    os.makedirs(folder, exist_ok=True)

    def write(name, data):
        with open(os.path.join(folder, name), "wb") as f:
            f.write(data if isinstance(data, bytes) else data.encode())

    rows = []
    for i in range(60):
        title = words(rng, 4).title()
        rows.append(
            f'<div class="page-listing-item"><div class="col-6 manga-item" id="post-{i}"><div class="thumb c-image-hover">'
            f'<a href="/series/item-{i}" title="{title}"><img width="175" height="238" data-src="/covers/{i}.jpg" '
            f'src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" class="img-responsive lazyload" alt="{title}"></a></div>'
            f'<div class="item-summary"><h3 class="title h5"><a href="/series/item-{i}">{title}</a></h3>'
            f'<div class="meta-item rating"><span class="score">{rng.random() * 5:.1f}</span></div>'
            + "".join(f'<div class="chapter-item"><span class="chapter"><a href="/series/item-{i}/c{c}">Chapter {c}</a></span>'
                      f'<span class="post-on">{c} hours ago</span></div>' for c in range(2))
            + '</div></div></div>')
    write("list.html", page("Popular &amp; new", "\n".join(rows)
          + '<ul class="pagination"><li><a href="?page=1">1</a></li><li class="next"><a href="?page=2">Next</a></li></ul>'))

    write("search.json", json.dumps({
        "data": [{"id": i, "slug": f"item-{i}", "cover": f"{i}.jpg", "rating": round(rng.random() * 5, 2),
                  "titles": [{"language": l, "name": words(rng, 4) + (" \u6708\u5149" if l == "ja" else "")} for l in ("ja", "en", "fr")],
                  "genres": [{"id": g, "name": WORDS[g]} for g in range(8)], "summary": words(rng, 60),
                  "views": rng.randrange(10**6), "extra": {"nsfw": False, "tags": WORDS[:6]}} for i in range(60)],
        "meta": {"page": 1, "last_page": 9}}, ensure_ascii=False))

    chapters = "".join(
        f'<li class="wp-manga-chapter"><a href="/series/item-1/chapter-{c}">Chapter {c}: {words(rng, 3)}</a>'
        f'<span class="chapter-release-date"><i>March {c % 28 + 1}, {2010 + c % 15}</i></span></li>' for c in range(300, 0, -1))
    write("series.html", page("Series", '<div class="post-title"><h1>Paper Crane</h1></div><div class="summary_image"><img data-src="/covers/1.jpg"></div>'
          '<div class="author-content"><a>A. Author</a><a>B. Artist</a></div><div class="genres-content">'
          + "".join(f"<a>{w}</a>" for w in WORDS[:10]) + '</div><div class="post-status"><div>OnGoing</div></div>'
          '<div class="summary__content">' + "".join(f"<p>{words(rng, 50)}</p>" for _ in range(3)) + f"</div><ul>{chapters}</ul>"))

    images = [{"index": i, "source": f"/page.jpg?n={i}"} for i in range(40)]
    iv = bytes(range(16))
    sealed = subprocess.run(["openssl", "enc", "-aes-128-cbc", "-K", b"0123456789abcdef".hex(), "-iv", iv.hex()],
                            input=json.dumps(images).encode(), stdout=subprocess.PIPE, check=True).stdout
    write("chapter.html", page("Chapter", f'<div id="reader"></div><script>var chapter_data = "{base64.b64encode(iv + sealed).decode()}";</script>'))
    write("scripted.html", page("Chapter", '<div id="reader"></div><script>eval(function(p,n){var s="var images=[";'
          'for(var i=0;i<n;i++){s+=(i?",":"")+"\\"http://127.0.0.1:18794"+p+i+"\\""}return s+"]"}("/page.jpg?n=",40))</script>'))
    write("big.bin", rng.randbytes(4 << 20))

    # The same page as a Brotli answer, and one in Japanese (text that Java keeps in two bytes per character).
    write("brotli.swift", """import Compression; import Foundation
let d = [UInt8](try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
var o = [UInt8](repeating: 0, count: d.count + 4096)
let n = compression_encode_buffer(&o, o.count, d, d.count, nil, COMPRESSION_BROTLI)
try! Data(o[0..<n]).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
""")
    subprocess.run(["xcrun", "swift", os.path.join(folder, "brotli.swift"), os.path.join(folder, "list.html"),
                    os.path.join(folder, "list.html.br")], check=True)
    kana = [chr(c) for c in range(0x3042, 0x3090)]
    japanese = {w: "".join(rng.choice(kana) for _ in range(3)) for w in WORDS}
    text = open(os.path.join(folder, "list.html"), encoding="utf-8").read()
    for word, other in japanese.items():
        text = text.replace(word.title(), other).replace(f">{word}<", f">{other}<")
    write("list-ja.html", text)

    swift = os.path.join(folder, "image.swift")
    write("image.swift", """import CoreGraphics; import Foundation; import ImageIO; import UniformTypeIdentifiers
let w = 1200, h = 1800
let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
var s: UInt64 = 7
func r(_ n: Int) -> CGFloat { s = s &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(Int(s >> 33) % n) }
for _ in 0..<900 { c.setStrokeColor(CGColor(gray: r(100) / 100, alpha: 1)); c.setLineWidth(r(9) + 1); c.move(to: CGPoint(x: r(w), y: r(h))); c.addLine(to: CGPoint(x: r(w), y: r(h))); c.strokePath() }
let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(d, c.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary); CGImageDestinationFinalize(d)
""")
    subprocess.run(["xcrun", "swift", swift, os.path.join(folder, "page.jpg")], check=True)

    def openssl(*args):
        subprocess.run(["openssl", *args], check=True, cwd=folder, capture_output=True)
    write("leaf.ext", "subjectAltName=DNS:localhost\nbasicConstraints=CA:FALSE\n")
    openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem", "-days", "3650", "-subj", "/CN=Bench CA")
    openssl("ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", "leaf.key")
    openssl("req", "-new", "-key", "leaf.key", "-out", "leaf.csr", "-subj", "/CN=localhost")
    openssl("x509", "-req", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial", "-days", "800",
            "-extfile", "leaf.ext", "-out", "leaf.pem")


ROUTES = {"/list.html": ("list.html", "text/html; charset=utf-8"), "/api/search.json": ("search.json", "application/json"),
          "/chapter.html": ("chapter.html", "text/html; charset=utf-8"), "/scripted.html": ("scripted.html", "text/html; charset=utf-8"),
          "/page.jpg": ("page.jpg", "image/jpeg"), "/big.bin": ("big.bin", "application/octet-stream")}


def serve(folder):
    files = {name: open(os.path.join(folder, name), "rb").read() for name, _ in ROUTES.values()}
    files["series.html"] = open(os.path.join(folder, "series.html"), "rb").read()

    class Handler(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def do_GET(self):
            path = self.path.split("?")[0]
            name, kind = ROUTES.get(path, ("series.html", "text/html; charset=utf-8"))
            body = files[name]
            self.send_response(200)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    class Server(http.server.ThreadingHTTPServer):
        request_queue_size = 64
        daemon_threads = True

        def handle_error(self, request, client_address):
            pass

    secure = Server(("127.0.0.1", 18795), Handler)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(os.path.join(folder, "leaf.pem"), os.path.join(folder, "leaf.key"))
    secure.socket = context.wrap_socket(secure.socket, server_side=True, do_handshake_on_connect=False)
    threading.Thread(target=secure.serve_forever, daemon=True).start()
    Server(("127.0.0.1", 18794), Handler).serve_forever()


if __name__ == "__main__":
    {"make": make, "serve": serve}[sys.argv[1]](sys.argv[2])
