## Timing of reloadCounts / markRead / rebuildView with many feeds: `nim c -r -d:release tests/bench_reload.nim [feeds]`.
import std/[os, times, strutils, monotimes]
import winim/lean
include ../../common/src/feedmatrix/app
import queries, fulltext

let feedsWanted = if paramCount() > 0: parseInt(paramStr(1)) else: 5000
let dir = getTempDir() / ("feedmatrix_bench_" & $getCurrentProcessId())
createDir(dir)
let benchDb = openStore(dir / "feedmatrix.db")
benchDb.exec("BEGIN")
for feedNumber in 1 .. feedsWanted:
  let feed = benchDb.addFeed("https://f" & $feedNumber & ".example/rss", "Feed " & $feedNumber)
  for storyNumber in 1 .. 20:
    benchDb.exec("INSERT INTO story (feed_id, guid_key, title, published, text) VALUES (" & $feed & ", 'g" & $storyNumber &
                 "', 'title " & $storyNumber & "', " & $(1_700_000_000 + feedNumber * 20 + storyNumber) & ", 'text')")
benchDb.exec("COMMIT")
benchDb.ensureCache()
hwnd = CreateWindowEx(0, "STATIC", "bench", 0, 0, 0, 10, 10, 0, 0, 0, nil)
appInit(benchDb, dir, dir / "feedstate.json")

template timed(label: string, runs: int, body: untyped) =
  let started = getMonoTime()
  for _ in 1 .. runs: body
  echo label.alignLeft(34), formatFloat((getMonoTime() - started).inNanoseconds.float / 1e6 / runs.float, ffDecimal, 3), " ms"

echo feedsWanted, " feeds, ", feedsWanted * 20, " stories"
timed "reloadCounts", 20: reloadCounts()
timed "  feedInfos", 20: discard benchDb.feedInfos(nowUnix())
timed "  sql: names only", 20:
  let probe = benchDb.prepare("SELECT f.id, f.title, f.url, f.error, f.rank FROM feed f ORDER BY lower(f.title)")
  while probe.step(): discard probe.colText(1)
  probe.finalize()
timed "  sql: unread counts only", 20:
  let probe = benchDb.prepare("SELECT feed_id, count(*) FROM story WHERE read = 0 GROUP BY feed_id")
  while probe.step(): discard probe.colInt(1)
  probe.finalize()
timed "  folderInfos", 20: discard benchDb.folderInfos(feedList)
timed "  starredCount", 20: discard starredCount()
timed "  addTreeRows", 20:
  nav.setLen 2
  addTreeRows((nkAll, 0'i64))
timed "rebuildView (ALL)", 50: rebuildView(0)
timed "markRead + back (2 calls)", 20:
  markRead(0, true); markRead(0, false)
timed "stories() ALL", 200: discard benchDb.stories()
timed "storyBody", 2000: discard benchDb.storyBody(1)
timed "storyCount + starredCount", 2000:
  discard storyCount(1); discard starredCount()
close(benchDb)
removeDir(dir)
