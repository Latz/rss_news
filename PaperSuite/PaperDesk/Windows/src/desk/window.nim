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

func wDip(d: DeskWindow): float32 = d.canvas.widthDip
func hDip(d: DeskWindow): float32 = d.canvas.heightDip

proc invalidate*(d: DeskWindow) = discard InvalidateRect(d.hwnd, nil, FALSE)

proc themeText(d: DeskWindow): string =
  "Darstellung: " & (case d.themeMode
                     of tmAuto: "Automatisch (" & (if paletteDark: "dunkel" else: "hell") & ")"
                     of tmLight: "Hell"
                     of tmDark: "Dunkel")

proc applyTheme*(d: DeskWindow, mode: ThemeMode) =
  ## Light or dark palette (auto: whatever Windows uses now), title bar and a repaint.
  d.themeMode = mode
  setPalette(isDark(mode))
  titleBar(d.hwnd, paletteDark, pal.panelCol, pal.textHiCol)
  d.sc.themeLabel = d.themeText
  d.invalidate()

proc say*(d: DeskWindow, msg: string) =
  d.status = msg
  d.sc.status = msg
  discard SetTimer(d.hwnd, TimerStatus, 7000, nil)
  d.invalidate()

# ---- data -------------------------------------------------------------------------------------------------------

proc makeQuery(d: DeskWindow) =
  d.query = PageQuery(minScore: (if d.st.score50: max(cfg.minScore, 50'f32) else: cfg.minScore),
                      text: d.st.search, category: d.st.category, topic: d.st.topic,
                      onlyPdf: d.st.onlyPdf, onlyNew: d.st.onlyNew, sort: (if d.st.sortBest: soBest else: soNewest))

proc refreshSide(d: DeskWindow) =
  d.topicInfo.setLen(0)
  var fresh: seq[tuple[topic: string, fresh, total: int]] = repo.watchSummary()
  for t in watched:
    var n = 0
    for s in fresh:
      if s.topic == t.name: n = s.fresh
    d.topicInfo.add (name: t.name, fresh: n)
  d.catInfo = repo.categoryCounts()
  d.sc.side = buildSidebar(d.topicInfo, d.catInfo, d.hDip)

proc refreshInfo*(d: DeskWindow) =
  var parts: seq[string]
  parts.add $d.st.total & " Papers"
  if sourceText.len > 0: parts.add sourceText
  if dlTotal > 0: parts.add "PDF " & $dlDone & "/" & $dlTotal & (if dlFailed > 0: " (" & $dlFailed & " fehlgeschlagen)" else: "")
  let fresh = repo.watchNewTotal()
  if fresh > 0: parts.add $fresh & " neue Treffer"
  d.sc.info = parts.join(" · ")
  discard SetWindowTextW(d.hwnd, if fresh > 0: "PaperDesk — " & $fresh & " neue Treffer" else: "PaperDesk")
  d.invalidate()

proc loadWindow*(d: DeskWindow) =
  ## Reloads the cards around what is on screen; the filtered total stays as it is.
  let base = d.st.loadBase(d.wDip, d.hDip)
  d.sc.items = repo.loadPage(d.query, WindowSize, base, withGist = true)
  d.sc.base = base
  d.invalidate()

proc checkWindow(d: DeskWindow) =
  let (first, last) = d.st.wanted(d.wDip, d.hDip)
  if not windowCovers(d.sc.base, d.sc.items.len, d.st.total, first, last, WindowMargin): d.loadWindow()

proc reload*(d: DeskWindow) =
  ## Recounts the filtered list (filter or data changed), reloads the cards and the sidebar.
  d.makeQuery()
  d.st.total = repo.countPapers(d.query)
  if d.st.selected >= d.st.total: d.st.selected = d.st.total - 1
  d.st.clampScroll(d.wDip, d.hDip)
  d.loadWindow()
  d.refreshSide()
  d.refreshInfo()

proc filtersChanged(d: DeskWindow) =
  d.st.scrollY = 0
  d.st.selected = -1
  d.reload()

proc detailPaper(d: DeskWindow) =
  if d.st.detailOpen and d.st.detailId != 0:
    d.sc.detail = repo.loadDetail(d.st.detailId)
    d.sc.vaultNote = if d.sc.detail.isPdfDownloaded: "im Vault: " & d.sc.detail.localPdfPath
                     elif d.sc.detail.pdfUrl.len > 0: "PDF noch nicht geladen"
                     else: "kein PDF-Link"

proc freshPaper(d: DeskWindow, row: int): PaperItem =
  ## The paper of a card, read again: the cards are a snapshot.
  let k = row - d.sc.base
  if k in 0 ..< d.sc.items.len: result = repo.loadDetail(d.sc.items[k].id)

proc markSeen(d: DeskWindow, p: PaperItem) =
  if p.watchNew:
    repo.markWatchSeen(p.id)
    for it in d.sc.items.mitems:
      if it.id == p.id: it.watchNew = false
    d.refreshSide()
    d.refreshInfo()

# ---- actions ----------------------------------------------------------------------------------------------------

proc afterDisk(d: DeskWindow, changedFlag: bool) =
  if changedFlag: d.loadWindow()
  d.detailPaper()

proc openPdfP(d: DeskWindow, p: PaperItem) =
  if p.id == 0: return
  d.markSeen(p)
  let (msg, disk) = openPdf(p)
  d.afterDisk(disk)
  d.say msg

proc openPdfOf(d: DeskWindow, row: int) = d.openPdfP(d.freshPaper(row))

proc revealP(d: DeskWindow, p: PaperItem) =
  if p.id == 0: return
  d.markSeen(p)
  let (msg, disk) = revealPdf(p)
  d.afterDisk(disk)
  d.say msg

proc revealOf(d: DeskWindow, row: int) = d.revealP(d.freshPaper(row))

proc openDetails(d: DeskWindow, row: int) =
  let p = d.freshPaper(row)
  if p.id == 0: return
  d.markSeen(p)
  d.st.selected = row
  d.st.detailOpen = true
  d.st.detailId = p.id
  d.st.detailScroll = 0
  d.detailPaper()
  d.invalidate()

proc closeDetails(d: DeskWindow) =
  d.st.detailOpen = false
  d.st.detailId = 0
  d.invalidate()

proc openSource(d: DeskWindow, p: PaperItem) =
  let url = sourceUrl(p)
  if url.len == 0: d.say "für dieses Paper gibt es keine Quelle"
  else:
    openUrl(url)
    d.say "Quelle im Browser geöffnet"

proc setClipboard(d: DeskWindow, text: string) =
  if d.dry:
    d.clipLog.add text
    return
  if OpenClipboard(d.hwnd) == 0: return
  discard EmptyClipboard()
  let w = newWideCString(text)
  let n = (wlen(w) + 1) * 2
  let mem = GlobalAlloc(GMEM_MOVEABLE, SIZE_T(n))
  if mem != 0:
    let p = GlobalLock(mem)
    copyMem(p, wptr(w), n)
    discard GlobalUnlock(mem)
    discard SetClipboardData(CF_UNICODETEXT, mem)
  discard CloseClipboard()

proc contextMenu(d: DeskWindow, row: int, sx, sy: int32) =
  let p = d.freshPaper(row)
  if p.id == 0: return
  let m = CreatePopupMenu()
  discard AppendMenuW(m, MF_STRING, CmOpen, if p.isPdfDownloaded: "PDF öffnen" else: "PDF laden und öffnen")
  discard AppendMenuW(m, MF_STRING, CmFolder, "Im Ordner zeigen")
  discard AppendMenuW(m, MF_STRING, CmDetails, "Details")
  discard AppendMenuW(m, MF_SEPARATOR, 0, nil)
  if p.watchNew: discard AppendMenuW(m, MF_STRING, CmSeen, "Als gesehen markieren")
  discard AppendMenuW(m, MF_STRING, CmCopyTitle, "Titel kopieren")
  if idLabel(p).len > 0: discard AppendMenuW(m, MF_STRING, CmCopyId, "ID / DOI kopieren")
  if sourceUrl(p).len > 0: discard AppendMenuW(m, MF_STRING, CmSource, "Quelle im Browser")
  d.menuShown = true
  let cmd = if d.dry: d.menuChoice
            else: int(TrackPopupMenu(m, TPM_RETURNCMD or TPM_RIGHTBUTTON, sx, sy, 0, d.hwnd, nil))
  discard DestroyMenu(m)
  case cmd
  of CmOpen: d.openPdfOf(row)
  of CmFolder: d.revealOf(row)
  of CmDetails: d.openDetails(row)
  of CmSeen:
    d.markSeen(p)
    d.say "als gesehen markiert"
  of CmCopyTitle:
    d.setClipboard(p.title)
    d.say "Titel kopiert"
  of CmCopyId:
    d.setClipboard(if p.doi.len > 0: p.doi else: p.arxivId)
    d.say "ID kopiert"
  of CmSource: d.openSource(p)
  else: discard

proc askYesNo(d: DeskWindow, text: string): bool =
  if d.dry: return d.askAnswer
  MessageBoxW(d.hwnd, text, "PaperDesk", MB_YESNO or MB_ICONQUESTION) == IDYES

proc saveTopicFromDialog*(d: DeskWindow, t: Topic, isNew: bool): string =
  ## OK in the topic dialog: "" when the topic was saved (the dialog closes), else the reason (shown in the dialog).
  let (ok, msg) = saveTopic(t, isNew)
  if not ok: return msg
  d.filtersChanged()                              # the matches of the shown topic may have changed
  d.refreshInfo()
  d.say msg

proc openTopicDialog(d: DeskWindow, t: Topic, isNew: bool) =
  if d.dry:
    d.topicAsked = (t, isNew, d.topicAsked.count + 1)
    return
  var cats: seq[string]
  for c in d.catInfo: cats.add c.category
  showTopicDialog(d.hwnd, t, isNew, cats, proc (t: Topic): string = d.saveTopicFromDialog(t, isNew))

proc editTopic(d: DeskWindow, name: string, extraTerm = "") =
  for t in watched:
    if t.name.toLowerAscii == name.toLowerAscii:
      var t = t
      if extraTerm.len > 0: t.terms = parseTerms((t.terms & extraTerm).join("\n"))
      d.openTopicDialog(t, isNew = false)
      return

proc watchClicked(d: DeskWindow) =
  ## ★ Beobachten: the chosen topic opens for editing, otherwise a new one; the search is the first / another keyword.
  let search = strutils.splitWhitespace(d.st.search).join(" ")
  if d.st.topic.len > 0 and d.st.topic != "*":
    d.editTopic(d.st.topic, search)
  else:
    d.openTopicDialog(Topic(name: cleanTopicName(search), terms: (if search.len > 0: @[search] else: @[]),
                            category: d.st.category), isNew = true)

proc dropTopicAsk(d: DeskWindow, idx: int) =
  if idx notin 0 ..< d.topicInfo.len: return
  let name = d.topicInfo[idx].name
  if not d.askYesNo("Thema '" & name & "' nicht mehr beobachten?"): return
  dropTopic(name)
  if d.st.topic == name: d.st.topic = ""
  d.filtersChanged()
  d.say "Thema '" & name & "' wird nicht mehr beobachtet"

proc setTopic(d: DeskWindow, name: string) =
  d.st.topic = if d.st.topic == name: "" else: name
  if name == "": d.st.topic = ""
  d.filtersChanged()

proc click(d: DeskWindow, h: Hit) =
  case h.kind
  of hkNone, hkDetailBody, hkSearch: discard
  of hkOverlay: d.st.helpOpen = false
  of hkSideAll: d.setTopic("")
  of hkSideWatched: d.setTopic("*")
  of hkSideTopic: d.setTopic(d.topicInfo[h.idx].name)
  of hkSideTopicDel: d.dropTopicAsk(h.idx)
  of hkSideNewTopic: d.openTopicDialog(Topic(), isNew = true)
  of hkSideCat:
    let c = d.catInfo[h.idx].category
    d.st.category = if d.st.category == c: "" else: c
    d.filtersChanged()
  of hkSearchClear:
    discard d.st.clearSearch()
    d.filtersChanged()
  of hkChipPdf:
    d.st.onlyPdf = not d.st.onlyPdf
    d.filtersChanged()
  of hkChipScore:
    d.st.score50 = not d.st.score50
    d.filtersChanged()
  of hkChipNew:
    d.st.onlyNew = not d.st.onlyNew
    d.filtersChanged()
  of hkSortNewest, hkSortBest:
    d.st.sortBest = h.kind == hkSortBest
    d.filtersChanged()
  of hkWatch: d.watchClicked()
  of hkFeeds:
    if d.dry: d.feedsOpened = true
    else: showFeedSettings(d.hwnd, proc () = d.reload())
  of hkHelp: d.st.helpOpen = true
  of hkTheme:
    d.applyTheme(nextMode(d.themeMode))
    if not d.dry: saveSetting(configPath(), "theme", %($d.themeMode))
  of hkCard: d.st.selected = h.idx
  of hkCardOpen:
    d.st.selected = h.idx
    d.openPdfOf(h.idx)
  of hkCardFolder:
    d.st.selected = h.idx
    d.revealOf(h.idx)
  of hkCardDetails: d.openDetails(h.idx)
  of hkScrollbar: discard                      # handled by the mouse-down code (needs the position)
  of hkDetailOpen: d.openPdfP(repo.loadDetail(d.st.detailId))
  of hkDetailFolder: d.revealP(repo.loadDetail(d.st.detailId))
  of hkDetailSource: d.openSource(d.sc.detail)
  of hkDetailClose: d.closeDetails()
  d.invalidate()

# ---- painting and layout ----------------------------------------------------------------------------------------

proc paint(d: DeskWindow) =
  var t0: int64
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr t0))
  let c = d.canvas
  d.sc.hint = hintFor(d.st.hover.kind)
  c.beginDraw()
  c.paintDesk(d.fonts, d.st, d.sc, d.wDip, d.hDip)
  if c.endDraw() == RecreateTarget:
    c.recreate()
    d.invalidate()
  d.lastPaintMs = qpcMs(t0)
  if d.pendingShow != 0:
    d.firstPaintMs = qpcMs(d.pendingShow)
    d.pendingShow = 0

proc resizeTarget(d: DeskWindow) =
  var r: RECT
  discard GetClientRect(d.hwnd, addr r)
  d.canvas.resize(r.right.int, r.bottom.int, d.dpi)
  d.st.clampScroll(d.wDip, d.hDip)
  d.refreshSide()
  d.checkWindow()

proc typedText(wParam: WPARAM): string =
  ## A WM_CHAR code unit as UTF-8 ("" for control characters and lone surrogates).
  let cp = int(wParam)
  if cp < 32 or cp == 127 or cp in 0xD800 .. 0xDFFF: "" else: $Rune(cp)

proc dipOf(d: DeskWindow, lParam: LPARAM): tuple[x, y: float32] =
  (float32(GET_X_LPARAM(lParam)) * 96'f32 / d.dpi, float32(GET_Y_LPARAM(lParam)) * 96'f32 / d.dpi)

proc hitAt(d: DeskWindow, x, y: float32): Hit = d.st.hitTest(x, y, d.wDip, d.hDip, d.sc.side)

proc searchEdited(d: DeskWindow) =
  d.filtersChanged()

proc onChar(d: DeskWindow, wParam: WPARAM) =
  let t = typedText(wParam)
  if d.st.helpOpen: return
  if d.st.searchFocus:
    if t.len > 0:
      d.st.insertText(t)
      d.searchEdited()
    elif wParam == 8:
      if d.st.backspace(): d.searchEdited()
    elif wParam == 13:
      d.st.searchFocus = false
    d.invalidate()
  elif t == "?":
    d.st.helpOpen = true
    d.invalidate()
  elif t.len > 0 and t != " ":                  # typing anywhere starts a search
    d.st.searchFocus = true
    d.st.insertText(t)
    d.searchEdited()
    d.invalidate()

proc onKey(d: DeskWindow, vk: int) =
  let ctrl = (GetKeyState(VK_CONTROL) and 0x8000) != 0
  if d.st.helpOpen:
    d.st.helpOpen = false
    d.invalidate()
    return
  if ctrl and vk == int('F'):
    d.st.searchFocus = true
    d.invalidate()
    return
  if vk == VK_ESCAPE:
    if d.st.detailOpen: d.closeDetails()
    elif d.st.searchFocus: d.st.searchFocus = false
    d.invalidate()
    return
  let (w, h) = (d.wDip, d.hDip)
  if d.st.searchFocus:
    case vk
    of VK_LEFT: d.st.caretLeft()
    of VK_RIGHT: d.st.caretRight()
    of VK_HOME: d.st.caret = 0
    of VK_END: d.st.caret = d.st.search.len
    of VK_DELETE:
      if d.st.deleteForward(): d.searchEdited()
    of VK_DOWN, VK_UP, VK_NEXT, VK_PRIOR: d.st.searchFocus = false       # the list takes over
    else: discard
    d.invalidate()
    if d.st.searchFocus: return
  case vk
  of VK_DOWN: d.st.moveSelection(1, w, h)
  of VK_UP: d.st.moveSelection(-1, w, h)
  of VK_NEXT: d.st.scrollBy(listArea(w, h).h - Pitch, w, h)
  of VK_PRIOR: d.st.scrollBy(-(listArea(w, h).h - Pitch), w, h)
  of VK_HOME: d.st.scrollY = 0
  of VK_END: d.st.scrollY = d.st.maxScroll(w, h)
  of VK_RETURN:
    if d.st.selected >= 0: d.openPdfOf(d.st.selected)
  else: return
  d.checkWindow()
  d.invalidate()

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let d = inst
  if d == nil or d.canvas == nil: return DefWindowProcW(hwnd, msg, wParam, lParam)
  if msg >= WM_APP or (msg == WM_TIMER and wParam != TimerTrim and wParam != TimerStatus):
    if handleMessage(msg, wParam): return 0
  case msg
  of WM_PAINT:
    var ps: PAINTSTRUCT
    discard BeginPaint(hwnd, addr ps)
    if d.canvas.ready: d.paint()
    discard EndPaint(hwnd, addr ps)
    discard SetTimer(hwnd, TimerTrim, 3000, nil)   # idle footprint: give the pages back 3 s after the last frame
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SETTINGCHANGE:
    if d.themeMode == tmAuto and isThemeChange(lParam): d.applyTheme(tmAuto)   # Windows switched its app colours
    return 0
  of WM_GETMINMAXINFO:
    let mm = cast[ptr MINMAXINFO](lParam)
    mm.ptMinTrackSize = POINT(x: LONG(MinWidthPx.float32 * d.dpi / 96), y: LONG(MinHeightPx.float32 * d.dpi / 96))
    return 0
  of WM_TIMER:
    if wParam == TimerTrim:
      discard KillTimer(hwnd, TimerTrim)
      discard emptyWorkingSet(GetCurrentProcess())
    elif wParam == TimerStatus:
      discard KillTimer(hwnd, TimerStatus)
      d.status = ""
      d.sc.status = ""
      d.invalidate()
    return 0
  of WM_SIZE:
    if wParam != SIZE_MINIMIZED:
      d.resizeTarget()
      d.invalidate()
    return 0
  of WmDpiChanged:
    d.dpi = float32(HIWORD(wParam))
    let r = cast[ptr RECT](lParam)
    discard SetWindowPos(hwnd, 0, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER or SWP_NOACTIVATE)
    d.resizeTarget()
    return 0
  of WM_CHAR:
    d.onChar(wParam)
    return 0
  of WM_KEYDOWN:
    d.onKey(int(wParam))
    return 0
  of WM_SETCURSOR:
    if LOWORD(lParam) == HTCLIENT:
      let cur = if d.st.dragging or isClickable(d.st.hover.kind): IDC_HAND
                elif d.st.hover.kind == hkSearch: IDC_IBEAM
                else: IDC_ARROW
      discard SetCursor(LoadCursorW(0, cur))
      return 1
  of WM_MOUSELEAVE:
    d.tracking = false
    if d.st.hover.kind != hkNone:
      d.st.hover = Hit()
      d.invalidate()
    return 0
  of WM_MOUSEMOVE:
    let (x, y) = d.dipOf(lParam)
    if not d.tracking:
      var te = TTRACKMOUSEEVENT(cbSize: DWORD(sizeof(TTRACKMOUSEEVENT)), dwFlags: TME_LEAVE, hwndTrack: hwnd)
      discard TrackMouseEvent(addr te)
      d.tracking = true
    if d.st.dragging:
      d.st.scrollFromThumb(y, d.wDip, d.hDip)
      d.checkWindow()
      d.invalidate()
      return 0
    let h = d.hitAt(x, y)
    if h != d.st.hover:
      d.st.hover = h
      d.invalidate()
    return 0
  of WM_MOUSEWHEEL:
    if d.st.helpOpen: return 0
    let notches = float32(GET_WHEEL_DELTA_WPARAM(wParam)) / 120'f32
    var pt = POINT(x: LONG(GET_X_LPARAM(lParam)), y: LONG(GET_Y_LPARAM(lParam)))     # wheel coordinates are screen coordinates
    discard ScreenToClient(hwnd, addr pt)
    let x = float32(pt.x) * 96'f32 / d.dpi
    if d.st.detailOpen and x >= d.wDip - DetailsW:
      d.st.detailScroll = clamp(d.st.detailScroll - notches * 40, 0'f32, d.st.maxDetailScroll(d.wDip, d.hDip))
    else:
      d.st.scrollBy(-notches * WheelPx, d.wDip, d.hDip)
      d.checkWindow()
    d.invalidate()
    return 0
  of WM_LBUTTONDOWN, WM_LBUTTONDBLCLK:
    let (x, y) = d.dipOf(lParam)
    let h = d.hitAt(x, y)
    let dbl = msg == WM_LBUTTONDBLCLK
    if d.st.detailOpen and not d.st.helpOpen and h.kind notin {hkDetailOpen, hkDetailFolder, hkDetailSource, hkDetailClose,
                                                               hkDetailBody}:
      d.closeDetails()                            # a click outside the overlay only closes it
      return 0
    if dbl and h.kind in {hkCardOpen, hkCardFolder, hkCardDetails, hkSideTopicDel, hkDetailOpen, hkDetailFolder,
                          hkDetailSource, hkDetailClose, hkWatch}:
      return 0                                    # the first click of the pair already did it
    if dbl and h.kind == hkSideTopic:              # the first click chose it (or toggled it off): edit it
      let name = d.topicInfo[h.idx].name
      if d.st.topic != name: d.setTopic(name)
      d.editTopic(name)
      d.invalidate()
      return 0
    if dbl and h.kind == hkCard:
      d.st.selected = h.idx
      d.openPdfOf(h.idx)
      d.invalidate()
      return 0
    d.st.searchFocus = h.kind == hkSearch or (d.st.searchFocus and h.kind == hkOverlay)
    if h.kind == hkSearch: d.st.caret = d.st.search.len
    if h.kind == hkScrollbar:
      let th = d.st.thumbRect(d.wDip, d.hDip)
      d.st.dragGrab = if y >= th.y and y < th.y + th.h: y - th.y else: th.h / 2
      d.st.dragging = true
      d.st.scrollFromThumb(y, d.wDip, d.hDip)
      d.checkWindow()
      discard SetCapture(hwnd)
      d.invalidate()
      return 0
    d.click(h)
    return 0
  of WM_LBUTTONUP:
    if d.st.dragging:
      d.st.dragging = false
      discard ReleaseCapture()
      d.invalidate()
    return 0
  of WM_RBUTTONUP:
    let (x, y) = d.dipOf(lParam)
    let h = d.hitAt(x, y)
    if h.kind in {hkCard, hkCardOpen, hkCardFolder, hkCardDetails}:
      d.st.selected = h.idx
      d.invalidate()
      var pt = POINT(x: LONG(GET_X_LPARAM(lParam)), y: LONG(GET_Y_LPARAM(lParam)))
      discard ClientToScreen(hwnd, addr pt)
      d.contextMenu(h.idx, pt.x, pt.y)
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
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.lpszClassName = cls
  discard RegisterClassExW(addr wc)
  result.hwnd = CreateWindowExW(0, cls, newWideCString("PaperDesk"), WS_OVERLAPPEDWINDOW,
                                CW_USEDEFAULT, CW_USEDEFAULT, 1360, 860, 0, 0, wc.hInstance, nil)
  if result.hwnd == 0: raise newException(GfxError, "CreateWindowEx failed")
  result.dpi = max(getDpiForWindow(result.hwnd), 96'u32).float32
  result.dw = newDWrite()
  result.fonts = makeFonts(result.dw)
  var r: RECT
  discard GetClientRect(result.hwnd, addr r)
  result.canvas = newCanvas(cast[pointer](result.hwnd), r.right.int, r.bottom.int, result.dpi)

proc wire*(d: DeskWindow) =
  ## Connects the host's hooks to this window.
  hostWnd = d.hwnd
  onNewData = proc (added: int) =
    let before = d.st.total
    let wasScrolled = d.st.scrollY > 0
    d.reload()
    let delta = d.st.total - before
    if wasScrolled and delta > 0:                 # newest first: keep the user's place instead of the first card
      d.st.selected = (if d.st.selected >= 0: d.st.selected + delta else: d.st.selected)
      d.st.scrollY += delta.float32 * Pitch
      d.st.clampScroll(d.wDip, d.hDip)
      d.loadWindow()
  onReload = proc () = d.reload()
  onChanged = proc () = d.refreshInfo()
  onStatus = proc (msg: string) = d.say msg
  onDataChanged = proc () =
    d.loadWindow()
    d.detailPaper()

proc show*(d: DeskWindow, maximized = true) =
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr d.pendingShow))
  discard ShowWindow(d.hwnd, if maximized: SW_SHOWMAXIMIZED else: SW_SHOWNORMAL)
  discard UpdateWindow(d.hwnd)

proc destroy*(d: DeskWindow) = d.canvas.destroy()

proc dpi*(d: DeskWindow): float32 = d.dpi
proc widthDip*(d: DeskWindow): float32 = d.wDip
proc heightDip*(d: DeskWindow): float32 = d.hDip
