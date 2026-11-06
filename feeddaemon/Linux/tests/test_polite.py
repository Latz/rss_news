#!/usr/bin/env python3
"""Politeness test: does the daemon keep its requests to the feed servers down?
Usage: python3 tests/test_polite.py [path/to/feeddaemon]   (default: ./feeddaemon)
Counts the requests a local feed server receives: one fetch per feed, conditional GET, a minimum gap per host,
no refetch on restart or refresh spam, and a server's Retry-After is never overridden."""
import json, os, signal, socket, subprocess, sys, tempfile, threading, time
import http.server, socketserver

BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "feeddaemon")
TMP = tempfile.mkdtemp()
ENV = dict(os.environ, FEEDDAEMON_DATA=f"{TMP}/data", FEEDDAEMON_SOCKET=f"{TMP}/s.sock")
os.makedirs(f"{TMP}/data"); open(f"{TMP}/data/config.json", "w").write('{"allow_private_hosts": true}')  # test feeds are on 127.0.0.1
PORT = 8097
BASE = f"http://127.0.0.1:{PORT}"
OK_PATHS = ["/cond.xml", "/a.xml", "/b.xml"]
LIMITED = "/limited.xml"
GOOD = b"""<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>http://x/</link><description>d</description>
<item><title>Eins</title><link>http://x/1</link><guid>1</guid></item></channel></rss>"""
log, lock, fails, proc = [], threading.Lock(), [], None   # log: (path, monotonic time, If-None-Match)

class Feed(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        inm = self.headers.get("If-None-Match")
        with lock: log.append((self.path, time.monotonic(), inm))
        if self.path == LIMITED:
            self.send_response(429); self.send_header("Retry-After", "600"); self.send_header("Content-Length", "0"); self.end_headers(); return
        if inm == '"v1"':
            self.send_response(304); self.send_header("Content-Length", "0"); self.end_headers(); return
        self.send_response(200); self.send_header("ETag", '"v1"'); self.send_header("Content-Type", "application/rss+xml")
        self.send_header("Content-Length", str(len(GOOD))); self.end_headers(); self.wfile.write(GOOD)

class TS(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True; allow_reuse_address = True

def check(name, ok, info=""):
    print(("PASS " if ok else "FAIL ") + name + (f"  [{info}]" if info and not ok else ""))
    if not ok: fails.append(name)

def count(path=None, since=0.0):
    with lock: return sum(1 for p, t, _ in log if (path is None or p == path) and t >= since)

def sock(obj):
    s = socket.socket(socket.AF_UNIX); s.settimeout(10); s.connect(ENV["FEEDDAEMON_SOCKET"])
    s.sendall((json.dumps(obj) + "\n").encode())
    try: return json.loads(s.makefile().readline())
    finally: s.close()

def start():
    global proc
    proc = subprocess.Popen([BIN, "run", "--no-http"], env=ENV, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(50):
        try:
            if sock({"action": "ping"}).get("ok"): return
        except OSError: pass
        time.sleep(0.1)
    sys.exit("daemon did not start")

def stop():
    proc.send_signal(signal.SIGTERM)
    try: proc.wait(timeout=30)
    except subprocess.TimeoutExpired: proc.kill(); proc.wait()

def age_states(seconds):
    """Pretends the last check happened `seconds` ago; the Retry-After of the limited feed stays in force."""
    path = f"{TMP}/data/feedstate.json"
    st = json.load(open(path))
    for url, s in st.items():
        s["lastCheckedAt"] -= seconds
        if not url.endswith(LIMITED): s["nextEligibleCheck"] = min(s["nextEligibleCheck"], int(time.time()) - 1)
    json.dump(st, open(path, "w"))

def main():
    threading.Thread(target=TS(("127.0.0.1", PORT), Feed).serve_forever, daemon=True).start()
    start()
    r = sock({"action": "register", "app_id": "pol", "interval_minutes": 5, "feeds": [BASE + p for p in OK_PATHS + [LIMITED]]})
    check("app registered with all feeds in one call", r.get("ok") is True and r.get("feeds") == 4, str(r))
    time.sleep(6)

    # 1. first fetch
    check("each feed is fetched exactly once at first", all(count(p) == 1 for p in OK_PATHS + [LIMITED]),
          str({p: count(p) for p in OK_PATHS + [LIMITED]}))
    with lock: times = sorted(t for _, t, _ in log)
    gaps = [b - a for a, b in zip(times, times[1:])]
    check("feeds of the same host keep >= 0.45 s apart", all(g >= 0.45 for g in gaps), f"min gap {min(gaps, default=9):.2f}s")

    # 1b. feeds added one by one (each add starts its own fetch cycle) still keep the gap on the host
    mark = time.monotonic()
    for i in range(5):
        sock({"action": "subscribe", "app_id": "pol", "url": f"{BASE}/solo{i}.xml"})
    time.sleep(5)
    with lock: solo = sorted(t for p, t, _ in log if p.startswith("/solo"))
    gaps = [b - a for a, b in zip(solo, solo[1:])]
    check("all 5 single subscriptions fetched", len(solo) == 5, str(len(solo)))
    check("single subscriptions keep >= 0.45 s apart across cycles", all(g >= 0.45 for g in gaps),
          "gaps " + ", ".join(f"{g:.2f}" for g in gaps))

    # 2. refresh spam
    mark = time.monotonic()
    for _ in range(20):
        sock({"action": "refresh", "app_id": "pol"}); time.sleep(0.15)
    time.sleep(3)
    check("20 refreshes in 3 s cause no further request", count(since=mark) == 0, f"{count(since=mark)} extra requests")

    # 3. restart
    stop(); mark = time.monotonic(); start(); time.sleep(4)
    check("restart does not refetch feeds that are not due", count(since=mark) == 0, f"{count(since=mark)} requests")

    # 4. conditional GET and Retry-After once a refresh is allowed again
    stop(); age_states(120); mark = time.monotonic(); start()
    sock({"action": "refresh", "app_id": "pol"}); time.sleep(5)
    with lock: after = [(p, inm) for p, t, inm in log if t >= mark]
    check("refresh after a quiet minute refetches the normal feeds", all(any(p == q for q, _ in after) for p in OK_PATHS),
          str(after))
    check("refetch is conditional (If-None-Match sent)", all(inm == '"v1"' for p, inm in after if p in OK_PATHS), str(after))
    check("Retry-After of a 429 feed is not overridden by refresh", all(p != LIMITED for p, _ in after), str(after))

    try: proc.kill()
    except Exception: pass
    print(f"\n{len(fails)} failed" if fails else "\nOK"); sys.exit(1 if fails else 0)

if __name__ == "__main__":
    try: main()
    finally:
        try: proc.kill()
        except Exception: pass
        subprocess.run(["rm", "-rf", TMP])
