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

proc ShellExecuteW(h: pointer, op, file, params, dir: pointer, show: int32): pointer
  {.stdcall, dynlib: "shell32.dll", importc.}
proc DwmSetWindowAttribute(h: pointer, attr: uint32, v: pointer, sz: uint32): int32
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
    let f = open(logFile, fmAppend)
    f.writeLine(now().format("HH:mm:ss") & " " & msg)
    f.close()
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
    let l = line.strip
    if l.len == 0 or l[0] == '#': continue
    let p = l.split('|')
    if p.len >= 3 and p[2].strip.startsWith("http"):
      feeds.add FeedDef(name: p[0].strip, category: p[1].strip, url: p[2].strip)
    elif p.len == 1 and l.startsWith("http"):
      feeds.add FeedDef(name: domainOf(l), category: "News", url: l)

proc loadDismissed() =
  try:
    for l in readFile(getAppDir() / "dismissed.txt").splitLines:
      if l.strip.len > 0: S.dismissed.incl l.strip
  except IOError: discard

proc saveDismissed() =
  try: writeFile(getAppDir() / "dismissed.txt", S.dismissed.toSeq.join("\n"))
  except IOError: discard

# ------------------------------------------------------------------ data flow
proc ingestItems(feed: FeedDef, items: seq[RawItem]) =
  let nowT = wallNow().int64
  for i, it in items:
    if it.title.len < 10: continue
    let dom = domainOf(it.link)
    let id = fnvId(it.title, dom)
    if id in S.dismissed or id in S.articles: continue
    var pub = it.published
    if pub <= 0 or pub > nowT + 600: pub = nowT
    if nowT - pub > 4 * 86400: continue
    var teaser = it.desc
    if teaser.len > 360: teaser = teaser[0 ..< 360]
    S.articles[id] = Article(
      id: id, title: it.title, teaser: teaser, content: it.content, url: it.link,
      imageUrl: it.image, publishedAt: pub,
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
  for a in S.articles.values:
    if first:
      minY = a.targetY
      maxY = a.targetY
      first = false
    minY = min(minY, a.targetY)
    maxY = max(maxY, a.targetY)
  if first: return
  let xr = 16 * XPerHour + 600
  let yr = max(1.0, maxY - minY + 400)
  let z = clamp(min(S.viewW.float / xr, S.viewH.float / yr) * 0.92, 0.04, 0.26)
  flyTo(S.camera, -xr / 2 + 500, (minY + maxY) / 2, z)

proc focusCluster(cid: string, minZoom, maxZoom: float) =
  if cid notin S.clusters: return
  let cl = S.clusters[cid]
  let w = max(cl.maxX - cl.minX, 300.0) * 1.35
  let h = max(cl.maxY - cl.minY, 200.0) * 1.5
  let z = clamp(min(S.viewW.float / w, S.viewH.float / h), minZoom, maxZoom)
  flyTo(S.camera, (cl.minX + cl.maxX) / 2, (cl.minY + cl.maxY) / 2, z)

proc topCluster(): string =
  var best = -1.0'f32
  for cid, cl in S.clusters:
    let sc = cl.importanceScore + cl.articles.len.float32 * 0.3
    if sc > best:
      best = sc
      result = cid

proc rebuild() =
  let t = wallNow()
  recluster(S, t.int64)
  computeTargets(S)
  lastCluster = t
  clusterDirty = false
  dirty = true
  log("rebuilt: " & $S.articles.len & " articles, " & $S.clusters.len & " stories, " &
      $S.islands.len & " islands in " & formatFloat((wallNow() - t) * 1000, ffDecimal, 1) & " ms")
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
    let op = toW("open")
    let u = toW(url)
    discard ShellExecuteW(nil, unsafeAddr op[0], unsafeAddr u[0], nil, nil, 1)

proc copyToClipboard(text: string) =
  let w = toW(text)
  if OpenClipboard(gHwnd) == 0: return
  discard EmptyClipboard()
  let hm = GlobalAlloc(GMEM_MOVEABLE, w.len * 2)
  if hm != 0:
    let p = GlobalLock(hm)
    copyMem(p, unsafeAddr w[0], w.len * 2)
    discard GlobalUnlock(hm)
    discard SetClipboardData(CF_UNICODETEXT, hm)
  discard CloseClipboard()

proc likeMoreOf(id: string) =
  if id notin S.articles: return
  let a = S.articles[id]
  for (t, w) in a.vec: S.liked[t] = S.liked.getOrDefault(t, 0) + w
  for b in S.articles.mvalues:
    if b.id == id:
      b.likeBoost = min(3.0'f32, b.likeBoost + 1.5)
      continue
    let sm = dot(a.vec, b.vec)
    if sm > 0.12: b.likeBoost = min(3.0'f32, b.likeBoost + 3 * sm)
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
    let a = S.articles[id]
    if zoom >= 0.8:
      openUrl(a.url)
    else:
      S.selectedArticleId = id
      if a.clusterId in S.clusters and S.clusters[a.clusterId].articles.len > 1 and zoom < 0.3:
        focusCluster(a.clusterId, 0.35, 1.0)
      else:
        flyTo(S.camera, a.worldX, a.worldY, max(1.0, 0.9))
  else:
    # macro view: pick the cluster blob under the cursor
    let (wx, wy) = screenToWorld(S.camera, S.viewW, S.viewH, x.float, y.float)
    let pad = 60 / S.camera.zoom
    var best = ""
    var bestArea = Inf
    for cid, cl in S.clusters:
      if wx >= cl.minX - pad and wx <= cl.maxX + pad and wy >= cl.minY - pad and wy <= cl.maxY + pad:
        let ar = (cl.maxX - cl.minX + 1) * (cl.maxY - cl.minY + 1)
        if ar < bestArea:
          bestArea = ar
          best = cid
    if best.len > 0: focusCluster(best, 0.3, 1.2)
  dirty = true

proc showContextMenu(x, y: int) =
  let id = hitTest(S, x.float, y.float)
  if id.len == 0 or S.camera.zoom < 0.3: return
  S.selectedArticleId = id
  dirty = true
  let m = CreatePopupMenu()
  let wOpen = toW("Open article")
  let wLike = toW("More like this")
  let wDis = toW("Dismiss")
  let wCopy = toW("Copy link")
  discard AppendMenuW(m, MF_STRING, CmdOpen, cast[LPCWSTR](unsafeAddr wOpen[0]))
  discard AppendMenuW(m, MF_STRING, CmdLike, cast[LPCWSTR](unsafeAddr wLike[0]))
  discard AppendMenuW(m, MF_STRING, CmdDismiss, cast[LPCWSTR](unsafeAddr wDis[0]))
  discard AppendMenuW(m, MF_STRING, CmdCopy, cast[LPCWSTR](unsafeAddr wCopy[0]))
  var p = POINT(x: x.LONG, y: y.LONG)
  ClientToScreen(gHwnd, addr p)
  SetForegroundWindow(gHwnd)
  let cmd = TrackPopupMenu(m, TPM_RETURNCMD or TPM_RIGHTBUTTON, p.x, p.y, 0, gHwnd, nil)
  DestroyMenu(m)
  case cmd
  of CmdOpen: openUrl(S.articles[id].url)
  of CmdLike: likeMoreOf(id)
  of CmdDismiss: dismiss(id)
  of CmdCopy: copyToClipboard(S.articles[id].url)
  else: discard

proc lo16(v: int): int = cast[int16](v and 0xFFFF).int
proc hi16(v: int): int = cast[int16]((v shr 16) and 0xFFFF).int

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
      let t = wallNow()
      let dt = max(t - lastMoveT, 0.001)
      panBy(S.camera, (x - lastX).float, (y - lastY).float)
      S.camera.velX = S.camera.velX * 0.55 + ((x - lastX).float / dt) * 0.45
      S.camera.velY = S.camera.velY * 0.55 + ((y - lastY).float / dt) * 0.45
      lastMoveT = t
      lastX = x
      lastY = y
      dirty = true
  else:
    let id = if S.camera.zoom >= 0.28: hitTest(S, x.float, y.float) else: ""
    if id != S.hoveredArticleId:
      S.hoveredArticleId = id
      dirty = true

proc wndProc(hwnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_ERASEBKGND: return 1
  of WM_PAINT:
    var ps: PAINTSTRUCT
    BeginPaint(hwnd, addr ps)
    EndPaint(hwnd, addr ps)
    dirty = true
    return 0
  of WM_SIZE:
    let w = lo16(lp.int) and 0xFFFF
    let h = (lp.int shr 16) and 0xFFFF
    if w > 0 and h > 0 and wp != SIZE_MINIMIZED:
      S.viewW = w
      S.viewH = h
      if G.hwnd != nil: resizeGfx(G, w, h)
      dirty = true
    return 0
  of WM_MOUSEMOVE:
    onMove(lo16(lp.int), hi16(lp.int))
    return 0
  of WM_LBUTTONDOWN: beginDrag(1, lo16(lp.int), hi16(lp.int)); return 0
  of WM_RBUTTONDOWN: beginDrag(2, lo16(lp.int), hi16(lp.int)); return 0
  of WM_MBUTTONDOWN: beginDrag(3, lo16(lp.int), hi16(lp.int)); return 0
  of WM_LBUTTONUP, WM_RBUTTONUP, WM_MBUTTONUP:
    if dragBtn != 0: endDrag(lo16(lp.int), hi16(lp.int))
    return 0
  of WM_LBUTTONDBLCLK:
    dragBtn = 0
    ReleaseCapture()
    handleDoubleClick(lo16(lp.int), hi16(lp.int))
    return 0
  of WM_MOUSEWHEEL:
    var p = POINT(x: lo16(lp.int).LONG, y: hi16(lp.int).LONG)
    ScreenToClient(hwnd, addr p)
    let delta = hi16(wp.int).float
    zoomAt(S.camera, S.viewW, S.viewH, p.x.float, p.y.float, exp(delta / 120 * ln(1.22)))
    dirty = true
    return 0
  of WM_KEYDOWN:
    case wp.int
    of 0x74: refreshFeeds()                       # F5
    of 0x24: fitOverview()                        # Home
    of 0x1B: S.selectedArticleId = ""             # Esc
    of 0x31: fitOverview()                        # 1
    of 0x32:                                      # 2
      let c = topCluster()
      if c.len > 0: focusCluster(c, 0.4, 0.6)
    of 0x33:                                      # 3
      let c = topCluster()
      if c.len > 0: flyTo(S.camera, S.articles[S.clusters[c].leadId].worldX,
                          S.articles[S.clusters[c].leadId].worldY, 1.1)
    of 0xBB, 0x6B: zoomAt(S.camera, S.viewW, S.viewH, S.viewW / 2, S.viewH / 2, 1.3)
    of 0xBD, 0x6D: zoomAt(S.camera, S.viewW, S.viewH, S.viewW / 2, S.viewH / 2, 1 / 1.3)
    else: discard
    dirty = true
    return 0
  of WM_TIMER:
    if wp.int == IdTimer: refreshFeeds()
    return 0
  of WM_DESTROY:
    stopLink()   # the thread only; the daemon keeps serving SpatialNews
    running = false
    PostQuitMessage(0)
    return 0
  else:
    if msg.uint32 == WmFeedDone or msg.uint32 == WmImageDone or msg.uint32 == WmFeedLink:
      return 0   # handled in the main loop
  DefWindowProcW(hwnd, msg, wp, lp)

proc onFeedLink() =
  ## Events of the feedlink thread: which way is active, new rows from the daemon, feed-list changes.
  while true:
    let (ok, ev) = linkPoll()
    if not ok: break
    feedStatus = ev.status
    dirty = true
    if ev.notice.len > 0: log(ev.notice)
    if ev.feedsChanged:
      let added = newDaemonFeeds(feeds, ev.feeds)
      if added.len > 0:
        for f in added: feeds.add f
        appendFeeds(added)
    if ev.modeChanged and ev.mode == fmBuiltin: refreshFeeds()   # the own fetching takes over
    # the first daemon event also reads what feeds.db already holds (earlier, acknowledged deliveries)
    if ev.newData or (ev.modeChanged and ev.mode == fmDaemon):
      let (rows, last) = drainDaemonRows(daemonDbPath(), daemonRowid)
      daemonRowid = last
      var withData = 0
      for url, items in groupRows(rows):
        for f in feeds:
          if f.url == url:
            ingestItems(f, items)
            inc withData
            break
      S.feedsTotal = feeds.len
      S.feedsDone = feeds.len
      S.feedsOk = max(S.feedsOk, withData)
      if ev.newData: linkAck(ev.upTo)   # the items are in memory: acknowledge exactly that far

# ------------------------------------------------------------------ main
proc parseArgs() =
  for a in commandLineParams():
    if a.startsWith("--demo="): demoMode = parseInt(a[7 .. ^1])
    elif a.startsWith("--quit="): quitAfter = parseFloat(a[7 .. ^1])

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
  var wc: WNDCLASSEXW
  wc.cbSize = sizeof(WNDCLASSEXW).UINT
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = hInst
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.lpszClassName = cast[LPCWSTR](unsafeAddr cls[0])
  if RegisterClassExW(addr wc) == 0: quit("RegisterClassEx failed")
  let title = toW("SpatialNews")
  gHwnd = CreateWindowExW(0, cast[LPCWSTR](unsafeAddr cls[0]), cast[LPCWSTR](unsafeAddr title[0]),
                          WS_OVERLAPPEDWINDOW or WS_VISIBLE, CW_USEDEFAULT, CW_USEDEFAULT, 1500, 920,
                          0, 0, hInst, nil)
  if gHwnd == 0: quit("CreateWindow failed")
  var one = 1'i32
  var mica = 2'i32
  discard DwmSetWindowAttribute(cast[pointer](gHwnd), 20, addr one, 4)   # dark title bar
  discard DwmSetWindowAttribute(cast[pointer](gHwnd), 38, addr mica, 4)  # Mica backdrop (Win11 only)
  var rc: RECT
  GetClientRect(gHwnd, addr rc)
  S.viewW = rc.right - rc.left
  S.viewH = rc.bottom - rc.top
  if not initGfx(G, cast[pointer](gHwnd), S.viewW, S.viewH):
    quit("Direct2D initialisation failed")
  initWorkers(cast[pointer](gHwnd))
  # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own fetching
  # when there is no daemon
  startLink(LinkConfig(appId: DaemonAppId, workDir: getAppDir(), intervalMinutes: RefreshMs div 60000, maxAgeDays: 0,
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
    let dt = min((tNow - last).inNanoseconds.float / 1e9, 0.1)
    last = tNow
    let wall = wallNow()

    # worker results
    for r in drainFeeds(): ingest(r)
    onFeedLink()
    for r in drainImages(3):
      dec pendingImages
      if r.img.ok:
        uploadBitmap(G, r.id, r.img.w, r.img.h, r.img.px)
        S.imgState[r.id] = 2
      else:
        S.imgState[r.id] = 3
      dirty = true
    if clusterDirty and wall - lastCluster > 0.7: rebuild()
    if G.deviceLost:
      G.deviceLost = false
      for k, v in S.imgState.mpairs:
        if v == 2: v = 0
      pendingImages = 0
    if demoMode > 0 and not demoDone and everClustered and S.feedsDone >= S.feedsTotal and
       wall - lastCluster > 1.5:
      demoDone = true
      let c = topCluster()
      case demoMode
      of 2: focusCluster(c, 0.4, 0.6)
      of 3: flyTo(S.camera, S.articles[S.clusters[c].leadId].worldX,
                  S.articles[S.clusters[c].leadId].worldY, 1.1)
      else: fitOverview()
    if quitAfter > 0 and wall - startT > quitAfter: running = false

    if wall - lastRecentCheck > 1.0:
      lastRecentCheck = wall
      anyRecent = false
      for cl in S.clusters.values:
        if wall - cl.newestAt.float < 1800:
          anyRecent = true
          break
    let camMoving = updateCamera(S.camera, dt, S.viewW, S.viewH, dragBtn != 0)
    var physMoving = false
    if S.physicsActive: physMoving = updatePositions(S, dt)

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
      let ft = (getMonoTime() - t0).inNanoseconds.float / 1e9
      if ft > 0: fpsEma = fpsEma * 0.9 + min(1.0 / max(ft, dt), 240.0) * 0.1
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
