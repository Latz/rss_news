## Opening the database (schema, version check) and the subscriptions in it.
##
## Input:  database files in the temp folder: new ones and existing ones.
## Output: the test results.
import std/[os, strutils, tables, times]
import unittest2
import store/store, queries/queries

suite "store":
  let path = getTempDir() / ("feedmatrix_store_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)

  test "a fresh database gets the schema, opening it again changes nothing":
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

suite "an existing database":
  let path = getTempDir() / ("feedmatrix_existing_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)

  test "a database of an earlier version is refused and keeps its data":
    block old:
      let db = openStore(path)
      defer: close(db)
      discard db.addFeed("https://old.example/rss", "Old")
      db.exec("PRAGMA user_version = 4")
    expect SqliteError: discard openStore(path)
    let db = openDb(path)
    check schemaVersion(db) == 4
    let row = db.prepare("SELECT title FROM feed")
    check row.step() and row.colText(0) == "Old"
    finalize(row)
    db.exec("PRAGMA user_version = 11")   # the next tests use the file
    close(db)

  test "a version 11 database without story_feed_published gets it, and a feed's list needs no sorting":
    block old:
      let db = openStore(path)
      defer: close(db)
      db.exec("DROP INDEX story_feed_published")
    let db = openStore(path)
    defer: close(db)
    proc plan(sql: string): string =
      ## How SQLite would run a statement.
      ## Input:  sql: the statement
      ## Output: the lines of the query plan
      let st = db.prepare("EXPLAIN QUERY PLAN " & sql)
      defer: finalize(st)
      while st.step(): result.add st.colText(3) & "\n"
    let list = plan("SELECT title FROM story WHERE feed_id = 1 ORDER BY published DESC, id DESC LIMIT 300")
    check "story_feed_published" in list and "TEMP B-TREE" notin list
    check "story_starred" in plan("SELECT count(*) FROM story WHERE starred = 1")   # the counts of model.markedCount
    check "story_later" in plan("SELECT count(*) FROM story WHERE later > 0")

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
      ## The feed's pictures are switched on.
      ## Input:  none (db, feed)
      ## Output: true: they are
      for f in db.feedInfos():
        if f.id == feed: return f.images
    check not shown()
    db.setFeedImages(feed, true)
    check shown()
    db.setFeedImages(feed, false)
    check not shown()
