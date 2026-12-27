## The folders with their unread counts.
##
## Input:  the open database and the feeds from feedInfos (their unread counts).
## Output: all folders as seq[FolderInfo]; nothing is changed.
import std/tables
import ../store/store, feeds

type
  FolderInfo* = object
    id*, parent*: int64       # parent 0 = top level
    name*: string
    unread*: int              # own feeds and everything below, at any depth

proc folderInfos*(db: PDb, feeds: openArray[FeedInfo]): seq[FolderInfo] =
  ## All folders by name; `feeds` (from feedInfos) supplies the unread counts, which are summed up the parent chain
  ## iteratively, so the nesting depth is not limited by the stack.
  ## Input:  db: the store; feeds: as above, empty = no counts wanted
  ## Output: the folders
  let st = db.prepare("SELECT id, name, coalesce(parent, 0) FROM folder ORDER BY lower(name), id")
  defer: finalize(st)
  var index: Table[int64, int]
  while st.step():
    index[st.colInt(0)] = result.len
    result.add FolderInfo(id: st.colInt(0), name: st.colText(1), parent: st.colInt(2))
  for feed in feeds:
    var at = feed.folderId
    var steps = 0
    while at != 0 and index.hasKey(at) and steps <= result.len:   # `steps`: a damaged parent loop cannot hang this
      result[index[at]].unread += feed.unread
      at = result[index[at]].parent; inc steps
