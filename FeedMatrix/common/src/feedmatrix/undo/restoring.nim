## Taking one recorded change back.
##
## Input:  an entry of the log, and its snapshot in the TEMP tables for a deleted feed or folder.
## Output: the change taken back in the database; "" or the reason why it could not be (nothing is changed then).
import ../state/state, store/store, queries/queries
import recording
import gettext_i18n

useDomain "feedmatrix"

proc feedRefusal(entry: UndoEntry): string =
  ## Why a deleted feed cannot come back.
  ## Input:  entry: the undo entry
  ## Output: "" = it can
  if entry.lost: result = tr("no longer restorable (too much data kept)")
  elif scalar("SELECT count(*) FROM feed WHERE id = ?1", entry.id) > 0: result = tr("its id is in use again")
  else:
    let urlTaken = database.prepare("SELECT count(*) FROM feed WHERE url = ?1")
    urlTaken.bindText(1, entry.text)
    if urlTaken.step() and urlTaken.colInt(0) > 0: result = tr("the feed was added again")
    urlTaken.finalize()

proc restoreFeed(entry: UndoEntry): string =
  ## Brings a deleted feed back with its stories.
  ## Input:  entry: the undo entry
  ## Output: "" = done, else why not
  result = feedRefusal(entry)
  if result.len > 0: return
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
  ## Brings a deleted folder back with its subfolders and puts the feeds into them again.
  ## Input:  entry: the undo entry
  ## Output: "" = done, else why not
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
  ## Takes a change of stars back.
  ## Input:  entry: the undo entry
  ## Output: "" = done, else why not
  if entry.ids.len > 0:
    database.exec("BEGIN")
    for id in entry.ids: database.toggleStar(id)
    database.exec("COMMIT")
    return
  if scalar("SELECT count(*) FROM story WHERE id = ?1", entry.id) == 0: return tr("the story is gone")
  database.toggleStar(entry.id)

proc restoreLater(entry: UndoEntry): string =
  ## Takes a change of the read-later list back.
  ## Input:  entry: the undo entry
  ## Output: "" = done, else why not
  if entry.laters.len > 0:
    database.exec("BEGIN")
    for (id, at) in entry.laters: database.setLater(id, at)
    database.exec("COMMIT")
    return
  if scalar("SELECT count(*) FROM story WHERE id = ?1", entry.id) == 0: return tr("the story is gone")
  database.setLater(entry.id, entry.stamp)

proc removeAddedFolder(entry: UndoEntry): string =
  ## Removes a folder that was added, if it is still empty.
  ## Input:  entry: the undo entry
  ## Output: "" = done, else why not
  if scalar("SELECT count(*) FROM folder WHERE id = ?1", entry.id) == 0: return tr("the folder is gone")
  if scalar("SELECT count(*) FROM feed WHERE folder_id = ?1", entry.id) + scalar("SELECT count(*) FROM folder WHERE parent = ?1", entry.id) > 0:
    return tr("the folder is not empty")
  database.exec("DELETE FROM folder WHERE id = " & $entry.id)

proc restoreEntry*(entry: UndoEntry): string =
  ## Takes the change back in the database; "" = done, else why it could not be (nothing is changed then).
  ## Input:  entry: the undo entry
  ## Output: as above; the lists are not reloaded here
  if entry.kind in {ukRename, ukAddFeed, ukMove} and scalar("SELECT count(*) FROM feed WHERE id = ?1", entry.id) == 0:
    return tr("the feed is gone")
  case entry.kind
  of ukRead:
    database.exec("BEGIN")
    for id in entry.ids: database.setRead(id, entry.flag)
    for (id, at) in entry.laters: database.setLater(id, at)
    database.exec("COMMIT")
  of ukStar: result = restoreStar(entry)
  of ukLater: result = restoreLater(entry)
  of ukRename:
    let update = database.prepare("UPDATE feed SET title = ?2 WHERE id = ?1")
    update.bindInt(1, entry.id); update.bindText(2, entry.text); discard update.step(); update.finalize()
  of ukAddFeed: database.exec("DELETE FROM feed WHERE id = " & $entry.id)
  of ukAddFolder: result = removeAddedFolder(entry)
  of ukDelFeed: result = restoreFeed(entry)
  of ukDelFolder: result = restoreFolder(entry)
  of ukMove:
    # a folder deleted since: the feed goes to the top level
    discard scalar("UPDATE feed SET folder_id = (SELECT id FROM folder WHERE id = ?2) WHERE id = ?1", entry.id, entry.folder)
