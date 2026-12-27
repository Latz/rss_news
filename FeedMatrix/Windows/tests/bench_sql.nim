## Timing of every SQL statement the FeedMatrix runs, at two store sizes. The "x" column is time(large) / time(small): about
## 1 = index lookup, near the size ratio = scan of everything, so a missing index shows up without reading query plans.
##   nim c -r -d:release --hints:off --app:console -o:tests/bench_sql.exe tests/bench_sql.nim [smallFeeds] [largeFeeds] [storiesPerFeed]
##
## Input:  the two store sizes in feeds and the stories per feed.
## Output: a table of the statements with both times and their ratio on the console.
import std/[os, monotimes, times, strutils, algorithm]
import store/store, queries/queries, ingest/ingest, grid, fulltext

type Result = tuple[name: string, ms: float]

const Words = ["market", "climate", "election", "science", "software", "football", "energy", "health", "space", "economy",
               "court", "festival", "network", "policy", "research", "weather"]

proc medianMs(runs: int, body: proc()): float =
  ## Measures a piece of code.
  ## Input:  runs: how often it runs; body: the code
  ## Output: the median time per run in ms
  var times: seq[float]
  for _ in 1 .. runs:
    let started = getMonoTime()
    body()
    times.add float((getMonoTime() - started).inNanoseconds) / 1e6
  times.sort()
  times[times.len div 2]

proc addStory(insert: PStmt, feed: int64, feedNumber, storyNumber: int, now: int64) =
  ## Runs the prepared INSERT for one story: varied words, some undated, read and starred ones.
  ## Input:  insert: the prepared statement; feed: the feed's id; feedNumber, storyNumber: what the values are made from; now:
  ##         unix time
  ## Output: the story in the store
  let word = Words[(feedNumber + storyNumber) mod Words.len]
  insert.reset()
  insert.bindInt(1, feed); insert.bindText(2, "g" & $storyNumber)
  insert.bindText(3, word & " report " & $storyNumber & " from feed " & $feedNumber)
  insert.bindText(4, "author " & $(feedNumber mod 50)); insert.bindText(5, "https://f.example/" & $storyNumber)
  insert.bindInt(6, (if storyNumber mod 20 == 0: 0'i64 else: now - ((feedNumber * 7 + storyNumber * 3) mod 2000) * 3600))
  insert.bindText(7, word & " " & Words[(storyNumber * 5) mod Words.len] & " body text of the story " & $storyNumber)
  insert.bindInt(8, (if (feedNumber + storyNumber) mod 10 < 3: 1'i64 else: 0'i64))
  insert.bindInt(9, (if (feedNumber * storyNumber) mod 100 == 0: 1'i64 else: 0'i64))
  discard insert.step()

proc buildStore(path: string, feedCount, perFeed: int): PDb =
  ## Makes a store with folders, feeds and stories.
  ## Input:  path: the database file; feedCount: feeds; perFeed: stories per feed
  ## Output: the open store
  result = openStore(path)
  let db = result
  db.exec("BEGIN")
  var leaves: seq[int64]
  for top in 1 .. 10:
    let parent = db.addFolder("Top " & $top)
    for sub in 1 .. 5: leaves.add db.addFolder("Sub " & $top & "." & $sub, parent)
  let insert = db.prepare("""INSERT INTO story (feed_id, guid_key, title, author, url, published, text, read, starred)
    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)""")
  let now = getTime().toUnix
  for feedNumber in 1 .. feedCount:
    let feed = db.addFeed("https://f" & $feedNumber & ".example/rss", "Feed " & $feedNumber, leaves[feedNumber mod leaves.len])
    for storyNumber in 1 .. perFeed:
      insert.addStory(feed, feedNumber, storyNumber, now)
  insert.finalize()
  db.exec("COMMIT")
  db.ensureCache()

proc measure(feedCount, perFeed: int): seq[Result] =
  ## Measures the program's queries on a store of a given size.
  ## Input:  feedCount: feeds; perFeed: stories per feed
  ## Output: name and median time of each query
  let path = getTempDir() / ("feedmatrix_sqlbench_" & $getCurrentProcessId() & "_" & $feedCount & ".db")
  let db = buildStore(path, feedCount, perFeed)
  defer:
    close(db)
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)
  let now = getTime().toUnix
  let midFeed = int64(feedCount div 2)
  let folder = db.stories(limit = 1)[0].feedId   # any stored feed, for the single-feed calls
  var ids: seq[int64]
  for story in db.stories(limit = 300): ids.add story.id
  let someFolder = block:
    var id = 0'i64
    let st = db.prepare("SELECT id FROM folder WHERE parent IS NOT NULL LIMIT 1")
    if st.step(): id = st.colInt(0)
    st.finalize()
    id
  template add(label: string, runs: int, body: untyped) =
    ## Measures one query.
    ## Input:  label: its name; runs: how often it runs; body: the query
    ## Output: name and median time appended to `result`
    result.add((label, medianMs(runs, proc () = body)))
  add "feedInfos", 5: discard db.feedInfos(now)
  let feeds = db.feedInfos(now)
  add "folderInfos", 20: discard db.folderInfos(feeds)
  add "stories ALL", 50: discard db.stories()
  add "stories one feed", 200: discard db.stories(feedId = midFeed)
  add "stories one folder", 50: discard db.stories(folderId = someFolder)
  add "stories unread only", 50: discard db.stories(unreadOnly = true)
  add "stories starred only", 50: discard db.stories(starredOnly = true)
  add "searchStories 'mar'", 50: discard db.searchStories("mar", 300)
  add "searchStories 2 words", 50: discard db.searchStories("climate report", 300)
  add "storiesByIds (300)", 20: discard db.storiesByIds(ids)
  add "storyBody", 500: discard db.storyBody(ids[0])
  add "storyImageUrl", 500: discard db.storyImageUrl(ids[0])
  add "setRead x2", 200:
    db.setRead(ids[0], true); db.setRead(ids[0], false)
  add "toggleStar x2", 200:
    db.toggleStar(ids[0]); db.toggleStar(ids[0])
  add "feedStats", 200: discard db.feedStats(midFeed, now)
  add "bumpRank", 200: db.bumpRank(midFeed, now)
  add "heat (48 h)", 20: discard db.heat(now)
  add "cellIds", 200: discard db.cellIds(midFeed, now div 3600)
  add "storeText + cachedText", 200:
    db.storeText(ids[1], "page text " & $now); discard db.cachedText(ids[1])
  # writes that change many rows run in a transaction that is rolled back
  add "markAllRead (one feed)", 20:
    db.exec("BEGIN"); db.markAllRead(feedId = midFeed); db.exec("ROLLBACK")
  add "markAllRead (one folder)", 10:
    db.exec("BEGIN"); db.markAllRead(folderId = someFolder); db.exec("ROLLBACK")
  add "markAllRead (everything)", 5:
    db.exec("BEGIN"); db.markAllRead(); db.exec("ROLLBACK")
  discard folder

let smallFeeds = if paramCount() >= 1: parseInt(paramStr(1)) else: 500
let largeFeeds = if paramCount() >= 2: parseInt(paramStr(2)) else: 5000
let perFeed = if paramCount() >= 3: parseInt(paramStr(3)) else: 20
let small = measure(smallFeeds, perFeed)
let large = measure(largeFeeds, perFeed)
echo "statement".alignLeft(30), ($smallFeeds & " feeds").align(14), ($largeFeeds & " feeds").align(14), "x".align(8)
echo "(ms, median; ", perFeed, " stories per feed; size ratio ", largeFeeds div smallFeeds, ")"
for index, row in small:
  let ratio = large[index].ms / max(row.ms, 0.0005)
  echo row.name.alignLeft(30), formatFloat(row.ms, ffDecimal, 3).align(14), formatFloat(large[index].ms, ffDecimal, 3).align(14),
       formatFloat(ratio, ffDecimal, 1).align(8)
