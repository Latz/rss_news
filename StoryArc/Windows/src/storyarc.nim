## StoryArc - timeline & story-thread explorer for RSS feeds.
## Native Win32 + Direct2D/DirectWrite, zero CPU while idle (message-driven,
## animation timer only runs while something is moving).
import std/[algorithm, strutils, sets, hashes, math]
import winim/lean, winim/inc/shellapi
import model, cluster, store, gfx, ownfetch
import feedlink, feedbackend, daemonfeed
import glass

const
  WM_FEEDLINK = WM_APP + 2
  LabelW = 270'f32
  HeaderH = 44'f32
  StatusH = 24'f32
  RowH = 50'f32
  SubH = 30'f32                ## spacing of branch rows inside an expanded story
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

proc civil(ts: int64): tuple[y, m, d, hh, mm: int] =
  let t = ts + tzOffset
  var days = t div 86400
  let secs = t - days * 86400
  days += 719468
  let era = (if days >= 0: days else: days - 146096) div 146097
  let doe = days - era * 146097
  let yoe = (doe - doe div 1460 + doe div 36524 - doe div 146096) div 365
  let doy = doe - (365 * yoe + yoe div 4 - yoe div 100)
  let mp = (5 * doy + 2) div 153
  let d = doy - (153 * mp + 2) div 5 + 1
  let m = if mp < 10: mp + 3 else: mp - 9
  let y = yoe + era * 400 + (if m <= 2: 1 else: 0)
  (int(y), int(m), int(d), int(secs div 3600), int((secs mod 3600) div 60))

const monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

proc fmtDate(ts: int64, withTime = true): string =
  let c = civil(ts)
  result = monthNames[c.m - 1] & " " & intToStr(c.d, 2)
  if withTime: result.add " " & intToStr(c.hh, 2) & ":" & intToStr(c.mm, 2)

proc xOf(ts: int64): float32 = LabelW + float32(ts - tLeft) / 86400'f32 * pxPerDay
proc tOf(x: float32): int64 = tLeft + int64((x - LabelW) / pxPerDay * 86400'f32)

proc hostOf(url: string): string =
  var s = url
  let p = s.find("://")
  if p >= 0: s = s[p+3..^1]
  let e = s.find('/')
  if e >= 0: s.setLen(e)
  s.removePrefix("www.")
  s

proc invalidate() = InvalidateRect(hwnd, nil, FALSE)

proc startAnimTimer() =
  if not timerOn:
    SetTimer(hwnd, TmrAnim, 15, nil)
    timerOn = true

proc relayout() =
  var y = HeaderH - scrollY
  for si in shown:
    template s: untyped = stories[si]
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
  for si in shown:
    tmin = min(tmin, stories[si].first)
    tmax = max(tmax, stories[si].last)
  if tmin > tmax: return
  let days = max(float32(tmax - tmin) / 86400'f32, 0.5'f32)
  let w = g.size().w
  pxPerDay = clamp((w - LabelW - 80) / days, 0.02'f32, 2000'f32)
  tLeft = tmin - int64(30'f32 / pxPerDay * 86400'f32)

proc rebuild() =
  # remember the selected story by its root article link
  var selLink = ""
  if selected >= 0 and selected < stories.len: selLink = arts[stories[selected].arts[0]].link
  stories = cluster(arts)
  selected = -1
  if selLink.len > 0:
    for i, st in stories:
      if arts[st.arts[0]].link == selLink: selected = int32(i)
  hoverStory = -1
  hoverArt = -1
  shown.setLen(0)
  singles = 0
  for i, st in stories:
    if st.arts.len >= 2 or showSingles: shown.add int32(i)
    else: inc singles
  if sortBySize:
    shown.sort(proc(a, b: int32): int = cmp(stories[b].arts.len, stories[a].arts.len))
  else:
    shown.sort(proc(a, b: int32): int =
      result = cmp(stories[b].last, stories[a].last))
  if selected >= 0: stories[selected].expand = 1
  if not fitted and shown.len > 0:
    fitView()
    fitted = true
  relayout()
  clampScroll()
  relayout()
  invalidate()

proc nodePos(si: int32, ai: int32): tuple[x, y: float32] =
  template s: untyped = stories[si]
  (xOf(arts[ai].ts), s.top + RowH / 2 + s.expand * float32(arts[ai].sub) * SubH)

proc storyColor(si: int32): Color =
  let h = float32((int(si) * 137 + 11) mod 360) / 360'f32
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

proc hitTest() =
  hoverStory = -1
  hoverArt = -1
  if mx < LabelW or my < HeaderH: return
  var best = 100'f32
  for si in shown:
    template s: untyped = stories[si]
    if my < s.top - 10 or my > s.top + s.h + 10: continue
    for ai in s.arts:
      let p = nodePos(si, ai)
      let d = (p.x - mx) * (p.x - mx) + (p.y - my) * (p.y - my)
      if d < best:
        best = d
        hoverStory = si
        hoverArt = ai

proc storyAt(y: float32): int32 =
  for si in shown:
    if y >= stories[si].top and y < stories[si].top + stories[si].h: return si
  -1

proc select(si: int32) =
  selected = if si == selected: -1 else: si
  startAnimTimer()
  invalidate()

proc ago(ts: int64, now: int64): string =
  let d = now - ts
  if d < 3600: $max(1, d div 60) & "m ago"
  elif d < 86400: $(d div 3600) & "h ago"
  else: $(d div 86400) & "d ago"

proc nowTs(): int64 =
  var ft: FILETIME
  GetSystemTimeAsFileTime(addr ft)
  let v = (int64(ft.dwHighDateTime) shl 32) or int64(ft.dwLowDateTime)
  v div 10_000_000 - 11644473600'i64

proc tickStep(): int64 =
  const steps = [3600'i64, 3 * 3600, 6 * 3600, 12 * 3600, 86400, 2 * 86400, 7 * 86400,
                 14 * 86400, 30 * 86400, 91 * 86400, 365 * 86400]
  result = steps[^1]
  for s in steps:
    if float32(s) / 86400'f32 * pxPerDay >= 78: return s

proc drawTicks(w, h: float32, now: int64) =
  let step = tickStep()
  var t = ((tOf(LabelW) + tzOffset) div step) * step - tzOffset
  let tEnd = tOf(w)
  while t <= tEnd:
    let x = xOf(t)
    if x >= LabelW: g.line(x, HeaderH, x, h - StatusH, cGrid, 1)
    t += step
  let nx = xOf(now)
  if nx >= LabelW and nx <= w:
    g.line(nx, HeaderH, nx, h - StatusH, cAccent.withAlpha(0.5), 1)

proc paint() =
  if not g.ensureDevice(): return
  let (w, h) = g.size()
  let now = nowTs()
  relayout()
  g.beginDraw()
  g.clear(cBg)

  # --- canvas ---
  g.pushClip(LabelW, HeaderH, w - LabelW, h - HeaderH - StatusH)
  drawTicks(w, h, now)
  var rowIdx = 0
  for si in shown:
    inc rowIdx
    template s: untyped = stories[si]
    if s.top + s.h < HeaderH or s.top > h - StatusH: continue
    let isSel = si == selected
    if isSel: g.fillRect(LabelW, s.top, w - LabelW, s.h, cSel)
    elif rowIdx mod 2 == 0: g.fillRect(LabelW, s.top, w - LabelW, s.h, cBand)
    let col = storyColor(si)
    let edgeCol = col.withAlpha(if isSel: 0.85 else: 0.55)
    let sw = if isSel: 2.4'f32 else: 1.6'f32
    let isHot = si == hoverStory or (hoverArt >= 0 and arts[hoverArt].story == si)
    # band along the story's lifetime, strongest at the start, fading towards the latest article
    block:
      let bx0 = max(LabelW, xOf(s.first) - 10)
      let bx1 = min(w, xOf(s.last) + 10)
      if bx1 > bx0 + 2:
        const strips = 14
        let sw1 = (bx1 - bx0) / strips
        for k in 0 ..< strips:
          let al = (if isSel: 0.22'f32 else: 0.14'f32) * (1 - 0.8'f32 * float32(k) / strips)
          g.fillRect(bx0 + sw1 * float32(k), s.top + RowH / 2 - 11, sw1 + 1, 22, col.withAlpha(al))
    var lastLabel: array[8, float32]
    for r in 0 ..< 8: lastLabel[r] = -1e9
    for ai in s.arts:
      let a = arts[ai]
      let p = nodePos(si, ai)
      if a.parent >= 0:
        let q = nodePos(si, a.parent)
        if max(p.x, q.x) >= LabelW - 5 and min(p.x, q.x) <= w + 5:
          g.curve(q.x, q.y, p.x, p.y, edgeCol, sw)
    for ai in s.arts:
      let a = arts[ai]
      let p = nodePos(si, ai)
      if p.x < LabelW - 8 or p.x > w + 8: continue
      let hot = ai == hoverArt
      # size = how much new information the article brings
      let r = 3'f32 + a.novelty * 3.2'f32 + (if isSel: 1'f32 else: 0) + (if hot: 2'f32 else: 0)
      if a.turning:
        g.glow(p.x, p.y, r * 5, cAccent)
        g.sparkle(p.x, p.y, r * 1.9'f32, cAccent)
      else:
        if a.ts > now - 86400: g.strokeCircle(p.x, p.y, r + 5, col.withAlpha(0.35), 1.2)
        g.fillCircle(p.x, p.y, r, col)
        g.strokeCircle(p.x, p.y, r + 2.2'f32, srcColor(a.feed), 1.5)
      if isSel and s.expand > 0.9 and p.x - lastLabel[a.sub] > 170:
        g.text(a.title, g.fmtSmall, p.x + 9, p.y - 9, 220, 18, cText)
        lastLabel[a.sub] = p.x
    if not (isSel and s.expand > 0.5):
      # headline of the latest article next to its dot, or left of the story when there is no room
      let lp = nodePos(si, s.arts[^1])
      let room = w - lp.x - 24
      let tc = if isHot: cText else: cDim
      if room > 120:
        g.text(arts[s.arts[^1]].title, g.fmtSmall, lp.x + 12, lp.y - 8, room - 8, 16, tc)
      else:
        let fx = nodePos(si, s.arts[0]).x - 14 - 250
        if fx >= LabelW + 4: g.text(arts[s.arts[^1]].title, g.fmtSmall, fx, lp.y - 8, 250, 16, tc)
  g.popClip()

  # --- sticky label column ---
  g.fillRect(0, HeaderH, LabelW, h - HeaderH - StatusH, cPanel)
  g.pushClip(0, HeaderH, LabelW, h - HeaderH - StatusH)
  for si in shown:
    template s: untyped = stories[si]
    if s.top + s.h < HeaderH or s.top > h - StatusH: continue
    let isSel = si == selected
    if isSel: g.fillRect(0, s.top, LabelW, s.h, cSel)
    let col = storyColor(si)
    g.fillRect(0, s.top, 4, s.h, col)
    g.text(arts[s.arts[0]].title, g.fmtNorm, 12, s.top + 5, LabelW - 18, 18, cText)
    # distribution of the story's articles over its lifetime
    block:
      var bins: array[12, int]
      let spanS = max(1'i64, s.last - s.first)
      var mx = 1
      for ai in s.arts:
        let b = min(11, int((arts[ai].ts - s.first) * 12 div spanS))
        inc bins[b]
        mx = max(mx, bins[b])
      for b in 0 ..< 12:
        if bins[b] > 0:
          let bh = max(2'f32, 14'f32 * float32(bins[b]) / float32(mx))
          g.fillRect(12 + float32(b) * 4.5'f32, s.top + 28 + 14 - bh, 3.5, bh, col.withAlpha(0.85))
    let span = max(1, (s.last - s.first) div 86400)
    g.text($s.arts.len & " art. · " & $span & "d · " & ago(s.last, now), g.fmtSmall,
           72, s.top + 28, LabelW - 72 - 50, 14, cDim)
    var fresh = 0
    var seenFeeds: array[5, int16]
    var nSeen = 0
    for ai in s.arts:
      if arts[ai].ts > now - 86400: inc fresh
      let f = arts[ai].feed
      var dup = false
      for k in 0 ..< nSeen:
        if seenFeeds[k] == f: dup = true
      if not dup and nSeen < 5:
        seenFeeds[nSeen] = f
        inc nSeen
    for k in 0 ..< nSeen: g.fillCircle(16 + float32(k) * 9, s.top + RowH - 6, 3, srcColor(seenFeeds[k]))
    if fresh > 0:
      let tc = if fresh >= 3: hex(0xff6b5e'u32) else: cAccent
      g.fillRect(LabelW - 44, s.top + 28, 34, 14, tc)
      g.text(if fresh >= 3: "HOT" else: "NEW", g.fmtSmall, LabelW - 44 + (if fresh >= 3: 8'f32 else: 7'f32), s.top + 28, 34, 14, cInk)
    g.line(0, s.top + s.h, LabelW, s.top + s.h, cGrid, 1)
  g.popClip()

  # --- header ---
  g.fillRect(0, 0, w, HeaderH, cPanel)
  g.line(0, HeaderH, w, HeaderH, cGrid, 1)
  g.text("StoryArc", g.fmtTitle, 14, 10, 150, 24, cAccent)
  g.text(if sortBySize: "by size" else: "by recency", g.fmtSmall, 150, 15, 100, 16, cDim)
  g.pushClip(LabelW, 0, w - LabelW, HeaderH)
  let step = tickStep()
  var t = ((tOf(LabelW) + tzOffset) div step) * step - tzOffset
  while t <= tOf(w):
    let x = xOf(t)
    if x >= LabelW:
      g.line(x, HeaderH - 8, x, HeaderH, cDim, 1)
      g.text(fmtDate(t, step < 86400), g.fmtSmall, x + 4, HeaderH - 22, 90, 16, cDim)
    t += step
  g.popClip()

  # --- status bar ---
  g.fillRect(0, h - StatusH, w, StatusH, cPanel)
  var st = $arts.len & " articles · " & $shown.len & " story arcs"
  if not showSingles and singles > 0: st.add " (" & $singles & " unclustered hidden, S to show)"
  if fetchRunning: st.add " · fetching " & $feedUrls.len & " feeds"
  if fetchNote.len > 0: st.add " · " & fetchNote
  if feedStatus.len > 0: st.add " · " & feedStatus
  g.text(st, g.fmtSmall, 12, h - StatusH + 4, w * 0.55, 16, cDim)
  g.text("F5 refresh · wheel zoom · drag pan · click story · dbl-click open · S singles · O sort · G glass · Home fit",
         g.fmtSmall, w * 0.55, h - StatusH + 4, w * 0.45 - 12, 16, cDim)

  # --- tooltip ---
  if hoverArt >= 0 and not dragging:
    let a = arts[hoverArt]
    let sto = stories[a.story]
    let bw = 460'f32
    let bh = 78'f32
    var bx = mx + 16
    var by = my + 16
    if bx + bw > w - 6: bx = mx - bw - 12
    if by + bh > h - StatusH - 4: by = my - bh - 12
    g.fillRect(bx, by, bw, bh, hex(0x0c0e13'u32, 0.96))
    g.strokeRect(bx, by, bw, bh, storyColor(a.story), 1)
    g.text(a.title, g.fmtBold, bx + 10, by + 6, bw - 20, 20, cText)
    var meta = fmtDate(a.ts) & " · " & (if a.feed.int < feedUrls.len: hostOf(feedUrls[a.feed]) else: "?")
    g.text(meta, g.fmtSmall, bx + 10, by + 28, bw - 20, 16, cDim)
    var info = "arc: " & $sto.arts.len & " articles"
    if a.parent >= 0: info.add " · follows \"" & arts[a.parent].title & "\""
    g.text(info, g.fmtSmall, bx + 10, by + 46, bw - 20, 16, cDim)
    if a.turning:
      g.text("â— narrative turning point", g.fmtSmall, bx + 10, by + 60, bw - 20, 16, cAccent)

  if g.endDraw() < 0: g.discardDevice()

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
    let (ok, ev) = linkPoll()
    if not ok: break
    feedStatus = ev.status
    if ev.feedsChanged and adoptDaemonFeeds(feedUrls, ev.feeds): saveFeeds(feedUrls, feedDaemonNever())
    if ev.modeChanged and ev.mode == fmBuiltin: startFetch(hwnd, feedUrls)   # the own fetching takes over
    if ev.newData:
      let (added, last) = mergeDaemonRows(daemonDbPath(), daemonRowid, arts, seen, feedUrls)
      daemonRowid = last
      if added > 0: rebuild()
      saveArticles(arts)
      linkAck(ev.upTo)   # the articles are in memory and saved: acknowledge exactly that far
  invalidate()

proc loword(v: int): int = v and 0xffff
proc sx(lp: LPARAM): int = int(cast[int16](lp and 0xffff))
proc sy(lp: LPARAM): int = int(cast[int16]((lp shr 16) and 0xffff))

proc wndProc(wnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var ps: PAINTSTRUCT
    discard BeginPaint(wnd, addr ps)
    paint()
    discard EndPaint(wnd, addr ps)
    return 0
  of WM_SIZE:
    g.resize(loword(int(lp)), int((lp shr 16) and 0xffff))
    relayout()
    clampScroll()
    invalidate()
    return 0
  of WM_TIMER:
    if wp == TmrAnim:
      var active = false
      for si in shown:
        template s: untyped = stories[si]
        let target = if si == selected: 1'f32 else: 0'f32
        let d = target - s.expand
        if abs(d) > 0.004:
          s.expand += d * 0.28'f32
          active = true
        elif s.expand != target:
          s.expand = target
      relayout()
      hitTest()
      if not active:
        KillTimer(wnd, TmrAnim)
        timerOn = false
      invalidate()
    elif wp == TmrRebuild:
      KillTimer(wnd, TmrRebuild)
      if dirty:
        dirty = false
        rebuild()
        saveArticles(arts)
    return 0
  of WM_FEEDLINK:
    onFeedLink()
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
    SetCapture(wnd)
    dragging = true
    dragMoved = false
    dragX = w2l(sx(lp))
    dragY = w2l(sy(lp))
    return 0
  of WM_MOUSEMOVE:
    let x = w2l(sx(lp))
    let y = w2l(sy(lp))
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
      hitTest()
      if hoverArt != old or hoverArt >= 0: invalidate()
    return 0
  of WM_LBUTTONUP:
    if dragging:
      ReleaseCapture()
      dragging = false
      if not dragMoved:
        let x = w2l(sx(lp))
        let y = w2l(sy(lp))
        mx = x; my = y
        if x < LabelW:
          let si = storyAt(y)
          if si >= 0: select(si)
        else:
          hitTest()
          if hoverArt >= 0: select(arts[hoverArt].story)
      invalidate()
    return 0
  of WM_LBUTTONDBLCLK:
    mx = w2l(sx(lp)); my = w2l(sy(lp))
    hitTest()
    if hoverArt >= 0:
      let l = arts[hoverArt].link
      if l.startsWith("http"):
        ShellExecuteW(0, "open", l, nil, nil, SW_SHOWNORMAL)
    return 0
  of WM_MOUSEWHEEL:
    var pt = POINT(x: LONG(sx(lp)), y: LONG(sy(lp)))
    ScreenToClient(wnd, addr pt)
    let x = w2l(int(pt.x))
    let notches = float32(cast[int16]((wp shr 16) and 0xffff)) / 120'f32
    let keys = int(wp and 0xffff)
    if (keys and MK_CONTROL) != 0:
      # Ctrl+wheel: glass opacity, one notch = 0.05; switches the glass on when it is off
      settings.glassAlpha = clamp(round((settings.glassAlpha + notches * 0.05'f32) * 20) / 20, 0.25'f32, 1'f32)
      settings.glass = true
      applyGlass()
      saveSettings(settings)
    elif x < LabelW or (keys and MK_SHIFT) != 0:
      scrollY -= notches * 60
      clampScroll()
    else:
      zoomAt(x, pow(1.18'f32, notches))
    mx = w2l(int(pt.x)); my = w2l(int(pt.y))
    hitTest()
    invalidate()
    return 0
  of WM_KEYDOWN:
    case int(wp)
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
      rebuild()
    of int('O'):
      sortBySize = not sortBySize
      rebuild()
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
  DefWindowProc(wnd, msg, wp, lp)

proc main() =
  SetProcessDPIAware()
  var tzi: TIME_ZONE_INFORMATION
  let tzr = GetTimeZoneInformation(addr tzi)
  tzOffset = -int64(tzi.Bias + (if tzr == 2: tzi.DaylightBias else: tzi.StandardBias)) * 60

  let inst = GetModuleHandle(nil)
  var wc: WNDCLASSEX
  wc.cbSize = UINT(sizeof(wc))
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = inst
  wc.hCursor = LoadCursor(0, IDC_ARROW)
  wc.lpszClassName = L"StoryArcWnd"
  RegisterClassEx(addr wc)
  hwnd = CreateWindowEx(0, L"StoryArcWnd", L"StoryArc", WS_OVERLAPPEDWINDOW,
                        CW_USEDEFAULT, CW_USEDEFAULT, 1360, 820, 0, 0, inst, nil)
  if not g.initGfx(hwnd):
    MessageBox(0, "Direct2D initialisation failed", "StoryArc", MB_ICONERROR)
    return
  settings = loadSettings()
  useDarkTitleBar(hwnd)
  applyGlass()

  feedUrls = loadFeeds()
  arts = loadArticles()
  seen = linkSet(arts)
  rebuild()
  ShowWindow(hwnd, SW_SHOW)
  UpdateWindow(hwnd)
  # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own fetching
  # when there is no daemon
  startLink(LinkConfig(appId: DaemonAppId, workDir: appDir(), intervalMinutes: 30, maxAgeDays: 0,
                       setting: (if feedDaemonNever(): dsNever else: dsAuto), feeds: toEntries(feedUrls),
                       hwnd: int(hwnd), msg: uint32(WM_FEEDLINK)))

  var m: MSG
  while GetMessage(addr m, 0, 0, 0) > 0:
    TranslateMessage(addr m)
    DispatchMessage(addr m)
  stopLink()   # the thread only; the daemon keeps serving StoryArc
  g.dispose()

main()

