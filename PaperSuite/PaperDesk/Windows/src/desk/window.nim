## The window: Win32 messages -> view model changes -> repository queries. Owns the loaded cards, the sidebar data and
## the painter; everything that talks to the feed daemon, the vault or the shell is `host.nim`.
## Repaints only after input, a resize or new data, so it costs no CPU while idle.
import std/[strutils, unicode]
import winim/lean
import gfx/[com, d2d, dwrite, theme]
import types, cells, windowing, topics
import db/paper_repo
import std/json
import config
import host, feedsettings, topicdialog, palette
import model, render

type
  DeskWindow* = ref object
    hwnd*: HWND
    canvas: Canvas
    dw: DWrite
    fonts: DeskFonts
    dpi: float32
    st*: DeskState
    sc*: Scene
    query*: PageQuery
    topicInfo: seq[tuple[name: string, fresh: int]]
    catInfo: seq[tuple[category: string, count: int]]
    status*: string
    tracking: bool
    firstPaintMs*: float
    lastPaintMs*: float
    pendingShow: int64
    # self test: native dialogs are answered instead of shown
    dry*: bool
    menuChoice*: int             ## answer for the next context menu (0 = dismissed)
    askAnswer*: bool             ## answer for confirmation questions
    clipLog*: seq[string]
    menuShown*: bool
    themeMode*: ThemeMode
    feedsOpened*: bool           ## self test: the feed dialog was asked for
    topicAsked*: tuple[topic: Topic, isNew: bool, count: int]   ## self test: what the topic dialog would show

const
  ClassName = "PaperDeskMain"
  WmDpiChanged = 0x02E0
  TimerTrim = 1
  TimerStatus = 7
  MinWidthPx = 1200
  MinHeightPx = 640
  # context menu commands
  CmOpen = 1
  CmFolder = 2
  CmDetails = 3
  CmSeen = 4
  CmCopyTitle = 5
  CmCopyId = 6
  CmSource = 7

var inst: DeskWindow

proc emptyWorkingSet(process: HANDLE): BOOL {.stdcall, dynlib: "kernel32", importc: "K32EmptyWorkingSet".}
proc getDpiForWindow(h: HWND): uint32 {.stdcall, dynlib: "user32", importc: "GetDpiForWindow".}

proc qpcMs(since: int64): float =
  var now, freq: int64
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr now))
  QueryPerformanceFrequency(cast[ptr LARGE_INTEGER](addr freq))
  (now - since).float * 1000.0 / freq.float

func wDip(window: DeskWindow): float32 = window.canvas.widthDip
func hDip(window: DeskWindow): float32 = window.canvas.heightDip

proc invalidate*(window: DeskWindow) = discard InvalidateRect(window.hwnd, nil, FALSE)

proc themeText(window: DeskWindow): string =
  "Darstellung: " & (case window.themeMode
                     of tmAuto: "Automatisch (" & (if paletteDark: "dunkel" else: "hell") & ")"
                     of tmLight: "Hell"
                     of tmDark: "Dunkel")

proc applyTheme*(window: DeskWindow, mode: ThemeMode) =
  ## Light or dark palette (auto: whatever Windows uses now), title bar and a repaint.
  window.themeMode = mode
  setPalette(isDark(mode))
  titleBar(window.hwnd, paletteDark, pal.panelCol, pal.textHiCol)
  window.sc.themeLabel = window.themeText
  window.invalidate()

proc say*(window: DeskWindow, msg: string) =
  window.status = msg
  window.sc.status = msg
  discard SetTimer(window.hwnd, TimerStatus, 7000, nil)
  window.invalidate()

# ---- data -------------------------------------------------------------------------------------------------------

proc makeQuery(window: DeskWindow) =
  window.query = PageQuery(minScore: (if window.st.score50: max(cfg.minScore, 50'f32) else: cfg.minScore),
                      text: window.st.search, category: window.st.category, topic: window.st.topic,
                      onlyPdf: window.st.onlyPdf, onlyNew: window.st.onlyNew, sort: (if window.st.sortBest: soBest else: soNewest))

proc refreshSide(window: DeskWindow) =
  window.topicInfo.setLen(0)
  var fresh: seq[tuple[topic: string, fresh, total: int]] = repo.watchSummary()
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
  discard SetWindowTextW(window.hwnd, if fresh > 0: "PaperDesk — " & $fresh & " neue Treffer" else: "PaperDesk")
  window.invalidate()

proc loadWindow*(window: DeskWindow) =
  ## Reloads the cards around what is on screen; the filtered total stays as it is.
  let base = window.st.loadBase(window.wDip, window.hDip)
  window.sc.items = repo.loadPage(window.query, WindowSize, base, withGist = true)
  window.sc.base = base
  window.invalidate()

proc checkWindow(window: DeskWindow) =
  let (first, last) = window.st.wanted(window.wDip, window.hDip)
  if not windowCovers(window.sc.base, window.sc.items.len, window.st.total, first, last, WindowMargin): window.loadWindow()

proc reload*(window: DeskWindow) =
  ## Recounts the filtered list (filter or data changed), reloads the cards and the sidebar.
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
  ## The paper of a card, read again: the cards are a snapshot.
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

proc setClipboard(window: DeskWindow, text: string) =
  if window.dry:
    window.clipLog.add text
    return
  if OpenClipboard(window.hwnd) == 0: return
  discard EmptyClipboard()
  let w = newWideCString(text)
  let n = (wlen(w) + 1) * 2
  let mem = GlobalAlloc(GMEM_MOVEABLE, SIZE_T(n))
  if mem != 0:
    let paper = GlobalLock(mem)
    copyMem(paper, wptr(w), n)
    discard GlobalUnlock(mem)
    discard SetClipboardData(CF_UNICODETEXT, mem)
  discard CloseClipboard()

proc contextMenu(window: DeskWindow, row: int, sx, sy: int32) =
  let paper = window.freshPaper(row)
  if paper.id == 0: return
  let menu = CreatePopupMenu()
  discard AppendMenuW(menu, MF_STRING, CmOpen, if paper.isPdfDownloaded: "PDF öffnen" else: "PDF laden und öffnen")
  discard AppendMenuW(menu, MF_STRING, CmFolder, "Im Ordner zeigen")
  discard AppendMenuW(menu, MF_STRING, CmDetails, "Details")
  discard AppendMenuW(menu, MF_SEPARATOR, 0, nil)
  if paper.watchNew: discard AppendMenuW(menu, MF_STRING, CmSeen, "Als gesehen markieren")
  discard AppendMenuW(menu, MF_STRING, CmCopyTitle, "Titel kopieren")
  if idLabel(paper).len > 0: discard AppendMenuW(menu, MF_STRING, CmCopyId, "ID / DOI kopieren")
  if sourceUrl(paper).len > 0: discard AppendMenuW(menu, MF_STRING, CmSource, "Quelle im Browser")
  window.menuShown = true
  let cmd = if window.dry: window.menuChoice
            else: int(TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON, sx, sy, 0, window.hwnd, nil))
  discard DestroyMenu(menu)
  case cmd
  of CmOpen: window.openPdfOf(row)
  of CmFolder: window.revealOf(row)
  of CmDetails: window.openDetails(row)
  of CmSeen:
    window.markSeen(paper)
    window.say "als gesehen markiert"
  of CmCopyTitle:
    window.setClipboard(paper.title)
    window.say "Titel kopiert"
  of CmCopyId:
    window.setClipboard(if paper.doi.len > 0: paper.doi else: paper.arxivId)
    window.say "ID kopiert"
  of CmSource: window.openSource(paper)
  else: discard

proc askYesNo(window: DeskWindow, text: string): bool =
  if window.dry: return window.askAnswer
  MessageBoxW(window.hwnd, text, "PaperDesk", MB_YESNO or MB_ICONQUESTION) == IDYES

proc saveTopicFromDialog*(window: DeskWindow, topic: Topic, isNew: bool): string =
  ## OK in the topic dialog: "" when the topic was saved (the dialog closes), else the reason (shown in the dialog).
  let (ok, msg) = saveTopic(topic, isNew)
  if not ok: return msg
  window.filtersChanged()                              # the matches of the shown topic may have changed
  window.refreshInfo()
  window.say msg

proc openTopicDialog(window: DeskWindow, topic: Topic, isNew: bool) =
  if window.dry:
    window.topicAsked = (topic, isNew, window.topicAsked.count + 1)
    return
  var cats: seq[string]
  for category in window.catInfo: cats.add category.category
  showTopicDialog(window.hwnd, topic, isNew, cats, proc (topic: Topic): string = window.saveTopicFromDialog(topic, isNew))

proc editTopic(window: DeskWindow, name: string, extraTerm = "") =
  for topic in watched:
    if topic.name.toLowerAscii == name.toLowerAscii:
      var topic = topic
      if extraTerm.len > 0: topic.terms = parseTerms((topic.terms & extraTerm).join("\n"))
      window.openTopicDialog(topic, isNew = false)
      return

proc watchClicked(window: DeskWindow) =
  ## ★ Beobachten: the chosen topic opens for editing, otherwise a new one; the search is the first / another keyword.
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
    else: showFeedSettings(window.hwnd, proc () = window.reload())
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
  of hkScrollbar: discard                      # handled by the mouse-down code (needs the position)
  of hkDetailOpen: window.openPdfP(repo.loadDetail(window.st.detailId))
  of hkDetailFolder: window.revealP(repo.loadDetail(window.st.detailId))
  of hkDetailSource: window.openSource(window.sc.detail)
  of hkDetailClose: window.closeDetails()
  window.invalidate()

# ---- painting and layout ----------------------------------------------------------------------------------------

proc paint(window: DeskWindow) =
  var t0: int64
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr t0))
  let canvas = window.canvas
  window.sc.hint = hintFor(window.st.hover.kind)
  canvas.beginDraw()
  canvas.paintDesk(window.fonts, window.st, window.sc, window.wDip, window.hDip)
  if canvas.endDraw() == RecreateTarget:
    canvas.recreate()
    window.invalidate()
  window.lastPaintMs = qpcMs(t0)
  if window.pendingShow != 0:
    window.firstPaintMs = qpcMs(window.pendingShow)
    window.pendingShow = 0

proc resizeTarget(window: DeskWindow) =
  var rect: RECT
  discard GetClientRect(window.hwnd, addr rect)
  window.canvas.resize(rect.right.int, rect.bottom.int, window.dpi)
  window.st.clampScroll(window.wDip, window.hDip)
  window.refreshSide()
  window.checkWindow()

proc typedText(wParam: WPARAM): string =
  ## A WM_CHAR code unit as UTF-8 ("" for control characters and lone surrogates).
  let codepoint = int(wParam)
  if codepoint < 32 or codepoint == 127 or codepoint in 0xD800 .. 0xDFFF: "" else: $Rune(codepoint)

proc dipOf(window: DeskWindow, lParam: LPARAM): tuple[x, y: float32] =
  (float32(GET_X_LPARAM(lParam)) * 96'f32 / window.dpi, float32(GET_Y_LPARAM(lParam)) * 96'f32 / window.dpi)

proc hitAt(window: DeskWindow, x, y: float32): Hit = window.st.hitTest(x, y, window.wDip, window.hDip, window.sc.side)

proc searchEdited(window: DeskWindow) =
  window.filtersChanged()

proc onChar(window: DeskWindow, wParam: WPARAM) =
  let topic = typedText(wParam)
  if window.st.helpOpen: return
  if window.st.searchFocus:
    if topic.len > 0:
      window.st.insertText(topic)
      window.searchEdited()
    elif wParam == 8:
      if window.st.backspace(): window.searchEdited()
    elif wParam == 13:
      window.st.searchFocus = false
    window.invalidate()
  elif topic == "?":
    window.st.helpOpen = true
    window.invalidate()
  elif topic.len > 0 and topic != " ":                  # typing anywhere starts a search
    window.st.searchFocus = true
    window.st.insertText(topic)
    window.searchEdited()
    window.invalidate()

proc onKey(window: DeskWindow, virtualKey: int) =
  let ctrl = (GetKeyState(VK_CONTROL) and 0x8000) != 0
  if window.st.helpOpen:
    window.st.helpOpen = false
    window.invalidate()
    return
  if ctrl and virtualKey == int('F'):
    window.st.searchFocus = true
    window.invalidate()
    return
  if virtualKey == VK_ESCAPE:
    if window.st.detailOpen: window.closeDetails()
    elif window.st.searchFocus: window.st.searchFocus = false
    window.invalidate()
    return
  let (w, h) = (window.wDip, window.hDip)
  if window.st.searchFocus:
    case virtualKey
    of VK_LEFT: window.st.caretLeft()
    of VK_RIGHT: window.st.caretRight()
    of VK_HOME: window.st.caret = 0
    of VK_END: window.st.caret = window.st.search.len
    of VK_DELETE:
      if window.st.deleteForward(): window.searchEdited()
    of VK_DOWN, VK_UP, VK_NEXT, VK_PRIOR: window.st.searchFocus = false       # the list takes over
    else: discard
    window.invalidate()
    if window.st.searchFocus: return
  case virtualKey
  of VK_DOWN: window.st.moveSelection(1, w, h)
  of VK_UP: window.st.moveSelection(-1, w, h)
  of VK_NEXT: window.st.scrollBy(listArea(w, h).h - Pitch, w, h)
  of VK_PRIOR: window.st.scrollBy(-(listArea(w, h).h - Pitch), w, h)
  of VK_HOME: window.st.scrollY = 0
  of VK_END: window.st.scrollY = window.st.maxScroll(w, h)
  of VK_RETURN:
    if window.st.selected >= 0: window.openPdfOf(window.st.selected)
  else: return
  window.checkWindow()
  window.invalidate()

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let window = inst
  if window == nil or window.canvas == nil: return DefWindowProcW(hwnd, msg, wParam, lParam)
  if msg >= WM_APP or (msg == WM_TIMER and wParam != TimerTrim and wParam != TimerStatus):
    if handleMessage(msg, wParam): return 0
  case msg
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    discard BeginPaint(hwnd, addr paintStruct)
    if window.canvas.ready: window.paint()
    discard EndPaint(hwnd, addr paintStruct)
    discard SetTimer(hwnd, TimerTrim, 3000, nil)   # idle footprint: give the pages back 3 s after the last frame
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SETTINGCHANGE:
    if window.themeMode == tmAuto and isThemeChange(lParam): window.applyTheme(tmAuto)   # Windows switched its app colours
    return 0
  of WM_GETMINMAXINFO:
    let minMaxInfo = cast[ptr MINMAXINFO](lParam)
    minMaxInfo.ptMinTrackSize = POINT(x: LONG(MinWidthPx.float32 * window.dpi / 96), y: LONG(MinHeightPx.float32 * window.dpi / 96))
    return 0
  of WM_TIMER:
    if wParam == TimerTrim:
      discard KillTimer(hwnd, TimerTrim)
      discard emptyWorkingSet(GetCurrentProcess())
    elif wParam == TimerStatus:
      discard KillTimer(hwnd, TimerStatus)
      window.status = ""
      window.sc.status = ""
      window.invalidate()
    return 0
  of WM_SIZE:
    if wParam != SIZE_MINIMIZED:
      window.resizeTarget()
      window.invalidate()
    return 0
  of WmDpiChanged:
    window.dpi = float32(HIWORD(wParam))
    let rect = cast[ptr RECT](lParam)
    discard SetWindowPos(hwnd, 0, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOZORDER or SWP_NOACTIVATE)
    window.resizeTarget()
    return 0
  of WM_CHAR:
    window.onChar(wParam)
    return 0
  of WM_KEYDOWN:
    window.onKey(int(wParam))
    return 0
  of WM_SETCURSOR:
    if LOWORD(lParam) == HTCLIENT:
      let cur = if window.st.dragging or isClickable(window.st.hover.kind): IDC_HAND
                elif window.st.hover.kind == hkSearch: IDC_IBEAM
                else: IDC_ARROW
      discard SetCursor(LoadCursorW(0, cur))
      return 1
  of WM_MOUSELEAVE:
    window.tracking = false
    if window.st.hover.kind != hkNone:
      window.st.hover = Hit()
      window.invalidate()
    return 0
  of WM_MOUSEMOVE:
    let (x, y) = window.dipOf(lParam)
    if not window.tracking:
      var trackEvent = TTRACKMOUSEEVENT(cbSize: DWORD(sizeof(TTRACKMOUSEEVENT)), dwFlags: TME_LEAVE, hwndTrack: hwnd)
      discard TrackMouseEvent(addr trackEvent)
      window.tracking = true
    if window.st.dragging:
      window.st.scrollFromThumb(y, window.wDip, window.hDip)
      window.checkWindow()
      window.invalidate()
      return 0
    let h = window.hitAt(x, y)
    if h != window.st.hover:
      window.st.hover = h
      window.invalidate()
    return 0
  of WM_MOUSEWHEEL:
    if window.st.helpOpen: return 0
    let notches = float32(GET_WHEEL_DELTA_WPARAM(wParam)) / 120'f32
    var point = POINT(x: LONG(GET_X_LPARAM(lParam)), y: LONG(GET_Y_LPARAM(lParam)))     # wheel coordinates are screen coordinates
    discard ScreenToClient(hwnd, addr point)
    let x = float32(point.x) * 96'f32 / window.dpi
    if window.st.detailOpen and x >= window.wDip - DetailsW:
      window.st.detailScroll = clamp(window.st.detailScroll - notches * 40, 0'f32, window.st.maxDetailScroll(window.wDip, window.hDip))
    else:
      window.st.scrollBy(-notches * WheelPx, window.wDip, window.hDip)
      window.checkWindow()
    window.invalidate()
    return 0
  of WM_LBUTTONDOWN, WM_LBUTTONDBLCLK:
    let (x, y) = window.dipOf(lParam)
    let h = window.hitAt(x, y)
    let dbl = msg == WM_LBUTTONDBLCLK
    if window.st.detailOpen and not window.st.helpOpen and h.kind notin {hkDetailOpen, hkDetailFolder, hkDetailSource, hkDetailClose,
                                                               hkDetailBody}:
      window.closeDetails()                            # a click outside the overlay only closes it
      return 0
    if dbl and h.kind in {hkCardOpen, hkCardFolder, hkCardDetails, hkSideTopicDel, hkDetailOpen, hkDetailFolder,
                          hkDetailSource, hkDetailClose, hkWatch}:
      return 0                                    # the first click of the pair already did it
    if dbl and h.kind == hkSideTopic:              # the first click chose it (or toggled it off): edit it
      let name = window.topicInfo[h.idx].name
      if window.st.topic != name: window.setTopic(name)
      window.editTopic(name)
      window.invalidate()
      return 0
    if dbl and h.kind == hkCard:
      window.st.selected = h.idx
      window.openPdfOf(h.idx)
      window.invalidate()
      return 0
    window.st.searchFocus = h.kind == hkSearch or (window.st.searchFocus and h.kind == hkOverlay)
    if h.kind == hkSearch: window.st.caret = window.st.search.len
    if h.kind == hkScrollbar:
      let thumb = window.st.thumbRect(window.wDip, window.hDip)
      window.st.dragGrab = if y >= thumb.y and y < thumb.y + thumb.h: y - thumb.y else: thumb.h / 2
      window.st.dragging = true
      window.st.scrollFromThumb(y, window.wDip, window.hDip)
      window.checkWindow()
      discard SetCapture(hwnd)
      window.invalidate()
      return 0
    window.click(h)
    return 0
  of WM_LBUTTONUP:
    if window.st.dragging:
      window.st.dragging = false
      discard ReleaseCapture()
      window.invalidate()
    return 0
  of WM_RBUTTONUP:
    let (x, y) = window.dipOf(lParam)
    let h = window.hitAt(x, y)
    if h.kind in {hkCard, hkCardOpen, hkCardFolder, hkCardDetails}:
      window.st.selected = h.idx
      window.invalidate()
      var point = POINT(x: LONG(GET_X_LPARAM(lParam)), y: LONG(GET_Y_LPARAM(lParam)))
      discard ClientToScreen(hwnd, addr point)
      window.contextMenu(h.idx, point.x, point.y)
    return 0
  of WM_DESTROY:
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(hwnd, msg, wParam, lParam)

# ---- creation ---------------------------------------------------------------------------------------------------

proc newDeskWindow*(): DeskWindow =
  ## Creates the (hidden) window and the Direct2D/DirectWrite resources. Raises GfxError if Direct2D is missing.
  result = DeskWindow(dpi: 96, st: newDeskState())
  inst = result
  let cls = newWideCString(ClassName)
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(WNDCLASSEXW))
  windowClass.style = CS_DBLCLKS
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = GetModuleHandleW(nil)
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  windowClass.lpszClassName = cls
  discard RegisterClassExW(addr windowClass)
  result.hwnd = CreateWindowExW(0, cls, newWideCString("PaperDesk"), WS_OVERLAPPEDWINDOW,
                                CW_USEDEFAULT, CW_USEDEFAULT, 1360, 860, 0, 0, windowClass.hInstance, nil)
  if result.hwnd == 0: raise newException(GfxError, "CreateWindowEx failed")
  result.dpi = max(getDpiForWindow(result.hwnd), 96'u32).float32
  result.dw = newDWrite()
  result.fonts = makeFonts(result.dw)
  var rect: RECT
  discard GetClientRect(result.hwnd, addr rect)
  result.canvas = newCanvas(cast[pointer](result.hwnd), rect.right.int, rect.bottom.int, result.dpi)

proc wire*(window: DeskWindow) =
  ## Connects the host's hooks to this window.
  hostWnd = window.hwnd
  onNewData = proc (added: int) =
    let before = window.st.total
    let wasScrolled = window.st.scrollY > 0
    window.reload()
    let delta = window.st.total - before
    if wasScrolled and delta > 0:                 # newest first: keep the user's place instead of the first card
      window.st.selected = (if window.st.selected >= 0: window.st.selected + delta else: window.st.selected)
      window.st.scrollY += delta.float32 * Pitch
      window.st.clampScroll(window.wDip, window.hDip)
      window.loadWindow()
  onReload = proc () = window.reload()
  onChanged = proc () = window.refreshInfo()
  onStatus = proc (msg: string) = window.say msg
  onDataChanged = proc () =
    window.loadWindow()
    window.detailPaper()

proc show*(window: DeskWindow, maximized = true) =
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr window.pendingShow))
  discard ShowWindow(window.hwnd, if maximized: SW_SHOWMAXIMIZED else: SW_SHOWNORMAL)
  discard UpdateWindow(window.hwnd)

proc destroy*(window: DeskWindow) = window.canvas.destroy()

proc dpi*(window: DeskWindow): float32 = window.dpi
proc widthDip*(window: DeskWindow): float32 = window.wDip
proc heightDip*(window: DeskWindow): float32 = window.hDip
