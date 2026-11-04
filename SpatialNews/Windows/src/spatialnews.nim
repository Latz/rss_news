## SpatialNews - infinite zoomable spatial RSS/Atom canvas (Win32 + Direct2D + DirectWrite).
import std/[os, strutils, tables, sets, times, monotimes, math, sequtils]
import winim/lean
import sn/[types, com, net, feedparse, textsim, engine, layout, camera, workers, render, daemonfeed]
import feedlink
from feedadapter import drainDaemonRows
from feedbackend import FeedMode, DaemonSetting, fmBuiltin, fmDaemon, dsAuto, dsNever

const
  DefaultFeeds = """# name|category|url   (edit freely; lines starting with # are ignored)
BBC World|World|https://feeds.bbci.co.uk/news/world/rss.xml
BBC Technology|Technology|https://feeds.bbci.co.uk/news/technology/rss.xml
BBC Business|Business|https://feeds.bbci.co.uk/news/business/rss.xml
BBC Science|Science|https://feeds.bbci.co.uk/news/science_and_environment/rss.xml
BBC Sport|Sport|https://feeds.bbci.co.uk/sport/rss.xml
NPR News|World|https://feeds.npr.org/1001/rss.xml
The Guardian|World|https://www.theguardian.com/world/rss
NY Times|World|https://rss.nytimes.com/services/xml/rss/nyt/HomePage.xml
Al Jazeera|World|https://www.aljazeera.com/xml/rss/all.xml
Ars Technica|Technology|https://feeds.arstechnica.com/arstechnica/index
The Verge|Technology|https://www.theverge.com/rss/index.xml
Hacker News|Technology|https://hnrss.org/frontpage
NASA|Science|https://www.nasa.gov/feed/
Tagesschau|Politik|https://www.tagesschau.de/index~rss2.xml
Spiegel|Politik|https://www.spiegel.de/schlagzeilen/index.rss
Heise|Technology|https://www.heise.de/rss/heise-atom.xml
"""
  IdTimer = 1
  RefreshMs = 5 * 60 * 1000
  CmdOpen = 1
  CmdLike = 2
  CmdDismiss = 3
  CmdCopy = 4
  WmFeedLink = 0x8003'u32      # WM_APP + 3 (WmFeedDone / WmImageDone are + 1 / + 2)

proc ShellExecuteW(h: pointer, operation, file, params, dir: pointer, show: int32): pointer
  {.stdcall, dynlib: "shell32.dll", importc.}
proc DwmSetWindowAttribute(h: pointer, attr: uint32, value: pointer, size: uint32): int32
  {.stdcall, dynlib: "dwmapi.dll", importc.}

var
  S: CanvasState
  G: Gfx
  gHwnd: HWND
  feeds: seq[FeedDef]
  dirty = true
  clusterDirty = false
  lastCluster = 0.0
  everClustered = false
  anyRecent = false
  pendingImages = 0
  running = true
  demoMode = 0
  demoDone = false
  quitAfter = 0.0
  startT = 0.0
  # input
  dragBtn = 0
  dragMoved = false
  downX, downY, lastX, lastY = 0
  lastMoveT = 0.0
  mouseX, mouseY = 0
  logFile = ""
  feedStatus = ""              # which way fetches (feeddaemon or own), from the feedlink thread
  daemonRowid = 0'i64          # last feeds.db row taken over

proc log(msg: string) =
  try:
    let file = open(logFile, fmAppend)
    file.writeLine(now().format("HH:mm:ss") & " " & msg)
    file.close()
  except IOError: discard

proc wallNow(): float = epochTime()

# ------------------------------------------------------------------ persistence
proc loadFeeds() =
  let path = getAppDir() / "feeds.txt"
  if not fileExists(path):
    try: writeFile(path, DefaultFeeds)
    except IOError: discard
  var txt = DefaultFeeds
  try: txt = readFile(path)
  except IOError: discard
  feeds.setLen(0)
  for line in txt.splitLines:
    let trimmed = line.strip
    if trimmed.len == 0 or trimmed[0] == '#': continue
    let parts = trimmed.split('|')
    if parts.len >= 3 and parts[2].strip.startsWith("http"):
      feeds.add FeedDef(name: parts[0].strip, category: parts[1].strip, url: parts[2].strip)
    elif parts.len == 1 and trimmed.startsWith("http"):
      feeds.add FeedDef(name: domainOf(trimmed), category: "News", url: trimmed)

proc loadDismissed() =
  try:
    for line in readFile(getAppDir() / "dismissed.txt").splitLines:
      if line.strip.len > 0: S.dismissed.incl line.strip
  except IOError: discard

proc saveDismissed() =
  try: writeFile(getAppDir() / "dismissed.txt", S.dismissed.toSeq.join("\n"))
  except IOError: discard

# ------------------------------------------------------------------ data flow
proc ingestItems(feed: FeedDef, items: seq[RawItem]) =
  let nowT = wallNow().int64
  for i, item in items:
    if item.title.len < 10: continue
    let dom = domainOf(item.link)
    let id = fnvId(item.title, dom)
    if id in S.dismissed or id in S.articles: continue
    var pub = item.published
    if pub <= 0 or pub > nowT + 600: pub = nowT
    if nowT - pub > 4 * 86400: continue
    var teaser = item.desc
    if teaser.len > 360: teaser = teaser[0 ..< 360]
    S.articles[id] = Article(
      id: id, title: item.title, teaser: teaser, content: item.content, url: item.link,
      imageUrl: item.image, publishedAt: pub,
      publisher: Publisher(name: feed.name, domain: dom, feedUrl: feed.url),
      category: feed.category, feedRank: i.float32 / max(1, items.len).float32,
      width: CardW, height: CardH)
  clusterDirty = true

proc ingest(res: FeedResult) =
  inc S.feedsDone
  if not res.ok:
    log("feed failed: " & res.feed.name & " (" & res.err & ")")
    return
  inc S.feedsOk
  ingestItems(res.feed, res.items)

proc fitOverview() =
  var minY, maxY = 0.0
  var first = true
  for article in S.articles.values:
    if first:
      minY = article.targetY
      maxY = article.targetY
      first = false
    minY = min(minY, article.targetY)
    maxY = max(maxY, article.targetY)
  if first: return
  let xRange = 16 * XPerHour + 600
  let yRange = max(1.0, maxY - minY + 400)
  let z = clamp(min(S.viewW.float / xRange, S.viewH.float / yRange) * 0.92, 0.04, 0.26)
  flyTo(S.camera, -xRange / 2 + 500, (minY + maxY) / 2, z)

proc focusCluster(cid: string, minZoom, maxZoom: float) =
  if cid notin S.clusters: return
  let cluster = S.clusters[cid]
  let w = max(cluster.maxX - cluster.minX, 300.0) * 1.35
  let h = max(cluster.maxY - cluster.minY, 200.0) * 1.5
  let z = clamp(min(S.viewW.float / w, S.viewH.float / h), minZoom, maxZoom)
  flyTo(S.camera, (cluster.minX + cluster.maxX) / 2, (cluster.minY + cluster.maxY) / 2, z)

proc topCluster(): string =
  var best = -1.0'f32
  for cid, cluster in S.clusters:
    let score = cluster.importanceScore + cluster.articles.len.float32 * 0.3
    if score > best:
      best = score
      result = cid

proc rebuild() =
  let now = wallNow()
  recluster(S, now.int64)
  computeTargets(S)
  lastCluster = now
  clusterDirty = false
  dirty = true
  log("rebuilt: " & $S.articles.len & " articles, " & $S.clusters.len & " stories, " &
      $S.islands.len & " islands in " & formatFloat((wallNow() - now) * 1000, ffDecimal, 1) & " ms")
  if not everClustered:
    everClustered = true
    fitOverview()

proc refreshFeeds() =
  if not linkBuiltinActive():           # daemon mode (or the link has not chosen yet): the daemon fetches
    linkRefresh()
    return
  S.feedsTotal = feeds.len
  S.feedsDone = 0
  S.feedsOk = 0
  queueFeeds(feeds)

proc openUrl(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):
    let operation = toW("open")
    let wideUrl = toW(url)
    discard ShellExecuteW(nil, unsafeAddr operation[0], unsafeAddr wideUrl[0], nil, nil, 1)

proc copyToClipboard(text: string) =
  let w = toW(text)
  if OpenClipboard(gHwnd) == 0: return
  discard EmptyClipboard()
  let memory = GlobalAlloc(GMEM_MOVEABLE, w.len * 2)
  if memory != 0:
    let locked = GlobalLock(memory)
    copyMem(locked, unsafeAddr w[0], w.len * 2)
    discard GlobalUnlock(memory)
    discard SetClipboardData(CF_UNICODETEXT, memory)
  discard CloseClipboard()

proc likeMoreOf(id: string) =
  if id notin S.articles: return
  let article = S.articles[id]
  for (t, w) in article.vec: S.liked[t] = S.liked.getOrDefault(t, 0) + w
  for other in S.articles.mvalues:
    if other.id == id:
      other.likeBoost = min(3.0'f32, other.likeBoost + 1.5)
      continue
    let similarity = dot(article.vec, other.vec)
    if similarity > 0.12: other.likeBoost = min(3.0'f32, other.likeBoost + 3 * similarity)
  rebuild()

proc dismiss(id: string) =
  if id.len == 0: return
  S.dismissed.incl id
  S.articles.del id
  if S.selectedArticleId == id: S.selectedArticleId = ""
  if S.hoveredArticleId == id: S.hoveredArticleId = ""
  saveDismissed()
  rebuild()

# ------------------------------------------------------------------ input
proc handleDoubleClick(x, y: int) =
  let id = hitTest(S, x.float, y.float)
  let zoom = S.camera.zoom
  if id.len > 0:
    let article = S.articles[id]
    if zoom >= 0.8:
      openUrl(article.url)
    else:
      S.selectedArticleId = id
      if article.clusterId in S.clusters and S.clusters[article.clusterId].articles.len > 1 and zoom < 0.3:
        focusCluster(article.clusterId, 0.35, 1.0)
      else:
        flyTo(S.camera, article.worldX, article.worldY, max(1.0, 0.9))
  else:
    # macro view: pick the cluster blob under the cursor
    let (wx, wy) = screenToWorld(S.camera, S.viewW, S.viewH, x.float, y.float)
    let pad = 60 / S.camera.zoom
    var best = ""
    var bestArea = Inf
    for cid, cluster in S.clusters:
      if wx >= cluster.minX - pad and wx <= cluster.maxX + pad and wy >= cluster.minY - pad and wy <= cluster.maxY + pad:
        let area = (cluster.maxX - cluster.minX + 1) * (cluster.maxY - cluster.minY + 1)
        if area < bestArea:
          bestArea = area
          best = cid
    if best.len > 0: focusCluster(best, 0.3, 1.2)
  dirty = true

proc showContextMenu(x, y: int) =
  let id = hitTest(S, x.float, y.float)
  if id.len == 0 or S.camera.zoom < 0.3: return
  S.selectedArticleId = id
  dirty = true
  let menu = CreatePopupMenu()
  let wOpen = toW("Open article")
  let wLike = toW("More like this")
  let wDis = toW("Dismiss")
  let wCopy = toW("Copy link")
  discard AppendMenuW(menu, MF_STRING, CmdOpen, cast[LPCWSTR](unsafeAddr wOpen[0]))
  discard AppendMenuW(menu, MF_STRING, CmdLike, cast[LPCWSTR](unsafeAddr wLike[0]))
  discard AppendMenuW(menu, MF_STRING, CmdDismiss, cast[LPCWSTR](unsafeAddr wDis[0]))
  discard AppendMenuW(menu, MF_STRING, CmdCopy, cast[LPCWSTR](unsafeAddr wCopy[0]))
  var point = POINT(x: x.LONG, y: y.LONG)
  ClientToScreen(gHwnd, addr point)
  SetForegroundWindow(gHwnd)
  let cmd = TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON, point.x, point.y, 0, gHwnd, nil)
  DestroyMenu(menu)
  case cmd
  of CmdOpen: openUrl(S.articles[id].url)
  of CmdLike: likeMoreOf(id)
  of CmdDismiss: dismiss(id)
  of CmdCopy: copyToClipboard(S.articles[id].url)
  else: discard

proc lo16(value: int): int = cast[int16](value and 0xFFFF).int
proc hi16(value: int): int = cast[int16]((value shr 16) and 0xFFFF).int

proc beginDrag(btn: int, x, y: int) =
  dragBtn = btn
  dragMoved = false
  downX = x; downY = y; lastX = x; lastY = y
  lastMoveT = wallNow()
  S.camera.velX = 0
  S.camera.velY = 0
  S.camera.anchorOn = false
  SetCapture(gHwnd)

proc endDrag(x, y: int) =
  let btn = dragBtn
  dragBtn = 0
  ReleaseCapture()
  if wallNow() - lastMoveT > 0.08:
    S.camera.velX = 0
    S.camera.velY = 0
  if not dragMoved:
    S.camera.velX = 0
    S.camera.velY = 0
    if btn == 1:
      S.selectedArticleId = hitTest(S, x.float, y.float)
    elif btn == 2:
      showContextMenu(x, y)
    dirty = true

proc onMove(x, y: int) =
  mouseX = x
  mouseY = y
  if dragBtn != 0:
    if not dragMoved and (abs(x - downX) > 4 or abs(y - downY) > 4): dragMoved = true
    if dragMoved:
      let now = wallNow()
      let deltaSeconds = max(now - lastMoveT, 0.001)
      panBy(S.camera, (x - lastX).float, (y - lastY).float)
      S.camera.velX = S.camera.velX * 0.55 + ((x - lastX).float / deltaSeconds) * 0.45
      S.camera.velY = S.camera.velY * 0.55 + ((y - lastY).float / deltaSeconds) * 0.45
      lastMoveT = now
      lastX = x
      lastY = y
      dirty = true
  else:
    let id = if S.camera.zoom >= 0.28: hitTest(S, x.float, y.float) else: ""
    if id != S.hoveredArticleId:
      S.hoveredArticleId = id
      dirty = true

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_ERASEBKGND: return 1
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    BeginPaint(hwnd, addr paintStruct)
    EndPaint(hwnd, addr paintStruct)
    dirty = true
    return 0
  of WM_SIZE:
    let w = lo16(lParam.int) and 0xFFFF
    let h = (lParam.int shr 16) and 0xFFFF
    if w > 0 and h > 0 and wParam != SIZE_MINIMIZED:
      S.viewW = w
      S.viewH = h
      if G.hwnd != nil: resizeGfx(G, w, h)
      dirty = true
    return 0
  of WM_MOUSEMOVE:
    onMove(lo16(lParam.int), hi16(lParam.int))
    return 0
  of WM_LBUTTONDOWN: beginDrag(1, lo16(lParam.int), hi16(lParam.int)); return 0
  of WM_RBUTTONDOWN: beginDrag(2, lo16(lParam.int), hi16(lParam.int)); return 0
  of WM_MBUTTONDOWN: beginDrag(3, lo16(lParam.int), hi16(lParam.int)); return 0
  of WM_LBUTTONUP, WM_RBUTTONUP, WM_MBUTTONUP:
    if dragBtn != 0: endDrag(lo16(lParam.int), hi16(lParam.int))
    return 0
  of WM_LBUTTONDBLCLK:
    dragBtn = 0
    ReleaseCapture()
    handleDoubleClick(lo16(lParam.int), hi16(lParam.int))
    return 0
  of WM_MOUSEWHEEL:
    var point = POINT(x: lo16(lParam.int).LONG, y: hi16(lParam.int).LONG)
    ScreenToClient(hwnd, addr point)
    let delta = hi16(wParam.int).float
    zoomAt(S.camera, S.viewW, S.viewH, point.x.float, point.y.float, exp(delta / 120 * ln(1.22)))
    dirty = true
    return 0
  of WM_KEYDOWN:
    case wParam.int
    of 0x74: refreshFeeds()                       # F5
    of 0x24: fitOverview()                        # Home
    of 0x1B: S.selectedArticleId = ""             # Esc
    of 0x31: fitOverview()                        # 1
    of 0x32:                                      # 2
      let cluster = topCluster()
      if cluster.len > 0: focusCluster(cluster, 0.4, 0.6)
    of 0x33:                                      # 3
      let cluster = topCluster()
      if cluster.len > 0: flyTo(S.camera, S.articles[S.clusters[cluster].leadId].worldX,
                          S.articles[S.clusters[cluster].leadId].worldY, 1.1)
    of 0xBB, 0x6B: zoomAt(S.camera, S.viewW, S.viewH, S.viewW / 2, S.viewH / 2, 1.3)
    of 0xBD, 0x6D: zoomAt(S.camera, S.viewW, S.viewH, S.viewW / 2, S.viewH / 2, 1 / 1.3)
    else: discard
    dirty = true
    return 0
  of WM_TIMER:
    if wParam.int == IdTimer: refreshFeeds()
    return 0
  of WM_DESTROY:
    stopLink()   # the thread only; the daemon keeps serving SpatialNews
    running = false
    PostQuitMessage(0)
    return 0
  else:
    if msg.uint32 == WmFeedDone or msg.uint32 == WmImageDone or msg.uint32 == WmFeedLink:
      return 0   # handled in the main loop
  DefWindowProcW(hwnd, msg, wParam, lParam)

proc onFeedLink() =
  ## Events of the feedlink thread: which way is active, new rows from the daemon, feed-list changes.
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    feedStatus = event.status
    dirty = true
    if event.notice.len > 0: log(event.notice)
    if event.feedsChanged:
      let added = newDaemonFeeds(feeds, event.feeds)
      if added.len > 0:
        for feed in added: feeds.add feed
        appendFeeds(added)
    if event.modeChanged and event.mode == fmBuiltin: refreshFeeds()   # the own fetching takes over
    # the first daemon event also reads what feeds.db already holds (earlier, acknowledged deliveries)
    if event.newData or (event.modeChanged and event.mode == fmDaemon):
      let (rows, last) = drainDaemonRows(daemonDbPath(), daemonRowid)
      daemonRowid = last
      var withData = 0
      for url, items in groupRows(rows):
        for feed in feeds:
          if feed.url == url:
            ingestItems(feed, items)
            inc withData
            break
      S.feedsTotal = feeds.len
      S.feedsDone = feeds.len
      S.feedsOk = max(S.feedsOk, withData)
      if event.newData: linkAck(event.upTo)   # the items are in memory: acknowledge exactly that far

# ------------------------------------------------------------------ main
proc parseArgs() =
  for article in commandLineParams():
    if article.startsWith("--demo="): demoMode = parseInt(article[7 .. ^1])
    elif article.startsWith("--quit="): quitAfter = parseFloat(article[7 .. ^1])

proc main() =
  logFile = getAppDir() / "spatialnews.log"
  try: writeFile(logFile, "")
  except IOError: discard
  parseArgs()
  discard SetProcessDPIAware()
  discard CoInitializeEx(nil, 2)     # apartment threaded for the UI thread
  S.camera = newCamera()
  S.t0 = wallNow()
  startT = S.t0
  loadFeeds()
  loadDismissed()

  let hInst = GetModuleHandleW(nil)
  let cls = toW("SpatialNewsWnd")
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = sizeof(WNDCLASSEXW).UINT
  windowClass.style = CS_DBLCLKS
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = hInst
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  windowClass.lpszClassName = cast[LPCWSTR](unsafeAddr cls[0])
  if RegisterClassExW(addr windowClass) == 0: quit("RegisterClassEx failed")
  let title = toW("SpatialNews")
  gHwnd = CreateWindowExW(0, cast[LPCWSTR](unsafeAddr cls[0]), cast[LPCWSTR](unsafeAddr title[0]),
                          WS_OVERLAPPEDWINDOW or WS_VISIBLE, CW_USEDEFAULT, CW_USEDEFAULT, 1500, 920,
                          0, 0, hInst, nil)
  if gHwnd == 0: quit("CreateWindow failed")
  var one = 1'i32
  var mica = 2'i32
  discard DwmSetWindowAttribute(cast[pointer](gHwnd), 20, addr one, 4)   # dark title bar
  discard DwmSetWindowAttribute(cast[pointer](gHwnd), 38, addr mica, 4)  # Mica backdrop (Win11 only)
  var rect: RECT
  GetClientRect(gHwnd, addr rect)
  S.viewW = rect.right - rect.left
  S.viewH = rect.bottom - rect.top
  if not initGfx(G, cast[pointer](gHwnd), S.viewW, S.viewH):
    quit("Direct2D initialisation failed")
  initWorkers(cast[pointer](gHwnd))
  # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own fetching
  # when there is no daemon
  startLink(LinkConfig(maxIntervalMinutes: 1440, appId: DaemonAppId, workDir: getAppDir(), intervalMinutes: RefreshMs div 60000, maxAgeDays: 0,
                       setting: (if feedDaemonNever(): dsNever else: dsAuto), feeds: toEntries(feeds),
                       hwnd: int(gHwnd), msg: WmFeedLink))
  SetTimer(gHwnd, IdTimer, RefreshMs, nil)
  log("started with " & $feeds.len & " feeds")

  var last = getMonoTime()
  var lastRender = 0.0
  var fpsEma = 60.0
  var lastRecentCheck = 0.0
  var msg: MSG
  while running:
    while PeekMessageW(addr msg, 0, 0, 0, PM_REMOVE) != 0:
      if msg.message == WM_QUIT: running = false
      TranslateMessage(addr msg)
      DispatchMessageW(addr msg)
    if not running: break

    let tNow = getMonoTime()
    let deltaSeconds = min((tNow - last).inNanoseconds.float / 1e9, 0.1)
    last = tNow
    let wall = wallNow()

    # worker results
    for fetched in drainFeeds(): ingest(fetched)
    onFeedLink()
    for fetched in drainImages(3):
      dec pendingImages
      if fetched.img.ok:
        uploadBitmap(G, fetched.id, fetched.img.w, fetched.img.h, fetched.img.px)
        S.imgState[fetched.id] = 2
      else:
        S.imgState[fetched.id] = 3
      dirty = true
    if clusterDirty and wall - lastCluster > 0.7: rebuild()
    if G.deviceLost:
      G.deviceLost = false
      for k, value in S.imgState.mpairs:
        if value == 2: value = 0
      pendingImages = 0
    if demoMode > 0 and not demoDone and everClustered and S.feedsDone >= S.feedsTotal and
       wall - lastCluster > 1.5:
      demoDone = true
      let cluster = topCluster()
      case demoMode
      of 2: focusCluster(cluster, 0.4, 0.6)
      of 3: flyTo(S.camera, S.articles[S.clusters[cluster].leadId].worldX,
                  S.articles[S.clusters[cluster].leadId].worldY, 1.1)
      else: fitOverview()
    if quitAfter > 0 and wall - startT > quitAfter: running = false

    if wall - lastRecentCheck > 1.0:
      lastRecentCheck = wall
      anyRecent = false
      for cl in S.clusters.values:
        if wall - cl.newestAt.float < 1800:
          anyRecent = true
          break
    let camMoving = updateCamera(S.camera, deltaSeconds, S.viewW, S.viewH, dragBtn != 0)
    var physMoving = false
    if S.physicsActive: physMoving = updatePositions(S, deltaSeconds)

    let anim = anyRecent and S.camera.zoom < 0.55
    if dirty or camMoving or physMoving or anim or wall - lastRender > 20:
      G.status = $S.articles.len & " articles  \xC2\xB7  " & $S.clusters.len & " stories  \xC2\xB7  " &
                 $S.islands.len & " topics  \xC2\xB7  feeds " & $S.feedsOk & "/" & $S.feedsTotal &
                 (if S.feedsDone < S.feedsTotal: "  \xC2\xB7  loading\xE2\x80\xA6" else: "") &
                 (if feedStatus.len > 0: "  \xC2\xB7  " & feedStatus else: "") &
                 "   [wheel zoom \xC2\xB7 right/middle drag pan \xC2\xB7 dbl-click focus \xC2\xB7 F5 refresh]"
      let t0 = getMonoTime()
      discard drawFrame(G, S, wall)
      dirty = false
      lastRender = wall
      let frameSeconds = (getMonoTime() - t0).inNanoseconds.float / 1e9
      if frameSeconds > 0: fpsEma = fpsEma * 0.9 + min(1.0 / max(frameSeconds, deltaSeconds), 240.0) * 0.1
      G.fps = fpsEma
      # image requests for visible LOD3 cards
      for id in G.wantImages:
        if pendingImages >= 6: break
        if S.imgState.getOrDefault(id, 0) != 0 or id notin S.articles: continue
        S.imgState[id] = 1
        inc pendingImages
        queueImage(ImageJob(id: id, pageUrl: S.articles[id].url, imageUrl: S.articles[id].imageUrl))
    else:
      discard MsgWaitForMultipleObjects(0, nil, FALSE, 100, QS_ALLINPUT)

main()
