## NewsGist (Windows): news articles from EchoChamber's matrix.db with a compression slider (100% -> 10%).
## Deterministic extractive summarisation, no models; see ../../common/src/newsgist. The page text of the selected
## article is fetched on a worker thread (feedcore + WinHTTP) and cached; until it arrives the stored excerpt is shown.
## Message driven: nothing is drawn or polled unless something changed.
import std/[sets, times, locks]
import winim/lean
import winsys
import newsgist/[repo, gist, scorer, controls]
import ui/view

proc DwmSetWindowAttribute(h: HWND, a: DWORD, p: pointer, sz: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc SetProcessDpiAwarenessContext(c: HANDLE): WINBOOL {.stdcall, dynlib: "user32.dll", importc.}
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

proc loInt(v: uint64): int = int(cast[int16](uint16(v and 0xFFFF'u64)))
proc hiInt(v: uint64): int = int(cast[int16](uint16((v shr 16) and 0xFFFF'u64)))

proc redraw() = InvalidateRect(gHwnd, nil, FALSE)

proc stamp(t: int64): string =
  if t <= 0: "" else: fromUnix(t).local.format("dd.MM. HH:mm")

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
  var th = new Thread[FetchJob]
  createThread(th[], fetchWorker, (url, int(gHwnd)))
  threads.add th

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
  for r in rows:
    vm.rows.add Row(title: r.title, sub: (if r.domain.len > 0: r.domain & " · " else: "") & stamp(r.publishedAt))
  vm.firstRow = 0
  if rows.len > 0: selectArticle(0) else: rebuild()

proc setRatio(r: float) =
  if r == vm.ratio: return
  vm.ratio = r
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

proc keyOf(vk: int): NavKey =
  case vk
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
  let g = geom()
  inBar(y) and x >= g.trackL - 14 * scale and x <= g.trackR + 14 * scale

proc ratioFromPointer(x: float32): float =
  let g = geom()
  ratioAt(x, g.trackL, g.trackR)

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

proc wndProc(h: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  if gHwnd == 0: gHwnd = h                               # messages arrive during CreateWindowEx already
  case msg
  of WM_PAINT:
    ValidateRect(h, nil)
    paint()
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    let w = int(LOWORD(lp))
    let hh = int(HIWORD(lp))
    if w > 0 and hh > 0:
      resizeView(w, hh)
      ensureVisible()
      redraw()
    return 0
  of WM_FETCHED:
    onFetched()
    return 0
  of WM_LBUTTONDOWN:
    SetFocus(h)
    let x = float32(loInt(cast[uint64](lp)))
    let y = float32(hiInt(cast[uint64](lp)))
    if sliderHit(x, y):
      dragging = true
      SetCapture(h)
      setRatio(ratioFromPointer(x))
    elif inList(x, y):
      let r = rowAt(x, y)
      if r >= 0 and vm.firstRow + r < rows.len: selectArticle(vm.firstRow + r)
    return 0
  of WM_MOUSEMOVE:
    if dragging and (wp and MK_LBUTTON) != 0:
      setRatio(ratioFromPointer(float32(loInt(cast[uint64](lp)))))
    return 0
  of WM_LBUTTONUP:
    if dragging:
      dragging = false
      ReleaseCapture()
    return 0
  of WM_MOUSEWHEEL:
    var pt = POINT(x: int32(loInt(cast[uint64](lp))), y: int32(hiInt(cast[uint64](lp))))
    ScreenToClient(h, addr pt)
    let notches = float(hiInt(uint64(wp))) / 120
    let x = float32(pt.x)
    let y = float32(pt.y)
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
    let key = keyOf(int(wp))
    case key
    of nkLeft, nkRight, nkPgUp, nkPgDn, nkHome, nkEnd: setRatio(ratioForKey(vm.ratio, key))
    of nkUp, nkDown: selectArticle(moveSelection(sel, rows.len, key))
    else:
      if int(wp) == VK_F5: loadRows()
    return 0
  of WM_SETTINGCHANGE:
    refreshTheme()
    redraw()
    return 0
  of WM_DPICHANGED:
    setDpiScale(float32(HIWORD(wp)) / 96)
    let rc = cast[ptr RECT](lp)
    SetWindowPos(h, 0, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, SWP_NOZORDER or SWP_NOACTIVATE)
    redraw()
    return 0
  of WM_DESTROY:
    shutdownView()
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(h, msg, wp, lp)

proc main() =
  discard SetProcessDpiAwarenessContext(cast[HANDLE](-4))
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(wc))
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.lpszClassName = L"NewsGistWnd"
  RegisterClassExW(addr wc)
  gHwnd = CreateWindowExW(WS_EX_NOREDIRECTIONBITMAP, wc.lpszClassName, L"NewsGist", WS_OVERLAPPEDWINDOW,
    CW_USEDEFAULT, CW_USEDEFAULT, 1100, 720, 0, 0, wc.hInstance, nil)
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
  var m: MSG
  while GetMessageW(addr m, 0, 0, 0) > 0:
    TranslateMessage(addr m)
    DispatchMessageW(addr m)

main()
