## Reading side of the store: feed list with unread counts, story lists, read / star state.
import std/[tables, strutils, math]
import store

type
  ReadView* = enum            # what the reading pane shows of a story (feed.view holds its ord)
    rvDefault = "default"     # a feed's own: the setting's default view
    rvAuto = "auto"           # the program picks feed or page text (wantsPage)
    rvFeed = "feed"           # the feed's text only, the page is never loaded
    rvText = "text"           # the page's text without pictures
    rvStory = "story"         # the page's text with its pictures
  FeedInfo* = object
    id*, folderId*: int64     # folderId 0 = top level

    title*, url*, error*: string
    unread*: int
    recent*: int              # stories published in the last 30 days
    rank*: float              # use (clicks, reading time) decayed to now; see bumpRank
    images*: bool             # the reading pane shows its pictures
    view*: ReadView
  FolderInfo* = object
    id*, parent*: int64       # parent 0 = top level
    name*: string
    unread*: int              # own feeds and everything below, at any depth
  StoryRow* = object
    id*, feedId*, published*: int64
    title*, author*, feedTitle*: string
    read*, starred*: bool
    later*: int64             # when put on the read-later list, 0 = not on it
  StoryBody* = object
    title*, author*, url*, text*: string

type
  FeedStats* = object
    url*, error*: string
    site*: string                            ## the website: origin of the newest story's link, else of the feed address
    fetchedBy*: string                       ## who fetched at lastFetch: "feedmatrix", "daemon", "" = unknown
    lastFetch*, oldest*, newest*: int64      ## unix seconds, 0 = none
    total*, unread*, read*, starred*, last7*, last30*: int

const RankHalfLife = 14 * 86400.0

proc decayed(rank: float, at, now: int64): float = rank * pow(0.5, max(0.0, float(now - at)) / RankHalfLife)

proc feedInfos*(db: PDb, now = 0'i64): seq[FeedInfo] =
  let st = db.prepare("""SELECT f.id, CASE WHEN f.title = '' THEN f.url ELSE f.title END, f.url, f.error,
    (SELECT count(*) FROM story s WHERE s.feed_id = f.id AND s.read = 0), coalesce(f.folder_id, 0), f.rank, f.rank_at, f.images, f.view,
    (SELECT count(*) FROM story s WHERE s.feed_id = f.id AND s.published >= ?1 - 30 * 86400)
    FROM feed f ORDER BY lower(CASE WHEN f.title = '' THEN f.url ELSE f.title END)""")
  defer: finalize(st)
  st.bindInt(1, now)
  while st.step():
    result.add FeedInfo(id: st.colInt(0), title: st.colText(1), url: st.colText(2), error: st.colText(3), unread: int(st.colInt(4)),
                           folderId: st.colInt(5), rank: decayed(st.colFloat(6), st.colInt(7), now), images: st.colInt(8) != 0,
                           view: ReadView(clamp(st.colInt(9), 0, ord(ReadView.high))), recent: int(st.colInt(10)))

proc setFeedView*(db: PDb, feedId: int64, view: ReadView) =
  ## What the reading pane shows of the feed's stories.
  let st = db.prepare("UPDATE feed SET view = ?2 WHERE id = ?1")
  defer: finalize(st)
  st.bindInt(1, feedId); st.bindInt(2, int64(ord(view))); discard st.step()

proc setFeedImages*(db: PDb, feedId: int64, on: bool) =
  ## Whether the reading pane shows the feed's pictures.
  let st = db.prepare("UPDATE feed SET images = ?2 WHERE id = ?1")
  defer: finalize(st)
  st.bindInt(1, feedId); st.bindInt(2, int64(ord(on))); discard st.step()

proc originOf*(url: string): string =
  ## "https://host/" of an http(s) address, "" for anything else.
  let scheme = url.find("://")
  if scheme <= 0 or not url.toLowerAscii().startsWith("http"): return ""
  var hostEnd = url.find({'/', '?', '#'}, scheme + 3)
  if hostEnd < 0: hostEnd = url.len
  if hostEnd == scheme + 3: return ""
  url[0 ..< hostEnd] & "/"

proc feedStats*(db: PDb, feedId, now: int64): FeedStats =
  ## Numbers about one feed's stored stories; a story counts for the last N days by its `published` time.
  let st = db.prepare("""SELECT f.url, f.error, f.last_fetch, count(s.id), coalesce(sum(s.read = 0), 0), coalesce(sum(s.read), 0),
    coalesce(sum(s.starred), 0), coalesce(min(nullif(s.published, 0)), 0), coalesce(max(s.published), 0),
    coalesce(sum(s.published >= ?2 - 7 * 86400), 0), coalesce(sum(s.published >= ?2 - 30 * 86400), 0), f.fetched_by
    FROM feed f LEFT JOIN story s ON s.feed_id = f.id WHERE f.id = ?1 GROUP BY f.id""")
  defer: finalize(st)
  st.bindInt(1, feedId); st.bindInt(2, now)
  if st.step():
    result = FeedStats(url: st.colText(0), error: st.colText(1), lastFetch: st.colInt(2), total: int(st.colInt(3)),
                       unread: int(st.colInt(4)), read: int(st.colInt(5)), starred: int(st.colInt(6)), oldest: st.colInt(7),
                       newest: st.colInt(8), last7: int(st.colInt(9)), last30: int(st.colInt(10)), fetchedBy: st.colText(11))
  # the store keeps no channel link: the stories' links tell where the site is
  let link = db.prepare("SELECT url FROM story WHERE feed_id = ?1 AND url LIKE 'http%' ORDER BY published DESC, id DESC LIMIT 1")
  defer: finalize(link)
  link.bindInt(1, feedId)
  result.site = originOf(if link.step(): link.colText(0) else: result.url)

proc bumpRank*(db: PDb, feedId, now: int64, by = 1.0) =
  ## One more use of the feed (a click, or a headline looked at for a while); older uses count half after 14 days.
  let get = db.prepare("SELECT rank, rank_at FROM feed WHERE id = ?1")
  defer: finalize(get)
  get.bindInt(1, feedId)
  if not get.step(): return
  let upd = db.prepare("UPDATE feed SET rank = ?2, rank_at = ?3 WHERE id = ?1")
  defer: finalize(upd)
  upd.bindInt(1, feedId); upd.bindFloat(2, decayed(get.colFloat(0), get.colInt(1), now) + by); upd.bindInt(3, now)
  discard upd.step()

proc folderInfos*(db: PDb, feeds: openArray[FeedInfo]): seq[FolderInfo] =
  ## All folders by name; `feeds` (from feedInfos) supplies the unread counts, which are summed up the parent chain
  ## iteratively, so the nesting depth is not limited by the stack.
  let st = db.prepare("SELECT id, name, coalesce(parent, 0) FROM folder ORDER BY lower(name), id")
  defer: finalize(st)
  var index: Table[int64, int]
  while st.step():
    index[st.colInt(0)] = result.len
    result.add FolderInfo(id: st.colInt(0), name: st.colText(1), parent: st.colInt(2))
  for feed in feeds:
    var at = feed.folderId
    var steps = 0
    while at != 0 and index.hasKey(at) and steps <= result.len:   # `steps`: a damaged parent loop cannot hang this
      result[index[at]].unread += feed.unread
      at = result[index[at]].parent; inc steps

const StoryColumns = """SELECT s.id, s.feed_id, s.published, s.title, s.author,
  CASE WHEN f.title = '' THEN f.url ELSE f.title END, s.read, s.starred, s.later FROM story s JOIN feed f ON f.id = s.feed_id """

proc rowsOf(st: PStmt): seq[StoryRow] =
  while st.step():
    result.add StoryRow(id: st.colInt(0), feedId: st.colInt(1), published: st.colInt(2), title: st.colText(3),
                        author: st.colText(4), feedTitle: st.colText(5), read: st.colInt(6) != 0, starred: st.colInt(7) != 0,
                        later: st.colInt(8))

proc stories*(db: PDb, feedId = 0'i64, unreadOnly = false, starredOnly = false, limit = 300,
              folderId = 0'i64, laterOnly = false, failedOnly = false, feedIds: openArray[int64] = []): seq[StoryRow] =
  ## Newest first (laterOnly: first put on the list first). feedId 0 and folderId 0 = all feeds (river of news); folderId = that folder and all folders below it; feedIds = only these feeds.
  # Only the filters in use go into the SQL: a bound `?3 = 0 OR ...` cannot use story_starred or story_feed_unread.
  var where: seq[string]
  if feedId != 0: where.add "s.feed_id = ?1"
  if unreadOnly: where.add "s.read = 0"
  if starredOnly: where.add "s.starred = 1"
  if laterOnly: where.add "s.later > 0"
  if failedOnly: where.add "s.feed_id IN (SELECT id FROM feed WHERE error <> '')"
  if feedIds.len > 0:   # numbers only: nothing to quote
    var list: seq[string]
    for id in feedIds: list.add $id
    where.add "s.feed_id IN (" & list.join(",") & ")"
  if folderId != 0: where.add "s.feed_id IN (SELECT id FROM feed WHERE folder_id IN (SELECT id FROM sub))"
  let st = db.prepare("WITH RECURSIVE sub(id) AS (SELECT ?5 UNION SELECT f.id FROM folder f JOIN sub ON f.parent = sub.id) " &
                      StoryColumns & (if where.len > 0: "WHERE " & where.join(" AND ") & " " else: "") &
                      (if laterOnly: "ORDER BY s.later, s.id " else: "ORDER BY s.published DESC, s.id DESC ") & "LIMIT ?4")
  defer: finalize(st)
  st.bindInt(1, feedId); st.bindInt(4, limit); st.bindInt(5, folderId)
  result = rowsOf(st)

proc storiesByIds*(db: PDb, ids: openArray[int64]): seq[StoryRow] =
  ## In the order of `ids` (e.g. search ranking); unknown ids are skipped.
  let st = db.prepare(StoryColumns & "WHERE s.id = ?1")
  defer: finalize(st)
  for id in ids:
    st.reset(); st.bindInt(1, id)
    result.add rowsOf(st)

proc storyBody*(db: PDb, id: int64): StoryBody =
  let st = db.prepare("SELECT title, author, url, text FROM story WHERE id = ?1")
  defer: finalize(st)
  st.bindInt(1, id)
  if st.step(): StoryBody(title: st.colText(0), author: st.colText(1), url: st.colText(2), text: st.colText(3)) else: StoryBody()

proc storyImageUrl*(db: PDb, id: int64): string =
  ## The feed's own picture of a story, "" if it had none (or was stored before pictures were kept).
  let st = db.prepare("SELECT image_url FROM story WHERE id = ?1")
  defer: finalize(st)
  st.bindInt(1, id)
  if st.step(): st.colText(0) else: ""

proc storyThumbUrl*(db: PDb, id: int64): string =
  ## The feed's picture of a story for a thumbnail: its smaller variant when the feed offers one, "" if none.
  let st = db.prepare("SELECT CASE WHEN thumb_url <> '' THEN thumb_url ELSE image_url END FROM story WHERE id = ?1")
  defer: finalize(st)
  st.bindInt(1, id)
  if st.step(): st.colText(0) else: ""

proc setRead*(db: PDb, id: int64, read = true) =
  let st = db.prepare("UPDATE story SET read = ?2 WHERE id = ?1")
  defer: finalize(st)
  st.bindInt(1, id); st.bindInt(2, int64(read))
  discard st.step()

proc toggleStar*(db: PDb, id: int64) =
  db.exec("UPDATE story SET starred = 1 - starred WHERE id = " & $id)

proc setLater*(db: PDb, id, at: int64) =
  ## Puts the story on the read-later list as of `at` (unix seconds), 0 takes it off.
  db.exec("UPDATE story SET later = " & $at & " WHERE id = " & $id)

proc unreadStatement(db: PDb, action: string, feedId, olderThan, folderId: int64): PStmt =
  var where = @["read = 0"]
  if feedId != 0: where.add "feed_id = ?1"
  if olderThan != 0: where.add "published < ?2"
  if folderId != 0: where.add "feed_id IN (SELECT id FROM feed WHERE folder_id IN (SELECT id FROM sub))"
  result = db.prepare("WITH RECURSIVE sub(id) AS (SELECT ?3 UNION SELECT f.id FROM folder f JOIN sub ON f.parent = sub.id) " &
                      action & " WHERE " & where.join(" AND "))
  result.bindInt(1, feedId); result.bindInt(2, olderThan); result.bindInt(3, folderId)

proc markAllRead*(db: PDb, feedId = 0'i64, olderThan = 0'i64, folderId = 0'i64) =
  ## feedId 0 and folderId 0 = every feed; folderId = that folder and all below it; olderThan (unix time, 0 = no limit):
  ## only stories published before it.
  let st = db.unreadStatement("UPDATE story SET read = 1", feedId, olderThan, folderId)
  defer: finalize(st)
  discard st.step()

proc isMuted*(title: string, words: openArray[string]): bool =
  ## The headline holds one of the :mute words (ASCII case ignored, as SQLite's LIKE in markMutedRead).
  let lower = title.toLowerAscii
  for word in words:
    if word.len > 0 and word.toLowerAscii in lower: return true

proc markMutedRead*(db: PDb, words: openArray[string]): int =
  ## Unread stories whose headline holds one of `words` become read, except starred and read-later ones; how many.
  if words.len == 0: return 0
  var likes: seq[string]
  for index in 0 ..< words.len: likes.add "title LIKE ?" & $(index + 1) & " ESCAPE '\\'"
  let where = " WHERE read = 0 AND starred = 0 AND later = 0 AND (" & likes.join(" OR ") & ")"
  for action in ["SELECT count(*) FROM story", "UPDATE story SET read = 1"]:
    let st = db.prepare(action & where)
    for index, word in words:
      st.bindText(index + 1, "%" & word.multiReplace(("\\", "\\\\"), ("%", "\\%"), ("_", "\\_")) & "%")
    if st.step() and result == 0: result = int(st.colInt(0))
    finalize(st)

proc staleFeeds*(db: PDb, before: int64): seq[tuple[id: int64, title, url: string, newest: int64]] =
  ## The feeds whose newest stored story was published before `before` (unix time), or that have none; the stalest first.
  let st = db.prepare("SELECT f.id, f.title, f.url, coalesce(max(s.published), 0) AS newest FROM feed f " &
                      "LEFT JOIN story s ON s.feed_id = f.id GROUP BY f.id HAVING newest < ?1 ORDER BY newest, f.title")
  defer: finalize(st)
  st.bindInt(1, before)
  while st.step(): result.add (st.colInt(0), st.colText(1), st.colText(2), st.colInt(3))

proc unreadIds*(db: PDb, feedId = 0'i64, olderThan = 0'i64, folderId = 0'i64): seq[int64] =
  ## The stories markAllRead with the same arguments would change (for undo).
  let st = db.unreadStatement("SELECT id FROM story", feedId, olderThan, folderId)
  defer: finalize(st)
  while st.step(): result.add st.colInt(0)

proc setFeedErrors*(db: PDb, errors: openArray[tuple[url, error: string, lastFetch: int64]]): bool =
  ## The fetch errors a feed daemon reported, by url ("" = fine), with the time of its last try (unix, 0 = unknown:
  ## last_fetch stays), so the time and the outcome come from the same fetcher; feeds not in the database are skipped.
  ## True when a feed's error or time changed (the SOURCES rows need a reload then).
  var current = initTable[string, tuple[error: string, lastFetch: int64]]()
  let read = db.prepare("SELECT url, error, last_fetch FROM feed")
  while read.step(): current[read.colText(0)] = (read.colText(1), read.colInt(2))
  finalize(read)
  let upd = db.prepare("UPDATE feed SET error = ?2, last_fetch = ?3, fetched_by = CASE WHEN ?4 THEN 'daemon' ELSE fetched_by END WHERE url = ?1")
  defer: finalize(upd)
  for entry in errors:
    if entry.url notin current: continue
    let now = current[entry.url]
    let lastFetch = if entry.lastFetch > 0: entry.lastFetch else: now.lastFetch
    if now.error != entry.error or now.lastFetch != lastFetch:
      upd.reset(); upd.bindText(1, entry.url); upd.bindText(2, entry.error); upd.bindInt(3, lastFetch)
      upd.bindInt(4, int64(entry.lastFetch > 0))   # the time is the daemon's: so is the fetch
      discard upd.step()
      result = true
