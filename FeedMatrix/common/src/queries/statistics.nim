## Numbers about the feeds: one feed's stories, and which feeds went quiet.
##
## Input:  the open database, a feed id or a time limit (unix seconds).
## Output: the numbers of one feed as FeedStats; the feeds without a story since the limit; the origin of an address.
##         Nothing is changed.
import std/strutils
import ../store/store

type
  FeedStats* = object
    url*, error*: string
    site*: string                            ## the website: origin of the newest story's link, else of the feed address
    fetchedBy*: string                       ## who fetched at lastFetch: "feedmatrix", "daemon", "" = unknown
    lastFetch*, oldest*, newest*: int64      ## unix seconds, 0 = none
    total*, unread*, read*, starred*, last7*, last30*: int

proc originOf*(url: string): string =
  ## "https://host/" of an http(s) address, "" for anything else.
  ## Input:  url: the address
  ## Output: scheme and host with a trailing slash, or ""
  let scheme = url.find("://")
  if scheme <= 0 or not url.toLowerAscii().startsWith("http"): return ""
  var hostEnd = url.find({'/', '?', '#'}, scheme + 3)
  if hostEnd < 0: hostEnd = url.len
  if hostEnd == scheme + 3: return ""
  url[0 ..< hostEnd] & "/"

proc feedStats*(db: PDb, feedId, now: int64): FeedStats =
  ## Numbers about one feed's stored stories; a story counts for the last N days by its `published` time.
  ## Input:  db: the store; feedId: the feed's id; now: unix time
  ## Output: the numbers, all empty for an unknown feed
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

proc staleFeeds*(db: PDb, before: int64): seq[tuple[id: int64, title, url: string, newest: int64]] =
  ## The feeds whose newest stored story was published before `before` (unix time), or that have none; the stalest first.
  ## Input:  db: the store; before: as above
  ## Output: the feeds; newest = 0: the feed has no story
  let st = db.prepare("SELECT f.id, f.title, f.url, coalesce(max(s.published), 0) AS newest FROM feed f " &
                      "LEFT JOIN story s ON s.feed_id = f.id GROUP BY f.id HAVING newest < ?1 ORDER BY newest, f.title")
  defer: finalize(st)
  st.bindInt(1, before)
  while st.step(): result.add (st.colInt(0), st.colText(1), st.colText(2), st.colInt(3))
