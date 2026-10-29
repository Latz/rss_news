import std/os
import unittest2
import store, queries

suite "queries":
  let path = getTempDir() / ("reader_queries_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)
  let db = openStore(path)
  defer: close(db)
  let a = db.addFeed("https://a.example/rss", "Alpha")
  let b = db.addFeed("https://b.example/rss")
  for (feed, guid, t) in [(a, "1", 100), (a, "2", 200), (b, "3", 300)]:
    db.exec("INSERT INTO story (feed_id, guid_key, title, published, text) VALUES (" & $feed & ", '" & guid &
            "', 'story " & guid & "', " & $t & ", 'body " & guid & "')")

  test "river is newest first, a feed filters, unread counts follow read state":
    check db.stories().len == 3 and db.stories()[0].title == "story 3"
    check db.stories(a).len == 2
    check db.feedInfos()[0].title == "Alpha" and db.feedInfos()[0].unread == 2
    check db.feedInfos()[1].title == "https://b.example/rss"   # untitled feed shows its url
    db.setRead(db.stories(a)[0].id)
    check db.feedInfos()[0].unread == 1
    check db.stories(a, unreadOnly = true).len == 1

  test "star, mark all read, body, ids in order":
    let first = db.stories()[0]
    db.toggleStar(first.id)
    check db.stories(starredOnly = true).len == 1
    db.toggleStar(first.id)
    check db.stories(starredOnly = true).len == 0
    db.markAllRead(b)
    check db.feedInfos()[1].unread == 0 and db.feedInfos()[0].unread == 1
    db.markAllRead()
    check db.stories(unreadOnly = true).len == 0
    check db.storyBody(first.id).text == "body 3"
    let ids = db.searchStories("story")
    check db.storiesByIds(ids).len == 3 and db.storiesByIds([int64(9999)]).len == 0

  test "folder scope and unread sums reach any depth":
    var parent = 0'i64
    var chain: seq[int64]
    for level in 1 .. 150:
      parent = db.addFolder("d" & $level, parent); chain.add parent
    let deepFeed = db.addFeed("https://deep.example/rss", "Deep", chain[^1])
    db.exec("INSERT INTO story (feed_id, guid_key, title, published) VALUES (" & $deepFeed & ", 'd', 'deep story', 500)")
    let folders = db.folderInfos(db.feedInfos())
    for f in folders:
      if f.id == chain[0] or f.id == chain[^1]: check f.unread == 1
    check db.stories(folderId = chain[0]).len == 1 and db.stories(folderId = chain[^1]).len == 1
    check db.stories(folderId = chain[1]).len == 1 and db.stories(folderId = chain[^1] + 1000).len == 0
