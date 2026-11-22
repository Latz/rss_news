## The `:` commands.
import std/[strutils, times, tables, sets]
import feedcore/[fetcher, feedrules]
import feedseeker
import feedlink
import store, queries, opml
from fulltext import forgetText
import reader2/daemonfeed
from reader2/settings import Themes
import gfx
import win, cmdline, feedmenu
from theme import AutoTheme
import state, model, fetching, undo, pictures

proc selectedFolder*(): int64 =
  ## Where :add and :folder put things: the selected folder, or the selected feed's folder.
  let row = nav[selectedNavIndex]
  if row.kind in {nkFolder, nkFeed}: row.folderId else: 0

proc feedKey(url: string): string =
  ## http/https, "www." and a trailing "/" do not make another feed.
  result = url.toLowerAscii().strip(chars = {'/'})
  let scheme = result.find("://")
  if scheme >= 0: result = result[scheme + 3 .. ^1]
  result.removePrefix("www.")

proc subscribed(url: string): string =
  ## The title of the feed already in the list under this address, "" if none.
  let key = feedKey(url)
  for knownFeed in feedList:
    if feedKey(knownFeed.url) == key: return (if knownFeed.title.len > 0: knownFeed.title else: knownFeed.url)

proc known(url: string): bool = subscribed(url).len > 0

proc folderNamed(name: string): int64 =
  ## The folder with this name (case ignored), made at the top level if there is none.
  for existingFolder in folderList:
    if cmpIgnoreCase(existingFolder.name, name) == 0: result = existingFolder.id
  if result == 0: result = database.addFolder(name)

proc addCheckedFeed*(url, title: string) =
  ## Subscribes a feed that was already found to be one, into :add's folder (by name, else the one selected then).
  let folder = if seekFolder.len > 0: folderNamed(seekFolder) else: seekInto
  let name = title.splitWhitespace().join(" ")
  let rows = cleanFeedRows(@[FeedRow(url: url, name: name, enabled: true)])   # fills a missing name from the host
  if rows.len == 0: return
  let feedId = database.addFeed(rows[0].url, rows[0].name, folder)
  pushUndo(UndoEntry(kind: ukAddFeed, id: feedId, text: rows[0].url, label: "added feed " & rows[0].name))
  reloadCounts()
  writeFeedsFile()
  linkAddFeed(rows[0].url, name)
  if linkBuiltinActive(): startRefreshNow()
  statusMessage = "feed added: " & rows[0].name

proc addFeedCmd*(args: seq[string]) =
  ## A feed address is added as it is; for a web page the site's feeds are looked for in the background (collectSeek).
  if args.len == 0:
    statusMessage = "usage: :add <url|website> [folder]"
    return
  let rows = cleanFeedRows(@[FeedRow(url: normalizeSite(args[0]), enabled: true)])
  if rows.len == 0:
    statusMessage = "not a valid http(s) address"
    return
  let already = subscribed(rows[0].url)
  if already.len > 0:
    statusMessage = "already subscribed: " & already
    return
  seekFolder = if args.len > 1: args[1 .. ^1].join(" ") else: ""
  seekInto = selectedFolder()
  let mode = if blindSearch == "fast": smFast elif blindSearch == "full": smFull else: smStandard
  if not startSeek(rows[0].url, SeekOptions(userAgent: "reader/0.1", blind: blindSearch != "off", mode: mode), wakeContext, int(hwnd)):
    statusMessage = "still looking for feeds on the last site"
    return
  seekSite = rows[0].url
  setTimer(SeekTimer, 100)

var seekReplace* = ""   # the failed feed whose stats window started the search: the found feed takes its address

proc replaceFeedUrl*(oldUrl, newUrl: string): bool =
  ## The failed feed gets the found address (name, folder, stories stay) and leaves ⚠ ERRORS at once.
  ## shortcut: no undo entry, add one if a replaced address ever needs taking back.
  var title = ""
  for feed in feedList:
    if feed.url == oldUrl: title = feed.title
  if title.len == 0: return false
  let update = database.prepare("UPDATE feed SET url = ?2, error = '' WHERE url = ?1")
  update.bindText(1, oldUrl); update.bindText(2, newUrl); discard update.step(); update.finalize()
  reloadCounts()
  rebuildView()
  writeFeedsFile()
  linkRemoveFeed(oldUrl)
  linkAddFeed(newUrl, title)
  if linkBuiltinActive(): startRefreshNow()
  statusMessage = "feed address replaced: " & title & " now reads " & newUrl
  true

proc takeFoundFeed(url, title: string) =
  let failed = seekReplace
  seekReplace = ""
  if failed.len == 0 or not replaceFeedUrl(failed, url): addCheckedFeed(url, title)

when defined(windows):   # the Windows stats window's "Find feed" button (Wayland's has none)
  var seekFromStats = false   # collectSeek shows its outcome in a window, not only in the status line
  proc findFromStats(address, failedUrl: string) =
    let busyBefore = seekSite.len > 0
    addFeedCmd(@[address])
    if not busyBefore and seekSite.len > 0:
      seekFromStats = true
      seekReplace = failedUrl
    else: showNotice(hwnd, "Find feed", statusMessage)   # refused at once (bad address, a search still running)
  feedmenu.findFeed = findFromStats

proc collectSeek*() =
  ## The search started by :add finished: one new feed is added, several open the picker.
  let (ready, found) = pollSeek()
  if not ready: return
  killTimer(SeekTimer)
  seekSite = ""
  var fresh: seq[FoundFeed]
  for feed in found.feeds:
    if not known(feed.url): fresh.add feed
  if fresh.len == 1:
    takeFoundFeed(fresh[0].url, fresh[0].title)
  elif fresh.len > 1:
    picker = fresh
    pickerFill = ""   # replaces a name choice that was open
    pickerSel = 0
    pickerSite = found.site
    statusMessage = $fresh.len & " feeds on " & found.site
  elif found.feeds.len > 0: statusMessage = "the feeds of " & found.site & " are already in the list"
  elif found.error.len > 0: statusMessage = found.site & ": " & found.error
  elif found.challenged: statusMessage = "no feed found on " & found.site & " (its bot protection got in the way)"
  else: statusMessage = "no feed found on " & found.site
  if fresh.len == 0: seekReplace = ""
  when defined(windows):
    if seekFromStats and fresh.len <= 1:   # with the picker open the notice would take its keys: pickerChoose shows it
      seekFromStats = false
      showNotice(hwnd, "Find feed", statusMessage)

proc pickerMove*(delta: int) = pickerSel = clamp(pickerSel + delta, 0, picker.high)

proc pickerClose*() =
  picker.setLen(0)
  pickerSel = 0
  if pickerFill.len > 0:   # Esc on a name choice: back to the command line as it was
    pickerFill = ""
    return
  seekReplace = ""   # Esc: nothing chosen, nothing replaced
  when defined(windows):
    if seekFromStats: seekFromStats = false   # Esc: nothing chosen, no notice

proc openNamePicker*(line: string): bool =
  ## Tab: the typed feed / folder name fits several, so they are offered in the picker; false if it fits one or none.
  let (at, names) = choices(line, feedTitles, folderNames)
  if names.len < 2: return false
  picker.setLen(0)
  for name in names: picker.add FoundFeed(title: name)
  pickerSel = 0
  pickerFill = line[0 ..< at]
  pickerSite = line[at .. ^1]
  true

proc pickerChoose*() =
  if pickerFill.len > 0:   # a name choice: it takes the typed name's place, the command line stays open
    if pickerSel in 0 ..< picker.len:
      commandText = pickerFill & picker[pickerSel].title & " "
      mode = mCmd
      pickerClose()
    return
  if pickerSel in 0 ..< picker.len:
    let feed = picker[pickerSel]
    let fromStats = when defined(windows): seekFromStats else: false
    let failed = seekReplace
    pickerClose()
    seekReplace = failed
    takeFoundFeed(feed.url, feed.title)
    when defined(windows):
      if fromStats: showNotice(hwnd, "Find feed", statusMessage)

proc storyCount*(feedId: int64): int =
  let statement = database.prepare("SELECT count(*) FROM story WHERE feed_id = ?1")
  defer: finalize(statement)
  statement.bindInt(1, feedId)
  if statement.step(): result = int(statement.colInt(0))

proc keptNote*(feedId: int64): string =
  ## " (2 starred, 1 read later)": what the delete takes with it that the user chose to keep; "" = nothing.
  let statement = database.prepare("SELECT count(*) FILTER (WHERE starred = 1), count(*) FILTER (WHERE later > 0) FROM story WHERE feed_id = ?1")
  defer: finalize(statement)
  statement.bindInt(1, feedId)
  if not statement.step(): return
  var parts: seq[string]
  if statement.colInt(0) > 0: parts.add $statement.colInt(0) & " starred"
  if statement.colInt(1) > 0: parts.add $statement.colInt(1) & " read later"
  if parts.len > 0: result = " (" & parts.join(", ") & ")"

proc deleteCmd*(name = "") =
  ## Asks first; `y` deletes (confirmDelete), any other key keeps it. `name`: that feed instead of the selected row.
  if name.len > 0:
    var found = false
    for index, navRow in nav:
      if navRow.kind == nkFeed and cmpIgnoreCase(navRow.label, name) == 0: selectedNavIndex = index; found = true
    if not found:
      statusMessage = "no feed named " & name
      return
  let row = nav[selectedNavIndex]
  case row.kind
  of nkFeed:
    statusMessage = "delete feed " & row.label & " and its " & $storyCount(row.id) & " stories" & keptNote(row.id) & "?  y = delete, any other key = keep"
  of nkFolder:
    statusMessage = "delete folder " & row.label & " (its feeds stay, at the top level)?  y = delete, any other key = keep"
  else:
    statusMessage = "select a feed or a folder in SOURCES first"
    return
  deleting = row

proc confirmDelete*(yes: bool) =
  let row = deleting
  deleting = NavRow()
  if not yes:
    statusMessage = "nothing deleted"
    return
  var at = -1   # where the deleted feed's row was: the selection stays in its group (folder or ⚠ ERRORS)
  case row.kind
  of nkFeed:
    for index, navRow in nav:
      if navRow.kind == nkFeed and navRow.id == row.id and navRow.inErrors == row.inErrors and navRow.inFeatured == row.inFeatured: at = index
    recordFeedDelete(row.id, row.url, "deleted feed " & row.label)
    database.exec("DELETE FROM feed WHERE id = " & $row.id)   # its stories go with it (as the settings window does)
    linkRemoveFeed(row.url)
    statusMessage = "deleted feed " & row.label
  of nkFolder:
    recordFolderDelete(row.id, "deleted folder " & row.label)
    database.deleteFolder(row.id)
    statusMessage = "deleted folder " & row.label & " (its feeds stay, at the top level)"
  else: return
  selectedNavIndex = 0
  reloadCounts()
  if at >= 0:
    proc sameGroup(navRow: NavRow): bool =
      navRow.kind == nkFeed and navRow.inErrors == row.inErrors and navRow.inFeatured == row.inFeatured and
        (row.inErrors or row.inFeatured or navRow.folderId == row.folderId)
    proc header(navRow: NavRow): bool =
      if row.inErrors: navRow.kind == nkErrors
      elif row.inFeatured: navRow.kind == nkFeatured
      else: navRow.kind == nkFolder and navRow.id == row.folderId
    if at < nav.len and sameGroup(nav[at]): selectedNavIndex = at   # the next feed of the group moved up into the row
    else:
      for index in countdown(min(at, nav.len) - 1, 0):   # else the one before it, else the group's own row
        if sameGroup(nav[index]) or header(nav[index]):
          selectedNavIndex = index
          break
    ensureNavVisible()
  rebuildView(0)
  writeFeedsFile()

proc deleteFeedUrl*(url: string) =
  ## The Details window's "Delete feed": that feed is selected and deleted after a yes (undo brings it back).
  for index, navRow in nav:
    if navRow.kind == nkFeed and navRow.url == url:
      selectedNavIndex = index
      deleteCmd()
      if deleting.kind != nkAll: confirmDelete(askYesNo(statusMessage.split("?")[0] & "?"))
      invalidate()
      return

when defined(windows): feedmenu.deleteFeed = deleteFeedUrl

proc openUndo*() =
  if undoLog.len == 0:
    statusMessage = "nothing to undo"
    return
  undoOpen = true
  undoSel = 0                          # the list shows the newest change first

proc undoMove*(delta: int) = undoSel = clamp(undoSel + delta, 0, undoLog.high)

proc undoClose*() =
  undoOpen = false
  undoSel = 0

proc undoChoose*() =
  ## Takes back the chosen change only; the newer ones stay.
  let index = undoLog.high - undoSel
  if index notin 0 ..< undoLog.len: return
  let entry = undoLog[index]
  undoClose()
  let problem = restoreEntry(entry)
  dropUndo(index)
  if problem.len > 0:
    statusMessage = "cannot undo (" & entry.label & "): " & problem
    return
  statusMessage = "undone: " & entry.label
  reloadCounts()
  if entry.kind == ukAddFeed: linkRemoveFeed(entry.text)
  elif entry.kind == ukDelFeed:
    for feed in feedList:
      if feed.id == entry.id: linkAddFeed(feed.url, feed.title)
  selectedNavIndex = clamp(selectedNavIndex, 0, nav.high)
  rebuildView(0)
  if entry.kind in {ukRename, ukAddFeed, ukAddFolder, ukDelFeed, ukDelFolder, ukMove}: writeFeedsFile()
  invalidate()

proc importCmd*(args: seq[string]) =
  let path = args.join(" ").strip(chars = {'"', ' '})
  if path.len == 0:
    statusMessage = "usage: :import <file.opml>"
    return
  try:
    let importResult = database.importOpml(readFile(path))
    statusMessage = "imported " & $importResult.feeds & " feeds, " & $importResult.folders & " new folders, " & $importResult.skipped & " skipped"
  except CatchableError as error:
    statusMessage = "import failed: " & error.msg
    return
  reloadCounts()
  rebuildView()
  writeFeedsFile()
  linkSetFeeds(database.toEntries())
  if linkBuiltinActive(): startRefreshNow()

proc fontCmd*(args: seq[string]) =
  ## :font [name] N
  var words = args
  if words.len > 0:
    try:
      fontPt = clamp(parseInt(words[^1]), 8, 40)
      words.setLen(words.len - 1)
    except ValueError: discard
  if words.len > 0: fontName = words.join(" ")
  applyFont()
  savePrefs()
  statusMessage = "font: " & gfxName() & " " & $fontPt & (if words.len > 0 and gfxName() != fontName: "  (" & fontName & " not found)" else: "")

proc renameFeed*(feedId: int64, newTitle: string) =
  if newTitle.len == 0: return
  for feed in feedList:
    if feed.id == feedId and feed.title != newTitle:
      pushUndo(UndoEntry(kind: ukRename, id: feedId, text: feed.title, label: "renamed " & feed.title & " to " & newTitle))
  let update = database.prepare("UPDATE feed SET title = ?2 WHERE id = ?1")
  update.bindInt(1, feedId); update.bindText(2, newTitle); discard update.step(); update.finalize()
  reloadCounts()
  rebuildView(0)
  writeFeedsFile()
  invalidate()

proc renCmd(args: seq[string]) =
  ## :ren <new name> renames the selected feed; :ren <old name> <new name> the feed with that name (case ignored).
  ## Names may hold spaces: the longest leading part that is a feed's name is the old one.
  let current = nav[selectedNavIndex]
  for split in countdown(args.len - 1, 1):
    let oldName = args[0 ..< split].join(" ")
    for feed in feedList:
      if cmpIgnoreCase(feed.title, oldName) == 0:
        let oldTitle = feed.title   # renameFeed reloads feedList: `feed` must not be used after it
        renameFeed(feed.id, args[split .. ^1].join(" "))
        statusMessage = "renamed " & oldTitle & " to " & args[split .. ^1].join(" ")
        return
  if args.len == 0: statusMessage = "usage: :ren [<old name>] <new name>"
  elif current.kind != nkFeed: statusMessage = "select a feed, or name it: :ren <old name> <new name>"
  else:
    renameFeed(current.id, args.join(" "))
    statusMessage = "renamed " & current.label & " to " & args.join(" ")

proc mvCmd(args: seq[string]) =
  ## :mv <feed> <folder> moves the feed into the folder (made if missing). Names may hold spaces:
  ## the longest leading part that is a feed's name is the feed, the rest the folder.
  for split in countdown(args.len - 1, 1):
    let feedName = args[0 ..< split].join(" ")
    for feed in feedList:
      if cmpIgnoreCase(feed.title, feedName) == 0:
        let (feedId, title, oldFolder) = (feed.id, feed.title, feed.folderId)   # feedList is reloaded below
        let folderName = args[split .. ^1].join(" ")
        let folder = folderNamed(folderName)
        if folder != oldFolder:
          pushUndo(UndoEntry(kind: ukMove, id: feedId, folder: oldFolder, label: "moved " & title & " to " & folderName))
          let update = database.prepare("UPDATE feed SET folder_id = ?2 WHERE id = ?1")
          update.bindInt(1, feedId); update.bindInt(2, folder); discard update.step(); update.finalize()
        reloadCounts()
        rebuildView(0)
        writeFeedsFile()
        statusMessage = "moved " & title & " to " & folderName
        return
  statusMessage = if args.len < 2: "usage: :mv <feed> <folder>" else: "no feed named " & args[0 ..< ^1].join(" ")

proc statsCmd(args: seq[string]) =
  ## :stats opens the statistics window of the selected feed, :stats <name> of the feed with that name.
  var row = nav[selectedNavIndex]
  if args.len > 0:
    row = NavRow()
    for navRow in nav:
      if navRow.kind == nkFeed and cmpIgnoreCase(navRow.label, args.join(" ")) == 0: row = navRow
  if row.kind != nkFeed: statusMessage = (if args.len > 0: "no feed named " & args.join(" ") else: "select a feed first")
  else: showStats(hwnd, row.label, database.feedStats(row.id, epochTime().int64), @(heatMap.counts.getOrDefault(row.id)))

proc picturesFeed*(): int64 =
  ## The feed `i` and :images switch: the selected one in SOURCES, else the selected story's; 0 = none.
  if focus == pSources: (if nav[selectedNavIndex].kind == nkFeed: nav[selectedNavIndex].id else: 0'i64)
  elif selectedStoryIndex < view.len: view[selectedStoryIndex].feedId
  else: 0'i64

proc setPictures*(feedId: int64, on: bool) =
  ## READ shows the feed's pictures, or not; kept in the store and in feeds.json.
  var title = ""
  for feed in feedList:
    if feed.id == feedId: title = feed.title
  if title.len == 0: return
  database.setFeedImages(feedId, on)
  reloadCounts()
  writeFeedsFile()
  readFor = 0   # shown again, with its pictures asked for
  statusMessage = "pictures " & (if on: "on" else: "off") & " for " & title &
                  (if imagesAll: "  (all feeds show pictures now: :images all off)" else: "")

proc togglePictures*() =
  let feedId = picturesFeed()
  if feedId == 0: statusMessage = "select a feed or a story first"
  else: setPictures(feedId, not feedPictures(feedId))

proc setView*(feedId: int64, readView: ReadView) =
  ## What READ shows of the feed's stories; kept in the store and in feeds.json.
  var title = ""
  for feed in feedList:
    if feed.id == feedId: title = feed.title
  if title.len == 0: return
  database.setFeedView(feedId, readView)
  reloadCounts()
  writeFeedsFile()
  readFor = 0   # shown again in the new view
  statusMessage = "view " & $readView & " for " & title

proc setViewCmd*(readView: ReadView) =
  ## The view of the feed `i` would switch (picturesFeed).
  let feedId = picturesFeed()
  if feedId == 0: statusMessage = "select a feed or a story first"
  else: setView(feedId, readView)

proc cycleView*() =
  ## `v`: Auto -> Feed -> Text -> Story -> Auto for the feed.
  let feedId = picturesFeed()
  if feedId == 0: statusMessage = "select a feed or a story first"
  else: setView(feedId, if viewOf(feedId) == rvStory: rvAuto else: succ(viewOf(feedId)))

proc setPicturesAll*(on: bool) =
  ## Pictures for every feed, over the setting per feed, which stays: off again, the feeds switched on before keep theirs.
  imagesAll = on
  savePrefs()
  readFor = 0
  var own = 0
  for feed in feedList:
    if feed.images: inc own
  statusMessage = if on: "pictures on for all feeds" else: "pictures for all feeds off (" & $own & " feeds keep theirs)"

proc setMouseMode*(on: bool) =
  mouseMode = on
  hoverButton = -1
  savePrefs()
  statusMessage = if on: "mouse mode: buttons above and below  (F11 = keyboard mode)" else: "keyboard mode  (F11 = mouse mode)"

proc setDense*(on: bool) =
  denseDisplay = on
  applyFont()
  savePrefs()
  statusMessage = if on: "dense display  (F9 = normal)" else: "normal display  (F9 = dense)"

proc runCmd*(line: string) =
  let (name, args) = parseCommand(line)
  case name
  of "": discard
  of "q", "quit": quitApp()
  of "add": addFeedCmd(args)
  of "del": deleteCmd(args.join(" "))
  of "ren": renCmd(args)
  of "mv": mvCmd(args)
  of "stats": statsCmd(args)
  of "folder":
    if args.len == 0: statusMessage = "usage: :folder <name>"
    else:
      let folderId = database.addFolder(args.join(" "), selectedFolder())
      pushUndo(UndoEntry(kind: ukAddFolder, id: folderId, label: "added folder " & args.join(" ")))
      reloadCounts()
      writeFeedsFile()
      statusMessage = "folder added: " & args.join(" ")
  of "import": importCmd(args)
  of "font": fontCmd(args)
  of "view":
    let isDefault = args.len > 0 and args[0].toLowerAscii == "default"
    let rest = if isDefault: args[1 .. ^1] else: args
    let wanted = if rest.len > 0: parseEnum[ReadView](rest[0].toLowerAscii, rvDefault) else: rvDefault
    if rest.len > 0 and wanted == rvDefault:
      statusMessage = "unknown view: " & rest[0] & "  (auto | feed | text | story)"
    elif isDefault:
      if rest.len == 0: statusMessage = "default view: " & $defaultView & "  (:view default auto|feed|text|story)"
      else:
        defaultView = wanted
        savePrefs()
        readFor = 0
        statusMessage = "default view " & $defaultView
    elif rest.len == 0:
      let feedId = picturesFeed()
      statusMessage = (if feedId == 0: "default view: " & $defaultView else: "view: " & $viewOf(feedId)) &
                      "  (:view auto|feed|text|story, :view default <view>)"
    else: setViewCmd(wanted)
  of "reload":   # developer command, not in the help: forget the selected story's cached page, it is loaded again
    if selectedStoryIndex notin 0 ..< view.len: statusMessage = "select a story first"
    elif viewOf(view[selectedStoryIndex].feedId) == rvFeed: statusMessage = "the feed's view is Feed: no page"
    else:
      let id = view[selectedStoryIndex].id
      database.forgetText(id)
      requested.excl id
      readFor = 0
      statusMessage = "reloading page"
  of "theme":
    if args.len == 0: statusMessage = "theme: " & themeName & "  (:theme " & Themes.join(" | ") & " | " & AutoTheme & ")"
    elif setTheme(args[0]):
      savePrefs()
      statusMessage = "theme " & themeName
    else: statusMessage = "unknown theme: " & args[0] & "  (" & Themes.join(" | ") & " | " & AutoTheme & ")"
  of "read": markViewRead()
  of "refresh": refreshNow()
  of "settings": openSettings()
  of "help": showHelp = true
  of "images":
    let all = args.len > 0 and args[0].toLowerAscii == "all"
    let rest = if all: args[1 .. ^1] else: args
    let switchValue = if rest.len > 0: onOff(rest[0]) else: -1
    if all: setPicturesAll(if switchValue < 0: not imagesAll else: switchValue == 1)
    elif switchValue < 0: togglePictures()
    elif picturesFeed() == 0: statusMessage = "select a feed or a story first"
    else: setPictures(picturesFeed(), switchValue == 1)
  of "mouse":
    let switchValue = if args.len > 0: onOff(args[0]) else: -1
    setMouseMode(if switchValue < 0: not mouseMode else: switchValue == 1)
  of "dense":
    let switchValue = if args.len > 0: onOff(args[0]) else: -1
    setDense(if switchValue < 0: not denseDisplay else: switchValue == 1)
  of "r": markFeedRead()
  else:
    # :7r = the key `7r`: older than 7 days read
    if name.len > 1 and name[^1] == 'r' and name[0 ..< ^1].allCharsInSet(Digits):
      markFeedRead(try: parseInt(name[0 ..< ^1]) except ValueError: 0)
    else: statusMessage = "unknown command: " & name
