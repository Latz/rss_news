## The `:` commands.
import std/strutils
import feedcore/[fetcher, feedrules]
import feedseeker
import feedlink
import store, queries, opml
import ../../../../reader2/Windows/src/reader2/daemonfeed
from ../../../../reader2/Windows/src/reader2/settings import Themes
import ../../../../SignalGrid/Windows/src/gfx
import win, cmdline
import state, model, fetching

proc selectedFolder*(): int64 =
  ## Where :add and :folder put things: the selected folder, or the selected feed's folder.
  let row = nav[navSel]
  if row.kind in {nkFolder, nkFeed}: row.folderId else: 0

proc known(url: string): bool =
  let key = url.toLowerAscii().strip(chars = {'/'})
  for f in feedList:
    if f.url.toLowerAscii().strip(chars = {'/'}) == key: return true

proc addCheckedFeed*(url, title: string) =
  ## Subscribes a feed that was already found to be one, into :add's folder (by name, else the one selected then).
  var folder = seekInto
  if seekFolder.len > 0:
    folder = 0
    for f in folderList:
      if cmpIgnoreCase(f.name, seekFolder) == 0: folder = f.id
    if folder == 0: folder = db.addFolder(seekFolder)
  let name = title.splitWhitespace().join(" ")
  let rows = cleanFeedRows(@[FeedRow(url: url, name: name, enabled: true)])   # fills a missing name from the host
  if rows.len == 0: return
  discard db.addFeed(rows[0].url, rows[0].name, folder)
  reloadCounts()
  writeFeedsFile()
  linkAddFeed(rows[0].url, name)
  if linkBuiltinActive(): startRefreshNow()
  msg = "feed added: " & rows[0].name

proc addFeedCmd*(args: seq[string]) =
  ## A feed address is added as it is; for a web page the site's feeds are looked for in the background (collectSeek).
  if args.len == 0:
    msg = "usage: :add <url|website> [folder]"
    return
  let rows = cleanFeedRows(@[FeedRow(url: normalizeSite(args[0]), enabled: true)])
  if rows.len == 0:
    msg = "not a valid http(s) address"
    return
  if known(rows[0].url):
    msg = "already in the list"
    return
  seekFolder = if args.len > 1: args[1 .. ^1].join(" ") else: ""
  seekInto = selectedFolder()
  let mode = if blindSearch == "fast": smFast elif blindSearch == "full": smFull else: smStandard
  if not startSeek(rows[0].url, SeekOptions(userAgent: "reader/0.1", blind: blindSearch != "off", mode: mode), wakeContext, int(hwnd)):
    msg = "still looking for feeds on the last site"
    return
  seekSite = rows[0].url
  setTimer(SeekTimer, 100)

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
    addCheckedFeed(fresh[0].url, fresh[0].title)
  elif fresh.len > 1:
    picker = fresh
    pickerSel = 0
    pickerSite = found.site
    msg = $fresh.len & " feeds on " & found.site
  elif found.feeds.len > 0: msg = "the feeds of " & found.site & " are already in the list"
  elif found.error.len > 0: msg = found.site & ": " & found.error
  elif found.challenged: msg = "no feed found on " & found.site & " (its bot protection got in the way)"
  else: msg = "no feed found on " & found.site

proc pickerMove*(delta: int) = pickerSel = clamp(pickerSel + delta, 0, picker.high)

proc pickerClose*() =
  picker.setLen(0)
  pickerSel = 0

proc pickerChoose*() =
  if pickerSel in 0 ..< picker.len:
    let feed = picker[pickerSel]
    pickerClose()
    addCheckedFeed(feed.url, feed.title)

proc storyCount*(feedId: int64): int =
  let st = db.prepare("SELECT count(*) FROM story WHERE feed_id = ?1")
  defer: finalize(st)
  st.bindInt(1, feedId)
  if st.step(): result = int(st.colInt(0))

proc deleteCmd*() =
  ## Asks first; `y` deletes (confirmDelete), any other key keeps it.
  let row = nav[navSel]
  case row.kind
  of nkFeed:
    msg = "delete feed " & row.label & " and its " & $storyCount(row.id) & " stories?  y = delete, any other key = keep"
  of nkFolder:
    msg = "delete folder " & row.label & " (its feeds stay, at the top level)?  y = delete, any other key = keep"
  else:
    msg = "select a feed or a folder in SOURCES first"
    return
  deleting = row

proc confirmDelete*(yes: bool) =
  let row = deleting
  deleting = NavRow()
  if not yes:
    msg = "nothing deleted"
    return
  case row.kind
  of nkFeed:
    db.exec("DELETE FROM feed WHERE id = " & $row.id)   # its stories go with it (as the settings window does)
    linkRemoveFeed(row.url)
    msg = "deleted feed " & row.label
  of nkFolder:
    db.deleteFolder(row.id)
    msg = "deleted folder " & row.label & " (its feeds stay, at the top level)"
  else: return
  navSel = 0
  reloadCounts()
  rebuildView(0)
  writeFeedsFile()

proc importCmd*(args: seq[string]) =
  let path = args.join(" ").strip(chars = {'"', ' '})
  if path.len == 0:
    msg = "usage: :import <file.opml>"
    return
  try:
    let res = db.importOpml(readFile(path))
    msg = "imported " & $res.feeds & " feeds, " & $res.folders & " new folders, " & $res.skipped & " skipped"
  except CatchableError as e:
    msg = "import failed: " & e.msg
    return
  reloadCounts()
  rebuildView()
  writeFeedsFile()
  linkSetFeeds(db.toEntries())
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
  msg = "font: " & gfxName() & " " & $fontPt & (if words.len > 0 and gfxName() != fontName: "  (" & fontName & " not found)" else: "")

proc runCmd*(line: string) =
  let (name, args) = parseCommand(line)
  case name
  of "": discard
  of "q", "quit": quitApp()
  of "add": addFeedCmd(args)
  of "del": deleteCmd()
  of "folder":
    if args.len == 0: msg = "usage: :folder <name>"
    else:
      discard db.addFolder(args.join(" "), selectedFolder())
      reloadCounts()
      writeFeedsFile()
      msg = "folder added: " & args.join(" ")
  of "import": importCmd(args)
  of "font": fontCmd(args)
  of "fulltext":
    let v = if args.len > 0: onOff(args[0]) else: -1
    if v < 0: msg = "full text from the page: " & (if pageText: "on" else: "off") & "  (:fulltext on|off)"
    else:
      pageText = v == 1
      savePrefs()
      readFor = 0                      # shown again with the new rule
      msg = "full text from the page " & (if pageText: "on" else: "off")
  of "theme":
    if args.len == 0: msg = "theme: " & themeName & "  (:theme " & Themes.join(" | ") & ")"
    elif setTheme(args[0]):
      savePrefs()
      msg = "theme " & themeName
    else: msg = "unknown theme: " & args[0] & "  (" & Themes.join(" | ") & ")"
  of "read": markViewRead()
  of "refresh": refreshNow()
  of "settings": openSettings()
  of "help": showHelp = true
  of "r": markFeedRead()
  else:
    # :7r = the key `7r`: older than 7 days read
    if name.len > 1 and name[^1] == 'r' and name[0 ..< ^1].allCharsInSet(Digits):
      markFeedRead(try: parseInt(name[0 ..< ^1]) except ValueError: 0)
    else: msg = "unknown command: " & name
