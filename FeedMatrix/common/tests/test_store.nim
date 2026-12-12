import std/[os, strutils, tables, times]
import unittest2
import store, queries

suite "store":
  let path = getTempDir() / ("feedmatrix_store_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)

  test "migrates a fresh database and is idempotent on reopen":
    var db = openStore(path)
    check schemaVersion(db) == 11
    let folder = db.addFolder("News")
    let feed = db.addFeed("https://a.example/rss", "A", folder)
    check feed > 0
    close(db)
    db = openStore(path)
    defer: close(db)
    check schemaVersion(db) == 11
    check db.addFeed("https://a.example/rss") == feed   # same url, same id

  test "story is unique per feed and guid_key, and goes with its feed":
    let db = openStore(path)
    defer: close(db)
    let feed = db.addFeed("https://b.example/rss")
    let ins = db.prepare("INSERT OR IGNORE INTO story (feed_id, guid_key, title) VALUES (?1, 'k', 't')")
    defer: finalize(ins)
    for _ in 1 .. 2:
      ins.bindInt(1, feed); discard ins.step(); ins.reset()
    let cnt = db.prepare("SELECT count(*) FROM story WHERE feed_id = ?1")
    defer: finalize(cnt)
    cnt.bindInt(1, feed); check cnt.step() and cnt.colInt(0) == 1
    db.exec("DELETE FROM feed WHERE id = " & $feed)
    cnt.reset(); cnt.bindInt(1, feed); check cnt.step() and cnt.colInt(0) == 0

  test "full-text search follows insert, update and delete (diacritics folded)":
    let db = openStore(path)
    defer: close(db)
    let feed = db.addFeed("https://c.example/rss")
    db.exec("INSERT INTO story (feed_id, guid_key, title, text) VALUES (" & $feed & ", 'a', 'Grüne Äpfel', 'ernte im herbst')")
    let id = db.lastRowId()
    check db.searchStories("apfel") == @[id]
    check db.searchStories("ernte herb") == @[id]       # prefix on the last word
    check db.searchStories("\"") == newSeq[int64]()      # odd input must not raise
    db.exec("UPDATE story SET title = 'Birnen' WHERE id = " & $id)
    check db.searchStories("apfel").len == 0 and db.searchStories("birnen") == @[id]
    db.exec("DELETE FROM story WHERE id = " & $id)
    check db.searchStories("birnen").len == 0

  test "folders nest without a depth limit; names are unique per parent; moves cannot make a cycle":
    let db = openStore(path)
    defer: close(db)
    var parent = 0'i64
    var ids: seq[int64]
    db.exec("BEGIN")
    for level in 1 .. 200:
      parent = db.addFolder("level", parent)   # same name on every level: unique only per parent
      ids.add parent
    db.exec("COMMIT")
    let deep = db.prepare("""WITH RECURSIVE sub(id) AS (SELECT ?1 UNION SELECT f.id FROM folder f JOIN sub ON f.parent = sub.id)
                             SELECT count(*) FROM sub""")
    defer: finalize(deep)
    deep.bindInt(1, ids[0]); check deep.step() and deep.colInt(0) == 200
    expect(SqliteError): discard db.addFolder("level", ids[0])           # twin below the same parent
    discard db.addFolder("level", ids[199])                              # same name below another parent is fine
    expect(SqliteError): db.exec("UPDATE folder SET parent = " & $ids[199] & " WHERE id = " & $ids[0])   # under its own descendant
    expect(SqliteError): db.exec("UPDATE folder SET parent = id WHERE id = " & $ids[0])
    let feed = db.addFeed("https://deep.example/rss", "", ids[199])
    expect(SqliteError): db.exec("DELETE FROM folder WHERE id = " & $ids[0])   # no silent cascade, a parent with children stays
    db.deleteFolder(ids[0])                                                    # the whole chain goes at once
    let kept = db.prepare("SELECT folder_id IS NULL FROM feed WHERE id = " & $feed)
    defer: finalize(kept)
    check kept.step() and kept.colInt(0) == 1
    let left = db.prepare("SELECT count(*) FROM folder WHERE id IN (" & $ids[1] & ", " & $ids[199] & ")")
    defer: finalize(left)
    check left.step() and left.colInt(0) == 0

  test "WAL with synchronous NORMAL, and the starred index serves the STARRED queries":
    let db = openStore(path)
    defer: close(db)
    let mode = db.prepare("PRAGMA journal_mode")
    defer: finalize(mode)
    check mode.step() and mode.colText(0) == "wal"
    let sync = db.prepare("PRAGMA synchronous")
    defer: finalize(sync)
    check sync.step() and sync.colInt(0) == 1     # 1 = NORMAL: no fsync per mark-read
    for sql in ["SELECT count(*) FROM story WHERE starred = 1",
                "SELECT id FROM story WHERE starred = 1 ORDER BY published DESC LIMIT 300"]:
      let plan = db.prepare("EXPLAIN QUERY PLAN " & sql)
      var detail = ""
      while plan.step(): detail.add plan.colText(3) & ";"
      finalize(plan)
      check "story_starred" in detail

suite "migration of an existing database":
  let path = getTempDir() / ("feedmatrix_migrate_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)

  test "a database left at version 4 keeps its data and gets the starred index":
    block old:                                    # the state a user's file is in before this release
      let db = openStore(path)
      defer: close(db)
      let feed = db.addFeed("https://old.example/rss", "Old")
      db.exec("INSERT INTO story (feed_id, guid_key, title, text, starred, read) VALUES (" & $feed & ", 'k', 'kept', 'body', 1, 1)")
      db.exec("DROP INDEX story_starred; DROP INDEX story_later; ALTER TABLE story DROP COLUMN later")
      db.exec("ALTER TABLE feed DROP COLUMN rank; ALTER TABLE feed DROP COLUMN rank_at; ALTER TABLE feed DROP COLUMN images; ALTER TABLE feed DROP COLUMN view; ALTER TABLE feed DROP COLUMN fetched_by")   # as before the ranking, picture, view and fetched_by migrations
      db.exec("PRAGMA user_version = 4")
    let db = openStore(path)
    defer: close(db)
    check schemaVersion(db) == 11
    let row = db.prepare("SELECT title, text, starred, read FROM story")
    defer: finalize(row)
    check row.step() and row.colText(0) == "kept" and row.colText(1) == "body" and row.colInt(2) == 1 and row.colInt(3) == 1
    let plan = db.prepare("EXPLAIN QUERY PLAN SELECT count(*) FROM story WHERE starred = 1")
    defer: finalize(plan)
    var detail = ""
    while plan.step(): detail.add plan.colText(3)
    check "story_starred" in detail
    check db.searchStories("kept").len == 1       # the full-text index survived

  test "a database at version 10 gets its untitled stories named by date":
    block old:
      let db = openStore(path)
      defer: close(db)
      let feed = db.addFeed("https://u.example/rss", "U")
      db.exec("INSERT INTO story (feed_id, guid_key, title, published) VALUES (" & $feed & ", 'untitled', ' ', 1700000000)")
      db.exec("PRAGMA user_version = 10")
    let db = openStore(path)
    defer: close(db)
    let row = db.prepare("SELECT title FROM story WHERE guid_key = 'untitled'")
    defer: finalize(row)
    check row.step() and row.colText(0) == fromUnix(1700000000).local.format("yyyy-MM-dd HH:mm")

  test "opening a current database again changes nothing":
    let db = openStore(path)
    defer: close(db)
    check schemaVersion(db) == 11

  test "bumpRank counts uses and halves them after 14 days":
    let db = openStore(path)
    defer: close(db)
    let a = db.addFeed("https://rank.example/a", "A")
    let b = db.addFeed("https://rank.example/b", "B")
    db.bumpRank(a, 1000); db.bumpRank(a, 1000); db.bumpRank(b, 1000)
    var ranks: Table[int64, float]
    for f in db.feedInfos(1000): ranks[f.id] = f.rank
    check ranks[a] == 2.0 and ranks[b] == 1.0
    for f in db.feedInfos(1000 + 14 * 86400):
      if f.id == a: check abs(f.rank - 1.0) < 1e-9

  test "pictures are off for a feed until switched on":
    let db = openStore(path)
    defer: close(db)
    let feed = db.addFeed("https://pictures.example/rss", "P")
    proc shown(): bool =
      for f in db.feedInfos():
        if f.id == feed: return f.images
    check not shown()
    db.setFeedImages(feed, true)
    check shown()
    db.setFeedImages(feed, false)
    check not shown()
