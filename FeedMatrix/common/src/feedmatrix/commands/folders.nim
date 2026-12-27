## Folders of SOURCES: which one is meant, and :folder.
##
## Input:  the selected row, a folder name, the arguments of :folder.
## Output: a folder id (0 = the top level); a new folder in the database and feeds.json with its undo entry, a status message.
import std/strutils
import store/store
import ../state/state, ../model/model, ../undo/undo
import gettext_i18n

useDomain "feedmatrix"

proc selectedFolder*(): int64 =
  ## Where :add and :folder put things: the selected folder, or the selected feed's folder.
  ## Input:  none (the selected row of SOURCES)
  ## Output: the folder's id, 0 = the top level
  let row = nav[selectedNavIndex]
  if row.kind in {nkFolder, nkFeed}: row.folderId else: 0

proc folderNamed*(name: string): int64 =
  ## The folder with this name (case ignored), made at the top level if there is none.
  ## Input:  name: the folder's name
  ## Output: the folder's id
  for existingFolder in folderList:
    if cmpIgnoreCase(existingFolder.name, name) == 0: result = existingFolder.id
  if result == 0: result = database.addFolder(name)

proc folderCmd*(args: seq[string]) =
  ## :folder <name> makes a folder inside the selected one.
  ## Input:  args: the words of the name
  ## Output: the folder in the store and feeds.json, an undo entry, statusMessage
  if args.len == 0: statusMessage = tr("usage: :folder <name>")
  else:
    let folderId = database.addFolder(args.join(" "), selectedFolder())
    pushUndo(UndoEntry(kind: ukAddFolder, id: folderId, label: tr("added folder $1", [args.join(" ")])))
    reloadCounts()
    writeFeedsFile()
    statusMessage = tr("folder added: $1", [args.join(" ")])
