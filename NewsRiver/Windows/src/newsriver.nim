## NewsRiver - horizontal multi-column RSS/Atom stream.
## Direct2D/DirectWrite rendering on a plain Win32 window, GetMessage-driven (0% CPU when idle).
import winim/lean
import std/[tables, strutils, times, math, monotimes, unicode, os, sets, algorithm, typedthreads]
import winim/inc/shellapi
import feedlink
from feedadapter import drainDaemonRows
from feedbackend import FeedMode, DaemonSetting, fmBuiltin, fmDaemon, dsAuto, dsNever
import types, engine, feeds, net, store, d2d, daemonfeed

# ---- OS bits winim lacks / we want late-bound ---------------------------------------------------
proc DwmSetWindowAttribute(h: HWND, a: DWORD, p: pointer, sz: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc DwmExtendFrameIntoClientArea(h: HWND, m: ptr array[4, int32]): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc RtlGetVersion(p: ptr OSVERSIONINFOW): int32 {.stdcall, dynlib: "ntdll.dll", importc.}
proc SetProcessDpiAwarenessContext(c: HANDLE): WINBOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetDpiForWindow(h: HWND): UINT {.stdcall, dynlib: "user32.dll", importc.}
proc GetDpiForSystem(): UINT {.stdcall, dynlib: "user32.dll", importc.}

const
  toolbarH = 46'f32
  headerH = 44'f32
  rowH = 132'f32
  gap = 12'f32
  minColW = 280'f32
  maxColW = 480'f32
  keepArticles = 10_000
  refreshMs = 10 * 60 * 1000
  WM_DPICHANGED = 0x02E0
  WM_LOAD_DATA = WM_APP + 2
  WM_FEEDLINK = WM_APP + 3
  timerStatus = 1
  timerRefresh = 2
  toolbarLabels = ["+ Feed", "+ Topic", "+ Clusters", "↻ Refresh"]
  toolbarWidths = [72'f32, 80, 96, 96]

let
  cBg = rgb(0x14161B)
  cPanel = rgb(0x1B1E25)
  cPanelMica = rgb(0x1E2128, 0.55)
  cCard = rgb(0x242831)
  cCardHover = rgb(0x2C313C)
  cCardSel = rgb(0x2B3A58)
  cText = rgb(0xEEF0F5)
  cDim = rgb(0x9BA4B5)
  cFaint = rgb(0x687083)
  cAccent = rgb(0x6EA8FE)
  cAccentSoft = rgb(0x6EA8FE, 0.16)
  cStar = rgb(0xFFC83D)
  cBar = rgb(0x0B0C10, 0.5)
  cHoverBtn = rgb(0xFFFFFF, 0.10)

type
  HitKind = enum
    hNone, hToolbar, hHeader, hClose, hEdit, hLink, hResize, hRow, hStar, hHScroll
  Hit = object
    kind: HitKind
    col, row: int
  DragKind = enum
    dkNone, dkPendingCol, dkColumn, dkPendingArt, dkArticle, dkResize, dkHScroll
  PromptKind = enum
    pkNone, pkFeed, pkTopic, pkFilter

var
  st: NewsRiverState
  hwnd: HWND
  d2dF, dwF, rt, brush: Com
  fTitle, fTitleRead, fBody, fMeta, fMetaR, fHead, fIcon, fCenter, fPill, fBrand: Com
  scale = 1'f32
  winW, winH: float32
  mica = false
  needsRender = true
  animating = false
  lastTick: int64
  nowTs: int64
  frames = 0
  drawnCols, drawnRows: int
  startTick = getMonoTime()

  mouseX, mouseY: float32
  mouseIn = false
  hover = Hit(col: -1)
  dragKind = dkNone
  pressHit: Hit
  pressX, pressY: float32
  dragCol = -1
  dropIdx = 0
  dragOffsetX: float32
  dragX: float32
  resizeStartW: float32
  dragArticle: string
  dragOver = -1
  activeCol = 0

  promptKind = pkNone
  promptCol = 0
  promptLabel, promptText: string
  pendingHigh: uint16

  statusMsg: string
  feedStatus = ""            ## which way fetches, from the feedlink thread
  daemonRowid = 0'i64        ## last feeds.db row taken over
  pending = 0
  dataLoaded = false
  inflight: seq[bool]
  wbuf: array[2048, uint16]

# ---- small helpers -----------------------------------------------------------------------------
proc loword(l: LPARAM): int = int(cast[int16](uint16(l and 0xFFFF)))
proc hiword(l: LPARAM): int = int(cast[int16](uint16((l shr 16) and 0xFFFF)))
proc inRect(x, y, rx, ry, rw, rh: float32): bool = x >= rx and x < rx + rw and y >= ry and y < ry + rh
proc bodyTop(): float32 = toolbarH + headerH
proc bodyH(): float32 = winH - gap - bodyTop()

proc setStatus(msg: string) =
  statusMsg = msg
  discard SetTimer(hwnd, timerStatus, 4000, nil)
  needsRender = true

proc ago(ts: int64): string =
  let d = nowTs - ts
  if d < 60: "now"
  elif d < 3600: $(d div 60) & "m"
  elif d < 86400: $(d div 3600) & "h"
  else: $(d div 86400) & "d"

proc scoreColor(s: int8): D2DColor =
  if s >= 8: rgb(0xF0576A)
  elif s >= 6: rgb(0xF5A524)
  elif s >= 4: rgb(0x4C8DFF)
  else: rgb(0x586073)

proc drawText(s: string, fmt: Com, r: D2DRect, c: D2DColor) =
  if s.len == 0: return
  let n = MultiByteToWideChar(CP_UTF8, 0, s.cstring, int32(s.len), cast[LPWSTR](addr wbuf[0]), 2047)
  if n <= 0: return
  brush.setColor(c)
  drawTextW(rt, addr wbuf[0], uint32(n), fmt, r, brush)

proc fill(r: D2DRect, rad: float32, c: D2DColor) =
  brush.setColor(c)
  if rad > 0: rt.fillRound(r, rad, brush) else: rt.fillRect(r, brush)

proc stroke(r: D2DRect, rad, width: float32, c: D2DColor) =
  brush.setColor(c)
  rt.strokeRound(r, rad, width, brush)

proc ensureViews() =
  for c in st.columns:
    if c.id notin st.views: st.views[c.id] = ColumnView(dirty: true)
    if c.id notin st.columnScrollY: st.columnScrollY[c.id] = 0

proc markAllDirty() =
  for _, v in st.views.mpairs: v.dirty = true
  needsRender = true

proc rebuildDirty() =
  ## Column culling applies to data too: only columns within one screen of the viewport
  ## are rebuilt; the rest stay dirty until they scroll close.
  for i, c in st.columns:
    let sx = st.views[c.id].animX - st.canvasScrollX
    if st.views[c.id].dirty and sx + c.width > -winW * 0.5 and sx < winW * 1.5:
      st.views[c.id].dirty = false
      rebuildColumn(st, i, nowTs)
      let maxY = max(0'f32, float32(st.views[c.id].items.len) * rowH + 8 - bodyH())
      st.views[c.id].targetY = clamp(st.views[c.id].targetY, 0, maxY)

# ---- layout ------------------------------------------------------------------------------------
proc canvasWidth(): float32 =
  result = gap
  for c in st.columns: result += c.width + gap

proc maxScroll(): float32 = max(0'f32, canvasWidth() - winW)

proc computeOrder(): seq[int] =
  for i in 0 ..< st.columns.len:
    if i != dragCol: result.add i
  if dragCol >= 0: result.insert(dragCol, min(dropIdx, result.len))

proc slotTargets(order: seq[int]): seq[float32] =
  result = newSeq[float32](st.columns.len)
  var x = gap
  for i in order:
    result[i] = x
    x += st.columns[i].width + gap

proc colScreenX(i: int): float32 = st.views[st.columns[i].id].animX - st.canvasScrollX

proc maxY(i: int): float32 =
  max(0'f32, float32(st.views[st.columns[i].id].items.len) * rowH + 8 - bodyH())

proc toolbarX(k: int): float32 =
  result = 150
  for j in 0 ..< k: result += toolbarWidths[j] + 8

proc btnX(cx, w: float32, k: int): float32 = cx + w - 32 - float32(k) * 28

proc hitTest(x, y: float32): Hit =
  result.col = -1
  if y < toolbarH:
    for k in 0 ..< toolbarLabels.len:
      if inRect(x, y, toolbarX(k), 8, toolbarWidths[k], 30): return Hit(kind: hToolbar, col: k)
    return
  if y >= winH - gap and canvasWidth() > winW: return Hit(kind: hHScroll)
  for i in 0 ..< st.columns.len:
    let cx = colScreenX(i)
    let w = st.columns[i].width
    if x < cx - 4 or x >= cx + w + 4: continue
    if x >= cx + w - 4: return Hit(kind: hResize, col: i)
    if x < cx: continue
    if y < bodyTop():
      for k, kind in [hClose, hEdit, hLink]:
        if inRect(x, y, btnX(cx, w, k), toolbarH + 9, 26, 26): return Hit(kind: kind, col: i)
      return Hit(kind: hHeader, col: i)
    if y > winH - gap: return
    let col = st.columns[i]
    let r = int(floor((y - bodyTop() + st.columnScrollY[col.id]) / rowH))
    if r >= 0 and r < st.views[col.id].items.len:
      let rowY = bodyTop() + float32(r) * rowH - st.columnScrollY[col.id]
      if inRect(x, y, cx + 8 + w - 16 - 30, rowY + 8, 26, 24): return Hit(kind: hStar, col: i, row: r)
      return Hit(kind: hRow, col: i, row: r)
    return Hit(kind: hNone, col: i)

# ---- actions -----------------------------------------------------------------------------------
proc newColId(): string =
  var n = st.columns.len + 1
  while true:
    let id = "c" & $n
    if st.columnIndex(id) < 0: return id
    inc n

proc addColumn(c: ColumnConfig) =
  st.columns.add c
  ensureViews()
  st.views[c.id].animX = canvasWidth() - c.width - gap
  st.targetScrollX = maxScroll()
  needsRender = true
  saveConfig(st)

proc refreshAll() =
  if not linkBuiltinActive():      # daemon mode (or the link has not chosen yet): the daemon fetches
    linkRefresh()
    return
  inflight.setLen st.feeds.len
  for i, f in st.feeds:
    if not inflight[i]:
      inflight[i] = true
      inc pending
      enqueue(i, f.url)
  if pending > 0: setStatus("Fetching " & $pending & " feeds…")

proc addFeed(url: string) =
  if not (url.startsWith("http://") or url.startsWith("https://")):
    setStatus("Feed URL must start with http:// or https://")
    return
  for f in st.feeds:
    if f.url == url:
      setStatus("Feed already added")
      return
  var host = url[url.find("://") + 3 .. ^1]
  let slash = host.find('/')
  if slash >= 0: host = host[0 ..< slash]
  st.feeds.add FeedCfg(url: url, name: "", category: "")
  linkAddFeed(url, "")
  addColumn(ColumnConfig(id: newColId(), title: host, kind: ckFeedGroup, width: 340, sources: @[url], minImportanceScore: 1))
  refreshAll()

proc addTopic(q: string) =
  if q.len == 0: return
  addColumn(ColumnConfig(id: newColId(), title: (if q.len > 28: q[0 ..< 28] & "…" else: q),
    kind: ckSmartSearch, width: 340, filterQuery: q, minImportanceScore: 1, sortMode: smScore))

proc wouldCycle(child, parent: string): bool =
  var cur = parent
  var guard = 0
  while cur.len > 0 and guard < 64:
    if cur == child: return true
    let i = st.columnIndex(cur)
    if i < 0: return false
    cur = st.columns[i].parentColumnId
    inc guard
  false

proc cycleLink(ci: int) =
  var cands = @[""]
  for c in st.columns:
    if c.id != st.columns[ci].id and not wouldCycle(st.columns[ci].id, c.id): cands.add c.id
  let k = cands.find(st.columns[ci].parentColumnId)
  st.columns[ci].parentColumnId = cands[(k + 1) mod cands.len]
  st.views[st.columns[ci].id].dirty = true
  saveConfig(st)
  needsRender = true

proc closeColumn(ci: int) =
  let id = st.columns[ci].id
  st.columns.delete ci
  st.views.del id
  st.columnScrollY.del id
  for c in st.columns.mitems:
    if c.parentColumnId == id: c.parentColumnId = ""
  activeCol = clamp(activeCol, 0, max(0, st.columns.len - 1))
  st.targetScrollX = clamp(st.targetScrollX, 0, maxScroll())
  markAllDirty()
  saveConfig(st)

proc openUrl(url: string) =
  if url.startsWith("https://") or url.startsWith("http://"):
    discard ShellExecuteW(0, L"open", url, nil, nil, SW_SHOWNORMAL)

proc selectArticle(ci: int, id: string) =
  let cid = st.columns[ci].id
  activeCol = ci
  st.views[cid].selectedId = id
  st.selectedArticleId = id
  st.articles.withValue(id, a):
    if not a.readStatus:
      a.readStatus = true
      saveFlags(a[])
  for i, c in st.columns:   # column link chains: children follow the selection
    if c.parentColumnId == cid: st.views[c.id].dirty = true
  needsRender = true

proc toggleBookmark(id: string, value: int = -1) =
  st.articles.withValue(id, a):
    a.bookmarked = if value < 0: not a.bookmarked else: value > 0
    saveFlags(a[])
  markAllDirty()

proc trainColumn(ci: int, id: string) =
  ## "mark for AI training": local heuristic - widen the topic query with the article's
  ## most distinctive (longest) title token.
  var best = ""
  let q = toLower(st.columns[ci].filterQuery)
  for t in tokens(st.articles[id].title):
    if t.len > best.len and t notin q: best = t
  if best.len == 0: return
  let c = addr st.columns[ci]
  c.filterQuery = if c.filterQuery.len == 0: best else: c.filterQuery & " | " & best
  st.views[c.id].dirty = true
  saveConfig(st)
  setStatus("Topic \"" & c.title & "\" now also matches \"" & best & "\"")

proc dropArticle(id: string, ci: int) =
  case st.columns[ci].kind
  of ckSmartSearch: trainColumn(ci, id)
  else:
    toggleBookmark(id, 1)
    setStatus("Saved to Read Later")

proc openPrompt(kind: PromptKind, label, initial: string, col = 0) =
  promptKind = kind
  promptLabel = label
  promptText = initial
  promptCol = col
  needsRender = true

proc commitPrompt() =
  let text = promptText.strip
  let kind = promptKind
  promptKind = pkNone
  case kind
  of pkFeed: addFeed(text)
  of pkTopic: addTopic(text)
  of pkFilter:
    if promptCol < st.columns.len:
      st.columns[promptCol].filterQuery = text
      st.views[st.columns[promptCol].id].dirty = true
      saveConfig(st)
  of pkNone: discard
  needsRender = true

proc pasteClipboard(): string =
  if OpenClipboard(hwnd) == 0: return
  let h = GetClipboardData(CF_UNICODETEXT)
  if h != 0:
    let p = cast[ptr UncheckedArray[uint16]](GlobalLock(h))
    if p != nil:
      var n = 0
      while p[n] != 0 and n < 2000: inc n
      var buf = newString(n * 3 + 1)
      let m = WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](p), int32(n), buf.cstring, int32(buf.len), nil, nil)
      buf.setLen max(0, int(m))
      result = buf.splitLines[0].strip
      discard GlobalUnlock(h)
  discard CloseClipboard()

proc moveSelection(delta: int) =
  if st.columns.len == 0: return
  let ci = clamp(activeCol, 0, st.columns.len - 1)
  let items = st.views[st.columns[ci].id].items
  if items.len == 0: return
  let cur = items.find(st.views[st.columns[ci].id].selectedId)
  let nxt = clamp(cur + delta, 0, items.len - 1)
  selectArticle(ci, items[nxt])
  let y = float32(nxt) * rowH
  var ty = st.views[st.columns[ci].id].targetY
  if y < ty: ty = y
  elif y + rowH > ty + bodyH(): ty = y + rowH - bodyH() + 8
  st.views[st.columns[ci].id].targetY = clamp(ty, 0, maxY(ci))

# ---- ingest ------------------------------------------------------------------------------------
proc trimMemory() =
  ## Return freed heap to the OS and drop untouched pages from the working set.
  GC_fullCollect()
  discard SetProcessWorkingSetSize(GetCurrentProcess(), SIZE_T(-1), SIZE_T(-1))

proc ingest(job: ptr Job) =
  let idx = job.feedIdx
  if idx < inflight.len: inflight[idx] = false
  dec pending
  var added = 0
  if job.status == 200 and job.bodyLen > 0 and idx < st.feeds.len:
    let parsed = parseFeed(normalizeEncoding(bodyString(job)), nowTs)
    if st.feeds[idx].name.len == 0 and parsed.title.len > 0:
      st.feeds[idx].name = parsed.title
      saveConfig(st)
    let feed = st.feeds[idx]
    var fresh: seq[Article]
    for a in parsed.items:
      if a.id in st.articles: continue
      var n = a
      n.publisher = if feed.name.len > 0: feed.name else: n.domain
      n.feedUrl = feed.url
      n.category = feed.category
      st.articles[n.id] = n
      fresh.add n
      inc added
      if fresh.len >= 150: break
    saveArticles(fresh)
    if added > 0:
      recluster(st, nowTs)
      markAllDirty()
  free(job)
  if pending <= 0:
    pending = 0
    pruneDb(keepArticles)
    if st.articles.len > keepArticles + 2000:
      var all: seq[(int64, string)]
      for id, a in st.articles:
        if not a.bookmarked: all.add (a.publishedAt, id)
      all.sort()
      for k in 0 ..< all.len - keepArticles: st.articles.del all[k][1]
      markAllDirty()
    setStatus("Updated · " & $st.articles.len & " articles")
    trimMemory()
  else:
    statusMsg = "Fetching " & $pending & " feeds…"
  needsRender = true

proc onFeedLink() =
  ## Events of the feedlink thread: which way is active, new rows from the daemon, feed-list changes.
  while true:
    let (ok, ev) = linkPoll()
    if not ok: break
    feedStatus = ev.status
    if ev.feedsChanged and adoptDaemonFeeds(st.feeds, ev.feeds): saveConfig(st)
    if ev.modeChanged and ev.mode == fmBuiltin: refreshAll()   # the own fetching takes over
    # the first daemon event also reads what feeds.db already holds (earlier, acknowledged deliveries)
    if ev.newData or (ev.modeChanged and ev.mode == fmDaemon):
      let (rows, last) = drainDaemonRows(daemonDbPath(), daemonRowid)
      daemonRowid = last
      var feedOf = initTable[string, FeedCfg]()
      for f in st.feeds: feedOf[f.url] = f
      var fresh: seq[Article]
      for row in rows:
        if row.url.len == 0 or row.title.len == 0 or row.feedUrl notin feedOf: continue
        let a = toArticle(row, feedOf[row.feedUrl], nowTs)
        if a.id in st.articles: continue
        st.articles[a.id] = a
        fresh.add a
      saveArticles(fresh)
      if fresh.len > 0:
        recluster(st, nowTs)
        markAllDirty()
      if ev.newData: linkAck(ev.upTo)   # the articles are in memory and saved: acknowledge exactly that far
  needsRender = true

# ---- rendering ---------------------------------------------------------------------------------
proc drawPill(x, y: float32, label: string): float32 =
  let w = float32(label.len) * 5.6 + 14
  fill(rect(x, y, w, 16), 8, cAccentSoft)
  drawText(label, fPill, rect(x, y + 1, w, 14), cAccent)
  w + 4

proc drawRow(a: Article, cx, w, rowY: float32, sel, hov, hovStar: bool) =
  let cl = cx + 8
  let cw = w - 16
  let ct = rowY + 4
  let ch = rowH - 8
  fill(rect(cl, ct, cw, ch), 8, if sel: cCardSel elif hov: cCardHover else: cCard)
  if sel: stroke(rect(cl + 0.5, ct + 0.5, cw - 1, ch - 1), 8, 1, cAccent)
  fill(rect(cl + 1, ct + 10, 3, ch - 20), 1.5, scoreColor(a.importanceScore))
  let x0 = cl + 16
  let tw = cw - 28
  let meta = if a.publisher.len > 0: a.publisher else: a.domain
  drawText(meta, fMeta, rect(x0, ct + 8, tw - 96, 16), cDim)
  drawText($a.importanceScore & " · " & ago(a.publishedAt), fMetaR, rect(cl + cw - 130, ct + 8, 98, 16), cFaint)
  drawText(if a.bookmarked: "★" else: "☆", fIcon, rect(cl + cw - 30, ct + 5, 24, 22),
    if a.bookmarked: cStar elif hovStar: cText else: cFaint)
  drawText(a.title, if a.readStatus: fTitleRead else: fTitle, rect(x0, ct + 28, tw, 40),
    if a.readStatus: cDim else: cText)
  drawText(a.teaser, fBody, rect(x0, ct + 70, tw, 32), cFaint)
  if a.sources.len > 0:
    var px = x0
    for k in 0 ..< min(3, a.sources.len):
      if px + float32(a.sources[k].len) * 5.6 + 14 > cl + cw - 30: break
      px += drawPill(px, ct + 104, a.sources[k])
    if a.sources.len > 3: drawText("+" & $(a.sources.len - 3), fPill, rect(px, ct + 105, 30, 14), cFaint)

proc kindLabel(c: ColumnConfig): string =
  case c.kind
  of ckFeedGroup: "Feed"
  of ckSmartSearch: "Topic"
  of ckClusterStream: "Clusters"
  of ckBookmarks: "Read later"

proc drawColumn(i: int, cx: float32) =
  let col = st.columns[i]
  let w = col.width
  let v = st.views[col.id]
  let y = st.columnScrollY[col.id]
  let top = toolbarH
  fill(rect(cx, top, w, winH - gap - top), 10, if mica: cPanelMica else: cPanel)
  if dragOver == i and dragKind == dkArticle:
    stroke(rect(cx, top, w, winH - gap - top), 10, 2, cAccent)
  # header
  drawText(col.title, fHead, rect(cx + 14, top + 5, w - 110, 22), cText)
  var sub = kindLabel(col) & " · " & $v.items.len
  if col.parentColumnId.len > 0:
    let pi = st.columnIndex(col.parentColumnId)
    if pi >= 0: sub &= " · ↳ " & st.columns[pi].title
  elif col.filterQuery.len > 0: sub &= " · " & col.filterQuery
  drawText(sub, fMeta, rect(cx + 14, top + 25, w - 110, 16), cFaint)
  const icons = ["✕", "✎", "↳"]
  for k in 0 ..< 3:
    let on = hover.col == i and ((k == 0 and hover.kind == hClose) or (k == 1 and hover.kind == hEdit) or (k == 2 and hover.kind == hLink))
    if on: fill(rect(btnX(cx, w, k), top + 9, 26, 26), 6, cHoverBtn)
    drawText(icons[k], fIcon, rect(btnX(cx, w, k), top + 11, 26, 22),
      if k == 2 and col.parentColumnId.len > 0: cAccent elif on: cText else: cDim)
  # body (vertical virtualization: only rows intersecting the viewport are drawn)
  let bt = bodyTop()
  let bh = bodyH()
  rt.pushClip(rect(cx, bt, w, bh))
  if v.items.len == 0:
    let msg =
      if col.parentColumnId.len > 0: "Select a story in the linked column to see related coverage."
      elif col.kind == ckBookmarks: "Drag stories here or click ☆ to read later."
      elif pending > 0 or not dataLoaded: "Loading…"
      else: "No matching articles."
    drawText(msg, fCenter, rect(cx + 24, bt + 40, w - 48, 60), cFaint)
  else:
    let first = max(0, int(floor(y / rowH)))
    let last = min(v.items.len - 1, int(floor((y + bh) / rowH)))
    for r in first .. last:
      let id = v.items[r]
      if id notin st.articles: continue
      let isHover = hover.kind in {hRow, hStar} and hover.col == i and hover.row == r
      drawRow(st.articles[id], cx, w, bt + float32(r) * rowH - y, id == v.selectedId, isHover,
        hover.kind == hStar and isHover)
      inc drawnRows
    let total = float32(v.items.len) * rowH + 8
    if total > bh:
      let th = max(24'f32, bh * bh / total)
      fill(rect(cx + w - 5, bt + (bh - th) * y / (total - bh), 3, th), 1.5, cBar)
  rt.popClip()

proc drawToolbar() =
  drawText("NewsRiver", fBrand, rect(16, 9, 130, 28), cText)
  for k in 0 ..< toolbarLabels.len:
    let on = hover.kind == hToolbar and hover.col == k
    fill(rect(toolbarX(k), 8, toolbarWidths[k], 30), 7, if on: rgb(0xFFFFFF, 0.14) else: rgb(0xFFFFFF, 0.07))
    drawText(toolbarLabels[k], fIcon, rect(toolbarX(k), 12, toolbarWidths[k], 22), cText)
  let msg = if statusMsg.len > 0: statusMsg
    else: $st.articles.len & " articles · " & $drawnCols & "/" & $st.columns.len & " columns · " & $drawnRows & " rows drawn" &
          (if feedStatus.len > 0: " · " & feedStatus else: "")
  drawText(msg, fMetaR, rect(winW - 520, 14, 504, 18), cFaint)

proc drawPrompt() =
  fill(rect(0, 0, winW, winH), 0, rgb(0x000000, 0.5))
  let bw = min(640'f32, winW - 40)
  let bx = (winW - bw) / 2
  let by = winH / 3
  fill(rect(bx, by, bw, 110), 12, rgb(0x232731))
  stroke(rect(bx + 0.5, by + 0.5, bw - 1, 109), 12, 1, cAccent)
  drawText(promptLabel, fMeta, rect(bx + 20, by + 14, bw - 40, 18), cDim)
  fill(rect(bx + 20, by + 40, bw - 40, 34), 7, rgb(0x14161B))
  drawText(promptText & "▏", fHead, rect(bx + 30, by + 46, bw - 60, 24), cText)
  drawText("Enter = OK   ·   Esc = cancel   ·   Ctrl+V = paste", fMeta, rect(bx + 20, by + 82, bw - 40, 16), cFaint)

proc createTarget(): bool =
  var rc: RECT
  GetClientRect(hwnd, addr rc)
  rt = createHwndRenderTarget(d2dF, hwnd, uint32(max(1, rc.right)), uint32(max(1, rc.bottom)), 96 * scale, mica)
  if rt == nil: return false
  brush = createBrush(rt, rgb(0xFFFFFF))
  rt.setTextAA(if mica: 2 else: 0)   # ClearType needs an opaque target
  winW = float32(rc.right) / scale
  winH = float32(rc.bottom) / scale
  true

proc stage(name: string)
proc loadData()

proc render() =
  if rt == nil and not createTarget(): return
  nowTs = getTime().toUnix
  rebuildDirty()
  if mouseIn and dragKind in {dkNone, dkPendingCol, dkPendingArt}: hover = hitTest(mouseX, mouseY)
  drawnCols = 0
  drawnRows = 0
  rt.beginDraw()
  rt.clear(if mica: rgb(0, 0) else: cBg)
  for i in 0 ..< st.columns.len:
    if i == dragCol: continue
    let cx = colScreenX(i)
    if cx + st.columns[i].width < 0 or cx > winW: continue   # column culling
    inc drawnCols
    drawColumn(i, cx)
  if dragCol >= 0:
    inc drawnCols
    let cx = mouseX - dragOffsetX
    drawColumn(dragCol, cx)
    stroke(rect(cx, toolbarH, st.columns[dragCol].width, winH - gap - toolbarH), 10, 2, cAccent)
  # horizontal scrollbar
  let cwid = canvasWidth()
  if cwid > winW:
    let tw = winW - 2 * gap
    let th = max(30'f32, tw * winW / cwid)
    fill(rect(gap + (tw - th) * st.canvasScrollX / (cwid - winW), winH - 8, th, 4), 2, cBar)
  drawToolbar()
  if dragKind == dkArticle and dragArticle in st.articles:
    let gx = mouseX + 10
    let gy = mouseY + 6
    fill(rect(gx, gy, 260, 48), 8, rgb(0x2B3A58, 0.94))
    stroke(rect(gx + 0.5, gy + 0.5, 259, 47), 8, 1, cAccent)
    drawText(st.articles[dragArticle].title, fBody, rect(gx + 10, gy + 6, 240, 36), cText)
  if promptKind != pkNone: drawPrompt()
  let hr = rt.endDraw()
  if hr == D2DERR_RECREATE_TARGET:
    release(brush)
    release(rt)
    brush = nil
    rt = nil
    needsRender = true
  else:
    needsRender = false
  inc frames
  if frames == 1: stage("first frame presented")

proc stepAnim(dt: float32): bool =
  let k = 1 - exp(-dt * 14)
  var more = false
  # edge auto-scroll while dragging a column/article
  if dragKind in {dkColumn, dkArticle} and mouseIn:
    let edge = 48'f32
    var sp = 0'f32
    if mouseX < edge: sp = -(edge - mouseX) * 12
    elif mouseX > winW - edge: sp = (mouseX - (winW - edge)) * 12
    if sp != 0:
      st.targetScrollX = clamp(st.targetScrollX + sp * dt, 0, maxScroll())
      st.canvasScrollX = st.targetScrollX
      more = true
  var d = st.targetScrollX - st.canvasScrollX
  if abs(d) > 0.3:
    st.canvasScrollX += d * k
    more = true
  else: st.canvasScrollX = st.targetScrollX
  if dragCol >= 0:
    dragX = mouseX - dragOffsetX + st.canvasScrollX
    var o: seq[int]
    for i in 0 ..< st.columns.len:
      if i != dragCol: o.add i
    let tg = slotTargets(o)   # slots of the other columns, packed
    var n = 0
    let center = dragX + st.columns[dragCol].width / 2
    for i in o:
      if tg[i] + st.columns[i].width / 2 < center: inc n
    dropIdx = n
    more = true
  let tg = slotTargets(computeOrder())
  for i, c in st.columns:
    var v = addr st.views[c.id]
    if i != dragCol:
      d = tg[i] - v.animX
      if abs(d) > 0.3:
        v.animX += d * k
        more = true
      else: v.animX = tg[i]
    let cur = st.columnScrollY[c.id]
    d = v.targetY - cur
    if abs(d) > 0.3:
      st.columnScrollY[c.id] = cur + d * k
      more = true
    else: st.columnScrollY[c.id] = v.targetY
  more

# ---- input -------------------------------------------------------------------------------------
proc onMouseDown(x, y: float32) =
  if promptKind != pkNone: return
  SetCapture(hwnd)
  mouseX = x; mouseY = y; mouseIn = true
  pressX = x; pressY = y
  pressHit = hitTest(x, y)
  let h = pressHit
  case h.kind
  of hToolbar:
    case h.col
    of 0: openPrompt(pkFeed, "Add feed — paste an RSS/Atom URL", "https://")
    of 1: openPrompt(pkTopic, "New topic column — words, \"phrases\", | for OR, -word to exclude", "")
    of 2: addColumn(ColumnConfig(id: newColId(), title: "Multi-source stories", kind: ckClusterStream, width: 340, minImportanceScore: 1, sortMode: smScore))
    else: refreshAll()
    dragKind = dkNone
  of hHeader: dragKind = dkPendingCol
  of hClose: closeColumn(h.col); dragKind = dkNone
  of hEdit:
    if st.columns[h.col].kind != ckBookmarks:
      openPrompt(pkFilter, "Filter for \"" & st.columns[h.col].title & "\" (empty = none)", st.columns[h.col].filterQuery, h.col)
    dragKind = dkNone
  of hLink: cycleLink(h.col); dragKind = dkNone
  of hResize:
    dragKind = dkResize
    resizeStartW = st.columns[h.col].width
  of hRow: dragKind = dkPendingArt
  of hStar:
    toggleBookmark(st.views[st.columns[h.col].id].items[h.row])
    dragKind = dkNone
  of hHScroll: dragKind = dkHScroll
  else: dragKind = dkNone
  if dragKind == dkHScroll:
    st.targetScrollX = clamp((x - gap) / (winW - 2 * gap) * canvasWidth() - winW / 2, 0, maxScroll())
  needsRender = true

proc onMouseMove(x, y: float32) =
  mouseX = x; mouseY = y; mouseIn = true
  let dist = max(abs(x - pressX), abs(y - pressY))
  case dragKind
  of dkPendingCol:
    if dist > 5:
      dragKind = dkColumn
      dragCol = pressHit.col
      dragOffsetX = pressX - colScreenX(dragCol)
      dropIdx = dragCol
  of dkPendingArt:
    if dist > 6:
      dragKind = dkArticle
      dragArticle = st.views[st.columns[pressHit.col].id].items[pressHit.row]
  of dkArticle:
    dragOver = -1
    for i in 0 ..< st.columns.len:
      let cx = colScreenX(i)
      if x >= cx and x < cx + st.columns[i].width and y >= toolbarH:
        if i != pressHit.col: dragOver = i
        break
  of dkResize:
    let w = clamp(resizeStartW + (x - pressX), minColW, maxColW)
    st.columns[pressHit.col].width = w
    st.targetScrollX = clamp(st.targetScrollX, 0, maxScroll())
  of dkHScroll:
    st.targetScrollX = clamp((x - gap) / (winW - 2 * gap) * canvasWidth() - winW / 2, 0, maxScroll())
  else: discard
  needsRender = true

proc onMouseUp(x, y: float32) =
  if GetCapture() == hwnd: ReleaseCapture()
  case dragKind
  of dkPendingArt:
    let items = st.views[st.columns[pressHit.col].id].items
    if pressHit.row < items.len:
      selectArticle(pressHit.col, items[pressHit.row])
      if (GetKeyState(VK_CONTROL) and 0x8000) != 0: openUrl(st.articles[items[pressHit.row]].url)
  of dkColumn:
    let order = computeOrder()
    var cols: seq[ColumnConfig]
    for i in order: cols.add st.columns[i]
    let moved = st.columns[dragCol].id
    st.views[moved].animX = mouseX - dragOffsetX + st.canvasScrollX
    st.columns = cols
    dragCol = -1
    saveConfig(st)
  of dkArticle:
    if dragOver >= 0 and dragArticle.len > 0: dropArticle(dragArticle, dragOver)
    dragOver = -1
    dragArticle = ""
  of dkResize: saveConfig(st)
  else: discard
  dragKind = dkNone
  needsRender = true

proc onWheel(delta: int, horizontal: bool) =
  if horizontal or hover.col < 0 or hover.kind == hToolbar:
    st.targetScrollX = clamp(st.targetScrollX - float32(delta) / 120 * 140, 0, maxScroll())
  else:
    let i = hover.col
    if i < 0 or i >= st.columns.len: return
    let v = addr st.views[st.columns[i].id]
    v.targetY = clamp(v.targetY - float32(delta) / 120 * 96, 0, maxY(i))
  needsRender = true

proc onChar(ch: uint16) =
  if promptKind == pkNone: return
  case ch
  of 13: commitPrompt()
  of 27:
    promptKind = pkNone
    needsRender = true
  of 8:
    if promptText.len > 0:
      var i = promptText.len - 1
      while i > 0 and (ord(promptText[i]) and 0xC0) == 0x80: dec i
      promptText.setLen i
  of 22: promptText &= pasteClipboard()
  else:
    if ch < 32: return
    var cp = int(ch)
    if ch in 0xD800'u16 .. 0xDBFF'u16:
      pendingHigh = ch
      return
    if ch in 0xDC00'u16 .. 0xDFFF'u16:
      cp = 0x10000 + ((int(pendingHigh) - 0xD800) shl 10) + (int(ch) - 0xDC00)
      pendingHigh = 0
    if promptText.len < 400: promptText &= Rune(cp).toUTF8
  needsRender = true

proc onKey(vk: int) =
  if promptKind != pkNone: return
  case vk
  of VK_F5: refreshAll()
  of VK_DOWN: moveSelection(1)
  of VK_UP: moveSelection(-1)
  of VK_RIGHT: st.targetScrollX = clamp(st.targetScrollX + 200, 0, maxScroll())
  of VK_LEFT: st.targetScrollX = clamp(st.targetScrollX - 200, 0, maxScroll())
  of VK_HOME: st.targetScrollX = 0
  of VK_END: st.targetScrollX = maxScroll()
  of VK_RETURN:
    if st.selectedArticleId in st.articles: openUrl(st.articles[st.selectedArticleId].url)
  of VK_DELETE: discard
  else: return
  needsRender = true

proc wndProc(h: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_SIZE:
    if rt != nil and wp != SIZE_MINIMIZED:
      rt.resize(uint32(max(1, loword(lp))), uint32(max(1, hiword(lp))))
      winW = float32(loword(lp)) / scale
      winH = float32(hiword(lp)) / scale
      st.targetScrollX = clamp(st.targetScrollX, 0, maxScroll())
      st.canvasScrollX = clamp(st.canvasScrollX, 0, maxScroll())
      for i, c in st.columns:
        st.views[c.id].dirty = true
      needsRender = true
    return 0
  of WM_DPICHANGED:
    scale = float32(loword(wp)) / 96
    if rt != nil: rt.setDpi(96 * scale)
    let r = cast[ptr RECT](lp)
    SetWindowPos(h, 0, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER or SWP_NOACTIVATE)
    needsRender = true
    return 0
  of WM_PAINT:
    var ps: PAINTSTRUCT
    discard BeginPaint(h, addr ps)
    render()
    discard EndPaint(h, addr ps)
    return 0
  of WM_ERASEBKGND: return 1
  of WM_GETMINMAXINFO:
    let mm = cast[ptr MINMAXINFO](lp)
    mm.ptMinTrackSize.x = int32(640 * scale)
    mm.ptMinTrackSize.y = int32(420 * scale)
    return 0
  of WM_MOUSEMOVE:
    if not mouseIn:
      var tme = TTRACKMOUSEEVENT(cbSize: DWORD(sizeof(TTRACKMOUSEEVENT)), dwFlags: TME_LEAVE, hwndTrack: h)
      TrackMouseEvent(addr tme)
    onMouseMove(float32(loword(lp)) / scale, float32(hiword(lp)) / scale)
    return 0
  of WM_MOUSELEAVE:
    mouseIn = false
    hover = Hit(col: -1)
    needsRender = true
    return 0
  of WM_LBUTTONDOWN:
    onMouseDown(float32(loword(lp)) / scale, float32(hiword(lp)) / scale)
    return 0
  of WM_LBUTTONDBLCLK:
    let x = float32(loword(lp)) / scale
    let y = float32(hiword(lp)) / scale
    let ht = hitTest(x, y)
    if ht.kind == hRow:
      let id = st.views[st.columns[ht.col].id].items[ht.row]
      selectArticle(ht.col, id)
      openUrl(st.articles[id].url)
    return 0
  of WM_LBUTTONUP:
    onMouseUp(float32(loword(lp)) / scale, float32(hiword(lp)) / scale)
    return 0
  of WM_MOUSEWHEEL:
    onWheel(hiword(wp), (loword(wp) and MK_SHIFT) != 0)
    return 0
  of WM_MOUSEHWHEEL:
    onWheel(-hiword(wp), true)
    return 0
  of WM_CHAR:
    onChar(uint16(wp and 0xFFFF))
    return 0
  of WM_KEYDOWN:
    onKey(int(wp))
    return 0
  of WM_SETCURSOR:
    if loword(lp) == HTCLIENT:
      let id =
        case hover.kind
        of hRow, hStar, hToolbar, hClose, hEdit, hLink, hHeader: IDC_HAND
        of hResize: IDC_SIZEWE
        else: IDC_ARROW
      SetCursor(LoadCursorW(0, id))
      return 1
  of WM_TIMER:
    if wp == timerStatus:
      discard KillTimer(h, timerStatus)
      statusMsg = ""
      needsRender = true
    elif wp == timerRefresh: refreshAll()
    return 0
  of WM_FEED_DONE:
    ingest(cast[ptr Job](lp))
    return 0
  of WM_LOAD_DATA:
    loadData()
    return 0
  of WM_FEEDLINK:
    onFeedLink()
    return 0
  of WM_DESTROY:
    stopLink()   # the thread only; the daemon keeps serving NewsRiver
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(h, msg, wp, lp)

# ---- startup -----------------------------------------------------------------------------------
proc defaultConfig() =
  st.feeds = @[
    FeedCfg(url: "https://www.heise.de/rss/heise-atom.xml", name: "heise online", category: "tech"),
    FeedCfg(url: "https://www.tagesschau.de/index~rss2.xml", name: "tagesschau", category: "news"),
    FeedCfg(url: "https://hnrss.org/frontpage", name: "Hacker News", category: "tech"),
    FeedCfg(url: "https://feeds.bbci.co.uk/news/rss.xml", name: "BBC News", category: "news"),
    FeedCfg(url: "https://feeds.arstechnica.com/arstechnica/index", name: "Ars Technica", category: "tech"),
    FeedCfg(url: "https://www.hna.de/kassel/rssfeed.rdf", name: "HNA Kassel", category: "lokal"),
    FeedCfg(url: "https://www.handelsblatt.com/contentexport/feed/finanzen", name: "Handelsblatt", category: "boerse")]
  proc col(id, title: string, kind: ColumnKind, q = "", src: seq[string] = @[], parent = "",
           sort = smTime): ColumnConfig =
    ColumnConfig(id: id, title: title, kind: kind, width: 340, sources: src, filterQuery: q,
                 minImportanceScore: 1, parentColumnId: parent, sortMode: sort)
  st.columns = @[
    col("c1", "Top Headlines", ckFeedGroup, sort = smScore),
    col("c2", "Other Perspectives", ckFeedGroup, parent = "c1"),
    col("c3", "Multi-source stories", ckClusterStream, sort = smScore),
    col("c4", "KI & Open Source", ckSmartSearch, "ki | ai | llm | \"open source\" | openai | anthropic | linux", sort = smScore),
    col("c5", "Lokales Kassel", ckFeedGroup, src = @["https://www.hna.de/kassel/rssfeed.rdf"]),
    col("c6", "Börsenberichte", ckSmartSearch, "börse | dax | aktie | zinsen | ezb | \"stock market\""),
    col("c7", "Tech", ckFeedGroup, src = @["#tech"]),
    col("c8", "Read Later", ckBookmarks)]

proc stage(name: string) =
  if getEnv("NEWSRIVER_TRACE").len > 0:
    let f = open(getTempDir() / "newsriver-trace.txt", fmAppend)
    f.writeLine name & ": " & $((getMonoTime() - startTick).inMilliseconds) & " ms"
    f.close()

var dwThread: Thread[void]

proc dwInit() {.thread.} =
  ## DirectWrite's first factory creation enumerates system fonts (~100 ms); do it while the
  ## main thread creates the window and the Direct2D target. Only raw COM pointers are shared.
  {.cast(gcsafe).}:
    dwF = createDWriteFactory()
    if dwF == nil: return
    fTitle = dwF.createTextFormat("Segoe UI", 14, weightSemiBold, alignLeading)
    fTitleRead = dwF.createTextFormat("Segoe UI", 14, weightRegular, alignLeading)
    fBody = dwF.createTextFormat("Segoe UI", 12, weightRegular, alignLeading)
    fMeta = dwF.createTextFormat("Segoe UI", 11.5, weightRegular, alignLeading, wrap = false)
    fMetaR = dwF.createTextFormat("Segoe UI", 11.5, weightRegular, alignTrailing, wrap = false)
    fHead = dwF.createTextFormat("Segoe UI", 15, weightSemiBold, alignLeading, wrap = false)
    fBrand = dwF.createTextFormat("Segoe UI", 17, weightBold, alignLeading, wrap = false)
    fIcon = dwF.createTextFormat("Segoe UI Symbol", 14, weightRegular, alignCenter, wrap = false)
    fCenter = dwF.createTextFormat("Segoe UI", 13, weightRegular, alignCenter)
    fPill = dwF.createTextFormat("Segoe UI", 10.5, weightRegular, alignCenter, wrap = false)

proc loadData() =
  ## Runs right after the first frame so the window is on screen before any heavy lifting.
  openDb()
  stage("db opened")
  loadArticles(keepArticles, st.articles)
  stage("db loaded")
  nowTs = getTime().toUnix
  recluster(st, nowTs)
  stage("clustered")
  dataLoaded = true
  markAllDirty()
  trimMemory()
  if "--nofetch" notin commandLineParams():
    # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own fetching
    # when there is no daemon
    startLink(LinkConfig(appId: DaemonAppId, workDir: dataDir(), intervalMinutes: refreshMs div 60000, maxAgeDays: 0,
                         setting: (if feedDaemonNever(): dsNever else: dsAuto), feeds: toEntries(st.feeds),
                         hwnd: int(hwnd), msg: WM_FEEDLINK))

proc main() =
  stage("main entered")
  createThread(dwThread, dwInit)
  discard SetProcessDpiAwarenessContext(cast[HANDLE](-4))   # per-monitor v2
  scale = float32(GetDpiForSystem()) / 96

  if not loadConfig(st): defaultConfig()
  ensureViews()

  var ver: OSVERSIONINFOW
  ver.dwOSVersionInfoSize = DWORD(sizeof(ver))
  discard RtlGetVersion(addr ver)
  mica = ver.dwBuildNumber >= 22621     # DWMWA_SYSTEMBACKDROP_TYPE exists from Win11 22H2

  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(wc))
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.lpszClassName = L"NewsRiverWnd"
  RegisterClassExW(addr wc)
  hwnd = CreateWindowExW(0, L"NewsRiverWnd", L"NewsRiver", WS_OVERLAPPEDWINDOW,
    CW_USEDEFAULT, CW_USEDEFAULT, int32(1500 * scale), int32(900 * scale), 0, 0, wc.hInstance, nil)

  var dark: DWORD = 1
  discard DwmSetWindowAttribute(hwnd, 20, addr dark, 4)          # immersive dark title bar
  if mica:
    var backdrop: DWORD = 2                                       # DWMSBT_MAINWINDOW (Mica)
    discard DwmSetWindowAttribute(hwnd, 38, addr backdrop, 4)
    var m = [-1'i32, -1, -1, -1]
    discard DwmExtendFrameIntoClientArea(hwnd, addr m)
  stage("window created")

  d2dF = createD2DFactory()
  let targetOk = d2dF != nil and createTarget()
  stage("d2d target ready")
  joinThread(dwThread)
  stage("dwrite ready")
  if not targetOk or dwF == nil or fHead == nil:
    MessageBoxW(0, L"Direct2D / DirectWrite could not be initialised.", L"NewsRiver", MB_ICONERROR)
    return

  for i, c in st.columns: st.views[c.id].animX = float32(i) * (c.width + gap) + gap
  ShowWindow(hwnd, SW_SHOW)
  UpdateWindow(hwnd)                 # first frame (empty columns, "Loading...")
  startWorkers(hwnd)
  discard SetTimer(hwnd, timerRefresh, refreshMs, nil)
  PostMessageW(hwnd, WM_LOAD_DATA, 0, 0)

  var msg: MSG
  while true:
    if needsRender or animating:
      while PeekMessageW(addr msg, 0, 0, 0, PM_REMOVE) != 0:
        if msg.message == WM_QUIT: return
        TranslateMessage(addr msg)
        DispatchMessageW(addr msg)
      let t = getMonoTime().ticks
      let dt = if lastTick == 0: 1 / 60'f32 else: min(0.05'f32, float32(t - lastTick) / 1e9'f32)
      lastTick = t
      nowTs = getTime().toUnix
      animating = stepAnim(dt)
      render()      # EndDraw presents on vsync, which paces the animation loop
      if not animating: lastTick = 0
    else:
      if GetMessageW(addr msg, 0, 0, 0) <= 0: return
      TranslateMessage(addr msg)
      DispatchMessageW(addr msg)
      if needsRender: lastTick = 0    # handlers flag work; stepAnim decides if it is an animation

main()
