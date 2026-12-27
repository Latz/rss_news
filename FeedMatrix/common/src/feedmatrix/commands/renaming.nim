## :ren and :mv: another name or folder for a feed, another name for a saved search.
##
## Input:  the arguments of the command: feed name (may hold spaces) and new name or folder; or a feed id and a name (renameFeed).
## Output: the change in the database and feeds.json with its undo entry, the lists rebuilt, a status message.
import std/strutils
import store/store
import win
import ../state/state, ../model/model, ../undo/undo
import folders, searches
import gettext_i18n

useDomain "feedmatrix"

proc renameFeed*(feedId: int64, newTitle: string) =
  ## Gives a feed another title.
  ## Input:  feedId: the feed's id; newTitle: the title, "" is ignored
  ## Output: store and feeds.json changed, an undo entry, a repaint request
  if newTitle.len == 0: return
  for feed in feedList:
    if feed.id == feedId and feed.title != newTitle:
      pushUndo(UndoEntry(kind: ukRename, id: feedId, text: feed.title, label: tr("renamed $1 to $2", [feed.title, newTitle])))
  let update = database.prepare("UPDATE feed SET title = ?2 WHERE id = ?1")
  update.bindInt(1, feedId); update.bindText(2, newTitle); discard update.step(); update.finalize()
  reloadCounts()
  rebuildView(0)
  writeFeedsFile()
  invalidate()

proc renCmd*(args: seq[string]) =
  ## :ren <new name> renames the selected feed or saved search; :ren <old name> <new name> the feed with that name (case ignored).
  ## Names may hold spaces: the longest leading part that is a feed's name is the old one.
  ## Input:  args: the words of both names, or of the new one only
  ## Output: the feed or saved search renamed, statusMessage
  let current = nav[selectedNavIndex]
  for split in countdown(args.len - 1, 1):
    let oldName = args[0 ..< split].join(" ")
    for feed in feedList:
      if cmpIgnoreCase(feed.title, oldName) == 0:
        let oldTitle = feed.title   # renameFeed reloads feedList: `feed` must not be used after it
        renameFeed(feed.id, args[split .. ^1].join(" "))
        statusMessage = tr("renamed $1 to $2", [oldTitle, args[split .. ^1].join(" ")])
        return
  if args.len == 0: statusMessage = tr("usage: :ren [<old name>] <new name>")
  elif current.kind == nkSearch: renameSearch(current.id, args.join(" "))
  elif current.kind != nkFeed: statusMessage = tr("select a feed, or name it: :ren <old name> <new name>")
  else:
    renameFeed(current.id, args.join(" "))
    statusMessage = tr("renamed $1 to $2", [current.label, args.join(" ")])

proc mvCmd*(args: seq[string]) =
  ## :mv <feed> <folder> moves the feed into the folder (made if missing). Names may hold spaces:
  ## the longest leading part that is a feed's name is the feed, the rest the folder.
  ## Input:  args: the words of the feed's name, then those of the folder's
  ## Output: store and feeds.json changed, an undo entry, statusMessage
  for split in countdown(args.len - 1, 1):
    let feedName = args[0 ..< split].join(" ")
    for feed in feedList:
      if cmpIgnoreCase(feed.title, feedName) == 0:
        let (feedId, title, oldFolder) = (feed.id, feed.title, feed.folderId)   # feedList is reloaded below
        let folderName = args[split .. ^1].join(" ")
        let folder = folderNamed(folderName)
        if folder != oldFolder:
          pushUndo(UndoEntry(kind: ukMove, id: feedId, folder: oldFolder, label: tr("moved $1 to $2", [title, folderName])))
          let update = database.prepare("UPDATE feed SET folder_id = ?2 WHERE id = ?1")
          update.bindInt(1, feedId); update.bindInt(2, folder); discard update.step(); update.finalize()
        reloadCounts()
        rebuildView(0)
        writeFeedsFile()
        statusMessage = tr("moved $1 to $2", [title, folderName])
        return
  statusMessage = if args.len < 2: tr("usage: :mv <feed> <folder>") else: tr("no feed named $1", [args[0 ..< ^1].join(" ")])
