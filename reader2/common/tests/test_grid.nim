import std/[os, tables]
import unittest2
import store/store, grid

suite "grid":
  let path = getTempDir() / ("reader2_grid_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)
  let db = openStore(path)
  defer: close(db)
  let a = db.addFeed("https://a.example/rss")
  let b = db.addFeed("https://b.example/rss")
  let now = 1_000_000 * 3600'i64 + 1800          # half past some hour
  var n = 0
  for (feed, t) in [(a, now), (a, now - 60), (a, now - 3600), (b, now - 2 * 3600), (b, now - 48 * 3600)]:
    inc n
    db.exec("INSERT INTO story (feed_id, guid_key, published) VALUES (" & $feed & ", 'g" & $n & "', " & $t & ")")

  test "counts per feed and hour, older than the window left out":
    let h = db.heat(now)
    check h.firstHour == now div 3600 - Hours + 1
    check h.counts[a][Hours - 1] == 2 and h.counts[a][Hours - 2] == 1
    check h.counts[b][Hours - 3] == 1
    var total = 0
    for row in h.counts.values:
      for c in row: total += c
    check total == 4 and h.maxCount == 2

  test "level is 0 for none, full for the busiest cell":
    let h = db.heat(now)
    check h.level(0) == 0 and h.level(2) == 1 and h.level(1) == 0.25

  test "cell ids newest first":
    check db.cellIds(a, now div 3600).len == 2
    check db.cellIds(b, now div 3600).len == 0
