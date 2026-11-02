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

proc applyFeedsJson*(db: PDb, text: string): ApplyResult =
  ## Makes the store match `text`, in one transaction. Nothing changes (ok = false) when the text is not JSON of the
  ## shape above, or holds no usable feed while the store has some (a half-saved or emptied file must not wipe it).
  var root: JsonNode
  try: root = parseJson(text)
  except CatchableError as e: return ApplyResult(error: "not valid JSON (" & e.msg.splitLines()[0] & ")")
  if root.kind != JObject or not root.hasKey("feeds") or root["feeds"].kind != JArray:
    return ApplyResult(error: "expected an object with a \"feeds\" list")
  type Want = tuple[url, title: string, folder: seq[string]]
  var wanted: seq[Want]
  var seenKeys = initHashSet[string]()
  for item in root["feeds"]:
    var want: Want
    case item.kind
    of JString: want.url = item.getStr.strip()
    of JObject:
      want.url = item{"url"}.getStr.strip()
      want.title = item{"title"}.getStr.strip()
      want.folder = pathOf(item{"folder"})
    else: continue
    if httpLinkOnly(want.url).len == 0: continue
    let key = want.url.toLowerAscii().strip(chars = {'/'})
    if key in seenKeys: continue
    seenKeys.incl key
    wanted.add want
  let existing = db.feedInfos()
  if wanted.len == 0 and existing.len > 0:
    return ApplyResult(error: "no usable feed in the file, the " & $existing.len & " feeds were kept")
  let foldersBefore = db.folderInfos(@[]).len
  db.exec("BEGIN")
  try:
    var keep = initHashSet[int64]()
    var folderIds: Table[string, int64]          # path -> id, so a folder of many feeds is looked up once
    proc ensure(path: seq[string]): int64 =
      ## The folder at `path`, created on the way; it and its parents are kept.
      let key = path.join("\x1F")
      if key in folderIds: return folderIds[key]
      for i in 0 ..< path.len:
        result = db.folderAt(path[0 .. i])
        keep.incl result
      folderIds[key] = result
    if root.hasKey("folders") and root["folders"].kind == JArray:
      for path in root["folders"]: discard ensure(pathOf(path))
    var known: Table[string, FeedInfo]
    for f in existing: known[f.url] = f
    var wantedUrls = initHashSet[string]()
    let setFolder = db.prepare("UPDATE feed SET folder_id = nullif(?2, 0) WHERE id = ?1")
    let setTitle = db.prepare("UPDATE feed SET title = ?2 WHERE id = ?1")
    defer: finalize(setFolder); finalize(setTitle)
    for want in wanted:
      wantedUrls.incl want.url
      let folder = ensure(want.folder)
      if want.url in known:
        let have = known[want.url]
        var touched = false
        if folder != have.folderId:
          setFolder.reset(); setFolder.bindInt(1, have.id); setFolder.bindInt(2, folder); discard setFolder.step()
          touched = true
        if want.title.len > 0 and want.title != have.title:
          setTitle.reset(); setTitle.bindInt(1, have.id); setTitle.bindText(2, want.title); discard setTitle.step()
          touched = true
        if touched: inc result.changed
      else:
        discard db.addFeed(want.url, want.title, folder)
        inc result.added
    for f in existing:
      if f.url notin wantedUrls:
        db.exec("DELETE FROM feed WHERE id = " & $f.id)    # its stories go with it
        inc result.removed
    for f in db.folderInfos(@[]):
      if f.id notin keep: db.deleteFolder(f.id)             # a parent of a kept folder is kept, so no kept one goes
    db.exec("COMMIT")
    result.folders = abs(db.folderInfos(@[]).len - foldersBefore)
    result.ok = true
  except CatchableError as e:
    db.exec("ROLLBACK")
    result = ApplyResult(error: e.msg)
