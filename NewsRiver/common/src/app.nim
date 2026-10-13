## NewsRiver - horizontal multi-column RSS/Atom stream: the platform-neutral application.
## State, config/cache, layout, input handling and all drawing live here. A platform (Windows/ or Linux/) provides the
## modules `gfx` (drawing primitives, fonts) and `platform` (data dir, UI-thread messages, timers, URLs) and calls the
## `app*` entry points from its window code. GetMessage/GTK-main-loop driven: it renders only when `needsRender` or
## `animating` is set (0% CPU when idle).
import std/[tables, strutils, times, math, monotimes, unicode, os, algorithm]
import feedlink
from feedbackend import FeedMode, DaemonSetting, fmBuiltin, fmDaemon, dsAuto, dsNever
import types, engine, feeds, fetchpool, store, daemonfeed, uitypes, gfx, platform

const
  toolbarH = 46'f32
  headerH = 44'f32
  rowH = 132'f32
  gap = 12'f32
  minColW = 280'f32
  maxColW = 480'f32
  keepArticles = 10_000
  refreshMs = 10 * 60 * 1000
  toolbarLabels = ["+ Feed", "+ Topic", "+ Clusters", "↻ Refresh"]
  toolbarWidths = [72'f32, 80, 96, 96]

var
  cBg, cPanel, cPanelMica, cCard, cCardHover, cCardSel, cText, cDim, cFaint, cAccent, cAccentSoft, cStar, cBar,
    cHoverBtn, cBtn, cBtnHover, cPrompt, cInput, cGhost: Color

proc setDark*(dark: bool) =
  ## The palette follows the desktop's colour scheme (Windows: always dark).
  if dark:
    cBg = rgb(0x14161B); cPanel = rgb(0x1B1E25); cPanelMica = rgb(0x1E2128, 0.55)
    cCard = rgb(0x242831); cCardHover = rgb(0x2C313C); cCardSel = rgb(0x2B3A58)
    cText = rgb(0xEEF0F5); cDim = rgb(0x9BA4B5); cFaint = rgb(0x687083)
    cAccent = rgb(0x6EA8FE); cAccentSoft = rgb(0x6EA8FE, 0.16); cStar = rgb(0xFFC83D)
    cBar = rgb(0x0B0C10, 0.5); cHoverBtn = rgb(0xFFFFFF, 0.10)
    cBtn = rgb(0xFFFFFF, 0.07); cBtnHover = rgb(0xFFFFFF, 0.14)
    cPrompt = rgb(0x232731); cInput = rgb(0x14161B); cGhost = rgb(0x2B3A58, 0.94)
  else:
    cBg = rgb(0xF0F2F6); cPanel = rgb(0xE4E8EF); cPanelMica = rgb(0xE4E8EF, 0.55)
    cCard = rgb(0xFFFFFF); cCardHover = rgb(0xF3F6FB); cCardSel = rgb(0xDCE8FF)
    cText = rgb(0x1A1D24); cDim = rgb(0x535B6B); cFaint = rgb(0x7B8497)
    cAccent = rgb(0x2F6FE0); cAccentSoft = rgb(0x2F6FE0, 0.14); cStar = rgb(0xE0A100)
    cBar = rgb(0x000000, 0.35); cHoverBtn = rgb(0x000000, 0.08)
    cBtn = rgb(0x000000, 0.06); cBtnHover = rgb(0x000000, 0.12)
    cPrompt = rgb(0xFFFFFF); cInput = rgb(0xF0F2F6); cGhost = rgb(0xDCE8FF, 0.96)

setDark(true)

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
  mica* = false              ## translucent column panels (Windows 11 Mica backdrop)
  needsRender* = true
  animating* = false
  lastTick: int64
  nowTs: int64
  frames = 0
  drawnCols, drawnRows: int
  startTick = getMonoTime()
  winW, winH: float32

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

  statusMsg: string
  feedStatus = ""            ## which way fetches, from the feedlink thread
  daemonRowid = 0'i64        ## last feeds.db row taken over
  pending = 0
  dataLoaded = false
  inflight: seq[bool]

# ---- small helpers -----------------------------------------------------------------------------
proc inRect(x, y, rx, ry, rw, rh: float32): bool = x >= rx and x < rx + rw and y >= ry and y < ry + rh
proc bodyTop(): float32 = toolbarH + headerH
proc bodyH(): float32 = winH - gap - bodyTop()

proc setStatus(msg: string) =
  statusMsg = msg
  setTimer(TimerStatus, 4000)
  needsRender = true

proc ago(ts: int64): string =
  let d = nowTs - ts
  if d < 60: "now"
  elif d < 3600: $(d div 60) & "m"
  elif d < 86400: $(d div 3600) & "h"
  else: $(d div 86400) & "d"


proc scoreColor(s: int8): Color =
  if s >= 8: rgb(0xF0576A)
  elif s >= 6: rgb(0xF5A524)
  elif s >= 4: rgb(0x4C8DFF)
  else: rgb(0x586073)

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
proc ingest(job: ptr Job) =
  let idx = job.feedIdx
  if idx < inflight.len: inflight[idx] = false
  dec pending
  var added = 0
  if job.status == 200 and job.bodyLen > 0 and idx < st.feeds.len:
    let parsed = parseFeed(bodyString(job), nowTs)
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
    if ev.newData or (daemonReadsDb and ev.modeChanged and ev.mode == fmDaemon):
      let rows = daemonRows(ev, daemonRowid)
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
  drawText(label, fnPill, rect(x, y + 1, w, 14), cAccent)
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
  drawText(meta, fnMeta, rect(x0, ct + 8, tw - 96, 16), cDim)
  drawText($a.importanceScore & " · " & ago(a.publishedAt), fnMetaR, rect(cl + cw - 130, ct + 8, 98, 16), cFaint)
  drawText(if a.bookmarked: "★" else: "☆", fnIcon, rect(cl + cw - 30, ct + 5, 24, 22),
    if a.bookmarked: cStar elif hovStar: cText else: cFaint)
  drawText(a.title, if a.readStatus: fnTitleRead else: fnTitle, rect(x0, ct + 28, tw, 40),
    if a.readStatus: cDim else: cText)
  drawText(a.teaser, fnBody, rect(x0, ct + 70, tw, 32), cFaint)
  if a.sources.len > 0:
    var px = x0
    for k in 0 ..< min(3, a.sources.len):
      if px + float32(a.sources[k].len) * 5.6 + 14 > cl + cw - 30: break
      px += drawPill(px, ct + 104, a.sources[k])
    if a.sources.len > 3: drawText("+" & $(a.sources.len - 3), fnPill, rect(px, ct + 105, 30, 14), cFaint)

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
  drawText(col.title, fnHead, rect(cx + 14, top + 5, w - 110, 22), cText)
  var sub = kindLabel(col) & " · " & $v.items.len
  if col.parentColumnId.len > 0:
    let pi = st.columnIndex(col.parentColumnId)
    if pi >= 0: sub &= " · ↳ " & st.columns[pi].title
  elif col.filterQuery.len > 0: sub &= " · " & col.filterQuery
  drawText(sub, fnMeta, rect(cx + 14, top + 25, w - 110, 16), cFaint)
  const icons = ["✕", "✎", "↳"]
  for k in 0 ..< 3:
    let on = hover.col == i and ((k == 0 and hover.kind == hClose) or (k == 1 and hover.kind == hEdit) or (k == 2 and hover.kind == hLink))
    if on: fill(rect(btnX(cx, w, k), top + 9, 26, 26), 6, cHoverBtn)
    drawText(icons[k], fnIcon, rect(btnX(cx, w, k), top + 11, 26, 22),
      if k == 2 and col.parentColumnId.len > 0: cAccent elif on: cText else: cDim)
  # body (vertical virtualization: only rows intersecting the viewport are drawn)
  let bt = bodyTop()
  let bh = bodyH()
  pushClip(rect(cx, bt, w, bh))
  if v.items.len == 0:
    let msg =
      if col.parentColumnId.len > 0: "Select a story in the linked column to see related coverage."
      elif col.kind == ckBookmarks: "Drag stories here or click ☆ to read later."
      elif pending > 0 or not dataLoaded: "Loading…"
      else: "No matching articles."
    drawText(msg, fnCenter, rect(cx + 24, bt + 40, w - 48, 60), cFaint)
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
  popClip()

proc drawToolbar() =
  drawText("NewsRiver", fnBrand, rect(16, 9, 130, 28), cText)
  for k in 0 ..< toolbarLabels.len:
    let on = hover.kind == hToolbar and hover.col == k
    fill(rect(toolbarX(k), 8, toolbarWidths[k], 30), 7, if on: cBtnHover else: cBtn)
    drawText(toolbarLabels[k], fnIcon, rect(toolbarX(k), 12, toolbarWidths[k], 22), cText)
  let msg = if statusMsg.len > 0: statusMsg
    else: $st.articles.len & " articles · " & $drawnCols & "/" & $st.columns.len & " columns · " & $drawnRows & " rows drawn" &
          (if feedStatus.len > 0: " · " & feedStatus else: "")
  drawText(msg, fnMetaR, rect(winW - 520, 14, 504, 18), cFaint)

proc drawPrompt() =
  fill(rect(0, 0, winW, winH), 0, rgb(0x000000, 0.5))
  let bw = min(640'f32, winW - 40)
  let bx = (winW - bw) / 2
  let by = winH / 3
  fill(rect(bx, by, bw, 110), 12, cPrompt)
  stroke(rect(bx + 0.5, by + 0.5, bw - 1, 109), 12, 1, cAccent)
  drawText(promptLabel, fnMeta, rect(bx + 20, by + 14, bw - 40, 18), cDim)
  fill(rect(bx + 20, by + 40, bw - 40, 34), 7, cInput)
  drawText(promptText & "▏", fnHead, rect(bx + 30, by + 46, bw - 60, 24), cText)
  drawText("Enter = OK   ·   Esc = cancel   ·   Ctrl+V = paste", fnMeta, rect(bx + 20, by + 82, bw - 40, 16), cFaint)

proc stage(name: string)
proc loadData()

proc render() =
  nowTs = getTime().toUnix
  rebuildDirty()
  if mouseIn and dragKind in {dkNone, dkPendingCol, dkPendingArt}: hover = hitTest(mouseX, mouseY)
  drawnCols = 0
  drawnRows = 0
  if not beginFrame(if mica: rgb(0, 0) else: cBg): return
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
    fill(rect(gx, gy, 260, 48), 8, cGhost)
    stroke(rect(gx + 0.5, gy + 0.5, 259, 47), 8, 1, cAccent)
    drawText(st.articles[dragArticle].title, fnBody, rect(gx + 10, gy + 6, 240, 36), cText)
  if promptKind != pkNone: drawPrompt()
  needsRender = not endFrame()   # false: the target was lost, draw again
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
proc appMouseDown*(x, y: float32) =
  if promptKind != pkNone: return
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

proc appMouseMove*(x, y: float32) =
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

proc appMouseUp*(x, y: float32, ctrl: bool) =
  case dragKind
  of dkPendingArt:
    let items = st.views[st.columns[pressHit.col].id].items
    if pressHit.row < items.len:
      selectArticle(pressHit.col, items[pressHit.row])
      if ctrl: openUrl(st.articles[items[pressHit.row]].url)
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

proc appWheel*(delta: int, horizontal: bool) =
  if horizontal or hover.col < 0 or hover.kind == hToolbar:
    st.targetScrollX = clamp(st.targetScrollX - float32(delta) / 120 * 140, 0, maxScroll())
  else:
    let i = hover.col
    if i < 0 or i >= st.columns.len: return
    let v = addr st.views[st.columns[i].id]
    v.targetY = clamp(v.targetY - float32(delta) / 120 * 96, 0, maxY(i))
  needsRender = true

proc appMouseLeave*() =
  mouseIn = false
  hover = Hit(col: -1)
  needsRender = true

proc appDoubleClick*(x, y: float32) =
  let ht = hitTest(x, y)
  if ht.kind == hRow:
    let id = st.views[st.columns[ht.col].id].items[ht.row]
    selectArticle(ht.col, id)
    openUrl(st.articles[id].url)

proc appCursor*(): CursorKind =
  case hover.kind
  of hRow, hStar, hToolbar, hClose, hEdit, hLink, hHeader: cuHand
  of hResize: cuResize
  else: cuArrow

proc appSetDark*(dark: bool) =
  ## The desktop switched between its light and dark scheme.
  setDark(dark)
  needsRender = true

proc appPromptOpen*(): bool = promptKind != pkNone

proc appPaste*(text: string) =
  if promptKind == pkNone: return
  let line = text.splitLines[0].strip
  if promptText.len + line.len <= 400: promptText &= line
  needsRender = true

proc appChar*(cp: int) =
  ## A typed character (code point) or 13 = Enter, 27 = Escape, 8 = Backspace; only the prompt takes text.
  if promptKind == pkNone: return
  case cp
  of 13: commitPrompt()
  of 27:
    promptKind = pkNone
    needsRender = true
  of 8:
    if promptText.len > 0:
      var i = promptText.len - 1
      while i > 0 and (ord(promptText[i]) and 0xC0) == 0x80: dec i
      promptText.setLen i
  else:
    if cp < 32: return
    if promptText.len < 400: promptText &= Rune(cp).toUTF8
  needsRender = true

proc appKey*(k: Key) =
  if promptKind != pkNone: return
  case k
  of kF5: refreshAll()
  of kDown: moveSelection(1)
  of kUp: moveSelection(-1)
  of kRight: st.targetScrollX = clamp(st.targetScrollX + 200, 0, maxScroll())
  of kLeft: st.targetScrollX = clamp(st.targetScrollX - 200, 0, maxScroll())
  of kHome: st.targetScrollX = 0
  of kEnd: st.targetScrollX = maxScroll()
  of kEnter:
    if st.selectedArticleId in st.articles: openUrl(st.articles[st.selectedArticleId].url)
  of kNone: return
  needsRender = true

proc appResize*(w, h: float32) =
  ## The drawing area's size in logical pixels.
  winW = w
  winH = h
  st.targetScrollX = clamp(st.targetScrollX, 0, maxScroll())
  st.canvasScrollX = clamp(st.canvasScrollX, 0, maxScroll())
  for c in st.columns: st.views[c.id].dirty = true
  needsRender = true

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
    var cfg = LinkConfig(appId: DaemonAppId, workDir: dataDir(), intervalMinutes: refreshMs div 60000, maxAgeDays: 0,
                         setting: (if feedDaemonNever(): dsNever else: dsAuto), feeds: toEntries(st.feeds))
    linkTarget(cfg)
    startLink(cfg)

proc appInit*() =
  ## Before the window exists: configuration and column positions.
  stage("main entered")
  if not loadConfig(st): defaultConfig()
  ensureViews()
  for i, c in st.columns: st.views[c.id].animX = float32(i) * (c.width + gap) + gap

proc appShown*() =
  ## After the first frame is on screen: fetch workers, the refresh timer, the deferred data load.
  startWorkers()
  setTimer(TimerRefresh, refreshMs)
  postUi(umLoadData)

proc appUiMsg*(m: UiMsg) =
  case m
  of umFeedDone:
    while true:
      let job = pollDone()
      if job == nil: break
      ingest(job)
  of umLoadData: loadData()
  of umFeedLink: onFeedLink()

proc appTimer*(id: int) =
  if id == TimerStatus:
    killTimer(TimerStatus)
    statusMsg = ""
    needsRender = true
  elif id == TimerRefresh: refreshAll()

proc appShutdown*() =
  stopLink()   # the thread only; the daemon keeps serving NewsRiver

proc appAnimate*() =
  ## One animation step: advances by the time since the previous one (call before `appRender` while `animating`
  ## or `needsRender`).
  let t = getMonoTime().ticks
  let dt = if lastTick == 0: 1 / 60'f32 else: min(0.05'f32, float32(t - lastTick) / 1e9'f32)
  lastTick = t
  nowTs = getTime().toUnix
  animating = stepAnim(dt)
  if not animating: lastTick = 0

proc appRender*() = render()

proc appEventDone*() =
  ## Call after each input event: handlers flag work, stepAnim decides if it is an animation.
  if needsRender: lastTick = 0
