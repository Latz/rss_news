## The `:` commands.
import std/strutils
import feedcore/[fetcher, feedrules]
import feedlink
import store, queries, opml
import ../../../../reader2/Windows/src/reader2/daemonfeed
import ../../../../SignalGrid/Windows/src/gfx
import win, cmdline
import state, model, fetching

proc selectedFolder*(): int64 =
  ## Where :add and :folder put things: the selected folder, or the selected feed's folder.
  let row = nav[navSel]
  if row.kind in {nkFolder, nkFeed}: row.folderId else: 0

proc addFeedCmd*(args: seq[string]) =
  if args.len == 0:
    msg = "usage: :add <url> [folder]"
    return
  let rows = cleanFeedRows(@[FeedRow(url: args[0], enabled: true)])
  if rows.len == 0:
    msg = "not a valid http(s) address"
    return
  for f in feedList:
    if f.url == rows[0].url:
      msg = "already in the list"
      return
  let outcome = checkFeed(rows[0].url, 10, "reader/0.1", "")   # blocks up to 10 s, like reader2's "Add feed"
  let problem = feedCheckMessage(outcome.status)
  if problem.len > 0:
    msg = problem
    return
  var folder = selectedFolder()
  if args.len > 1:
    let name = args[1 .. ^1].join(" ")
    folder = 0
    for f in folderList:
      if cmpIgnoreCase(f.name, name) == 0: folder = f.id
    if folder == 0: folder = db.addFolder(name)
  let title = outcome.title.splitWhitespace().join(" ")
  discard db.addFeed(rows[0].url, (if title.len > 0: title else: rows[0].name), folder)
  reloadCounts()
  writeFeedsFile()
  linkAddFeed(rows[0].url, title)
  if linkBuiltinActive(): startRefreshNow()
  msg = "feed added: " & (if title.len > 0: title else: rows[0].url)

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
  of "read": markViewRead()
  of "refresh": refreshNow()
  of "settings": openSettings()
  of "help": showHelp = true
  else: msg = "unknown command: " & name
