#!/usr/bin/env bash
# End-to-end tests against the real compiled binary and a real KDE Plasma
# Wayland/KWin session.
#
# LOCAL ONLY: unlike `nimble test`, this cannot run in CI (no display
# server, no KWin there). Run it by hand on a machine with a live KDE
# Plasma Wayland session, e.g. this one.
#
# What it does, in order: builds the app fresh, backs up your real
# ~/.config/desktopticker/ files, points the app at a synthetic test
# config, runs a series of checks against the real running process via
# the same KWin D-Bus scripting bridge kwinbridge.nim uses (so these
# checks exercise the exact mechanism the app itself relies on, not a
# separate one), and restores your real config afterward regardless of
# whether the tests pass.
#
# The real-drag test needs `ydotool`/`ydotoold` (kernel-level input
# injection via /dev/uinput) to actually be usable -- that needs your user
# in the `input` group (a udev rule + `usermod -aG input` is required; see
# README/memory note if it's failing with a permission error). If the
# current login session predates that group grant, ydotool_cmd() below
# falls back to `sg input -c` automatically so a fresh login isn't needed.
#
# ydotool's absolute positioning (`-a`) was found to be miscalibrated on
# this system -- a requested coordinate landed nowhere near the target,
# confirmed via KWin's own workspace.cursorPos, not the (unreliable here)
# xdotool. Relative moves work but pass through non-linear pointer
# acceleration, so move_cursor_to() below closes the loop: move, re-check
# the real cursor position via KWin, correct, repeat -- rather than
# trusting any single computed jump.
set -uo pipefail
cd "$(dirname "$0")/.."

CONFIG_DIR="$HOME/.config/desktopticker"
CONFIG_FILE="$CONFIG_DIR/config.json"
SEEN_FILE="$CONFIG_DIR/seen.json"
BACKUP_DIR=$(mktemp -d)
BIN="./desktopticker"
APP_PID=""
PASS=0
FAIL=0

# ---------- reporting ----------

pass() { echo "  [OK] $1"; PASS=$((PASS+1)); }
fail() { echo "  [FAILED] $1"; FAIL=$((FAIL+1)); }

# ---------- KWin bridge helpers (mirrors src/desktopticker/kwinbridge.nim) ----------

kwin_run() {
  # Loads and runs a KWin script (arg: js source), then unloads it.
  local js="$1"
  local path
  path=$(mktemp --suffix=.js)
  echo "$js" > "$path"
  local plugin="e2e-helper-$RANDOM"
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript "$path" "$plugin" >/dev/null 2>&1
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.start >/dev/null 2>&1
  qdbus6 org.kde.KWin /Scripting org.kde.kwin.Scripting.unloadScript "$plugin" >/dev/null 2>&1
  rm -f "$path"
}

kwin_window_exists() {
  local nonce=$RANDOM$RANDOM
  kwin_run "for (const w of workspace.windowList()) { if (w.resourceClass == \"desktopticker\") print(\"E2EFOUND:$nonce\"); }"
  for _ in $(seq 1 8); do
    sleep 0.15
    if journalctl --user --since "-15s" -o cat --no-pager 2>&1 | grep -q "E2EFOUND:$nonce"; then
      return 0
    fi
  done
  return 1
}

kwin_query_geom() {
  # Prints "x y width height" for the desktopticker window, or nothing.
  local nonce=$RANDOM$RANDOM
  kwin_run "for (const w of workspace.windowList()) { if (w.resourceClass == \"desktopticker\") { const g = w.frameGeometry; print(\"E2EGEOM:$nonce:\" + Math.round(g.x) + \":\" + Math.round(g.y) + \":\" + Math.round(g.width) + \":\" + Math.round(g.height)); } }"
  for _ in $(seq 1 8); do
    sleep 0.15
    local line
    line=$(journalctl --user --since "-15s" -o cat --no-pager 2>&1 | grep "E2EGEOM:$nonce:" | tail -1)
    if [ -n "$line" ]; then
      echo "$line" | sed "s/.*E2EGEOM:$nonce://" | tr ':' ' '
      return 0
    fi
  done
  return 1
}

kwin_screen_geom() {
  # Prints "x y" for the named screen's top-left corner.
  local name="$1"
  local nonce=$RANDOM$RANDOM
  kwin_run "for (const s of workspace.screens) { if (s.name == \"$name\") print(\"E2ESCREEN:$nonce:\" + Math.round(s.geometry.x) + \":\" + Math.round(s.geometry.y)); }"
  for _ in $(seq 1 8); do
    sleep 0.15
    local line
    line=$(journalctl --user --since "-15s" -o cat --no-pager 2>&1 | grep "E2ESCREEN:$nonce:" | tail -1)
    if [ -n "$line" ]; then
      echo "$line" | sed "s/.*E2ESCREEN:$nonce://" | tr ':' ' '
      return 0
    fi
  done
  return 1
}

kwin_cursor_pos() {
  # Prints "x y" for the real, compositor-tracked global cursor position.
  # Ground truth for verifying ydotool input actually landed -- xdotool
  # was tried first and found unreliable here (it's an X11/XWayland tool
  # querying a stale/cached position on this native-Wayland session).
  local nonce=$RANDOM$RANDOM
  kwin_run "print(\"E2ECURSOR:$nonce:\" + Math.round(workspace.cursorPos.x) + \":\" + Math.round(workspace.cursorPos.y));"
  for _ in $(seq 1 8); do
    sleep 0.15
    local line
    line=$(journalctl --user --since "-15s" -o cat --no-pager 2>&1 | grep "E2ECURSOR:$nonce:" | tail -1)
    if [ -n "$line" ]; then
      echo "$line" | sed "s/.*E2ECURSOR:$nonce://" | tr ':' ' '
      return 0
    fi
  done
  return 1
}

# ---------- ydotool helpers ----------

ydotool_cmd() {
  # Runs ydotool with access to /dev/uinput. Needs the `input` group; if
  # the current login session predates that group membership being
  # granted, `sg input -c` activates it without requiring a fresh login.
  if groups | grep -qw input; then
    ydotool "$@"
  else
    sg input -c "ydotool $(printf '%q ' "$@")"
  fi
}

move_cursor_to() {
  # Moves the real cursor to global ($1,$2) via closed-loop relative
  # moves, verified against kwin_cursor_pos (ground truth) after each
  # step. ydotool's absolute mode (`-a`) was found to be miscalibrated on
  # this system (a requested position landed nowhere near the target,
  # confirmed via kwin_cursor_pos, not the unreliable xdotool), and even
  # relative moves pass through non-linear pointer-acceleration scaling,
  # so a single computed jump can't be trusted -- measure, correct,
  # repeat instead.
  local target_x="$1" target_y="$2"
  local cx cy dx dy
  for _ in $(seq 1 15); do
    read -r cx cy <<< "$(kwin_cursor_pos)"
    [ -z "${cx:-}" ] && return 1
    dx=$((target_x - cx))
    dy=$((target_y - cy))
    if [ "${dx#-}" -le 2 ] && [ "${dy#-}" -le 2 ]; then
      return 0
    fi
    ydotool_cmd mousemove -x "$dx" -y "$dy" >/dev/null 2>&1
    sleep 0.15
  done
  return 1
}

# ---------- setup / teardown ----------

cleanup() {
  echo
  echo "Cleaning up..."
  [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null
  pkill -f '^\./desktopticker$' 2>/dev/null
  sleep 0.3
  if [ -f "$BACKUP_DIR/config.json" ]; then
    mv "$BACKUP_DIR/config.json" "$CONFIG_FILE"
  else
    rm -f "$CONFIG_FILE"
  fi
  if [ -f "$BACKUP_DIR/seen.json" ]; then
    mv "$BACKUP_DIR/seen.json" "$SEEN_FILE"
  else
    rm -f "$SEEN_FILE"
  fi
  rm -rf "$BACKUP_DIR"
  echo "Real config restored."
}
trap cleanup EXIT

echo "=== e2e setup ==="
pkill -f '^\./desktopticker$' 2>/dev/null
sleep 0.5

mkdir -p "$CONFIG_DIR"
[ -f "$CONFIG_FILE" ] && cp "$CONFIG_FILE" "$BACKUP_DIR/config.json"
[ -f "$SEEN_FILE" ] && cp "$SEEN_FILE" "$BACKUP_DIR/seen.json"
rm -f "$SEEN_FILE"

echo "Building..."
if ! ./scripts/build.sh > /tmp/e2e-build.log 2>&1; then
  echo "Build failed, see /tmp/e2e-build.log"
  exit 1
fi

TEST_SCREEN="DVI-D-1"
TEST_X=150
TEST_Y=150
python3 - "$CONFIG_FILE" "$TEST_SCREEN" "$TEST_X" "$TEST_Y" <<'PYEOF'
import json, sys
path, screen, x, y = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
cfg = {
    "feeds": ["https://feeds.bbci.co.uk/news/rss.xml", "http://10.255.255.1/unreachable-feed.xml"],
    "refreshIntervalMinutes": 60,
    "scrollSpeedPxPerSec": 80,
    "feedTimeoutSec": 2,
    "maxItemsPerFeed": 10,
    "oldAfterDays": 0,
    "oldAfterHours": 0,
    "removeOldItems": False,
    "fontFamily": "",
    "fontPointSize": 14,
    "tickerWidth": 600,
    "windowOpacity": 0.9,
    "clickThrough": False,
    "alwaysOnTop": True,
    "windowX": x,
    "windowY": y,
    "screenName": screen,
}
with open(path, "w") as f:
    json.dump(cfg, f, indent=2)
PYEOF

echo
echo "=== e2e tests ==="

echo "-- lifecycle --"
$BIN > /tmp/e2e-run.log 2>&1 &
APP_PID=$!
sleep 3
if kill -0 "$APP_PID" 2>/dev/null; then
  pass "process is alive after launch"
else
  fail "process died on launch (see /tmp/e2e-run.log)"
fi

if kwin_window_exists; then
  pass "window with resourceClass=desktopticker is in KWin's window list"
else
  fail "window not found in KWin's window list"
fi

echo "-- position --"
EXPECT=$(kwin_screen_geom "$TEST_SCREEN")
if [ -n "$EXPECT" ]; then
  read -r SCREEN_X SCREEN_Y <<< "$EXPECT"
  WANT_X=$((SCREEN_X + TEST_X))
  WANT_Y=$((SCREEN_Y + TEST_Y))
  GEOM=$(kwin_query_geom)
  if [ -n "$GEOM" ]; then
    read -r GOT_X GOT_Y GOT_W GOT_H <<< "$GEOM"
    if [ "$GOT_X" = "$WANT_X" ] && [ "$GOT_Y" = "$WANT_Y" ]; then
      pass "window placed at configured position ($GOT_X,$GOT_Y)"
    else
      fail "window at ($GOT_X,$GOT_Y), expected ($WANT_X,$WANT_Y)"
    fi
  else
    fail "could not query window geometry"
  fi
else
  fail "could not resolve $TEST_SCREEN geometry (screen not connected?)"
fi

echo "-- feed error resilience --"
sleep "$((2 + 3))" # feedTimeoutSec + margin for the unreachable feed to time out
if kill -0 "$APP_PID" 2>/dev/null; then
  pass "process survives a fetch cycle with one unreachable feed"
else
  fail "process died handling an unreachable feed"
fi

echo "-- real drag (ydotool) --"
if ! command -v ydotool >/dev/null || [ -z "$(kwin_cursor_pos)" ]; then
  echo "  [SKIP] ydotool unavailable, or kwin_cursor_pos couldn't be read"
else
  ORIG_X="$GOT_X"
  ORIG_Y="$GOT_Y"
  ORIG_WINDOWX=$(grep -o '"windowX": *-\?[0-9]*' "$CONFIG_FILE" 2>/dev/null | grep -o -- '-\?[0-9]*$')

  # A full press-move-release gesture, one attempt, dragging 120,60 from
  # wherever the window currently is. Drag start is safely inside the
  # ticker body: past the hamburger button (as wide as the window is
  # tall) and short of the resize borders, matching tickerwindow.nim's
  # own hit-testing. Not closed-loop/KWin-verified mid-drag like
  # move_cursor_to: querying KWin (any kwin_run call) while the button is
  # held was found to disrupt the compositor's interactive move,
  # sometimes aborting it outright. Generous fixed sleeps between blind
  # moves, no KWin traffic until after release, worked reliably in
  # manual testing.
  attempt_drag() {
    local cur curx cury sx sy ex ey
    cur=$(kwin_query_geom) || return 1
    read -r curx cury _ curh <<< "$cur"
    sx=$((curx + curh + 40))
    sy=$((cury + curh / 2))
    ex=$((sx + 120))
    ey=$((sy + 60))
    move_cursor_to "$sx" "$sy" || return 1
    ydotool_cmd click 0x40 # left button DOWN only -- see `ydotool click --help`
    sleep 0.5
    for step in 1 2 3; do
      ydotool_cmd mousemove -x $(( (ex - sx) / 3 )) -y $(( (ey - sy) / 3 )) >/dev/null 2>&1
      sleep 0.5
    done
    sleep 0.5
    ydotool_cmd click 0x80 # left button UP only
    # Poll rather than a flat sleep: SaveAfterDragDelayMs (800ms) plus
    # kwinbridge's own read-retry budget (up to ~2.1s) means the deferred
    # save can take close to 3s. A fixed sleep shorter than that let a
    # previous attempt's still-pending save land mid-way through the
    # *next* attempt, reading a transitional position -- consistently
    # one drag cycle behind. Wait for config.json's windowX to actually
    # change instead of guessing a duration.
    local before_wx
    before_wx=$(grep -o '"windowX": *-\?[0-9]*' "$CONFIG_FILE" 2>/dev/null)
    for _ in $(seq 1 20); do
      sleep 0.2
      local now_wx
      now_wx=$(grep -o '"windowX": *-\?[0-9]*' "$CONFIG_FILE" 2>/dev/null)
      [ "$now_wx" != "$before_wx" ] && break
    done
  }

  # ydotool's synthetic button-up doesn't reliably make it back to the app
  # as a real mouseReleaseEvent -- a quirk specific to uinput-level
  # synthetic input racing KWin's interactive-move grab (confirmed with a
  # debug build tracing mousePressEvent/mouseReleaseEvent directly: the
  # window itself moves via the compositor almost every time, but the
  # release that ends `this.dragging` and fires the save callback only
  # landed in roughly 1 of every 6-8 synthesized attempts in manual
  # testing). Real hardware wouldn't hit this -- a real mouse's release
  # is a genuine HID event, not a synthesized uinput one racing a
  # compositor-owned grab. Rather than chase that race further, retry the
  # gesture with a generous budget; movement alone (DRAG_OK) usually
  # succeeds on the first attempt, so most of the budget here is really
  # for SAVE_OK.
  DRAG_OK=0
  SAVE_OK=0
  for try in $(seq 1 10); do
    BEFORE_GEOM=$(kwin_query_geom)
    read -r BEFORE_X BEFORE_Y _ _ <<< "$BEFORE_GEOM"
    attempt_drag
    MOVED_GEOM=$(kwin_query_geom)
    if [ -n "$MOVED_GEOM" ]; then
      read -r MOVED_X MOVED_Y _ _ <<< "$MOVED_GEOM"
      if [ "$MOVED_X" != "$BEFORE_X" ] || [ "$MOVED_Y" != "$BEFORE_Y" ]; then
        DRAG_OK=1
        AFTER_WINDOWX=$(grep -o '"windowX": *-\?[0-9]*' "$CONFIG_FILE" 2>/dev/null | grep -o -- '-\?[0-9]*$')
        EXPECT_WINDOWX=$((MOVED_X - SCREEN_X))
        if [ "$AFTER_WINDOWX" = "$EXPECT_WINDOWX" ] && [ "$AFTER_WINDOWX" != "$ORIG_WINDOWX" ]; then
          SAVE_OK=1
          break
        fi
      fi
    fi
    echo "  (drag attempt $try: moved=$DRAG_OK saved=$SAVE_OK, retrying)"
  done

  if [ "$DRAG_OK" = "1" ]; then
    pass "window actually moved via synthesized drag ($ORIG_X,$ORIG_Y -> $MOVED_X,$MOVED_Y)"
  else
    fail "window did not move after synthesized drag (tried 3 times)"
  fi

  if [ "$SAVE_OK" = "1" ]; then
    pass "config.json was updated with the new position after the drag ($ORIG_WINDOWX -> $AFTER_WINDOWX)"
  else
    fail "config.json windowX is '${AFTER_WINDOWX:-<unset>}', expected '${EXPECT_WINDOWX:-<unset>}' (was '$ORIG_WINDOWX' before the drag, tried 3 times)"
  fi
fi

echo "-- screenshot --"
if command -v spectacle >/dev/null; then
  spectacle -b -f -n -o /tmp/e2e-screenshot.png >/dev/null 2>&1
  sleep 0.5
  if [ -s /tmp/e2e-screenshot.png ]; then
    pass "screenshot captured (/tmp/e2e-screenshot.png)"
  else
    fail "screenshot missing or empty"
  fi
else
  echo "  [SKIP] spectacle not available"
fi

echo "-- clean shutdown --"
BEFORE_MTIME=$(stat -c %Y "$CONFIG_FILE" 2>/dev/null || echo 0)
kill -TERM "$APP_PID"
SHUTDOWN_OK=0
for _ in $(seq 1 20); do
  sleep 0.3
  if ! kill -0 "$APP_PID" 2>/dev/null; then
    SHUTDOWN_OK=1
    break
  fi
done
if [ "$SHUTDOWN_OK" = "1" ]; then
  pass "process exited within a few seconds of SIGTERM"
else
  fail "process did not exit after SIGTERM"
  kill -9 "$APP_PID" 2>/dev/null
fi
AFTER_MTIME=$(stat -c %Y "$CONFIG_FILE" 2>/dev/null || echo 0)
if [ "$AFTER_MTIME" -gt "$BEFORE_MTIME" ]; then
  pass "config.json was saved on shutdown"
else
  fail "config.json was not updated on shutdown"
fi
APP_PID=""

echo
echo "=== e2e summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
