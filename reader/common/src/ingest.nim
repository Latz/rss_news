## FeedItem -> story rows, and the retention rule. Dedupe is the UNIQUE (feed_id, guid_key) of the story table.
import std/times
import feedcore/[types, identity]
import store

proc ingestItems*(db: PDb, feedId: int64, feedUrl: string, items: openArray[FeedItem], now = getTime()): int =
  ## Inserts the items that are not stored yet and returns how many were new. One transaction per call.
  let st = db.prepare("""INSERT OR IGNORE INTO story (feed_id, guid_key, title, author, url, published, html, text)
    VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)""")
  defer: finalize(st)
  db.exec("BEGIN")
  try:
    for src in items:
      var item = src
      item.feedUrl = feedUrl                 # the key is namespaced by feed
      st.bindInt(1, feedId); st.bindText(2, itemKey(item))
      st.bindText(3, item.title); st.bindText(4, item.author)
      st.bindText(5, httpLinkOnly(item.link))
      # shortcut: undated items count as "now"; they never age before they are read, when ordering matters upgrade to a first_seen column
      st.bindInt(6, (if item.publishedTime.toUnix() > 0: item.publishedTime else: now).toUnix())
      st.bindText(7, item.html)
      st.bindText(8, if item.body.len > 0: item.body else: item.summary)
      discard st.step()
      result += db.changes()
      st.reset()
    db.exec("COMMIT")
  except CatchableError:
    db.exec("ROLLBACK")
    raise

proc pruneStories*(db: PDb, keepReadDays: int, now = getTime()): int =
  ## Deletes read, unstarred stories published more than `keepReadDays` ago; unread and starred ones stay.
  let st = db.prepare("DELETE FROM story WHERE read = 1 AND starred = 0 AND published < ?1")
  defer: finalize(st)
  st.bindInt(1, (now - initDuration(days = keepReadDays)).toUnix())
  discard st.step()
  db.changes()
