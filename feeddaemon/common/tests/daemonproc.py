"""Shared by the Python daemon tests (test_polite.py, test_robust.py): a private feeddaemon in a temp dir,
Linux or Windows, and the local transport to it (Linux: Unix socket, one JSON line; Windows: named pipe,
one message per connection). Import it first: it sets up TMP / DATA / ENV."""
import json, os, shutil, signal, socket, subprocess, sys, tempfile, time

WIN = os.name == "nt"
TMP = tempfile.mkdtemp()
DATA = os.path.join(TMP, "data")
ENV = dict(os.environ, FEEDDAEMON_DATA=DATA)
if WIN:
    PIPE = ENV["FEEDDAEMON_PIPE"] = rf"\\.\pipe\FeedDaemonTest{os.getpid()}"
else:
    SOCK = ENV["FEEDDAEMON_SOCKET"] = os.path.join(TMP, "s.sock")
os.makedirs(DATA)
with open(os.path.join(DATA, "config.json"), "w") as f: f.write('{"allow_private_hosts": true}')  # test feeds are on 127.0.0.1
ERR = os.path.join(TMP, "daemon.err")
proc = None


def _pipe_send(payload, timeout):
    deadline = time.time() + timeout
    while True:   # the pipe is busy (every instance serving) or not created yet: try again until the deadline
        try:
            pipe = open(PIPE, "r+b", buffering=0); break
        except OSError:
            if time.time() > deadline: raise
            time.sleep(0.05)
    with pipe:
        pipe.write(payload)
        reply = b""
        while True:
            try: chunk = pipe.read(1 << 20)
            except OSError: break   # the daemon disconnects after its one reply
            if not chunk: break
            reply += chunk
        return reply.decode("utf-8", "replace")


def send(payload, timeout=5, newline=True):
    """One request as raw bytes -> the reply text ("" = none). Linux adds the newline that ends a request."""
    if WIN: return _pipe_send(payload, timeout)
    s = socket.socket(socket.AF_UNIX); s.settimeout(timeout); s.connect(SOCK)
    s.sendall(payload + (b"\n" if newline else b""))
    try: return s.makefile().readline()
    finally: s.close()


def call(obj, timeout=5):
    return json.loads(send(json.dumps(obj).encode(), timeout))


def alive():
    try: return proc.poll() is None and call({"action": "ping"}).get("ok") is True
    except Exception: return False


def start(binary, *args):
    """Starts `binary run args...` (Windows: console mode, own process group for the Ctrl+Break stop)."""
    global proc
    flags = subprocess.CREATE_NEW_PROCESS_GROUP if WIN else 0
    proc = subprocess.Popen([binary, "run", *args], env=ENV, stdout=subprocess.DEVNULL, stderr=open(ERR, "ab"),
                            creationflags=flags)
    for _ in range(100):
        if alive(): return
        time.sleep(0.1)
    sys.exit("daemon did not start")


def stop(timeout=60):
    """Graceful stop (SIGTERM / Ctrl+Break); returns (exit code, seconds it took)."""
    t0 = time.time()
    proc.send_signal(signal.CTRL_BREAK_EVENT if WIN else signal.SIGTERM)
    try: proc.wait(timeout=timeout)
    except subprocess.TimeoutExpired: proc.kill(); proc.wait()
    return proc.returncode, time.time() - t0


def kill():
    """kill -9 / TerminateProcess."""
    try: proc.kill(); proc.wait()
    except Exception: pass


def err_tail():
    try: return open(ERR, errors="replace").read()[-1500:]
    except OSError: return ""


def cleanup():
    kill()
    shutil.rmtree(TMP, ignore_errors=True)
