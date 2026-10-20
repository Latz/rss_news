#!/usr/bin/env python3
"""Synthetic load for feeddaemon.exe (console mode): N feeds on N/PER_HOST loopback addresses (127.0.x.y, so the
same-host politeness gap only serialises PER_HOST feeds), one fetch cycle from an empty store, then a second one
with everything answered 304. Prints wall time, the daemon's phase times from its log and its peak working set.
Also times a `status` call during cycle 1 (how long the store lock blocks the pipe).
Usage: python tests/bench.py [feeddaemon.exe] [feeds=300] [per_host=5] [items=30]
(feeds <= 500: the per-app limit)"""
import ctypes, http.server, json, os, re, socketserver, subprocess, sys, tempfile, threading, time
from ctypes import wintypes

exe = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "feeddaemon.exe")
n = int(sys.argv[2]) if len(sys.argv) > 2 else 300
per_host = int(sys.argv[3]) if len(sys.argv) > 3 else 5
items = int(sys.argv[4]) if len(sys.argv) > 4 else 30
PORT = 8097
BS = chr(92)


def feed(i):
    rows = "".join(
        f"<item><title>Item {i}-{k}</title><link>http://example.org/{i}/{k}</link><guid>{i}-{k}</guid>"
        f"<description>{'text ' * 60}</description><pubDate>{time.strftime('%a, %d %b %Y %H:%M:%S GMT', time.gmtime())}</pubDate></item>"
        for k in range(items))
    return (f'<?xml version="1.0"?><rss version="2.0"><channel><title>Feed {i}</title>'
            f'<link>http://example.org/</link><description>d</description>{rows}</channel></rss>').encode()


class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        body = feed(int(re.search(r"/f(\d+)\.xml", self.path).group(1)))
        etag = '"v1"'
        if self.headers.get("If-None-Match") == etag:
            self.send_response(304); self.send_header("Content-Length", "0"); self.end_headers(); return
        self.send_response(200); self.send_header("ETag", etag)
        self.send_header("Content-Type", "application/rss+xml"); self.send_header("Content-Length", str(len(body)))
        self.end_headers(); self.wfile.write(body)

    def log_message(self, *a): pass


class S(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    request_queue_size = 256


def call(pipe, req):
    for _ in range(50):
        try:
            with open(pipe, "r+b", buffering=0) as f:
                f.write(json.dumps(req).encode())
                return json.loads(f.read(256 * 1024))
        except OSError:
            time.sleep(0.1)
    raise RuntimeError("pipe call failed")


class PMC(ctypes.Structure):
    _fields_ = [("cb", wintypes.DWORD), ("PageFaultCount", wintypes.DWORD)] + \
               [(k, ctypes.c_size_t) for k in ("PeakWorkingSetSize", "WorkingSetSize", "QuotaPeakPagedPoolUsage",
                "QuotaPagedPoolUsage", "QuotaPeakNonPagedPoolUsage", "QuotaNonPagedPoolUsage",
                "PagefileUsage", "PeakPagefileUsage")]


def peak_ws_mb(pid):
    k32 = ctypes.windll.kernel32
    k32.OpenProcess.restype = wintypes.HANDLE
    h = k32.OpenProcess(0x1000 | 0x0400, False, pid)  # QUERY_LIMITED_INFORMATION | QUERY_INFORMATION
    pmc = PMC(); pmc.cb = ctypes.sizeof(pmc)
    ctypes.windll.psapi.GetProcessMemoryInfo(wintypes.HANDLE(h), ctypes.byref(pmc), pmc.cb)
    k32.CloseHandle(wintypes.HANDLE(h))
    return pmc.PeakWorkingSetSize / 1048576, pmc.WorkingSetSize / 1048576


threading.Thread(target=S(("0.0.0.0", PORT), H).serve_forever, daemon=True).start()
tmp = tempfile.mkdtemp(prefix="fd_bench_")
data = os.path.join(tmp, "data"); work = os.path.join(tmp, "app")
os.makedirs(data); os.makedirs(work)
pipe = BS + BS + "." + BS + "pipe" + BS + "FeedDaemonBench" + str(os.getpid())
env = dict(os.environ, FEEDDAEMON_DATA=data, FEEDDAEMON_PIPE=pipe)
d = subprocess.Popen([exe, "run"], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
log = os.path.join(data, "feeddaemon.log")


def cycles():
    return re.findall(r".*fetched \d+ feed.*", open(log, encoding="utf-8", errors="replace").read()) if os.path.exists(log) else []


def wait_cycle(count, limit=600):
    t0 = time.time()
    while len(cycles()) < count and time.time() - t0 < limit:
        time.sleep(0.25)
    return time.time() - t0


try:
    assert call(pipe, {"action": "ping"})["ok"]
    r = call(pipe, {"action": "register", "app_id": "bench", "work_dir": work, "interval_minutes": 5})
    assert r["ok"], r
    feeds = [{"url": f"http://127.0.{1 + i // per_host // 250}.{1 + (i // per_host) % 250}:{PORT}/f{i}.xml"} for i in range(n)]
    t0 = time.time()
    assert call(pipe, {"action": "set_feeds", "app_id": "bench", "feeds": feeds})["ok"]
    status_ms = []
    while len(cycles()) < 1 and time.time() - t0 < 600:
        s = time.time(); call(pipe, {"action": "status", "app_id": "bench"}); status_ms.append((time.time() - s) * 1000)
        time.sleep(0.25)
    print(f"cycle 1 wall: {time.time() - t0:.1f}s   status latency during it: max {max(status_ms):.0f} ms, median {sorted(status_ms)[len(status_ms) // 2]:.0f} ms")
    print(cycles()[0])
    print("peak / current working set: %.1f / %.1f MB" % peak_ws_mb(d.pid))
    assert call(pipe, {"action": "refresh", "app_id": "bench"})["ok"]
    print(f"cycle 2 (all 304) wall: {wait_cycle(2):.1f}s")
    print(cycles()[-1])
    print("peak / current working set: %.1f / %.1f MB" % peak_ws_mb(d.pid))
finally:
    d.terminate(); d.wait()
