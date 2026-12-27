## feeds.json -> store: makes the store match the file, in one transaction.
##
## Input:  the open database and the text of feeds.json.
## Output: the changed feed and folder tables; an ApplyResult with the counts, or the reason why nothing was applied.
import std/[json, strutils, sets, tables]
import ../store/store, ../queries/queries, ../opml/opml, parsing

type ApplyResult* = object
  ok*: bool
  error*: string                 ## why nothing was applied (ok = false)
  added*, removed*, changed*, folders*: int   ## feeds added / deleted / renamed or moved; folders created or deleted

type Folders = object
  ids: Table[string, int64]    ## path -> id, so a folder of many feeds is looked up once
  keep: HashSet[int64]         ## the folders the file names, and their parents

proc ensure(db: PDb, folders: var Folders, path: seq[string]): int64 =
  ## The folder at `path`, created on the way; it and its parents are kept.
  ## Input:  db: the store; folders: the folders found so far; path: names from the top down
  ## Output: the folder's id, 0 for an empty path; `folders` with it
  let key = path.join("\x1F")
  if key in folders.ids: return folders.ids[key]
  for i in 0 ..< path.len:
    result = db.folderAt(path[0 .. i])
    folders.keep.incl result
  folders.ids[key] = result

proc updateFeed(db: PDb, want: Want, have: FeedInfo, folder: int64, setFolder, setTitle: PStmt): bool =
  ## Gives the known feed `have` what the file says; true if anything differed.
  ## Input:  db: the store; want: the file's entry; have: the feed as stored; folder: id of the wanted folder; setFolder,
  ##         setTitle: prepared statements
  ## Output: true as above, the feed changed in the store
  if folder != have.folderId:
    setFolder.reset(); setFolder.bindInt(1, have.id); setFolder.bindInt(2, folder); discard setFolder.step()
    result = true
  if want.title.len > 0 and want.title != have.title:
    setTitle.reset(); setTitle.bindInt(1, have.id); setTitle.bindText(2, want.title); discard setTitle.step()
    result = true
  if want.images != have.images:
    db.setFeedImages(have.id, want.images)
    result = true
  if want.view != have.view:
    db.setFeedView(have.id, want.view)
    result = true

proc addOrUpdate(db: PDb, wanted: seq[Want], existing: seq[FeedInfo], folders: var Folders, res: var ApplyResult) =
  ## New feeds are added; known ones get the file's folder, title and picture setting.
  ## Input:  db: the store; wanted: the file's entries; existing: the feeds stored; folders: the folders found so far
  ## Output: the feeds in the store; `folders`, and `res` with the counts added and changed
  var known: Table[string, FeedInfo]
  for f in existing: known[f.url] = f
  let setFolder = db.prepare("UPDATE feed SET folder_id = nullif(?2, 0) WHERE id = ?1")
  let setTitle = db.prepare("UPDATE feed SET title = ?2 WHERE id = ?1")
  defer: finalize(setFolder); finalize(setTitle)
  for want in wanted:
    let folder = db.ensure(folders, want.folder)
    if want.url notin known:
      let id = db.addFeed(want.url, want.title, folder)
      if want.images: db.setFeedImages(id, true)
      if want.view != rvDefault: db.setFeedView(id, want.view)
      inc res.added
      continue
    if db.updateFeed(want, known[want.url], folder, setFolder, setTitle): inc res.changed

proc removeUnwanted(db: PDb, wanted: seq[Want], existing: seq[FeedInfo], folders: Folders, res: var ApplyResult) =
  ## Feeds the file does not name go with their stories, folders it does not name go too.
  ## Input:  db: the store; wanted: the file's entries; existing: the feeds stored before; folders: the folders to keep
  ## Output: the store without them, `res` with the count removed
  var wantedUrls = initHashSet[string]()
  for want in wanted: wantedUrls.incl want.url
  for f in existing:
    if f.url notin wantedUrls:
      db.exec("DELETE FROM feed WHERE id = " & $f.id)    # its stories go with it
      inc res.removed
  for f in db.folderInfos(@[]):
    if f.id notin folders.keep: db.deleteFolder(f.id)   # a parent of a kept folder is kept, so no kept one goes

proc applyFeedsJson*(db: PDb, text: string): ApplyResult =
  ## Makes the store match `text`, in one transaction. Nothing changes (ok = false) when the text is not JSON of the
  ## shape above, or holds no usable feed while the store has some (a half-saved or emptied file must not wipe it).
  ## Input:  db: the store; text: the file's text
  ## Output: what was changed, or ok = false and the error
  var root: JsonNode
  try: root = parseJson(text)
  except CatchableError as e: return ApplyResult(error: "not valid JSON (" & e.msg.splitLines()[0] & ")")
  if root.kind != JObject or not root.hasKey("feeds") or root["feeds"].kind != JArray:
    return ApplyResult(error: "expected an object with a \"feeds\" list")
  let wanted = wantedFeeds(root["feeds"])
  let existing = db.feedInfos()
  if wanted.len == 0 and existing.len > 0:
    return ApplyResult(error: "no usable feed in the file, the " & $existing.len & " feeds were kept")
  let foldersBefore = db.folderInfos(@[]).len
  db.exec("BEGIN")
  try:
    var folders = Folders(keep: initHashSet[int64]())
    if root.hasKey("folders") and root["folders"].kind == JArray:
      for path in root["folders"]: discard db.ensure(folders, pathOf(path))
    db.addOrUpdate(wanted, existing, folders, result)
    db.removeUnwanted(wanted, existing, folders, result)
    db.exec("COMMIT")
    result.folders = abs(db.folderInfos(@[]).len - foldersBefore)
    result.ok = true
  except CatchableError as e:
    db.exec("ROLLBACK")
    result = ApplyResult(error: e.msg)
