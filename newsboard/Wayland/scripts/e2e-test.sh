#!/usr/bin/env bash
# End to end on a running KDE Plasma Wayland session (not in CI: needs KWin and a session bus). Uses its own config
# folder and local feeds (python3 -m http.server), so neither ~/.config/newsboard nor the network is touched.
# Checks: native Wayland window (app id de.latz.newsboard), KWin places it at the saved spot and keeps it above,
# a second start hands over, the place is saved on close.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN="$PWD/${1:-newsboard}"
WORK=$(mktemp -d)
PORT=8767
trap 'kill $SERVER 2>/dev/null || true; rm -rf "$WORK"' EXIT
pass=0; fail=0
ok() { echo "ok   $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }

mkdir -p "$WORK/feeds" "$WORK/cfg/newsboard"
python3 - "$WORK/feeds" "$PORT" <<'PY'
import datetime, sys
out, port = sys.argv[1], sys.argv[2]
now = datetime.datetime.now(datetime.timezone.utc)
titles = ["Climate summit agrees on a final text", "Floods in northern Italy", "Rail strike stops long-distance trains",
          "Central bank lowers its key rate", "New bridge over the Elbe opens", "Record heat in southern Europe",
          "New deep-sea species discovered", "Browser blocks third-party cookies"]
items = "".join(f"<item><title>{t}</title><link>http://127.0.0.1:{port}/{i}</link><guid>e2e-{i}</guid>"
                f"<pubDate>{(now - datetime.timedelta(minutes=20 * i + 5)).strftime('%a, %d %b %Y %H:%M:%S +0000')}</pubDate>"
                f"<description>{t}.</description></item>" for i, t in enumerate(titles))
open(f"{out}/news.xml", "w").write(f'<?xml version="1.0"?><rss version="2.0"><channel><title>News</title>'
                                   f'<link>http://127.0.0.1:{port}/</link>{items}</channel></rss>')
PY
(cd "$WORK/feeds" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1) &
SERVER=$!
export XDG_CONFIG_HOME="$WORK/cfg"
echo "{\"feedDaemon\": \"never\", \"windowX\": 300, \"windowY\": 200, \"windowW\": 720, \"windowH\": 560, \"alwaysOnTop\": true}" \
  > "$WORK/cfg/newsboard/settings.json"
echo "{\"feeds\": [{\"url\": \"http://127.0.0.1:$PORT/news.xml\", \"name\": \"News\", \"enabled\": true}]}" > "$WORK/cfg/newsboard/feeds.json"

kwin() {   # runs a KWin script once; its print() lines go to the journal
  printf '%s\n' "$1" > "$WORK/k.js"
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript "$WORK/k.js" newsboard-e2e >/dev/null
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start >/dev/null
  sleep 1
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript newsboard-e2e >/dev/null
}
ours='for (const w of workspace.windowList()) if (w.resourceClass == "de.latz.newsboard")'

"$BIN" > "$WORK/run.log" 2>&1 &
APP=$!
sleep 5
kwin "$ours print(\"NBE2E \" + w.frameGeometry.x + \":\" + w.frameGeometry.y + \":\" + w.keepAbove)"
probe=$(journalctl --user --since -15s -o cat --no-pager | grep -o 'NBE2E [-0-9a-z:]*' | tail -1 | cut -d' ' -f2)
[ "${probe%:*}" = "300:200" ] && ok "KWin placed the window at the saved spot" || bad "window at '$probe', expected 300:200"
[ "${probe##*:}" = "true" ] && ok "always on top (KWin keepAbove)" || bad "keepAbove '${probe##*:}'"

timeout 10 "$BIN" >/dev/null 2>&1 && ok "second start handed over" || bad "second start"
kill -0 $APP 2>/dev/null && ok "first instance still running" || bad "first instance gone"

kwin "$ours w.frameGeometry = {x: 420, y: 160, width: w.frameGeometry.width, height: w.frameGeometry.height}"
kwin "$ours w.closeWindow()"
wait $APP && ok "clean exit" || bad "exit code $?"
saved=$(python3 -c "import json; s = json.load(open('$WORK/cfg/newsboard/settings.json')); print(f\"{s['windowX']}:{s['windowY']}:{s['windowW']}:{s['windowH']}\")")
[ "$saved" = "420:160:720:560" ] && ok "place saved on close" || bad "settings.json window $saved"
grep -q '"title"' "$WORK/cfg/newsboard/articles.json" && ok "stories fetched and saved" || bad "no stories in articles.json"

echo "$pass passed, $fail failed"
[ $fail -eq 0 ]
