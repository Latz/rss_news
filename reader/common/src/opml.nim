## OPML import into the reader store; the scanner is feedcore/opml.
import feedcore/opml as sharedopml
import store
export sharedopml

type
  ImportResult* = object
    feeds*, skipped*, folders*: int   ## new feeds; ignored outlines (no http url, already present); new folders

proc folderAt*(db: PDb, path: openArray[string]): int64 =
  ## Id of the folder at `path` (created on the way); 0 = top level.
  for name in path:
    let find = db.prepare("SELECT id FROM folder WHERE name = ?1 AND coalesce(parent, 0) = ?2")
    find.bindText(1, name); find.bindInt(2, result)
    let known = find.step()
    let id = if known: find.colInt(0) else: 0'i64
    finalize(find)
    result = if known: id else: db.addFolder(name, result)

proc importOpml*(db: PDb, raw: string): ImportResult =
  ## One transaction. A feed that occurs in several folders lands in the first real folder (top level only if there is no other);
  ## a feed already in the database keeps its folder unless it has none.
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
