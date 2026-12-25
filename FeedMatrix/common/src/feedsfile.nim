## feeds.json: the subscriptions as a file a person (or another tool) can edit, and the two ways between it and the store.
## The store stays the truth for stories and their state; the file holds only what is subscribed:
##   {"version": 1, "folders": [["News"], ["News", "Tech"]], "feeds": [{"url": "...", "title": "...", "folder": ["News", "Tech"]}]}
## A folder is the list of names from the top; "folders" also keeps the empty ones. `title` and `folder` are optional, a feed
## may also be a plain address string. Applying a file makes the store match it: a feed that is not in the file is deleted
## with its stories (as in the settings window), a folder that is not in it goes too.
import std/[json, os, strutils, sets, tables]
import feedcore/types
import store, queries, opml

type ApplyResult* = object
  ok*: bool
  error*: string                 ## why nothing was applied (ok = false)
  added*, removed*, changed*, folders*: int   ## feeds added / deleted / renamed or moved; folders created or deleted

proc folderPath(id: int64, byId: Table[int64, FolderInfo]): seq[string] =
  ## Names from the top down to folder `id`; a damaged parent loop ends the walk.
  var at = id
  var steps = 0
  while at != 0 and byId.hasKey(at) and steps <= byId.len:
    result.insert(byId[at].name, 0)
    at = byId[at].parent
    inc steps

proc feedsToJson*(db: PDb): string =
  ## The current subscriptions, pretty-printed, feeds by title.
  let feeds = db.feedInfos()
  let folders = db.folderInfos(@[])
  var byId: Table[int64, FolderInfo]
  for f in folders: byId[f.id] = f
  var root = newJObject()
  root["version"] = %1
  var folderList = newJArray()
  for f in folders: folderList.add %folderPath(f.id, byId)
  root["folders"] = folderList
  var feedList = newJArray()
  for f in feeds:
    var item = newJObject()
    item["url"] = %f.url
    if f.title != f.url: item["title"] = %f.title      # an untitled feed shows its address as the title
    if f.folderId != 0: item["folder"] = %folderPath(f.folderId, byId)
    if f.images: item["images"] = %true                 # pictures in the reading pane; missing = off
    if f.view != rvDefault: item["view"] = %($f.view)   # auto / feed / text / story; missing = the setting's default
    feedList.add item
  root["feeds"] = feedList
  root.pretty() & "\n"

proc writeFileAtomic*(path, text: string) =
  ## Written beside the target and renamed over it, so a watcher or an editor never sees half a file.
  let temp = path & ".tmp"
  writeFile(temp, text)
  moveFile(temp, path)

proc pathOf(node: JsonNode): seq[string] =
  case (if node == nil: JNull else: node.kind)
  of JArray:
    for name in node:
      if name.kind == JString and name.getStr.strip().len > 0: result.add name.getStr.strip()
  of JString:
    if node.getStr.strip().len > 0: result.add node.getStr.strip()
  else: discard

type
  Want = tuple[url, title: string, folder: seq[string], images: bool, view: ReadView]
  Folders = object
    ids: Table[string, int64]    ## path -> id, so a folder of many feeds is looked up once
    keep: HashSet[int64]         ## the folders the file names, and their parents

proc wantedFeeds(feeds: JsonNode): seq[Want] =
  ## The usable entries of the "feeds" list: http(s) addresses, each once (case and trailing slashes ignored).
  var seenKeys = initHashSet[string]()
  for item in feeds:
    var want: Want
    case item.kind
    of JString: want.url = item.getStr.strip()
    of JObject:
      want.url = item{"url"}.getStr.strip()
      want.title = item{"title"}.getStr.strip()
      want.folder = pathOf(item{"folder"})
      want.images = item{"images"}.getBool
      want.view = parseEnum[ReadView](item{"view"}.getStr, rvDefault)   # unknown names: the default
    else: continue
    if httpLinkOnly(want.url).len == 0: continue
    let key = want.url.toLowerAscii().strip(chars = {'/'})
    if key in seenKeys: continue
    seenKeys.incl key
    result.add want

proc ensure(db: PDb, folders: var Folders, path: seq[string]): int64 =
  ## The folder at `path`, created on the way; it and its parents are kept.
  let key = path.join("\x1F")
  if key in folders.ids: return folders.ids[key]
  for i in 0 ..< path.len:
    result = db.folderAt(path[0 .. i])
    folders.keep.incl result
  folders.ids[key] = result

proc updateFeed(db: PDb, want: Want, have: FeedInfo, folder: int64, setFolder, setTitle: PStmt): bool =
  ## Gives the known feed `have` what the file says; true if anything differed.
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
