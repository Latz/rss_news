## Store -> feeds.json: the current subscriptions as text.
##
## Input:  the open database (feeds and folders; nothing is changed).
## Output: the JSON text; writing it to a file is the caller's part.
import std/[json, tables]
import ../store/store, ../queries/queries

proc folderPath(id: int64, byId: Table[int64, FolderInfo]): seq[string] =
  ## Names from the top down to folder `id`; a damaged parent loop ends the walk.
  ## Input:  id: the folder's id, 0 = top level; byId: all folders
  ## Output: the names, empty for the top level
  var at = id
  var steps = 0
  while at != 0 and byId.hasKey(at) and steps <= byId.len:
    result.insert(byId[at].name, 0)
    at = byId[at].parent
    inc steps

proc feedsToJson*(db: PDb): string =
  ## The current subscriptions, pretty-printed, feeds by title.
  ## Input:  db: the store
  ## Output: the text of feeds.json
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
