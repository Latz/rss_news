#!/usr/bin/env python3
"""Robustness test: hostile input, broken feeds, connection floods, kill -9 recovery.
Usage: python3 test_robust.py path/to/feeddaemon   (Linux binary or feeddaemon.exe)
Every check must leave the daemon alive and answering `ping`. Windows has no HTTP side: those checks are skipped."""
import json, os, socket, subprocess, sys, threading, time
import http.server, socketserver, urllib.request, urllib.error
import daemonproc as d
from daemonproc import alive, WIN

BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "feeddaemon")
HTTP = ("127.0.0.1", 8767)
FEEDPORT = 8098
fails = []

GOOD = """<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>http://x/</link><description>d</description>
<item><title>Eins</title><link>http://x/1</link><guid>1</guid></item></channel></rss>"""

ROUTES = {
    "/good.xml": (200, GOOD.encode(), {}),
    "/garbage.xml": (200, os.urandom(50000), {}),
    "/truncated.xml": (200, GOOD.encode()[:120], {}),
    "/empty.xml": (200, b"", {}),
    "/html.xml": (200, b"<html><body>not a feed</body></html>", {}),
    "/err500.xml": (500, b"boom", {}),
    "/huge.xml": (200, b"<rss><channel>" + b"<item><title>x</title></item>" * 400000 + b"</channel></rss>", {}),
    "/deep.xml": (200, b"<rss><channel>" + b"<a>" * 100000 + b"</channel></rss>", {}),
    "/loop.xml": (302, b"", {"Location": "/loop.xml"}),
    "/badenc.xml": (200, b'<?xml version="1.0" encoding="nonsense"?>' + GOOD.encode()[21:] + b"\xff\xfe", {}),
}

class Feed(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path == "/slow.xml":           # never finishes
            self.send_response(200); self.send_header("Content-Length", "100000"); self.end_headers()
            try:
                for _ in range(60): self.wfile.write(b" "); self.wfile.flush(); time.sleep(1)
            except OSError: pass
            return
        code, body, hdr = ROUTES.get(self.path, (404, b"", {}))
        self.send_response(code)
        for k, v in hdr.items(): self.send_header(k, v)
        self.send_header("Content-Length", str(len(body))); self.end_headers()
        try: self.wfile.write(body)
        except OSError: pass

class TS(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True; allow_reuse_address = True

def check(name, ok, info=""):
    print(("PASS " if ok else "FAIL ") + name + (f"  [{info}]" if info and not ok else ""))
    if not ok: fails.append(name)

def start(): d.start(BIN) if WIN else d.start(BIN, "--http", f"{HTTP[0]}:{HTTP[1]}")

def sock(line, timeout=5, raw=False):
    """Local transport (socket / pipe); raw = bytes sent as they are, without the closing newline."""
    return d.send(line if raw else line.encode(), timeout, newline=not raw)

def rpc(obj, token=None, timeout=5):
    if token is None: return d.call(obj, timeout)
    req = urllib.request.Request(f"http://{HTTP[0]}:{HTTP[1]}/rpc", json.dumps(obj).encode(),
                                 {"Authorization": "Bearer " + token})
    return json.load(urllib.request.urlopen(req, timeout=timeout))

def survives(name, fn):
    try: fn()
    except Exception as e: pass                # an error reply / dropped connection is fine
    time.sleep(0.2)
    ok = alive()
    check(name, ok, "daemon dead or unresponsive afterwards")
    if not ok:
        print(d.err_tail()); start()

def raw_http(payload, wait=0.3):
    s = socket.create_connection(HTTP, timeout=5); s.sendall(payload); time.sleep(wait)
    try: s.recv(4096)
    except OSError: pass
    s.close()

def main():
    srv = TS(("127.0.0.1", FEEDPORT), Feed); threading.Thread(target=srv.serve_forever, daemon=True).start()
    start()
    check("register", rpc({"action": "register", "app_id": "rob", "interval_minutes": 5}).get("ok") is True)
    if not WIN:
        token = subprocess.run([BIN, "token", "create", "rob", "5"], env=d.ENV, capture_output=True, text=True).stdout.strip()
        check("token created", len(token) > 10)

    # --- hostile local input (Unix socket / named pipe)
    survives("socket: invalid JSON", lambda: sock("{not json"))
    survives("socket: empty line", lambda: sock(""))
    survives("socket: unknown action", lambda: sock('{"action":"nope"}'))
    survives("socket: missing action", lambda: sock('{}'))
    survives("socket: wrong types", lambda: sock('{"action":5,"app_id":[1],"after_id":"x","limit":{}}'))
    survives("socket: negative/huge numbers", lambda: sock('{"action":"articles","app_id":"a","after_id":-1,"limit":99999999999999999999}'))
    survives("socket: binary junk", lambda: sock(os.urandom(4096) + b"\n", raw=True))
    survives("socket: 20 MB line without newline", lambda: sock(b"a" * 20_000_000, timeout=5, raw=True))
    survives("socket: deeply nested JSON", lambda: sock("[" * 200000))
    if WIN: survives("pipe: open and close immediately", lambda: [open(d.PIPE, "r+b", buffering=0).close() for _ in range(200)])
    else: survives("socket: connect and close immediately", lambda: [socket.socket(socket.AF_UNIX).connect(d.SOCK) for _ in range(200)])
    survives("socket: invalid app_id", lambda: sock('{"action":"register","app_id":"../../etc/passwd"}'))
    survives("socket: subscribe to bad URLs", lambda: [sock(json.dumps({"action": "subscribe", "url": u}))
                                                       for u in ["", "file:///etc/passwd", "ftp://x", "http://", "javascript:1", "a" * 100000]])

    if not WIN: hostile_http(token)
    api_contract()
    broken_feeds_and_kills()

def hostile_http(token):
    survives("http: garbage request line", lambda: raw_http(b"\x00\xff\xfe garbage\r\n\r\n"))
    survives("http: huge header", lambda: raw_http(b"GET / HTTP/1.1\r\nX: " + b"a" * 5_000_000 + b"\r\n\r\n"))
    survives("http: Content-Length larger than body", lambda: raw_http(b"POST /rpc HTTP/1.1\r\nContent-Length: 999999\r\nAuthorization: Bearer x\r\n\r\n{}"))
    survives("http: huge Content-Length", lambda: raw_http(b"POST /rpc HTTP/1.1\r\nContent-Length: 99999999999999999999\r\n\r\n"))
    survives("http: negative Content-Length", lambda: raw_http(b"POST /rpc HTTP/1.1\r\nContent-Length: -5\r\n\r\n"))
    survives("http: 100000 headers", lambda: raw_http(b"GET /health HTTP/1.1\r\n" + b"X-A: b\r\n" * 100000 + b"\r\n", wait=1))
    survives("http: slowloris (200 half-open requests)", lambda: [socket.create_connection(HTTP).send(b"GET /ev") for _ in range(200)])
    time.sleep(1)
    survives("http: 400 parallel connections (cap is 256)", lambda: [socket.create_connection(HTTP, timeout=2) for _ in range(400)])
    survives("http: bad bearer tokens", lambda: [rpc({"action": "ping"}, t) for t in ["", "x", "A" * 100000, "\x00"]])
    try:
        rpc({"action": "ping"}, "wrong"); check("http: wrong token rejected", False)
    except urllib.error.HTTPError as e: check("http: wrong token rejected", e.code == 401)
    time.sleep(1)
    try: check("http: valid token works after flood", rpc({"action": "ping"}, token).get("ok") is True)
    except Exception as e: check("http: valid token works after flood", False, str(e))
    try: rpc({"action": "ping"}, "wrong"); check("api: 401 body code", False)
    except urllib.error.HTTPError as e: check("api: 401 body code", json.load(e).get("code") == "unauthorized")
    check("api: forbidden code", rpc({"action": "set_config", "retention_days": 1}, token).get("code") == "forbidden")

def api_contract():
    # --- API v1 contract (API.md)
    p = rpc({"action": "ping"})
    check("api: ping has api 1 + capabilities", p.get("api") == 1 and "articles" in p.get("capabilities", []), str(p))
    check("api: unknown action code", rpc({"action": "nope"}).get("code") == "unknown_action")
    check("api: unknown app code", rpc({"action": "list_feeds", "app_id": "ghost"}).get("code") == "not_found")
    rpc({"action": "register", "app_id": "contract"})
    check("api: bad request code", rpc({"action": "subscribe", "app_id": "contract", "url": "ftp://x"}).get("code") == "bad_request")
    if not WIN: check("api: check_feed on unsubscribed feed", rpc({"action": "check_feed", "app_id": "contract", "url": "http://x/"}).get("code") == "not_found")
    rpc({"action": "unregister", "app_id": "contract"})

def broken_feeds_and_kills():
    # --- broken feeds
    base = f"http://127.0.0.1:{FEEDPORT}"
    for p in ROUTES:
        rpc({"action": "subscribe", "app_id": "rob", "url": base + p})
    rpc({"action": "subscribe", "app_id": "rob", "url": base + "/slow.xml"})
    rpc({"action": "subscribe", "app_id": "rob", "url": "http://127.0.0.1:1/refused.xml"})
    rpc({"action": "subscribe", "app_id": "rob", "url": "http://nonexistent.invalid/x.xml"})
    survives("feeds: refresh with 13 broken feeds", lambda: rpc({"action": "refresh", "app_id": "rob"}, timeout=60))
    time.sleep(8)
    check("feeds: daemon alive after broken-feed cycle", alive())
    if not alive():
        print(d.err_tail()); start()
    r = rpc({"action": "articles", "app_id": "rob", "after_id": 0})
    check("feeds: good feed delivered despite broken ones", any(a.get("title") == "Eins" for a in r.get("articles", [])), str(r)[:200])
    if not WIN: check("feeds: memory stays bounded (RSS < 1 GB)", rss_mb(d.proc.pid) < 1024, f"{rss_mb(d.proc.pid):.0f} MB")

    # --- kill -9 during activity, then recovery
    pre = len(rpc({"action": "articles", "app_id": "rob", "after_id": 0}).get("articles", []))
    for _ in range(3):
        rpc({"action": "refresh", "app_id": "rob"}, timeout=30); time.sleep(0.3)
        d.kill()
        start()
    post = len(rpc({"action": "articles", "app_id": "rob", "after_id": 0}).get("articles", []))
    check("kill -9 x3: store intact, no articles lost", post >= pre >= 1, f"{pre} -> {post}")
    check("kill -9: reachable again after the restart (stale socket / pipe)", alive())

    # --- corrupt store
    rc, took = d.stop()
    print(f"     (graceful stop took {took:.1f}s)")
    check("SIGTERM / Ctrl+Break: clean exit within 30 s (systemd kills after 90 s)", rc in (0, -15) and took < 30, f"rc={rc} after {took:.0f}s")
    db = os.path.join(d.DATA, "store.db")
    if os.path.exists(db):
        with open(db, "r+b") as f: f.write(b"\x00" * 64)
        try: start(); check("corrupt store.db: daemon starts or exits cleanly", True)
        except SystemExit: check("corrupt store.db: daemon starts or exits cleanly", d.proc.poll() is not None and d.proc.returncode >= 0, "crashed with signal")
    else:
        print("SKIP corrupt store (no store.db at", db + ")")

    d.kill()


def rss_mb(pid):
    try:
        for l in open(f"/proc/{pid}/status"):
            if l.startswith("VmRSS"): return int(l.split()[1]) / 1024
    except OSError: pass
    return 0

if __name__ == "__main__":
    try:
        main()
        print(f"\n{len(fails)} failed" if fails else "\nOK"); sys.exit(1 if fails else 0)
    finally: d.cleanup()
