## The main window: a dense, keyboard-first layout in the style of SignalGrid on glassui.
## Top strip, SOURCES (folders and feeds), STORIES (one line each), READ (full text of the selected story),
## or instead of STORIES + READ the time grid (stories per feed and hour). All state is in `Reader`.
import std/[times, unicode, sets, tables, strutils, uri, os]
import winim/lean
import winim/shell
import glassui/[glassdialog, imguilite]
import feedcore/htmlsanitize
import store, queries, refresh, fulltext, grid
import textloader, daemonfeed
import feedlink
from feedbackend import FeedEntry, fmBuiltin, dsNever, dsAuto

const
  Width = 1400'i32         # default window size; the user resizes it
  Height = 860'i32
  MinWidth = 900'i32
  MinHeight = 500'i32
  ClockTimer = 2
  RefreshTimer = 3
  StripY = 50'f32
  ColumnsY = 78'f32
  SourcesW = 240'f32       # default widths; the user drags the column borders
  StoriesW = 560'f32
  MinColumn = 140'f32
  Gap = 6'f32
  Row = 22'f32             # one line per story / feed
  AutoRefreshSec = 15 * 60
  MaxReadBytes = 60_000
  Prefetch = 2             # stories after the selected one whose text is loaded ahead
  HeatRgb = 0xFF8C42          # SignalGrid's heat orange
  KeyHelp = "j/k story  J/K feed  space/b page  o open  m read  s star  u unread  r refresh  / search  g grid  Esc quit"

type
  TreeRow = object
    isFolder: bool
    id: int64
    depth: int
    label: string
    unread: int
    failed: bool
  TextState = enum tsNone, tsLoading, tsDone
  Reader = ref object
    db: PDb
    stateFile: string
    dialog: GlassDialog
    feeds: seq[FeedInfo]
    tree: seq[TreeRow]
    feedId, folderId: int64     # both 0 = all feeds
    cellHour: int64             # > 0: STORIES shows the grid cell (feedId, this unix hour)
    shown: seq[StoryRow]
    unreadOnly: bool
    sel: int                    # index into shown, -1 = none
    body: StoryBody
    full: string
    textState: TextState
    requested: HashSet[int64]   # story ids queued for the text loader
    search: string              # fixed-capacity edit buffer
    focusSearch, scrollSel, toTop: bool
    pageScroll: float32
    gridView: bool
    heat: Heat
    status: string
    refreshing: bool
    lastRefresh: float
    daemonRowid: int64          # highest feeds.db rowid already stored (daemon mode)
    sourcesW, storiesW: float32
    winW, winH: int32           # window size from layout.txt, for the start

proc cut(text: string, runes: int): string =
  if text.runeLen <= runes: text else: text.runeSubStr(0, max(runes - 1, 0)) & "…"

proc age(t: int64): string =
  let s = max(getTime().toUnix() - t, 0)
  if s < 3600: $(s div 60) & "m" elif s < 86400: $(s div 3600) & "h" else: $(s div 86400) & "d"

proc ageColor(t: int64): int =
  let s = getTime().toUnix() - t
  if s < 3600: HeatRgb elif s < 6 * 3600: 0xE8C547 elif s < 86400: 0x9FB4C7 else: 0x7A828C

proc buildTree(r: Reader, folders: seq[FolderInfo]) =
  ## Folders always open, feeds below their folder; walked with a stack, so the depth is unlimited.
  var subfolders = initTable[int64, seq[int]]()
  for i, f in folders: subfolders.mgetOrPut(f.parent, @[]).add i
  var feedsIn = initTable[int64, seq[int]]()
  for i, f in r.feeds: feedsIn.mgetOrPut(f.folderId, @[]).add i
  r.tree = @[]
  var stack: seq[tuple[folder: bool, index, depth: int]]
  proc pushLevel(parent: int64, depth: int) =
    for i in countdown(feedsIn.getOrDefault(parent).high, 0): stack.add (false, feedsIn[parent][i], depth)
    for i in countdown(subfolders.getOrDefault(parent).high, 0): stack.add (true, subfolders[parent][i], depth)
  pushLevel(0, 0)
  while stack.len > 0:
    let todo = stack.pop()
    if todo.folder:
      let f = folders[todo.index]
      r.tree.add TreeRow(isFolder: true, id: f.id, depth: todo.depth, label: f.name, unread: f.unread)
      pushLevel(f.id, todo.depth + 1)
    else:
      let f = r.feeds[todo.index]
      r.tree.add TreeRow(id: f.id, depth: todo.depth, label: f.title, unread: f.unread, failed: f.error.len > 0)

proc reloadCounts(r: Reader) =
  r.feeds = r.db.feedInfos()
  r.buildTree(r.db.folderInfos(r.feeds))
  if r.gridView: r.heat = r.db.heat(getTime().toUnix())

proc reload(r: Reader) =
  ## Re-reads feeds and the story list; the selected story stays selected when it is still in the list.
  r.reloadCounts()
  let keep = if r.sel in 0 ..< r.shown.len: r.shown[r.sel].id else: 0
  let query = fromBuffer(r.search).strip()
  r.shown = if query.len > 0: r.db.storiesByIds(r.db.searchStories(query, 300))
            elif r.cellHour > 0: r.db.storiesByIds(r.db.cellIds(r.feedId, r.cellHour))
            else: r.db.stories(r.feedId, r.unreadOnly, folderId = r.folderId)
  r.sel = -1
  for i, s in r.shown:
    if s.id == keep: r.sel = i

proc queue(r: Reader, i: int) =
  if i notin 0 ..< r.shown.len: return
  let id = r.shown[i].id
  if id in r.requested or r.db.cachedText(id).found: return
  r.requested.incl id
  queueText(r.dialog.hwnd, id, r.db.storyBody(id).url)

proc select(r: Reader, i: int) =
  if i notin 0 ..< r.shown.len: return
  r.sel = i
  let id = r.shown[i].id
  r.body = r.db.storyBody(id)
  let cached = r.db.cachedText(id)
  r.full = cached.text
  r.textState = if cached.found: tsDone elif r.body.url.len > 0: tsLoading else: tsDone
  for k in 0 .. Prefetch: r.queue(i + k)
  if not r.shown[i].read:
    r.db.setRead(id); r.shown[i].read = true   # stays in an unread-only list until the next reload
    r.reloadCounts()
  r.scrollSel = true; r.toTop = true

proc collectTexts(r: Reader) =
  for done in pollText():
    if done.error.len == 0: r.db.storeText(done.id, done.text)   # errors are not cached: the next selection tries again
    else: r.requested.excl done.id
    if r.sel in 0 ..< r.shown.len and r.shown[r.sel].id == done.id:
      r.full = done.text; r.textState = tsDone
      if done.error.len > 0: r.status = "Full text: " & done.error

proc redrawTick(hwnd: HWND, msg: UINT, id: UINT_PTR, time: DWORD) {.stdcall.} =
  discard InvalidateRect(hwnd, nil, FALSE)

proc startRefreshNow(r: Reader, manual = true) =
  if r.refreshing: return
  r.lastRefresh = epochTime()
  if r.db.startRefresh(r.stateFile, defaultPolicy(manual),
                       proc (context: int) {.nimcall, gcsafe.} = discard InvalidateRect(HWND(context), nil, FALSE),
                       int(r.dialog.hwnd)):
    r.refreshing = true
    r.status = "Refreshing ..."
    discard SetTimer(r.dialog.hwnd, RefreshTimer, 500, redrawTick)   # the fetcher notifies only at the end: show progress

proc collectRefresh(r: Reader) =
  let c = r.db.pollRefresh()
  if c.changed: r.reload()
  if not c.ready:
    r.status = "Refreshing ... " & $(c.outcome.feedsOk + c.outcome.feedsFailed) & " feeds, " & $c.outcome.newStories & " new"
    return
  r.refreshing = false
  discard KillTimer(r.dialog.hwnd, RefreshTimer)
  r.status = $c.outcome.newStories & " new stories, " & $c.outcome.feedsFailed & " feeds failed"

proc collectLink(r: Reader) =
  ## Events of the feedlink thread: which way is active, new stories from the daemon, feed-list changes.
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    if not r.refreshing: r.status = event.status
    if event.feedsChanged:
      var known = initHashSet[string]()
      for e in event.feeds: known.incl e.url
      for f in r.feeds:   # feeds imported after the daemon took the list over are subscribed now
        if f.url notin known: linkAddFeed(f.url, f.title)
      if r.db.adoptDaemonFeeds(event.feeds): r.reloadCounts()
    if event.modeChanged and event.mode == fmBuiltin: r.startRefreshNow(manual = false)   # the own fetching takes over
    if event.newData:
      let (added, last) = r.db.mergeDaemonRows(daemonDbPath(r.stateFile.parentDir), r.daemonRowid)
      r.daemonRowid = last
      if added > 0: r.reload()
      linkAck(event.upTo)   # the stories are stored: acknowledge exactly that far

proc openInBrowser(url: string) =
  if url.len > 0: discard ShellExecuteW(HWND(0), newWideCString("open"), newWideCString(url), nil, nil, SW_SHOWNORMAL)

proc pickSource(r: Reader, row: TreeRow) =
  r.feedId = if row.isFolder: 0 else: row.id
  r.folderId = if row.isFolder: row.id else: 0
  r.cellHour = 0; r.search = toBuffer("", 256); r.sel = -1
  r.reload()

proc stepFeed(r: Reader, delta: int) =
  var at = -1
  for i, row in r.tree:
    if (row.isFolder and row.id == r.folderId) or (not row.isFolder and row.id == r.feedId and r.folderId == 0): at = i
  let next = at + delta
  if next < 0 or r.tree.len == 0: r.feedId = 0; r.folderId = 0; r.cellHour = 0; r.reload()   # above the first: all feeds
  elif next < r.tree.len: r.pickSource(r.tree[next])

proc handleKeys(r: Reader, pageH: float32) =
  for c in typedKeys():
    case c
    of 'j': r.select(if r.sel < 0: 0 else: min(r.sel + 1, r.shown.high))
    of 'k': r.select(max(r.sel - 1, 0))
    of 'J': r.stepFeed(1)
    of 'K': r.stepFeed(-1)
    of ' ': r.pageScroll = pageH - 3 * Row
    of 'b': r.pageScroll = -(pageH - 3 * Row)
    of 'o': openInBrowser(r.body.url)
    of 'm':
      if r.sel >= 0:
        r.shown[r.sel].read = not r.shown[r.sel].read
        r.db.setRead(r.shown[r.sel].id, r.shown[r.sel].read); r.reloadCounts()
    of 's':
      if r.sel >= 0:
        r.db.toggleStar(r.shown[r.sel].id); r.shown[r.sel].starred = not r.shown[r.sel].starred
    of 'u': r.unreadOnly = not r.unreadOnly; r.cellHour = 0; r.reload()
    of 'r':
      if linkBuiltinActive(): r.startRefreshNow() else: linkRefresh()
    of '/': r.focusSearch = true
    of 'g':
      r.gridView = not r.gridView
      if r.gridView: r.heat = r.db.heat(getTime().toUnix())
    else: discard

proc drawStrip(r: Reader) =
  var unread, failed = 0
  for f in r.feeds:
    unread += f.unread
    if f.error.len > 0: inc failed
  cursor(16, StripY); textColored(now().format("HH:mm"), HeatRgb)
  cursor(70, StripY); text($unread & " unread")
  cursor(180, StripY); textMuted($r.feeds.len & " feeds")
  if failed > 0:
    cursor(260, StripY); textColored($failed & " failing", 0xE05A4F)
  cursor(360, StripY); textMuted(if r.unreadOnly: "[UNREAD]" else: "[ALL]")
  cursor(440, StripY); textColored(if r.gridView: "[GRID]" else: "[LIST]", HeatRgb)
  cursor(520, StripY); itemWidth(260)
  if r.focusSearch: focusNext(); r.focusSearch = false
  if input("##search", r.search):
    r.cellHour = 0; r.sel = -1; r.reload()
  cursor(800, StripY); help(r.status)

proc drawSources(r: Reader, h: float32) =
  var pick = -1
  if beginList("##sources", 14, ColumnsY, r.sourcesW, h):
    cursor(4, 4)
    if selectable("##all", r.sourcesW - 20, Row - 2): r.feedId = 0; r.folderId = 0; r.cellHour = 0; r.reload()
    cursor(10, 6); textScaled("ALL", 1, r.feedId == 0 and r.folderId == 0)
    var y = 4 + Row
    for i, row in r.tree:
      let x = 10 + float32(min(row.depth, 6)) * 12
      let on = (row.isFolder and row.id == r.folderId) or (not row.isFolder and row.id == r.feedId and r.folderId == 0)
      cursor(4, y)
      if selectable("##t" & $i, r.sourcesW - 20, Row - 2): pick = i
      if on: ensureVisible()
      if row.failed:
        cursor(x - 7, y + 8); rect(4, 4, 0xE05A4F)
      cursor(x, y + 2)
      let label = cut(if row.isFolder: row.label.toUpper() else: row.label, int((r.sourcesW - 74) / 8) - min(row.depth, 6) * 2)
      if row.isFolder: textScaled(label, 0.85, on) elif row.unread > 0: textScaled(label, 1, on) else: textMuted(label)
      if row.unread > 0:
        cursor(r.sourcesW - 50, y + 3); help($row.unread)
      y += Row
  endCard()
  if pick >= 0: r.pickSource(r.tree[pick])

proc drawStories(r: Reader, x, w, h: float32) =
  var pick = -1
  # one feed listed (not a search, which spans all feeds): its name in every row is noise
  let oneFeed = r.feedId != 0 and fromBuffer(r.search).strip().len == 0
  if beginList("##stories", x, ColumnsY, w, h):
    for i, s in r.shown:
      let y = 4 + float32(i) * Row
      cursor(4, y)
      if selectable("##s" & $s.id, w - 20, Row - 2): pick = i
      if i == r.sel:
        cursor(4, y); rect(3, Row - 2, HeatRgb)
        if r.scrollSel: ensureVisible()
      cursor(12, y + 2); textColored(age(s.published), ageColor(s.published))
      if not oneFeed:
        cursor(52, y + 3); help(cut(s.feedTitle, 16))
      cursor(if oneFeed: 52 else: 180, y + 2)
      let title = (if s.starred: "* " else: "") & s.title
      if s.read: textMuted(title) else: text(title)   # the list clips what does not fit
    if r.shown.len == 0:
      cursor(10, 6); textMuted("Nothing to show.")
  endCard()
  r.scrollSel = false
  if pick >= 0: r.select(pick)

proc drawRead(r: Reader, x, w, h: float32) =
  if beginList("##read", x, ColumnsY, w, h):
    if r.toTop: scrollTo(0); r.toTop = false
    if r.pageScroll != 0: scrollBy(r.pageScroll); r.pageScroll = 0
    if r.sel < 0:
      cursor(12, 10); textMuted("Select a story (j/k).")
    else:
      let s = r.shown[r.sel]
      let content = if r.full.len > r.body.text.len: r.full else: r.body.text   # some feeds carry more than the page extraction finds
      let words = strutils.splitWhitespace(content).len
      var host = ""
      try: host = parseUri(r.body.url).hostname except CatchableError: discard
      cursor(12, 8); headline(r.body.title, w - 40)
      var meta = s.feedTitle
      if r.body.author.len > 0: meta.add "  ·  " & r.body.author
      meta.add "  ·  " & fromUnix(s.published).local.format("yyyy-MM-dd HH:mm") & "  ·  " & $max(words div 220, 1) & " min"
      if host.len > 0: meta.add "  ·  " & host
      help(meta, w - 40)
      case r.textState
      of tsLoading: textColored("loading full text ...", HeatRgb)
      of tsDone:
        if r.full.len == 0 and r.body.url.len > 0: textMuted("no full text found, feed text below (o opens the page)")
      of tsNone: discard
      text(" ")
      textWrapped(cutUtf8(content, MaxReadBytes), w - 40)
      text(" ")
  endCard()

proc drawGrid(r: Reader, x, w, h: float32) =
  const LabelW = 190'f32
  let cw = (w - LabelW - 30) / grid.Hours.float32
  var pick: tuple[feed, hour: int64]
  if beginList("##grid", x, ColumnsY, w, h):
    for col in countup(0, grid.Hours - 1, 6):   # hour labels every 6 hours, oldest left
      cursor(LabelW + float32(col) * cw, 4)
      help(fromUnix((r.heat.firstHour + col) * 3600).local.format("HH") & "h")
    var y = 4 + Row
    for f in r.feeds:
      let counts = r.heat.counts.getOrDefault(f.id)
      cursor(4, y)
      if selectable("##g" & $f.id, w - 20, Row - 2):
        let col = int((itemMouseX() - LabelW + 4) / cw)
        if col in 0 ..< grid.Hours and counts[col] > 0: pick = (f.id, r.heat.firstHour + col)
      cursor(10, y + 3); help(cut(f.title, 24))
      for col in 0 ..< grid.Hours:
        cursor(LabelW + float32(col) * cw, y + 2)
        let level = r.heat.level(counts[col])
        rect(cw - 1, Row - 6, HeatRgb, if level > 0: level else: 0.06)
      y += Row
  endCard()
  if pick.feed != 0:
    r.feedId = pick.feed; r.folderId = 0; r.cellHour = pick.hour; r.gridView = false
    r.search = toBuffer("", 256); r.sel = -1; r.reload()
    r.status = $r.shown.len & " stories " & fromUnix(pick.hour * 3600).local.format("ddd HH") & ":00" & " (pick a feed to leave)"

proc draw(r: Reader) =
  r.collectLink()
  if r.refreshing: r.collectRefresh()
  elif linkBuiltinActive() and epochTime() - r.lastRefresh > AutoRefreshSec: r.startRefreshNow(manual = false)
  r.collectTexts()
  let (winW, winH) = r.dialog.size
  let width = winW.float32
  let h = winH.float32 - ColumnsY - 32
  r.handleKeys(h)
  r.drawStrip()
  r.drawSources(h)
  let x = 14 + r.sourcesW + Gap
  if r.gridView:
    r.drawGrid(x, width - x - 14, h)
  else:
    r.drawStories(x, r.storiesW, h)
    let rx = x + r.storiesW + Gap
    r.drawRead(rx, width - rx - 14, h)
  # column borders, drawn last so they sit on top; each column keeps at least MinColumn
  r.sourcesW = clamp(r.sourcesW + splitter("##split1", x - Gap, ColumnsY, Gap, h), MinColumn, width - 28 - 2 * Gap - r.storiesW - MinColumn)
  if not r.gridView:
    r.storiesW = clamp(r.storiesW + splitter("##split2", x + r.storiesW, ColumnsY, Gap, h), MinColumn, width - x - 14 - Gap - MinColumn)
  cursor(18, winH.float32 - 26); help(KeyHelp)

proc layoutFile(r: Reader): string = r.stateFile.parentDir / "layout.txt"

proc loadLayout(r: Reader) =
  ## "sourcesW storiesW windowW windowH"; missing or broken values: the defaults.
  r.sourcesW = SourcesW; r.storiesW = StoriesW; r.winW = Width; r.winH = Height
  try:
    let parts = strutils.splitWhitespace(readFile(r.layoutFile))
    if parts.len >= 2:   # older files have only the two column widths
      r.sourcesW = max(parseFloat(parts[0]).float32, MinColumn); r.storiesW = max(parseFloat(parts[1]).float32, MinColumn)
    if parts.len >= 4:
      r.winW = max(int32(parseInt(parts[2])), MinWidth); r.winH = max(int32(parseInt(parts[3])), MinHeight)
  except CatchableError: discard

proc saveLayout(r: Reader) =
  let (w, h) = r.dialog.size
  try: writeFile(r.layoutFile, $int(r.sourcesW) & " " & $int(r.storiesW) & " " & $w & " " & $h)
  except CatchableError: discard   # widths are a convenience; a read-only folder must not block closing

proc openMainWindow*(db: PDb, stateFile: string, onClosed: proc ()) =
  let r = Reader(db: db, stateFile: stateFile, search: toBuffer("", 256), sel: -1, status: "Ready")
  r.loadLayout()
  r.reload()
  r.dialog = openGlassDialog(0, "reader2", r.winW, r.winH, 30, false, proc (d: GlassDialog) = r.draw(),
                             proc () = r.saveLayout(); stopLink(); onClosed())
  r.dialog.makeResizable(MinWidth, MinHeight)
  discard SetTimer(r.dialog.hwnd, ClockTimer, 30_000, redrawTick)   # clock, auto refresh and refresh progress
  # which way fetches is decided on the feedlink thread; its first event starts the own fetching when there is no daemon
  let workDir = stateFile.parentDir
  startLink(LinkConfig(appId: DaemonAppId, workDir: workDir, intervalMinutes: AutoRefreshSec div 60, maxAgeDays: 0,
                       setting: (if feedDaemonNever(workDir): dsNever else: dsAuto), feeds: db.toEntries(),
                       hwnd: int(r.dialog.hwnd),
                       notify: proc (target: int, msg: uint32) {.nimcall, gcsafe.} = discard InvalidateRect(HWND(target), nil, FALSE)))
