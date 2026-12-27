## A folder of the store by its path of names.
##
## Input:  the open database and the folder names from the top down.
## Output: the id of the folder, 0 = top level; missing folders are added to the folder table.
import ../store/store

proc folderAt*(db: PDb, path: openArray[string]): int64 =
  ## Id of the folder at `path` (created on the way); 0 = top level.
  ## Input:  db: the store; path: names from the top down
  ## Output: the folder's id
  for name in path:
    let find = db.prepare("SELECT id FROM folder WHERE name = ?1 AND coalesce(parent, 0) = ?2")
    find.bindText(1, name); find.bindInt(2, result)
    let known = find.step()
    let id = if known: find.colInt(0) else: 0'i64
    finalize(find)
    result = if known: id else: db.addFolder(name, result)
