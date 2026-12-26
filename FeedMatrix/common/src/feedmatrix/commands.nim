## The `:` commands.
import std/[strutils, times, tables, sets, sequtils]
import feedcore/feedrules
import feedseeker
import feedlink
import store/store, queries/queries, opml/opml
from fulltext import forgetText
import reader2/daemonfeed
from reader2/settings import Themes, Densities, NavCols, ReadPcts, BlindSearches
from prefs import FetchWorkers
import gfx
import win, cmdline, feedmenu
from logwin import openLogWindow
from theme import AutoTheme
import state, model, fetching, undo, pictures, language
import gettext_i18n
from std/unicode import nil

useDomain "feedmatrix"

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
  pushUndo(UndoEntry(kind: ukAddFeed, id: feedId, text: rows[0].url, label: tr("added feed $1", [rows[0].name])))
  reloadCounts()
  writeFeedsFile()
  linkAddFeed(rows[0].url, name)
  if linkBuiltinActive(): startRefreshNow()
  statusMessage = tr("feed added: $1", [rows[0].name])

proc addFeedCmd*(args: seq[string]) =
  ## A feed address is added as it is; for a web page the site's feeds are looked for in the background (collectSeek).
  if args.len == 0:
    statusMessage = tr("usage: :add <url|website> [folder]")
    return
  let rows = cleanFeedRows(@[FeedRow(url: normalizeSite(args[0]), enabled: true)])
  if rows.len == 0:
    statusMessage = tr("not a valid http(s) address")
    return
  let already = subscribed(rows[0].url)
  if already.len > 0:
    statusMessage = tr("already subscribed: $1", [already])
    return
  seekFolder = if args.len > 1: args[1 .. ^1].join(" ") else: ""
  seekInto = selectedFolder()
  let mode = if blindSearch == "fast": smFast elif blindSearch == "full": smFull else: smStandard
  if not startSeek(rows[0].url, SeekOptions(userAgent: "feedmatrix/0.1", blind: blindSearch != "off", mode: mode), wakeContext, int(hwnd)):
    statusMessage = tr("still looking for feeds on the last site")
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
  statusMessage = tr("feed address replaced: $1 now reads $2", [title, newUrl])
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
    else: showNotice(hwnd, tr("Find feed"), statusMessage)   # refused at once (bad address, a search still running)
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
    pickerFill = ""   # replaces a name choice or feed menu that was open
    pickerMenu.setLen(0)
    pickerSel = 0
    pickerSite = found.site
    statusMessage = trn("$1 feed on $2", "$1 feeds on $2", fresh.len, fresh.len, found.site)
  elif found.feeds.len > 0: statusMessage = tr("the feeds of $1 are already in the list", [found.site])
  elif found.error.len > 0: statusMessage = found.site & ": " & found.error
  elif found.challenged: statusMessage = tr("no feed found on $1 (its bot protection got in the way)", [found.site])
  else: statusMessage = tr("no feed found on $1", [found.site])
  if fresh.len == 0: seekReplace = ""
  when defined(windows):
    if seekFromStats and fresh.len <= 1:   # with the picker open the notice would take its keys: pickerChoose shows it
      seekFromStats = false
      showNotice(hwnd, tr("Find feed"), statusMessage)

proc pickerMove*(delta: int) = pickerSel = clamp(pickerSel + delta, 0, picker.high)

proc pickerClose*() =
  picker.setLen(0)
  pickerSel = 0
  pickerGo = false
  if pickerMenu.len > 0:   # a search started by :add may still be running: its state stays
    pickerMenu.setLen(0)
    return
  if pickerFill.len > 0:   # Esc on a name choice: back to the command line as it was
    pickerFill = ""
    return
  seekReplace = ""   # Esc: nothing chosen, nothing replaced
  when defined(windows):
    if seekFromStats: seekFromStats = false   # Esc: nothing chosen, no notice

proc openNamePicker*(line: string): bool =
  ## Tab: the typed feed / folder name fits several, so they are offered in the picker; false if it fits one or none.
  let line = if parseCommand(line) == ("language", newSeq[string]()): "language " else: line   # Tab right after the whole name lists them too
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
  if pickerMenu.len > 0:
    let action = pickerMenu[pickerSel]
    pickerClose()
    invalidate()   # before the action: a dialog it opens may block
    action()
    return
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
      if fromStats: showNotice(hwnd, tr("Find feed"), statusMessage)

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
  let (starredKept, laterKept) = ($statement.colInt(0), $statement.colInt(1))
  if starredKept != "0" and laterKept != "0": result = tr(" ($1 starred, $2 read later)", [starredKept, laterKept])
  elif starredKept != "0": result = tr(" ($1 starred)", [starredKept])
  elif laterKept != "0": result = tr(" ($1 read later)", [laterKept])

proc deleteCmd*(name = "") =
  ## Asks first; `y` deletes (confirmDelete), any other key keeps it. `name`: that feed instead of the selected row.
  if name.len > 0:
    var found = false
    for index, navRow in nav:
      if navRow.kind == nkFeed and cmpIgnoreCase(navRow.label, name) == 0: selectedNavIndex = index; found = true
    if not found:
      statusMessage = tr("no feed named $1", [name])
      return
  let row = nav[selectedNavIndex]
  case row.kind
  of nkFeed:
    let count = storyCount(row.id)
    # translators: $3 is empty or a note like " (2 starred)"; the text up to the "?" is also asked in a box
    statusMessage = trn("delete feed $1 and its $2 story$3?  y = delete, any other key = keep", "delete feed $1 and its $2 stories$3?  y = delete, any other key = keep",
                        count, row.label, count, keptNote(row.id))
  of nkFolder:
    statusMessage = tr("delete folder $1 (its feeds stay, at the top level)?  y = delete, any other key = keep", [row.label])
  else:
    statusMessage = tr("select a feed or a folder in SOURCES first")
    return
  deleting = row

proc sameGroup(navRow, row: NavRow): bool =
  ## Both feeds stand under the same row of SOURCES (folder, ⚠ ERRORS, featured).
  navRow.kind == nkFeed and navRow.inErrors == row.inErrors and navRow.inFeatured == row.inFeatured and
    (row.inErrors or row.inFeatured or navRow.folderId == row.folderId)

proc isHeaderOf(navRow, row: NavRow): bool =
  if row.inErrors: navRow.kind == nkErrors
  elif row.inFeatured: navRow.kind == nkFeatured
  else: navRow.kind == nkFolder and navRow.id == row.folderId

proc selectNear(row: NavRow, at: int) =
  ## Selects what stands where the deleted feed `row` was (index `at`).
  if at < nav.len and nav[at].sameGroup(row): selectedNavIndex = at   # the next feed of the group moved up into the row
  else:
    for index in countdown(min(at, nav.len) - 1, 0):   # else the one before it, else the group's own row
      if nav[index].sameGroup(row) or nav[index].isHeaderOf(row):
        selectedNavIndex = index
        break
  ensureNavVisible()

proc confirmDelete*(yes: bool) =
  let row = deleting
  deleting = NavRow()
  if not yes:
    statusMessage = tr("nothing deleted")
    return
  var at = -1   # where the deleted feed's row was: the selection stays in its group (folder or ⚠ ERRORS)
  case row.kind
  of nkFeed:
    for index, navRow in nav:
      if navRow.kind == nkFeed and navRow.id == row.id and navRow.inErrors == row.inErrors and navRow.inFeatured == row.inFeatured: at = index
    recordFeedDelete(row.id, row.url, tr("deleted feed $1", [row.label]))
    database.exec("DELETE FROM feed WHERE id = " & $row.id)   # its stories go with it (as the settings window does)
    linkRemoveFeed(row.url)
    statusMessage = tr("deleted feed $1", [row.label])
  of nkFolder:
    recordFolderDelete(row.id, tr("deleted folder $1", [row.label]))
    database.deleteFolder(row.id)
    statusMessage = tr("deleted folder $1 (its feeds stay, at the top level)", [row.label])
  else: return
  selectedNavIndex = 0
  reloadCounts()
  if at >= 0: selectNear(row, at)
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
    statusMessage = tr("nothing to undo")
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
    statusMessage = tr("cannot undo ($1): $2", [entry.label, problem])
    return
  statusMessage = tr("undone: $1", [entry.label])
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

proc goTo(found: int, name: string) =
  ## Selects SOURCES row `found` (-1: not listed, `name` says which) with the focus on its headlines, as Enter there.
  if found < 0:
    statusMessage = tr("$1 is not listed (folder closed or nothing unread: z / e)", [name])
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

proc isCategory(index: int, name: string): bool =
  ## `name` is Categories[index], in English or the program's language; case ignored, also of letters like Ä.
  let typed = unicode.toLower(name)
  typed in [unicode.toLower(Categories[index]), unicode.toLower(categoryNames()[index])]

proc goCmd*(args: seq[string]) =
  ## :go <name>: the feed, folder or category (ALL, STARRED, READ LATER, FEATURED, ERRORS) of that name in SOURCES
  ## (case ignored); a feed also listed under ★ FEATURED / ⚠ ERRORS is taken in its folder (the tree comes last in nav).
  let name = args.join(" ")
  if name.len == 0:
    statusMessage = tr("usage: :go <feed, folder or category>")
    return
  var found = -1
  for index, row in nav:
    if row.kind in {nkFeed, nkFolder}:
      if cmpIgnoreCase(row.label, name) == 0: found = index
    elif isCategory(ord(row.kind), name) and found < 0: found = index   # a feed of that name wins
  if found < 0 and not (feedTitles.anyIt(cmpIgnoreCase(it, name) == 0) or folderNames.anyIt(cmpIgnoreCase(it, name) == 0) or
                        toSeq(0 .. Categories.high).anyIt(isCategory(it, name))):
    statusMessage = tr("no feed, folder or category named $1", [name])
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
      statusMessage = tr("usage: :stale [days]")
      return
  let now = nowUnix()
  picker.setLen(0)
  for feed in database.staleFeeds(now - days.int64 * 86400):
    picker.add FoundFeed(title: feed.title, url: feed.url, kind: (if feed.newest == 0: tr("none") else: ageStr(now - feed.newest)))
  if picker.len == 0:
    statusMessage = trn("every feed has a story from the last $1 day", "every feed has a story from the last $1 days", days, days)
    return
  pickerSel = 0
  pickerGo = true
  pickerSite = trn("$1 feed without a story for $2", "$1 feeds without a story for $2", picker.len, picker.len, trn("$1 day", "$1 days", days, days))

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
    statusMessage = if args.len > 0: tr("no feed named $1", [args.join(" ")]) else: tr("select a feed or a story first")
  else:
    openUrl(site)
    statusMessage = tr("opened $1", [site])

proc muteCmd*(args: seq[string]) =
  ## :mute <word> hides the headlines holding it (and marks them read; starred and read-later ones stay);
  ## :mute alone lists the words.
  let word = args.join(" ").strip()
  if word.len == 0:
    statusMessage = if muted.len == 0: tr("nothing muted   (:mute <word>)") else: tr("muted: $1   (:unmute <word>)", [muted.join(", ")])
    return
  if not muted.anyIt(cmpIgnoreCase(it, word) == 0):
    muted.add word
    savePrefs()
  let count = database.markMutedRead([word])
  reloadCounts()
  viewKey = ""   # a new view: the unread-only list must not keep the rows just marked read
  rebuildView()
  statusMessage = trn("muted $1: $2 unread headline marked read and hidden", "muted $1: $2 unread headlines marked read and hidden", count, word, count)

proc unmuteCmd*(args: seq[string]) =
  ## :unmute <word>: its headlines show again (they stay read).
  let word = args.join(" ").strip()
  let before = muted.len
  muted.keepItIf(cmpIgnoreCase(it, word) != 0)
  if muted.len == before:
    statusMessage = if muted.len == 0: tr("nothing muted") else: tr("not muted: $1   (muted: $2)", [word, muted.join(", ")])
    return
  savePrefs()
  viewKey = ""
  rebuildView()
  statusMessage = tr("unmuted $1 (its headlines stay read)", [word])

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
  statusMessage = tr("font: $1", [gfxName() & " " & $fontPt]) & (if words.len > 0 and gfxName() != fontName: tr("  ($1 not found)", [fontName]) else: "")

proc renameFeed*(feedId: int64, newTitle: string) =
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
        statusMessage = tr("renamed $1 to $2", [oldTitle, args[split .. ^1].join(" ")])
        return
  if args.len == 0: statusMessage = tr("usage: :ren [<old name>] <new name>")
  elif current.kind != nkFeed: statusMessage = tr("select a feed, or name it: :ren <old name> <new name>")
  else:
    renameFeed(current.id, args.join(" "))
    statusMessage = tr("renamed $1 to $2", [current.label, args.join(" ")])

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
          pushUndo(UndoEntry(kind: ukMove, id: feedId, folder: oldFolder, label: tr("moved $1 to $2", [title, folderName])))
          let update = database.prepare("UPDATE feed SET folder_id = ?2 WHERE id = ?1")
          update.bindInt(1, feedId); update.bindInt(2, folder); discard update.step(); update.finalize()
        reloadCounts()
        rebuildView(0)
        writeFeedsFile()
        statusMessage = tr("moved $1 to $2", [title, folderName])
        return
  statusMessage = if args.len < 2: tr("usage: :mv <feed> <folder>") else: tr("no feed named $1", [args[0 ..< ^1].join(" ")])

proc statsCmd(args: seq[string]) =
  ## :stats opens the statistics window of the selected feed, :stats <name> of the feed with that name.
  var row = nav[selectedNavIndex]
  if args.len > 0:
    row = NavRow()
    for navRow in nav:
      if navRow.kind == nkFeed and cmpIgnoreCase(navRow.label, args.join(" ")) == 0: row = navRow
  if row.kind != nkFeed: statusMessage = (if args.len > 0: tr("no feed named $1", [args.join(" ")]) else: tr("select a feed first"))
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
  statusMessage = (if on: tr("pictures on for $1", [title]) else: tr("pictures off for $1", [title])) &
                  (if imagesAll: tr("  (all feeds show pictures now: :images all off)") else: "")

proc togglePictures*() =
  let feedId = picturesFeed()
  if feedId == 0: statusMessage = tr("select a feed or a story first")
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
  statusMessage = tr("view $1 for $2", [$readView, title])

proc setViewCmd*(readView: ReadView) =
  ## The view of the feed `i` would switch (picturesFeed).
  let feedId = picturesFeed()
  if feedId == 0: statusMessage = tr("select a feed or a story first")
  else: setView(feedId, readView)

proc cycleView*() =
  ## `v`: Auto -> Feed -> Text -> Story -> Auto for the feed.
  let feedId = picturesFeed()
  if feedId == 0: statusMessage = tr("select a feed or a story first")
  else: setView(feedId, if viewOf(feedId) == rvStory: rvAuto else: succ(viewOf(feedId)))

proc setPicturesAll*(on: bool) =
  ## Pictures for every feed, over the setting per feed, which stays: off again, the feeds switched on before keep theirs.
  imagesAll = on
  savePrefs()
  readFor = 0
  var own = 0
  for feed in feedList:
    if feed.images: inc own
  statusMessage = if on: tr("pictures on for all feeds")
                  else: trn("pictures for all feeds off ($1 feed keeps its own)", "pictures for all feeds off ($1 feeds keep theirs)", own, own)

proc setMouseMode*(on: bool) =
  mouseMode = on
  hoverButton = -1
  savePrefs()
  statusMessage = if on: tr("mouse mode: buttons above and below  (F11 = keyboard mode)") else: tr("keyboard mode  (F11 = mouse mode)")

proc setLayout*(index: int) =
  density = index
  applyFont()
  savePrefs()
  statusMessage = "layout " & Densities[density] & "  (F9 = " & Densities[(density + 1) mod Densities.len] & ", :layout " & Densities.join("|") & ")"

proc runCmd*(line: string)

proc switchSetting(name, value: string): bool =
  ## :settings <name> on|off, without a value it shows it; false: `name` is no switch.
  template switch(variable: bool, apply: untyped) =
    let wanted = onOff(value)
    if wanted < 0: statusMessage = name & ": " & (if variable: "on" else: "off") & "  (:settings " & name & " on|off)"
    else:
      variable = wanted == 1
      apply
      savePrefs()
      statusMessage = name & " " & (if variable: "on" else: "off")
  case name
  of "errors": switch(showErrors, reloadCounts())
  of "wrap": switch(wrapHeadlines, (discard))
  of "bars": switch(feedBars, (discard))
  of "markabove": switch(markAboveRead, (discard))
  of "rank": switch(rankFeeds, (rankSnap.clear(); reloadCounts()))
  of "images":
    if onOff(value) < 0: statusMessage = "images: " & (if imagesAll: "on" else: "off") & "  (:settings images on|off)"
    else: setPicturesAll(onOff(value) == 1)
  of "mouse":
    if onOff(value) < 0: statusMessage = "mouse: " & (if mouseMode: "on" else: "off") & "  (:settings mouse on|off)"
    else: setMouseMode(onOff(value) == 1)
  else: return false
  true

proc numberSetting(name, value: string): bool =
  ## :settings <name> <number>, without a value it shows it; false: `name` is no number.
  template number(variable: int, allowed: Slice[int], apply: untyped) =
    let wanted = try: parseInt(value) except ValueError: -1
    if value.len == 0: statusMessage = name & ": " & $variable & "  (:settings " & name & " " & $allowed.a & "-" & $allowed.b & ")"
    elif wanted notin allowed: statusMessage = tr("$1: a number $2-$3", [name, $allowed.a, $allowed.b])
    else:
      variable = wanted
      apply
      savePrefs()
      statusMessage = name & " " & $variable
  case name
  of "featured": number(featuredCount, FeaturedCounts, (rankSnap.clear(); reloadCounts()))
  of "navcols": number(navCols, NavCols, (discard))
  of "readpct": number(readPct, ReadPcts, (discard))
  of "workers": number(fetchWorkers, FetchWorkers, (discard))   # from the next refresh on
  else: return false
  true

proc settingsCmd(args: seq[string]) =
  ## :settings opens the window; :settings <name> [value] sets one simple setting, without a value it shows it.
  if args.len == 0:
    openSettings()
    return
  let name = args[0].toLowerAscii
  let value = args[1 .. ^1].join(" ")
  if switchSetting(name, value) or numberSetting(name, value): return
  case name
  of "blindsearch":
    let wanted = value.toLowerAscii
    if wanted in BlindSearches:
      blindSearch = wanted
      savePrefs()
      statusMessage = "blindsearch " & blindSearch
    else: statusMessage = "blindsearch: " & blindSearch & "  (:settings blindsearch " & BlindSearches.join("|") & ")"
  of "language":
    let choices = languageChoices()
    let at = choices.mapIt(it.toLowerAscii).find(value.toLowerAscii)
    if at >= 0:
      setLanguage(choices[at])
      savePrefs()
      statusMessage = "language " & languageName
    else: statusMessage = "language: " & languageName & "  (:language " & choices.join("|") & ")"
  of "font", "theme", "layout": runCmd(name & " " & value)   # as :font, :theme, :layout
  of "view": runCmd("view default " & value)
  else: statusMessage = tr("unknown setting: $1", [args[0]]) & "  (" & SettingsKeys.join(" ") & ")"

proc folderCmd(args: seq[string]) =
  if args.len == 0: statusMessage = tr("usage: :folder <name>")
  else:
    let folderId = database.addFolder(args.join(" "), selectedFolder())
    pushUndo(UndoEntry(kind: ukAddFolder, id: folderId, label: tr("added folder $1", [args.join(" ")])))
    reloadCounts()
    writeFeedsFile()
    statusMessage = tr("folder added: $1", [args.join(" ")])

proc defaultViewCmd(wanted: ReadView) =
  ## :view default <view>; rvDefault: only shows the current one.
  if wanted == rvDefault:
    statusMessage = tr("default view: $1", [$defaultView]) & "  (:view default auto|feed|text|story)"
    return
  defaultView = wanted
  savePrefs()
  readFor = 0
  statusMessage = tr("default view $1", [$defaultView])

proc viewCmd(args: seq[string]) =
  let isDefault = args.len > 0 and args[0].toLowerAscii == "default"
  let rest = if isDefault: args[1 .. ^1] else: args
  let wanted = if rest.len > 0: parseEnum[ReadView](rest[0].toLowerAscii, rvDefault) else: rvDefault
  if rest.len > 0 and wanted == rvDefault:
    statusMessage = tr("unknown view: $1", [rest[0]]) & "  (auto | feed | text | story)"
  elif isDefault: defaultViewCmd(wanted)
  elif rest.len == 0:
    let feedId = picturesFeed()
    statusMessage = (if feedId == 0: tr("default view: $1", [$defaultView]) else: tr("view: $1", [$viewOf(feedId)])) &
                    "  (:view auto|feed|text|story, :view default <view>)"
  else: setViewCmd(wanted)

proc reloadPageCmd() =
  ## Developer command, not in the help: forget the selected story's cached page, it is loaded again.
  if selectedStoryIndex notin 0 ..< view.len: statusMessage = tr("select a story first")
  elif viewOf(view[selectedStoryIndex].feedId) == rvFeed: statusMessage = tr("the feed's view is Feed: no page")
  else:
    let id = view[selectedStoryIndex].id
    database.forgetText(id)
    requested.excl id
    readFor = 0
    statusMessage = tr("reloading page")

proc themeCmd(args: seq[string]) =
  if args.len == 0: statusMessage = "theme: " & themeName & "  (:theme " & Themes.join(" | ") & " | " & AutoTheme & ")"
  elif setTheme(args[0]):
    savePrefs()
    statusMessage = "theme " & themeName
  else: statusMessage = tr("unknown theme: $1", [args[0]]) & "  (" & Themes.join(" | ") & " | " & AutoTheme & ")"

proc imagesCmd(args: seq[string]) =
  let all = args.len > 0 and args[0].toLowerAscii == "all"
  let rest = if all: args[1 .. ^1] else: args
  let switchValue = if rest.len > 0: onOff(rest[0]) else: -1
  if all: setPicturesAll(if switchValue < 0: not imagesAll else: switchValue == 1)
  elif switchValue < 0: togglePictures()
  elif picturesFeed() == 0: statusMessage = tr("select a feed or a story first")
  else: setPictures(picturesFeed(), switchValue == 1)

proc mouseCmd(args: seq[string]) =
  let switchValue = if args.len > 0: onOff(args[0]) else: -1
  setMouseMode(if switchValue < 0: not mouseMode else: switchValue == 1)

proc layoutCmd(args: seq[string]) =
  let wanted = if args.len > 0: Densities.find(args[0].toLowerAscii) else: -1
  if wanted >= 0: setLayout(wanted)
  else: statusMessage = "layout: " & Densities[density] & "  (:layout " & Densities.join("|") & ")"

proc showHelpBox(about: bool) =
  helpAbout = about
  showHelp = true

type CommandProc = proc (args: seq[string]) {.nimcall.}

let commandProcs: Table[string, CommandProc] = {
  "q": CommandProc(proc (_: seq[string]) = quitApp()),
  "quit": CommandProc(proc (_: seq[string]) = quitApp()),
  "add": CommandProc(addFeedCmd),
  "del": CommandProc(proc (args: seq[string]) = deleteCmd(args.join(" "))),
  "ren": CommandProc(renCmd),
  "mv": CommandProc(mvCmd),
  "stats": CommandProc(statsCmd),
  "folder": CommandProc(folderCmd),
  "import": CommandProc(importCmd),
  "export": CommandProc(exportCmd),
  "go": CommandProc(goCmd),
  "log": CommandProc(proc (_: seq[string]) = openLogWindow()),
  "site": CommandProc(siteCmd),
  "stale": CommandProc(staleCmd),
  "mute": CommandProc(muteCmd),
  "unmute": CommandProc(unmuteCmd),
  "font": CommandProc(fontCmd),
  "view": CommandProc(viewCmd),
  "reload": CommandProc(proc (_: seq[string]) = reloadPageCmd()),
  "theme": CommandProc(themeCmd),
  "read": CommandProc(proc (_: seq[string]) = markViewRead()),
  "refresh": CommandProc(proc (_: seq[string]) = refreshNow()),
  "settings": CommandProc(settingsCmd),
  "language": CommandProc(proc (args: seq[string]) = settingsCmd(@["language"] & args)),
  "help": CommandProc(proc (_: seq[string]) = showHelpBox(about = false)),
  "about": CommandProc(proc (_: seq[string]) = showHelpBox(about = true)),
  "images": CommandProc(imagesCmd),
  "mouse": CommandProc(mouseCmd),
  "layout": CommandProc(layoutCmd),
  "r": CommandProc(proc (_: seq[string]) =
    markFeedRead()
    dropHidden())}.toTable

proc runCmd*(line: string) =
  let (name, args) = parseCommand(line)
  if name.len == 0: return
  if name in commandProcs: commandProcs[name](args)
  else:
    # :7r = the key `7R`: older than 7 days read; unlike the key, the read headlines leave the list at once
    if name.len > 1 and name[^1] == 'r' and name[0 ..< ^1].allCharsInSet(Digits):
      markFeedRead(try: parseInt(name[0 ..< ^1]) except ValueError: 0)
      dropHidden()
    else: statusMessage = tr("unknown command: $1", [name])
