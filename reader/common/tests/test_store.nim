import std/os
import unittest2
import store

suite "store":
  let path = getTempDir() / ("reader_store_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)

  test "migrates a fresh database and is idempotent on reopen":
    var db = openStore(path)
    check schemaVersion(db) == 3
    let folder = db.addFolder("News")
    let feed = db.addFeed("https://a.example/rss", "A", folder)
    check feed > 0
    close(db)
    db = openStore(path)
    defer: close(db)
    check schemaVersion(db) == 3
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
