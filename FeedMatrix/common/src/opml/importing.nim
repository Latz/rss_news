## OPML -> store, in one transaction; the scanner is feedcore/opml.
##
## Input:  the open database and the raw OPML text.
## Output: new rows in the feed and folder tables; an ImportResult with the counts. On an error everything is rolled back
##         and the error raised.
import feedcore/opml as sharedopml
import ../store/store, folderpath

type
  ImportResult* = object
    feeds*, skipped*, folders*: int   ## new feeds; ignored outlines (no http url, already present); new folders

proc importOpml*(db: PDb, raw: string): ImportResult =
  ## One transaction. A feed that occurs in several folders lands in the first real folder (top level only if there is no other);
  ## a feed already in the database keeps its folder unless it has none.
  ## Input:  db: the store; raw: the OPML file's bytes
  ## Output: the counts; no entries when the text is no OPML; raises (nothing imported) after a database error
  let entries = parseOpml(normalizeUtf8(raw))
  let move = db.prepare("UPDATE feed SET folder_id = nullif(?2, 0) WHERE id = ?1 AND folder_id IS NULL AND ?2 <> 0")
  defer: finalize(move)
  db.exec("BEGIN")
  try:
    let foldersBefore = db.prepare("SELECT count(*) FROM folder")
    discard foldersBefore.step()
    let before = foldersBefore.colInt(0)
    finalize(foldersBefore)
    for entry in entries:
      let folder = db.folderAt(entry.folders)
      if entry.url.len == 0: continue
      let known = db.prepare("SELECT id FROM feed WHERE url = ?1")
      known.bindText(1, entry.url)
      let isNew = not known.step()
      finalize(known)
      let id = db.addFeed(entry.url, entry.title, folder)
      if isNew: inc result.feeds else: inc result.skipped
      if not isNew:
        move.reset(); move.bindInt(1, id); move.bindInt(2, folder)
        discard move.step()
    let after = db.prepare("SELECT count(*) FROM folder")
    discard after.step()
    result.folders = int(after.colInt(0) - before)
    finalize(after)
    db.exec("COMMIT")
  except CatchableError:
    db.exec("ROLLBACK")
    raise
