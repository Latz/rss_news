## NewsRadar - spatial/temporal RSS news dashboard. Single-file UI layer on top of the modules in src/.
## Threading: UI thread owns all state and all Direct2D objects. feedcore fetches on its own threads and
## posts WmFetchDone when the results are ready; the UI thread converts and merges them.
import std/[math, tables, sets, algorithm, strutils, os, random, times, monotimes, unicode]
import winim/lean
import winim/inc/[psapi, shellapi]
import winsys
import feedcore/identity
import feedlink
from feedbackend import FeedMode, DaemonSetting, fmBuiltin, fmDaemon, dsAuto, dsNever
import geo, util, d2d, store, feed, fetcher, mapdata, daemonfeed

proc GetDpiForWindow(h: HWND): UINT {.stdcall, dynlib: "user32", importc.}
proc SetProcessDpiAwarenessContext(v: HANDLE): WINBOOL {.stdcall, dynlib: "user32", importc.}

const
  WM_DPICHANGED = 0x02E0
  WM_INITGFX = WM_APP + 3
  WmFeedLink = 0x8004   # WM_APP + 4 (a literal, so it also works as a `case` label on a UINT message)
  TimerFetch = 1
  TimerTick = 2
  FreshSeconds = 2 * 3600
  ClusterMaxZoom = 14.5
  RefGeoZoom = 10.0

type
  Pin = object
    wx, wy: float64
    t: int64
    idx: int32          # index into `keys`
    cat: int8
    imp: int8
    conf: float32
    fence: bool
    dup: int16          # ordinal among pins on the exact same spot (for spiral spread at high zoom)

  Pulse = object
    x, y, r: float32
    col: ColorF

  HitKind = enum hkPin, hkCluster
  Hit = object
    x, y, r: float32
    kind: HitKind
    pin: int32          # pin index (single) or first pin (cluster)
    cnt: int32

  BtnAct = enum baRange24, baRange7, baRange30, baHeat, baFence, baPlay, baRefresh, baPanel, baOpen, baHelp
  Btn = object
    r: RectF
    act: BtnAct

var
  S: NewsRadarState
  feeds: seq[Feed]
  demoMode = false
  hwnd: HWND
  ui = 1.0'f32
  cw, ch = 0                     # client size in px
  appActive = true
  storeDirty = false
  dataVer = 0                    # bumped whenever pins/read-state/fences change (cache key)
  rowsKey: array[8, float64]
  histKey: array[4, float64]
  histMax = 1'i32
  selCount = 0
  selCountKey = -1'i64
  stageLog = ""
  staticRt: ComObj               # cached scene; pulse frames only composite it + draw rings
  staticW, staticH = 0
  staticDirty = true
  resourcesPosted = false
  pulses: seq[Pulse]
  stageT0: MonoTime

  # Direct2D / DirectWrite
  factory, dwf, rt, br, heatBr: ComObj
  tfTiny, tfSmall, tfNorm, tfBold, tfTitle, tfRow, tfCard: ComObj
  gGermany, gHessen: ComObj
  originX, originY: float64

  # view
  vcx, vcy: float64              # view centre in world coords (0..1)
  zoom = 8.5
  zoomTarget = 8.5
  anchorOn = false
  anchorSx, anchorSy: float32
  anchorWx, anchorWy: float64
  panTarget = false
  panTx, panTy: float64

  # time
  spanSec = 86400'i64
  rangeStart, rangeEnd: int64
  selStart, selEnd: int64
  followNow = true
  playing = false
  tNow: float64
  lastFrame: float64
  nowT: int64

  # layers / ui state
  heat = false
  fenceMode = false
  panelOn = true
  showHelp = false
  panelScroll = 0.0'f32
  mouseX, mouseY: float32
  dragMode = 0                   # 0 none, 1 pan map, 2 tl left, 3 tl right, 4 tl move, 5 fence draw, 6 panel scroll
  dragMoved = false
  dragStartX, dragStartY: float32
  dragOff: int64
  fenceStart: GeoPoint
  fenceRadiusKm = 0.0
  hoverHit = -1
  hasFresh = false

  # layout (client px)
  mapR, tlR, panelR, topR: RectF
  trackL, trackR: float32

  # data derived for rendering
  pins: seq[Pin]
  keys: seq[string]
  rows: seq[int32]
  hits: seq[Hit]
  btns: seq[Btn]
  labelOrder: seq[int]
  placed: seq[RectF]
  histAll, histFence: seq[int32]
  cCnt, cFence, cFirst: seq[int32]
  cSx, cSy: seq[float32]
  cCat: seq[array[8, int32]]
  cMaxImp: seq[int8]
  catCol: array[8, ColorF]

  # fetch state (UI thread only)
  statusMsg = "Starte..."
  fetchBusy = false
  fetchOkFeeds, fetchTotalFeeds = 0
  lastUpdate = 0'i64
  online = false

  # bench
  benchFile = ""
  benchCpu: seq[float64]
  benchSplit = 0

let
  cBg = rgba(0.050, 0.063, 0.086)
  cPanel = rgba(0.075, 0.093, 0.122)
  cTop = rgba(0.066, 0.082, 0.108)
  cText = rgba(0.90, 0.92, 0.95)
  cMuted = rgba(0.55, 0.60, 0.68)
  cAccent = rgba(0.30, 0.62, 1.0)
  cGold = rgba(1.0, 0.78, 0.20)
  cLand = rgba(0.100, 0.128, 0.165)
  cLandHessen = rgba(0.125, 0.165, 0.215)
  cBorder = rgba(0.30, 0.38, 0.48)
  cGrid = rgba(0.5, 0.6, 0.75, 0.07)
  cBtn = rgba(0.13, 0.16, 0.21)

catCol = [rgba(0.40, 0.60, 1.0), rgba(1.0, 0.75, 0.20), rgba(0.95, 0.32, 0.32), rgba(0.75, 0.45, 0.95),
          rgba(0.30, 0.85, 0.60), rgba(0.25, 0.85, 0.90), rgba(0.65, 0.75, 0.85), rgba(0.70, 0.70, 0.76)]
const catGlyph = ["P", "V", "!", "K", "€", "S", "~", "•"]

proc withAlpha(c: ColorF, al: float32): ColorF {.inline.} = ColorF(r: c.r, g: c.g, b: c.b, a: al)
proc pxs(v: float32): float32 {.inline.} = v * ui

proc stage(n: string) =
  stageLog.add n & "=" & $((getMonoTime() - stageT0).inMilliseconds) & "ms "

proc invalidate() =
  staticDirty = true
  if hwnd != 0: InvalidateRect(hwnd, nil, FALSE)

# ------------------------------------------------------------------ data
proc rebuildPins() =
  inc dataVer
  pins.setLen(0)
  keys.setLen(0)
  var spot = initTable[(int, int), int16]()
  for k, a in S.articles:
    let p = a.location.point
    let sk = (int(p.lat * 20000), int(p.lon * 20000))
    let d = spot.getOrDefault(sk, 0)
    spot[sk] = d + 1
    keys.add k
    pins.add Pin(wx: lonToX(p.lon), wy: latToY(p.lat), t: a.publishedAt, idx: int32(keys.high),
                 cat: int8(catIndex(a.category)), imp: a.importanceScore, conf: a.location.confidence,
                 fence: inAnyFence(S.geofences, p), dup: d)

proc refreshFenceFlags() =
  inc dataVer
  for p in pins.mitems:
    p.fence = inAnyFence(S.geofences, GeoPoint(lat: yToLat(p.wy), lon: xToLon(p.wx)))

proc mergeArticles(batch: seq[Article]) =
  for a in batch:
    if a.id notin S.articles: S.articles[a.id] = a
  let cutoff = nowUnix() - RetentionDays * 86400
  var drop: seq[string]
  for k, a in S.articles:
    if a.publishedAt < cutoff and not a.bookmarked: drop.add k
  for k in drop: S.articles.del k
  rebuildPins()
  storeDirty = true

proc resetRange(span: int64) =
  spanSec = span
  rangeEnd = nowUnix()
  rangeStart = rangeEnd - span
  selStart = rangeStart
  selEnd = rangeEnd
  followNow = true
  playing = false
  S.isPlayingTimeline = false

proc genDemo(n: int) =
  var r = initRand(42)
  S.articles = initTable[string, Article]()
  let now = nowUnix()
  var pool: seq[int]
  for i, pl in gazetteer:
    if pl.kind != pkRegion: pool.add i
  for i in 0 ..< n:
    let pl = gazetteer[pool[r.rand(pool.high)]]
    let near = r.rand(1.0) < 0.55                      # bias towards Nordhessen
    let src = if near: gazetteer[pool[r.rand(40)]] else: pl
    let jit = if src.kind == pkCity: 0.03 else: 0.004
    let age = int64(pow(r.rand(1.0), 2.2) * 30 * 86400)
    let cat = Categories[r.rand(Categories.high)]
    var a = Article(id: "demo" & $i, title: "Demo " & $i & ": " & cat & " in " & src.names[0] &
                    " - Beispielmeldung mit längerem Titel für Umbruchtest", teaser: "Teaser " & $i,
                    url: "https://example.org/" & $i, publisher: "Demo", publishedAt: now - age, category: cat,
                    importanceScore: int8(1 + r.rand(8)))
    a.location = ArticleLocation(point: GeoPoint(lat: src.pt.lat + (r.rand(2.0) - 1) * jit,
                                                 lon: src.pt.lon + (r.rand(2.0) - 1) * jit),
                                 locationName: src.names[0], confidence: float32(0.2 + r.rand(0.75)))
    S.articles[a.id] = a
  rebuildPins()

# ------------------------------------------------------------------ fetching
# feedcore fetches on its own threads and posts WmFetchDone (winsys.wakeWindow); all state below is UI-thread only.
const FetchIntervalSec = 15 * 60

var
  feedStates: Table[string, FeedState]
  lastGoodItems: Table[string, seq[FeedItem]]   # last items per feed: a 304 / failed feed still has its items
  feedByUrl: Table[string, Feed]
  pendingRefresh, pendingManual: bool           # a refresh asked for while one was running

proc feedStatePath(): string = dataDir() / "feedstates.json"

proc startFetch(manual = false) =
  ## manual: fetch every feed now, ignoring the per-feed schedule / backoff (start-up, the R key, the button).
  if demoMode: return
  if not linkBuiltinActive():           # daemon mode (or the link has not chosen yet): the daemon fetches
    if manual: linkRefresh()
    return
  feeds = loadFeeds()
  feedByUrl.clear()
  var urls: seq[string]
  for f in feeds:
    feedByUrl[f.url] = f
    urls.add f.url
  let policy = FetchPolicy(timeoutSec: 15, maxItemsPerFeed: 0, maxAgeSeconds: 0, bypassSchedule: manual,
                           bypassDisabled: manual, notFoundThreshold: 8, baseIntervalSec: FetchIntervalSec,
                           userAgent: DefaultUserAgent, maxWorkers: 4)
  var seen = initHashSet[string]()
  for items in lastGoodItems.values:
    for item in items: seen.incl itemKey(item)
  let states = withoutConditionalForUncached(feedStates, urls, lastGoodItems)
  if fetchAllAsync(urls, states, seen, policy, wakeWindow, int(hwnd)):
    fetchBusy = true
    statusMsg = "Aktualisiere..."
  else:                                         # still running: onFetchDone issues it again
    pendingRefresh = true
    pendingManual = pendingManual or manual
  invalidate()

proc onFetchDone() =
  let (ready, results) = pollResults()
  if not ready: return
  fetchBusy = false
  for r in results: feedStates[r.url] = r.newState
  var urls: seq[string]
  for f in feeds: urls.add f.url
  feedStates = pruneFeedStates(feedStates, urls)
  saveFeedStates(feedStates, feedStatePath())
  discard mergeFetchResults(urls, results, lastGoodItems)   # keeps lastGoodItems current
  var batch: seq[Article]
  var ok = 0
  let now = nowUnix()
  for r in results:
    if not r.ok: continue
    inc ok
    if r.items.len > 0 and r.url in feedByUrl:
      batch.add toArticles(r.items, feedByUrl[r.url], now)
  fetchOkFeeds = ok
  fetchTotalFeeds = results.len
  online = ok > 0
  statusMsg = if ok > 0: "Online" else: "Offline (Cache)"
  if batch.len > 0:
    mergeArticles(batch)
    lastUpdate = nowUnix()
  if storeDirty: saveArticles(S.articles); storeDirty = false
  invalidate()
  if pendingRefresh:
    let manual = pendingManual
    pendingRefresh = false
    pendingManual = false
    startFetch(manual)

var daemonRowid = 0'i64   # last feeds.db row taken over

proc onFeedLink() =
  ## Events of the feedlink thread: which way is active, new rows from the daemon, feed-list changes.
  while true:
    let (ok, ev) = linkPoll()
    if not ok: break
    if ev.modeChanged or ev.mode == fmDaemon: statusMsg = ev.status
    if ev.feedsChanged:
      let added = newDaemonFeeds(loadFeeds(), ev.feeds)
      if added.len > 0: appendFeeds(added)
    if ev.modeChanged and ev.mode == fmBuiltin: startFetch(manual = true)   # the own fetching takes over
    # the first daemon event also reads what feeds.db already holds (earlier, acknowledged deliveries)
    if ev.newData or (ev.modeChanged and ev.mode == fmDaemon):
      feedByUrl.clear()
      for f in loadFeeds(): feedByUrl[f.url] = f
      let (rows, last) = readDaemonRows(daemonRowid)
      daemonRowid = last
      var batch: seq[Article]
      let now = nowUnix()
      for row in rows:
        if row.title.len > 0 and row.feedUrl in feedByUrl:
          batch.add toArticle(row.toFeedItem(), feedByUrl[row.feedUrl], now)
      if batch.len > 0:
        mergeArticles(batch)
        lastUpdate = nowUnix()
      if storeDirty: saveArticles(S.articles); storeDirty = false
      if ev.newData: linkAck(ev.upTo)   # the articles are in memory and saved: acknowledge exactly that far
  invalidate()

# ------------------------------------------------------------------ resources
proc makeFormats() =
  for f in [tfTiny, tfSmall, tfNorm, tfBold, tfTitle, tfRow, tfCard]: release(f)
  tfTiny = createTextFormat(dwf, "Segoe UI", FontWeightNormal, 10.5 * ui)
  tfSmall = createTextFormat(dwf, "Segoe UI", FontWeightNormal, 12 * ui)
  tfNorm = createTextFormat(dwf, "Segoe UI", FontWeightNormal, 13 * ui)
  tfBold = createTextFormat(dwf, "Segoe UI", FontWeightBold, 13 * ui)
  tfTitle = createTextFormat(dwf, "Segoe UI", FontWeightBold, 18 * ui)
  tfRow = createTextFormat(dwf, "Segoe UI", FontWeightSemiBold, 12.5 * ui)
  tfCard = createTextFormat(dwf, "Segoe UI", FontWeightNormal, 12 * ui)
  setWrap(tfRow, true)
  setWrap(tfCard, true)

proc buildPath(pts: openArray[(float64, float64)]): ComObj =
  result = createPath(factory)
  let sk = openSink(result)
  let p10 = worldPx(RefGeoZoom)
  var arr = newSeq[Point2F](pts.len)
  for i, (la, lo) in pts:
    arr[i] = pt(float32((lonToX(lo) - originX) * p10), float32((latToY(la) - originY) * p10))
  beginFigure(sk, arr[0])
  addLines(sk, toOpenArray(arr, 1, arr.high))
  endFigure(sk, true)
  closeSink(sk)
  release(sk)

proc ensureResources(): bool =
  if factory == nil:
    factory = createFactory()
    dwf = createDWrite()
    if factory == nil or dwf == nil: return false
    originX = lonToX(KasselLon)
    originY = latToY(KasselLat)
    stage("factories")
    gGermany = buildPath(germany)
    gHessen = buildPath(hessen)
    makeFormats()
  if rt == nil:
    rt = createHwndTarget(factory, hwnd, cw, ch)
    if rt == nil: return false
    stage("rendertarget")
    br = solidBrush(rt, cText)
    heatBr = radialBrush(rt, [GradientStop(pos: 0.0, color: rgba(1.0, 0.25, 0.05, 0.42)),
                              GradientStop(pos: 0.35, color: rgba(1.0, 0.50, 0.10, 0.20)),
                              GradientStop(pos: 0.70, color: rgba(1.0, 0.80, 0.20, 0.06)),
                              GradientStop(pos: 1.0, color: rgba(1.0, 0.90, 0.30, 0.0))])
  true

proc dropTarget() =
  release(br); release(heatBr); release(staticRt); release(rt)
  br = nil; heatBr = nil; rt = nil; staticRt = nil; staticDirty = true

# ------------------------------------------------------------------ geometry helpers
proc mapW(): float32 = mapR.right - mapR.left
proc mapH(): float32 = mapR.bottom - mapR.top
proc mapCx(): float32 = (mapR.left + mapR.right) * 0.5
proc mapCy(): float32 = (mapR.top + mapR.bottom) * 0.5

proc layout() =
  let topH = pxs(46)
  let panelW = if panelOn: min(pxs(350), cw.float32 * 0.45) else: 0.0'f32
  let tlH = pxs(124)
  topR = rectF(0, 0, cw.float32, topH)
  panelR = rectF(cw.float32 - panelW, topH, cw.float32, ch.float32)
  mapR = rectF(0, topH, cw.float32 - panelW, ch.float32 - tlH)
  tlR = rectF(0, ch.float32 - tlH, cw.float32 - panelW, ch.float32)
  trackL = pxs(24)
  trackR = tlR.right - pxs(24)

proc toScreenX(wx: float64, pp: float64): float32 {.inline.} = float32((wx - vcx) * pp) + mapCx()
proc toScreenY(wy: float64, pp: float64): float32 {.inline.} = float32((wy - vcy) * pp) + mapCy()

proc screenToWorld(x, y: float32): (float64, float64) =
  let pp = worldPx(zoom)
  (vcx + (x - mapCx()).float64 / pp, vcy + (y - mapCy()).float64 / pp)

proc clampView() =
  zoom = clamp(zoom, MinZoom.float64, MaxZoom.float64)
  zoomTarget = clamp(zoomTarget, MinZoom.float64, MaxZoom.float64)
  vcx = clamp(vcx, 0.0, 1.0)
  vcy = clamp(vcy, 0.02, 0.98)

proc syncViewport() =
  S.viewport.center = GeoPoint(lat: yToLat(vcy), lon: xToLon(vcx))
  S.viewport.zoomLevel = zoom.float32
  let (x0, y0) = screenToWorld(mapR.left, mapR.top)
  let (x1, y1) = screenToWorld(mapR.right, mapR.bottom)
  S.viewport.bounds = GeoBoundingBox(minLat: yToLat(y1), maxLat: yToLat(y0), minLon: xToLon(x0), maxLon: xToLon(x1))
  S.timeRange = TimeRange(startTime: selStart, endTime: selEnd)
  S.activeTimeMarker = selEnd

proc flyTo(lat, lon: float64, z: float64 = -1) =
  panTx = lonToX(lon); panTy = latToY(lat); panTarget = true
  if z > 0: zoomTarget = clamp(z, MinZoom.float64, MaxZoom.float64)
  anchorOn = false

proc zoomAt(x, y: float32, newTarget: float64) =
  let (wx, wy) = screenToWorld(x, y)
  anchorOn = true; anchorSx = x; anchorSy = y; anchorWx = wx; anchorWy = wy
  zoomTarget = clamp(newTarget, MinZoom.float64, MaxZoom.float64)
  panTarget = false

proc tlX(t: int64): float32 =
  trackL + float32((t - rangeStart).float64 / max(1, rangeEnd - rangeStart).float64) * (trackR - trackL)
proc tlT(x: float32): int64 =
  rangeStart + int64(clamp((x - trackL) / (trackR - trackL), 0.0'f32, 1.0'f32).float64 * (rangeEnd - rangeStart).float64)

proc minSelWidth(): int64 = max(900'i64, spanSec div 150)

proc animMode(): int =
  ## 0 = idle (no wakeups at all), 1 = pulse only (30 Hz), 2 = full rate
  if IsWindow(hwnd) == 0 or IsIconic(hwnd) != 0 or not appActive: return 0
  if playing or anchorOn or panTarget or abs(zoomTarget - zoom) > 0.002: return 2
  if hasFresh: return 1
  0

# ------------------------------------------------------------------ drawing primitives
proc fill(c: ColorF) {.inline.} = setColor(br, c)

proc txt(s: string, x, y, w, h: float32, tf: ComObj, c: ColorF, ha: uint32 = AlignLeading, va: uint32 = 0) =
  setAlign(tf, ha, va)
  setColor(br, c)
  drawText(rt, s, tf, rectF(x, y, x + w, y + h), br)

proc button(label: string, x: var float32, y, h: float32, act: BtnAct, active = false) =
  let w = pxs(18) + label.runeLen.float32 * pxs(7.4)
  let r = rectF(x, y, x + w, y + h)
  fill(if active: withAlpha(cAccent, 0.9) else: cBtn)
  fillRound(rt, r, pxs(5), br)
  txt(label, r.left, r.top, w, h, tfSmall, if active: rgba(0.02, 0.05, 0.1) else: cText, AlignCenter, 2)
  btns.add Btn(r: r, act: act)
  x += w + pxs(6)

# ------------------------------------------------------------------ map layers
proc drawGrid(pp: float64) =
  const steps = [20.0, 10.0, 5.0, 2.0, 1.0, 0.5, 0.2, 0.1, 0.05, 0.02, 0.01, 0.005]
  var step = 20.0
  for s in steps:
    if s / 360.0 * pp >= pxs(90): step = s
  fill(cGrid)
  var lon = floor(xToLon(vcx - (mapW() * 0.5).float64 / pp) / step) * step
  let lonMax = xToLon(vcx + (mapW() * 0.5).float64 / pp)
  while lon <= lonMax + step:
    let x = toScreenX(lonToX(lon), pp)
    drawLine(rt, pt(x, mapR.top), pt(x, mapR.bottom), br, 1)
    lon += step
  let latTop = yToLat(vcy - (mapH() * 0.5).float64 / pp)
  let latBot = yToLat(vcy + (mapH() * 0.5).float64 / pp)
  var lat = floor(min(latTop, latBot) / step) * step
  while lat <= max(latTop, latBot) + step:
    let y = toScreenY(latToY(lat), pp)
    drawLine(rt, pt(mapR.left, y), pt(mapR.right, y), br, 1)
    lat += step

proc drawLand(pp: float64) =
  let k = pp / worldPx(RefGeoZoom)
  setTransform(rt, Matrix3x2(m11: k.float32, m22: k.float32,
                             dx: float32((originX - vcx) * pp) + mapCx(), dy: float32((originY - vcy) * pp) + mapCy()))
  fill(cLand); fillGeometry(rt, gGermany, br)
  fill(cLandHessen); fillGeometry(rt, gHessen, br)
  fill(cBorder); drawGeometry(rt, gGermany, br, float32(1.3 / k))
  fill(withAlpha(cAccent, 0.45)); drawGeometry(rt, gHessen, br, float32(1.1 / k))
  identity(rt)

proc overlaps(r: RectF): bool =
  for p in placed:
    if r.left < p.right and r.right > p.left and r.top < p.bottom and r.bottom > p.top: return true

proc drawLabels(pp: float64) =
  placed.setLen(0)
  for i in labelOrder:
    let pl = gazetteer[i]
    if pl.minZoom > zoom: break
    let x = toScreenX(lonToX(pl.pt.lon), pp)
    let y = toScreenY(latToY(pl.pt.lat), pp)
    if x < mapR.left - 80 or x > mapR.right + 80 or y < mapR.top - 20 or y > mapR.bottom + 20: continue
    let major = pl.minZoom < 5
    let tf = if major: tfBold else: tfSmall
    let w = pl.names[0].runeLen.float32 * pxs(if major: 7.6 else: 6.6)
    let r = rectF(x + pxs(6), y - pxs(9), x + pxs(6) + w, y + pxs(9))
    if overlaps(r): continue
    placed.add r
    let isLm = pl.kind in {pkLandmark, pkInfra}
    fill(if isLm: withAlpha(cGold, 0.6) else: withAlpha(cMuted, 0.9))
    fillCircle(rt, x, y, pxs(if major: 3.2 else: 2.4), br)
    txt(pl.names[0], r.left, r.top, w + 4, pxs(18), tf, if isLm: withAlpha(cGold, 0.8) else: withAlpha(cText, 0.72))

proc drawFences(pp: float64) =
  proc one(c: GeoPoint, km: float64, name: string, preview: bool) =
    let x = toScreenX(lonToX(c.lon), pp)
    let y = toScreenY(latToY(c.lat), pp)
    let rpx = float32(km * 1000.0 / metersPerPixel(c.lat, zoom))
    if rpx < 1 or x + rpx < mapR.left or x - rpx > mapR.right or y + rpx < mapR.top or y - rpx > mapR.bottom: return
    fill(withAlpha(cGold, if preview: 0.10 else: 0.05)); fillCircle(rt, x, y, rpx, br)
    fill(withAlpha(cGold, 0.85)); drawCircle(rt, x, y, rpx, br, pxs(1.6))
    if not preview and rpx > pxs(40):
      txt(name, x - pxs(90), y - rpx - pxs(20), pxs(180), pxs(18), tfSmall, withAlpha(cGold, 0.95), AlignCenter)
    if preview:
      txt($round(km, 1) & " km", x - pxs(60), y + rpx + pxs(4), pxs(120), pxs(18), tfSmall, cGold, AlignCenter)
  for f in S.geofences: one(f.center, f.radiusKm, f.name, false)
  if dragMode == 5 and fenceRadiusKm > 0: one(fenceStart, fenceRadiusKm, "", true)

var hW, hX, hY: seq[float32]

proc drawHeat(pp: float64) =
  ## Weights are binned into a coarse screen grid first, so cost is bounded by cells, not pins.
  let rr = pxs(52)
  let cell = pxs(18)
  let gw = int(mapW() / cell) + 2
  let gh = int(mapH() / cell) + 2
  let n = gw * gh
  if hW.len != n: hW.setLen(n); hX.setLen(n); hY.setLen(n)
  for i in 0 ..< n: hW[i] = 0; hX[i] = 0; hY[i] = 0
  for p in pins:
    if p.t < selStart or p.t > selEnd: continue
    let x = toScreenX(p.wx, pp)
    let y = toScreenY(p.wy, pp)
    let cx = int((x - mapR.left) / cell)
    let cy = int((y - mapR.top) / cell)
    if cx < 0 or cy < 0 or cx >= gw or cy >= gh: continue
    let w = (0.45'f32 + 0.55'f32 * p.conf) * (0.6'f32 + 0.1'f32 * p.imp.float32)
    let c = cy * gw + cx
    hW[c] += w; hX[c] += x * w; hY[c] += y * w
  for c in 0 ..< n:
    let w = hW[c]
    if w <= 0: continue
    let x = hX[c] / w
    let y = hY[c] / w
    let r = rr * (0.8 + 0.15 * min(w, 6.0'f32))
    setOpacity(heatBr, min(1.0'f32, 0.35'f32 + 0.30'f32 * log2(1.0'f32 + w)))
    setBrushTransform(heatBr, Matrix3x2(m11: r, m22: r, dx: x, dy: y))
    fillCircle(rt, x, y, r, heatBr)

proc drawPin(x, y: float32, p: Pin, selected, fresh: bool, phase: float32) =
  let r = pxs(3.6 + p.imp.float32 * 0.55)
  let a = 0.30'f32 + 0.70'f32 * p.conf
  let col = catCol[p.cat]
  if fresh: pulses.add Pulse(x: x, y: y, r: r, col: col)
  if p.fence:
    fill(withAlpha(cGold, 0.95)); drawCircle(rt, x, y, r + pxs(2.6), br, pxs(1.7))
  fill(withAlpha(col, a)); fillCircle(rt, x, y, r, br)
  fill(withAlpha(rgba(1, 1, 1), 0.75 * a)); drawCircle(rt, x, y, r, br, pxs(1))
  if selected:
    fill(rgba(1, 1, 1)); drawCircle(rt, x, y, r + pxs(5), br, pxs(2))

proc drawPins(pp: float64) =
  hits.setLen(0)
  pulses.setLen(0)
  hasFresh = false
  let phase = float32(tNow mod 1.6 / 1.6)
  let refT = min(nowT, selEnd)
  let cell = pxs(54)
  let gw = int(mapW() / cell) + 2
  let gh = int(mapH() / cell) + 2
  let clusterOn = zoom < ClusterMaxZoom
  if clusterOn:
    let n = gw * gh
    if cCnt.len != n:
      cCnt.setLen(n); cFence.setLen(n); cFirst.setLen(n); cSx.setLen(n); cSy.setLen(n); cCat.setLen(n); cMaxImp.setLen(n)
    for i in 0 ..< n:
      cCnt[i] = 0; cFence[i] = 0; cSx[i] = 0; cSy[i] = 0; cMaxImp[i] = 0
      for j in 0 ..< 8: cCat[i][j] = 0
  let selKey = S.selectedArticleId
  var selPin = -1
  let margin = pxs(30)
  for i in 0 ..< pins.len:
    let p = addr pins[i]
    if p.t < selStart or p.t > selEnd: continue
    var x = toScreenX(p.wx, pp)
    var y = toScreenY(p.wy, pp)
    if x < mapR.left - margin or x > mapR.right + margin or y < mapR.top - margin or y > mapR.bottom + margin: continue
    if selKey.len > 0 and keys[p.idx] == selKey: selPin = i
    if clusterOn:
      let cx = int((x - mapR.left) / cell)
      let cy = int((y - mapR.top) / cell)
      if cx < 0 or cy < 0 or cx >= gw or cy >= gh: continue
      let c = cy * gw + cx
      if cCnt[c] == 0: cFirst[c] = int32(i)
      inc cCnt[c]
      cSx[c] += x; cSy[c] += y
      inc cCat[c][p.cat]
      if p.fence: inc cFence[c]
      if p.imp > cMaxImp[c]: cMaxImp[c] = p.imp
      if refT - p.t < FreshSeconds: hasFresh = true
    else:
      if p.dup > 0:     # spread stacked pins in a spiral
        let ang = p.dup.float32 * 2.39996
        let rad = pxs(7) * sqrt(p.dup.float32)
        x += cos(ang) * rad; y += sin(ang) * rad
      let fresh = refT - p.t < FreshSeconds
      if fresh: hasFresh = true
      drawPin(x, y, p[], i == selPin, fresh, phase)
      hits.add Hit(x: x, y: y, r: pxs(7 + p.imp.float32 * 0.55), kind: hkPin, pin: int32(i), cnt: 1)
  if clusterOn:
    for c in 0 ..< gw * gh:
      let n = cCnt[c]
      if n == 0: continue
      let x = cSx[c] / n.float32
      let y = cSy[c] / n.float32
      if n == 1:
        let p = pins[cFirst[c]]
        let fresh = refT - p.t < FreshSeconds
        drawPin(x, y, p, int(cFirst[c]) == selPin, fresh, phase)
        hits.add Hit(x: x, y: y, r: pxs(7 + p.imp.float32 * 0.55), kind: hkPin, pin: cFirst[c], cnt: 1)
      else:
        var top = 0
        for j in 1 ..< 8:
          if cCat[c][j] > cCat[c][top]: top = j
        let r = min(pxs(30), pxs(11) + pxs(4.2) * log2(n.float32))
        let col = catCol[top]
        if cFence[c] > 0:
          fill(withAlpha(cGold, 0.95)); drawCircle(rt, x, y, r + pxs(3), br, pxs(2))
        fill(withAlpha(col, 0.28)); fillCircle(rt, x, y, r + pxs(5), br)
        fill(withAlpha(col, 0.92)); fillCircle(rt, x, y, r, br)
        fill(withAlpha(rgba(1, 1, 1), 0.85)); drawCircle(rt, x, y, r, br, pxs(1.2))
        txt($n, x - r, y - r, r * 2, r * 2, tfBold, rgba(0.02, 0.04, 0.08), AlignCenter, 2)
        fill(rgba(1, 1, 1)); fillCircle(rt, x + r * 0.78, y - r * 0.78, pxs(7), br)
        txt(catGlyph[top], x + r * 0.78 - pxs(7), y - r * 0.78 - pxs(7), pxs(14), pxs(14), tfTiny, rgba(0.05, 0.07, 0.1), AlignCenter, 2)
        hits.add Hit(x: x, y: y, r: r + pxs(3), kind: hkCluster, pin: cFirst[c], cnt: n)
  # selected pin hidden inside a cluster: still mark it
  if selPin >= 0 and clusterOn:
    let p = pins[selPin]
    fill(rgba(1, 1, 1)); drawCircle(rt, toScreenX(p.wx, pp), toScreenY(p.wy, pp), pxs(9), br, pxs(2))

# ------------------------------------------------------------------ panel / cards
proc buildRows() =
  let key = [selStart.float64, selEnd.float64, zoom, vcx, vcy, dataVer.float64, mapR.right.float64, mapR.bottom.float64]
  if key == rowsKey and rows.len > 0: return       # nothing that affects the list changed
  rowsKey = key
  rows.setLen(0)
  let b = S.viewport.bounds
  for i in 0 ..< pins.len:
    let p = pins[i]
    if p.t < selStart or p.t > selEnd: continue
    let lat = yToLat(p.wy)
    let lon = xToLon(p.wx)
    if lat < b.minLat or lat > b.maxLat or lon < b.minLon or lon > b.maxLon: continue
    rows.add int32(i)
  rows.sort(proc(a, b: int32): int =
    let pa = pins[a]
    let pb = pins[b]
    if pa.fence != pb.fence: return (if pa.fence: -1 else: 1)
    cmp(pb.t, pa.t))
  if rows.len > 400: rows.setLen(400)

proc rowH(): float32 = pxs(64)

proc drawPanel() =
  if not panelOn: return
  fill(cPanel); fillRect(rt, panelR, br)
  fill(withAlpha(cBorder, 0.5)); drawLine(rt, pt(panelR.left, panelR.top), pt(panelR.left, panelR.bottom), br, 1)
  let hdr = pxs(34)
  txt("Meldungen im Ausschnitt: " & $rows.len, panelR.left + pxs(12), panelR.top + pxs(8), panelR.right - panelR.left - pxs(24),
      pxs(20), tfBold, cText)
  let listTop = panelR.top + hdr
  pushClip(rt, rectF(panelR.left, listTop, panelR.right, panelR.bottom))
  let rh = rowH()
  let maxScroll = max(0.0'f32, rows.len.float32 * rh - (panelR.bottom - listTop))
  panelScroll = clamp(panelScroll, 0.0'f32, maxScroll)
  let first = max(0, int(panelScroll / rh))
  for ri in first ..< rows.len:
    let y = listTop + ri.float32 * rh - panelScroll
    if y > panelR.bottom: break
    let p = pins[rows[ri]]
    let key = keys[p.idx]
    let a = S.articles.getOrDefault(key)
    let selected = key == S.selectedArticleId
    let x0 = panelR.left
    let r = rectF(x0 + pxs(6), y + pxs(2), panelR.right - pxs(6), y + rh - pxs(2))
    if selected: fill(withAlpha(cAccent, 0.18)); fillRound(rt, r, pxs(5), br)
    fill(catCol[p.cat]); fillRect(rt, rectF(r.left, r.top + pxs(4), r.left + pxs(3), r.bottom - pxs(4)), br)
    pushClip(rt, r)
    let tcol = if a.readStatus: cMuted else: cText
    txt(a.title, r.left + pxs(12), r.top + pxs(3), r.right - r.left - pxs(30), pxs(36), tfRow, tcol)
    var meta = a.publisher & " · " & a.category & " · " & ago(nowT, a.publishedAt) & " · " & a.location.locationName
    if not a.location.isExplicitGeoRSS: meta.add " " & $int(a.location.confidence * 100) & "%"
    txt(meta, r.left + pxs(12), r.top + pxs(39), r.right - r.left - pxs(24), pxs(16), tfTiny, cMuted)
    if p.fence: txt("◉", r.right - pxs(20), r.top + pxs(3), pxs(16), pxs(16), tfSmall, cGold)
    if a.bookmarked: txt("★", r.right - pxs(20), r.top + pxs(20), pxs(16), pxs(16), tfSmall, cGold)
    popClip(rt)
  popClip(rt)
  if rows.len == 0:
    txt("Keine Meldungen für Zeitraum/Ausschnitt.", panelR.left + pxs(12), listTop + pxs(12), panelR.right - panelR.left - pxs(24),
        pxs(20), tfSmall, cMuted)

proc drawCard() =
  if S.selectedArticleId.len == 0 or S.selectedArticleId notin S.articles: return
  let a = S.articles[S.selectedArticleId]
  let w = min(pxs(560), mapW() - pxs(24))
  let h = pxs(118)
  let r = rectF(mapR.left + pxs(12), mapR.bottom - h - pxs(10), mapR.left + pxs(12) + w, mapR.bottom - pxs(10))
  fill(withAlpha(cPanel, 0.96)); fillRound(rt, r, pxs(8), br)
  fill(withAlpha(catCol[catIndex(a.category)], 0.9)); drawRound(rt, r, pxs(8), br, pxs(1.2))
  pushClip(rt, r)
  txt(a.title, r.left + pxs(12), r.top + pxs(8), w - pxs(24), pxs(38), tfRow, cText)
  txt(a.teaser, r.left + pxs(12), r.top + pxs(46), w - pxs(24), pxs(44), tfCard, withAlpha(cText, 0.75))
  txt(a.publisher & " · " & fmtLocal(a.publishedAt, "dd.MM. HH:mm") & " · " & a.location.locationName &
      " (" & $int(a.location.confidence * 100) & "%)   —   Enter/Klick: im Browser öffnen",
      r.left + pxs(12), r.bottom - pxs(22), w - pxs(24), pxs(16), tfTiny, cMuted)
  popClip(rt)
  btns.add Btn(r: r, act: baOpen)

proc drawHoverTip() =
  if hoverHit < 0 or hoverHit >= hits.len: return
  let h = hits[hoverHit]
  var line1, line2: string
  if h.kind == hkPin:
    let a = S.articles.getOrDefault(keys[pins[h.pin].idx])
    line1 = a.title
    line2 = a.publisher & " · " & ago(nowT, a.publishedAt) & " · " & a.location.locationName
  else:
    line1 = $h.cnt & " Meldungen — Klick zum Hineinzoomen"
    line2 = ""
  let w = pxs(330)
  let hh = if line2.len > 0: pxs(62) else: pxs(30)
  var x = h.x + pxs(14)
  var y = h.y - hh - pxs(6)
  if x + w > mapR.right - 4: x = h.x - w - pxs(14)
  if y < mapR.top + 4: y = h.y + pxs(14)
  let r = rectF(x, y, x + w, y + hh)
  fill(withAlpha(rgba(0.03, 0.04, 0.06), 0.94)); fillRound(rt, r, pxs(6), br)
  fill(withAlpha(cBorder, 0.9)); drawRound(rt, r, pxs(6), br, 1)
  pushClip(rt, r)
  txt(line1, x + pxs(8), y + pxs(5), w - pxs(16), pxs(38), if line2.len > 0: tfRow else: tfSmall, cText)
  if line2.len > 0: txt(line2, x + pxs(8), y + hh - pxs(19), w - pxs(16), pxs(16), tfTiny, cMuted)
  popClip(rt)

# ------------------------------------------------------------------ timeline
proc drawTimeline() =
  fill(cTop); fillRect(rt, tlR, br)
  fill(withAlpha(cBorder, 0.5)); drawLine(rt, pt(tlR.left, tlR.top), pt(tlR.right, tlR.top), br, 1)
  let top = tlR.top + pxs(26)
  let bot = tlR.bottom - pxs(30)
  let tw = trackR - trackL
  let bins = max(8, int(tw / pxs(5)))
  let key = [rangeStart.float64, rangeEnd.float64, bins.float64, dataVer.float64]
  let dur = max(1, rangeEnd - rangeStart).float64
  if histKey != key or histAll.len != bins:
    histKey = key
    histAll.setLen(bins); histFence.setLen(bins)
    for i in 0 ..< bins: histAll[i] = 0; histFence[i] = 0
    histMax = 1
    for p in pins:
      if p.t < rangeStart or p.t > rangeEnd: continue
      let b = min(bins - 1, int((p.t - rangeStart).float64 / dur * bins.float64))
      inc histAll[b]
      if p.fence: inc histFence[b]
      if histAll[b] > histMax: histMax = histAll[b]
  let mx = histMax
  let bw = tw / bins.float32
  for i in 0 ..< bins:
    if histAll[i] == 0: continue
    let x = trackL + i.float32 * bw
    let hAll = (bot - top) * histAll[i].float32 / mx.float32
    let hF = (bot - top) * histFence[i].float32 / mx.float32
    let inSel = (rangeStart + int64((i.float64 + 0.5) / bins.float64 * dur)) in selStart .. selEnd
    fill(if inSel: withAlpha(cAccent, 0.85) else: withAlpha(cMuted, 0.35))
    fillRect(rt, rectF(x + 0.5, bot - hAll, x + bw - 0.5, bot), br)
    if hF > 0:
      fill(withAlpha(cGold, if inSel: 0.95 else: 0.45))
      fillRect(rt, rectF(x + 0.5, bot - hF, x + bw - 0.5, bot), br)
  fill(withAlpha(cMuted, 0.6)); drawLine(rt, pt(trackL, bot), pt(trackR, bot), br, 1)
  # axis ticks
  let tickStep = if spanSec <= 86400: 3 * 3600'i64 elif spanSec <= 7 * 86400: 86400'i64 else: 5 * 86400'i64
  var t = (rangeStart div tickStep + 1) * tickStep
  if spanSec > 86400:   # align to local midnight for day ticks
    let off = int64(fromUnix(rangeStart).local().utcOffset)  # seconds west of UTC
    t = ((rangeStart - off) div tickStep + 1) * tickStep + off
  while t < rangeEnd:
    let x = tlX(t)
    fill(withAlpha(cMuted, 0.5)); drawLine(rt, pt(x, bot), pt(x, bot + pxs(5)), br, 1)
    txt(fmtLocal(t, if spanSec <= 86400: "HH:mm" else: "dd.MM."), x - pxs(30), bot + pxs(6), pxs(60), pxs(16), tfTiny, cMuted, AlignCenter)
    t += tickStep
  # selection
  let sx0 = tlX(selStart)
  let sx1 = tlX(selEnd)
  fill(withAlpha(rgba(1, 1, 1), 0.10)); fillRect(rt, rectF(sx0, top - pxs(4), sx1, bot), br)
  fill(cAccent)
  fillRound(rt, rectF(sx0 - pxs(3), top - pxs(6), sx0 + pxs(3), bot + pxs(2)), pxs(2), br)
  fillRound(rt, rectF(sx1 - pxs(3), top - pxs(6), sx1 + pxs(3), bot + pxs(2)), pxs(2), br)
  txt(fmtLocal(selStart, "dd.MM. HH:mm") & "  –  " & fmtLocal(selEnd, "dd.MM. HH:mm"), trackL, tlR.top + pxs(4), pxs(300), pxs(18), tfSmall, cText)
  let cntKey = selStart + selEnd + dataVer
  var cnt = selCount
  if cntKey != selCountKey:
    cnt = 0
    for p in pins:
      if p.t >= selStart and p.t <= selEnd: inc cnt
    selCount = cnt; selCountKey = cntKey
  txt($cnt & " Meldungen im Zeitfenster", trackR - pxs(260), tlR.top + pxs(4), pxs(260), pxs(18), tfSmall, cMuted, AlignTrailing)
  # "now" marker
  if rangeEnd - nowT < 120:
    fill(withAlpha(cGold, 0.7)); drawLine(rt, pt(trackR, top - pxs(4)), pt(trackR, bot), br, pxs(1.2))

proc drawTopBar() =
  fill(cTop); fillRect(rt, topR, br)
  fill(withAlpha(cBorder, 0.5)); drawLine(rt, pt(0, topR.bottom), pt(topR.right, topR.bottom), br, 1)
  txt("NewsRadar", pxs(14), 0, pxs(130), topR.bottom, tfTitle, cText, AlignLeading, 2)
  var x = pxs(150)
  let y = pxs(9)
  let h = topR.bottom - pxs(18)
  button("24 Std.", x, y, h, baRange24, spanSec == 86400)
  button("7 Tage", x, y, h, baRange7, spanSec == 7 * 86400)
  button("30 Tage", x, y, h, baRange30, spanSec == 30 * 86400)
  x += pxs(10)
  button("Heatmap", x, y, h, baHeat, heat)
  button("Zone +", x, y, h, baFence, fenceMode)
  button(if playing: "❚❚ Pause" else: "▶ Abspielen", x, y, h, baPlay, playing)
  button("Aktualisieren", x, y, h, baRefresh)
  button("Liste", x, y, h, baPanel, panelOn)
  button("?", x, y, h, baHelp, showHelp)
  let st = statusMsg
  let stamp = if lastUpdate > 0: " · Stand " & fmtLocal(lastUpdate, "HH:mm") else: ""
  let s = st & " · " & $S.articles.len & " Meldungen" & stamp
  let sw = pxs(300)
  if x + sw < topR.right:
    fill(if online: rgba(0.3, 0.9, 0.5) else: rgba(0.9, 0.6, 0.3))
    fillCircle(rt, topR.right - sw - pxs(10), topR.bottom * 0.5, pxs(4), br)
    txt(s, topR.right - sw, 0, sw - pxs(12), topR.bottom, tfSmall, cMuted, AlignTrailing, 2)

proc drawHelp() =
  if not showHelp: return
  let lines = ["Maus: Ziehen = Karte verschieben · Rad = Zoom · Doppelklick = hineinzoomen",
               "Pin/Cluster: Klick = auswählen / aufzoomen · Liste: Klick = zentrieren, Doppelklick = öffnen",
               "Zeitleiste: Griffe ziehen, Fenster verschieben, Klick = Fenster zentrieren, Doppelklick = alles",
               "Leertaste Abspielen · 1/2/3 Zeitraum · H Heatmap · G Zone zeichnen (Ziehen) · Rechtsklick auf Zone = löschen",
               "R Aktualisieren · B Lesezeichen · Tab Liste · Home Kassel · Enter öffnen · Esc Auswahl aufheben · +/- Zoom",
               "Feeds: %APPDATA%\\newsradar\\feeds.txt   ·   Pins: Farbe=Kategorie, Größe=Wichtigkeit, Transparenz=Ortssicherheit, Ring=Frisch/Zone"]
  let w = min(pxs(760), mapW() - pxs(24))
  let r = rectF(mapR.left + pxs(12), mapR.top + pxs(12), mapR.left + pxs(12) + w, mapR.top + pxs(24) + lines.len.float32 * pxs(20))
  fill(withAlpha(rgba(0.03, 0.04, 0.06), 0.94)); fillRound(rt, r, pxs(8), br)
  for i, l in lines:
    txt(l, r.left + pxs(12), r.top + pxs(8) + i.float32 * pxs(20), w - pxs(24), pxs(18), tfSmall, cText)

# ------------------------------------------------------------------ frame
proc stepAnimations(dt: float64) =
  let k = 1.0 - exp(-dt * 14.0)
  if anchorOn:
    zoom += (zoomTarget - zoom) * k
    if abs(zoomTarget - zoom) < 0.002: zoom = zoomTarget; anchorOn = false
    let pp = worldPx(zoom)
    vcx = anchorWx - (anchorSx - mapCx()).float64 / pp
    vcy = anchorWy - (anchorSy - mapCy()).float64 / pp
  elif panTarget or abs(zoomTarget - zoom) > 0.002:
    zoom += (zoomTarget - zoom) * k
    if abs(zoomTarget - zoom) < 0.002: zoom = zoomTarget
    if panTarget:
      vcx += (panTx - vcx) * k; vcy += (panTy - vcy) * k
      if abs(panTx - vcx) * worldPx(zoom) < 0.5 and abs(panTy - vcy) * worldPx(zoom) < 0.5:
        vcx = panTx; vcy = panTy; panTarget = false
  if playing:
    let width = selEnd - selStart
    let step = int64(dt * spanSec.float64 / 25.0)
    selStart += step; selEnd += step
    if selEnd >= rangeEnd:
      selStart = rangeStart; selEnd = rangeStart + width
  clampView()

proc drawScene() =
  clear(rt, cBg)
  let pp = worldPx(zoom)
  pushClip(rt, mapR)
  drawGrid(pp)
  drawLand(pp)
  drawLabels(pp)
  drawFences(pp)
  if heat: drawHeat(pp)
  drawPins(pp)
  drawHoverTip()
  drawCard()
  drawHelp()
  popClip(rt)
  drawTimeline()
  drawPanel()
  drawTopBar()
  if demoMode:
    txt("DEMO", cw.float32 - pxs(70), pxs(52), pxs(60), pxs(18), tfTiny, cGold, AlignTrailing)

proc render() =
  ## Two-tier rendering: the full scene is drawn into `staticRt` only when something changed
  ## (staticDirty); frames that merely animate pulse rings blit that bitmap and draw the rings.
  if hwnd == 0 or cw <= 0 or ch <= 0: return
  if not ensureResources(): return
  tNow = epochTime()
  nowT = int64(tNow)
  let dt = clamp(tNow - lastFrame, 0.0, 0.1)
  lastFrame = tNow
  let t0 = getMonoTime()
  if staticRt == nil or staticW != cw or staticH != ch:
    release(staticRt)
    staticRt = createCompatibleTarget(rt, cw, ch)
    staticW = cw; staticH = ch
    staticDirty = true
  if staticRt == nil: return
  if staticDirty:
    staticDirty = false
    layout()
    stepAnimations(dt)
    syncViewport()
    buildRows()
    btns.setLen(0)
    let mainRt = rt
    rt = staticRt
    beginDraw(rt)
    drawScene()
    let hr = endDraw(rt)
    rt = mainRt
    if hr == D2DERR_RECREATE_TARGET: dropTarget(); return
  beginDraw(rt)
  let bmp = getBitmap(staticRt)
  drawBitmap(rt, bmp, rectF(0, 0, cw.float32, ch.float32))
  release(bmp)
  if pulses.len > 0:
    let phase = float32(tNow mod 1.6 / 1.6)
    pushClip(rt, mapR)
    for p in pulses:
      fill(withAlpha(p.col, 0.6 * (1 - phase)))
      drawCircle(rt, p.x, p.y, p.r + pxs(18) * phase, br, pxs(2))
    popClip(rt)
  benchCpu.add (getMonoTime() - t0).inNanoseconds.float64 / 1e6
  if endDraw(rt) == D2DERR_RECREATE_TARGET: dropTarget()

# ------------------------------------------------------------------ actions
proc openUrl(u: string) =
  if u.startsWith("http://") or u.startsWith("https://"):     # never shell-execute other schemes from feed data
    let w = wz(u)
    discard ShellExecuteW(0, L"open", cast[LPCWSTR](unsafeAddr w[0]), nil, nil, SW_SHOWNORMAL)

proc selectArticle(key: string, center: bool) =
  S.selectedArticleId = key
  if key.len > 0 and key in S.articles:
    S.articles[key].readStatus = true
    inc dataVer
    storeDirty = true
    if center:
      let a = S.articles[key]
      flyTo(a.location.point.lat, a.location.point.lon, max(zoomTarget, 11.0))

proc doButton(a: BtnAct) =
  case a
  of baRange24: resetRange(86400)
  of baRange7: resetRange(7 * 86400)
  of baRange30: resetRange(30 * 86400)
  of baHeat: heat = not heat
  of baFence: fenceMode = not fenceMode
  of baPlay:
    playing = not playing
    S.isPlayingTimeline = playing
    if playing:
      followNow = false
      if selStart <= rangeStart + 1 and selEnd >= rangeEnd - 1: selEnd = selStart + max(minSelWidth(), spanSec div 8)
  of baRefresh: startFetch(manual = true)
  of baPanel: panelOn = not panelOn
  of baHelp: showHelp = not showHelp
  of baOpen:
    if S.selectedArticleId in S.articles: openUrl(S.articles[S.selectedArticleId].url)

proc hitBtn(x, y: float32): int =
  for i in countdown(btns.high, 0):
    let r = btns[i].r
    if x >= r.left and x <= r.right and y >= r.top and y <= r.bottom: return i
  -1

proc inRect(r: RectF, x, y: float32): bool = x >= r.left and x <= r.right and y >= r.top and y <= r.bottom

proc hitMap(x, y: float32): int =
  var best = -1
  var bd = 1e9'f32
  for i, h in hits:
    let d = (h.x - x) * (h.x - x) + (h.y - y) * (h.y - y)
    if d <= (h.r + pxs(3)) * (h.r + pxs(3)) and d < bd: bd = d; best = i
  best

proc clickMap(x, y: float32) =
  let hi = hitMap(x, y)
  if hi < 0:
    S.selectedArticleId = ""
  else:
    let h = hits[hi]
    if h.kind == hkPin:
      selectArticle(keys[pins[h.pin].idx], false)
    else:
      zoomAt(x, y, zoom + 2.0)
      let (wx, wy) = screenToWorld(h.x, h.y)
      panTx = wx; panTy = wy; panTarget = true; anchorOn = false
      zoomTarget = clamp(zoom + 2.0, MinZoom.float64, MaxZoom.float64)

proc rowAt(y: float32): int =
  let listTop = panelR.top + pxs(34)
  if y < listTop: return -1
  let i = int((y - listTop + panelScroll) / rowH())
  if i >= 0 and i < rows.len: i else: -1

proc cursorGeo(x, y: float32): GeoPoint =
  let (wx, wy) = screenToWorld(x, y)
  GeoPoint(lat: yToLat(wy), lon: xToLon(wx))

proc deleteFenceAt(x, y: float32) =
  let g = cursorGeo(x, y)
  var best = -1
  for i, f in S.geofences:
    if haversineKm(f.center, g) <= f.radiusKm and (best < 0 or f.radiusKm < S.geofences[best].radiusKm): best = i
  if best >= 0:
    S.geofences.delete(best)
    saveFences(S.geofences)
    refreshFenceFlags()

# ------------------------------------------------------------------ window proc
proc loword(v: LPARAM): int = int(cast[int16](v and 0xFFFF))
proc hiword(v: LPARAM): int = int(cast[int16]((v shr 16) and 0xFFFF))

proc applyDpi() =
  let d = GetDpiForWindow(hwnd)
  ui = (if d == 0: 96 else: d.int).float32 / 96.0
  if factory != nil: makeFormats()

proc wndProc(h: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var ps: PAINTSTRUCT
    let dc = BeginPaint(h, addr ps)
    if rt == nil and (factory == nil or not resourcesPosted):
      # instant placeholder; Direct2D/GPU initialisation (hundreds of ms) happens right after
      let b = CreateSolidBrush(RGB(13, 16, 22))
      var rc: RECT
      GetClientRect(h, addr rc)
      FillRect(dc, addr rc, b)
      DeleteObject(b)
      stage("placeholder")
      resourcesPosted = true
      PostMessage(h, WM_INITGFX, 0, 0)
    else:
      render()
    discard EndPaint(h, addr ps)
    return 0
  of WM_INITGFX:
    if ensureResources():
      stage("gfx-ready")
      render()
      stage("first-frame")
      let lg = getEnv("NEWSRADAR_STARTUP_LOG")
      if lg.len > 0: writeFile(lg, stageLog & "\n")
    return 0
  of WM_SIZE:
    cw = loword(lp) and 0xFFFF
    ch = (lp shr 16).int and 0xFFFF
    if wp == SIZE_MINIMIZED: return 0
    if rt != nil: resizeTarget(rt, cw, ch)
    staticDirty = true
    if rt != nil: render()
    return 0
    let r = cast[ptr RECT](lp)
    SetWindowPos(h, 0, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER or SWP_NOACTIVATE)
    applyDpi()
    invalidate()
    return 0
  of WM_ACTIVATEAPP:
    appActive = wp != 0
    invalidate()
    return 0
  of WM_GETMINMAXINFO:
    let mm = cast[ptr MINMAXINFO](lp)
    mm.ptMinTrackSize.x = 640
    mm.ptMinTrackSize.y = 420
    return 0
  of WM_TIMER:
    if wp == TimerFetch: startFetch()
    elif wp == TimerTick:
      if followNow and not playing:
        let n = nowUnix()
        let w = selEnd - selStart
        rangeEnd = n; rangeStart = n - spanSec
        selEnd = n; selStart = n - (if w >= spanSec - 5: spanSec else: w)
      invalidate()
    return 0
  of WmFeedLink:
    onFeedLink()
    return 0
  of WmFetchDone:
    onFetchDone()
    return 0
  of WM_SETCURSOR:
    if (lp and 0xFFFF) == HTCLIENT:
      var c = IDC_ARROW
      if fenceMode: c = IDC_CROSS
      elif dragMode == 1: c = IDC_SIZEALL
      elif hitBtn(mouseX, mouseY) >= 0 or hoverHit >= 0: c = IDC_HAND
      elif inRect(tlR, mouseX, mouseY) and (abs(mouseX - tlX(selStart)) < pxs(8) or abs(mouseX - tlX(selEnd)) < pxs(8)): c = IDC_SIZEWE
      SetCursor(LoadCursor(0, c))
      return 1
  of WM_LBUTTONDOWN, WM_LBUTTONDBLCLK:
    let x = loword(lp).float32
    let y = hiword(lp).float32
    mouseX = x; mouseY = y
    dragStartX = x; dragStartY = y; dragMoved = false
    SetCapture(h)
    let bi = hitBtn(x, y)
    if bi >= 0:
      doButton(btns[bi].act)
      dragMode = 0
      ReleaseCapture()
      invalidate()
      return 0
    if inRect(tlR, x, y):
      if msg == WM_LBUTTONDBLCLK:
        selStart = rangeStart; selEnd = rangeEnd; playing = false; followNow = true
        dragMode = 0
      elif abs(x - tlX(selStart)) < pxs(9): dragMode = 2
      elif abs(x - tlX(selEnd)) < pxs(9): dragMode = 3
      else:
        let t = tlT(x)
        if t < selStart or t > selEnd:
          let w = selEnd - selStart
          selStart = clamp(t - w div 2, rangeStart, rangeEnd - w); selEnd = selStart + w
        dragMode = 4
        dragOff = t - selStart
      followNow = followNow and selEnd >= rangeEnd - 1 and selStart <= rangeStart + 1
    elif panelOn and inRect(panelR, x, y):
      dragMode = 6
      if msg == WM_LBUTTONDBLCLK:
        let ri = rowAt(y)
        if ri >= 0: openUrl(S.articles.getOrDefault(keys[pins[rows[ri]].idx]).url)
    elif inRect(mapR, x, y):
      if fenceMode:
        dragMode = 5
        fenceStart = cursorGeo(x, y)
        fenceRadiusKm = 0
      else:
        dragMode = 1
        panTarget = false
        if msg == WM_LBUTTONDBLCLK and hitMap(x, y) < 0:
          zoomAt(x, y, zoomTarget + 1.5)
    invalidate()
    return 0
  of WM_MOUSEMOVE:
    let x = loword(lp).float32
    let y = hiword(lp).float32
    let dx = x - mouseX
    let dy = y - mouseY
    mouseX = x; mouseY = y
    if abs(x - dragStartX) + abs(y - dragStartY) > 3: dragMoved = true
    case dragMode
    of 1:
      let pp = worldPx(zoom)
      vcx -= dx.float64 / pp; vcy -= dy.float64 / pp
      anchorOn = false; zoomTarget = zoom
      clampView()
    of 2:
      selStart = clamp(tlT(x), rangeStart, selEnd - minSelWidth()); followNow = false
    of 3:
      selEnd = clamp(tlT(x), selStart + minSelWidth(), rangeEnd)
      followNow = followNow and selEnd >= rangeEnd - 1
    of 4:
      let w = selEnd - selStart
      selStart = clamp(tlT(x) - dragOff, rangeStart, rangeEnd - w); selEnd = selStart + w
      followNow = selEnd >= rangeEnd - 1 and selStart <= rangeStart + 1
    of 5:
      fenceRadiusKm = haversineKm(fenceStart, cursorGeo(x, y))
    of 6:
      panelScroll -= dy
    else:
      let hi = if inRect(mapR, x, y): hitMap(x, y) else: -1
      if hi != hoverHit: hoverHit = hi
    invalidate()
    return 0
  of WM_LBUTTONUP:
    let x = loword(lp).float32
    let y = hiword(lp).float32
    ReleaseCapture()
    case dragMode
    of 1:
      if not dragMoved: clickMap(x, y)
    of 5:
      if fenceRadiusKm >= 0.5:
        S.geofences.add Geofence(name: "Zone " & $(S.geofences.len + 1) & " (" & $int(round(fenceRadiusKm)) & " km)",
                                 center: fenceStart, radiusKm: fenceRadiusKm)
        saveFences(S.geofences)
        refreshFenceFlags()
      fenceMode = false
      fenceRadiusKm = 0
    of 6:
      if not dragMoved:
        let ri = rowAt(y)
        if ri >= 0: selectArticle(keys[pins[rows[ri]].idx], true)
    else: discard
    dragMode = 0
    invalidate()
    return 0
  of WM_RBUTTONUP:
    let x = loword(lp).float32
    let y = hiword(lp).float32
    if inRect(mapR, x, y): deleteFenceAt(x, y)
    invalidate()
    return 0
  of WM_MOUSEWHEEL:
    var p = POINT(x: cast[int16](lp and 0xFFFF).int32, y: cast[int16]((lp shr 16) and 0xFFFF).int32)
    ScreenToClient(h, addr p)
    let delta = cast[int16]((wp shr 16) and 0xFFFF).float64 / 120.0
    if panelOn and inRect(panelR, p.x.float32, p.y.float32):
      panelScroll -= (delta * rowH() * 1.5).float32
    elif inRect(mapR, p.x.float32, p.y.float32):
      zoomAt(p.x.float32, p.y.float32, zoomTarget + delta * 0.6)
    invalidate()
    return 0
  of WM_KEYDOWN:
    case wp
    of VK_SPACE: doButton(baPlay)
    of VK_ESCAPE:
      S.selectedArticleId = ""; fenceMode = false; showHelp = false
    of VK_RETURN: doButton(baOpen)
    of VK_TAB: panelOn = not panelOn
    of VK_HOME: flyTo(KasselLat, KasselLon, 9.0)
    of VK_ADD, VK_OEM_PLUS: zoomAt(mapCx(), mapCy(), zoomTarget + 1)
    of VK_SUBTRACT, VK_OEM_MINUS: zoomAt(mapCx(), mapCy(), zoomTarget - 1)
    of VK_F1: showHelp = not showHelp
    of ord('H'): heat = not heat
    of ord('G'): fenceMode = not fenceMode
    of ord('R'): startFetch(manual = true)
    of ord('1'): resetRange(86400)
    of ord('2'): resetRange(7 * 86400)
    of ord('3'): resetRange(30 * 86400)
    of ord('B'):
      if S.selectedArticleId in S.articles:
        S.articles[S.selectedArticleId].bookmarked = not S.articles[S.selectedArticleId].bookmarked
        storeDirty = true
    else: discard
    invalidate()
    return 0
  of WM_DESTROY:
    if storeDirty and not demoMode: saveArticles(S.articles)
    if not demoMode: stopLink()   # the thread only; the daemon keeps serving NewsRadar
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProc(h, msg, wp, lp)

# ------------------------------------------------------------------ main
proc runBench() =
  ## Renders a scripted pan/zoom sweep and writes CPU submission time per frame (excludes vsync wait).
  benchCpu.setLen(0)
  var zs: seq[float64]
  let frames = 480
  for f in 0 ..< frames:
    let u = f.float64 / frames.float64
    zoom = 4.0 + 11.0 * (0.5 - 0.5 * cos(u * 2 * PI * 2))
    zoomTarget = zoom
    vcx = lonToX(KasselLon + 0.8 * sin(u * 12)); vcy = latToY(KasselLat + 0.5 * cos(u * 9))
    if f == 300: heat = true; benchSplit = benchCpu.len
    staticDirty = true
    render()
    if f mod 60 == 0: zs.add zoom
  proc stats(name: string, a: seq[float64]): string =
    var s = a
    s.sort()
    var sum = 0.0
    for v in s: sum += v
    name & ": avg=" & formatFloat(sum / s.len.float64, ffDecimal, 2) & "ms p95=" &
      formatFloat(s[int(s.len.float64 * 0.95)], ffDecimal, 2) & "ms max=" & formatFloat(s[^1], ffDecimal, 2) & "ms\n"
  var pmc: PROCESS_MEMORY_COUNTERS
  pmc.cb = DWORD(sizeof(pmc))
  discard GetProcessMemoryInfo(GetCurrentProcess(), addr pmc, DWORD(sizeof(pmc)))
  let rep = "pins=" & $pins.len & "\n" & stats("no_heat", benchCpu[0 ..< benchSplit]) &
            stats("heat", benchCpu[benchSplit .. ^1]) &
            "workingset_mb=" & formatFloat(pmc.WorkingSetSize.float64 / 1048576.0, ffDecimal, 1) & "\n"
  writeFile(benchFile, rep)

proc main() =
  stageT0 = getMonoTime()
  for a in commandLineParams():
    if a == "--demo": demoMode = true
    elif a.startsWith("--bench="): benchFile = a[8..^1]; demoMode = true
  discard SetProcessDpiAwarenessContext(cast[HANDLE](-4))
  loadGazetteer()
  for i in 0 .. gazetteer.high:
    if gazetteer[i].minZoom < 90: labelOrder.add i
  labelOrder.sort(proc(a, b: int): int = cmp(gazetteer[a].minZoom, gazetteer[b].minZoom))

  var wc: WNDCLASSEX
  wc.cbSize = UINT(sizeof(wc))
  wc.style = CS_DBLCLKS or CS_HREDRAW or CS_VREDRAW
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandle(nil)
  wc.hCursor = LoadCursor(0, IDC_ARROW)
  wc.lpszClassName = L"NewsRadarWnd"
  wc.hIcon = LoadIcon(0, IDI_APPLICATION)
  RegisterClassEx(addr wc)
  hwnd = CreateWindowEx(0, L"NewsRadarWnd", L"NewsRadar", WS_OVERLAPPEDWINDOW,
                        CW_USEDEFAULT, CW_USEDEFAULT, 1440, 880, 0, 0, wc.hInstance, nil)
  stage("window")
  applyDpi()
  var rc: RECT
  GetClientRect(hwnd, addr rc)
  cw = rc.right; ch = rc.bottom

  # state
  if demoMode:
    S.geofences = @[Geofence(name: "Kassel + 25 km", center: GeoPoint(lat: KasselLat, lon: KasselLon), radiusKm: 25)]
    genDemo(5000)
    statusMsg = "Demo-Modus"
  else:
    S.geofences = loadFences()
    S.articles = loadArticles(nowUnix() - RetentionDays * 86400)
    rebuildPins()
    feedStates = loadFeedStates(feedStatePath())
  stage("data")
  vcx = lonToX(KasselLon); vcy = latToY(KasselLat)
  zoom = 9.0; zoomTarget = 9.0
  resetRange(86400)

  if benchFile.len > 0:
    ShowWindow(hwnd, SW_SHOW)
    runBench()
    return
  ShowWindow(hwnd, SW_SHOW)
  UpdateWindow(hwnd)
  SetTimer(hwnd, TimerTick, 30_000, nil)
  SetTimer(hwnd, TimerFetch, FetchIntervalSec * 1000, nil)
  if not demoMode:
    # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own fetching
    # when there is no daemon
    startLink(LinkConfig(appId: DaemonAppId, workDir: dataDir(), intervalMinutes: FetchIntervalSec div 60,
                         maxAgeDays: RetentionDays, setting: (if feedDaemonNever(): dsNever else: dsAuto),
                         feeds: toEntries(loadFeeds()), hwnd: int(hwnd), msg: WmFeedLink))

  var msg: MSG
  while true:
    let mode = animMode()
    if mode == 0:
      if GetMessage(addr msg, 0, 0, 0) <= 0: break
      TranslateMessage(addr msg); DispatchMessage(addr msg)
    else:
      if mode == 1: MsgWaitForMultipleObjects(0, nil, FALSE, 50, QS_ALLINPUT)
      var quit = false
      while PeekMessage(addr msg, 0, 0, 0, PM_REMOVE) != 0:
        if msg.message == WM_QUIT: quit = true; break
        TranslateMessage(addr msg); DispatchMessage(addr msg)
      if quit: break
      if mode == 2: staticDirty = true
      render()
      ValidateRect(hwnd, nil)

main()
