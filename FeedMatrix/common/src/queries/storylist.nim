## Story lists, and the text and pictures of one story.
##
## Input:  the open database; the filters of a list (feed, folder, unread, starred, ...) or story ids.
## Output: the rows of a list as seq[StoryRow]; one story's StoryBody or picture address. Nothing is changed.
import std/strutils
import ../store/store

type
  StoryRow* = object
    id*, feedId*, published*: int64
    title*, author*, feedTitle*: string
    read*, starred*: bool
    later*: int64             # when put on the read-later list, 0 = not on it
  StoryOrder* = enum        # of a list: newest first (the read-later list: first put on it first); by age whatever the list
    soDefault, soNewest, soOldest
  StoryBody* = object
    title*, author*, url*, text*: string

const StoryColumns = """SELECT s.id, s.feed_id, s.published, s.title, s.author,
  CASE WHEN f.title = '' THEN f.url ELSE f.title END, s.read, s.starred, s.later FROM story s JOIN feed f ON f.id = s.feed_id """

proc rowsOf(st: PStmt): seq[StoryRow] =
  ## Reads the rows of a StoryColumns query.
  ## Input:  st: the prepared statement with its parameters bound
  ## Output: the stories; the statement is not finalized
  while st.step():
    result.add StoryRow(id: st.colInt(0), feedId: st.colInt(1), published: st.colInt(2), title: st.colText(3),
                        author: st.colText(4), feedTitle: st.colText(5), read: st.colInt(6) != 0, starred: st.colInt(7) != 0,
                        later: st.colInt(8))

proc orderClause(order: StoryOrder, laterOnly: bool): string =
  ## The ORDER BY of a story list.
  ## Input:  order: see StoryOrder; laterOnly: the read-later list
  ## Output: the clause, with a trailing space
  if order == soOldest: "ORDER BY s.published, s.id "
  elif laterOnly and order == soDefault: "ORDER BY s.later, s.id "
  else: "ORDER BY s.published DESC, s.id DESC "

# nimqc:ignore(param-count) reason="optional filters, callers name the ones they use"
proc stories*(db: PDb, feedId = 0'i64, unreadOnly = false, starredOnly = false, limit = 300,
              folderId = 0'i64, laterOnly = false, failedOnly = false, feedIds: openArray[int64] = [], match = "",
              order = soDefault, alertsOnly = false): seq[StoryRow] =
  ## Newest first (laterOnly: first put on the list first). feedId 0 and folderId 0 = all feeds (river of news); folderId = that folder and all folders below it; feedIds = only these feeds; match = only what this full-text expression (matchText) finds.
  ## Input:  db: the store; feedId, folderId, feedIds: where from; unreadOnly, starredOnly, laterOnly, failedOnly (feeds with an
  ##         error), match: which ones; limit: how many at most; order: see StoryOrder; alertsOnly: those under ALERTS
  ## Output: the stories
  # Only the filters in use go into the SQL: a bound `?3 = 0 OR ...` cannot use story_starred or story_feed_unread.
  var where: seq[string]
  if feedId != 0: where.add "s.feed_id = ?1"
  if unreadOnly: where.add "s.read = 0"
  if starredOnly: where.add "s.starred = 1"
  if laterOnly: where.add "s.later > 0"
  if alertsOnly: where.add "s.id IN (SELECT story_id FROM alert_story)"
  if failedOnly: where.add "s.feed_id IN (SELECT id FROM feed WHERE error <> '')"
  if feedIds.len > 0: where.add "s.feed_id IN (" & feedIds.join(",") & ")"   # numbers only: nothing to quote
  if match.len > 0: where.add "s.id IN (SELECT rowid FROM story_fts WHERE story_fts MATCH ?2)"
  if folderId != 0: where.add "s.feed_id IN (SELECT id FROM feed WHERE folder_id IN (SELECT id FROM sub))"
  let st = db.prepare("WITH RECURSIVE sub(id) AS (SELECT ?5 UNION SELECT f.id FROM folder f JOIN sub ON f.parent = sub.id) " &
                      StoryColumns & (if where.len > 0: "WHERE " & where.join(" AND ") & " " else: "") &
                      orderClause(order, laterOnly) & "LIMIT ?4")
  defer: finalize(st)
  st.bindInt(1, feedId); st.bindInt(4, limit); st.bindInt(5, folderId)
  if match.len > 0: st.bindText(2, match)
  result = rowsOf(st)

proc storiesByIds*(db: PDb, ids: openArray[int64]): seq[StoryRow] =
  ## In the order of `ids` (e.g. search ranking); unknown ids are skipped.
  ## Input:  db: the store; ids: the stories' ids
  ## Output: the stories
  let st = db.prepare(StoryColumns & "WHERE s.id = ?1")
  defer: finalize(st)
  for id in ids:
    st.reset(); st.bindInt(1, id)
    result.add rowsOf(st)

proc newestStoryId*(db: PDb): int64 =
  ## The highest story id: stories stored later get higher ones.
  ## Input:  db: the store
  ## Output: the id, 0 = no stories
  let st = db.prepare("SELECT max(id) FROM story")
  defer: finalize(st)
  if st.step(): st.colInt(0) else: 0

proc storiesAfter*(db: PDb, id: int64): seq[StoryRow] =
  ## The stories stored after the one with this id.
  ## Input:  db: the store; id: see newestStoryId
  ## Output: the stories, in the order they were stored
  let st = db.prepare(StoryColumns & "WHERE s.id > ?1 ORDER BY s.id")
  defer: finalize(st)
  st.bindInt(1, id)
  rowsOf(st)

proc storyBody*(db: PDb, id: int64): StoryBody =
  ## What READ shows of a story.
  ## Input:  db: the store; id: the story's id
  ## Output: title, author, address and feed text, all empty for an unknown id
  let st = db.prepare("SELECT title, author, url, text FROM story WHERE id = ?1")
  defer: finalize(st)
  st.bindInt(1, id)
  if st.step(): StoryBody(title: st.colText(0), author: st.colText(1), url: st.colText(2), text: st.colText(3)) else: StoryBody()

proc storyImageUrl*(db: PDb, id: int64): string =
  ## The feed's own picture of a story, "" if it had none (or was stored before pictures were kept).
  ## Input:  db: the store; id: the story's id
  ## Output: the picture's address or ""
  let st = db.prepare("SELECT image_url FROM story WHERE id = ?1")
  defer: finalize(st)
  st.bindInt(1, id)
  if st.step(): st.colText(0) else: ""

proc storyThumbUrl*(db: PDb, id: int64): string =
  ## The feed's picture of a story for a thumbnail: its smaller variant when the feed offers one, "" if none.
  ## Input:  db: the store; id: the story's id
  ## Output: the picture's address or ""
  let st = db.prepare("SELECT CASE WHEN thumb_url <> '' THEN thumb_url ELSE image_url END FROM story WHERE id = ?1")
  defer: finalize(st)
  st.bindInt(1, id)
  if st.step(): st.colText(0) else: ""
