## DevFeed entry point: Win32 window + message loop (blocks in GetMessage,
## so the process uses no CPU while idle).
import std/[tables, monotimes, times, strutils, os]
import winim/lean
import platform/gfx, model/[types, demo], ui/[workspace, theme], store/db, net/[fetcher, feedparse]
import feedlink
from feedadapter import drainDaemonRows
from feedbackend import FeedMode, DaemonSetting, fmBuiltin, fmDaemon, dsAuto, dsNever
import daemonfeed

proc SetProcessDpiAwarenessContext(context: pointer): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc GetDpiForWindow(h: HWND): uint32 {.stdcall, dynlib: "user32.dll", importc.}

const
  WM_DPICHANGED = 0x02E0
  WM_FEEDLINK = 0x8002      # WM_APP + 2
  timerFirstRefresh = 1
  timerAutoRefresh = 2
  defaultFeeds = [
    ("https://martinfowler.com/feed.atom", "martin-fowler.atom", "atom", "tech-blogs"),
    ("https://go.dev/blog/feed.atom", "go-blog.atom", "atom", "tech-blogs"),
    ("https://nim-lang.org/feed.xml", "nim-lang.atom", "atom", "tech-blogs"),
    ("https://www.cisa.gov/cybersecurity-advisories/all.xml", "cisa-advisories.xml", "xml", "security"),
    ("https://github.com/nim-lang/Nim/releases.atom", "nim-releases.atom", "atom", "releases"),
    ("https://github.com/VSCodium/vscodium/releases.atom", "vscodium.atom", "atom", "releases"),
  ]

var
  g: Gfx
  ws: Workspace
  database: Db
  haveDb = false
  feedMeta: Table[string, FeedRow]
  gfxOk = false
  t0: MonoTime
  phases: string
  firstPaintLogged = false
  autoRefresh = true
  daemonRowid = 0'i64       # last feeds.db row taken over

proc lap(name: string) =
  phases &= name & "=" & $inMilliseconds(getMonoTime() - t0) & "ms "

proc redraw(hwnd: HWND) = InvalidateRect(hwnd, nil, FALSE)

# -------------------------------------------------------------- data model ---

proc insertFeed(folder: var FeedFolder, parts: seq[string], idx: int, url: string) =
  if idx >= parts.len:
    folder.feedUrls.add url
    return
  for subfolder in folder.subfolders.mitems:
    if subfolder.name == parts[idx]:
      insertFeed(subfolder, parts, idx + 1, url)
      return
  folder.subfolders.add FeedFolder(name: parts[idx])
  insertFeed(folder.subfolders[^1], parts, idx + 1, url)

proc loadModel() =
  ws.st.feeds.clear()
  ws.st.articles.clear()
  feedMeta.clear()
  ws.st.config.rootFolder = FeedFolder(name: "WORKSPACE")
  for feedRow in database.loadFeeds():
    ws.st.feeds[feedRow.url] = Feed(url: feedRow.url, fileName: feedRow.fileName, kind: feedRow.kind)
    feedMeta[feedRow.url] = feedRow
    var parts: seq[string]
    for part in feedRow.folder.split('/'):
      if part.len > 0: parts.add part
    insertFeed(ws.st.config.rootFolder, parts, 0, feedRow.url)
  database.loadArticles(ws.st.articles, ws.st.feeds)

proc refreshAll() =
  if not linkBuiltinActive():           # daemon mode (or the link has not chosen yet): the daemon fetches
    linkRefresh()
    return
  if ws.pendingFetches > 0:
    ws.logLine(llWarn, "refresh skipped: " & $ws.pendingFetches & " fetches still running")
    return
  var jobs: seq[FeedJob]
  for url, meta in feedMeta:
    jobs.add FeedJob(url: url, etag: meta.etag, lastMod: meta.lastMod)
  if jobs.len == 0: return
  ws.pendingFetches = jobs.len
  ws.logLine(llInfo, "$ devfeed refresh --all   (" & $jobs.len & " feeds)")
  enqueue(jobs)

proc onFetched() =
  let now = getTime().toUnix()
  for fetched in drainResults():
    dec ws.pendingFetches
    if fetched.url notin ws.st.feeds: continue
    let feedState = ws.st.feeds[fetched.url]
    if fetched.err.len > 0:
      ws.logLine(llErr, "GET " & fetched.url & "  FAILED: " & fetched.err & "  (" & $fetched.ms & " ms)")
    elif fetched.status == 304:
      ws.logLine(llInfo, "GET " & fetched.url & "  304 Not Modified  ETag hit  " & $fetched.ms & " ms")
      try: database.setFeedCache(fetched.url, feedMeta[fetched.url].etag, feedMeta[fetched.url].lastMod, now)
      except CatchableError: discard
    else:
      try:
        let fresh = database.storeItems(feedState, fetched.parsed.items)
        for article in fresh: ws.st.articles[article.id] = article
        database.setFeedCache(fetched.url, fetched.etag, fetched.lastMod, now, fetched.parsed.kind)
        feedMeta[fetched.url].etag = fetched.etag
        feedMeta[fetched.url].lastMod = fetched.lastMod
        ws.logLine(llOk, "GET " & fetched.url & "  200 OK  " & $fetched.ms & " ms  " &
          formatFloat(fetched.bytes / 1024, ffDecimal, 1) & " KiB  +" & $fresh.len & " new (" &
          $fetched.parsed.items.len & " items)" & (if fetched.etag.len > 0: "  etag=" & fetched.etag[0 ..< min(fetched.etag.len, 12)] else: ""))
      except CatchableError as e:
        ws.logLine(llErr, "store failed for " & fetched.url & ": " & e.msg)
  if ws.pendingFetches <= 0:
    ws.pendingFetches = 0
    ws.logLine(llOk, "refresh complete: " & $ws.st.articles.len & " articles cached")
  ws.rebuildTree()
  ws.rebuildList()

proc onFeedLink() =
  ## Events of the feedlink thread: which way is active, new rows from the daemon, feed-list changes.
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    ws.feedStatus = event.status
    if event.notice.len > 0: ws.logLine(llInfo, event.notice)
    var changed = false
    if event.feedsChanged:
      try:
        for feed in newDaemonFeeds(feedMeta, event.feeds):
          database.addFeed(feed.url, feed.fileName, feed.kind, feed.folder)
          changed = true
      except CatchableError as e: ws.logLine(llErr, "adding daemon feeds failed: " & e.msg)
    if changed: loadModel()
    if event.modeChanged and event.mode == fmBuiltin: refreshAll()   # the own fetching takes over
    # the first daemon event also reads what feeds.db already holds (earlier, acknowledged deliveries)
    if event.newData or (event.modeChanged and event.mode == fmDaemon):
      let (rows, last) = drainDaemonRows(daemonDbPath(), daemonRowid)
      daemonRowid = last
      var added = 0
      var stored = true
      for url, items in groupByFeed(rows):
        if url notin ws.st.feeds: continue
        try:
          let fresh = database.storeItems(ws.st.feeds[url], items)
          for article in fresh: ws.st.articles[article.id] = article
          added += fresh.len
        except CatchableError as e:
          stored = false
          ws.logLine(llErr, "store failed for " & url & ": " & e.msg)
      if added > 0: ws.logLine(llOk, "daemon: +" & $added & " new articles (" & $ws.st.articles.len & " cached)")
      if event.newData and stored: linkAck(event.upTo)   # the articles are in the database: acknowledge exactly that far
      changed = true
    if changed:
      ws.rebuildTree()
      ws.rebuildList()

proc saveState() =
  if not haveDb: return
  try:
    database.kvSet("theme", ws.st.config.themeName)
    database.kvSet("sideW", $ws.st.sidebarWidth)
    database.kvSet("panelH", $ws.st.bottomPanelHeight)
    database.kvSet("panelOpen", $ws.st.isBottomPanelOpen)
    database.kvSet("sideOpen", $ws.sideOpen)
    database.kvSet("listH", $ws.listHdip)
    database.kvSet("tabs", ws.st.openTabs.join(","))
    database.kvSet("activeTab", ws.st.activeTabId)
  except CatchableError: discard

proc loadState() =
  proc num(key: string, default: float32): float32 =
    try: float32(parseFloat(database.kvGet(key))) except ValueError: default
  let theme = database.kvGet("theme")
  for i, themeEntry in themes:
    if themeEntry.name == theme: ws.themeIdx = i
  ws.st.config.themeName = themes[ws.themeIdx].name
  ws.st.sidebarWidth = num("sideW", ws.st.sidebarWidth)
  ws.st.bottomPanelHeight = num("panelH", ws.st.bottomPanelHeight)
  ws.listHdip = num("listH", ws.listHdip)
  ws.st.isBottomPanelOpen = database.kvGet("panelOpen", "true") == "true"
  ws.sideOpen = database.kvGet("sideOpen", "true") == "true"
  let tabs = database.kvGet("tabs")
  if tabs.len > 0: ws.st.openTabs = tabs.split(',')
  ws.st.activeTabId = database.kvGet("activeTab")
  ws.restoreTabs()

# ----------------------------------------------------------------- window ---

proc setCursorFor(kind: int) =
  discard SetCursor(LoadCursor(0, case kind
    of 1: IDC_SIZEWE
    of 2: IDC_SIZENS
    else: IDC_ARROW))

proc clientSize(hwnd: HWND): (uint32, uint32) =
  var rect: RECT
  GetClientRect(hwnd, addr rect)
  (uint32(max(rect.right, 1)), uint32(max(rect.bottom, 1)))

proc modKeys(): (bool, bool) =
  (GetKeyState(VK_CONTROL) < 0, GetKeyState(VK_SHIFT) < 0)

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    BeginPaint(hwnd, addr paintStruct)
    if gfxOk:
      let (w, h) = clientSize(hwnd)
      if g.beginDraw(w, h):
        g.paint(ws)
        g.endDraw()
      if not firstPaintLogged:
        firstPaintLogged = true
        lap("paint")
        ws.logLine(llOk, "startup: " & phases & "(font: " & g.monoFamily & ")")
        ws.logLine(llInfo, "gfx init: " & gfxTimings)
        if haveDb and autoRefresh: SetTimer(hwnd, timerFirstRefresh, 150, nil)
        redraw(hwnd)
    EndPaint(hwnd, addr paintStruct)
    return 0
  of WM_ERASEBKGND:
    return 1
  of WM_SIZE:
    if gfxOk and wParam != SIZE_MINIMIZED:
      let (w, h) = clientSize(hwnd)
      g.resize(w, h)
      ws.resize(float32(w), float32(h))
      redraw(hwnd)
    return 0
  of WM_DPICHANGED:
    let scale = float32(HIWORD(wParam)) / 96
    ws.scale = scale
    g.buildFonts(scale, 13)
    let rect = cast[ptr RECT](lParam)
    SetWindowPos(hwnd, 0, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOZORDER or SWP_NOACTIVATE)
    redraw(hwnd)
    return 0
  of WM_TIMER:
    if wParam == timerFirstRefresh:
      KillTimer(hwnd, timerFirstRefresh)
      # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own
      # fetching when there is no daemon
      startLink(LinkConfig(maxIntervalMinutes: 1440, appId: DaemonAppId, workDir: daemonWorkDir(), intervalMinutes: 30, maxAgeDays: 0,
                           setting: (if database.kvGet("feedDaemon") == "never": dsNever else: dsAuto),
                           feeds: toEntries(feedMeta), hwnd: int(hwnd), msg: WM_FEEDLINK))
      redraw(hwnd)
    elif wParam == timerAutoRefresh:
      refreshAll()
      redraw(hwnd)
    return 0
  of WM_FETCHED:
    onFetched()
    redraw(hwnd)
    return 0
  of WM_FEEDLINK:
    onFeedLink()
    redraw(hwnd)
    return 0
  of WM_MOUSEMOVE:
    let x = float32(GET_X_LPARAM(lParam))
    let y = float32(GET_Y_LPARAM(lParam))
    if ws.mouseMove(x, y): redraw(hwnd)
    return 0
  of WM_SETCURSOR:
    var point: POINT
    GetCursorPos(addr point)
    ScreenToClient(hwnd, addr point)
    let k = ws.cursorKind(float32(point.x), float32(point.y))
    if LOWORD(lParam) == HTCLIENT and k != 0:
      setCursorFor(k)
      return 1
    return DefWindowProc(hwnd, msg, wParam, lParam)
  of WM_LBUTTONDOWN, WM_LBUTTONDBLCLK, WM_RBUTTONDOWN, WM_MBUTTONDOWN:
    SetCapture(hwnd)
    SetFocus(hwnd)
    let btn = if msg == WM_LBUTTONDOWN or msg == WM_LBUTTONDBLCLK: 0 elif msg == WM_RBUTTONDOWN: 1 else: 2
    ws.mouseDown(g, float32(GET_X_LPARAM(lParam)), float32(GET_Y_LPARAM(lParam)), btn)
    redraw(hwnd)
    return 0
  of WM_LBUTTONUP, WM_RBUTTONUP, WM_MBUTTONUP:
    ReleaseCapture()
    ws.mouseUp()
    return 0
  of WM_MOUSEWHEEL:
    var point = POINT(x: int32(GET_X_LPARAM(lParam)), y: int32(GET_Y_LPARAM(lParam)))
    ScreenToClient(hwnd, addr point)
    ws.wheel(float32(point.x), float32(point.y), float32(GET_WHEEL_DELTA_WPARAM(wParam)))
    redraw(hwnd)
    return 0
  of WM_KEYDOWN, WM_SYSKEYDOWN:
    let (ctrl, shift) = modKeys()
    let handled = ws.keyDown(int(wParam), ctrl, shift)
    if ws.wantRefresh:
      ws.wantRefresh = false
      refreshAll()
    if handled: redraw(hwnd)
    return 0
  of WM_GETMINMAXINFO:
    let minMaxInfo = cast[ptr MINMAXINFO](lParam)
    minMaxInfo.ptMinTrackSize = POINT(x: 480, y: 320)
    return 0
  of WM_DESTROY:
    stopLink()   # the thread only; the daemon keeps serving DevFeed
    saveState()
    PostQuitMessage(0)
    return 0
  else:
    discard
  DefWindowProc(hwnd, msg, wParam, lParam)

proc main() =
  t0 = getMonoTime()
  var demoMode = false
  for arg in commandLineParams():
    case arg
    of "--demo": demoMode = true
    of "--no-refresh": autoRefresh = false
    else: discard
  discard SetProcessDpiAwarenessContext(cast[pointer](-4))
  let hInst = GetModuleHandle(nil)
  var windowClass: WNDCLASSEX
  windowClass.cbSize = UINT(sizeof(WNDCLASSEX))
  windowClass.style = CS_HREDRAW or CS_VREDRAW or CS_DBLCLKS
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = hInst
  windowClass.hCursor = LoadCursor(0, IDC_ARROW)
  windowClass.lpszClassName = "DevFeedWnd"
  RegisterClassEx(addr windowClass)

  let hwnd = CreateWindowEx(0, "DevFeedWnd", "DevFeed", WS_OVERLAPPEDWINDOW,
    CW_USEDEFAULT, CW_USEDEFAULT, 1280, 800, 0, 0, hInst, nil)
  if hwnd == 0: quit(1)
  lap("window")

  let scale = float32(GetDpiForWindow(hwnd)) / 96
  SetWindowPos(hwnd, 0, 0, 0, int32(1280 * scale), int32(800 * scale), SWP_NOMOVE or SWP_NOZORDER or SWP_NOACTIVATE)
  let (w, h) = clientSize(hwnd)
  gfxOk = g.initGfx(cast[pointer](hwnd), w, h, scale)
  if not gfxOk:
    MessageBox(0, "Direct2D/DirectWrite initialisation failed.", "DevFeed", MB_ICONERROR)
    quit(1)
  lap("gfx")

  if demoMode:
    demo.addDemo(ws.st)
    ws.initWorkspace(scale, float32(w), float32(h))
    ws.logLine(llInfo, "demo workspace: " & $ws.st.articles.len & " synthetic articles")
  else:
    try:
      let path = defaultDbPath()
      database = openDb(path)
      haveDb = true
      if database.countFeeds() == 0:
        for feedRow in defaultFeeds: database.addFeed(feedRow[0], feedRow[1], feedRow[2], feedRow[3])
      loadModel()
      lap("db")
      ws.initWorkspace(scale, float32(w), float32(h))
      ws.contentProvider = proc(id: string): string = database.articleContent(id)
      ws.onRead = proc(id: string, read: bool) =
        try: database.setRead(id, read) except CatchableError: discard
      ws.onBookmark = proc(id: string, bookmarked: bool) =
        try: database.setBookmarked(id, bookmarked) except CatchableError: discard
      loadState()
      ws.logLine(llInfo, "db: " & path & "  (" & $ws.st.feeds.len & " feeds, " & $ws.st.articles.len & " articles)")
    except CatchableError as e:
      ws.initWorkspace(scale, float32(w), float32(h))
      ws.logLine(llErr, "database error: " & e.msg)
  initFetcher(cast[pointer](hwnd))
  if haveDb: discard SetTimer(hwnd, timerAutoRefresh, UINT(30 * 60 * 1000), nil)
  ws.resize(float32(w), float32(h))

  ShowWindow(hwnd, SW_SHOW)
  UpdateWindow(hwnd)

  var message: MSG
  while GetMessage(addr message, 0, 0, 0) > 0:
    TranslateMessage(addr message)
    DispatchMessage(addr message)
  g.shutdownGfx()
  if haveDb: database.close()

main()
