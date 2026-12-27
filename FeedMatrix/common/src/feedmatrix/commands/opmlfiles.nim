## :import and :export: the subscriptions from and to an OPML file.
##
## Input:  the path of the file (quotes allowed); for :export the feeds and folders of the shared state.
## Output: :import: new feeds and folders in the database, feeds.json and the feed link; :export: the file; both a status message
##         with the counts or the error.
import std/strutils
import feedlink
import opml/opml
import reader2/daemonfeed
import ../state/state, ../model/model, ../fetching/fetching
import gettext_i18n

useDomain "feedmatrix"

proc importCmd*(args: seq[string]) =
  ## :import <file.opml> adds the file's feeds and folders.
  ## Input:  args: the words of the path, quotes allowed
  ## Output: feeds and folders in the store, feeds.json and the daemon's list, a refresh started, statusMessage
  let path = args.join(" ").strip(chars = {'"', ' '})
  if path.len == 0:
    statusMessage = tr("usage: :import <file.opml>")
    return
  try:
    let importResult = database.importOpml(readFile(path))
    statusMessage = tr("imported $1 feeds, $2 new folders, $3 skipped", [$importResult.feeds, $importResult.folders, $importResult.skipped])
  except CatchableError as error:
    statusMessage = tr("import failed: $1", [error.msg])
    return
  reloadCounts()
  rebuildView()
  writeFeedsFile()
  linkSetFeeds(database.toEntries())
  if linkBuiltinActive(): startRefreshNow()

proc exportCmd*(args: seq[string]) =
  ## :export <file.opml>: every feed, in its folders, as OPML (what :import reads back).
  ## Input:  args: the words of the path, quotes allowed
  ## Output: the file written, statusMessage
  let path = args.join(" ").strip(chars = {'"', ' '})
  if path.len == 0:
    statusMessage = tr("usage: :export <file.opml>")
    return
  var feeds: seq[tuple[folderId: int64, title, url: string]]
  var folders: seq[tuple[id, parent: int64, name: string]]
  for feed in feedList: feeds.add (feed.folderId, feed.title, feed.url)
  for folder in folderList: folders.add (folder.id, folder.parent, folder.name)
  try:
    writeFile(path, exportOpml(feeds, folders))
    statusMessage = tr("exported $1 feeds, $2 folders to $3", [$feeds.len, $folders.len, path])
  except CatchableError as error:
    statusMessage = tr("export failed: $1", [error.msg])
