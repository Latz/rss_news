## NewsGist (Windows): news articles from EchoChamber's matrix.db with a compression slider (100% -> 10%).
## Deterministic extractive summarisation, no models; see ../../common/src/newsgist. The page text of the selected
## article is fetched on a worker thread (feedcore + WinHTTP) and cached; until it arrives the stored excerpt is shown.
## Message driven: nothing is drawn or polled unless something changed.
import std/[sets, times, locks]
import winim/lean
import winsys
import newsgist/[repo, gist, scorer, controls]
import ui/view

proc DwmSetWindowAttribute(h: HWND, attribute: DWORD, value: pointer, size: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc SetProcessDpiAwarenessContext(context: HANDLE): WINBOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetDpiForWindow(h: HWND): UINT {.stdcall, dynlib: "user32.dll", importc.}

const
  WM_DPICHANGED = 0x02E0
  WM_FETCHED = WM_APP + 2
  WheelStep = 60'f32

type
  Source = enum srStored, srFull

  FetchJob = tuple[url: string, hwnd: int]

var
  gHwnd: HWND
  rows: seq[ArticleRow]
  sel = 0
  analysis: Analysis
  source = srStored
  fetchFailed = false
  loadError = ""
  vm: ViewModel
  dragging = false
  paintFailures = 0
  inflight = initHashSet[string]()
  threads: seq[ref Thread[FetchJob]]
  resLock: Lock
  resQueue {.guard: resLock.}: seq[tuple[url, text: string]]

initLock(resLock)

proc loInt(value: uint64): int = int(cast[int16](uint16(value and 0xFFFF'u64)))
proc hiInt(value: uint64): int = int(cast[int16](uint16((value shr 16) and 0xFFFF'u64)))

proc redraw() = InvalidateRect(gHwnd, nil, FALSE)

proc stamp(timestamp: int64): string =
  if timestamp <= 0: "" else: fromUnix(timestamp).local.format("dd.MM. HH:mm")

proc rebuild() =
  ## Refreshes everything the view shows from the current article, text and ratio.
  if rows.len == 0:
    vm.headline = "NewsGist"
    vm.byline = ""
    vm.body = if loadError.len > 0: loadError
              else: "No articles found in matrix.db. Start EchoChamber or the feed daemon first."
    vm.barInfo = ""
    return
  let row = rows[sel]
  let n = analysis.sents.len
  vm.headline = row.title
  var info = row.domain
  if row.publishedAt > 0: info.add " · " & stamp(row.publishedAt)
  case source
  of srFull: info.add " · full text"
  of srStored:
    info.add " · stored excerpt"
    if row.url in inflight: info.add " (loading full text…)"
    elif fetchFailed: info.add " (full text unavailable)"
  vm.byline = info
  vm.body = if n == 0: "This article has no stored text." else: render(analysis, vm.ratio)
  vm.barInfo = if n == 0: "" else: $keepCount(n, vm.ratio) & " of " & $n & " sentences"

proc fetchWorker(job: FetchJob) {.thread.} =
  let text = fetchFullText(job.url)
  if text.len > 0: storeText(cachePath(), job.url, text, getTime().toUnix)
  {.cast(gcsafe).}:
    withLock resLock:
      resQueue.add (job.url, text)
  PostMessageW(HWND(job.hwnd), UINT(WM_FETCHED), 0, 0)

proc startFetch(url: string) =
  if url.len == 0 or url in inflight: return
  inflight.incl url
  var fetchThread = new Thread[FetchJob]
  createThread(fetchThread[], fetchWorker, (url, int(gHwnd)))
  threads.add fetchThread

proc ensureVisible() =
  let visible = rowsVisible()
  if sel < vm.firstRow: vm.firstRow = sel
  elif sel >= vm.firstRow + visible: vm.firstRow = sel - visible + 1
  vm.firstRow = max(0, min(vm.firstRow, max(0, rows.len - visible)))

proc selectArticle(i: int) =
  if rows.len == 0: return
  sel = clamp(i, 0, rows.len - 1)
  vm.selected = sel
  vm.bodyScroll = 0
  fetchFailed = false
  let row = rows[sel]
  let cached = cachedText(cachePath(), row.url)
  if cached.len > 0:
    source = srFull
    analysis = analyze(cached, row.title)
  else:
    source = srStored
    analysis = analyze(if row.content.len > 0: row.content else: row.teaser, row.title)
    startFetch(row.url)
  ensureVisible()
  rebuild()
  redraw()

proc loadRows() =
  loadError = ""
  try:
    rows = listArticles(matrixPath())
  except CatchableError as e:
    rows = @[]
    loadError = "Cannot read " & matrixPath() & "\n\n" & e.msg
  vm.rows.setLen 0
  for row in rows:
    vm.rows.add Row(title: row.title, sub: (if row.domain.len > 0: row.domain & " · " else: "") & stamp(row.publishedAt))
  vm.firstRow = 0
  if rows.len > 0: selectArticle(0) else: rebuild()

proc setRatio(ratio: float) =
  if ratio == vm.ratio: return
  vm.ratio = ratio
  rebuild()
  redraw()

proc onFetched() =
  var done: seq[tuple[url, text: string]]
  withLock resLock:
    done = move resQueue
  for (url, text) in done:
    inflight.excl url
    if rows.len > 0 and url == rows[sel].url:
      if text.len > 0:
        source = srFull
        analysis = analyze(text, rows[sel].title)
      else:
        fetchFailed = true
  rebuild()
  redraw()

proc refreshTheme() =
  let darkOn = systemUsesDark()
  setDark(darkOn)
  var flag: DWORD = if darkOn: 1 else: 0
  discard DwmSetWindowAttribute(gHwnd, 20, addr flag, 4)

proc keyOf(virtualKey: int): NavKey =
  case virtualKey
  of VK_LEFT: nkLeft
  of VK_RIGHT: nkRight
  of VK_PRIOR: nkPgUp
  of VK_NEXT: nkPgDn
  of VK_HOME: nkHome
  of VK_END: nkEnd
  of VK_UP: nkUp
  of VK_DOWN: nkDown
  else: nkNone

proc sliderHit(x, y: float32): bool =
  let geometry = geom()
  inBar(y) and x >= geometry.trackL - 14 * scale and x <= geometry.trackR + 14 * scale

proc ratioFromPointer(x: float32): float =
  let geometry = geom()
  ratioAt(x, geometry.trackL, geometry.trackR)

proc paint() =
  if not renderView(vm):
    inc paintFailures
    if paintFailures < 4: redraw()                       # the device is rebuilt by the next frame
    return
  paintFailures = 0
  let maxScroll = max(0'f32, vm.contentH - vm.viewH)
  if vm.bodyScroll > maxScroll:                          # content got shorter (higher compression)
    vm.bodyScroll = maxScroll
    redraw()

proc wndProc(h: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if gHwnd == 0: gHwnd = h                               # messages arrive during CreateWindowEx already
  case msg
  of WM_PAINT:
    ValidateRect(h, nil)
    paint()
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    let w = int(LOWORD(lParam))
    let high = int(HIWORD(lParam))
    if w > 0 and high > 0:
      resizeView(w, high)
      ensureVisible()
      redraw()
    return 0
  of WM_FETCHED:
    onFetched()
    return 0
  of WM_LBUTTONDOWN:
    SetFocus(h)
    let x = float32(loInt(cast[uint64](lParam)))
    let y = float32(hiInt(cast[uint64](lParam)))
    if sliderHit(x, y):
      dragging = true
      SetCapture(h)
      setRatio(ratioFromPointer(x))
    elif inList(x, y):
      let rowIndex = rowAt(x, y)
      if rowIndex >= 0 and vm.firstRow + rowIndex < rows.len: selectArticle(vm.firstRow + rowIndex)
    return 0
  of WM_MOUSEMOVE:
    if dragging and (wParam and MK_LBUTTON) != 0:
      setRatio(ratioFromPointer(float32(loInt(cast[uint64](lParam)))))
    return 0
  of WM_LBUTTONUP:
    if dragging:
      dragging = false
      ReleaseCapture()
    return 0
  of WM_MOUSEWHEEL:
    var point = POINT(x: int32(loInt(cast[uint64](lParam))), y: int32(hiInt(cast[uint64](lParam))))
    ScreenToClient(h, addr point)
    let notches = float(hiInt(uint64(wParam))) / 120
    let x = float32(point.x)
    let y = float32(point.y)
    if inBar(y):
      setRatio(ratioForWheel(vm.ratio, notches))
    elif inList(x, y):
      vm.firstRow = max(0, min(vm.firstRow - int(notches * 3), max(0, rows.len - rowsVisible())))
      redraw()
    else:
      let maxScroll = max(0'f32, vm.contentH - vm.viewH)
      vm.bodyScroll = clamp(vm.bodyScroll - float32(notches) * WheelStep * scale, 0, maxScroll)
      redraw()
    return 0
  of WM_KEYDOWN:
    let key = keyOf(int(wParam))
    case key
    of nkLeft, nkRight, nkPgUp, nkPgDn, nkHome, nkEnd: setRatio(ratioForKey(vm.ratio, key))
    of nkUp, nkDown: selectArticle(moveSelection(sel, rows.len, key))
    else:
      if int(wParam) == VK_F5: loadRows()
    return 0
  of WM_SETTINGCHANGE:
    refreshTheme()
    redraw()
    return 0
  of WM_DPICHANGED:
    setDpiScale(float32(HIWORD(wParam)) / 96)
    let rect = cast[ptr RECT](lParam)
    SetWindowPos(h, 0, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOZORDER or SWP_NOACTIVATE)
    redraw()
    return 0
  of WM_DESTROY:
    shutdownView()
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(h, msg, wParam, lParam)

proc main() =
  discard SetProcessDpiAwarenessContext(cast[HANDLE](-4))
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(windowClass))
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = GetModuleHandleW(nil)
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  windowClass.lpszClassName = L"NewsGistWnd"
  RegisterClassExW(addr windowClass)
  gHwnd = CreateWindowExW(WS_EX_NOREDIRECTIONBITMAP, windowClass.lpszClassName, L"NewsGist", WS_OVERLAPPEDWINDOW,
    CW_USEDEFAULT, CW_USEDEFAULT, 1100, 720, 0, 0, windowClass.hInstance, nil)
  let dpiScale = float32(GetDpiForWindow(gHwnd)) / 96
  SetWindowPos(gHwnd, 0, 0, 0, int32(1100 * dpiScale), int32(720 * dpiScale), SWP_NOMOVE or SWP_NOZORDER)
  vm.ratio = 1.0
  if not initView(gHwnd, dpiScale, systemUsesDark()):
    MessageBoxW(0, "Direct2D / DirectWrite is not available.", "NewsGist", MB_ICONERROR)
    return
  refreshTheme()
  loadRows()
  ShowWindow(gHwnd, SW_SHOWNORMAL)
  UpdateWindow(gHwnd)
  var message: MSG
  while GetMessageW(addr message, 0, 0, 0) > 0:
    TranslateMessage(addr message)
    DispatchMessageW(addr message)

main()
