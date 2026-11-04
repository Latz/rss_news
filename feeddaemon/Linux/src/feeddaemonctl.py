#!/usr/bin/python3
"""feeddaemonctl - GNOME control window for the feeddaemon (Linux counterpart of Windows/src/feeddaemonctl.nim).

Shows whether the systemd user service is installed/running, starts/stops/installs/removes it, lists the programs
registered at the daemon and the feeds of the selected one, can trigger "refresh now" and sets the retention.
The daemon is polled over its Unix socket from a background thread, so the window never freezes when the daemon
is down or busy.
"""
import json
import os
import shutil
import socket
import subprocess
import sys
import threading
from datetime import datetime, timezone
from pathlib import Path

ServiceName = "feeddaemon"
Title = "FeedDaemon Control"
PollMs = 3000
SocketTimeout = 2.0
AppDir = Path(__file__).resolve().parent


# -- Paths (same rules as feeddaemon/common.nim) ----------------------------------------------------

def data_dir() -> Path:
    d = os.environ.get("FEEDDAEMON_DATA")
    if d:
        return Path(d)
    x = os.environ.get("XDG_DATA_HOME")
    return (Path(x) if x else Path.home() / ".local" / "share") / "feeddaemon"


def socket_path() -> str:
    s = os.environ.get("FEEDDAEMON_SOCKET")
    if s:
        return s
    r = os.environ.get("XDG_RUNTIME_DIR")
    return str((Path(r) if r else Path("/tmp")) / "feeddaemon.sock")


def http_address() -> str:
    """The daemon's HTTP listen address (config.json "http", default 127.0.0.1:8765), for the token dialog."""
    try:
        cfg = json.loads((data_dir() / "config.json").read_text())
        return "http://" + (cfg.get("http") or "127.0.0.1:8765")
    except (OSError, ValueError, AttributeError):
        return "http://127.0.0.1:8765"


# -- Daemon access ---------------------------------------------------------------------------------

def daemon_call(req: dict) -> dict:
    """One request over the Unix socket; {"ok": False, "error": ...} when the daemon is unreachable."""
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(SocketTimeout)
            s.connect(socket_path())
            s.sendall((json.dumps(req) + "\n").encode())
            buf = b""
            while not buf.endswith(b"\n"):
                chunk = s.recv(65536)
                if not chunk:
                    break
                buf += chunk
        res = json.loads(buf)
        return res if isinstance(res, dict) else {"ok": False, "error": "bad reply"}
    except (OSError, ValueError) as e:
        return {"ok": False, "error": str(e) or "daemon not reachable"}


def poll_daemon(refresh_app: str = "") -> dict:
    res = {"reachable": False, "apps": [], "feeds": {}}
    if not daemon_call({"action": "ping"}).get("ok"):
        return res
    res["reachable"] = True
    cfg = daemon_call({"action": "get_config"})
    if cfg.get("ok"):
        res["retention_days"] = cfg.get("retention_days")
    res["pairs"] = daemon_call({"action": "pair_list"}).get("requests", [])
    if refresh_app:
        daemon_call({"action": "refresh", "app_id": refresh_app})
    st = daemon_call({"action": "status"})
    if st.get("ok"):
        res["apps"] = st.get("apps", [])
        for a in res["apps"]:
            lf = daemon_call({"action": "list_feeds", "app_id": a.get("app_id", "")})
            if lf.get("ok"):
                res["feeds"][a["app_id"]] = lf.get("feeds", [])
    return res


# -- Service state (systemd --user) -----------------------------------------------------------------

def systemctl(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run(["systemctl", "--user", *args], capture_output=True, text=True)


def query_service() -> str:
    """missing | stopped | starting | running | stopping | unknown"""
    try:
        r = systemctl("show", ServiceName, "-p", "LoadState", "-p", "ActiveState")
    except OSError:
        return "unknown"
    props = dict(line.split("=", 1) for line in r.stdout.splitlines() if "=" in line)
    if r.returncode != 0 or not props:
        return "unknown"
    if props.get("LoadState") == "not-found":
        return "missing"
    return {"active": "running", "activating": "starting", "reloading": "running", "deactivating": "stopping",
            "inactive": "stopped", "failed": "stopped"}.get(props.get("ActiveState", ""), "unknown")


def unit_path() -> Path:
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "systemd" / "user" / "feeddaemon.service"


def bin_path() -> Path:
    return Path.home() / ".local" / "bin" / "feeddaemon"


def find_source(name: str) -> Path | None:
    for d in (AppDir, AppDir.parent):
        if (d / name).is_file():
            return d / name
    return None


def service_action(action: str) -> str | None:
    """Runs start/stop/install/uninstall; returns an error message or None."""
    if action in ("start", "stop"):
        r = systemctl(action, ServiceName)
        return r.stderr.strip() or None if r.returncode else None
    if action == "install":
        exe, unit = find_source("feeddaemon"), find_source("feeddaemon.service")
        if not exe or not unit:
            return f"feeddaemon / feeddaemon.service not found next to {AppDir}"
        bin_path().parent.mkdir(parents=True, exist_ok=True)
        unit_path().parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(exe, bin_path())
        bin_path().chmod(0o755)
        shutil.copy2(unit, unit_path())
        systemctl("daemon-reload")
        r = systemctl("enable", "--now", ServiceName)
        return r.stderr.strip() or "could not enable the service" if r.returncode else None
    if action == "uninstall":
        systemctl("disable", "--now", ServiceName)
        for p in (unit_path(), bin_path()):
            p.unlink(missing_ok=True)
        systemctl("daemon-reload")
    return None


# -- Display helpers -------------------------------------------------------------------------------

def local_time(iso: str) -> str:
    if not iso:
        return "-"
    try:
        dt = datetime.strptime(iso, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        return dt.astimezone().strftime("%Y-%m-%d %H:%M:%S")
    except ValueError:
        return iso


def service_text(service: str, reachable: bool) -> str:
    return {
        "missing": "Service not installed" + (" - a daemon answers on the socket (console mode?)" if reachable else ""),
        "stopped": "Service installed, stopped" + (" - a daemon answers on the socket" if reachable else ""),
        "starting": "Service starting...",
        "running": "Service running, daemon answers" if reachable else "Service running, but the socket does not answer",
        "stopping": "Service stopping...",
    }.get(service, "Service state unknown" + (" - daemon answers on the socket" if reachable else ""))


def app_row(a: dict) -> list[str]:
    return [a.get("app_id", ""), "yes" if a.get("authorized", True) else "waiting for register", a.get("last_status", ""),
            local_time(a.get("last_run", "")), str(a.get("last_new", 0)), str(a.get("interval_minutes", "-")), str(a.get("feeds", 0)),
            str(a.get("delivered_up_to", 0)), str(a.get("acked_up_to", 0)), str(a.get("unacked", 0))]


def feed_row(f: dict) -> list[str]:
    status = "disabled" if f.get("disabled") else "errors" if f.get("consecutive_errors", 0) > 0 else "ok"
    return [f.get("name", ""), f.get("url", ""), f"{f['interval_minutes']} min" if "interval_minutes" in f else "-",
            local_time(f.get("last_fetch", "")), "-" if f.get("disabled") else local_time(f.get("next_check", "")),
            str(f.get("articles", 0)),
            str(f["http_status"]) if "http_status" in f else "-", str(f.get("consecutive_errors", 0)), status]


# -- GTK -------------------------------------------------------------------------------------------

def read_log() -> str:
    """Last part of the daemon log: the journal under systemd (the daemon logs only there), else feeddaemon.log."""
    try:
        out = subprocess.run(["journalctl", "--user", "-u", "feeddaemon", "-n", "2000", "--no-pager", "-o", "short-iso"],
                             capture_output=True, text=True, timeout=10).stdout
        if out.strip() and "-- No entries --" not in out:
            return out
    except (OSError, subprocess.SubprocessError):
        pass
    path = data_dir() / "feeddaemon.log"
    try:
        with open(path, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - 65536))
            text = f.read().decode("utf-8", "replace")
        return text.split("\n", 1)[1] if size > 65536 and "\n" in text else text
    except OSError:
        return f"(no log yet: {path})"


def run_gui() -> int:
    import gi
    gi.require_version("Gtk", "4.0")
    gi.require_version("Adw", "1")
    from gi.repository import Adw, Gio, GLib, GObject, Gtk

    class Row(GObject.Object):
        def __init__(self, cells):
            super().__init__()
            self.cells = cells

    def make_view(columns):
        store = Gio.ListStore.new(Row)
        sel = Gtk.SingleSelection(model=store)
        view = Gtk.ColumnView(model=sel, show_row_separators=True, hexpand=True, vexpand=True)
        for i, (name, width) in enumerate(columns):
            factory = Gtk.SignalListItemFactory()
            factory.connect("setup", lambda _f, item: item.set_child(
                Gtk.Label(xalign=0, ellipsize=3, margin_start=6, margin_end=6)))
            factory.connect("bind", lambda _f, item, i=i: item.get_child().set_text(item.get_item().cells[i]))
            col = Gtk.ColumnViewColumn(title=name, factory=factory, resizable=True, fixed_width=width)
            view.append_column(col)
        scroll = Gtk.ScrolledWindow(child=view, hexpand=True, vexpand=True, min_content_height=80)
        return store, sel, scroll

    def set_rows(store, sel, rows, select=-1):
        store.splice(0, store.get_n_items(), [Row(r) for r in rows])
        if select >= 0:
            sel.set_selected(select)

    class Window(Adw.ApplicationWindow):
        def __init__(self, app):
            super().__init__(application=app, title=Title, default_width=900, default_height=560)
            self.service = "unknown"
            self.data = {"reachable": False, "apps": [], "feeds": {}}
            self.selected_app = ""
            self.ret_loaded = False
            self.busy = False
            self.pending_refresh = ""
            self.updating = False
            self.asked_pairs = set()  # pairing codes already shown as a dialog

            self.status_label = Gtk.Label(xalign=0, hexpand=True, ellipsize=3)
            self.buttons = {}
            head = Gtk.Box(spacing=6)
            head.append(self.status_label)
            for key, label in (("start", "Start"), ("stop", "Stop"), ("install", "Install"), ("uninstall", "Uninstall")):
                b = Gtk.Button(label=label)
                b.connect("clicked", lambda _b, k=key: self.on_service(k))
                self.buttons[key] = b
                head.append(b)

            self.apps_store, self.apps_sel, apps_scroll = make_view(
                [("Program", 110), ("Authorized", 110), ("Status", 150), ("Last run", 150), ("New", 45), ("Interval (min)", 100), ("Feeds", 55), ("Delivered", 90), ("Acked", 80), ("Open", 70)])
            self.apps_sel.connect("selection-changed", self.on_app_selected)

            self.refresh_btn = Gtk.Button(label="Refresh now")
            self.refresh_btn.connect("clicked", lambda _b: self.selected_app and self.start_poll(self.selected_app))
            log_btn = Gtk.Button(label="Open log")
            log_btn.connect("clicked", lambda _b: self.open_log())
            folder_btn = Gtk.Button(label="Open data folder")
            folder_btn.connect("clicked", lambda _b: self.open_path(data_dir()))
            self.token_btn = Gtk.Button(label="Create token...")
            self.token_btn.connect("clicked", self.on_create_token)
            self.revoke_btn = Gtk.Button(label="Revoke tokens")
            self.revoke_btn.connect("clicked", self.on_revoke_tokens)
            self.ret_spin = Gtk.SpinButton.new_with_range(0, 3650, 1)
            self.ret_save = Gtk.Button(label="Save")
            self.ret_save.connect("clicked", self.on_save_retention)
            bar = Gtk.Box(spacing=6)
            for w in (self.refresh_btn, log_btn, folder_btn, self.token_btn, self.revoke_btn):
                bar.append(w)
            bar.append(Gtk.Label(label="Keep headlines for (days, 0 = forever):", hexpand=True, xalign=1))
            bar.append(self.ret_spin)
            bar.append(self.ret_save)

            self.token_entry = Gtk.Entry(text="newsboard", width_chars=16, max_length=32)
            self.token_create = Gtk.Button(label="Create token")
            self.token_create.connect("clicked", self.on_token_create)
            self.token_revoke = Gtk.Button(label="Revoke token")
            self.token_revoke.connect("clicked", self.on_token_revoke)
            tokens = Gtk.Box(spacing=6)
            tokens.append(Gtk.Label(label="Access token for program:"))
            for w in (self.token_entry, self.token_create, self.token_revoke):
                tokens.append(w)

            self.feeds_label = Gtk.Label(label="Feeds", xalign=0)
            self.feeds_store, self.feeds_sel, feeds_scroll = make_view(
                [("Name", 160), ("URL", 330), ("Interval", 70), ("Last fetch", 150), ("Next poll", 150), ("Articles", 70), ("HTTP", 50), ("Errors", 60),
                 ("Status", 70)])

            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, margin_top=10, margin_bottom=10,
                          margin_start=10, margin_end=10)
            box.append(head)
            box.append(Gtk.Label(label="Registered programs", xalign=0))
            box.append(apps_scroll)
            box.append(bar)
            box.append(tokens)
            box.append(self.feeds_label)
            box.append(feeds_scroll)
            view = Adw.ToolbarView(content=box)
            view.add_top_bar(Adw.HeaderBar())
            self.set_content(view)

            self.service = query_service()
            self.update_buttons()
            self.start_poll()
            GLib.timeout_add(PollMs, self.on_timer)

        # -- polling
        def start_poll(self, refresh_app=""):
            if self.busy:
                if refresh_app:
                    self.pending_refresh = refresh_app
                return
            self.busy = True
            threading.Thread(target=self.poll_thread, args=(refresh_app,), daemon=True).start()

        def poll_thread(self, refresh_app):
            res = poll_daemon(refresh_app)
            svc = query_service()
            GLib.idle_add(self.apply_result, res, svc)

        def on_timer(self):
            self.start_poll()
            return True

        def apply_result(self, res, svc):
            self.busy = False
            self.data, self.service = res, svc
            if not self.ret_loaded and res.get("retention_days") is not None:
                self.ret_loaded = True
                self.ret_spin.set_value(res["retention_days"])
            apps = res["apps"]
            ids = [a.get("app_id", "") for a in apps]
            if self.selected_app not in ids:
                self.selected_app = ids[0] if ids else ""
            self.updating = True
            set_rows(self.apps_store, self.apps_sel, [app_row(a) for a in apps],
                     ids.index(self.selected_app) if self.selected_app else -1)
            self.updating = False
            self.fill_feeds()
            self.update_buttons()
            for pair in res.get("pairs", []):
                if pair.get("code") not in self.asked_pairs:
                    self.asked_pairs.add(pair.get("code"))
                    self.ask_pairing(pair)
            if self.pending_refresh:
                app, self.pending_refresh = self.pending_refresh, ""
                self.start_poll(app)
            return False

        # -- view updates
        def fill_feeds(self):
            feeds = self.data["feeds"].get(self.selected_app, [])
            set_rows(self.feeds_store, self.feeds_sel, [feed_row(f) for f in feeds])
            self.feeds_label.set_text(f"Feeds of {self.selected_app}" if self.selected_app else "Feeds")

        def update_buttons(self):
            reachable = self.data["reachable"]
            s = self.service
            self.buttons["start"].set_sensitive(s == "stopped")
            self.buttons["stop"].set_sensitive(s in ("running", "starting"))
            self.buttons["install"].set_sensitive(s == "missing")
            self.buttons["uninstall"].set_sensitive(s in ("stopped", "running"))
            self.refresh_btn.set_sensitive(bool(self.selected_app) and reachable)
            self.token_btn.set_sensitive(reachable)
            self.revoke_btn.set_sensitive(bool(self.selected_app) and reachable)
            self.ret_spin.set_sensitive(reachable)
            self.ret_save.set_sensitive(reachable)
            self.token_create.set_sensitive(reachable)
            self.token_revoke.set_sensitive(reachable)
            self.status_label.set_text(service_text(s, reachable))

        def on_app_selected(self, sel, _pos, _n):
            if self.updating:
                return
            row = sel.get_selected_item()
            if row is not None:
                self.selected_app = row.cells[0]
                self.token_entry.set_text(self.selected_app)
                self.fill_feeds()
                self.update_buttons()

        # -- actions
        def message(self, text, heading=Title):
            dlg = Adw.AlertDialog(heading=heading, body=text)
            dlg.add_response("ok", "OK")
            dlg.present(self)

        def on_service(self, action):
            if action == "uninstall":
                dlg = Adw.AlertDialog(heading=Title, body="Stop and remove the FeedDaemon service?")
                dlg.add_response("no", "Cancel")
                dlg.add_response("yes", "Remove")
                dlg.set_response_appearance("yes", Adw.ResponseAppearance.DESTRUCTIVE)
                dlg.connect("response", lambda _d, r: r == "yes" and self.run_service(action))
                dlg.present(self)
            else:
                self.run_service(action)

        def run_service(self, action):
            def work():
                err = service_action(action)
                GLib.idle_add(self.service_done, err)
            threading.Thread(target=work, daemon=True).start()

        def service_done(self, err):
            if err:
                self.message(err)
            GLib.timeout_add(1000, lambda: self.start_poll() or False)
            return False

        def open_log(self):
            """Non-modal window that follows the log every second; a second click just raises it."""
            if getattr(self, "log_win", None):
                self.log_win.present()
                return
            view = Gtk.TextView(editable=False, cursor_visible=False, monospace=True, bottom_margin=6)
            scroll = Gtk.ScrolledWindow(child=view, overlay_scrolling=False, vscrollbar_policy=Gtk.PolicyType.ALWAYS)
            win = Gtk.Window(title="FeedDaemon log", default_width=800, default_height=500, child=scroll, transient_for=self)
            self.log_win, self.log_text, self.log_busy = win, "", False
            # "changed" fires once new lines are laid out (the height grew): jump to the newest line then
            scroll.get_vadjustment().connect("changed", lambda adj: adj.set_value(adj.get_upper() - adj.get_page_size()))

            def apply(text):
                self.log_busy = False
                if not self.log_win or text == self.log_text:
                    return
                self.log_text = text
                view.get_buffer().set_text(text)

            def tick():
                if not self.log_win:
                    return False
                if not self.log_busy:  # journalctl can be slow: read off the main thread
                    self.log_busy = True
                    threading.Thread(target=lambda: GLib.idle_add(apply, read_log()), daemon=True).start()
                return True

            def closed(_w):
                self.log_win = None
                return False

            win.connect("close-request", closed)
            win.present()
            tick()
            GLib.timeout_add(1000, tick)

        def open_path(self, p):
            try:
                subprocess.Popen(["xdg-open", str(p)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            except OSError as e:
                self.message(f"Could not open {p}: {e}")

        def on_token_create(self, _b):
            app_id = self.token_entry.get_text().strip()

            def work():
                r = daemon_call({"action": "create_token", "app_id": app_id})
                GLib.idle_add(self.token_created, app_id, r)
            threading.Thread(target=work, daemon=True).start()

        def token_created(self, app_id, r):
            if not r.get("ok"):
                self.message("Could not create the token: " + str(r.get("error", "daemon not reachable")))
                return False
            token = r["token"]
            dlg = Adw.AlertDialog(
                heading=f"Token for {app_id}",
                body=f"Shown only now. Enter it in the client (newsboard: Settings > FeedDaemon) together with the address "
                     f"{http_address()}:\n\n{token}")
            dlg.set_body_use_markup(False)
            dlg.add_response("copy", "Copy")
            dlg.add_response("ok", "Close")
            dlg.connect("response", lambda _d, resp: resp == "copy" and
                        self.get_display().get_clipboard().set(token))
            dlg.present(self)
            return False

        def on_token_revoke(self, _b):
            app_id = self.token_entry.get_text().strip()
            dlg = Adw.AlertDialog(heading=Title, body=f"Revoke all tokens of {app_id}? Clients using them are locked out.")
            dlg.add_response("no", "Cancel")
            dlg.add_response("yes", "Revoke")
            dlg.set_response_appearance("yes", Adw.ResponseAppearance.DESTRUCTIVE)

            def work():
                r = daemon_call({"action": "revoke_token", "app_id": app_id})
                GLib.idle_add(self.message, f"Revoked {r['revoked']} token(s) of {app_id}." if r.get("ok")
                              else "Could not revoke: " + str(r.get("error", "daemon not reachable")))
            dlg.connect("response", lambda _d, resp: resp == "yes" and threading.Thread(target=work, daemon=True).start())
            dlg.present(self)

        def on_create_token(self, _b):
            name = Gtk.Entry(placeholder_text="app id, e.g. winpc", activates_default=True)
            interval = Gtk.SpinButton.new_with_range(1, 1440, 1)
            interval.set_value(15)
            box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
            box.append(name)
            row = Gtk.Box(spacing=6)
            row.append(Gtk.Label(label="Fetch interval (minutes):", xalign=0, hexpand=True))
            row.append(interval)
            box.append(row)
            dlg = Adw.AlertDialog(heading="Create token",
                                  body="Bearer token for a remote client (e.g. the Windows PC). "
                                       "Creates the app if it does not exist.")
            dlg.set_extra_child(box)
            dlg.add_response("cancel", "Cancel")
            dlg.add_response("create", "Create")
            dlg.set_response_appearance("create", Adw.ResponseAppearance.SUGGESTED)
            dlg.set_default_response("create")

            def done(_d, resp):
                if resp != "create":
                    return
                r = daemon_call({"action": "create_token", "app_id": name.get_text().strip(),
                                 "interval_minutes": interval.get_value_as_int()})
                if r.get("ok"):
                    self.selected_app = r["app_id"]
                    self.show_token(r["app_id"], r["token"])
                    self.start_poll()
                else:
                    self.message("Could not create token: " + str(r.get("error", "daemon not reachable")))
            dlg.connect("response", done)
            dlg.present(self)

        def ask_pairing(self, pair):
            """A client asked for a token: allow (creates it, the client collects it itself) or deny."""
            app = pair.get("app_id", "")
            who = "all programs (monitor)" if app == "*" else app
            name = pair.get("client_name", "")
            interval = Gtk.SpinButton.new_with_range(5, 1440, 1)
            interval.set_value(15)
            row = Gtk.Box(spacing=6)
            row.append(Gtk.Label(label="Fetch interval (minutes):", xalign=0, hexpand=True))
            row.append(interval)
            dlg = Adw.AlertDialog(heading="Access request",
                                  body=f"{who} on {pair.get('ip', '?')}{f' ({name})' if name else ''} asks for access.\n\n"
                                       f"Code: {pair.get('code', '')}\n\nAllow only if the client shows the same code.")
            if app != "*":
                dlg.set_extra_child(row)
            dlg.add_response("deny", "Deny")
            dlg.add_response("allow", "Allow")
            dlg.set_response_appearance("allow", Adw.ResponseAppearance.SUGGESTED)
            dlg.set_response_appearance("deny", Adw.ResponseAppearance.DESTRUCTIVE)
            dlg.set_close_response("deny")

            def done(_d, resp):
                r = daemon_call({"action": "pair_answer", "code": pair.get("code", ""), "approve": resp == "allow",
                                 "interval_minutes": interval.get_value_as_int()})
                if not r.get("ok"):
                    self.message("Could not answer: " + str(r.get("error", "daemon not reachable")))
                self.start_poll()
            dlg.connect("response", done)
            dlg.present(self)

        def show_token(self, app, token):
            entry = Gtk.Entry(text=token, editable=False, width_chars=50)
            dlg = Adw.AlertDialog(heading=f"Token for {app}",
                                  body="Copy it now; use it as 'Authorization: Bearer <token>'. It is also stored in registry.json.")
            dlg.set_extra_child(entry)
            dlg.add_response("copy", "Copy")
            dlg.add_response("ok", "Close")
            dlg.connect("response", lambda _d, r: r == "copy" and self.get_clipboard().set(token))
            dlg.present(self)

        def on_revoke_tokens(self, _b):
            app = self.selected_app
            dlg = Adw.AlertDialog(heading=Title, body=f"Revoke all tokens of '{app}'? Remote clients using them lose access.")
            dlg.add_response("no", "Cancel")
            dlg.add_response("yes", "Revoke")
            dlg.set_response_appearance("yes", Adw.ResponseAppearance.DESTRUCTIVE)

            def done(_d, resp):
                if resp == "yes":
                    r = daemon_call({"action": "revoke_token", "app_id": app})
                    self.message(f"Revoked {r.get('revoked', 0)} token(s)." if r.get("ok")
                                 else "Could not revoke: " + str(r.get("error", "daemon not reachable")))
            dlg.connect("response", done)
            dlg.present(self)

        def on_save_retention(self, _b):
            days = self.ret_spin.get_value_as_int()
            r = daemon_call({"action": "set_config", "retention_days": days})
            if r.get("ok"):
                self.ret_spin.set_value(r.get("retention_days", days))
            else:
                self.message("Could not save: " + str(r.get("error", "daemon not reachable")))

    class App(Adw.Application):
        def __init__(self):
            super().__init__(application_id="de.latz.feeddaemonctl", flags=Gio.ApplicationFlags.DEFAULT_FLAGS)

        def do_activate(self):
            (self.props.active_window or Window(self)).present()

    return App().run(sys.argv)


if __name__ == "__main__":
    sys.exit(run_gui())
