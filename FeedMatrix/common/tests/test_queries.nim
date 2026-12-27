## The reading side of the store: feed list, story lists and filters, read and star state, feed statistics.
##
## Input:  a throw-away database with a few feeds and stories.
## Output: the test results.
import std/[os, sequtils]
import unittest2
import store/store, queries/queries

suite "queries":
  let path = getTempDir() / ("feedmatrix_queries_" & $getCurrentProcessId() & ".db")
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

  test "feedIds lists only the stories of those feeds (★ FEATURED)":
    check db.stories(feedIds = [b]).mapIt(it.title) == @["story 3"]
    check db.stories(feedIds = [a, b]).len == 3
    check db.stories().len == 3   # none given: no filter

  test "failedOnly lists the stories of feeds whose last fetch failed":
    check db.stories(failedOnly = true).len == 0
    db.exec("UPDATE feed SET error = 'HTTP 404' WHERE id = " & $b)
    check db.stories(failedOnly = true).mapIt(it.title) == @["story 3"]
    db.exec("UPDATE feed SET error = '' WHERE id = " & $b)
    check db.stories(failedOnly = true).len == 0

  test "setFeedErrors takes the daemon's errors by url and says whether anything changed":
    check db.setFeedErrors([("https://b.example/rss", "HTTP 404", 0'i64), ("https://unknown.example/rss", "HTTP 500", 0'i64)])
    check db.feedInfos()[1].error == "HTTP 404"
    check not db.setFeedErrors([("https://b.example/rss", "HTTP 404", 0'i64)])   # the same again: no change
    check db.setFeedErrors([("https://b.example/rss", "", 0'i64)])
    check db.feedInfos().allIt(it.error == "")

  test "setFeedErrors takes the daemon's time of its last try with its outcome, 0 keeps the time there":
    db.exec("UPDATE feed SET last_fetch = 1000 WHERE id = " & $b)     # the own fetcher's success
    db.exec("UPDATE feed SET fetched_by = 'feedmatrix' WHERE id = " & $b)
    check db.setFeedErrors([("https://b.example/rss", "fetch failed", 2000'i64)])
    check db.feedStats(b, 3000).lastFetch == 2000 and db.feedStats(b, 3000).error == "fetch failed"
    check db.feedStats(b, 3000).fetchedBy == "daemon"                                 # the daemon's time: its fetch
    check not db.setFeedErrors([("https://b.example/rss", "fetch failed", 0'i64)])   # time unknown: kept, no change
    check db.setFeedErrors([("https://b.example/rss", "", 2500'i64)])                 # only the time is new
    check db.feedStats(b, 3000).lastFetch == 2500
    check db.setFeedErrors([("https://b.example/rss", "", 0'i64)]) == false

  test "star, mark all read, body, ids in order":
    let first = db.stories()[0]
    db.toggleStar(first.id)
    check db.stories(starredOnly = true).len == 1
    db.toggleStar(first.id)
    check db.stories(starredOnly = true).len == 0
    let all = db.stories()
    db.setLater(all[0].id, 200)                               # the newest put on the list last
    db.setLater(all[^1].id, 100)
    check db.stories(laterOnly = true).mapIt(it.id) == @[all[^1].id, all[0].id]   # first put on the list first
    check db.stories(laterOnly = true)[1].later == 200
    check db.stories(starredOnly = true).len == 0             # a separate mark
    db.setLater(all[0].id, 0); db.setLater(all[^1].id, 0)
    check db.stories(laterOnly = true).len == 0
    db.markAllRead(b)
    check db.feedInfos()[1].unread == 0 and db.feedInfos()[0].unread == 1
    db.markAllRead()
    check db.stories(unreadOnly = true).len == 0
    check db.storyBody(first.id).text == "body 3"
    let ids = db.searchStories("story")
    check db.storiesByIds(ids).len == 3 and db.storiesByIds([int64(9999)]).len == 0

  test "mark read only what is older, in a feed or a folder":
    db.exec("UPDATE story SET read = 0")
    db.markAllRead(a, olderThan = 150)                       # only story 1 (t=100) of feed a
    check db.stories(unreadOnly = true).mapIt(it.title) == @["story 3", "story 2"]
    let folder = db.addFolder("old")
    db.exec("UPDATE feed SET folder_id = " & $folder & " WHERE id = " & $b)
    db.markAllRead(olderThan = 350, folderId = folder)      # story 3 is in the folder, story 2 is not
    check db.stories(unreadOnly = true).mapIt(it.title) == @["story 2"]
    db.exec("UPDATE feed SET folder_id = NULL")
    db.markAllRead(olderThan = 150)
    check db.stories(unreadOnly = true).len == 1             # nothing that new is left but story 2
    db.markAllRead(olderThan = 250)
    check db.stories(unreadOnly = true).len == 0

  test "unreadIds names exactly the stories markAllRead changes":
    db.exec("UPDATE story SET read = 0")
    let folder = db.addFolder("ids")
    db.exec("UPDATE feed SET folder_id = " & $folder & " WHERE id = " & $b)
    for (feed, older, inFolder) in [(0'i64, 0'i64, 0'i64), (a, 0'i64, 0'i64), (0'i64, 250'i64, 0'i64), (0'i64, 0'i64, folder), (a, 150'i64, 0'i64)]:
      db.exec("UPDATE story SET read = 0")
      let ids = db.unreadIds(feed, older, inFolder)
      db.markAllRead(feed, older, inFolder)
      let changed = db.stories().filterIt(it.read).mapIt(it.id)
      check ids.len == changed.len and ids.allIt(it in changed)
    db.exec("UPDATE story SET read = 0")
    db.setRead(db.stories()[0].id)
    check db.unreadIds().len == 2                            # an already read story is not listed
    db.exec("UPDATE feed SET folder_id = NULL")
    db.exec("UPDATE story SET read = 0")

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

suite "story filters":
  # The WHERE clause of stories() is built from the filters in use; every combination has to agree with a plain filter.
  let path = getTempDir() / ("feedmatrix_filters_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)
  let db = openStore(path)
  defer: close(db)
  let top = db.addFolder("top")
  let sub = db.addFolder("sub", top)
  let other = db.addFolder("other")
  let inTop = db.addFeed("https://top.example/rss", "Top", top)
  let inSub = db.addFeed("https://sub.example/rss", "Sub", sub)
  let inOther = db.addFeed("https://other.example/rss", "Other", other)
  let loose = db.addFeed("https://loose.example/rss", "Loose")
  var ids: seq[int64]                       # story i has published = 100 + i
  for i, feed in [inTop, inSub, inOther, loose, inTop, inSub, inOther, loose]:
    db.exec("INSERT INTO story (feed_id, guid_key, title, published) VALUES (" & $feed & ", 'g" & $i & "', 't" & $i & "', " & $(100 + i) & ")")
    ids.add db.lastRowId()
  db.setRead(ids[0]); db.setRead(ids[5]); db.setRead(ids[6])
  db.toggleStar(ids[0]); db.toggleStar(ids[1]); db.toggleStar(ids[6])

  proc titles(rows: seq[StoryRow]): seq[string] =
    ## The titles of stories.
    ## Input:  rows: the stories
    ## Output: their titles in order
    for r in rows: result.add r.title

  test "no filter is newest first, ties broken by id":
    check db.stories().titles == @["t7", "t6", "t5", "t4", "t3", "t2", "t1", "t0"]

  test "starred, unread and both":
    check db.stories(starredOnly = true).titles == @["t6", "t1", "t0"]
    check db.stories(unreadOnly = true).titles == @["t7", "t4", "t3", "t2", "t1"]
    check db.stories(starredOnly = true, unreadOnly = true).titles == @["t1"]

  test "folder takes its subfolders, and combines with unread and starred":
    check db.stories(folderId = top).titles == @["t5", "t4", "t1", "t0"]
    check db.stories(folderId = sub).titles == @["t5", "t1"]
    check db.stories(folderId = top, unreadOnly = true).titles == @["t4", "t1"]
    check db.stories(folderId = top, starredOnly = true).titles == @["t1", "t0"]
    check db.stories(folderId = top, starredOnly = true, unreadOnly = true).titles == @["t1"]
    check db.stories(folderId = other).titles == @["t6", "t2"]

  test "feed combines with unread, starred and limit":
    check db.stories(inTop).titles == @["t4", "t0"]
    check db.stories(inTop, unreadOnly = true).titles == @["t4"]
    check db.stories(inTop, starredOnly = true).titles == @["t0"]
    check db.stories(inTop, starredOnly = true, unreadOnly = true).len == 0
    check db.stories(limit = 3).titles == @["t7", "t6", "t5"]
    check db.stories(limit = 0).len == 0

  test "an unknown feed or folder gives nothing, the loose feed is in no folder":
    check db.stories(feedId = 9999).len == 0 and db.stories(folderId = 9999).len == 0
    check db.stories(loose).len == 2 and db.stories(loose, unreadOnly = true).len == 2

  test "toggling a star twice restores the view":
    let before = db.stories(starredOnly = true).titles
    db.toggleStar(ids[2]); db.toggleStar(ids[2])
    check db.stories(starredOnly = true).titles == before

  test "the unread count of a folder and the starred filter follow read and star state":
    var topFolder: FolderInfo
    for f in db.folderInfos(db.feedInfos()):
      if f.id == top: topFolder = f
    check topFolder.unread == 2                 # t4 and t1; the subfolder's feed counts up the chain
    db.setRead(ids[4])
    check db.stories(folderId = top, unreadOnly = true).titles == @["t1"]
    db.setRead(ids[4], false)
    check db.stories(folderId = top, unreadOnly = true).titles == @["t4", "t1"]

  test "storyImageUrl is the stored picture, empty for no picture or an unknown id; storiesByIds keeps the given order":
    let ids = db.stories().mapIt(it.id)
    db.exec("UPDATE story SET image_url = 'https://i.example/p.jpg' WHERE id = " & $ids[0])
    check db.storyImageUrl(ids[0]) == "https://i.example/p.jpg"
    check db.storyImageUrl(ids[1]) == "" and db.storyImageUrl(99999) == ""
    check db.storiesByIds([ids[2], ids[0]]).mapIt(it.id) == @[ids[2], ids[0]]

suite "queries: feed stats":
  let path = getTempDir() / ("feedmatrix_stats_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)
  let db = openStore(path)
  defer: close(db)
  let feed = db.addFeed("https://s.example/rss", "Stats")
  let empty = db.addFeed("https://e.example/rss", "Empty")
  let now = 100 * 86400'i64
  for (guid, published, read, starred) in [("1", now - 86400, 0, 0), ("2", now - 10 * 86400, 1, 1), ("3", now - 50 * 86400, 1, 0)]:
    db.exec("INSERT INTO story (feed_id, guid_key, title, published, read, starred) VALUES (" & $feed & ", '" & guid &
            "', 't', " & $published & ", " & $read & ", " & $starred & ")")

  test "counts, date range and the last 7 / 30 days":
    let stats = db.feedStats(feed, now)
    check stats.total == 3 and stats.unread == 1 and stats.read == 2 and stats.starred == 1
    check stats.last7 == 1 and stats.last30 == 2
    check stats.oldest == now - 50 * 86400 and stats.newest == now - 86400
    check stats.url == "https://s.example/rss"

  test "a feed without stories gives zeros":
    let stats = db.feedStats(empty, now)
    check stats.total == 0 and stats.last30 == 0 and stats.oldest == 0 and stats.url == "https://e.example/rss"

  test "the website comes from the newest story's link, else from the feed address":
    check db.feedStats(feed, now).site == "https://s.example/"   # the stories have no links
    db.exec("UPDATE story SET url = 'https://www.site.example/2024/post?x=1' WHERE feed_id = " & $feed & " AND guid_key = '1'")
    check db.feedStats(feed, now).site == "https://www.site.example/"
    check db.feedStats(empty, now).site == "https://e.example/"
    check originOf("ftp://x.example/a") == "" and originOf("https://") == "" and originOf("http://h.example") == "http://h.example/"
