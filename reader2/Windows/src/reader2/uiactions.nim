## What the user does in the main window: keys, picking a source, the right-click menu of SOURCES.
import std/[times, strutils]
import glassui/[glassdialog, imguilite]
import feedcore/[fetcher, feedrules]
import store/store, queries/queries, grid
import askdlg, settings, feedlink, uistate, uimodel, uilink

proc pickSource*(r: Reader, row: TreeRow) =
  r.feedId = if row.isFolder: 0 else: row.id
  r.folderId = if row.isFolder: row.id else: 0
  r.cellHour = 0; r.search = toBuffer("", 256); r.sel = -1; r.reading = false
  r.reload()

proc stepFeed*(r: Reader, delta: int) =
  var at = -1
  for i, row in r.tree:
    if (row.isFolder and row.id == r.folderId) or (not row.isFolder and row.id == r.feedId and r.folderId == 0): at = i
  let next = at + delta
  if next < 0 or r.tree.len == 0: r.feedId = 0; r.folderId = 0; r.cellHour = 0; r.reload()   # above the first: all feeds
  elif next < r.tree.len: r.pickSource(r.tree[next])

proc moveKey(r: Reader, c: auto, pageH: float32) =
  case c
  of 'j': r.select(if r.sel < 0: 0 else: min(r.sel + 1, r.shown.high))
  of 'k': r.select(max(r.sel - 1, 0))
  of 'J': r.stepFeed(1)
  of 'K': r.stepFeed(-1)
  of ' ': r.pageScroll = pageH - 3 * rowH()
  of 'b': r.pageScroll = -(pageH - 3 * rowH())
  of '\r':   # layout Titelliste: open the selected story in place of the list
    if r.look.layout == lyTitles and r.sel >= 0: r.reading = true
  of '\b': r.reading = false   # ... and back to the list
  else: discard

proc storyKey(r: Reader, c: auto) =
  case c
  of 'o': openInBrowser(r.body.url)
  of 'm':
    if r.sel >= 0:
      r.shown[r.sel].read = not r.shown[r.sel].read
      r.db.setRead(r.shown[r.sel].id, r.shown[r.sel].read); r.reloadCounts()
  of 's':
    if r.sel >= 0:
      r.db.toggleStar(r.shown[r.sel].id); r.shown[r.sel].starred = not r.shown[r.sel].starred
  else: discard

proc viewKey(r: Reader, c: auto) =
  case c
  of 'u': r.unreadOnly = not r.unreadOnly; r.cellHour = 0; r.reload()
  of 'r':
    if linkBuiltinActive(): r.startRefreshNow() else: linkRefresh()
  of '/': r.focusSearch = true
  of ',': r.openSettings()
  of 'g':
    r.gridView = not r.gridView
    if r.gridView: r.heat = r.db.heat(getTime().toUnix())
  else: discard

proc handleKeys*(r: Reader, pageH: float32) =
  for c in typedKeys():
    r.moveKey(c, pageH)
    r.storyKey(c)
    r.viewKey(c)

proc addFeedTo*(r: Reader, folder: int64, url: string): string =
  ## The context menu's "Add feed": checked first (blocks up to 10 s), then stored, handed to the daemon and fetched.
  let rows = cleanFeedRows(@[FeedRow(url: url, enabled: true)])
  if rows.len == 0: return "Not a valid http(s) address."
  for f in r.feeds:
    if f.url == rows[0].url: return "This feed is already in the list."
  let outcome = checkFeed(rows[0].url, 10, "reader2/0.1", "")
  let problem = feedCheckMessage(outcome.status)
  if problem.len > 0: return problem
  let title = strutils.splitWhitespace(outcome.title).join(" ")
  discard r.db.addFeed(rows[0].url, (if title.len > 0: title else: rows[0].name), folder)
  r.reloadCounts()
  linkAddFeed(rows[0].url, title)
  if linkBuiltinActive(): r.startRefreshNow()
  r.status = "Feed added: " & (if title.len > 0: title else: rows[0].name)
  ""

proc sourceMenu*(r: Reader) =
  ## Right click in SOURCES: add a feed or a folder where the click was (into a folder, next to a feed, or top level).
  ## A glass popup; the dialogs open after the frame, so the menu is gone before they block.
  if r.menuFolder >= 0:
    r.menuAt = r.menuFolder
    openPopup("##sourcemenu")
  if beginPopup("##sourcemenu"):
    let folder = r.menuAt
    if popupItem("Add feed …"):
      r.dialog.runAfterFrame(proc () =
        ask(r.dialog.hwnd, "Add feed", "Address of the RSS/Atom feed", "Checking feed …",
            proc (url: string): string = r.addFeedTo(folder, url)))
    if popupItem("Add folder …"):
      r.dialog.runAfterFrame(proc () =
        ask(r.dialog.hwnd, "Add folder", "Name of the new folder", "",
            proc (name: string): string =
              discard r.db.addFolder(name, folder); r.reloadCounts(); ""))
    endPopup()
