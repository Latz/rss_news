## StoryArc - timeline & story-thread explorer for RSS feeds.
## Native Win32 + Direct2D/DirectWrite, zero CPU while idle (message-driven,
## animation timer only runs while something is moving).
import std/[algorithm, strutils, sets, hashes, math]
import winim/lean, winim/inc/shellapi
import model, store, gfx, ownfetch, stream, clusterjob, saver
import feedlink, feedbackend, daemonfeed
import glass, popup, daemondlg

const
  WM_FEEDLINK = WM_APP + 2
  WM_CLUSTER = WM_APP + 3
  WM_SAVED = WM_APP + 4
  LabelW = 270'f32
  HeaderH = 44'f32
  StatusH = 24'f32
  RowH = 50'f32
  SubH = 30'f32                ## spacing of branch rows inside an expanded story
  PanelW = 330'f32             ## chronicle panel of the selected story
  TmrAnim = 1
  TmrRebuild = 2

let
  cText = hex(0xdde1e8'u32)
  cDim = hex(0x7d8696'u32)
  cAccent = hex(0xffb454'u32)
  cInk = hex(0x12141a'u32)      # dark text on light chips

var
  cBg, cPanel, cBand, cGrid, cSel: Color   # surfaces: opaque, or white glass over the tinted window with glass on
  settings: Settings

var
  g: Gfx
  hwnd: HWND
  arts: seq[Article]
  stories: seq[Story]
  shown: seq[int32]            # story indices in display order
  feedUrls: seq[string]
  seen: HashSet[Hash]
  singles = 0
  # view
  pxPerDay = 20'f32
  tLeft = 0'i64
  scrollY = 0'f32
  contentH = 0'f32
  fitted = false
  showSingles = false
  sortBySize = false
  tzOffset = 0'i64
  # interaction
  selected = -1'i32
  hoverStory = -1'i32
  hoverArt = -1'i32
  mx, my = 0'f32
  dragging = false
  dragMoved = false
  dragX, dragY = 0'f32
  timerOn = false
  received = 0
  feedStatus = ""
  fetchNote = ""             # outcome of the last own fetch cycle, e.g. "2 feeds failed (...)"
  daemonRowid = 0'i64
  dirty = false
  sentLen = 0                # arts.len when the running cluster job got its snapshot
  clusterAgain = false       # arts changed while a job ran: cluster again once it is done
  clusterStale = false       # arts were changed in place (not appended) while a job ran: drop its result
  sortHot = false            # pointer over the sort label in the header
  removedUrls = initHashSet[string]()   # feeds the user removed; the daemon list may still name them for a moment
  menuHot = false            # pointer over the hamburger button
  viewHot = false            # pointer over the view label in the header
  flow: Stream               # streamgraph bands (stream view), rebuilt after every rebuild()
  flowDirty = true
  flowIntro = 1'f32          # 0 -> 1 while the bands grow out of their centre lines
  panelScroll = 0'f32
  panelHover = -1'i32        # article under the pointer in the chronicle panel
  panelHits: seq[tuple[y0, y1: float32, ai: int32]]   # entry rows of the last paint
  panelFor = -1'i32           # story whose chronicle rows are in panelRows; -1 = recompute
  panelRows: seq[float32]     # entry height per article of that story
  panelTurning, panelHosts = 0

proc applyTheme() =
  if g.glassOn:
    cBg = hex(0x12141a'u32, settings.glassAlpha)   # the tint; the DWM blurs the desktop behind it
    cPanel = hex(0xffffff'u32, 0.06)
    cBand = hex(0xffffff'u32, 0.03)
    cGrid = hex(0xffffff'u32, 0.09)
    cSel = hex(0xffffff'u32, 0.10)
  else:
    cBg = hex(0x12141a'u32)
    cPanel = hex(0x1a1d25'u32)
    cBand = hex(0x161922'u32)
    cGrid = hex(0x262b36'u32)
    cSel = hex(0x252a38'u32)

proc applyGlass() =
  discard g.setGlass(settings.glass)
  applyTheme()

proc w2l(px: int): float32 = float32(px) * 96'f32 / g.dpi

proc civil(timestamp: int64): tuple[y, m, d, hh, mm: int] =
  let time = timestamp + tzOffset
  var days = time div 86400
  let secs = time - days * 86400
  days += 719468
  let era = (if days >= 0: days else: days - 146096) div 146097
  let doe = days - era * 146097
  let yoe = (doe - doe div 1460 + doe div 36524 - doe div 146096) div 365
  let doy = doe - (365 * yoe + yoe div 4 - yoe div 100)
  let shiftedMonth = (5 * doy + 2) div 153
  let d = doy - (153 * shiftedMonth + 2) div 5 + 1
  let m = if shiftedMonth < 10: shiftedMonth + 3 else: shiftedMonth - 9
  let y = yoe + era * 400 + (if m <= 2: 1 else: 0)
  (int(y), int(m), int(d), int(secs div 3600), int((secs mod 3600) div 60))

const monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

proc fmtDate(timestamp: int64, withTime = true): string =
  let civilDate = civil(timestamp)
  result = monthNames[civilDate.m - 1] & " " & intToStr(civilDate.d, 2)
  if withTime: result.add " " & intToStr(civilDate.hh, 2) & ":" & intToStr(civilDate.mm, 2)

proc xOf(timestamp: int64): float32 = LabelW + float32(timestamp - tLeft) / 86400'f32 * pxPerDay
proc tOf(x: float32): int64 = tLeft + int64((x - LabelW) / pxPerDay * 86400'f32)

proc hostOf(url: string): string =
  var rawUrl = url
  let schemeEnd = rawUrl.find("://")
  if schemeEnd >= 0: rawUrl = rawUrl[schemeEnd+3..^1]
  let slashPos = rawUrl.find('/')
  if slashPos >= 0: rawUrl.setLen(slashPos)
  rawUrl.removePrefix("www.")
  rawUrl

proc invalidate() = InvalidateRect(hwnd, nil, FALSE)

proc startAnimTimer() =
  if not timerOn:
    SetTimer(hwnd, TmrAnim, 15, nil)
    timerOn = true

const
  SortX = 104'f32
  SortW = 84'f32
  ViewX = 190'f32
  ViewW = 76'f32

proc inSortBtn(x, y: float32): bool = x >= SortX and x < SortX + SortW and y >= 8 and y < HeaderH - 8
proc inViewBtn(x, y: float32): bool = x >= ViewX and x < ViewX + ViewW and y >= 8 and y < HeaderH - 8

proc panelOn(): bool = settings.panel and selected >= 0
proc canvasR(w: float32): float32 = (if panelOn(): w - PanelW else: w)   ## right edge of the timeline / stream

proc relayout() =
  var y = HeaderH - scrollY
  for storyIndex in shown:
    template s: untyped = stories[storyIndex]
    s.top = y
    s.h = RowH + s.expand * float32(s.rows - 1) * SubH
    y += s.h
  contentH = y + scrollY - HeaderH

proc clampScroll() =
  let viewH = g.size().h - HeaderH - StatusH
  scrollY = clamp(scrollY, 0'f32, max(0'f32, contentH - viewH + 40))

proc fitView() =
  var tmin = high(int64)
  var tmax = low(int64)
  for storyIndex in shown:
    tmin = min(tmin, stories[storyIndex].first)
    tmax = max(tmax, stories[storyIndex].last)
  if tmin > tmax: return
  let days = max(float32(tmax - tmin) / 86400'f32, 0.5'f32)
  let w = g.size().w
  pxPerDay = clamp((w - LabelW - 80) / days, 0.02'f32, 2000'f32)
  tLeft = tmin - int64(30'f32 / pxPerDay * 86400'f32)

proc showStories() =
  ## Display order, visible stories and layout from the current stories (no re-clustering).
  panelFor = -1
  hoverStory = -1
  hoverArt = -1
  flowDirty = true
  shown.setLen(0)
  singles = 0
  for i, story in stories:
    if story.arts.len >= 2 or showSingles: shown.add int32(i)
    else: inc singles
  if sortBySize:
    shown.sort(proc(left, right: int32): int = cmp(stories[right].arts.len, stories[left].arts.len))
  else:
    shown.sort(proc(left, right: int32): int =
      result = cmp(stories[right].last, stories[left].last))
  if selected >= 0: stories[selected].expand = 1
  if not fitted and shown.len > 0:
    fitView()
    fitted = true
  relayout()
  clampScroll()
  relayout()
  invalidate()

proc rebuild() =
  ## Re-clusters on the worker thread; the current stories stay on screen until onClusterDone.
  if clusterBusy:
    clusterAgain = true
    return
  clusterAgain = false
  sentLen = arts.len
  requestCluster(arts)
  invalidate()

proc onClusterDone() =
  var (ok, res) = pollCluster()
  if not ok: return
  if clusterStale:
    clusterStale = false
    rebuild()
    return
  # remember the selected story by its root article link
  var selLink = ""
  if selected >= 0 and selected < stories.len: selLink = arts[stories[selected].arts[0]].link
  let tail = arts[sentLen .. ^1]   # arrived while the job ran: in no story until the next run
  arts = move res.arts
  arts.add tail
  stories = move res.stories
  selected = -1
  if selLink.len > 0:
    for i, story in stories:
      if arts[story.arts[0]].link == selLink: selected = int32(i)
  showStories()
  if clusterAgain: rebuild()

proc nodePos(storyIndex: int32, articleIndex: int32): tuple[x, y: float32] =
  template s: untyped = stories[storyIndex]
  (xOf(arts[articleIndex].ts), s.top + RowH / 2 + s.expand * float32(arts[articleIndex].sub) * SubH)

proc storyColor(storyIndex: int32): Color =
  let h = float32((int(storyIndex) * 137 + 11) mod 360) / 360'f32
  hsv(h, 0.55, 0.95)

const srcPal = [0x6ec1ff'u32, 0xc79bff'u32, 0x7be0b0'u32, 0xffd166'u32, 0xff8fab'u32, 0x9fb4ff'u32, 0xb8e06b'u32]
var srcCache: seq[Color]

proc srcColor(feed: int16): Color =
  ## Ring colour of an article's source: stable per host, a handful of hues.
  let i = feed.int
  if i < 0 or i >= feedUrls.len: return cDim
  while srcCache.len <= i:
    srcCache.add hex(srcPal[(hash(hostOf(feedUrls[srcCache.len])) and 0x7fffffff) mod srcPal.len])
  srcCache[i]

proc menuBtn(w: float32): tuple[x, y, w, h: float32] = (w - 46, 6'f32, 36'f32, 32'f32)

proc inMenuBtn(x, y: float32): bool =
  let button = menuBtn(g.size().w)
  x >= button.x and x < button.x + button.w and y >= button.y and y < button.y + button.h

const StreamMax = 36          ## bands in the stream: the biggest stories, more would only be noise

proc ensureFlow() =
  if flowDirty:
    var top = shown
    top.sort(proc(left, right: int32): int =
      result = cmp(stories[right].arts.len, stories[left].arts.len)
      if result == 0: result = cmp(stories[right].last, stories[left].last))
    if top.len > StreamMax: top.setLen(StreamMax)
    flow = buildStream(arts, stories, top)
    flowDirty = false

proc streamScale(): tuple[mid, sc: float32] =
  ## Vertical centre line and pixels per article of the stream.
  let plotTop = HeaderH + 14
  let plotH = max(40'f32, g.size().h - HeaderH - StatusH - 34)
  (plotTop + plotH / 2, plotH / max(flow.total, 1'f32))

proc edgeY(k: int, x: float32, top: bool, mid, scale: float32): float32 =
  ## y of the upper / lower edge of layer k at pixel x (growing out of the centre line during the intro).
  let progress = float32(tOf(x) - flow.t0) / float32(Bucket)
  let story = flow.y0[k].sampleAt(progress)
  let b = flow.y1[k].sampleAt(progress)
  let middle = (story + b) / 2
  let stopPos = if top: story else: b
  mid + (middle + (stopPos - middle) * flowIntro) * scale

proc streamAt(x, y: float32): int32 =
  ## Story whose band is under the pointer, -1 for none.
  let (mid, scale) = streamScale()
  for k in countdown(flow.order.len - 1, 0):
    if y >= edgeY(k, x, true, mid, scale) and y <= edgeY(k, x, false, mid, scale): return flow.order[k]
  -1

proc hitTest() =
  hoverStory = -1
  hoverArt = -1
  if mx < LabelW or my < HeaderH or my >= g.size().h - StatusH or mx >= canvasR(g.size().w): return
  if settings.streamView:
    ensureFlow()
    hoverStory = streamAt(mx, my)
    return
  var best = 100'f32
  for storyIndex in shown:
    template s: untyped = stories[storyIndex]
    if my < s.top - 10 or my > s.top + s.h + 10: continue
    for articleIndex in s.arts:
      let point = nodePos(storyIndex, articleIndex)
      let distance = (point.x - mx) * (point.x - mx) + (point.y - my) * (point.y - my)
      if distance < best:
        best = distance
        hoverStory = storyIndex
        hoverArt = articleIndex

proc storyAt(y: float32): int32 =
  for storyIndex in shown:
    if y >= stories[storyIndex].top and y < stories[storyIndex].top + stories[storyIndex].h: return storyIndex
  -1

proc select(storyIndex: int32) =
  selected = if storyIndex == selected: -1 else: storyIndex
  panelScroll = 0
  panelHover = -1
  startAnimTimer()
  invalidate()

proc ago(timestamp: int64, now: int64): string =
  let age = now - timestamp
  if age < 3600: $max(1, age div 60) & "m ago"
  elif age < 86400: $(age div 3600) & "h ago"
  else: $(age div 86400) & "d ago"

proc nowTs(): int64 =
  var fileTime: FILETIME
  GetSystemTimeAsFileTime(addr fileTime)
  let value = (int64(fileTime.dwHighDateTime) shl 32) or int64(fileTime.dwLowDateTime)
  value div 10_000_000 - 11644473600'i64

proc tickStep(): int64 =
  const steps = [3600'i64, 3 * 3600, 6 * 3600, 12 * 3600, 86400, 2 * 86400, 7 * 86400,
                 14 * 86400, 30 * 86400, 91 * 86400, 365 * 86400]
  result = steps[^1]
  for step in steps:
    if float32(step) / 86400'f32 * pxPerDay >= 78: return step

proc drawTicks(w, h: float32, now: int64) =
  let step = tickStep()
  var label = ((tOf(LabelW) + tzOffset) div step) * step - tzOffset
  let tEnd = tOf(w)
  while label <= tEnd:
    let x = xOf(label)
    if x >= LabelW: g.line(x, HeaderH, x, h - StatusH, cGrid, 1)
    label += step
  let nowX = xOf(now)
  if nowX >= LabelW and nowX <= w:
    g.line(nowX, HeaderH, nowX, h - StatusH, cAccent.withAlpha(0.5), 1)

var panelContentH = 0'f32

proc wrapText(text: string, maxChars, maxLines: int): seq[string] =
  ## Greedy word wrap by character count (the text formats do not wrap); the last line ends in "..." when cut.
  var line = ""
  for word in text.splitWhitespace():
    if line.len > 0 and line.len + 1 + word.len > maxChars:
      if result.len + 1 >= maxLines:
        result.add line & "..."
        return
      result.add line
      line = word
    else:
      line = if line.len == 0: word else: line & " " & word
  if line.len > 0: result.add line

proc drawStream(canvasRight, h: float32) =
  ensureFlow()
  if flow.order.len == 0: return
  let (mid, scale) = streamScale()
  let xStart = max(LabelW, xOf(flow.t0))
  let xEnd = min(canvasRight, xOf(flow.t0 + int64(flow.nb) * Bucket))
  if xEnd <= xStart: return
  let n = max(2, int((xEnd - xStart) / 4) + 1)
  var ptsTop = newSeq[float32](n)
  var ptsBot = newSeq[float32](n)
  var poly = newSeq[PtF](2 * n)
  for k in 0 ..< flow.order.len:
    let storyIndex = flow.order[k]
    let isSel = storyIndex == selected
    let isHot = storyIndex == hoverStory
    let dimmed = hoverStory >= 0 and not isHot
    let col = storyColor(storyIndex)
    for i in 0 ..< n:
      let x = xStart + (xEnd - xStart) * float32(i) / float32(n - 1)
      ptsTop[i] = edgeY(k, x, true, mid, scale)
      ptsBot[i] = edgeY(k, x, false, mid, scale)
      poly[i] = PtF(x: x, y: ptsTop[i])
      poly[2 * n - 1 - i] = PtF(x: x, y: ptsBot[i])
    g.fillPoly(poly, col.withAlpha(if dimmed: 0.22 elif isSel or isHot: 0.95 else: 0.8))
    if isSel or isHot:
      for i in 1 ..< n:
        g.line(poly[i - 1].x, ptsTop[i - 1], poly[i].x, ptsTop[i], hex(0xffffff'u32, 0.9), 1.6)
        g.line(poly[i - 1].x, ptsBot[i - 1], poly[i].x, ptsBot[i], hex(0xffffff'u32, 0.9), 1.6)
  # labels at the thickest part, thickest bands first, no overlaps
  var cand: seq[tuple[th: float32, k: int]]
  for k in 0 ..< flow.order.len:
    let right = flow.peak[k]
    cand.add (th: (flow.y1[k][right] - flow.y0[k][right]) * scale * flowIntro, k: k)
  cand.sort(proc(left, right: tuple[th: float32, k: int]): int = cmp(right.th, left.th))
  var placed: seq[tuple[x, y, w: float32]]
  for candidate in cand:
    if candidate.th < 15 or flowIntro < 1: continue
    let k = candidate.k
    let right = flow.peak[k]
    let x = xOf(flow.t0 + right * Bucket + Bucket div 2)
    let y = mid + (flow.y0[k][right] + flow.y1[k][right]) / 2 * scale
    let title = arts[stories[flow.order[k]].arts[0]].title
    let textWidth = min(190'f32, float32(title.len) * 6)
    if x - textWidth / 2 < LabelW + 4 or x + textWidth / 2 > canvasRight - 4: continue
    # the band must stay thick enough under the whole label
    var wide = true
    for edgeX in [x - textWidth / 2, x + textWidth / 2]:
      let progress = float32(tOf(edgeX) - flow.t0) / float32(Bucket)
      if (flow.y1[k].sampleAt(progress) - flow.y0[k].sampleAt(progress)) * scale < 12: wide = false
    if not wide: continue
    var clash = false
    for placedItem in placed:
      if abs(placedItem.x - x) < (placedItem.w + textWidth) / 2 + 6 and abs(placedItem.y - y) < 15: clash = true
    if clash: continue
    placed.add (x: x, y: y, w: textWidth)
    g.text(title, g.fmtSmall, x - textWidth / 2, y - 8, textWidth, 16, cInk)

proc drawPanel(w, h: float32) =
  ## Chronicle of the selected story: title, facts and every article in order with its source and turning points.
  let x0 = w - PanelW
  let top = HeaderH
  let bot = h - StatusH
  g.fillRect(x0, top, PanelW, bot - top, cPanel)
  g.line(x0, top, x0, bot, cGrid, 1)
  g.pushClip(x0, top, PanelW, bot - top)
  let s = stories[selected]
  var y = top + 12 - panelScroll
  for line in wrapText(arts[s.arts[0]].title, 34, 3):
    g.text(line, g.fmtBold, x0 + 14, y, PanelW - 28, 18, cText)
    y += 18
  if panelFor != selected:
    # once per selection, not per frame: a story can have thousands of articles
    panelFor = selected
    panelTurning = 0
    panelRows.setLen(0)
    var hosts = initHashSet[string]()
    for articleIndex in s.arts:
      template a: untyped = arts[articleIndex]
      if a.turning: inc panelTurning
      if a.feed.int >= 0 and a.feed.int < feedUrls.len: hosts.incl hostOf(feedUrls[a.feed])
      panelRows.add 16 + 15 * float32(wrapText(a.title, 44, 3).len) + 10
    panelHosts = hosts.len
  y += 4
  g.text($s.arts.len & " articles · " & $panelHosts & " sources · " & $panelTurning & " turning points", g.fmtSmall,
         x0 + 14, y, PanelW - 28, 16, cDim)
  y += 16
  g.text(fmtDate(s.first) & " - " & fmtDate(s.last), g.fmtSmall, x0 + 14, y, PanelW - 28, 16, cDim)
  y += 26
  let col = storyColor(selected)
  let lineX = x0 + 22
  let lineTop = y
  var ys: seq[tuple[y0, y1: float32, ai: int32]]   # only the visible entries
  for k, articleIndex in s.arts:
    if y + panelRows[k] >= top and y <= bot: ys.add (y0: y, y1: y + panelRows[k], ai: articleIndex)
    y += panelRows[k]
  g.line(lineX, lineTop + 6, lineX, max(lineTop + 6, y - 14), cGrid, 1.5)
  for e in ys:
    template a: untyped = arts[e.ai]
    let hot = e.ai == panelHover or e.ai == hoverArt
    if e.y1 < top or e.y0 > bot: continue
    if hot: g.fillRect(x0 + 4, e.y0 - 2, PanelW - 8, e.y1 - e.y0 - 4, cSel)
    if a.turning:
      g.glow(lineX, e.y0 + 8, 11, cAccent)
      g.sparkle(lineX, e.y0 + 8, 5, cAccent)
    else:
      g.fillCircle(lineX, e.y0 + 8, 4, col)
      g.strokeCircle(lineX, e.y0 + 8, 6, srcColor(a.feed), 1.4)
    let host = if a.feed.int >= 0 and a.feed.int < feedUrls.len: hostOf(feedUrls[a.feed]) else: "?"
    g.text(fmtDate(a.ts) & " · " & host, g.fmtSmall, x0 + 38, e.y0, PanelW - 50, 16, if a.turning: cAccent else: cDim)
    var ty = e.y0 + 16
    for line in wrapText(a.title, 44, 3):
      g.text(line, g.fmtSmall, x0 + 38, ty, PanelW - 50, 15, if hot: cAccent else: cText)
      ty += 15
    panelHits.add (y0: e.y0, y1: e.y1, ai: e.ai)
  panelContentH = y + panelScroll - top + 20
  g.popClip()

proc paint() =
  if not g.ensureDevice(): return
  let (w, h) = g.size()
  let now = nowTs()
  relayout()
  g.beginDraw()
  g.clear(cBg)

  # --- canvas ---
  let canvasRight = canvasR(w)
  g.pushClip(LabelW, HeaderH, canvasRight - LabelW, h - HeaderH - StatusH)
  drawTicks(canvasRight, h, now)
  if settings.streamView: drawStream(canvasRight, h)
  var rowIdx = 0
  for rowIndex in 0 ..< (if settings.streamView: 0 else: shown.len):
    let storyIndex = shown[rowIndex]
    inc rowIdx
    template s: untyped = stories[storyIndex]
    if s.top + s.h < HeaderH or s.top > h - StatusH: continue
    let isSel = storyIndex == selected
    if isSel: g.fillRect(LabelW, s.top, canvasRight - LabelW, s.h, cSel)
    elif rowIdx mod 2 == 0: g.fillRect(LabelW, s.top, canvasRight - LabelW, s.h, cBand)
    let col = storyColor(storyIndex)
    let edgeCol = col.withAlpha(if isSel: 0.85 else: 0.55)
    let strokeWidth = if isSel: 2.4'f32 else: 1.6'f32
    let isHot = storyIndex == hoverStory or (hoverArt >= 0 and arts[hoverArt].story == storyIndex)
    # band along the story's lifetime, strongest at the start, fading towards the latest article
    block:
      let bx0 = max(LabelW, xOf(s.first) - 10)
      let bx1 = min(canvasRight, xOf(s.last) + 10)
      if bx1 > bx0 + 2:
        const strips = 14
        let sw1 = (bx1 - bx0) / strips
        for k in 0 ..< strips:
          let alpha = (if isSel: 0.22'f32 else: 0.14'f32) * (1 - 0.8'f32 * float32(k) / strips)
          g.fillRect(bx0 + sw1 * float32(k), s.top + RowH / 2 - 11, sw1 + 1, 22, col.withAlpha(alpha))
    var lastLabel: array[8, float32]
    for slot in 0 ..< 8: lastLabel[slot] = -1e9
    for articleIndex in s.arts:
      template a: untyped = arts[articleIndex]
      let point = nodePos(storyIndex, articleIndex)
      if a.parent >= 0:
        let parentPoint = nodePos(storyIndex, a.parent)
        if max(point.x, parentPoint.x) >= LabelW - 5 and min(point.x, parentPoint.x) <= canvasRight + 5 and
           abs(point.x - parentPoint.x) + abs(point.y - parentPoint.y) >= 1:   # shorter ones hide under the dot
          g.curve(parentPoint.x, parentPoint.y, point.x, point.y, edgeCol, strokeWidth)
    for k, articleIndex in s.arts:
      template a: untyped = arts[articleIndex]
      let point = nodePos(storyIndex, articleIndex)
      if point.x < LabelW - 8 or point.x > canvasRight + 8: continue
      let hot = articleIndex == hoverArt or articleIndex == panelHover
      if not hot and not a.turning and k < s.arts.high:
        # the next (newer) dot lands on the same pixel and is drawn over this one; big stories have several per pixel
        let next = nodePos(storyIndex, s.arts[k + 1])
        if abs(next.x - point.x) < 1 and abs(next.y - point.y) < 0.5: continue
      # size = how much new information the article brings
      let slot = 3'f32 + a.novelty * 3.2'f32 + (if isSel: 1'f32 else: 0) + (if hot: 2'f32 else: 0)
      if a.turning:
        g.glow(point.x, point.y, slot * 5, cAccent)
        g.sparkle(point.x, point.y, slot * 1.9'f32, cAccent)
      else:
        if a.ts > now - 86400: g.strokeCircle(point.x, point.y, slot + 5, col.withAlpha(0.35), 1.2)
        g.fillCircle(point.x, point.y, slot, col)
        g.strokeCircle(point.x, point.y, slot + 2.2'f32, srcColor(a.feed), 1.5)
      if isSel and s.expand > 0.9 and point.x - lastLabel[a.sub] > 170:
        g.text(a.title, g.fmtSmall, point.x + 9, point.y - 9, 220, 18, cText)
        lastLabel[a.sub] = point.x
    if not (isSel and s.expand > 0.5):
      # headline of the latest article next to its dot, or left of the story when there is no room
      let position = nodePos(storyIndex, s.arts[^1])
      let room = canvasRight - position.x - 24
      let textColor = if isHot: cText else: cDim
      if room > 120:
        g.text(arts[s.arts[^1]].title, g.fmtSmall, position.x + 12, position.y - 8, room - 8, 16, textColor)
      else:
        let fx = nodePos(storyIndex, s.arts[0]).x - 14 - 250
        if fx >= LabelW + 4: g.text(arts[s.arts[^1]].title, g.fmtSmall, fx, position.y - 8, 250, 16, textColor)
  g.popClip()

  # --- sticky label column ---
  g.fillRect(0, HeaderH, LabelW, h - HeaderH - StatusH, cPanel)
  g.pushClip(0, HeaderH, LabelW, h - HeaderH - StatusH)
  for storyIndex in shown:
    template s: untyped = stories[storyIndex]
    if s.top + s.h < HeaderH or s.top > h - StatusH: continue
    let isSel = storyIndex == selected
    if isSel: g.fillRect(0, s.top, LabelW, s.h, cSel)
    let col = storyColor(storyIndex)
    g.fillRect(0, s.top, 4, s.h, col)
    g.text(arts[s.arts[0]].title, g.fmtNorm, 12, s.top + 5, LabelW - 18, 18, cText)
    # distribution of the story's articles over its lifetime
    block:
      var bins: array[12, int]
      let spanS = max(1'i64, s.last - s.first)
      var mx = 1
      for articleIndex in s.arts:
        let button = min(11, int((arts[articleIndex].ts - s.first) * 12 div spanS))
        inc bins[button]
        mx = max(mx, bins[button])
      for button in 0 ..< 12:
        if bins[button] > 0:
          let barHeight = max(2'f32, 14'f32 * float32(bins[button]) / float32(mx))
          g.fillRect(12 + float32(button) * 4.5'f32, s.top + 28 + 14 - barHeight, 3.5, barHeight, col.withAlpha(0.85))
    let span = max(1, (s.last - s.first) div 86400)
    g.text($s.arts.len & " art. · " & $span & "d · " & ago(s.last, now), g.fmtSmall,
           72, s.top + 28, LabelW - 72 - 50, 14, cDim)
    var fresh = 0
    var seenFeeds: array[5, int16]
    var nSeen = 0
    for articleIndex in s.arts:
      if arts[articleIndex].ts > now - 86400: inc fresh
      let feed = arts[articleIndex].feed
      var dup = false
      for k in 0 ..< nSeen:
        if seenFeeds[k] == feed: dup = true
      if not dup and nSeen < 5:
        seenFeeds[nSeen] = feed
        inc nSeen
    for k in 0 ..< nSeen: g.fillCircle(16 + float32(k) * 9, s.top + RowH - 6, 3, srcColor(seenFeeds[k]))
    if fresh > 0:
      let textColor = if fresh >= 3: hex(0xff6b5e'u32) else: cAccent
      g.fillRect(LabelW - 44, s.top + 28, 34, 14, textColor)
      g.text(if fresh >= 3: "HOT" else: "NEW", g.fmtSmall, LabelW - 44 + (if fresh >= 3: 8'f32 else: 7'f32), s.top + 28, 34, 14, cInk)
    g.line(0, s.top + s.h, LabelW, s.top + s.h, cGrid, 1)
  g.popClip()

  # --- chronicle panel ---
  panelHits.setLen(0)
  if panelOn(): drawPanel(w, h)

  # --- header ---
  g.fillRect(0, 0, w, HeaderH, cPanel)
  g.line(0, HeaderH, w, HeaderH, cGrid, 1)
  g.text("StoryArc", g.fmtTitle, 14, 10, 150, 24, cAccent)
  if sortHot: g.fillRect(SortX, 8, SortW, HeaderH - 16, cSel)
  g.text(if sortBySize: "sort: size" else: "sort: recency", g.fmtSmall, SortX + 6, 15, SortW - 8, 16,
         if sortHot: cAccent else: cDim)
  if viewHot: g.fillRect(ViewX, 8, ViewW, HeaderH - 16, cSel)
  g.text(if settings.streamView: "view: stream" else: "view: time", g.fmtSmall, ViewX + 6, 15, ViewW - 8, 16,
         if viewHot: cAccent else: cDim)
  block:
    let button = menuBtn(w)
    if menuHot: g.fillRect(button.x, button.y, button.w, button.h, cSel)
    let labelColor = if menuHot: cAccent else: cText
    for k in 0 ..< 3:
      g.line(button.x + 8, button.y + 9 + float32(k) * 7, button.x + button.w - 8, button.y + 9 + float32(k) * 7, labelColor, 2)
  g.pushClip(LabelW, 0, w - LabelW - 56, HeaderH)
  let step = tickStep()
  var label = ((tOf(LabelW) + tzOffset) div step) * step - tzOffset
  while label <= tOf(w):
    let x = xOf(label)
    if x >= LabelW:
      g.line(x, HeaderH - 8, x, HeaderH, cDim, 1)
      g.text(fmtDate(label, step < 86400), g.fmtSmall, x + 4, HeaderH - 22, 90, 16, cDim)
    label += step
  g.popClip()

  # --- status bar ---
  g.fillRect(0, h - StatusH, w, StatusH, cPanel)
  var statusText = $arts.len & " articles · " & $shown.len & " story arcs"
  if not showSingles and singles > 0: statusText.add " (" & $singles & " unclustered hidden, S to show)"
  if clusterBusy: statusText.add " · clustering"
  if fetchRunning: statusText.add " · fetching " & $feedUrls.len & " feeds"
  if fetchNote.len > 0: statusText.add " · " & fetchNote
  if feedStatus.len > 0: statusText.add " · " & feedStatus
  g.text(statusText, g.fmtSmall, 12, h - StatusH + 4, w * 0.55, 16, cDim)
  g.text("F5 refresh · wheel zoom · drag pan · dbl-click open · S singles · O sort · V view · C chronicle · G glass · Home fit",
         g.fmtSmall, w * 0.55, h - StatusH + 4, w * 0.45 - 12, 16, cDim)

  # --- tooltip ---
  if hoverArt >= 0 and not dragging:
    let a = arts[hoverArt]
    let sto = stories[a.story]
    const boxWidth = 460'f32
    const barHeight = 78'f32
    var boxX = mx + 16
    var boxY = my + 16
    if boxX + boxWidth > w - 6: boxX = mx - boxWidth - 12
    if boxY + barHeight > h - StatusH - 4: boxY = my - barHeight - 12
    g.fillRect(boxX, boxY, boxWidth, barHeight, hex(0x0c0e13'u32, 0.96))
    g.strokeRect(boxX, boxY, boxWidth, barHeight, storyColor(a.story), 1)
    g.text(a.title, g.fmtBold, boxX + 10, boxY + 6, boxWidth - 20, 20, cText)
    var meta = fmtDate(a.ts) & " · " & (if a.feed.int >= 0 and a.feed.int < feedUrls.len: hostOf(feedUrls[a.feed]) else: "?")
    g.text(meta, g.fmtSmall, boxX + 10, boxY + 28, boxWidth - 20, 16, cDim)
    var info = "arc: " & $sto.arts.len & " articles"
    if a.parent >= 0: info.add " · follows \"" & arts[a.parent].title & "\""
    g.text(info, g.fmtSmall, boxX + 10, boxY + 46, boxWidth - 20, 16, cDim)
    if a.turning:
      g.text("â— narrative turning point", g.fmtSmall, boxX + 10, boxY + 60, boxWidth - 20, 16, cAccent)

  if settings.streamView and hoverStory >= 0 and not dragging:
    let sto = stories[hoverStory]
    const boxWidth = 420'f32
    const barHeight = 56'f32
    var boxX = mx + 16
    var boxY = my + 16
    if boxX + boxWidth > canvasRight - 6: boxX = mx - boxWidth - 12
    if boxY + barHeight > h - StatusH - 4: boxY = my - barHeight - 12
    g.fillRect(boxX, boxY, boxWidth, barHeight, hex(0x0c0e13'u32, 0.96))
    g.strokeRect(boxX, boxY, boxWidth, barHeight, storyColor(hoverStory), 1)
    g.text(arts[sto.arts[0]].title, g.fmtBold, boxX + 10, boxY + 6, boxWidth - 20, 20, cText)
    g.text($sto.arts.len & " articles · " & fmtDate(sto.first, false) & " - " & fmtDate(sto.last, false),
           g.fmtSmall, boxX + 10, boxY + 30, boxWidth - 20, 16, cDim)

  if g.endDraw() < 0: g.discardDevice()

proc toggleSort() =
  sortBySize = not sortBySize
  settings.sortBySize = sortBySize
  saveSettings(settings)
  showStories()

proc toggleView() =
  settings.streamView = not settings.streamView
  saveSettings(settings)
  if settings.streamView:
    flowIntro = 0.25
    startAnimTimer()
  hitTest()
  invalidate()

proc togglePanel() =
  settings.panel = not settings.panel
  saveSettings(settings)
  panelHover = -1
  hitTest()
  invalidate()

proc zoomAt(x: float32, factor: float32) =
  let anchor = tOf(x)
  pxPerDay = clamp(pxPerDay * factor, 0.02'f32, 2000'f32)
  tLeft = anchor - int64((x - LabelW) / pxPerDay * 86400'f32)

proc ingest(list: seq[Article]): int =
  ## Adds the articles whose link is not known yet.
  for a in list:
    if not seen.containsOrIncl(hash(a.link)):
      arts.add a
      inc result

proc onFeedLink() =
  ## Events of the feedlink thread: which way is active, new articles from the daemon, feed-list changes.
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    feedStatus = event.status
    if event.feedsChanged:
      # feeds.txt entries the daemon does not hold yet (added after the one-time import) are subscribed now
      var known = initHashSet[string]()
      for e in event.feeds:
        if e.enabled: known.incl e.url
      for url in feedUrls:
        if url notin known: linkAddFeed(url, "")
      var offered: seq[FeedEntry]
      var stillListed = initHashSet[string]()
      for e in event.feeds:
        if e.url in removedUrls: stillListed.incl e.url
        else: offered.add e
      removedUrls = stillListed        # forget a removal once the daemon no longer lists the feed
      if adoptDaemonFeeds(feedUrls, offered): saveFeeds(feedUrls, settings.daemon == dsNever)
    if event.modeChanged and event.mode == fmBuiltin: startFetch(hwnd, feedUrls)   # the own fetching takes over
    if event.newData:
      var added = 0
      if settings.daemon == dsRemote:
        added = mergeRows(event.articles, arts, seen, feedUrls)   # external daemon: the rows come with the event
      else:
        (added, daemonRowid) = mergeDaemonRows(daemonDbPath(), daemonRowid, arts, seen, feedUrls)
      if added > 0: rebuild()
      saveArticlesAsync(arts, event.upTo)   # acknowledged on WM_SAVED, once the articles are on disk
  invalidate()

const
  CmdGlass = 101
  CmdSingles = 102
  CmdSort = 103
  CmdDataDir = 104
  CmdFeeds = 105
  CmdRemoveFeed = 106
  CmdView = 107
  CmdPanel = 108
  CmdStats = 110
  CmdAbout = 111
  CmdExit = 112
  CmdSource = 113

proc theme(): Theme = Theme(glass: settings.glass, alpha: settings.glassAlpha)

proc removeFeed(url: string) =
  ## Drops the feed from feeds.txt and unsubscribes StoryArc (only StoryArc: the daemon keeps a feed as long as
  ## another program subscribes it). Its articles stay, without a source.
  let idx = feedUrls.find(url)
  if idx < 0: return
  feedUrls.delete(idx)
  for a in arts.mitems:
    if a.feed.int == idx: a.feed = -1
    elif a.feed.int > idx: dec a.feed
  srcCache.setLen(0)
  if clusterBusy: clusterStale = true   # the running job's snapshot still has the old feed numbers
  removedUrls.incl url
  saveFeeds(feedUrls, settings.daemon == dsNever)
  saveArticlesAsync(arts)
  if not linkBuiltinActive(): linkRemoveFeed(url)
  rebuild()

proc shortUrl(url: string): string =
  result = url
  let schemeEnd = result.find("://")
  if schemeEnd >= 0: result = result[schemeEnd + 3 .. ^1]
  result.removePrefix("www.")

proc showStatsMore() =
  ## Extended statistics: time windows, every feed with its article count and newest article, the biggest stories.
  let now = nowTs()
  var perFeed = newSeq[int](feedUrls.len)
  var newest = newSeq[int64](feedUrls.len)
  var day1, day7, day30 = 0
  var perDay: array[7, int]
  for left in arts:
    if left.feed.int >= 0 and left.feed.int < perFeed.len:
      inc perFeed[left.feed.int]
      newest[left.feed.int] = max(newest[left.feed.int], left.ts)
    if left.ts > now - 86400: inc day1
    if left.ts > now - 7 * 86400: inc day7
    if left.ts > now - 30 * 86400: inc day30
    let d = int((now - left.ts) div 86400)
    if d >= 0 and d < 7: inc perDay[d]
  var multi, big = 0
  var total = 0
  for story in stories:
    if story.arts.len >= 2:
      inc multi
      total += story.arts.len
    if story.arts.len >= 5: inc big
  var lines = @["# Time", "",
            "Last 24 hours" & "\t" & $day1 & " articles",
            "Last 7 days" & "\t" & $day7 & " articles",
            "Last 30 days" & "\t" & $day30 & " articles"]
  for d in 0 ..< 7:
    lines.add "  " & (if d == 0: "today" elif d == 1: "yesterday" else: $d & " days ago") & "\t" & $perDay[d]
  lines.add ""
  lines.add "# Stories"
  lines.add ""
  lines.add "Stories with 5+ articles" & "\t" & $big
  if multi > 0: lines.add "Average articles per story" & "\t" & formatFloat(total / multi, ffDecimal, 1)
  var order = newSeq[int](shown.len)
  for i in 0 ..< order.len: order[i] = i
  order.sort(proc(left, right: int): int = cmp(stories[shown[right]].arts.len, stories[shown[left]].arts.len))
  lines.add ""
  lines.add "# Biggest stories"
  lines.add ""
  for k, i in order:
    if k >= 10: break
    var time = arts[stories[shown[i]].arts[0]].title
    if time.len > 60: time = time[0 ..< 57] & "..."
    lines.add time & "\t" & $stories[shown[i]].arts.len
  lines.add ""
  lines.add "# All feeds (" & $feedUrls.len & ")"
  lines.add ""
  var feedOrder = newSeq[int](feedUrls.len)
  for i in 0 ..< feedOrder.len: feedOrder[i] = i
  feedOrder.sort(proc(left, right: int): int = cmp(perFeed[right], perFeed[left]))
  var empty = 0
  for i in feedOrder:
    var label = shortUrl(feedUrls[i])
    if label.len > 52: label = label[0 ..< 49] & "..."
    if perFeed[i] == 0:
      inc empty
      label.add "  - no articles"
    else:
      label.add "  - newest " & ago(newest[i], now)
    lines.add label & "\t" & $perFeed[i]
  if empty > 0:
    lines.add ""
    lines.add $empty & " feed(s) without articles: not fetched yet, or empty/failing."
  discard showDialog(hwnd, "StoryArc - Extended statistics", lines, theme(), width = 640)

proc showStats() =
  var turning = 0
  var biggest = 0
  for a in arts:
    if a.turning: inc turning
  var multi = 0
  for story in stories:
    if story.arts.len >= 2: inc multi
    biggest = max(biggest, story.arts.len)
  var tmin = high(int64)
  var tmax = low(int64)
  for a in arts:
    tmin = min(tmin, a.ts)
    tmax = max(tmax, a.ts)
  var lines = @["# Statistics", "",
            "Articles" & "\t" & $arts.len,
            "Stories (2+ articles)" & "\t" & $multi,
            "Unclustered single articles" & "\t" & $(stories.len - multi),
            "Largest story" & "\t" & $biggest & " articles",
            "Turning points" & "\t" & $turning,
            "Feeds" & "\t" & $feedUrls.len]
  if arts.len > 0: lines.add "Range" & "\t" & fmtDate(tmin, false) & " - " & fmtDate(tmax, false)
  if showDialog(hwnd, "StoryArc - Statistics", lines, theme(), more = "More..."): showStatsMore()

proc linkConfig(): LinkConfig =
  LinkConfig(maxIntervalMinutes: 1440, appId: DaemonAppId, workDir: appDir(), intervalMinutes: 30, maxAgeDays: 0,
             setting: settings.daemon, remoteUrl: settings.daemonUrl, remoteToken: settings.daemonToken,
             remoteInsecure: settings.daemonInsecure, remoteCall: remoteCall, feeds: toEntries(feedUrls),
             hwnd: int(hwnd), msg: uint32(WM_FEEDLINK))

proc applyDaemonChoice(choice: DaemonChoice) =
  ## "Feed source" saved: takes effect at once, the link is restarted with the new way.
  settings.daemon = choice.setting
  settings.daemonUrl = choice.url
  settings.daemonToken = choice.token
  settings.daemonInsecure = choice.insecure
  saveSettings(settings)
  saveFeeds(feedUrls, settings.daemon == dsNever)   # keeps the older feeds.txt marker in step
  for upTo in waitSaved(): linkAck(upTo)   # deliveries of the old way are acknowledged to it before it goes
  restartLink(linkConfig())
  feedStatus = ""
  invalidate()

proc showMenu() =
  let button = menuBtn(g.size().w)
  let scale = g.dpi / 96'f32
  let settingsSub = @[
    MenuItem(label: "Frosted glass\tG", cmd: CmdGlass, checked: settings.glass),
    MenuItem(label: "Show unclustered\tS", cmd: CmdSingles, checked: showSingles),
    MenuItem(label: "Sort by story size\tO", cmd: CmdSort, checked: sortBySize),
    MenuItem(label: "Stream view\tV", cmd: CmdView, checked: settings.streamView),
    MenuItem(label: "Chronicle panel\tC", cmd: CmdPanel, checked: settings.panel),
    MenuItem(sep: true),
    MenuItem(label: "Feed source...", cmd: CmdSource),
    MenuItem(label: "Remove feed...", cmd: CmdRemoveFeed),
    MenuItem(label: "Edit feeds.txt", cmd: CmdFeeds),
    MenuItem(label: "Open data folder", cmd: CmdDataDir)]
  let items = @[
    MenuItem(label: "Settings", sub: settingsSub),
    MenuItem(label: "Statistics", cmd: CmdStats),
    MenuItem(label: "About", cmd: CmdAbout),
    MenuItem(sep: true),
    MenuItem(label: "Exit", cmd: CmdExit)]
  var point = POINT(x: LONG((button.x + button.w) * scale), y: LONG((button.y + button.h) * scale))
  ClientToScreen(hwnd, addr point)
  let cmd = popupMenu(hwnd, items, theme(), int(point.x), int(point.y))
  case cmd
  of CmdGlass:
    settings.glass = not settings.glass
    applyGlass()
    saveSettings(settings)
  of CmdSingles:
    showSingles = not showSingles
    showStories()
  of CmdSort: toggleSort()
  of CmdView: toggleView()
  of CmdPanel: togglePanel()
  of CmdRemoveFeed:
    while feedUrls.len > 0:
      var counts = newSeq[int](feedUrls.len)
      for a in arts:
        if a.feed.int >= 0 and a.feed.int < counts.len: inc counts[a.feed.int]
      var rows: seq[string]
      for i, url in feedUrls:
        var shortUrl = url
        let schemeEnd = shortUrl.find("://")
        if schemeEnd >= 0: shortUrl = shortUrl[schemeEnd + 3 .. ^1]
        shortUrl.removePrefix("www.")
        rows.add shortUrl & "\t" & $counts[i] & " art."
      let k = pickFeed(hwnd, "StoryArc - Remove feed", rows, theme())
      if k < 0: break
      removeFeed(feedUrls[k])
  of CmdFeeds:
    ShellExecuteW(0, "open", appDir() & "/feeds.txt", nil, nil, SW_SHOWNORMAL)
  of CmdDataDir:
    ShellExecuteW(0, "open", appDir(), nil, nil, SW_SHOWNORMAL)
  of CmdStats: showStats()
  of CmdSource:
    openDaemonDialog(hwnd, g.dpi / 96'f32, DaemonChoice(setting: settings.daemon, url: settings.daemonUrl,
                     token: settings.daemonToken, insecure: settings.daemonInsecure), applyDaemonChoice)
  of CmdAbout:
    discard showDialog(hwnd, "About StoryArc", @["# StoryArc", "",
      "A timeline of the news: related articles are", "grouped into stories and drawn as threads with",
      "branches and turning points.", "",
      "Offline clustering, no models.", "Nim + Win32 + Direct2D."], theme())
  of CmdExit: DestroyWindow(hwnd)
  else: discard
  invalidate()

proc loword(value: int): int = value and 0xffff
proc sx(lParam: LPARAM): int = int(cast[int16](lParam and 0xffff))
proc sy(lParam: LPARAM): int = int(cast[int16]((lParam shr 16) and 0xffff))

proc wndProc(wnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    discard BeginPaint(wnd, addr paintStruct)
    paint()
    discard EndPaint(wnd, addr paintStruct)
    return 0
  of WM_SIZE:
    g.resize(loword(int(lParam)), int((lParam shr 16) and 0xffff))
    relayout()
    clampScroll()
    invalidate()
    return 0
  of WM_TIMER:
    if wParam == TmrAnim:
      var active = false
      for storyIndex in shown:
        template s: untyped = stories[storyIndex]
        let target = if storyIndex == selected: 1'f32 else: 0'f32
        let d = target - s.expand
        if abs(d) > 0.004:
          s.expand += d * 0.28'f32
          active = true
        elif s.expand != target:
          s.expand = target
      if settings.streamView and flowIntro < 1:
        flowIntro = min(1'f32, flowIntro + 0.07'f32)
        active = true
      relayout()
      hitTest()
      if not active:
        KillTimer(wnd, TmrAnim)
        timerOn = false
      invalidate()
    elif wParam == TmrRebuild:
      KillTimer(wnd, TmrRebuild)
      if dirty:
        dirty = false
        rebuild()
        saveArticlesAsync(arts)
    return 0
  of WM_FEEDLINK:
    onFeedLink()
    return 0
  of WM_CLUSTER:
    onClusterDone()
    return 0
  of WM_SAVED:
    while true:
      let saved = pollSaved()
      if not saved.ok: break
      if saved.written and saved.upTo > 0: linkAck(saved.upTo)
    return 0
  of ownfetch.WM_FEED:
    let cycle = collect(feedUrls)
    if cycle.ready:
      fetchNote = if cycle.failed > 0: $cycle.failed & " feeds failed (" & cycle.firstError & ")" else: ""
      if ingest(cycle.articles) > 0:
        dirty = true
        SetTimer(wnd, TmrRebuild, 300, nil)
    invalidate()
    return 0
  of WM_LBUTTONDOWN:
    if inMenuBtn(w2l(sx(lParam)), w2l(sy(lParam))):
      showMenu()
      return 0
    if inSortBtn(w2l(sx(lParam)), w2l(sy(lParam))):
      toggleSort()
      invalidate()
      return 0
    if inViewBtn(w2l(sx(lParam)), w2l(sy(lParam))):
      toggleView()
      return 0
    if panelOn() and w2l(sx(lParam)) >= g.size().w - PanelW and w2l(sy(lParam)) > HeaderH:
      # a click on a chronicle entry opens the article
      let y = w2l(sy(lParam))
      for e in panelHits:
        if y >= e.y0 and y < e.y1 and arts[e.ai].link.startsWith("http"):
          ShellExecuteW(0, "open", arts[e.ai].link, nil, nil, SW_SHOWNORMAL)
      return 0
    SetCapture(wnd)
    dragging = true
    dragMoved = false
    dragX = w2l(sx(lParam))
    dragY = w2l(sy(lParam))
    return 0
  of WM_MOUSEMOVE:
    let x = w2l(sx(lParam))
    let y = w2l(sy(lParam))
    if dragging:
      if abs(x - dragX) + abs(y - dragY) > 3: dragMoved = true
      if dragMoved:
        tLeft -= int64((x - dragX) / pxPerDay * 86400'f32)
        scrollY -= (y - dragY)
        clampScroll()
        dragX = x
        dragY = y
        mx = x; my = y
        invalidate()
    else:
      mx = x; my = y
      let old = hoverArt
      let oldBtn = menuHot
      let oldSort = sortHot
      let oldView = viewHot
      let oldStory = hoverStory
      let oldPanel = panelHover
      menuHot = inMenuBtn(x, y)
      sortHot = inSortBtn(x, y)
      viewHot = inViewBtn(x, y)
      panelHover = -1
      if panelOn() and x >= g.size().w - PanelW:
        for e in panelHits:
          if y >= e.y0 and y < e.y1: panelHover = e.ai
      hitTest()
      if hoverArt != old or hoverArt >= 0 or menuHot != oldBtn or sortHot != oldSort or viewHot != oldView or
         hoverStory != oldStory or panelHover != oldPanel: invalidate()
    return 0
  of WM_LBUTTONUP:
    if dragging:
      ReleaseCapture()
      dragging = false
      if not dragMoved:
        let x = w2l(sx(lParam))
        let y = w2l(sy(lParam))
        mx = x; my = y
        if x < LabelW:
          let storyIndex = storyAt(y)
          if storyIndex >= 0: select(storyIndex)
        else:
          hitTest()
          if hoverArt >= 0: select(arts[hoverArt].story)
          elif settings.streamView and hoverStory >= 0: select(hoverStory)
      invalidate()
    return 0
  of WM_LBUTTONDBLCLK:
    mx = w2l(sx(lParam)); my = w2l(sy(lParam))
    hitTest()
    if settings.streamView and hoverStory >= 0:
      # double-click on a band: back to the timeline, story selected
      if selected != hoverStory: select(hoverStory)
      toggleView()
      return 0
    if hoverArt >= 0:
      let l = arts[hoverArt].link
      if l.startsWith("http"):
        ShellExecuteW(0, "open", l, nil, nil, SW_SHOWNORMAL)
    return 0
  of WM_MOUSEWHEEL:
    var point = POINT(x: LONG(sx(lParam)), y: LONG(sy(lParam)))
    ScreenToClient(wnd, addr point)
    let x = w2l(int(point.x))
    let notches = float32(cast[int16]((wParam shr 16) and 0xffff)) / 120'f32
    let keys = int(wParam and 0xffff)
    if (keys and MK_CONTROL) != 0:
      # Ctrl+wheel: glass opacity, one notch = 0.05; switches the glass on when it is off
      settings.glassAlpha = clamp(round((settings.glassAlpha + notches * 0.05'f32) * 20) / 20, 0.25'f32, 1'f32)
      settings.glass = true
      applyGlass()
      saveSettings(settings)
    elif panelOn() and x >= g.size().w - PanelW:
      let viewH = g.size().h - HeaderH - StatusH
      panelScroll = clamp(panelScroll - notches * 60, 0'f32, max(0'f32, panelContentH - viewH))
    elif x < LabelW or (keys and MK_SHIFT) != 0:
      scrollY -= notches * 60
      clampScroll()
    else:
      zoomAt(x, pow(1.18'f32, notches))
    mx = w2l(int(point.x)); my = w2l(int(point.y))
    hitTest()
    invalidate()
    return 0
  of WM_KEYDOWN:
    case int(wParam)
    of VK_F5:
      if linkBuiltinActive(): startFetch(wnd, feedUrls) else: linkRefresh()
      invalidate()
    of VK_ESCAPE:
      if selected >= 0: select(selected)
    of VK_HOME:
      fitView()
      scrollY = 0
      invalidate()
    of int('S'):
      showSingles = not showSingles
      showStories()
    of int('O'): toggleSort()
    of int('V'): toggleView()
    of int('C'): togglePanel()
    of int('G'):
      settings.glass = not settings.glass
      applyGlass()
      saveSettings(settings)
      invalidate()
    else: discard
    return 0
  of WM_DESTROY:
    PostQuitMessage(0)
    return 0
  else:
    discard
  DefWindowProc(wnd, msg, wParam, lParam)

proc main() =
  SetProcessDPIAware()
  var tzi: TIME_ZONE_INFORMATION
  let tzr = GetTimeZoneInformation(addr tzi)
  tzOffset = -int64(tzi.Bias + (if tzr == 2: tzi.DaylightBias else: tzi.StandardBias)) * 60

  let inst = GetModuleHandle(nil)
  var windowClass: WNDCLASSEX
  windowClass.cbSize = UINT(sizeof(windowClass))
  windowClass.style = CS_DBLCLKS
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = inst
  windowClass.hCursor = LoadCursor(0, IDC_ARROW)
  windowClass.lpszClassName = L"StoryArcWnd"
  RegisterClassEx(addr windowClass)
  hwnd = CreateWindowEx(0, L"StoryArcWnd", L"StoryArc", WS_OVERLAPPEDWINDOW,
                        CW_USEDEFAULT, CW_USEDEFAULT, 1360, 820, 0, 0, inst, nil)
  if not g.initGfx(hwnd):
    MessageBox(0, "Direct2D initialisation failed", "StoryArc", MB_ICONERROR)
    return
  settings = loadSettings()
  sortBySize = settings.sortBySize
  if settings.streamView: flowIntro = 0.25
  useDarkTitleBar(hwnd)
  applyGlass()

  feedUrls = loadFeeds()
  arts = loadArticles()
  seen = linkSet(arts)
  startClusterWorker(hwnd, uint32(WM_CLUSTER))
  startSaver(hwnd, uint32(WM_SAVED))
  rebuild()   # the window shows at once, the stories follow when the worker is done
  if settings.streamView: startAnimTimer()   # the bands grow out of their centre lines
  ShowWindow(hwnd, SW_SHOW)
  UpdateWindow(hwnd)
  # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own fetching
  # when there is no daemon
  startLink(linkConfig())

  var m: MSG
  while GetMessage(addr m, 0, 0, 0) > 0:
    if daemonDialogMessage(m): continue
    TranslateMessage(addr m)
    DispatchMessage(addr m)
  for upTo in waitSaved(): linkAck(upTo)   # the last writes finish before the link goes
  stopLink()   # the thread only; the daemon keeps serving StoryArc
  g.dispose()

main()

