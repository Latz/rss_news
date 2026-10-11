## The IDE-style workspace: layout, painting and input handling.
## Platform independent: it only talks to `Gfx` and receives plain events.
import std/[tables, sets, algorithm, strutils, times, unicode]
import ../platform/gfx, ../model/types, theme

const
  VK_BACK* = 0x08
  VK_TAB* = 0x09
  VK_RETURN* = 0x0D
  VK_ESCAPE* = 0x1B
  VK_PRIOR* = 0x21
  VK_NEXT* = 0x22
  VK_END* = 0x23
  VK_HOME* = 0x24
  VK_LEFT* = 0x25
  VK_UP* = 0x26
  VK_RIGHT* = 0x27
  VK_DOWN* = 0x28
  VK_OEM3* = 0xC0   # ` key
  VK_F5* = 0x74

type
  Rect = object
    x, y, w, h: float32

  LogLevel* = enum llInfo, llOk, llWarn, llErr
  LogLine = object
    ts: string
    level: LogLevel
    msg: string

  TreeRow = object
    depth: int
    folder: bool
    expanded: bool
    label: string
    key: string        ## "folder:<path>" or "feed:<url>"
    kind: string
    unread: int

  LineKind = enum lkText, lkHead, lkFence, lkCode, lkDiffAdd, lkDiffDel, lkQuote, lkFront, lkRule
  WrapRow = object
    line, start, stop: int

  TabView = object
    lines: seq[seq[Rune]]
    kinds: seq[LineKind]
    rows: seq[WrapRow]
    wrapCols: int
    scroll: float32

  Drag = enum dragNone, dragSide, dragList, dragPanel

  Layout = object
    sidebar, list, tabbar, editor, panel, status: Rect
    gutter: float32

  Workspace* = object
    st*: DevFeedState
    themeIdx*: int
    scale*: float32
    w*, h*: float32
    sideOpen*: bool
    listHdip*: float32
    treeRows: seq[TreeRow]
    expanded: HashSet[string]
    sideSel, listSel: int
    sideScroll, listScroll, panelScroll: float32
    curKey: string
    curIds: seq[string]
    tabs: Table[string, TabView]
    logs: seq[LogLine]
    stickLog: bool
    drag: Drag
    mx, my: float32
    unreadOnly*: bool
    wantRefresh*: bool
    pendingFetches*: int
    feedStatus*: string        ## which way fetches (feeddaemon or own), from the feedlink thread
    contentProvider*: proc(id: string): string {.nimcall.}
    onRead*: proc(id: string, read: bool) {.nimcall.}
    onBookmark*: proc(id: string, on: bool) {.nimcall.}

# ------------------------------------------------------------------ utils ---

proc f(i: int): float32 {.inline.} = float32(i)

proc contains(r: Rect, x, y: float32): bool =
  x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h

proc theme(ws: Workspace): lent Theme = themes[ws.themeIdx]

proc logLine*(ws: var Workspace, level: LogLevel, msg: string) =
  ws.logs.add LogLine(ts: now().format("HH:mm:ss"), level: level, msg: msg)
  if ws.logs.len > 2000: ws.logs = ws.logs[500 .. ^1]
  if ws.stickLog: ws.panelScroll = 1e9

proc slug(title: string): string =
  var lastDash = true
  for c in title.toLowerAscii:
    if c in {'a'..'z', '0'..'9'}:
      result.add c; lastDash = false
    elif not lastDash:
      result.add '-'; lastDash = true
    if result.len >= 26: break
  result = result.strip(chars = {'-'})
  if result.len == 0: result = "untitled"
  result &= ".md"

proc trunc(s: string, n: int): string =
  ## Rune-aware truncation with an ellipsis.
  if s.runeLen <= n: return s
  s.runeSubStr(0, n - 1) & "\xE2\x80\xA6"

proc ageStr(ts: int64): string =
  let d = getTime().toUnix() - ts
  if d < 60: "now"
  elif d < 3600: $(d div 60) & "m"
  elif d < 86400: $(d div 3600) & "h"
  else: $(d div 86400) & "d"

# --------------------------------------------------------- tree & article ---

proc feedsOf(fo: FeedFolder, acc: var seq[string]) =
  for u in fo.feedUrls: acc.add u
  for s in fo.subfolders: feedsOf(s, acc)

proc unreadFor(ws: Workspace, urls: seq[string]): int =
  let set = urls.toHashSet
  for _, a in ws.st.articles:
    if not a.readStatus and a.feedUrl in set: inc result

proc rebuildList*(ws: var Workspace) =
  var urls: seq[string]
  proc collect(fo: FeedFolder, path: string, want: string, acc: var seq[string]) =
    let p = if path.len == 0: fo.name else: path & "/" & fo.name
    if "folder:" & p == want: feedsOf(fo, acc)
    for s in fo.subfolders: collect(s, p, want, acc)
  if ws.curKey.startsWith("feed:"): urls = @[ws.curKey[5 .. ^1]]
  elif ws.curKey.startsWith("folder:"): collect(ws.st.config.rootFolder, "", ws.curKey, urls)
  else: feedsOf(ws.st.config.rootFolder, urls)
  let set = urls.toHashSet
  var found: seq[(int64, string)]
  for id, a in ws.st.articles:
    if a.feedUrl in set and (not ws.unreadOnly or not a.readStatus):
      found.add (a.publishedAt, id)
  found.sort(order = SortOrder.Descending)
  ws.curIds.setLen(0)
  for (_, id) in found: ws.curIds.add id
  ws.listSel = clamp(ws.listSel, 0, max(0, ws.curIds.high))

proc rebuildTree*(ws: var Workspace) =
  ws.treeRows.setLen(0)
  proc walk(ws: var Workspace, fo: FeedFolder, path: string, depth: int) =
    let p = if path.len == 0: fo.name else: path & "/" & fo.name
    var urls: seq[string]
    feedsOf(fo, urls)
    let open = p in ws.expanded
    ws.treeRows.add TreeRow(depth: depth, folder: true, expanded: open, label: fo.name,
                            key: "folder:" & p, unread: ws.unreadFor(urls))
    if open:
      for s in fo.subfolders: walk(ws, s, p, depth + 1)
      for u in fo.feedUrls:
        let fd = ws.st.feeds[u]
        ws.treeRows.add TreeRow(depth: depth + 1, label: fd.fileName, key: "feed:" & u,
                                kind: fd.kind, unread: ws.unreadFor(@[u]))
  walk(ws, ws.st.config.rootFolder, "", 0)

proc buildTab(a: Article, content: string): TabView =
  var text = "---\ntitle: " & a.title & "\nauthor: " & a.author & "\npublished: " &
    fromUnix(a.publishedAt).utc.format("yyyy-MM-dd'T'HH:mm'Z'") & "\nsource: " & a.publisher &
    "\nurl: " & a.url & "\nhash: " & a.id & "\n---\n\n" & content
  var inFence = false
  var diff = false
  var front = 0
  for raw in text.splitLines:
    result.lines.add raw.toRunes
    var k = lkText
    if front < 2 and (raw == "---"):
      inc front; k = lkFront
    elif front == 1: k = lkFront
    elif raw.startsWith("```"):
      if not inFence: diff = raw.contains("diff")
      inFence = not inFence
      k = lkFence
    elif inFence:
      k = if diff and raw.startsWith("+"): lkDiffAdd
          elif diff and raw.startsWith("-"): lkDiffDel
          else: lkCode
    elif raw.startsWith("#"): k = lkHead
    elif raw.startsWith(">"): k = lkQuote
    elif raw == "---" or raw == "***": k = lkRule
    result.kinds.add k


proc contentOf(ws: Workspace, id: string): string =
  result = ws.st.articles[id].contentMarkdown
  if result.len == 0 and ws.contentProvider != nil: result = ws.contentProvider(id)

proc openArticle*(ws: var Workspace, id: string) =
  if id notin ws.st.articles: return
  if id notin ws.st.openTabs: ws.st.openTabs.add id
  if id notin ws.tabs: ws.tabs[id] = buildTab(ws.st.articles[id], ws.contentOf(id))
  ws.st.activeTabId = id
  if not ws.st.articles[id].readStatus:
    ws.st.articles[id].readStatus = true
    if ws.onRead != nil: ws.onRead(id, true)
    ws.rebuildTree()
  ws.logLine(llInfo, "open " & slug(ws.st.articles[id].title) & "  (" & id & ")")

proc restoreTabs*(ws: var Workspace) =
  ## Rebuild tab views for ids loaded from persisted state; drops vanished ids.
  var keep: seq[string]
  for id in ws.st.openTabs:
    if id in ws.st.articles:
      keep.add id
      ws.tabs[id] = buildTab(ws.st.articles[id], ws.contentOf(id))
  ws.st.openTabs = keep
  if ws.st.activeTabId notin ws.tabs:
    ws.st.activeTabId = if keep.len > 0: keep[0] else: ""

proc closeTab*(ws: var Workspace, id: string) =
  let i = ws.st.openTabs.find(id)
  if i < 0: return
  ws.st.openTabs.delete(i)
  ws.tabs.del id
  if ws.st.activeTabId == id:
    ws.st.activeTabId = if ws.st.openTabs.len == 0: "" else: ws.st.openTabs[min(i, ws.st.openTabs.high)]

proc selectKey(ws: var Workspace, key: string) =
  ws.curKey = key
  ws.listScroll = 0
  ws.listSel = 0
  ws.rebuildList()

proc cycleTheme*(ws: var Workspace, step = 1) =
  ws.themeIdx = (ws.themeIdx + step + themes.len) mod themes.len
  ws.st.config.themeName = themes[ws.themeIdx].name
  ws.logLine(llInfo, "theme: " & themes[ws.themeIdx].name)

proc initWorkspace*(ws: var Workspace, scale: float32, w, h: float32) =
  ws.scale = scale; ws.w = w; ws.h = h
  ws.sideOpen = true
  ws.st.sidebarWidth = 250
  ws.st.bottomPanelHeight = 170
  ws.st.isBottomPanelOpen = true
  ws.listHdip = 190
  ws.stickLog = true
  ws.st.config.themeName = themes[0].name
  ws.st.config.fontSize = 13
  proc expandAll(fo: FeedFolder, path: string, acc: var HashSet[string]) =
    let p = if path.len == 0: fo.name else: path & "/" & fo.name
    acc.incl p
    for s in fo.subfolders: expandAll(s, p, acc)
  expandAll(ws.st.config.rootFolder, "", ws.expanded)
  ws.rebuildTree()
  ws.rebuildList()

# ----------------------------------------------------------------- layout ---

proc lay(ws: Workspace): Layout =
  let s = ws.scale
  let statusH = 22 * s
  let bodyH = ws.h - statusH
  let sideW = if ws.sideOpen: clamp(ws.st.sidebarWidth * s, 120 * s, ws.w * 0.6) else: 0'f32
  let mainW = max(ws.w - sideW, 50)
  let panelH = if ws.st.isBottomPanelOpen: clamp(ws.st.bottomPanelHeight * s, 60 * s, max(60 * s, bodyH - 200 * s)) else: 0'f32
  let panelTop = bodyH - panelH
  let listH = clamp(ws.listHdip * s, 60 * s, max(60 * s, panelTop - 120 * s))
  let tabH = 35 * s
  result.sidebar = Rect(x: 0, y: 0, w: sideW, h: bodyH)
  result.list = Rect(x: sideW, y: 0, w: mainW, h: listH)
  result.tabbar = Rect(x: sideW, y: listH, w: mainW, h: tabH)
  result.editor = Rect(x: sideW, y: listH + tabH, w: mainW, h: max(panelTop - listH - tabH, 0))
  result.panel = Rect(x: sideW, y: panelTop, w: mainW, h: panelH)
  result.status = Rect(x: 0, y: bodyH, w: ws.w, h: statusH)

proc rowH(ws: Workspace): float32 = 22 * ws.scale

# ----------------------------------------------------------------- paint ---

proc vbar(g: var Gfx, ws: Workspace, r: Rect, content, scroll: float32) =
  if content <= r.h or r.h < 10: return
  let bw = 8 * ws.scale
  let th = max(24 * ws.scale, r.h * r.h / content)
  let ty = r.y + (r.h - th) * (scroll / (content - r.h))
  g.fillRect(r.x + r.w - bw, ty, bw, th, mix(ws.theme.c[sScroll], ws.theme.c[sBg], 0.45))

const keywords = ["proc", "func", "let", "var", "const", "type", "import", "from", "return",
  "if", "elif", "else", "for", "while", "in", "of", "when", "case", "def", "class", "fn",
  "function", "echo", "true", "false", "nil", "None", "True", "False", "pip", "install", "sudo"]

proc isIdent(r: Rune): bool = r == Rune('_') or (int(r) < 128 and chr(int(r)) in {'a'..'z', 'A'..'Z', '0'..'9'})

proc drawCode(g: var Gfx, ws: Workspace, ln: seq[Rune], a, b: int, x, y: float32) =
  let t = ws.theme
  var i = a
  while i < b:
    let c = ln[i]
    var j = i + 1
    var col = t.c[sFg]
    if c == Rune('#') or (c == Rune('/') and i + 1 < b and ln[i + 1] == Rune('/')):
      j = b; col = t.c[sDim]
    elif c == Rune('"') or c == Rune('\''):
      while j < b and ln[j] != c: inc j
      j = min(j + 1, b); col = t.c[sString]
    elif int(c) < 128 and chr(int(c)) in {'0'..'9'}:
      while j < b and int(ln[j]) < 128 and chr(int(ln[j])) in {'0'..'9', '.'}: inc j
      col = t.c[sNumber]
    elif isIdent(c):
      while j < b and isIdent(ln[j]): inc j
      let w = $ln[i ..< j]
      if w in keywords: col = t.c[sKeyword]
      elif j < b and ln[j] == Rune('('): col = t.c[sFunc]
    g.text(fkMono, $ln[i ..< j], x + f(i - a) * g.cw, y, g.lineH, col)
    i = j

proc drawProse(g: var Gfx, ws: Workspace, ln: seq[Rune], a, b: int, x, y: float32, start: int) =
  let t = ws.theme
  # inline `code`: state is derived from backticks before `a`
  var inCode = false
  for i in 0 ..< a:
    if ln[i] == Rune('`'): inCode = not inCode
  var i = a
  while i < b:
    var j = i
    let startCode = inCode
    if ln[i] == Rune('`'):
      inCode = not inCode
      j = i + 1
      g.text(fkMono, "`", x + f(i - a) * g.cw, y, g.lineH, t.c[sDim])
      i = j
      continue
    while j < b and ln[j] != Rune('`'): inc j
    var col = if startCode: t.c[sString] else: t.c[sFg]
    let seg = $ln[i ..< j]
    if not startCode and start == 0 and i == 0 and j > 1 and (ln[0] == Rune('-') or ln[0] == Rune('*')) and ln[1] == Rune(' '):
      g.text(fkMono, $ln[0 ..< 1], x, y, g.lineH, t.c[sKeyword])
      g.text(fkMono, $ln[1 ..< j], x + g.cw, y, g.lineH, col)
    else:
      g.text(fkMono, seg, x + f(i - a) * g.cw, y, g.lineH, col)
    i = j

proc paintSidebar(g: var Gfx, ws: var Workspace, r: Rect, focused: bool) =
  let t = ws.theme
  let s = ws.scale
  g.fillRect(r.x, r.y, r.w, r.h, t.c[sSide])
  g.fillRect(r.x + r.w - 1, r.y, 1, r.h, t.c[sBorder])
  let hdr = 30 * s
  g.text(fkUI, "EXPLORER", r.x + 18 * s, r.y, hdr, t.c[sDim])
  let rh = ws.rowH
  let viewH = r.h - hdr
  let content = f(ws.treeRows.len) * rh
  ws.sideScroll = clamp(ws.sideScroll, 0, max(0, content - viewH))
  g.pushClip(r.x, r.y + hdr, r.w - 1, viewH)
  for i, row in ws.treeRows:
    let y = r.y + hdr + f(i) * rh - ws.sideScroll
    if y + rh < r.y + hdr or y > r.y + r.h: continue
    let selected = i == ws.sideSel
    let hover = ws.mx < r.x + r.w and ws.my >= y and ws.my < y + rh and ws.my >= r.y + hdr and ws.mx >= r.x
    if selected:
      g.fillRect(r.x, y, r.w - 1, rh, if focused: t.c[sSel] else: t.c[sSelInactive])
      if focused: g.fillRect(r.x, y, 2 * s, rh, t.c[sAccent])
    elif hover: g.fillRect(r.x, y, r.w - 1, rh, mix(t.c[sSide], t.c[sSel], 0.5))
    var x = r.x + 10 * s + f(row.depth) * 14 * s
    if row.folder:
      g.text(fkUI, if row.expanded: "v" else: ">", x, y, rh, t.c[sDim])
      x += 14 * s
      let lbl = if row.depth == 0: row.label.toUpperAscii else: row.label & "/"
      g.text(fkUIBold, lbl, x, y, rh, if row.depth == 0: t.c[sFg] else: t.c[sType], r.w - (x - r.x) - 50 * s)
    else:
      x += 14 * s
      let kc = case row.kind
        of "atom": t.c[sCyan]
        of "xml": t.c[sRed]
        else: t.c[sNumber]
      g.fillRect(x, y + rh / 2 - 3 * s, 6 * s, 6 * s, kc)
      g.text(fkUI, row.label, x + 14 * s, y, rh, t.c[sFg], r.w - (x - r.x) - 64 * s)
    if row.unread > 0:
      let badge = "[M " & $row.unread & "]"
      g.text(fkMonoSmall, badge, r.x + r.w - 10 * s - f(badge.len) * g.cw * 0.9, y, rh, t.c[sType])
  g.popClip()
  g.vbar(ws, Rect(x: r.x, y: r.y + hdr, w: r.w - 1, h: viewH), content, ws.sideScroll)

proc paintList(g: var Gfx, ws: var Workspace, r: Rect, focused: bool) =
  let t = ws.theme
  let s = ws.scale
  g.fillRect(r.x, r.y, r.w, r.h, t.c[sEditor])
  g.fillRect(r.x, r.y + r.h - 1, r.w, 1, t.c[sBorder])
  let hdr = 26 * s
  g.fillRect(r.x, r.y, r.w, hdr, t.c[sSide])
  var title = "LOG"
  if ws.curKey.startsWith("feed:"): title &= "  " & ws.st.feeds[ws.curKey[5 .. ^1]].fileName
  elif ws.curKey.startsWith("folder:"): title &= "  " & ws.curKey[7 .. ^1]
  else: title &= "  all feeds"
  title &= "  (" & $ws.curIds.len & (if ws.unreadOnly: " unread" else: "") & ")"
  g.text(fkUI, title, r.x + 14 * s, r.y, hdr, t.c[sDim])
  let rh = ws.rowH
  let viewH = r.h - hdr - 1
  let content = f(ws.curIds.len) * rh
  ws.listScroll = clamp(ws.listScroll, 0, max(0, content - viewH))
  g.pushClip(r.x, r.y + hdr, r.w, viewH)
  let cw = g.cw
  for i, id in ws.curIds:
    let y = r.y + hdr + f(i) * rh - ws.listScroll
    if y + rh < r.y + hdr: continue
    if y > r.y + r.h: break
    let a = ws.st.articles[id]
    if i == ws.listSel:
      g.fillRect(r.x, y, r.w, rh, if focused: t.c[sSel] else: t.c[sSelInactive])
      if focused: g.fillRect(r.x, y, 2 * s, rh, t.c[sAccent])
    elif ws.mx >= r.x and ws.mx < r.x + r.w and ws.my >= y and ws.my < y + rh and ws.my >= r.y + hdr:
      g.fillRect(r.x, y, r.w, rh, mix(t.c[sEditor], t.c[sSel], 0.5))
    var x = r.x + 14 * s
    let fk = if a.readStatus: fkMono else: fkMonoBold
    g.text(fkMono, if a.readStatus: " " else: "M", x, y, rh, t.c[sType]); x += 2 * cw
    g.text(fkMono, a.id, x, y, rh, t.c[sNumber]); x += 9 * cw
    g.text(fkMono, ageStr(a.publishedAt), x, y, rh, t.c[sDim]); x += 6 * cw
    g.text(fkMono, trunc(a.author, 15), x, y, rh, t.c[sString]); x += 17 * cw
    let tc = case a.itemType
      of fitCVE: t.c[sRed]
      of fitReleaseNote: t.c[sCyan]
      else: t.c[sFg]
    g.text(fk, a.title, x, y, rh, if a.readStatus: mix(tc, t.c[sDim], 0.4) else: tc, r.x + r.w - x - 14 * s)
  g.popClip()
  g.vbar(ws, Rect(x: r.x, y: r.y + hdr, w: r.w, h: viewH), content, ws.listScroll)

proc tabWidth(g: Gfx, ws: Workspace, id: string): float32 =
  g.textWidth(fkUI, slug(ws.st.articles[id].title)) + 56 * ws.scale

proc paintTabs(g: var Gfx, ws: Workspace, r: Rect) =
  let t = ws.theme
  let s = ws.scale
  g.fillRect(r.x, r.y, r.w, r.h, t.c[sTabBar])
  g.fillRect(r.x, r.y + r.h - 1, r.w, 1, t.c[sBorder])
  var x = r.x
  g.pushClip(r.x, r.y, r.w, r.h)
  for id in ws.st.openTabs:
    let a = ws.st.articles[id]
    let w = g.tabWidth(ws, id)
    let active = id == ws.st.activeTabId
    g.fillRect(x, r.y, w, r.h, if active: t.c[sTabActive] else: t.c[sTabBar])
    if active: g.fillRect(x, r.y, w, 2 * s, t.c[sAccent])
    g.fillRect(x + w - 1, r.y, 1, r.h, t.c[sBorder])
    g.text(fkUI, "md", x + 10 * s, r.y, r.h, t.c[sCyan])
    g.text(fkUI, slug(a.title), x + 30 * s, r.y, r.h, if active: t.c[sFg] else: t.c[sDim])
    let cx = x + w - 22 * s
    let hover = ws.mx >= cx - 4 * s and ws.mx < x + w and ws.my >= r.y and ws.my < r.y + r.h
    if a.bookmarked and not hover:
      g.fillRect(cx + 4 * s, r.y + r.h / 2 - 4 * s, 8 * s, 8 * s, t.c[sFg])   # dirty dot
    elif active or hover:
      g.text(fkUIBold, "x", cx + 3 * s, r.y, r.h, if hover: t.c[sFg] else: t.c[sDim])
    x += w
  g.popClip()

proc rewrap(tv: var TabView, cols: int) =
  if tv.wrapCols == cols: return
  tv.wrapCols = cols
  tv.rows.setLen(0)
  for li, ln in tv.lines:
    if ln.len <= cols:
      tv.rows.add WrapRow(line: li, start: 0, stop: ln.len)
      continue
    var st = 0
    while st < ln.len:
      var en = min(st + cols, ln.len)
      if en < ln.len:
        var b = en
        while b > st + 1 and ln[b - 1] != Rune(' '): dec b
        if ln[b - 1] == Rune(' ') and b > st: en = b
      tv.rows.add WrapRow(line: li, start: st, stop: en)
      st = en

proc paintEditor(g: var Gfx, ws: var Workspace, r: Rect, focused: bool) =
  let t = ws.theme
  let s = ws.scale
  g.fillRect(r.x, r.y, r.w, r.h, t.c[sEditor])
  let id = ws.st.activeTabId
  if id.len == 0 or id notin ws.tabs:
    let hints = ["Show Command Palette      Ctrl+Shift+P", "Toggle Output Panel        Ctrl+`",
                 "Toggle Sidebar             Ctrl+B", "Cycle Theme                Ctrl+T",
                 "Close Tab                  Ctrl+W", "Bookmark (dirty dot)      Ctrl+D"]
    g.text(fkUIBold, "DevFeed", r.x + r.w / 2 - 60 * s, r.y + r.h / 2 - 130 * s, 40 * s, t.c[sDim])
    for i, h in hints:
      g.text(fkMono, h, r.x + r.w / 2 - 20 * g.cw, r.y + r.h / 2 - 70 * s + f(i) * g.lineH, g.lineH, t.c[sDim])
    return
  let lh = g.lineH
  let gutter = 6 * g.cw + 4 * s
  let textX = r.x + gutter + 10 * s
  let cols = max(10, int((r.w - gutter - 30 * s) / g.cw))
  ws.tabs[id].rewrap(cols)
  let tv = addr ws.tabs[id]
  let content = f(tv.rows.len) * lh + lh
  tv.scroll = clamp(tv.scroll, 0, max(0, content - r.h))
  g.fillRect(r.x, r.y, gutter, r.h, t.c[sEditor])
  g.pushClip(r.x, r.y, r.w, r.h)
  let first = max(0, int(tv.scroll / lh))
  var i = first
  while i < tv.rows.len:
    let y = r.y + f(i) * lh - tv.scroll + lh / 2
    if y > r.y + r.h: break
    let row = tv.rows[i]
    let ln = tv.lines[row.line]
    if row.start == 0:
      let num = $(row.line + 1)
      g.text(fkMono, num, r.x + gutter - 2 * g.cw - f(num.len) * g.cw, y, lh, mix(t.c[sDim], t.c[sEditor], 0.35))
    let x = textX
    case tv.kinds[row.line]
    of lkHead:
      g.text(fkMonoBold, $ln[row.start ..< row.stop], x, y, lh, t.c[sRed])
    of lkFence, lkRule:
      g.text(fkMono, $ln[row.start ..< row.stop], x, y, lh, t.c[sDim])
    of lkCode:
      drawCode(g, ws, ln, row.start, row.stop, x, y)
    of lkDiffAdd:
      g.fillRect(r.x + gutter, y, r.w - gutter, lh, mix(t.c[sEditor], t.c[sString], 0.12))
      g.text(fkMono, $ln[row.start ..< row.stop], x, y, lh, t.c[sString])
    of lkDiffDel:
      g.fillRect(r.x + gutter, y, r.w - gutter, lh, mix(t.c[sEditor], t.c[sRed], 0.12))
      g.text(fkMono, $ln[row.start ..< row.stop], x, y, lh, t.c[sRed])
    of lkQuote:
      g.text(fkMono, $ln[row.start ..< row.stop], x, y, lh, t.c[sDim])
    of lkFront:
      var col = -1
      for k in row.start ..< row.stop:
        if ln[k] == Rune(':'): (col = k; break)
      if col >= 0 and row.start == 0:
        g.text(fkMono, $ln[0 ..< col + 1], x, y, lh, t.c[sCyan])
        g.text(fkMono, $ln[col + 1 ..< row.stop], x + f(col + 1) * g.cw, y, lh, t.c[sString])
      else:
        g.text(fkMono, $ln[row.start ..< row.stop], x, y, lh, t.c[sDim])
    of lkText:
      drawProse(g, ws, ln, row.start, row.stop, x, y, row.start)
    inc i
  g.popClip()
  g.vbar(ws, r, content, tv.scroll)

proc paintPanel(g: var Gfx, ws: var Workspace, r: Rect) =
  if r.h <= 0: return
  let t = ws.theme
  let s = ws.scale
  g.fillRect(r.x, r.y, r.w, r.h, t.c[sPanel])
  g.fillRect(r.x, r.y, r.w, 1, t.c[sBorder])
  let hdr = 28 * s
  g.text(fkUI, "OUTPUT", r.x + 16 * s, r.y, hdr, t.c[sFg])
  g.fillRect(r.x + 16 * s, r.y + hdr - 2 * s, g.textWidth(fkUI, "OUTPUT"), 1 * s, t.c[sAccent])
  g.text(fkUI, "devfeed", r.x + 100 * s, r.y, hdr, t.c[sDim])
  let lh = g.lineH * 0.9
  let viewH = r.h - hdr
  let content = f(ws.logs.len) * lh
  let maxScroll = max(0, content - viewH)
  ws.panelScroll = clamp(ws.panelScroll, 0, maxScroll)
  g.pushClip(r.x, r.y + hdr, r.w, viewH)
  for i, l in ws.logs:
    let y = r.y + hdr + f(i) * lh - ws.panelScroll
    if y + lh < r.y + hdr: continue
    if y > r.y + r.h: break
    let c = case l.level
      of llInfo: t.c[sFg]
      of llOk: t.c[sString]
      of llWarn: t.c[sType]
      of llErr: t.c[sRed]
    let tag = case l.level
      of llInfo: "info "
      of llOk: "ok   "
      of llWarn: "warn "
      of llErr: "error"
    g.text(fkMonoSmall, l.ts, r.x + 16 * s, y, lh, t.c[sDim])
    g.text(fkMonoSmall, tag, r.x + 16 * s + 10 * g.cw, y, lh, c)
    g.text(fkMonoSmall, l.msg, r.x + 16 * s + 16 * g.cw, y, lh, c)
  g.popClip()
  g.vbar(ws, Rect(x: r.x, y: r.y + hdr, w: r.w, h: viewH), content, ws.panelScroll)

proc paintStatus(g: var Gfx, ws: Workspace, r: Rect) =
  let t = ws.theme
  let s = ws.scale
  g.fillRect(r.x, r.y, r.w, r.h, t.c[sStatusBg])
  g.fillRect(r.x, r.y, r.w, 1, t.c[sBorder])
  var unread = 0
  for _, a in ws.st.articles:
    if not a.readStatus: inc unread
  var left = "main*   " & $ws.st.feeds.len & " feeds   M " & $unread & " unread"
  if ws.pendingFetches > 0: left &= "   syncing " & $ws.pendingFetches & "..."
  if ws.feedStatus.len > 0: left &= "   " & ws.feedStatus
  g.text(fkUI, left, r.x + 12 * s, r.y, r.h, t.c[sStatusFg])
  var pos = ""
  let id = ws.st.activeTabId
  if id.len > 0 and id in ws.tabs:
    let tv = ws.tabs[id]
    let row = min(int(tv.scroll / g.lineH), max(0, tv.rows.high))
    pos = "Ln " & $((if tv.rows.len > 0: tv.rows[row].line else: 0) + 1) & ", Col 1     "
  let right = pos & "UTF-8     Markdown     " & ws.theme.name
  g.text(fkUI, right, r.x + r.w - g.textWidth(fkUI, right) - 12 * s, r.y, r.h, t.c[sStatusFg])

proc paint*(g: var Gfx, ws: var Workspace) =
  let l = ws.lay
  let fp = ws.st.focusedPane
  g.clear(ws.theme.c[sBg])
  g.paintSidebar(ws, l.sidebar, fp == paneSidebar)
  g.paintList(ws, l.list, fp == paneList)
  g.paintTabs(ws, l.tabbar)
  g.paintEditor(ws, l.editor, fp == paneEditor)
  g.paintPanel(ws, l.panel)
  g.paintStatus(ws, l.status)

# ------------------------------------------------------------------ input ---

proc ensureVisible(scroll: var float32, idx: int, rh, viewH: float32) =
  let top = f(idx) * rh
  if top < scroll: scroll = top
  elif top + rh > scroll + viewH: scroll = top + rh - viewH

proc sideView(ws: Workspace): float32 = ws.lay.sidebar.h - 30 * ws.scale
proc listView(ws: Workspace): float32 = ws.lay.list.h - 27 * ws.scale

proc activateTreeRow(ws: var Workspace, i: int) =
  if i < 0 or i >= ws.treeRows.len: return
  ws.sideSel = i
  let row = ws.treeRows[i]
  if row.folder:
    let p = row.key[7 .. ^1]
    if p in ws.expanded: ws.expanded.excl p else: ws.expanded.incl p
    ws.rebuildTree()
  ws.selectKey(row.key)

proc moveTree(ws: var Workspace, d: int) =
  if ws.treeRows.len == 0: return
  ws.sideSel = clamp(ws.sideSel + d, 0, ws.treeRows.high)
  let row = ws.treeRows[ws.sideSel]
  ws.selectKey(row.key)
  ensureVisible(ws.sideScroll, ws.sideSel, ws.rowH, ws.sideView)

proc moveList(ws: var Workspace, d: int) =
  if ws.curIds.len == 0: return
  ws.listSel = clamp(ws.listSel + d, 0, ws.curIds.high)
  ensureVisible(ws.listScroll, ws.listSel, ws.rowH, ws.listView)

proc scrollEditor(ws: var Workspace, dy: float32) =
  let id = ws.st.activeTabId
  if id in ws.tabs: ws.tabs[id].scroll += dy

proc cursorKind*(ws: Workspace, x, y: float32): int =
  ## 0 arrow, 1 horizontal-resize, 2 vertical-resize
  let l = ws.lay
  let g = 3 * ws.scale
  if ws.drag == dragSide or (ws.sideOpen and abs(x - l.sidebar.w) < g): return 1
  if ws.drag in {dragList, dragPanel}: return 2
  if x >= l.list.x and ((abs(y - l.list.h) < g) or (l.panel.h > 0 and abs(y - l.panel.y) < g)): return 2
  0

proc mouseMove*(ws: var Workspace, x, y: float32): bool =
  ws.mx = x; ws.my = y
  let l = ws.lay
  let s = ws.scale
  case ws.drag
  of dragSide: ws.st.sidebarWidth = x / s
  of dragList: ws.listHdip = y / s
  of dragPanel: ws.st.bottomPanelHeight = (l.status.y - y) / s
  of dragNone: discard
  true   # hover highlight needs a repaint; cheap

proc mouseUp*(ws: var Workspace) = ws.drag = dragNone

proc mouseDown*(ws: var Workspace, g: Gfx, x, y: float32, button: int) =
  ws.mx = x; ws.my = y
  let l = ws.lay
  let s = ws.scale
  let gr = 3 * s
  if ws.sideOpen and abs(x - l.sidebar.w) < gr: ws.drag = dragSide; return
  if x >= l.list.x and abs(y - l.list.h) < gr: ws.drag = dragList; return
  if l.panel.h > 0 and x >= l.panel.x and abs(y - l.panel.y) < gr: ws.drag = dragPanel; return
  if l.sidebar.contains(x, y):
    ws.st.focusedPane = paneSidebar
    let i = int((y - l.sidebar.y - 30 * s + ws.sideScroll) / ws.rowH)
    if y > l.sidebar.y + 30 * s and i >= 0 and i < ws.treeRows.len: ws.activateTreeRow(i)
  elif l.list.contains(x, y):
    ws.st.focusedPane = paneList
    let i = int((y - l.list.y - 26 * s + ws.listScroll) / ws.rowH)
    if y > l.list.y + 26 * s and i >= 0 and i < ws.curIds.len:
      ws.listSel = i
      ws.openArticle(ws.curIds[i])
  elif l.tabbar.contains(x, y):
    ws.st.focusedPane = paneEditor
    var tx = l.tabbar.x
    for id in ws.st.openTabs:
      let w = g.tabWidth(ws, id)
      if x >= tx and x < tx + w:
        if button == 2 or x >= tx + w - 26 * s: ws.closeTab(id)
        else: ws.st.activeTabId = id
        break
      tx += w
  elif l.editor.contains(x, y):
    ws.st.focusedPane = paneEditor

proc wheel*(ws: var Workspace, x, y, delta: float32) =
  let l = ws.lay
  let d = -delta / 120 * 3 * ws.rowH
  if l.sidebar.contains(x, y): ws.sideScroll += d
  elif l.list.contains(x, y): ws.listScroll += d
  elif l.editor.contains(x, y): ws.scrollEditor(d * 1.3)
  elif l.panel.contains(x, y):
    ws.panelScroll += d
    ws.stickLog = false

proc keyDown*(ws: var Workspace, vk: int, ctrl, shift: bool): bool =
  result = true
  if ctrl:
    case vk
    of VK_OEM3: ws.st.isBottomPanelOpen = not ws.st.isBottomPanelOpen
    of ord('B'): ws.sideOpen = not ws.sideOpen
    of ord('T'): ws.cycleTheme(if shift: -1 else: 1)
    of ord('W'): ws.closeTab(ws.st.activeTabId)
    of ord('D'):
      let id = ws.st.activeTabId
      if id.len > 0:
        ws.st.articles[id].bookmarked = not ws.st.articles[id].bookmarked
        if ws.onBookmark != nil: ws.onBookmark(id, ws.st.articles[id].bookmarked)
    of ord('R'): ws.wantRefresh = true
    of ord('1'): ws.st.focusedPane = paneSidebar
    of ord('2'): ws.st.focusedPane = paneList
    of ord('3'): ws.st.focusedPane = paneEditor
    of VK_TAB:
      let n = ws.st.openTabs.len
      if n > 0:
        let i = ws.st.openTabs.find(ws.st.activeTabId)
        ws.st.activeTabId = ws.st.openTabs[(i + (if shift: -1 else: 1) + n) mod n]
    else: result = false
    return
  if vk == VK_F5:
    ws.wantRefresh = true
    return
  let page = 8
  case ws.st.focusedPane
  of paneSidebar:
    case vk
    of VK_UP: ws.moveTree(-1)
    of VK_DOWN: ws.moveTree(1)
    of VK_PRIOR: ws.moveTree(-page)
    of VK_NEXT: ws.moveTree(page)
    of VK_HOME: ws.moveTree(-1000)
    of VK_END: ws.moveTree(1000)
    of VK_RETURN, VK_RIGHT, VK_LEFT:
      if ws.sideSel < ws.treeRows.len and ws.treeRows[ws.sideSel].folder:
        let row = ws.treeRows[ws.sideSel]
        if vk == VK_RETURN or (vk == VK_RIGHT) != row.expanded: ws.activateTreeRow(ws.sideSel)
      elif vk == VK_RETURN: ws.st.focusedPane = paneList
    of VK_TAB: ws.st.focusedPane = paneList
    else: result = false
  of paneList:
    case vk
    of VK_UP: ws.moveList(-1)
    of VK_DOWN: ws.moveList(1)
    of VK_PRIOR: ws.moveList(-page)
    of VK_NEXT: ws.moveList(page)
    of VK_HOME: ws.moveList(-100000)
    of VK_END: ws.moveList(100000)
    of VK_RETURN:
      if ws.listSel < ws.curIds.len: ws.openArticle(ws.curIds[ws.listSel])
      ws.st.focusedPane = paneEditor
    of VK_TAB: ws.st.focusedPane = if shift: paneSidebar else: paneEditor
    else: result = false
  of paneEditor:
    let lh = ws.rowH
    case vk
    of VK_UP: ws.scrollEditor(-lh)
    of VK_DOWN: ws.scrollEditor(lh)
    of VK_PRIOR: ws.scrollEditor(-lh * 12)
    of VK_NEXT: ws.scrollEditor(lh * 12)
    of VK_HOME: ws.scrollEditor(-1e9)
    of VK_END: ws.scrollEditor(1e9)
    of VK_TAB: ws.st.focusedPane = if shift: paneList else: paneSidebar
    else: result = false

proc resize*(ws: var Workspace, w, h: float32) =
  ws.w = w; ws.h = h
