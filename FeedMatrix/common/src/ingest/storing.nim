## Stores the fetched items of one feed as stories. Dedupe is the UNIQUE (feed_id, guid_key) of the story table.
##
## Input:  the open database, the id and address of a feed, its fetched FeedItems, the current time for undated ones.
## Output: new rows in the story table (known ones only get missing pictures); the number of new stories. On an error
##         everything is rolled back and the error raised.
import std/times
import feedcore/types
import ../store/store, storyrow

proc ingestItems*(db: PDb, feedId: int64, feedUrl: string, items: openArray[FeedItem], now = getTime()): int =
  ## Inserts the items that are not stored yet and returns how many were new. One transaction per call.
  ## Input:  db: the store; feedId, feedUrl: the feed; items: what it delivered; now: time for items without a date
  ## Output: the number of new stories; raises (nothing stored) after an error
  let st = db.prepare("""INSERT OR IGNORE INTO story (feed_id, guid_key, title, author, url, published, html, text, image_url,
    thumb_url) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)""")
  # a story stored before pictures were kept gets them when the feed delivers it again; known ones stay
  let fill = db.prepare("""UPDATE story SET image_url = CASE WHEN image_url = '' THEN ?3 ELSE image_url END,
    thumb_url = CASE WHEN thumb_url = '' THEN ?4 ELSE thumb_url END
    WHERE feed_id = ?1 AND guid_key = ?2 AND (image_url = '' OR thumb_url = '')""")
  defer: finalize(st); finalize(fill)
  db.exec("BEGIN")
  try:
    for item in items:
      let row = storyValues(item, feedUrl, now)
      st.bindInt(1, feedId); st.bindText(2, row.key); st.bindText(3, row.title); st.bindText(4, row.author)
      st.bindText(5, row.url); st.bindInt(6, row.published); st.bindText(7, row.html); st.bindText(8, row.text)
      st.bindText(9, row.picture); st.bindText(10, row.thumb)
      discard st.step()
      let added = db.changes()
      result += added
      st.reset()
      if added == 0 and (row.picture.len > 0 or row.thumb.len > 0):
        fill.bindInt(1, feedId); fill.bindText(2, row.key); fill.bindText(3, row.picture); fill.bindText(4, row.thumb)
        discard fill.step()
        fill.reset()
    db.exec("COMMIT")
  except CatchableError:
    db.exec("ROLLBACK")
    raise
