## Ctrl-Z: the last 100 changes the user made (read / star, feeds and folders added, renamed, deleted), each one can be
## taken back alone. The log lives for this session only. The stories of a deleted feed are kept in TEMP tables (they
## vanish with the connection) up to UndoByteLimit; older deletions lose their snapshot first.
import state, store/store, queries/queries
import gettext_i18n

useDomain "feedmatrix"

const
  UndoMax* = 100
  UndoByteLimit* = 100 * 1024 * 1024   # snapshots of deleted feeds, all together (text + title + url + 80 per story)

type
  UndoKind* = enum ukRead, ukStar, ukLater, ukRename, ukAddFeed, ukAddFolder, ukDelFeed, ukDelFolder, ukMove
  UndoEntry* = object
    serial*: int                       # key of the snapshot rows
    at*: int64                         # unix time
    label*: string
    kind*: UndoKind
    ids*: seq[int64]                   # ukRead: the stories; ukStar of several: them
    flag*: bool                        # ukRead: the read state to restore
    id*: int64                         # feed / folder / story
    text*: string                      # ukRename: the old title; feeds: the url
    bytes*: int64                      # ukDelFeed: size of the snapshot
    folder*: int64                     # ukMove: the feed's folder before, 0 = top level
    lost*: bool                        # ukDelFeed: no snapshot (limit)
    stamp*: int64                      # ukLater: the read-later time to restore, 0 = off the list
    laters*: seq[(int64, int64)]       # ukRead: stories taken off read later with it, (id, time to restore); ukLater of several

var
  undoLog*: seq[UndoEntry]             # oldest first
  undoOpen* = false                    # the Ctrl-Z window
  undoSel* = 0
  undoSerial = 0
  undoByteLimit* = UndoByteLimit       # tests lower it

proc scalar(sql: string, a = 0'i64, b = 0'i64): int64 =
  let st = database.prepare(sql)
  defer: finalize(st)
  st.bindInt(1, a); st.bindInt(2, b)
  if st.step(): result = st.colInt(0)

proc ensureTables() =
  database.exec("""
    CREATE TEMP TABLE IF NOT EXISTS undo_feed (serial INTEGER, id INTEGER, url TEXT, title TEXT, folder_id INTEGER,
      etag TEXT, last_fetch INTEGER, error TEXT, rank REAL, rank_at INTEGER);
    CREATE TEMP TABLE IF NOT EXISTS undo_story (serial INTEGER, id INTEGER, feed_id INTEGER, guid_key TEXT, title TEXT,
      author TEXT, url TEXT, published INTEGER, html TEXT, text TEXT, read INTEGER, starred INTEGER, later INTEGER,
      image_url TEXT, thumb_url TEXT);
    CREATE INDEX IF NOT EXISTS temp.undo_story_serial ON undo_story (serial);
    CREATE TEMP TABLE IF NOT EXISTS undo_folder (serial INTEGER, id INTEGER, name TEXT, parent INTEGER);
    CREATE TEMP TABLE IF NOT EXISTS undo_feedfolder (serial INTEGER, feed_id INTEGER, folder_id INTEGER);""")

proc freeSnapshot(entry: UndoEntry) =
  if entry.kind notin {ukDelFeed, ukDelFolder}: return   # only these have rows (and so tables)
  for table in ["undo_feed", "undo_story", "undo_folder", "undo_feedfolder"]:
    database.exec("DELETE FROM temp." & table & " WHERE serial = " & $entry.serial)

proc enforceLimits() =
  while undoLog.len > UndoMax:
    freeSnapshot(undoLog[0])
    undoLog.delete(0)
  var total = 0'i64
  for entry in undoLog:
    if entry.kind == ukDelFeed and not entry.lost: total += entry.bytes
  for entry in undoLog.mitems:          # the oldest snapshots go first
    if total <= undoByteLimit: break
    if entry.kind == ukDelFeed and not entry.lost:
      freeSnapshot(entry)
      entry.lost = true
      total -= entry.bytes

proc pushUndo*(entry: UndoEntry) =
  var logged = entry
  inc undoSerial
  logged.serial = undoSerial
  logged.at = nowUnix()
  undoLog.add logged
  enforceLimits()

proc recordFeedDelete*(feedId: int64, url, label: string) =
  ## Call BEFORE the feed is deleted: keeps its row and stories.
  ensureTables()
  let bytes = scalar("SELECT coalesce(sum(length(html) + length(text) + length(title) + length(url) + 80), 0) FROM story WHERE feed_id = ?1", feedId)
  var entry = UndoEntry(kind: ukDelFeed, id: feedId, text: url, label: label, bytes: bytes)
  if bytes > undoByteLimit:
    entry.lost = true
    entry.label = tr("$1 (too large to restore)", [label])
    pushUndo(entry)
    return
  pushUndo(entry)                       # sets the serial; the limit may drop older snapshots
  let serial = undoLog[^1].serial
  database.exec("INSERT INTO temp.undo_feed SELECT " & $serial & ", id, url, title, folder_id, etag, last_fetch, error, rank, rank_at FROM feed WHERE id = " & $feedId)
  database.exec("INSERT INTO temp.undo_story SELECT " & $serial & ", id, feed_id, guid_key, title, author, url, published, html, text, read, starred, later, image_url, thumb_url FROM story WHERE feed_id = " & $feedId)
  undoLog[^1].bytes = bytes

proc recordFolderDelete*(folderId: int64, label: string) =
  ## Call BEFORE the folder is deleted: keeps the subtree and the folder of each feed in it.
  ensureTables()
  pushUndo(UndoEntry(kind: ukDelFolder, id: folderId, label: label))
  let serial = $undoLog[^1].serial
  let sub = "WITH RECURSIVE sub(id) AS (SELECT " & $folderId & " UNION SELECT f.id FROM folder f JOIN sub ON f.parent = sub.id) "
  database.exec(sub & "INSERT INTO temp.undo_folder SELECT " & serial & ", id, name, parent FROM folder WHERE id IN (SELECT id FROM sub)")
  database.exec(sub & "INSERT INTO temp.undo_feedfolder SELECT " & serial & ", id, folder_id FROM feed WHERE folder_id IN (SELECT id FROM sub)")

proc restoreFeed(entry: UndoEntry): string =
  if entry.lost: return tr("no longer restorable (too much data kept)")
  if scalar("SELECT count(*) FROM feed WHERE id = ?1", entry.id) > 0: return tr("its id is in use again")
  let urlTaken = database.prepare("SELECT count(*) FROM feed WHERE url = ?1")
  urlTaken.bindText(1, entry.text)
  let taken = urlTaken.step() and urlTaken.colInt(0) > 0
  urlTaken.finalize()
  if taken: return tr("the feed was added again")
  let serial = $entry.serial
  database.exec("BEGIN")
  try:
    # the folder may be gone meanwhile: the feed then stays at the top level
    database.exec("INSERT INTO feed (id, url, title, folder_id, etag, last_fetch, error, rank, rank_at) SELECT id, url, title, " &
                  "(SELECT id FROM folder WHERE id = folder_id), etag, last_fetch, error, rank, rank_at FROM temp.undo_feed WHERE serial = " & serial)
    database.exec("INSERT OR IGNORE INTO story (id, feed_id, guid_key, title, author, url, published, html, text, read, starred, later, image_url, thumb_url) " &
                  "SELECT id, feed_id, guid_key, title, author, url, published, html, text, read, starred, later, image_url, thumb_url FROM temp.undo_story WHERE serial = " & serial)
    database.exec("COMMIT")
  except CatchableError as error:
    database.exec("ROLLBACK")
    return error.msg

proc restoreFolder(entry: UndoEntry): string =
  let serial = $entry.serial
  if scalar("SELECT count(*) FROM folder WHERE id IN (SELECT id FROM temp.undo_folder WHERE serial = " & serial & ")") > 0:
    return tr("a folder with that id exists again")
  database.exec("BEGIN")
  try:
    # the parent of the deleted folder may be gone: it comes back at the top level
    database.exec("UPDATE temp.undo_folder SET parent = NULL WHERE serial = " & serial & " AND id = " & $entry.id &
                  " AND parent NOT IN (SELECT id FROM folder)")
    for step in 0 .. 10_000:            # parents first, one level per pass
      database.exec("INSERT OR IGNORE INTO folder (id, name, parent) SELECT id, name, parent FROM temp.undo_folder WHERE serial = " & serial &
                    " AND id NOT IN (SELECT id FROM folder) AND (parent IS NULL OR parent IN (SELECT id FROM folder))")
      if database.changes() == 0: break
    database.exec("UPDATE feed SET folder_id = (SELECT folder_id FROM temp.undo_feedfolder f WHERE f.serial = " & serial & " AND f.feed_id = feed.id) " &
                  "WHERE folder_id IS NULL AND id IN (SELECT feed_id FROM temp.undo_feedfolder WHERE serial = " & serial & ")")
    database.exec("COMMIT")
  except CatchableError as error:
    database.exec("ROLLBACK")
    return error.msg
  if scalar("SELECT count(*) FROM folder WHERE id = ?1", entry.id) == 0: return tr("the name is taken again")

proc restoreStar(entry: UndoEntry): string =
  if entry.ids.len > 0:
    database.exec("BEGIN")
    for id in entry.ids: database.toggleStar(id)
    database.exec("COMMIT")
    return
  if scalar("SELECT count(*) FROM story WHERE id = ?1", entry.id) == 0: return tr("the story is gone")
  database.toggleStar(entry.id)

proc restoreLater(entry: UndoEntry): string =
  if entry.laters.len > 0:
    database.exec("BEGIN")
    for (id, at) in entry.laters: database.setLater(id, at)
    database.exec("COMMIT")
    return
  if scalar("SELECT count(*) FROM story WHERE id = ?1", entry.id) == 0: return tr("the story is gone")
  database.setLater(entry.id, entry.stamp)

proc removeAddedFolder(entry: UndoEntry): string =
  if scalar("SELECT count(*) FROM folder WHERE id = ?1", entry.id) == 0: return tr("the folder is gone")
  if scalar("SELECT count(*) FROM feed WHERE folder_id = ?1", entry.id) + scalar("SELECT count(*) FROM folder WHERE parent = ?1", entry.id) > 0:
    return tr("the folder is not empty")
  database.exec("DELETE FROM folder WHERE id = " & $entry.id)

proc restoreEntry*(entry: UndoEntry): string =
  ## Takes the change back in the database; "" = done, else why it could not be (nothing is changed then).
  case entry.kind
  of ukRead:
    database.exec("BEGIN")
    for id in entry.ids: database.setRead(id, entry.flag)
    for (id, at) in entry.laters: database.setLater(id, at)
    database.exec("COMMIT")
  of ukStar: return restoreStar(entry)
  of ukLater: return restoreLater(entry)
  of ukRename:
    if scalar("SELECT count(*) FROM feed WHERE id = ?1", entry.id) == 0: return tr("the feed is gone")
    let update = database.prepare("UPDATE feed SET title = ?2 WHERE id = ?1")
    update.bindInt(1, entry.id); update.bindText(2, entry.text); discard update.step(); update.finalize()
  of ukAddFeed:
    if scalar("SELECT count(*) FROM feed WHERE id = ?1", entry.id) == 0: return tr("the feed is gone")
    database.exec("DELETE FROM feed WHERE id = " & $entry.id)
  of ukAddFolder: return removeAddedFolder(entry)
  of ukDelFeed: return restoreFeed(entry)
  of ukDelFolder: return restoreFolder(entry)
  of ukMove:
    if scalar("SELECT count(*) FROM feed WHERE id = ?1", entry.id) == 0: return tr("the feed is gone")
    # a folder deleted since: the feed goes to the top level
    discard scalar("UPDATE feed SET folder_id = (SELECT id FROM folder WHERE id = ?2) WHERE id = ?1", entry.id, entry.folder)

proc dropUndo*(index: int) =
  ## Removes an entry (applied or impossible) and its snapshot.
  if index in 0 ..< undoLog.len:
    freeSnapshot(undoLog[index])
    undoLog.delete(index)
