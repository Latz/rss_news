## The feed list with unread counts, and what is kept per feed: view, pictures, rank, fetch errors.
##
## Input:  the open database; a feed id with its new view, picture setting or use; the fetch errors a feed daemon
##         reported.
## Output: the feeds as seq[FeedInfo]; changed rows of the feed table; whether a reported error or time was new.
import std/[tables, math]
import ../store/store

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
