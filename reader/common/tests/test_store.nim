import std/os
import unittest2
import store

suite "store":
  let path = getTempDir() / ("reader_store_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)

  test "migrates a fresh database and is idempotent on reopen":
    var db = openStore(path)
    check schemaVersion(db) == 2
    let folder = db.addFolder("News")
    let feed = db.addFeed("https://a.example/rss", "A", folder)
    check feed > 0
    close(db)
    db = openStore(path)
    defer: close(db)
    check schemaVersion(db) == 2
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
