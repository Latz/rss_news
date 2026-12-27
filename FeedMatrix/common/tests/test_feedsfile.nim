## feeds.json: written from the store, applied to the store, saved in one step.
##
## Input:  databases and feeds.json texts, valid and damaged, in the temp folder.
## Output: the test results.
import std/[os, json, strutils, tables, times]
import unittest2
import store/store, queries/queries, feedsfile/feedsfile

proc fresh(name: string): (PDb, string) =
  ## Makes a new store in the temp folder.
  ## Input:  name: part of the file name
  ## Output: the open store and its path
  let path = getTempDir() / ("feedmatrix_feedsfile_" & name & "_" & $getCurrentProcessId() & ".db")
  (openStore(path), path)

proc cleanup(db: PDb, path: string) =
  ## Closes a store and deletes its files.
  ## Input:  db: the store; path: the database file
  ## Output: the files gone
  close(db)
  for ext in ["", "-wal", "-shm"]: removeFile(path & ext)

proc urls(db: PDb): seq[string] =
  ## The feeds in the store.
  ## Input:  db: the store
  ## Output: their addresses, by title
  for f in db.feedInfos(): result.add f.url

proc storyCount(db: PDb): int =
  ## How many stories the store holds.
  ## Input:  db: the store
  ## Output: the number
  let st = db.prepare("SELECT count(*) FROM story")
  defer: finalize(st)
  discard st.step()
  int(st.colInt(0))

suite "feeds.json: store to file":
  test "folders, titles and the empty folder are written; an untitled feed has no title":
    let (db, path) = fresh("out")
    defer: cleanup(db, path)
    let tech = db.addFolder("Tech", db.addFolder("News"))
    discard db.addFolder("Empty")
    discard db.addFeed("https://a.example/rss", "Alpha", tech)
    discard db.addFeed("https://b.example/rss")
    let root = parseJson(db.feedsToJson())
    check root["version"].getInt == 1
    check root["folders"].len == 3 and %["News", "Tech"] in root["folders"].elems and %["Empty"] in root["folders"].elems
    var byUrl: Table[string, JsonNode]
    for f in root["feeds"]: byUrl[f["url"].getStr] = f
    check byUrl["https://a.example/rss"]["title"].getStr == "Alpha"
    check byUrl["https://a.example/rss"]["folder"] == %["News", "Tech"]
    check not byUrl["https://b.example/rss"].hasKey("title") and not byUrl["https://b.example/rss"].hasKey("folder")

  test "written and applied again, nothing changes":
    let (db, path) = fresh("round")
    defer: cleanup(db, path)
    discard db.addFeed("https://a.example/rss", "Alpha", db.addFolder("F"))
    discard db.addFeed("https://b.example/rss")
    db.exec("INSERT INTO story (feed_id, guid_key, title) SELECT id, 'g', 't' FROM feed")
    let text = db.feedsToJson()
    let res = db.applyFeedsJson(text)
    check res.ok and res.added == 0 and res.removed == 0 and res.changed == 0
    check db.feedsToJson() == text and db.storyCount == 2

  test "the picture setting is written only when on, and read back":
    let (db, path) = fresh("pictures")
    defer: cleanup(db, path)
    let a = db.addFeed("https://a.example/rss", "Alpha")
    discard db.addFeed("https://b.example/rss", "Beta")
    db.setFeedImages(a, true)
    let text = db.feedsToJson()
    var byUrl: Table[string, JsonNode]
    for f in parseJson(text)["feeds"]: byUrl[f["url"].getStr] = f
    check byUrl["https://a.example/rss"]["images"].getBool and not byUrl["https://b.example/rss"].hasKey("images")
    let res = db.applyFeedsJson(text)
    check res.ok and res.changed == 0 and db.feedsToJson() == text

  test "the view is written only when the feed has its own, and follows the file (unknown name = default)":
    let (db, path) = fresh("view")
    defer: cleanup(db, path)
    let a = db.addFeed("https://a.example/rss", "Alpha")
    discard db.addFeed("https://b.example/rss", "Beta")
    db.setFeedView(a, rvText)
    let text = db.feedsToJson()
    var byUrl: Table[string, JsonNode]
    for f in parseJson(text)["feeds"]: byUrl[f["url"].getStr] = f
    check byUrl["https://a.example/rss"]["view"].getStr == "text" and not byUrl["https://b.example/rss"].hasKey("view")
    check db.applyFeedsJson(text).changed == 0
    let res = db.applyFeedsJson("""{"feeds": [{"url": "https://a.example/rss", "title": "Alpha", "view": "nope"},
      {"url": "https://b.example/rss", "title": "Beta"}, {"url": "https://n.example/rss", "view": "feed"}]}""")
    check res.ok and res.changed == 1 and res.added == 1
    var views: Table[string, ReadView]
    for f in db.feedInfos(): views[f.url] = f.view
    check views["https://a.example/rss"] == rvDefault and views["https://b.example/rss"] == rvDefault and views["https://n.example/rss"] == rvFeed

suite "feeds.json: file to store":
  test "the picture setting follows the file; a new feed takes it, a missing key is off":
    let (db, path) = fresh("pictures_in")
    defer: cleanup(db, path)
    let a = db.addFeed("https://a.example/rss", "Alpha")
    db.setFeedImages(a, true)
    let res = db.applyFeedsJson("""{"feeds": [{"url": "https://a.example/rss", "title": "Alpha"},
      {"url": "https://n.example/rss", "title": "New", "images": true}]}""")
    check res.ok and res.changed == 1 and res.added == 1
    var images: Table[string, bool]
    for f in db.feedInfos(): images[f.url] = f.images
    check not images["https://a.example/rss"] and images["https://n.example/rss"]

  test "an \"images\" that is not true or false counts as off":
    let (db, path) = fresh("pictures_odd")
    defer: cleanup(db, path)
    let res = db.applyFeedsJson("""{"feeds": [{"url": "https://a.example/rss", "images": "yes"},
      {"url": "https://b.example/rss", "images": 1}, {"url": "https://c.example/rss", "images": null}]}""")
    check res.ok and res.added == 3
    var anyOn = false
    for f in db.feedInfos(): anyOn = anyOn or f.images
    check not anyOn

  test "new feeds, folders at any depth, plain address strings":
    let (db, path) = fresh("in")
    defer: cleanup(db, path)
    let res = db.applyFeedsJson("""{"folders": [["Solo"]], "feeds": [
      {"url": "https://a.example/rss", "title": "Alpha", "folder": ["A", "B", "C"]},
      "https://b.example/rss",
      {"url": "https://c.example/rss", "folder": "Top"}]}""")
    check res.ok and res.added == 3
    var folderOf: Table[string, string]
    for f in db.feedInfos(): folderOf[f.url] = $f.folderId
    check db.folderInfos(@[]).len == 5            # Solo, A, B, C, Top
    check db.feedInfos().len == 3
    check db.stories(folderId = 0).len == 0

  test "a feed missing from the file is deleted with its stories, the others keep theirs":
    let (db, path) = fresh("del")
    defer: cleanup(db, path)
    discard db.addFeed("https://a.example/rss", "A")
    discard db.addFeed("https://b.example/rss", "B")
    db.exec("INSERT INTO story (feed_id, guid_key, title) SELECT id, 'g', 't' FROM feed")
    let res = db.applyFeedsJson("""{"feeds": [{"url": "https://a.example/rss"}]}""")
    check res.ok and res.removed == 1
    check db.urls == @["https://a.example/rss"] and db.storyCount == 1

  test "a feed moves between folders and is renamed; read state stays":
    let (db, path) = fresh("move")
    defer: cleanup(db, path)
    let id = db.addFeed("https://a.example/rss", "Old", db.addFolder("One"))
    db.exec("INSERT INTO story (feed_id, guid_key, title, read, starred) VALUES (" & $id & ", 'g', 't', 1, 1)")
    let res = db.applyFeedsJson("""{"feeds": [{"url": "https://a.example/rss", "title": "New", "folder": ["Two"]}]}""")
    check res.ok and res.changed == 1
    let info = db.feedInfos()[0]
    check info.title == "New" and info.unread == 0
    check db.stories(starredOnly = true).len == 1
    check db.folderInfos(@[]).len == 1 and db.folderInfos(@[])[0].name == "Two"   # "One" is gone

  test "a folder not in the file goes, its parents of kept folders stay, its feeds fall to the top level":
    let (db, path) = fresh("folders")
    defer: cleanup(db, path)
    let a = db.addFolder("A")
    let b = db.addFolder("B", a)
    discard db.addFolder("Old")
    discard db.addFeed("https://x.example/rss", "X", b)
    let res = db.applyFeedsJson("""{"folders": [["A", "B"]], "feeds": [{"url": "https://x.example/rss"}]}""")
    check res.ok
    var names: seq[string]
    for f in db.folderInfos(@[]): names.add f.name
    check names == @["A", "B"]
    check db.feedInfos()[0].folderId == 0         # the file puts it at the top level

  test "nothing usable is applied: bad JSON, wrong shape, an empty list over a full store":
    let (db, path) = fresh("bad")
    defer: cleanup(db, path)
    discard db.addFeed("https://a.example/rss", "A")
    for text in ["", "{", "[]", "42", """{"feeds": 3}""", """{"feeds": []}""", """{"feeds": [{"title": "no url"}, "ftp://x/y", 7]}"""]:
      let res = db.applyFeedsJson(text)
      check not res.ok and res.error.len > 0
      check db.urls == @["https://a.example/rss"]
    check db.applyFeedsJson("""{"feeds": []}""").error.contains("kept")

  test "an empty file is fine for an empty store":
    let (db, path) = fresh("empty")
    defer: cleanup(db, path)
    check db.applyFeedsJson("""{"feeds": []}""").ok

  test "duplicates (case, trailing slash), unusable addresses and odd entries are skipped":
    let (db, path) = fresh("dup")
    defer: cleanup(db, path)
    let res = db.applyFeedsJson("""{"feeds": ["https://a.example/rss", "HTTPS://A.EXAMPLE/rss/", "javascript:alert(1)",
      {"url": "  https://b.example/rss  "}, null, 5, {"url": 7}]}""")
    check res.ok and res.added == 2
    check db.urls == @["https://a.example/rss", "https://b.example/rss"]

  test "a folder name with a slash is one name":
    let (db, path) = fresh("slash")
    defer: cleanup(db, path)
    check db.applyFeedsJson("""{"feeds": [{"url": "https://a.example/rss", "folder": ["a/b"]}]}""").ok
    check db.folderInfos(@[]).len == 1 and db.folderInfos(@[])[0].name == "a/b"
    check db.applyFeedsJson(db.feedsToJson()).changed == 0

  test "5000 feeds apply in a few seconds":
    let (db, path) = fresh("big")
    defer: cleanup(db, path)
    var feeds = newJArray()
    for i in 1 .. 5000: feeds.add %*{"url": "https://f" & $i & ".example/rss", "title": "Feed " & $i, "folder": ["F" & $(i mod 50)]}
    let t = epochTime()
    check db.applyFeedsJson($(%*{"feeds": feeds})).added == 5000
    check epochTime() - t < 5

suite "feeds.json: the file":
  test "written atomically over an existing file, no temp file left":
    let path = getTempDir() / ("feedmatrix_feedsfile_atomic_" & $getCurrentProcessId() & ".json")
    defer:
      removeFile(path)
      removeFile(path & ".tmp")
    writeFileAtomic(path, "one")
    writeFileAtomic(path, "two")
    check readFile(path) == "two" and not fileExists(path & ".tmp")
