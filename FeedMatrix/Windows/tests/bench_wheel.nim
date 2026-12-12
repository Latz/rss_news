## Timing of one wheel notch (appWheel) and of the frame it triggers (appRender): `nim c -r -d:release tests/bench_wheel.nim [feeds]`.
import std/[os, times, strutils, monotimes]
import winim/lean
include ../../common/src/feedmatrix/app
import queries, fulltext

let feedsWanted = if paramCount() > 0: parseInt(paramStr(1)) else: 500
let dir = getTempDir() / ("feedmatrix_benchw_" & $getCurrentProcessId())
createDir(dir)
let benchDb = openStore(dir / "feedmatrix.db")
benchDb.exec("BEGIN")
for feedNumber in 1 .. feedsWanted:
  let feed = benchDb.addFeed("https://f" & $feedNumber & ".example/rss", "Feed " & $feedNumber)
  for storyNumber in 1 .. 20:
    benchDb.exec("INSERT INTO story (feed_id, guid_key, title, published, text) VALUES (" & $feed & ", 'g" & $storyNumber &
                 "', 'a rather long headline number " & $storyNumber & " of feed " & $feedNumber & " about nothing in particular at all', " &
                 $(1_700_000_000 + feedNumber * 20 + storyNumber) & ", 'text')")
benchDb.exec("COMMIT")
benchDb.ensureCache()
hwnd = CreateWindowEx(0, "STATIC", "bench", WS_POPUP or WS_VISIBLE, 0, 0, 1600, 900, 0, 0, 0, nil)
appInit(benchDb, dir, dir / "feedstate.json")
doAssert d2dPreload()
doAssert gfxInit(cast[pointer](hwnd), "Consolas", 16)
maxLayouts = 1500
echo "target ", gfxHasTarget(), " size ", clientSize()
appRender()   # first frame fills the layout numbers

template timed(label: string, runs: int, body: untyped) =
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
