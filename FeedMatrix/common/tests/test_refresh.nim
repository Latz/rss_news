## A whole refresh cycle: fetch, store, outcome of each feed.
##
## Input:  feeds from a local test server; a throw-away database and state file.
## Output: the test results.
import std/[os, times, monotimes]
import unittest2
import feedcore/types
import store/store, refresh/refresh
import testserver

proc count(db: PDb): int =
  ## How many stories the store holds.
  ## Input:  db: the store
  ## Output: the number
  let st = db.prepare("SELECT count(*) FROM story")
  defer: finalize(st)
  discard st.step()
  int(st.colInt(0))

proc cycle(db: PDb, stateFile: string): RefreshOutcome =
  ## Fetches all feeds once and waits for the end.
  ## Input:  db: the store; stateFile: the fetcher's state file
  ## Output: the outcome; the test fails after 15 s
  check db.startRefresh(stateFile, defaultPolicy(manual = true))
  let until = getMonoTime() + initDuration(seconds = 15)
  while getMonoTime() < until:
    let c = db.pollRefresh()
    if c.ready: return c.outcome
    sleep(20)
  fail()

suite "refresh":
  let tmp = getTempDir() / ("feedmatrix_refresh_" & $getCurrentProcessId())
  createDir(tmp)
  defer: removeDir(tmp)
  let db = openStore(tmp / "r.db")
  defer: close(db)

  test "applyResults stores items, title and errors; unknown feeds are skipped":
    let good = db.addFeed("https://g.example/rss")
    discard db.addFeed("https://bad.example/rss")
    let items = @[FeedItem(guid: "1", title: "one", feedTitle: "Good", publishedTime: fromUnix(1_700_000_000))]
    let o = db.applyResults([FeedResult(url: "https://g.example/rss", ok: true, items: items),
                             FeedResult(url: "https://bad.example/rss", ok: false, error: "HTTP 500"),
                             FeedResult(url: "https://gone.example/rss", ok: true, items: items)])
    check o.newStories == 1 and o.feedsOk == 1 and o.feedsFailed == 1
    let st = db.prepare("SELECT title, error, fetched_by FROM feed WHERE id = " & $good)
    defer: finalize(st)
    check st.step() and st.colText(0) == "Good" and st.colText(1) == "" and st.colText(2) == "feedmatrix"

  test "end to end against a local server: second cycle brings nothing new, state file is written":
    let port = startServer()
    discard db.addFeed("http://127.0.0.1:" & $port & "/ok.rss")
    let before = db.count()
    let first = cycle(db, tmp / "state.json")
    check first.newStories > 0 and db.count() == before + first.newStories   # streamed results are not counted twice
    check cycle(db, tmp / "state.json").newStories == 0
    check fileExists(tmp / "state.json")
