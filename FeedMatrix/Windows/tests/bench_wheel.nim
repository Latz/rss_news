## Timing of one wheel notch (appWheel) and of the frame it triggers (appRender): `nim c -r -d:release tests/bench_wheel.nim [feeds]`.
##
## Input:  the number of feeds (default 500).
## Output: the measured times on the console.
import std/[os, times, strutils, monotimes]
import winim/lean
import ../../common/src/feedmatrix/app/app
import ../../common/src/feedmatrix/state/state
import store/store
import gfx, win
import queries/queries, benchstore

let feedsWanted = if paramCount() > 0: parseInt(paramStr(1)) else: 500
let dir = getTempDir() / ("feedmatrix_benchw_" & $getCurrentProcessId())
let benchDb = openBenchStore(dir, feedsWanted, "a rather long headline number $1 of feed $2 about nothing in particular at all")
hwnd = CreateWindowEx(0, "STATIC", "bench", WS_POPUP or WS_VISIBLE, 0, 0, 1600, 900, 0, 0, 0, nil)
appInit(benchDb, dir, dir / "feedstate.json")
doAssert d2dPreload()
doAssert gfxInit(hwnd, "Consolas", 16)
maxLayouts = 1500
echo "target ", gfxHasTarget(), " size ", clientSize()
appRender()   # first frame fills the layout numbers

template timed(label: string, runs: int, body: untyped) =
  ## Measures a piece of code.
  ## Input:  label: its name; runs: how often it runs; body: the code
  ## Output: the mean time per run on the console
  let started = getMonoTime()
  for _ in 1 .. runs: body
  echo label.alignLeft(34), formatFloat((getMonoTime() - started).inNanoseconds.float / 1e6 / runs.float, ffDecimal, 3), " ms"

echo "target ", gfxHasTarget(), " size ", clientSize(), " ", feedsWanted, " feeds, ", view.len, " stories in view, rows ", layoutListRows
firstVisibleStoryIndex = view.len - 100
timed "frame (no change)", 50: appRender()
timed "appWheel down", 50: appWheel(-1, false, 700)
timed "appWheel up", 50: appWheel(1, false, 700)
timed "wheel up + frame", 50:
  appWheel(1, false, 700); appRender()
firstVisibleStoryIndex = view.len - 100
timed "wheel down + frame", 50:
  appWheel(-1, false, 700); appRender()
close(benchDb)
removeDir(dir)
