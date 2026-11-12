## PaperDesk's window on Wayland: the twin of ../../Windows/src/desk/window.nim (same view model, painter, actions and
## API) on a Qt window. Events from qtwin take the place of the Win32 messages; keys arrive as on Windows, the virtual
## key first, then the typed characters. Repaints only after input, a resize or new data.
import std/[strutils, unicode, json]
import gfxqt/[com, d2d, dwrite, theme]
import qtwin, qtfeeds, qttopic
import types, cells, windowing, topics
import db/paper_repo
import config
import host
import desk/[model, render, palette]

type
  DeskWindow* = ref object
    hwnd*: int
    canvas: Canvas
    dw: DWrite
    fonts: DeskFonts
    st*: DeskState
    sc*: Scene
    query*: PageQuery
    topicInfo: seq[tuple[name: string, fresh: int]]
    catInfo: seq[tuple[category: string, count: int]]
    status*: string
    title*: string
    # self test: native dialogs are answered instead of shown
    dry*: bool
    menuChoice*: int
    askAnswer*: bool
    clipLog*: seq[string]
    menuShown*: bool
    themeMode*: ThemeMode
    feedsOpened*: bool
    topicAsked*: tuple[topic: Topic, isNew: bool, count: int]

const
  TimerStatus = 7
  MinWidth = 1200
  MinHeight = 640
  CmOpen = 1
  CmFolder = 2
  CmDetails = 3
  CmSeen = 4
  CmCopyTitle = 5
  CmCopyId = 6
  CmSource = 7
  VkReturn = 0x0D
  VkEscape = 0x1B
  VkPrior = 0x21
  VkNext = 0x22
  VkEnd = 0x23
  VkHome = 0x24
  VkLeft = 0x25
  VkUp = 0x26
  VkRight = 0x27
  VkDown = 0x28
  VkDelete = 0x2E

func wDip(window: DeskWindow): float32 = window.canvas.widthDip
func hDip(window: DeskWindow): float32 = window.canvas.heightDip

proc invalidate*(window: DeskWindow) = invalidate(window.hwnd)

proc themeText(window: DeskWindow): string =
  "Darstellung: " & (case window.themeMode
                     of tmAuto: "Automatisch (" & (if paletteDark: "dunkel" else: "hell") & ")"
                     of tmLight: "Hell"
                     of tmDark: "Dunkel")

proc applyTheme*(window: DeskWindow, mode: ThemeMode) =
  window.themeMode = mode
  setPalette(isDark(mode))
  window.sc.themeLabel = window.themeText
  window.invalidate()

proc say*(window: DeskWindow, msg: string) =
  window.status = msg
  window.sc.status = msg
  startTimer(window.hwnd, TimerStatus, 7000)
  window.invalidate()

# ---- data -------------------------------------------------------------------------------------------------------

proc makeQuery(window: DeskWindow) =
  window.query = PageQuery(minScore: (if window.st.score50: max(cfg.minScore, 50'f32) else: cfg.minScore),
                      text: window.st.search, category: window.st.category, topic: window.st.topic,
                      onlyPdf: window.st.onlyPdf, onlyNew: window.st.onlyNew, sort: (if window.st.sortBest: soBest else: soNewest))

proc refreshSide(window: DeskWindow) =
  window.topicInfo.setLen(0)
  let fresh = repo.watchSummary()
  for watchedTopic in watched:
    var n = 0
    for paper in fresh:
      if paper.topic == watchedTopic.name: n = paper.fresh
    window.topicInfo.add (name: watchedTopic.name, fresh: n)
  window.catInfo = repo.categoryCounts()
  window.sc.side = buildSidebar(window.topicInfo, window.catInfo, window.hDip)

proc refreshInfo*(window: DeskWindow) =
  var parts: seq[string]
  parts.add $window.st.total & " Papers"
  if sourceText.len > 0: parts.add sourceText
  if dlTotal > 0: parts.add "PDF " & $dlDone & "/" & $dlTotal & (if dlFailed > 0: " (" & $dlFailed & " fehlgeschlagen)" else: "")
  let fresh = repo.watchNewTotal()
  if fresh > 0: parts.add $fresh & " neue Treffer"
  window.sc.info = parts.join(" · ")
  window.title = if fresh > 0: "PaperDesk — " & $fresh & " neue Treffer" else: "PaperDesk"
  setTitle(window.hwnd, window.title)
  window.invalidate()

proc loadWindow*(window: DeskWindow) =
  let base = window.st.loadBase(window.wDip, window.hDip)
  window.sc.items = repo.loadPage(window.query, WindowSize, base, withGist = true)
  window.sc.base = base
  window.invalidate()

proc checkWindow(window: DeskWindow) =
  let (first, last) = window.st.wanted(window.wDip, window.hDip)
  if not windowCovers(window.sc.base, window.sc.items.len, window.st.total, first, last, WindowMargin): window.loadWindow()

proc reload*(window: DeskWindow) =
  window.makeQuery()
  window.st.total = repo.countPapers(window.query)
  if window.st.selected >= window.st.total: window.st.selected = window.st.total - 1
  window.st.clampScroll(window.wDip, window.hDip)
  window.loadWindow()
  window.refreshSide()
  window.refreshInfo()

proc filtersChanged(window: DeskWindow) =
  window.st.scrollY = 0
  window.st.selected = -1
  window.reload()

proc detailPaper(window: DeskWindow) =
  if window.st.detailOpen and window.st.detailId != 0:
    window.sc.detail = repo.loadDetail(window.st.detailId)
    window.sc.vaultNote = if window.sc.detail.isPdfDownloaded: "im Vault: " & window.sc.detail.localPdfPath
                     elif window.sc.detail.pdfUrl.len > 0: "PDF noch nicht geladen"
                     else: "kein PDF-Link"

proc freshPaper(window: DeskWindow, row: int): PaperItem =
  let k = row - window.sc.base
  if k in 0 ..< window.sc.items.len: result = repo.loadDetail(window.sc.items[k].id)

proc markSeen(window: DeskWindow, paper: PaperItem) =
  if paper.watchNew:
    repo.markWatchSeen(paper.id)
    for item in window.sc.items.mitems:
      if item.id == paper.id: item.watchNew = false
    window.refreshSide()
    window.refreshInfo()

# ---- actions ----------------------------------------------------------------------------------------------------

proc afterDisk(window: DeskWindow, changedFlag: bool) =
  if changedFlag: window.loadWindow()
  window.detailPaper()

proc openPdfP(window: DeskWindow, paper: PaperItem) =
  if paper.id == 0: return
  window.markSeen(paper)
  let (msg, disk) = openPdf(paper)
  window.afterDisk(disk)
  window.say msg

proc openPdfOf(window: DeskWindow, row: int) = window.openPdfP(window.freshPaper(row))

proc revealP(window: DeskWindow, paper: PaperItem) =
  if paper.id == 0: return
  window.markSeen(paper)
  let (msg, disk) = revealPdf(paper)
  window.afterDisk(disk)
  window.say msg

proc revealOf(window: DeskWindow, row: int) = window.revealP(window.freshPaper(row))

proc openDetails(window: DeskWindow, row: int) =
  let paper = window.freshPaper(row)
  if paper.id == 0: return
  window.markSeen(paper)
  window.st.selected = row
  window.st.detailOpen = true
  window.st.detailId = paper.id
  window.st.detailScroll = 0
  window.detailPaper()
  window.invalidate()

proc closeDetails(window: DeskWindow) =
  window.st.detailOpen = false
  window.st.detailId = 0
  window.invalidate()

proc openSource(window: DeskWindow, paper: PaperItem) =
  let url = sourceUrl(paper)
  if url.len == 0: window.say "für dieses Paper gibt es keine Quelle"
  else:
    openUrl(url)
    window.say "Quelle im Browser geöffnet"

proc copyText(window: DeskWindow, text: string) =
  if window.dry: window.clipLog.add text
  else: setClipboard(text)

proc contextMenu(window: DeskWindow, row: int, x, y: float32) =
  let paper = window.freshPaper(row)
  if paper.id == 0: return
  var entries: seq[tuple[label: string, cmd: int]]
  entries.add ((if paper.isPdfDownloaded: "PDF öffnen" else: "PDF laden und öffnen"), CmOpen)
  entries.add ("Im Ordner zeigen", CmFolder)
  entries.add ("Details", CmDetails)
  entries.add ("", 0)
  if paper.watchNew: entries.add ("Als gesehen markieren", CmSeen)
  entries.add ("Titel kopieren", CmCopyTitle)
  if idLabel(paper).len > 0: entries.add ("ID / DOI kopieren", CmCopyId)
  if sourceUrl(paper).len > 0: entries.add ("Quelle im Browser", CmSource)
  window.menuShown = true
  let cmd = if window.dry: window.menuChoice else: popupMenu(window.hwnd, x, y, entries)
  case cmd
  of CmOpen: window.openPdfOf(row)
  of CmFolder: window.revealOf(row)
  of CmDetails: window.openDetails(row)
  of CmSeen:
    window.markSeen(paper)
    window.say "als gesehen markiert"
  of CmCopyTitle:
    window.copyText(paper.title)
    window.say "Titel kopiert"
  of CmCopyId:
    window.copyText(if paper.doi.len > 0: paper.doi else: paper.arxivId)
    window.say "ID kopiert"
  of CmSource: window.openSource(paper)
  else: discard

proc askYesNo(window: DeskWindow, text: string): bool =
  if window.dry: window.askAnswer else: askYesNo(window.hwnd, "PaperDesk", text)

proc saveTopicFromDialog*(window: DeskWindow, topic: Topic, isNew: bool): string =
  ## OK in the topic dialog: "" when the topic was saved (the dialog closes), else the reason (shown in the dialog).
  let (ok, msg) = saveTopic(topic, isNew)
  if not ok: return msg
  window.filtersChanged()
  window.refreshInfo()
  window.say msg

proc openTopicDialog(window: DeskWindow, topic: Topic, isNew: bool) =
  if window.dry:
    window.topicAsked = (topic, isNew, window.topicAsked.count + 1)
    return
  var cats: seq[string]
  for category in window.catInfo: cats.add category.category
  showTopicDialog(widgetOf(window.hwnd), topic, isNew, cats, proc (topic: Topic): string = window.saveTopicFromDialog(topic, isNew))

proc editTopic(window: DeskWindow, name: string, extraTerm = "") =
  for topic in watched:
    if topic.name.toLowerAscii == name.toLowerAscii:
      var topic = topic
      if extraTerm.len > 0: topic.terms = parseTerms((topic.terms & extraTerm).join("\n"))
      window.openTopicDialog(topic, isNew = false)
      return

proc watchClicked(window: DeskWindow) =
  let search = strutils.splitWhitespace(window.st.search).join(" ")
  if window.st.topic.len > 0 and window.st.topic != "*":
    window.editTopic(window.st.topic, search)
  else:
    window.openTopicDialog(Topic(name: cleanTopicName(search), terms: (if search.len > 0: @[search] else: @[]),
                            category: window.st.category), isNew = true)

proc dropTopicAsk(window: DeskWindow, idx: int) =
  if idx notin 0 ..< window.topicInfo.len: return
  let name = window.topicInfo[idx].name
  if not window.askYesNo("Thema '" & name & "' nicht mehr beobachten?"): return
  dropTopic(name)
  if window.st.topic == name: window.st.topic = ""
  window.filtersChanged()
  window.say "Thema '" & name & "' wird nicht mehr beobachtet"

proc setTopic(window: DeskWindow, name: string) =
  window.st.topic = if window.st.topic == name: "" else: name
  if name == "": window.st.topic = ""
  window.filtersChanged()

proc click(window: DeskWindow, h: Hit) =
  case h.kind
  of hkNone, hkDetailBody, hkSearch: discard
  of hkOverlay: window.st.helpOpen = false
  of hkSideAll: window.setTopic("")
  of hkSideWatched: window.setTopic("*")
  of hkSideTopic: window.setTopic(window.topicInfo[h.idx].name)
  of hkSideTopicDel: window.dropTopicAsk(h.idx)
  of hkSideNewTopic: window.openTopicDialog(Topic(), isNew = true)
  of hkSideCat:
    let category = window.catInfo[h.idx].category
    window.st.category = if window.st.category == category: "" else: category
    window.filtersChanged()
  of hkSearchClear:
    discard window.st.clearSearch()
    window.filtersChanged()
  of hkChipPdf:
    window.st.onlyPdf = not window.st.onlyPdf
    window.filtersChanged()
  of hkChipScore:
    window.st.score50 = not window.st.score50
    window.filtersChanged()
  of hkChipNew:
    window.st.onlyNew = not window.st.onlyNew
    window.filtersChanged()
  of hkSortNewest, hkSortBest:
    window.st.sortBest = h.kind == hkSortBest
    window.filtersChanged()
  of hkWatch: window.watchClicked()
  of hkFeeds:
    if window.dry: window.feedsOpened = true
    else: showFeedSettings(widgetOf(window.hwnd), proc () = window.reload())
  of hkHelp: window.st.helpOpen = true
  of hkTheme:
    window.applyTheme(nextMode(window.themeMode))
    if not window.dry: saveSetting(configPath(), "theme", %($window.themeMode))
  of hkCard: window.st.selected = h.idx
  of hkCardOpen:
    window.st.selected = h.idx
    window.openPdfOf(h.idx)
  of hkCardFolder:
    window.st.selected = h.idx
    window.revealOf(h.idx)
  of hkCardDetails: window.openDetails(h.idx)
  of hkScrollbar: discard
  of hkDetailOpen: window.openPdfP(repo.loadDetail(window.st.detailId))
  of hkDetailFolder: window.revealP(repo.loadDetail(window.st.detailId))
  of hkDetailSource: window.openSource(window.sc.detail)
  of hkDetailClose: window.closeDetails()
  window.invalidate()

# ---- painting, keys, mouse --------------------------------------------------------------------------------------

proc paint(window: DeskWindow) =
  let canvas = window.canvas
  window.sc.hint = hintFor(window.st.hover.kind)
  canvas.beginDraw()
  canvas.paintDesk(window.fonts, window.st, window.sc, window.wDip, window.hDip)
  discard canvas.endDraw()

proc hitAt(window: DeskWindow, x, y: float32): Hit = window.st.hitTest(x, y, window.wDip, window.hDip, window.sc.side)

proc onChar(window: DeskWindow, code: int) =
  ## One typed character, as WM_CHAR on Windows.
  let typed = if code < 32 or code == 127: "" else: $Rune(code)
  if window.st.helpOpen: return
  if window.st.searchFocus:
    if typed.len > 0:
      window.st.insertText(typed)
      window.filtersChanged()
    elif code == 8:
      if window.st.backspace(): window.filtersChanged()
    elif code == 13:
      window.st.searchFocus = false
    window.invalidate()
  elif typed == "?":
    window.st.helpOpen = true
    window.invalidate()
  elif typed.len > 0 and typed != " ":                  # typing anywhere starts a search
    window.st.searchFocus = true
    window.st.insertText(typed)
    window.filtersChanged()
    window.invalidate()

proc onKey(window: DeskWindow, virtualKey: int, ctrl: bool) =
  if window.st.helpOpen:
    window.st.helpOpen = false
    window.invalidate()
    return
  if ctrl and virtualKey == int('F'):
    window.st.searchFocus = true
    window.invalidate()
    return
  if virtualKey == VkEscape:
    if window.st.detailOpen: window.closeDetails()
    elif window.st.searchFocus: window.st.searchFocus = false
    window.invalidate()
    return
  let (w, h) = (window.wDip, window.hDip)
  if window.st.searchFocus:
    case virtualKey
    of VkLeft: window.st.caretLeft()
    of VkRight: window.st.caretRight()
    of VkHome: window.st.caret = 0
    of VkEnd: window.st.caret = window.st.search.len
    of VkDelete:
      if window.st.deleteForward(): window.filtersChanged()
    of VkDown, VkUp, VkNext, VkPrior: window.st.searchFocus = false
    else: discard
    window.invalidate()
    if window.st.searchFocus: return
  case virtualKey
  of VkDown: window.st.moveSelection(1, w, h)
  of VkUp: window.st.moveSelection(-1, w, h)
  of VkNext: window.st.scrollBy(listArea(w, h).h - Pitch, w, h)
  of VkPrior: window.st.scrollBy(-(listArea(w, h).h - Pitch), w, h)
  of VkHome: window.st.scrollY = 0
  of VkEnd: window.st.scrollY = window.st.maxScroll(w, h)
  of VkReturn:
    if window.st.selected >= 0: window.openPdfOf(window.st.selected)
  else: return
  window.checkWindow()
  window.invalidate()

proc mouseDown(window: DeskWindow, x, y: float32, dbl: bool) =
  let h = window.hitAt(x, y)
  if window.st.detailOpen and not window.st.helpOpen and h.kind notin {hkDetailOpen, hkDetailFolder, hkDetailSource, hkDetailClose,
                                                             hkDetailBody}:
    window.closeDetails()                            # a click outside the overlay only closes it
    return
  if dbl and h.kind in {hkCardOpen, hkCardFolder, hkCardDetails, hkSideTopicDel, hkDetailOpen, hkDetailFolder,
                        hkDetailSource, hkDetailClose, hkWatch}:
    return                                           # the first click of the pair already did it
  if dbl and h.kind == hkSideTopic:
    let name = window.topicInfo[h.idx].name
    if window.st.topic != name: window.setTopic(name)
    window.editTopic(name)
    window.invalidate()
    return
  if dbl and h.kind == hkCard:
    window.st.selected = h.idx
    window.openPdfOf(h.idx)
    window.invalidate()
    return
  window.st.searchFocus = h.kind == hkSearch or (window.st.searchFocus and h.kind == hkOverlay)
  if h.kind == hkSearch: window.st.caret = window.st.search.len
  if h.kind == hkScrollbar:
    let thumb = window.st.thumbRect(window.wDip, window.hDip)
    window.st.dragGrab = if y >= thumb.y and y < thumb.y + thumb.h: y - thumb.y else: thumb.h / 2
    window.st.dragging = true
    window.st.scrollFromThumb(y, window.wDip, window.hDip)
    window.checkWindow()
    window.invalidate()
    return
  window.click(h)

proc handle*(window: DeskWindow, event: WinEvent) =
  ## One event of the window (also the self test's way in).
  case event.kind
  of EvPaint:
    if window.canvas.ready: window.paint()
  of EvResize:
    window.canvas.resize(int(event.x), int(event.y), 96)
    window.st.clampScroll(window.wDip, window.hDip)
    window.refreshSide()
    window.checkWindow()
    window.invalidate()
  of EvTheme:
    if window.themeMode == tmAuto: window.applyTheme(tmAuto)
  of EvPost: discard handleMessage(UINT(event.a), 0)
  of EvTimer:
    if event.a == TimerStatus:
      stopTimer(window.hwnd, TimerStatus)
      window.status = ""
      window.sc.status = ""
      window.invalidate()
    else: discard handleMessage(UINT(WM_TIMER), WPARAM(event.a))
  of EvKey:
    if event.a != 0: window.onKey(event.a, event.b != 0)
    for rune in event.text.runes: window.onChar(rune.int)
  of EvLeave:
    if window.st.hover.kind != hkNone:
      window.st.hover = Hit()
      window.invalidate()
  of EvMouseMove:
    let (x, y) = (event.x, event.y)
    if window.st.dragging:
      window.st.scrollFromThumb(y, window.wDip, window.hDip)
      window.checkWindow()
      window.invalidate()
      return
    let h = window.hitAt(x, y)
    if h != window.st.hover:
      window.st.hover = h
      window.invalidate()
    setCursorShape(window.hwnd, if window.st.dragging or isClickable(h.kind): HandCursor
                                elif h.kind == hkSearch: IBeamCursor
                                else: ArrowCursor)
  of EvWheel:
    if window.st.helpOpen: return
    let notches = event.y
    if window.st.detailOpen and event.x >= window.wDip - DetailsW:
      window.st.detailScroll = clamp(window.st.detailScroll - notches * 40, 0'f32, window.st.maxDetailScroll(window.wDip, window.hDip))
    else:
      window.st.scrollBy(-notches * WheelPx, window.wDip, window.hDip)
      window.checkWindow()
    window.invalidate()
  of EvMouseDown, EvMouseDouble: window.mouseDown(event.x, event.y, event.kind == EvMouseDouble)
  of EvMouseUp:
    if window.st.dragging:
      window.st.dragging = false
      window.invalidate()
  of EvRightUp:
    let h = window.hitAt(event.x, event.y)
    if h.kind in {hkCard, hkCardOpen, hkCardFolder, hkCardDetails}:
      window.st.selected = h.idx
      window.invalidate()
      window.contextMenu(h.idx, event.x, event.y)
  of EvClose: quitLoop()
  else: discard

# ---- creation ---------------------------------------------------------------------------------------------------

proc newDeskWindow*(): DeskWindow =
  let window = DeskWindow(st: newDeskState())
  window.hwnd = createWin("PaperDesk", 1360, 860, MinWidth, MinHeight, proc (event: WinEvent) = window.handle(event))
  window.dw = newDWrite()
  window.fonts = makeFonts(window.dw)
  window.canvas = newCanvas(cast[pointer](window.hwnd), int(winWidth(window.hwnd)), int(winHeight(window.hwnd)), 96)
  window

proc wire*(window: DeskWindow) =
  ## Connects the host's hooks to this window.
  hostWnd = window.hwnd
  onNewData = proc (added: int) =
    let before = window.st.total
    let wasScrolled = window.st.scrollY > 0
    window.reload()
    let delta = window.st.total - before
    if wasScrolled and delta > 0:
      window.st.selected = (if window.st.selected >= 0: window.st.selected + delta else: window.st.selected)
      window.st.scrollY += delta.float32 * Pitch
      window.st.clampScroll(window.wDip, window.hDip)
      window.loadWindow()
  onReload = proc () = window.reload()
  onChanged = proc () = window.refreshInfo()
  onStatus = proc (msg: string) = window.say msg
  onAlert = proc () =
    if not isActive(window.hwnd): alert(window.hwnd)
  onDataChanged = proc () =
    window.loadWindow()
    window.detailPaper()

proc show*(window: DeskWindow, maximized = true) = showWin(window.hwnd, maximized)
proc destroy*(window: DeskWindow) = window.canvas.destroy()
proc widthDip*(window: DeskWindow): float32 = window.wDip
proc heightDip*(window: DeskWindow): float32 = window.hDip
