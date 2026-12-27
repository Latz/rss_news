## The log of the changes the user made, with what is needed to take each one back. It lives for this session only.
## The stories of a deleted feed are kept in TEMP tables (they vanish with the connection) up to UndoByteLimit; older
## deletions lose their snapshot first.
##
## Input:  an entry (pushUndo), a feed or folder about to be deleted, the number of an entry to drop.
## Output: undoLog, oldest first, at most UndoMax entries; the snapshots in the TEMP tables.
import ../state/state, store/store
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

proc scalar*(sql: string, a = 0'i64, b = 0'i64): int64 =
  ## Runs a statement that gives one number.
  ## Input:  sql: the statement; a, b: its parameters ?1 and ?2
  ## Output: the number, 0 = no row
  let st = database.prepare(sql)
  defer: finalize(st)
  st.bindInt(1, a); st.bindInt(2, b)
  if st.step(): result = st.colInt(0)

proc ensureTables() =
  ## Makes the temporary tables for the snapshots if they are missing.
  ## Input:  none (the store)
  ## Output: the tables undo_...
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
  ## Deletes the snapshot of an undo entry.
  ## Input:  entry: the entry
  ## Output: its rows gone from the undo_... tables
  if entry.kind notin {ukDelFeed, ukDelFolder}: return   # only these have rows (and so tables)
  for table in ["undo_feed", "undo_story", "undo_folder", "undo_feedfolder"]:
    database.exec("DELETE FROM temp." & table & " WHERE serial = " & $entry.serial)

proc enforceLimits() =
  ## Keeps the undo list within UndoMax entries and undoByteLimit bytes.
  ## Input:  none (undoLog)
  ## Output: the oldest entries gone, or `lost` without their snapshot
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
  ## Adds a change to the undo list.
  ## Input:  entry: the change; serial and time are set here
  ## Output: undoLog, undoSerial
  var logged = entry
  inc undoSerial
  logged.serial = undoSerial
  logged.at = nowUnix()
  undoLog.add logged
  enforceLimits()

proc recordFeedDelete*(feedId: int64, url, label: string) =
  ## Call BEFORE the feed is deleted: keeps its row and stories.
  ## Input:  feedId: the feed's id; url: its address; label: text for the undo list
  ## Output: an undo entry with the snapshot, or marked `lost` when it is too large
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
  ## Input:  folderId: the folder's id; label: text for the undo list
  ## Output: an undo entry with the snapshot
  ensureTables()
  pushUndo(UndoEntry(kind: ukDelFolder, id: folderId, label: label))
  let serial = $undoLog[^1].serial
  let sub = "WITH RECURSIVE sub(id) AS (SELECT " & $folderId & " UNION SELECT f.id FROM folder f JOIN sub ON f.parent = sub.id) "
  database.exec(sub & "INSERT INTO temp.undo_folder SELECT " & serial & ", id, name, parent FROM folder WHERE id IN (SELECT id FROM sub)")
  database.exec(sub & "INSERT INTO temp.undo_feedfolder SELECT " & serial & ", id, folder_id FROM feed WHERE folder_id IN (SELECT id FROM sub)")

proc dropUndo*(index: int) =
  ## Removes an entry (applied or impossible) and its snapshot.
  ## Input:  index: index into undoLog, may be out of range
  ## Output: undoLog without the entry
  if index in 0 ..< undoLog.len:
    freeSnapshot(undoLog[index])
    undoLog.delete(index)
