## The `:` commands.
import std/[strutils, times, tables, sets, sequtils]
import feedcore/[fetcher, feedrules]
import feedseeker
import feedlink
import store, queries, opml
from fulltext import forgetText
import reader2/daemonfeed
from reader2/settings import Themes, Densities, NavCols, ReadPcts, BlindSearches
from prefs import FetchWorkers
import gfx
import win, cmdline, feedmenu
from logwin import openLogWindow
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
  if not startSeek(rows[0].url, SeekOptions(userAgent: "feedmatrix/0.1", blind: blindSearch != "off", mode: mode), wakeContext, int(hwnd)):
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
  pickerGo = false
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

proc goFeedUrl(url, title: string)

proc pickerChoose*() =
  if pickerGo:   # :stale: go to the chosen feed
    if pickerSel in 0 ..< picker.len:
      let (url, title) = (picker[pickerSel].url, picker[pickerSel].title)
      pickerClose()
      goFeedUrl(url, title)
    return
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

proc exportCmd*(args: seq[string]) =
  ## :export <file.opml>: every feed, in its folders, as OPML (what :import reads back).
  let path = args.join(" ").strip(chars = {'"', ' '})
  if path.len == 0:
    statusMessage = "usage: :export <file.opml>"
    return
  var feeds: seq[tuple[folderId: int64, title, url: string]]
  var folders: seq[tuple[id, parent: int64, name: string]]
  for feed in feedList: feeds.add (feed.folderId, feed.title, feed.url)
  for folder in folderList: folders.add (folder.id, folder.parent, folder.name)
  try:
    writeFile(path, exportOpml(feeds, folders))
    statusMessage = "exported " & $feeds.len & " feeds, " & $folders.len & " folders to " & path
  except CatchableError as error:
    statusMessage = "export failed: " & error.msg

proc goTo(found: int, name: string) =
  ## Selects SOURCES row `found` (-1: not listed, `name` says which) with the focus on its headlines, as Enter there.
  if found < 0:
    statusMessage = name & " is not listed (folder closed or nothing unread: z / e)"
    return
  jumps.note(shownSource)
  if found != selectedNavIndex:
    selectedNavIndex = found
    query = ""
    rebuildView(0)
    firstVisibleStoryIndex = 0
  let rows = max(1, layoutNavRows)   # the row in the middle of SOURCES, as far as the list's ends allow
  firstVisibleNavIndex = clamp(found - rows div 2, 0, max(0, nav.len - rows))
  navFree = false
  focus = pStories
  jumps.note(shownSource)

proc goCmd*(args: seq[string]) =
  ## :go <name>: the feed, folder or category (ALL, STARRED, READ LATER, FEATURED, ERRORS) of that name in SOURCES
  ## (case ignored); a feed also listed under ★ FEATURED / ⚠ ERRORS is taken in its folder (the tree comes last in nav).
  let name = args.join(" ")
  if name.len == 0:
    statusMessage = "usage: :go <feed, folder or category>"
    return
  var found = -1
  for index, row in nav:
    if row.kind in {nkFeed, nkFolder}:
      if cmpIgnoreCase(row.label, name) == 0: found = index
    elif cmpIgnoreCase(row.label.split(' ', 1)[^1], name) == 0 and found < 0: found = index   # "★ STARRED" -> STARRED; a feed of that name wins
  if found < 0 and not (feedTitles.anyIt(cmpIgnoreCase(it, name) == 0) or folderNames.anyIt(cmpIgnoreCase(it, name) == 0) or
                        Categories.anyIt(cmpIgnoreCase(it, name) == 0)):
    statusMessage = "no feed, folder or category named " & name
  else: goTo(found, name)

proc goFeedUrl(url, title: string) =
  ## The feed with this address in SOURCES (its folder's row, as :go).
  var found = -1
  for index, row in nav:
    if row.kind == nkFeed and row.url == url: found = index
  goTo(found, title)

proc staleCmd*(args: seq[string]) =
  ## :stale [days]: the feeds without a story for that many days (90), stalest first, in the picker; Enter goes there.
  var days = 90
  if args.len > 0:
    try: days = max(1, parseInt(args[0]))
    except ValueError:
      statusMessage = "usage: :stale [days]"
      return
  let now = nowUnix()
  picker.setLen(0)
  for feed in database.staleFeeds(now - days.int64 * 86400):
    picker.add FoundFeed(title: feed.title, url: feed.url, kind: (if feed.newest == 0: "none" else: ageStr(now - feed.newest)))
  if picker.len == 0:
    statusMessage = "every feed has a story from the last " & $days & " days"
    return
  pickerSel = 0
  pickerGo = true
  pickerSite = $picker.len & (if picker.len == 1: " feed" else: " feeds") & " without a story for " & $days & (if days == 1: " day" else: " days")

proc siteOf*(args: seq[string]): string =
  ## :site's address: the website of the named feed, else of the selected SOURCES feed, else of the selected story's feed.
  var feedId = 0'i64
  if args.len > 0:
    for feed in feedList:
      if cmpIgnoreCase(feed.title, args.join(" ")) == 0: feedId = feed.id
    if feedId == 0: return ""
  elif nav[selectedNavIndex].kind == nkFeed: feedId = nav[selectedNavIndex].id
  elif selectedStoryIndex < view.len: feedId = view[selectedStoryIndex].feedId
  if feedId != 0: result = database.feedStats(feedId, nowUnix()).site

proc siteCmd(args: seq[string]) =
  let site = siteOf(args)
  if site.len == 0:
    statusMessage = if args.len > 0: "no feed named " & args.join(" ") else: "select a feed or a story first"
  else:
    openUrl(site)
    statusMessage = "opened " & site

proc muteCmd*(args: seq[string]) =
  ## :mute <word> hides the headlines holding it (and marks them read; starred and read-later ones stay);
  ## :mute alone lists the words.
  let word = args.join(" ").strip()
  if word.len == 0:
    statusMessage = if muted.len == 0: "nothing muted   (:mute <word>)" else: "muted: " & muted.join(", ") & "   (:unmute <word>)"
    return
  if not muted.anyIt(cmpIgnoreCase(it, word) == 0):
    muted.add word
    savePrefs()
  let count = database.markMutedRead([word])
  reloadCounts()
  viewKey = ""   # a new view: the unread-only list must not keep the rows just marked read
  rebuildView()
  statusMessage = "muted " & word & ": " & $count & " unread headlines marked read and hidden"

proc unmuteCmd*(args: seq[string]) =
  ## :unmute <word>: its headlines show again (they stay read).
  let word = args.join(" ").strip()
  let before = muted.len
  muted.keepItIf(cmpIgnoreCase(it, word) != 0)
  if muted.len == before:
    statusMessage = if muted.len == 0: "nothing muted" else: "not muted: " & word & "   (muted: " & muted.join(", ") & ")"
    return
  savePrefs()
  viewKey = ""
  rebuildView()
  statusMessage = "unmuted " & word & " (its headlines stay read)"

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

proc setLayout*(index: int) =
  density = index
  applyFont()
  savePrefs()
  statusMessage = "layout " & Densities[density] & "  (F9 = " & Densities[(density + 1) mod Densities.len] & ", :layout " & Densities.join("|") & ")"

proc runCmd*(line: string)

proc settingsCmd(args: seq[string]) =
  ## :settings opens the window; :settings <name> [value] sets one simple setting, without a value it shows it.
  if args.len == 0:
    openSettings()
    return
  let name = args[0].toLowerAscii
  let value = args[1 .. ^1].join(" ")
  template switch(variable: bool, apply: untyped) =
    let wanted = onOff(value)
    if wanted < 0: statusMessage = name & ": " & (if variable: "on" else: "off") & "  (:settings " & name & " on|off)"
    else:
      variable = wanted == 1
      apply
      savePrefs()
      statusMessage = name & " " & (if variable: "on" else: "off")
  template number(variable: int, allowed: Slice[int], apply: untyped) =
    let wanted = try: parseInt(value) except ValueError: -1
    if value.len == 0: statusMessage = name & ": " & $variable & "  (:settings " & name & " " & $allowed.a & "-" & $allowed.b & ")"
    elif wanted notin allowed: statusMessage = name & ": a number " & $allowed.a & "-" & $allowed.b
    else:
      variable = wanted
      apply
      savePrefs()
      statusMessage = name & " " & $variable
  case name
  of "errors": switch(showErrors, reloadCounts())
  of "wrap": switch(wrapHeadlines, (discard))
  of "bars": switch(feedBars, (discard))
  of "markabove": switch(markAboveRead, (discard))
  of "rank": switch(rankFeeds, (rankSnap.clear(); reloadCounts()))
  of "featured": number(featuredCount, FeaturedCounts, (rankSnap.clear(); reloadCounts()))
  of "navcols": number(navCols, NavCols, (discard))
  of "readpct": number(readPct, ReadPcts, (discard))
  of "workers": number(fetchWorkers, FetchWorkers, (discard))   # from the next refresh on
  of "blindsearch":
    let wanted = value.toLowerAscii
    if wanted in BlindSearches:
      blindSearch = wanted
      savePrefs()
      statusMessage = "blindsearch " & blindSearch
    else: statusMessage = "blindsearch: " & blindSearch & "  (:settings blindsearch " & BlindSearches.join("|") & ")"
  of "images":
    if onOff(value) < 0: statusMessage = "images: " & (if imagesAll: "on" else: "off") & "  (:settings images on|off)"
    else: setPicturesAll(onOff(value) == 1)
  of "mouse":
    if onOff(value) < 0: statusMessage = "mouse: " & (if mouseMode: "on" else: "off") & "  (:settings mouse on|off)"
    else: setMouseMode(onOff(value) == 1)
  of "font", "theme", "layout": runCmd(name & " " & value)   # as :font, :theme, :layout
  of "view": runCmd("view default " & value)
  else: statusMessage = "unknown setting: " & args[0] & "  (" & SettingsKeys.join(" ") & ")"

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
  of "export": exportCmd(args)
  of "go": goCmd(args)
  of "log": openLogWindow()
  of "site": siteCmd(args)
  of "stale": staleCmd(args)
  of "mute": muteCmd(args)
  of "unmute": unmuteCmd(args)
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
  of "settings": settingsCmd(args)
  of "help": (helpAbout = false; showHelp = true)
  of "about": (helpAbout = true; showHelp = true)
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
  of "layout":
    let wanted = if args.len > 0: Densities.find(args[0].toLowerAscii) else: -1
    if wanted >= 0: setLayout(wanted)
    else: statusMessage = "layout: " & Densities[density] & "  (:layout " & Densities.join("|") & ")"
  of "r":
    markFeedRead()
    dropHidden()
  else:
    # :7r = the key `7R`: older than 7 days read; unlike the key, the read headlines leave the list at once
    if name.len > 1 and name[^1] == 'r' and name[0 ..< ^1].allCharsInSet(Digits):
      markFeedRead(try: parseInt(name[0 ..< ^1]) except ValueError: 0)
      dropHidden()
    else: statusMessage = "unknown command: " & name
