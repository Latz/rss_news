#!/usr/bin/env bash
# End to end on a running KDE Plasma Wayland session (not in CI: needs KWin and a session bus). Uses its own config
# folder and local feeds (python3 -m http.server), so neither ~/.config/glancenews nor the network is touched.
# Checks: first start at the top-right of the work area, tool window (no taskbar / switcher / pager) kept above,
# a second start hands over, a moved widget is saved on close, near the bottom it expands upwards.
set -euo pipefail
cd "$(dirname "$0")/.."
BIN="$PWD/${1:-glancenews}"
WORK=$(mktemp -d)
PORT=8768
trap 'kill $SERVER 2>/dev/null || true; rm -rf "$WORK"' EXIT
pass=0; fail=0
ok() { echo "ok   $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }

mkdir -p "$WORK/feeds" "$WORK/cfg/glancenews"
python3 - "$WORK/feeds" "$PORT" <<'PY'
import datetime, sys
out, port = sys.argv[1], sys.argv[2]
now = datetime.datetime.now(datetime.timezone.utc)
titles = ["Climate summit agrees on a final text", "Floods in northern Italy", "Rail strike stops long-distance trains",
          "Central bank lowers its key rate", "New bridge over the Elbe opens"]
items = "".join(f"<item><title>{t}</title><link>http://127.0.0.1:{port}/{i}</link><guid>gn-{i}</guid>"
                f"<pubDate>{(now - datetime.timedelta(minutes=15 * i + 3)).strftime('%a, %d %b %Y %H:%M:%S +0000')}</pubDate>"
                f"<description>Report number {i} with a few words of text.</description></item>" for i, t in enumerate(titles))
open(f"{out}/news.xml", "w").write(f'<?xml version="1.0"?><rss version="2.0"><channel><title>News</title>'
                                   f'<link>http://127.0.0.1:{port}/</link>{items}</channel></rss>')
PY
(cd "$WORK/feeds" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1) &
SERVER=$!
export XDG_CONFIG_HOME="$WORK/cfg"
printf '# feedDaemon=never\nNews | http://127.0.0.1:%s/news.xml\n' "$PORT" > "$WORK/cfg/glancenews/feeds.txt"

kwin() {   # runs a KWin script once; its print() lines go to the journal
  printf '%s\n' "$1" > "$WORK/k.js"
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript "$WORK/k.js" glancenews-e2e >/dev/null
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start >/dev/null
  sleep 1
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript glancenews-e2e >/dev/null
}
ours='for (const w of workspace.windowList()) if (w.resourceClass == "de.latz.glancenews")'
probe() {
  kwin "$ours { const a = workspace.clientArea(KWin.MaximizeArea, w); print(\"GNE2E \" + w.frameGeometry.x + \":\" + w.frameGeometry.y + \":\" + w.keepAbove + \":\" + w.skipTaskbar + \":\" + w.skipSwitcher + \":\" + w.skipPager + \":\" + (a.x + a.width) + \":\" + a.y); }"
  journalctl --user --since -10s -o cat --no-pager | grep -o 'GNE2E [-0-9a-z:]*' | tail -1 | cut -d' ' -f2
}

"$BIN" > "$WORK/run.log" 2>&1 &
APP=$!
sleep 5
IFS=: read -r x y above skipTaskbar skipSwitcher skipPager areaRight areaTop <<< "$(probe)"
[ "$x" = "$((areaRight - 380 - 24))" ] && [ "$y" = "$((areaTop + 24 - 92))" ] && ok "first start: top-right of the work area" \
  || bad "first start at $x:$y (work area right $areaRight, top $areaTop)"
[ "$above:$skipTaskbar:$skipSwitcher:$skipPager" = "true:true:true:true" ] && ok "tool window, kept above" \
  || bad "keepAbove/skipTaskbar/skipSwitcher/skipPager = $above:$skipTaskbar:$skipSwitcher:$skipPager"

timeout 10 "$BIN" >/dev/null 2>&1 && ok "second start handed over" || bad "second start"
kill -0 $APP 2>/dev/null && ok "first instance still running" || bad "first instance gone"

kwin "$ours w.frameGeometry = {x: 600, y: 300 - 92, width: w.frameGeometry.width, height: w.frameGeometry.height}"
kwin "$ours w.closeWindow()"
wait $APP && ok "clean exit" || bad "exit code $?"
[ "$(cat "$WORK/cfg/glancenews/glancenews.state")" = "600 300 1" ] && ok "moved place saved on close" \
  || bad "glancenews.state: $(cat "$WORK/cfg/glancenews/glancenews.state")"

# near the bottom of the work area: the expanded widget grows upwards (the header keeps its place)
bottom=$((areaTop + 1080 - 80))
echo "600 $bottom 1" > "$WORK/cfg/glancenews/glancenews.state"
GLANCENEWS_EXPAND=1 GLANCENEWS_SCREENSHOT="$WORK/flip.png" GLANCENEWS_SCREENSHOT_MS=3000 timeout 20 "$BIN" >/dev/null 2>&1 || true
python3 - "$WORK/flip.png" <<'PY' && ok "near the bottom: expands upwards" || bad "not flipped"
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGBA")
top_alpha = im.getpixel((190, 10))[3]       # flipped: the popover covers the top of the tall window
bottom_alpha = im.getpixel((190, 240))[3]   # ... and nothing is below the header slot
sys.exit(0 if top_alpha > 100 and bottom_alpha < 20 else 1)
PY

echo "$pass passed, $fail failed"
[ $fail -eq 0 ]
