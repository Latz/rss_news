## The main window: a dense, keyboard-first layout in the style of SignalGrid on glassui.
## Top strip, SOURCES (folders and feeds), STORIES (one line each), READ (full text of the selected story),
## or instead of STORIES + READ the time grid (stories per feed and hour). All state is in `Reader` (uistate).
import std/[times, os]
import winim/lean
import glassui/[glassdialog, imguilite]
import store/store
import imageloader, settings, tray, feedlink
import uistate, uimodel, uilink, uiactions, uisources, uistories, uimagazine, uiread, uigrid, uiwindow

proc refreshIfDue(r: Reader) =
  if r.refreshing: r.collectRefresh()
  elif linkBuiltinActive() and epochTime() - r.lastRefresh > AutoRefreshSec: r.startRefreshNow(manual = false)

proc drawList(r: Reader, x, w, h: float32) =
  r.inColumn(colStories):
    if r.look.layout == lyMagazine: r.drawMagazine(x, w, h) else: r.drawStories(x, w, h)

proc drawContent(r: Reader, x, width, h: float32) =
  ## Right of SOURCES: the grid, the title list or the story in its place, or list and reading pane side by side.
  let rest = width - x - 14
  if r.gridView:
    r.inColumn(colStories): r.drawGrid(x, rest, h)
  elif r.look.layout != lyTitles:
    r.drawList(x, r.storiesW, h)
    let rx = x + r.storiesW + Gap
    r.inColumn(colReading): r.drawRead(rx, width - rx - 14, h)
  elif r.reading and r.sel >= 0:
    r.inColumn(colReading): r.drawRead(x, rest, h, back = true)
  else:
    r.inColumn(colStories): r.drawStories(x, rest, h)

proc drawSplitters(r: Reader, x, width, h: float32, twoColumns: bool) =
  ## Column borders, drawn last so they sit on top; each column keeps at least MinColumn.
  let rightOfSources = if twoColumns: r.storiesW + Gap + MinColumn else: MinColumn
  r.sourcesW = clamp(r.sourcesW + splitter("##split1", x - Gap, ColumnsY, Gap, h), MinColumn, width - 28 - Gap - rightOfSources)
  if twoColumns:
    r.storiesW = clamp(r.storiesW + splitter("##split2", x + r.storiesW, ColumnsY, Gap, h), MinColumn, width - x - 14 - Gap - MinColumn)

proc draw(r: Reader) =
  r.collectLink()
  r.refreshIfDue()
  r.collectTexts()
  r.collectImages()
  let (winW, winH) = r.dialog.size
  let width = winW.float32
  let h = winH.float32 - ColumnsY - px(32)
  r.handleKeys(h)
  r.drawTitleButtons()
  r.drawStrip()
  r.inColumn(colSources): r.drawSources(h)
  let x = 14 + r.sourcesW + Gap
  let twoColumns = not r.gridView and r.look.layout != lyTitles   # list | reading pane, with a border between
  r.drawContent(x, width, h)
  r.drawSplitters(x, width, h, twoColumns)
  cursor(18, winH.float32 - px(26)); help(if r.look.layout == lyTitles: KeyHelp & "  Enter open  Backspace list" else: KeyHelp)
  if r.layoutState() != r.savedLayout: r.saveLayout()   # a folder opened / closed or another source picked: kept at once

proc openMainWindow*(db: PDb, stateFile: string, onClosed: proc ()) =
  let r = Reader(db: db, stateFile: stateFile, search: toBuffer("", 256), sel: -1, status: "Ready")
  r.loadLayout()
  block validSelection:   # the source picked last time may be gone (deleted, or a folder removed)
    let table = if r.feedId != 0: "feed" elif r.folderId != 0: "folder" else: ""
    if table.len == 0: break validSelection
    let st = db.prepare("SELECT 1 FROM " & table & " WHERE id = ?1")
    defer: finalize(st)
    st.bindInt(1, if r.feedId != 0: r.feedId else: r.folderId)
    if not st.step(): (r.feedId = 0; r.folderId = 0)
  r.savedLayout = r.layoutState()
  r.daemon = loadDaemonSettings(stateFile.parentDir)
  r.look = loadLook(stateFile.parentDir)
  setImageCache(stateFile.parentDir / "images")
  r.reload()
  r.dialog = openGlassDialog(0, "reader2", r.winW, r.winH, 30, false, proc (d: GlassDialog) = r.draw(),
                             proc () = r.saveLayout(); removeTrayIcon(); stopLink(); onClosed())
  r.dialog.makeResizable(MinWidth, MinHeight)
  r.dialog.setTitleButtons(2)
  discard SetTimer(r.dialog.hwnd, ClockTimer, 30_000, redrawTick)   # clock, auto refresh and refresh progress
  # which way fetches is decided on the feedlink thread; its first event starts the own fetching when there is no daemon
  startLink(r.linkConfig())
