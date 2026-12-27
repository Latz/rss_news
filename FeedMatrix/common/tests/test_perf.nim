## Guards for the slow paths found in the performance audit: with a large store the queries behind a key press stay fast.
## The limits are several times the measured time (a few ms) and far below the old ones (50-130 ms), so a slow machine
## does not trip them but a full table scan does.
##
## Input:  a throw-away database with 50 000 stories in 300 feeds.
## Output: the test results; a query over its time limit fails.
import std/[os, monotimes, times]
import unittest2
import store/store, queries/queries

const
  Stories = 50_000
  Feeds = 300
  LimitMs = 40.0

proc bestMs(body: proc()): float =
  ## Measures a piece of code.
  ## Input:  body: the code
  ## Output: the best time of three runs in ms
  result = 1e9
  for _ in 1 .. 3:
    let t = getMonoTime()
    body()
    result = min(result, float((getMonoTime() - t).inNanoseconds) / 1e6)

suite "performance guards":
  let path = getTempDir() / ("feedmatrix_perf_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)
  let db = openStore(path)
  defer: close(db)
  let small = db.addFolder("small")
  let big = db.addFolder("big")
  var feeds: seq[int64]
  for i in 0 ..< Feeds:
    feeds.add db.addFeed("https://f" & $i & ".example/rss", "Feed " & $i, (if i == 0: small else: big))
  db.exec("BEGIN")
  for i in 0 ..< Stories:
    let feed = if i < 3: feeds[0] else: feeds[1 + i mod (Feeds - 1)]   # the small folder holds 3 stories
    db.exec("INSERT INTO story (feed_id, guid_key, title, published, text) VALUES (" & $feed & ", 'g" & $i & "', 't" & $i &
            "', " & $(1_000_000 + i) & ", 'body')")
  db.exec("UPDATE story SET starred = 1 WHERE id IN (7, 4000)")
  db.exec("COMMIT")

  test "the STARRED view does not scan every story":
    check db.stories(starredOnly = true).len == 2
    check bestMs(proc () = discard db.stories(starredOnly = true)) < LimitMs

  test "a folder with few stories does not scan every story":
    check db.stories(folderId = small).len == 3
    check bestMs(proc () = discard db.stories(folderId = small)) < LimitMs
    check bestMs(proc () = discard db.stories(folderId = small, unreadOnly = true)) < LimitMs

  test "the river, a feed and the unread view stay fast":
    check bestMs(proc () = discard db.stories()) < LimitMs
    check bestMs(proc () = discard db.stories(unreadOnly = true)) < LimitMs
    check bestMs(proc () = discard db.stories(feedId = feeds[5])) < LimitMs

  test "the feed list with its unread counts stays fast":
    check db.feedInfos().len == Feeds
    check bestMs(proc () = discard db.feedInfos()) < LimitMs
    check bestMs(proc () = discard db.folderInfos(db.feedInfos())) < LimitMs
