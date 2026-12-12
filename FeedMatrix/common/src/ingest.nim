## FeedItem -> story rows, and the retention rule. Dedupe is the UNIQUE (feed_id, guid_key) of the story table.
import std/[times, strutils]
import feedcore/[types, identity]
import store

proc ingestItems*(db: PDb, feedId: int64, feedUrl: string, items: openArray[FeedItem], now = getTime()): int =
  ## Inserts the items that are not stored yet and returns how many were new. One transaction per call.
  let st = db.prepare("""INSERT OR IGNORE INTO story (feed_id, guid_key, title, author, url, published, html, text, image_url,
    thumb_url) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)""")
  # a story stored before pictures were kept gets them when the feed delivers it again; known ones stay
  let fill = db.prepare("""UPDATE story SET image_url = CASE WHEN image_url = '' THEN ?3 ELSE image_url END,
    thumb_url = CASE WHEN thumb_url = '' THEN ?4 ELSE thumb_url END
    WHERE feed_id = ?1 AND guid_key = ?2 AND (image_url = '' OR thumb_url = '')""")
  defer: finalize(st); finalize(fill)
  db.exec("BEGIN")
  try:
    for src in items:
      var item = src
      item.feedUrl = feedUrl                 # the key is namespaced by feed
      st.bindInt(1, feedId); st.bindText(2, itemKey(item))
      # shortcut: undated items count as "now"; they never age before they are read, when ordering matters upgrade to a first_seen column
      let stamp = if item.publishedTime.toUnix() > 0: item.publishedTime else: now
      # an item without a title is named by its date: published, else fetched
      st.bindText(3, if item.title.strip().len > 0: item.title else: stamp.local.format("yyyy-MM-dd HH:mm"))
      st.bindText(4, item.author)
      st.bindText(5, httpLinkOnly(item.link))
      st.bindInt(6, stamp.toUnix())
      st.bindText(7, item.html)
      st.bindText(8, if item.body.len > 0: item.body else: item.summary)
      let picture = httpLinkOnly(item.imageUrl)
      let thumb = httpLinkOnly(item.thumbUrl)
      st.bindText(9, picture); st.bindText(10, thumb)
      discard st.step()
      let added = db.changes()
      result += added
      st.reset()
      if added == 0 and (picture.len > 0 or thumb.len > 0):
        fill.bindInt(1, feedId); fill.bindText(2, itemKey(item)); fill.bindText(3, picture); fill.bindText(4, thumb)
        discard fill.step()
        fill.reset()
    db.exec("COMMIT")
  except CatchableError:
    db.exec("ROLLBACK")
    raise

proc pruneStories*(db: PDb, keepReadDays: int, now = getTime()): int =
  ## Deletes read, unstarred stories published more than `keepReadDays` ago; unread, starred and read-later ones stay.
  let st = db.prepare("DELETE FROM story WHERE read = 1 AND starred = 0 AND later = 0 AND published < ?1")
  defer: finalize(st)
  st.bindInt(1, (now - initDuration(days = keepReadDays)).toUnix())
  discard st.step()
  db.changes()
