## Read / star / read-later state of the stories, and muted headlines.
##
## Input:  the open database; a story id, or the feed, folder and age whose stories are meant; the muted words.
## Output: changed rows of the story table; the ids or number of the stories concerned; whether a headline is muted.
import std/strutils
import ../store/store

proc setRead*(db: PDb, id: int64, read = true) =
  ## Marks a story read or unread.
  ## Input:  db: the store; id: the story's id; read: the state
  ## Output: the story's row in the store
  let st = db.prepare("UPDATE story SET read = ?2 WHERE id = ?1")
  defer: finalize(st)
  st.bindInt(1, id); st.bindInt(2, int64(read))
  discard st.step()

proc toggleStar*(db: PDb, id: int64) =
  ## Gives a story a star or takes it off.
  ## Input:  db: the store; id: the story's id
  ## Output: the story's row in the store
  db.exec("UPDATE story SET starred = 1 - starred WHERE id = " & $id)

proc setLater*(db: PDb, id, at: int64) =
  ## Puts the story on the read-later list as of `at` (unix seconds), 0 takes it off.
  ## Input:  db: the store; id: the story's id; at: as above
  ## Output: the story's row in the store
  db.exec("UPDATE story SET later = " & $at & " WHERE id = " & $id)

proc unreadStatement(db: PDb, action: string, feedId, olderThan, folderId: int64, match: string): PStmt =
  ## Prepares a statement on the unread stories that fulfil the given conditions.
  ## Input:  db: the store; action: the SQL before WHERE; the others as in markAllRead
  ## Output: the statement with its parameters bound; the caller finalizes it
  var where = @["read = 0"]
  if feedId != 0: where.add "feed_id = ?1"
  if olderThan != 0: where.add "published < ?2"
  if folderId != 0: where.add "feed_id IN (SELECT id FROM feed WHERE folder_id IN (SELECT id FROM sub))"
  if match.len > 0: where.add "id IN (SELECT rowid FROM story_fts WHERE story_fts MATCH ?4)"
  result = db.prepare("WITH RECURSIVE sub(id) AS (SELECT ?3 UNION SELECT f.id FROM folder f JOIN sub ON f.parent = sub.id) " &
                      action & " WHERE " & where.join(" AND "))
  result.bindInt(1, feedId); result.bindInt(2, olderThan); result.bindInt(3, folderId)
  if match.len > 0: result.bindText(4, match)

proc markAllRead*(db: PDb, feedId = 0'i64, olderThan = 0'i64, folderId = 0'i64, match = "") =
  ## feedId 0 and folderId 0 = every feed; folderId = that folder and all below it; olderThan (unix time, 0 = no limit):
  ## only stories published before it; match: only what this full-text expression (matchText) finds.
  ## Input:  db: the store; the others as above
  ## Output: the stories' rows in the store
  let st = db.unreadStatement("UPDATE story SET read = 1", feedId, olderThan, folderId, match)
  defer: finalize(st)
  discard st.step()

proc unreadIds*(db: PDb, feedId = 0'i64, olderThan = 0'i64, folderId = 0'i64, match = ""): seq[int64] =
  ## The stories markAllRead with the same arguments would change (for undo).
  ## Input:  db: the store; the others as in markAllRead
  ## Output: the stories' ids
  let st = db.unreadStatement("SELECT id FROM story", feedId, olderThan, folderId, match)
  defer: finalize(st)
  while st.step(): result.add st.colInt(0)

proc addAlerts*(db: PDb, ids: openArray[int64]) =
  ## Lists stories under ALERTS; those read meanwhile leave it.
  ## Input:  db: the store; ids: the stories' ids
  ## Output: the table alert_story
  db.exec("BEGIN")
  db.exec("DELETE FROM alert_story WHERE story_id IN (SELECT id FROM story WHERE read = 1)")
  for id in ids: db.exec("INSERT OR IGNORE INTO alert_story (story_id) VALUES (" & $id & ")")
  db.exec("COMMIT")

proc unreadAlerts*(db: PDb, olderThan = 0'i64): seq[int64] =
  ## The unread stories under ALERTS.
  ## Input:  db: the store; olderThan: only those published before it (unix time), 0 = all
  ## Output: their ids
  let st = db.prepare("SELECT s.id FROM alert_story a JOIN story s ON s.id = a.story_id WHERE s.read = 0" &
                      (if olderThan != 0: " AND s.published < " & $olderThan else: ""))
  defer: finalize(st)
  while st.step(): result.add st.colInt(0)

proc isMuted*(title: string, words: openArray[string]): bool =
  ## The headline holds one of the :mute words (ASCII case ignored, as SQLite's LIKE in markMutedRead).
  ## Input:  title: the headline; words: the muted words
  ## Output: true: hide it
  let lower = title.toLowerAscii
  for word in words:
    if word.len > 0 and word.toLowerAscii in lower: return true

proc markMutedRead*(db: PDb, words: openArray[string]): int =
  ## Unread stories whose headline holds one of `words` become read, except starred and read-later ones; how many.
  ## Input:  db: the store; words: the muted words
  ## Output: the number, the stories' rows in the store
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
