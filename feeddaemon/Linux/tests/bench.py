#!/usr/bin/env python3
"""Synthetic load: N feeds on N/PER_HOST loopback addresses (127.0.x.y, so the same-host politeness gap
only serialises PER_HOST feeds), one fetch cycle from an empty store, then a second one with everything cached.
Usage: bench.py ./feeddaemon [feeds=300] [per_host=5] [items=30]"""
import http.server, json, os, re, socketserver, subprocess, sys, tempfile, threading, time, urllib.request

exe = os.path.abspath(sys.argv[1])
n = int(sys.argv[2]) if len(sys.argv) > 2 else 300
per_host = int(sys.argv[3]) if len(sys.argv) > 3 else 5
items = int(sys.argv[4]) if len(sys.argv) > 4 else 30
PORT = 8097

def feed(i):
    rows = "".join(
        f"<item><title>Item {i}-{k}</title><link>http://example.org/{i}/{k}</link><guid>{i}-{k}</guid>"
        f"<description>{'text ' * 60}</description><pubDate>Wed, 07 Oct 2026 10:00:00 GMT</pubDate></item>"
        for k in range(items))
    return (f'<?xml version="1.0"?><rss version="2.0"><channel><title>Feed {i}</title>'
            f'<link>http://example.org/</link><description>d</description>{rows}</channel></rss>').encode()

class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = feed(int(re.search(r"/f(\d+)\.xml", self.path).group(1)))
        etag = '"v1"'
        if self.headers.get("If-None-Match") == etag:
            self.send_response(304); self.end_headers(); return
        self.send_response(200); self.send_header("ETag", etag)
        self.send_header("Content-Type", "application/rss+xml"); self.send_header("Content-Length", str(len(body)))
        self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass

class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    request_queue_size = 256

threading.Thread(target=S(("0.0.0.0", PORT), H).serve_forever, daemon=True).start()
tmp = tempfile.mkdtemp()
env = dict(os.environ, FEEDDAEMON_DATA=tmp + "/data", FEEDDAEMON_SOCKET=tmp + "/s.sock")
d = subprocess.Popen([exe, "run", "--http", "127.0.0.1:8767"], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    time.sleep(1.5)
    tok = subprocess.check_output([exe, "token", "create", "bench", "5"], env=env).decode().strip()
    feeds = [{"url": f"http://127.0.{1 + i // per_host // 250}.{1 + (i // per_host) % 250}:{PORT}/f{i}.xml"} for i in range(n)]
    req = urllib.request.Request("http://127.0.0.1:8767/rpc", json.dumps({"action": "set_feeds", "feeds": feeds}).encode(),
                                 {"Authorization": "Bearer " + tok})
    urllib.request.urlopen(req).read()
    log = tmp + "/data/feeddaemon.log"
    t0 = time.time(); seen = 0
    while seen < 1 and time.time() - t0 < 600:
        time.sleep(0.5)
        seen = len(re.findall(r"fetched \d+ feed", open(log).read())) if os.path.exists(log) else 0
    print(f"cycle 1 wall: {time.time() - t0:.1f}s")
    for l in open(log).read().splitlines():
        if " fetched " in l: print(l)
    rss = [l for l in open(f"/proc/{d.pid}/status") if l.startswith(("VmHWM", "VmRSS"))]
    print("".join(rss).strip())
    # second cycle: force everything due, all answered with 304
    urllib.request.urlopen(urllib.request.Request("http://127.0.0.1:8767/rpc", json.dumps({"action": "refresh"}).encode(),
                                                  {"Authorization": "Bearer " + tok})).read()
    t0 = time.time()
    while seen < 2 and time.time() - t0 < 600:
        time.sleep(0.5)
        seen = len(re.findall(r"fetched \d+ feed", open(log).read()))
    print(f"cycle 2 wall: {time.time() - t0:.1f}s")
    print([l for l in open(log).read().splitlines() if " fetched " in l][-1])
finally:
    d.terminate(); d.wait()
