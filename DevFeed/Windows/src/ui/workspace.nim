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

proc contains(rect: Rect, x, y: float32): bool =
  x >= rect.x and x < rect.x + rect.w and y >= rect.y and y < rect.y + rect.h

proc theme(workspace: Workspace): lent Theme = themes[workspace.themeIdx]

proc logLine*(workspace: var Workspace, level: LogLevel, msg: string) =
  workspace.logs.add LogLine(ts: now().format("HH:mm:ss"), level: level, msg: msg)
  if workspace.logs.len > 2000: workspace.logs = workspace.logs[500 .. ^1]
  if workspace.stickLog: workspace.panelScroll = 1e9

proc slug(title: string): string =
  var lastDash = true
  for character in title.toLowerAscii:
    if character in {'a'..'z', '0'..'9'}:
      result.add character; lastDash = false
    elif not lastDash:
      result.add '-'; lastDash = true
    if result.len >= 26: break
  result = result.strip(chars = {'-'})
  if result.len == 0: result = "untitled"
  result &= ".md"

proc trunc(subfolder: string, n: int): string =
  ## Rune-aware truncation with an ellipsis.
  if subfolder.runeLen <= n: return subfolder
  subfolder.runeSubStr(0, n - 1) & "\xE2\x80\xA6"

proc ageStr(timestamp: int64): string =
  let delta = getTime().toUnix() - timestamp
  if delta < 60: "now"
  elif delta < 3600: $(delta div 60) & "m"
  elif delta < 86400: $(delta div 3600) & "h"
  else: $(delta div 86400) & "d"

# --------------------------------------------------------- tree & article ---

proc feedsOf(folder: FeedFolder, acc: var seq[string]) =
  for url in folder.feedUrls: acc.add url
  for subfolder in folder.subfolders: feedsOf(subfolder, acc)

proc unreadFor(workspace: Workspace, urls: seq[string]): int =
  let set = urls.toHashSet
  for _, article in workspace.st.articles:
    if not article.readStatus and article.feedUrl in set: inc result

proc rebuildList*(workspace: var Workspace) =
  var urls: seq[string]
  proc collect(folder: FeedFolder, path: string, want: string, acc: var seq[string]) =
    let folderPath = if path.len == 0: folder.name else: path & "/" & folder.name
    if "folder:" & folderPath == want: feedsOf(folder, acc)
    for subfolder in folder.subfolders: collect(subfolder, folderPath, want, acc)
  if workspace.curKey.startsWith("feed:"): urls = @[workspace.curKey[5 .. ^1]]
  elif workspace.curKey.startsWith("folder:"): collect(workspace.st.config.rootFolder, "", workspace.curKey, urls)
  else: feedsOf(workspace.st.config.rootFolder, urls)
  let set = urls.toHashSet
  var found: seq[(int64, string)]
  for id, article in workspace.st.articles:
    if article.feedUrl in set and (not workspace.unreadOnly or not article.readStatus):
      found.add (article.publishedAt, id)
  found.sort(order = SortOrder.Descending)
  workspace.curIds.setLen(0)
  for (_, id) in found: workspace.curIds.add id
  workspace.listSel = clamp(workspace.listSel, 0, max(0, workspace.curIds.high))

proc rebuildTree*(workspace: var Workspace) =
  workspace.treeRows.setLen(0)
  proc walk(workspace: var Workspace, folder: FeedFolder, path: string, depth: int) =
    let folderPath = if path.len == 0: folder.name else: path & "/" & folder.name
    var urls: seq[string]
    feedsOf(folder, urls)
    let open = folderPath in workspace.expanded
    workspace.treeRows.add TreeRow(depth: depth, folder: true, expanded: open, label: folder.name,
                            key: "folder:" & folderPath, unread: workspace.unreadFor(urls))
    if open:
      for subfolder in folder.subfolders: walk(workspace, subfolder, folderPath, depth + 1)
      for url in folder.feedUrls:
        let feedState = workspace.st.feeds[url]
        workspace.treeRows.add TreeRow(depth: depth + 1, label: feedState.fileName, key: "feed:" & url,
                                kind: feedState.kind, unread: workspace.unreadFor(@[url]))
  walk(workspace, workspace.st.config.rootFolder, "", 0)

proc buildTab(article: Article, content: string): TabView =
  var text = "---\ntitle: " & article.title & "\nauthor: " & article.author & "\npublished: " &
    fromUnix(article.publishedAt).utc.format("yyyy-MM-dd'T'HH:mm'Z'") & "\nsource: " & article.publisher &
    "\nurl: " & article.url & "\nhash: " & article.id & "\n---\n\n" & content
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


proc contentOf(workspace: Workspace, id: string): string =
  result = workspace.st.articles[id].contentMarkdown
  if result.len == 0 and workspace.contentProvider != nil: result = workspace.contentProvider(id)

proc openArticle*(workspace: var Workspace, id: string) =
  if id notin workspace.st.articles: return
  if id notin workspace.st.openTabs: workspace.st.openTabs.add id
  if id notin workspace.tabs: workspace.tabs[id] = buildTab(workspace.st.articles[id], workspace.contentOf(id))
  workspace.st.activeTabId = id
  if not workspace.st.articles[id].readStatus:
    workspace.st.articles[id].readStatus = true
    if workspace.onRead != nil: workspace.onRead(id, true)
    workspace.rebuildTree()
  workspace.logLine(llInfo, "open " & slug(workspace.st.articles[id].title) & "  (" & id & ")")

proc restoreTabs*(workspace: var Workspace) =
  ## Rebuild tab views for ids loaded from persisted state; drops vanished ids.
  var keep: seq[string]
  for id in workspace.st.openTabs:
    if id in workspace.st.articles:
      keep.add id
      workspace.tabs[id] = buildTab(workspace.st.articles[id], workspace.contentOf(id))
  workspace.st.openTabs = keep
  if workspace.st.activeTabId notin workspace.tabs:
    workspace.st.activeTabId = if keep.len > 0: keep[0] else: ""

proc closeTab*(workspace: var Workspace, id: string) =
  let i = workspace.st.openTabs.find(id)
  if i < 0: return
  workspace.st.openTabs.delete(i)
  workspace.tabs.del id
  if workspace.st.activeTabId == id:
    workspace.st.activeTabId = if workspace.st.openTabs.len == 0: "" else: workspace.st.openTabs[min(i, workspace.st.openTabs.high)]

proc selectKey(workspace: var Workspace, key: string) =
  workspace.curKey = key
  workspace.listScroll = 0
  workspace.listSel = 0
  workspace.rebuildList()

proc cycleTheme*(workspace: var Workspace, step = 1) =
  workspace.themeIdx = (workspace.themeIdx + step + themes.len) mod themes.len
  workspace.st.config.themeName = themes[workspace.themeIdx].name
  workspace.logLine(llInfo, "theme: " & themes[workspace.themeIdx].name)

proc initWorkspace*(workspace: var Workspace, scale: float32, w, h: float32) =
  workspace.scale = scale; workspace.w = w; workspace.h = h
  workspace.sideOpen = true
  workspace.st.sidebarWidth = 250
  workspace.st.bottomPanelHeight = 170
  workspace.st.isBottomPanelOpen = true
  workspace.listHdip = 190
  workspace.stickLog = true
  workspace.st.config.themeName = themes[0].name
  workspace.st.config.fontSize = 13
  proc expandAll(folder: FeedFolder, path: string, acc: var HashSet[string]) =
    let folderPath = if path.len == 0: folder.name else: path & "/" & folder.name
    acc.incl folderPath
    for subfolder in folder.subfolders: expandAll(subfolder, folderPath, acc)
  expandAll(workspace.st.config.rootFolder, "", workspace.expanded)
  workspace.rebuildTree()
  workspace.rebuildList()

# ----------------------------------------------------------------- layout ---

proc lay(workspace: Workspace): Layout =
  let subfolder = workspace.scale
  let statusH = 22 * subfolder
  let bodyH = workspace.h - statusH
  let sideW = if workspace.sideOpen: clamp(workspace.st.sidebarWidth * subfolder, 120 * subfolder, workspace.w * 0.6) else: 0'f32
  let mainW = max(workspace.w - sideW, 50)
  let panelH = if workspace.st.isBottomPanelOpen: clamp(workspace.st.bottomPanelHeight * subfolder, 60 * subfolder, max(60 * subfolder, bodyH - 200 * subfolder)) else: 0'f32
  let panelTop = bodyH - panelH
  let listH = clamp(workspace.listHdip * subfolder, 60 * subfolder, max(60 * subfolder, panelTop - 120 * subfolder))
  let tabH = 35 * subfolder
  result.sidebar = Rect(x: 0, y: 0, w: sideW, h: bodyH)
  result.list = Rect(x: sideW, y: 0, w: mainW, h: listH)
  result.tabbar = Rect(x: sideW, y: listH, w: mainW, h: tabH)
  result.editor = Rect(x: sideW, y: listH + tabH, w: mainW, h: max(panelTop - listH - tabH, 0))
  result.panel = Rect(x: sideW, y: panelTop, w: mainW, h: panelH)
  result.status = Rect(x: 0, y: bodyH, w: workspace.w, h: statusH)

proc rowH(workspace: Workspace): float32 = 22 * workspace.scale

# ----------------------------------------------------------------- paint ---

proc vbar(gfx: var Gfx, workspace: Workspace, rect: Rect, content, scroll: float32) =
  if content <= rect.h or rect.h < 10: return
  let barWidth = 8 * workspace.scale
  let thumbHeight = max(24 * workspace.scale, rect.h * rect.h / content)
  let ty = rect.y + (rect.h - thumbHeight) * (scroll / (content - rect.h))
  gfx.fillRect(rect.x + rect.w - barWidth, ty, barWidth, thumbHeight, mix(workspace.theme.c[sScroll], workspace.theme.c[sBg], 0.45))

const keywords = ["proc", "func", "let", "var", "const", "type", "import", "from", "return",
  "if", "elif", "else", "for", "while", "in", "of", "when", "case", "def", "class", "fn",
  "function", "echo", "true", "false", "nil", "None", "True", "False", "pip", "install", "sudo"]

proc isIdent(rect: Rune): bool = rect == Rune('_') or (int(rect) < 128 and chr(int(rect)) in {'a'..'z', 'A'..'Z', '0'..'9'})

proc drawCode(gfx: var Gfx, workspace: Workspace, line: seq[Rune], article, stop: int, x, y: float32) =
  let theme = workspace.theme
  var i = article
  while i < stop:
    let character = line[i]
    var j = i + 1
    var col = theme.c[sFg]
    if character == Rune('#') or (character == Rune('/') and i + 1 < stop and line[i + 1] == Rune('/')):
      j = stop; col = theme.c[sDim]
    elif character == Rune('"') or character == Rune('\''):
      while j < stop and line[j] != character: inc j
      j = min(j + 1, stop); col = theme.c[sString]
    elif int(character) < 128 and chr(int(character)) in {'0'..'9'}:
      while j < stop and int(line[j]) < 128 and chr(int(line[j])) in {'0'..'9', '.'}: inc j
      col = theme.c[sNumber]
    elif isIdent(character):
      while j < stop and isIdent(line[j]): inc j
      let w = $line[i ..< j]
      if w in keywords: col = theme.c[sKeyword]
      elif j < stop and line[j] == Rune('('): col = theme.c[sFunc]
    gfx.text(fkMono, $line[i ..< j], x + f(i - article) * gfx.cw, y, gfx.lineH, col)
    i = j

proc drawProse(gfx: var Gfx, workspace: Workspace, line: seq[Rune], article, stop: int, x, y: float32, start: int) =
  let theme = workspace.theme
  # inline `code`: state is derived from backticks before `a`
  var inCode = false
  for i in 0 ..< article:
    if line[i] == Rune('`'): inCode = not inCode
  var i = article
  while i < stop:
    var j = i
    let startCode = inCode
    if line[i] == Rune('`'):
      inCode = not inCode
      j = i + 1
      gfx.text(fkMono, "`", x + f(i - article) * gfx.cw, y, gfx.lineH, theme.c[sDim])
      i = j
      continue
    while j < stop and line[j] != Rune('`'): inc j
    var col = if startCode: theme.c[sString] else: theme.c[sFg]
    let seg = $line[i ..< j]
    if not startCode and start == 0 and i == 0 and j > 1 and (line[0] == Rune('-') or line[0] == Rune('*')) and line[1] == Rune(' '):
      gfx.text(fkMono, $line[0 ..< 1], x, y, gfx.lineH, theme.c[sKeyword])
      gfx.text(fkMono, $line[1 ..< j], x + gfx.cw, y, gfx.lineH, col)
    else:
      gfx.text(fkMono, seg, x + f(i - article) * gfx.cw, y, gfx.lineH, col)
    i = j

proc paintSidebar(gfx: var Gfx, workspace: var Workspace, rect: Rect, focused: bool) =
  let theme = workspace.theme
  let subfolder = workspace.scale
  gfx.fillRect(rect.x, rect.y, rect.w, rect.h, theme.c[sSide])
  gfx.fillRect(rect.x + rect.w - 1, rect.y, 1, rect.h, theme.c[sBorder])
  let hdr = 30 * subfolder
  gfx.text(fkUI, "EXPLORER", rect.x + 18 * subfolder, rect.y, hdr, theme.c[sDim])
  let rowHeight = workspace.rowH
  let viewH = rect.h - hdr
  let content = f(workspace.treeRows.len) * rowHeight
  workspace.sideScroll = clamp(workspace.sideScroll, 0, max(0, content - viewH))
  gfx.pushClip(rect.x, rect.y + hdr, rect.w - 1, viewH)
  for i, row in workspace.treeRows:
    let y = rect.y + hdr + f(i) * rowHeight - workspace.sideScroll
    if y + rowHeight < rect.y + hdr or y > rect.y + rect.h: continue
    let selected = i == workspace.sideSel
    let hover = workspace.mx < rect.x + rect.w and workspace.my >= y and workspace.my < y + rowHeight and workspace.my >= rect.y + hdr and workspace.mx >= rect.x
    if selected:
      gfx.fillRect(rect.x, y, rect.w - 1, rowHeight, if focused: theme.c[sSel] else: theme.c[sSelInactive])
      if focused: gfx.fillRect(rect.x, y, 2 * subfolder, rowHeight, theme.c[sAccent])
    elif hover: gfx.fillRect(rect.x, y, rect.w - 1, rowHeight, mix(theme.c[sSide], theme.c[sSel], 0.5))
    var x = rect.x + 10 * subfolder + f(row.depth) * 14 * subfolder
    if row.folder:
      gfx.text(fkUI, if row.expanded: "v" else: ">", x, y, rowHeight, theme.c[sDim])
      x += 14 * subfolder
      let lbl = if row.depth == 0: row.label.toUpperAscii else: row.label & "/"
      gfx.text(fkUIBold, lbl, x, y, rowHeight, if row.depth == 0: theme.c[sFg] else: theme.c[sType], rect.w - (x - rect.x) - 50 * subfolder)
    else:
      x += 14 * subfolder
      let kindColor = case row.kind
        of "atom": theme.c[sCyan]
        of "xml": theme.c[sRed]
        else: theme.c[sNumber]
      gfx.fillRect(x, y + rowHeight / 2 - 3 * subfolder, 6 * subfolder, 6 * subfolder, kindColor)
      gfx.text(fkUI, row.label, x + 14 * subfolder, y, rowHeight, theme.c[sFg], rect.w - (x - rect.x) - 64 * subfolder)
    if row.unread > 0:
      let badge = "[M " & $row.unread & "]"
      gfx.text(fkMonoSmall, badge, rect.x + rect.w - 10 * subfolder - f(badge.len) * gfx.cw * 0.9, y, rowHeight, theme.c[sType])
  gfx.popClip()
  gfx.vbar(workspace, Rect(x: rect.x, y: rect.y + hdr, w: rect.w - 1, h: viewH), content, workspace.sideScroll)

proc paintList(gfx: var Gfx, workspace: var Workspace, rect: Rect, focused: bool) =
  let theme = workspace.theme
  let subfolder = workspace.scale
  gfx.fillRect(rect.x, rect.y, rect.w, rect.h, theme.c[sEditor])
  gfx.fillRect(rect.x, rect.y + rect.h - 1, rect.w, 1, theme.c[sBorder])
  let hdr = 26 * subfolder
  gfx.fillRect(rect.x, rect.y, rect.w, hdr, theme.c[sSide])
  var title = "LOG"
  if workspace.curKey.startsWith("feed:"): title &= "  " & workspace.st.feeds[workspace.curKey[5 .. ^1]].fileName
  elif workspace.curKey.startsWith("folder:"): title &= "  " & workspace.curKey[7 .. ^1]
  else: title &= "  all feeds"
  title &= "  (" & $workspace.curIds.len & (if workspace.unreadOnly: " unread" else: "") & ")"
  gfx.text(fkUI, title, rect.x + 14 * subfolder, rect.y, hdr, theme.c[sDim])
  let rowHeight = workspace.rowH
  let viewH = rect.h - hdr - 1
  let content = f(workspace.curIds.len) * rowHeight
  workspace.listScroll = clamp(workspace.listScroll, 0, max(0, content - viewH))
  gfx.pushClip(rect.x, rect.y + hdr, rect.w, viewH)
  let charWidth = gfx.cw
  for i, id in workspace.curIds:
    let y = rect.y + hdr + f(i) * rowHeight - workspace.listScroll
    if y + rowHeight < rect.y + hdr: continue
    if y > rect.y + rect.h: break
    let article = workspace.st.articles[id]
    if i == workspace.listSel:
      gfx.fillRect(rect.x, y, rect.w, rowHeight, if focused: theme.c[sSel] else: theme.c[sSelInactive])
      if focused: gfx.fillRect(rect.x, y, 2 * subfolder, rowHeight, theme.c[sAccent])
    elif workspace.mx >= rect.x and workspace.mx < rect.x + rect.w and workspace.my >= y and workspace.my < y + rowHeight and workspace.my >= rect.y + hdr:
      gfx.fillRect(rect.x, y, rect.w, rowHeight, mix(theme.c[sEditor], theme.c[sSel], 0.5))
    var x = rect.x + 14 * subfolder
    let fontKind = if article.readStatus: fkMono else: fkMonoBold
    gfx.text(fkMono, if article.readStatus: " " else: "M", x, y, rowHeight, theme.c[sType]); x += 2 * charWidth
    gfx.text(fkMono, article.id, x, y, rowHeight, theme.c[sNumber]); x += 9 * charWidth
    gfx.text(fkMono, ageStr(article.publishedAt), x, y, rowHeight, theme.c[sDim]); x += 6 * charWidth
    gfx.text(fkMono, trunc(article.author, 15), x, y, rowHeight, theme.c[sString]); x += 17 * charWidth
    let typeColor = case article.itemType
      of fitCVE: theme.c[sRed]
      of fitReleaseNote: theme.c[sCyan]
      else: theme.c[sFg]
    gfx.text(fontKind, article.title, x, y, rowHeight, if article.readStatus: mix(typeColor, theme.c[sDim], 0.4) else: typeColor, rect.x + rect.w - x - 14 * subfolder)
  gfx.popClip()
  gfx.vbar(workspace, Rect(x: rect.x, y: rect.y + hdr, w: rect.w, h: viewH), content, workspace.listScroll)

proc tabWidth(gfx: Gfx, workspace: Workspace, id: string): float32 =
  gfx.textWidth(fkUI, slug(workspace.st.articles[id].title)) + 56 * workspace.scale

proc paintTabs(gfx: var Gfx, workspace: Workspace, rect: Rect) =
  let theme = workspace.theme
  let subfolder = workspace.scale
  gfx.fillRect(rect.x, rect.y, rect.w, rect.h, theme.c[sTabBar])
  gfx.fillRect(rect.x, rect.y + rect.h - 1, rect.w, 1, theme.c[sBorder])
  var x = rect.x
  gfx.pushClip(rect.x, rect.y, rect.w, rect.h)
  for id in workspace.st.openTabs:
    let article = workspace.st.articles[id]
    let w = gfx.tabWidth(workspace, id)
    let active = id == workspace.st.activeTabId
    gfx.fillRect(x, rect.y, w, rect.h, if active: theme.c[sTabActive] else: theme.c[sTabBar])
    if active: gfx.fillRect(x, rect.y, w, 2 * subfolder, theme.c[sAccent])
    gfx.fillRect(x + w - 1, rect.y, 1, rect.h, theme.c[sBorder])
    gfx.text(fkUI, "md", x + 10 * subfolder, rect.y, rect.h, theme.c[sCyan])
    gfx.text(fkUI, slug(article.title), x + 30 * subfolder, rect.y, rect.h, if active: theme.c[sFg] else: theme.c[sDim])
    let cx = x + w - 22 * subfolder
    let hover = workspace.mx >= cx - 4 * subfolder and workspace.mx < x + w and workspace.my >= rect.y and workspace.my < rect.y + rect.h
    if article.bookmarked and not hover:
      gfx.fillRect(cx + 4 * subfolder, rect.y + rect.h / 2 - 4 * subfolder, 8 * subfolder, 8 * subfolder, theme.c[sFg])   # dirty dot
    elif active or hover:
      gfx.text(fkUIBold, "x", cx + 3 * subfolder, rect.y, rect.h, if hover: theme.c[sFg] else: theme.c[sDim])
    x += w
  gfx.popClip()

proc rewrap(tabView: var TabView, cols: int) =
  if tabView.wrapCols == cols: return
  tabView.wrapCols = cols
  tabView.rows.setLen(0)
  for lineIndex, line in tabView.lines:
    if line.len <= cols:
      tabView.rows.add WrapRow(line: lineIndex, start: 0, stop: line.len)
      continue
    var startCol = 0
    while startCol < line.len:
      var endCol = min(startCol + cols, line.len)
      if endCol < line.len:
        var stop = endCol
        while stop > startCol + 1 and line[stop - 1] != Rune(' '): dec stop
        if line[stop - 1] == Rune(' ') and stop > startCol: endCol = stop
      tabView.rows.add WrapRow(line: lineIndex, start: startCol, stop: endCol)
      startCol = endCol

proc paintEditor(gfx: var Gfx, workspace: var Workspace, rect: Rect, focused: bool) =
  discard focused
  let theme = workspace.theme
  let subfolder = workspace.scale
  gfx.fillRect(rect.x, rect.y, rect.w, rect.h, theme.c[sEditor])
  let id = workspace.st.activeTabId
  if id.len == 0 or id notin workspace.tabs:
    const hints = ["Show Command Palette      Ctrl+Shift+P", "Toggle Output Panel        Ctrl+`",
                 "Toggle Sidebar             Ctrl+B", "Cycle Theme                Ctrl+T",
                 "Close Tab                  Ctrl+W", "Bookmark (dirty dot)      Ctrl+D"]
    gfx.text(fkUIBold, "DevFeed", rect.x + rect.w / 2 - 60 * subfolder, rect.y + rect.h / 2 - 130 * subfolder, 40 * subfolder, theme.c[sDim])
    for i, h in hints:
      gfx.text(fkMono, h, rect.x + rect.w / 2 - 20 * gfx.cw, rect.y + rect.h / 2 - 70 * subfolder + f(i) * gfx.lineH, gfx.lineH, theme.c[sDim])
    return
  let lineHeight = gfx.lineH
  let gutter = 6 * gfx.cw + 4 * subfolder
  let textX = rect.x + gutter + 10 * subfolder
  let cols = max(10, int((rect.w - gutter - 30 * subfolder) / gfx.cw))
  workspace.tabs[id].rewrap(cols)
  let tabView = addr workspace.tabs[id]
  let content = f(tabView.rows.len) * lineHeight + lineHeight
  tabView.scroll = clamp(tabView.scroll, 0, max(0, content - rect.h))
  gfx.fillRect(rect.x, rect.y, gutter, rect.h, theme.c[sEditor])
  gfx.pushClip(rect.x, rect.y, rect.w, rect.h)
  let first = max(0, int(tabView.scroll / lineHeight))
  var i = first
  while i < tabView.rows.len:
    let y = rect.y + f(i) * lineHeight - tabView.scroll + lineHeight / 2
    if y > rect.y + rect.h: break
    let row = tabView.rows[i]
    let line = tabView.lines[row.line]
    if row.start == 0:
      let num = $(row.line + 1)
      gfx.text(fkMono, num, rect.x + gutter - 2 * gfx.cw - f(num.len) * gfx.cw, y, lineHeight, mix(theme.c[sDim], theme.c[sEditor], 0.35))
    let x = textX
    case tabView.kinds[row.line]
    of lkHead:
      gfx.text(fkMonoBold, $line[row.start ..< row.stop], x, y, lineHeight, theme.c[sRed])
    of lkFence, lkRule:
      gfx.text(fkMono, $line[row.start ..< row.stop], x, y, lineHeight, theme.c[sDim])
    of lkCode:
      drawCode(gfx, workspace, line, row.start, row.stop, x, y)
    of lkDiffAdd:
      gfx.fillRect(rect.x + gutter, y, rect.w - gutter, lineHeight, mix(theme.c[sEditor], theme.c[sString], 0.12))
      gfx.text(fkMono, $line[row.start ..< row.stop], x, y, lineHeight, theme.c[sString])
    of lkDiffDel:
      gfx.fillRect(rect.x + gutter, y, rect.w - gutter, lineHeight, mix(theme.c[sEditor], theme.c[sRed], 0.12))
      gfx.text(fkMono, $line[row.start ..< row.stop], x, y, lineHeight, theme.c[sRed])
    of lkQuote:
      gfx.text(fkMono, $line[row.start ..< row.stop], x, y, lineHeight, theme.c[sDim])
    of lkFront:
      var col = -1
      for k in row.start ..< row.stop:
        if line[k] == Rune(':'): (col = k; break)
      if col >= 0 and row.start == 0:
        gfx.text(fkMono, $line[0 ..< col + 1], x, y, lineHeight, theme.c[sCyan])
        gfx.text(fkMono, $line[col + 1 ..< row.stop], x + f(col + 1) * gfx.cw, y, lineHeight, theme.c[sString])
      else:
        gfx.text(fkMono, $line[row.start ..< row.stop], x, y, lineHeight, theme.c[sDim])
    of lkText:
      drawProse(gfx, workspace, line, row.start, row.stop, x, y, row.start)
    inc i
  gfx.popClip()
  gfx.vbar(workspace, rect, content, tabView.scroll)

proc paintPanel(gfx: var Gfx, workspace: var Workspace, rect: Rect) =
  if rect.h <= 0: return
  let theme = workspace.theme
  let subfolder = workspace.scale
  gfx.fillRect(rect.x, rect.y, rect.w, rect.h, theme.c[sPanel])
  gfx.fillRect(rect.x, rect.y, rect.w, 1, theme.c[sBorder])
  let hdr = 28 * subfolder
  gfx.text(fkUI, "OUTPUT", rect.x + 16 * subfolder, rect.y, hdr, theme.c[sFg])
  gfx.fillRect(rect.x + 16 * subfolder, rect.y + hdr - 2 * subfolder, gfx.textWidth(fkUI, "OUTPUT"), 1 * subfolder, theme.c[sAccent])
  gfx.text(fkUI, "devfeed", rect.x + 100 * subfolder, rect.y, hdr, theme.c[sDim])
  let lineHeight = gfx.lineH * 0.9
  let viewH = rect.h - hdr
  let content = f(workspace.logs.len) * lineHeight
  let maxScroll = max(0, content - viewH)
  workspace.panelScroll = clamp(workspace.panelScroll, 0, maxScroll)
  gfx.pushClip(rect.x, rect.y + hdr, rect.w, viewH)
  for i, log in workspace.logs:
    let y = rect.y + hdr + f(i) * lineHeight - workspace.panelScroll
    if y + lineHeight < rect.y + hdr: continue
    if y > rect.y + rect.h: break
    let character = case log.level
      of llInfo: theme.c[sFg]
      of llOk: theme.c[sString]
      of llWarn: theme.c[sType]
      of llErr: theme.c[sRed]
    let tag = case log.level
      of llInfo: "info "
      of llOk: "ok   "
      of llWarn: "warn "
      of llErr: "error"
    gfx.text(fkMonoSmall, log.ts, rect.x + 16 * subfolder, y, lineHeight, theme.c[sDim])
    gfx.text(fkMonoSmall, tag, rect.x + 16 * subfolder + 10 * gfx.cw, y, lineHeight, character)
    gfx.text(fkMonoSmall, log.msg, rect.x + 16 * subfolder + 16 * gfx.cw, y, lineHeight, character)
  gfx.popClip()
  gfx.vbar(workspace, Rect(x: rect.x, y: rect.y + hdr, w: rect.w, h: viewH), content, workspace.panelScroll)

proc paintStatus(gfx: var Gfx, workspace: Workspace, rect: Rect) =
  let theme = workspace.theme
  let subfolder = workspace.scale
  gfx.fillRect(rect.x, rect.y, rect.w, rect.h, theme.c[sStatusBg])
  gfx.fillRect(rect.x, rect.y, rect.w, 1, theme.c[sBorder])
  var unread = 0
  for _, article in workspace.st.articles:
    if not article.readStatus: inc unread
  var left = "main*   " & $workspace.st.feeds.len & " feeds   M " & $unread & " unread"
  if workspace.pendingFetches > 0: left &= "   syncing " & $workspace.pendingFetches & "..."
  if workspace.feedStatus.len > 0: left &= "   " & workspace.feedStatus
  gfx.text(fkUI, left, rect.x + 12 * subfolder, rect.y, rect.h, theme.c[sStatusFg])
  var pos = ""
  let id = workspace.st.activeTabId
  if id.len > 0 and id in workspace.tabs:
    let tabView = workspace.tabs[id]
    let row = min(int(tabView.scroll / gfx.lineH), max(0, tabView.rows.high))
    pos = "Ln " & $((if tabView.rows.len > 0: tabView.rows[row].line else: 0) + 1) & ", Col 1     "
  let right = pos & "UTF-8     Markdown     " & workspace.theme.name
  gfx.text(fkUI, right, rect.x + rect.w - gfx.textWidth(fkUI, right) - 12 * subfolder, rect.y, rect.h, theme.c[sStatusFg])

proc paint*(gfx: var Gfx, workspace: var Workspace) =
  let log = workspace.lay
  let focusedPane = workspace.st.focusedPane
  gfx.clear(workspace.theme.c[sBg])
  gfx.paintSidebar(workspace, log.sidebar, focusedPane == paneSidebar)
  gfx.paintList(workspace, log.list, focusedPane == paneList)
  gfx.paintTabs(workspace, log.tabbar)
  gfx.paintEditor(workspace, log.editor, focusedPane == paneEditor)
  gfx.paintPanel(workspace, log.panel)
  gfx.paintStatus(workspace, log.status)

# ------------------------------------------------------------------ input ---

proc ensureVisible(scroll: var float32, idx: int, rowHeight, viewH: float32) =
  let top = f(idx) * rowHeight
  if top < scroll: scroll = top
  elif top + rowHeight > scroll + viewH: scroll = top + rowHeight - viewH

proc sideView(workspace: Workspace): float32 = workspace.lay.sidebar.h - 30 * workspace.scale
proc listView(workspace: Workspace): float32 = workspace.lay.list.h - 27 * workspace.scale

proc activateTreeRow(workspace: var Workspace, i: int) =
  if i < 0 or i >= workspace.treeRows.len: return
  workspace.sideSel = i
  let row = workspace.treeRows[i]
  if row.folder:
    let path = row.key[7 .. ^1]
    if path in workspace.expanded: workspace.expanded.excl path else: workspace.expanded.incl path
    workspace.rebuildTree()
  workspace.selectKey(row.key)

proc moveTree(workspace: var Workspace, delta: int) =
  if workspace.treeRows.len == 0: return
  workspace.sideSel = clamp(workspace.sideSel + delta, 0, workspace.treeRows.high)
  let row = workspace.treeRows[workspace.sideSel]
  workspace.selectKey(row.key)
  ensureVisible(workspace.sideScroll, workspace.sideSel, workspace.rowH, workspace.sideView)

proc moveList(workspace: var Workspace, delta: int) =
  if workspace.curIds.len == 0: return
  workspace.listSel = clamp(workspace.listSel + delta, 0, workspace.curIds.high)
  ensureVisible(workspace.listScroll, workspace.listSel, workspace.rowH, workspace.listView)

proc scrollEditor(workspace: var Workspace, dy: float32) =
  let id = workspace.st.activeTabId
  if id in workspace.tabs: workspace.tabs[id].scroll += dy

proc cursorKind*(workspace: Workspace, x, y: float32): int =
  ## 0 arrow, 1 horizontal-resize, 2 vertical-resize
  let log = workspace.lay
  let gfx = 3 * workspace.scale
  if workspace.drag == dragSide or (workspace.sideOpen and abs(x - log.sidebar.w) < gfx): return 1
  if workspace.drag in {dragList, dragPanel}: return 2
  if x >= log.list.x and ((abs(y - log.list.h) < gfx) or (log.panel.h > 0 and abs(y - log.panel.y) < gfx)): return 2
  0

proc mouseMove*(workspace: var Workspace, x, y: float32): bool =
  workspace.mx = x; workspace.my = y
  let log = workspace.lay
  let subfolder = workspace.scale
  case workspace.drag
  of dragSide: workspace.st.sidebarWidth = x / subfolder
  of dragList: workspace.listHdip = y / subfolder
  of dragPanel: workspace.st.bottomPanelHeight = (log.status.y - y) / subfolder
  of dragNone: discard
  true   # hover highlight needs a repaint; cheap

proc mouseUp*(workspace: var Workspace) = workspace.drag = dragNone

proc mouseDown*(workspace: var Workspace, gfx: Gfx, x, y: float32, button: int) =
  workspace.mx = x; workspace.my = y
  let log = workspace.lay
  let subfolder = workspace.scale
  let gap = 3 * subfolder
  if workspace.sideOpen and abs(x - log.sidebar.w) < gap: workspace.drag = dragSide; return
  if x >= log.list.x and abs(y - log.list.h) < gap: workspace.drag = dragList; return
  if log.panel.h > 0 and x >= log.panel.x and abs(y - log.panel.y) < gap: workspace.drag = dragPanel; return
  if log.sidebar.contains(x, y):
    workspace.st.focusedPane = paneSidebar
    let i = int((y - log.sidebar.y - 30 * subfolder + workspace.sideScroll) / workspace.rowH)
    if y > log.sidebar.y + 30 * subfolder and i >= 0 and i < workspace.treeRows.len: workspace.activateTreeRow(i)
  elif log.list.contains(x, y):
    workspace.st.focusedPane = paneList
    let i = int((y - log.list.y - 26 * subfolder + workspace.listScroll) / workspace.rowH)
    if y > log.list.y + 26 * subfolder and i >= 0 and i < workspace.curIds.len:
      workspace.listSel = i
      workspace.openArticle(workspace.curIds[i])
  elif log.tabbar.contains(x, y):
    workspace.st.focusedPane = paneEditor
    var tx = log.tabbar.x
    for id in workspace.st.openTabs:
      let w = gfx.tabWidth(workspace, id)
      if x >= tx and x < tx + w:
        if button == 2 or x >= tx + w - 26 * subfolder: workspace.closeTab(id)
        else: workspace.st.activeTabId = id
        break
      tx += w
  elif log.editor.contains(x, y):
    workspace.st.focusedPane = paneEditor

proc wheel*(workspace: var Workspace, x, y, delta: float32) =
  let log = workspace.lay
  let step = -delta / 120 * 3 * workspace.rowH
  if log.sidebar.contains(x, y): workspace.sideScroll += step
  elif log.list.contains(x, y): workspace.listScroll += step
  elif log.editor.contains(x, y): workspace.scrollEditor(step * 1.3)
  elif log.panel.contains(x, y):
    workspace.panelScroll += step
    workspace.stickLog = false

proc keyDown*(workspace: var Workspace, virtualKey: int, ctrl, shift: bool): bool =
  result = true
  if ctrl:
    case virtualKey
    of VK_OEM3: workspace.st.isBottomPanelOpen = not workspace.st.isBottomPanelOpen
    of ord('B'): workspace.sideOpen = not workspace.sideOpen
    of ord('T'): workspace.cycleTheme(if shift: -1 else: 1)
    of ord('W'): workspace.closeTab(workspace.st.activeTabId)
    of ord('D'):
      let id = workspace.st.activeTabId
      if id.len > 0:
        workspace.st.articles[id].bookmarked = not workspace.st.articles[id].bookmarked
        if workspace.onBookmark != nil: workspace.onBookmark(id, workspace.st.articles[id].bookmarked)
    of ord('R'): workspace.wantRefresh = true
    of ord('1'): workspace.st.focusedPane = paneSidebar
    of ord('2'): workspace.st.focusedPane = paneList
    of ord('3'): workspace.st.focusedPane = paneEditor
    of VK_TAB:
      let n = workspace.st.openTabs.len
      if n > 0:
        let i = workspace.st.openTabs.find(workspace.st.activeTabId)
        workspace.st.activeTabId = workspace.st.openTabs[(i + (if shift: -1 else: 1) + n) mod n]
    else: result = false
    return
  if virtualKey == VK_F5:
    workspace.wantRefresh = true
    return
  const page = 8
  case workspace.st.focusedPane
  of paneSidebar:
    case virtualKey
    of VK_UP: workspace.moveTree(-1)
    of VK_DOWN: workspace.moveTree(1)
    of VK_PRIOR: workspace.moveTree(-page)
    of VK_NEXT: workspace.moveTree(page)
    of VK_HOME: workspace.moveTree(-1000)
    of VK_END: workspace.moveTree(1000)
    of VK_RETURN, VK_RIGHT, VK_LEFT:
      if workspace.sideSel < workspace.treeRows.len and workspace.treeRows[workspace.sideSel].folder:
        let row = workspace.treeRows[workspace.sideSel]
        if virtualKey == VK_RETURN or (virtualKey == VK_RIGHT) != row.expanded: workspace.activateTreeRow(workspace.sideSel)
      elif virtualKey == VK_RETURN: workspace.st.focusedPane = paneList
    of VK_TAB: workspace.st.focusedPane = paneList
    else: result = false
  of paneList:
    case virtualKey
    of VK_UP: workspace.moveList(-1)
    of VK_DOWN: workspace.moveList(1)
    of VK_PRIOR: workspace.moveList(-page)
    of VK_NEXT: workspace.moveList(page)
    of VK_HOME: workspace.moveList(-100000)
    of VK_END: workspace.moveList(100000)
    of VK_RETURN:
      if workspace.listSel < workspace.curIds.len: workspace.openArticle(workspace.curIds[workspace.listSel])
      workspace.st.focusedPane = paneEditor
    of VK_TAB: workspace.st.focusedPane = if shift: paneSidebar else: paneEditor
    else: result = false
  of paneEditor:
    let lineHeight = workspace.rowH
    case virtualKey
    of VK_UP: workspace.scrollEditor(-lineHeight)
    of VK_DOWN: workspace.scrollEditor(lineHeight)
    of VK_PRIOR: workspace.scrollEditor(-lineHeight * 12)
    of VK_NEXT: workspace.scrollEditor(lineHeight * 12)
    of VK_HOME: workspace.scrollEditor(-1e9)
    of VK_END: workspace.scrollEditor(1e9)
    of VK_TAB: workspace.st.focusedPane = if shift: paneList else: paneSidebar
    else: result = false

proc resize*(workspace: var Workspace, w, h: float32) =
  workspace.w = w; workspace.h = h
