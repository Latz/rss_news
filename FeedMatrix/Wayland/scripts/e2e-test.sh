#!/usr/bin/env bash
# End to end on a running KDE Plasma Wayland session (not in CI: needs KWin and a session bus). Uses its own config
# folder and local feeds (python3 -m http.server), so neither the real ~/.config/feedmatrix nor the network is touched.
# Checks: native Wayland window with app id de.latz.feedmatrix, KWin places it at the saved spot, a second start hands
# over (OPML import in the running FeedMatrix), the taskbar signal (fetch progress), the place saved on close (client size kept).
#
# Input:  the program's file name in Wayland/ as argument (default: feedmatrix).
# Output: "ok" or "FAIL" for each check on the console.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN="$PWD/${1:-feedmatrix}"
WORK=$(mktemp -d)
PORT=8766
trap 'kill $SERVER 2>/dev/null || true; rm -rf "$WORK"' EXIT
pass=0; fail=0
# Counts and prints a passed check.
# Input:  $1: its name
# Output: a line on stdout, $pass
ok() { echo "ok   $1"; pass=$((pass + 1)); }
# Counts and prints a failed check.
# Input:  $1: its name
# Output: a line on stdout, $fail
bad() { echo "FAIL $1"; fail=$((fail + 1)); }

mkdir -p "$WORK/feeds" "$WORK/cfg/feedmatrix"
python3 - "$WORK/feeds" "$PORT" <<'PY'
import datetime, sys
out, port = sys.argv[1], sys.argv[2]
now = datetime.datetime.now(datetime.timezone.utc)
for name in ["tech", "world", "extra"]:
    items = "".join(
        f"<item><title>{name} story {i}</title><link>http://127.0.0.1:{port}/{name}/{i}</link><guid>{name}-{i}</guid>"
        f"<pubDate>{(now - datetime.timedelta(minutes=30 * i)).strftime('%a, %d %b %Y %H:%M:%S +0000')}</pubDate>"
        f"<description>Text {i}</description></item>" for i in range(10))
    open(f"{out}/{name}.xml", "w").write(f'<?xml version="1.0"?><rss version="2.0"><channel><title>{name}</title>{items}</channel></rss>')
outline = lambda n: f'<outline type="rss" text="{n}" xmlUrl="http://127.0.0.1:{port}/{n}.xml"/>'
open(f"{out}/start.opml", "w").write(f'<?xml version="1.0"?><opml version="1.0"><body>{outline("tech")}{outline("world")}</body></opml>')
open(f"{out}/extra.opml", "w").write(f'<?xml version="1.0"?><opml version="1.0"><body>{outline("extra")}</body></opml>')
PY
(cd "$WORK/feeds" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1) &
SERVER=$!
export XDG_CONFIG_HOME="$WORK/cfg"
echo '{"feedDaemon": "never"}' > "$WORK/cfg/feedmatrix/settings.json"
echo "300:200:1100:650" > "$WORK/cfg/feedmatrix/window.txt"
"$BIN" --import-opml "$WORK/feeds/start.opml" >/dev/null

# Runs a KWin script once.
# Input:  $1: the script
# Output: none; its print() lines go to the journal
kwin() {
  printf '%s\n' "$1" > "$WORK/k.js"
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript "$WORK/k.js" feedmatrix-e2e >/dev/null
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start >/dev/null
  sleep 1
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript feedmatrix-e2e >/dev/null
}
ours='for (const w of workspace.windowList()) if (w.resourceClass == "de.latz.feedmatrix")'

timeout 25 dbus-monitor --session "interface='com.canonical.Unity.LauncherEntry'" > "$WORK/launcher.log" 2>&1 &
"$BIN" > "$WORK/run.log" 2>&1 &
APP=$!
sleep 4
kwin "$ours print(\"FEEDMATRIXE2E \" + w.frameGeometry.x + \":\" + w.frameGeometry.y)"
place=$(journalctl --user --since -15s -o cat --no-pager | grep -o 'FEEDMATRIXE2E [-0-9:]*' | tail -1 | cut -d' ' -f2)
[ "$place" = "300:200" ] && ok "KWin placed the window at the saved spot" || bad "window at '$place', expected 300:200"

(cd "$WORK/feeds" && timeout 10 "$BIN" --import-opml extra.opml >/dev/null) && ok "second start handed over" || bad "second start"
sleep 2
grep -q '"extra"' "$WORK/cfg/feedmatrix/feeds.json" && ok "OPML imported by the running feedmatrix" || bad "OPML not imported"
grep -q 'string "count"' "$WORK/launcher.log" && ok "taskbar signal sent" || bad "no LauncherEntry signal"

kwin "$ours w.frameGeometry = {x: 420, y: 160, width: w.frameGeometry.width, height: w.frameGeometry.height}"
kwin "$ours w.closeWindow()"
wait $APP && ok "clean exit" || bad "exit code $?"
saved=$(cat "$WORK/cfg/feedmatrix/window.txt")
[ "$saved" = "420:160:1100:650" ] && ok "place saved on close, client size kept" || bad "window.txt '$saved'"

echo "$pass passed, $fail failed"
[ $fail -eq 0 ]
