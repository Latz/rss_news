## reader's main window: SignalGrid's dense terminal look and keys (Direct2D, j/k with counts, gg/G, `:` commands,
## mode chip, `?` help) on the reader store (folders, OPML, FTS5 search) with reader2's full text in the READ pane.
## SOURCES | STORIES | READ, a top strip and a status line. State is module-level, like SignalGrid's app.nim.
import std/[strutils, times, tables, sets, algorithm, math]
from std/unicode import runeLen
import feedcore/[fetcher, feedrules]
from feedcore/htmlsanitize import cutUtf8
import feedlink
from feedbackend import fmBuiltin, dsRemote
import store, queries, refresh, opml, fulltext, grid, feedsfile
from std/os import `/`, fileExists
import ../../../../reader2/Windows/src/reader2/[textloader, daemonfeed, settings, settingsdlg]
import ../../../../SignalGrid/Windows/src/gfx
from ../../../../SignalGrid/common/src/types import fit, wrap
import win, cmdline, prefs

const
  AppId = "reader"                # feeddaemon app id
  ClockTimer = 1
  RefreshTimer = 2
  FileTimer = 3                   # settles a burst of file events before settings.json / feeds.json are read
  FileSettleMs = 300
  AutoRefreshSec = 15 * 60
  ReloadEverySec = 3.0
  Prefetch = 2                    # stories after the selected one whose page is loaded ahead
  ReadingPriority = -10           # text loader: the selected story first, then the ones after it
  FeedFullChars = 1200            # a feed text this long is the article itself; shorter ones are teasers
  MaxReadBytes = 60_000
  KeyCols = 6                     # READ: width of the SRC / TIME / ... labels

type
  NavKind = enum nkAll, nkStar, nkFolder, nkFeed
  NavRow = object
    kind: NavKind
    id, folderId: int64
    depth: int
    label, url: string
    unread: int
    failed: bool
  Mode = enum mNormal, mSearch, mCmd
  SortCol = enum scNone, scAge, scSource, scTitle
  Pane = enum pSources, pStories, pRead
  RLine = object                  # one line of the READ pane
    key, text: string             # key: a dim label in front ("" = plain line)
    color: Color
    bold: bool

let
  cBg = col(0x0d0e11)
  cPanel = col(0x101216)
  cBar = col(0x0a0b0d)
  cRow = col(0x14171c)
  cLine = col(0x1f232b)
  cText = col(0xc9d1d9)
  cBright = col(0xf0f6fc)
  cDim = col(0x6e7681)
  cDimmer = col(0x3d434c)
  cAccent = col(0x58a6ff)
  cStripe = col(0x14171c)
  cHover = col(0x1d2735)
  cSel = col(0x254a78)
  cSelDim = col(0x2a3441)
  cHot = col(0xff7b3a)
  cGood = col(0x3fb950)
  cBad = col(0xf85149)
  cWarn = col(0xd29922)
  cStar = col(0xf2cc60)

var
  db: PDb
  workDir, stateFile: string
  prefsPath, feedsPath: string    # settings.json and feeds.json in workDir
  prefsSeen, feedsSeen = ""        # their text as last written or read here: a file event with this text is our own
  feedList: seq[FeedInfo]
  folderList: seq[FolderInfo]
  nav: seq[NavRow]
  navSel, navTop, selPos, topPos = 0
  view: seq[StoryRow]
  starred = 0
  focus = pStories
  mode = mNormal
  query, cmdBuf, msg = ""
  showHelp = false
  unreadOnly = true              # `u`: hide read headlines
  hideEmpty = true               # `e`: hide feeds without unread headlines and folders without unread feeds
  showRead = true
  sortCol = scNone
  sortRev = false
  pending: Pending
  heatMap: Heat
  gspark: array[grid.Hours, int]
  lastMinute = -1'i64
  # READ pane
  readFor = 0'i64                 # story shown, 0 = none
  readRow: StoryRow
  body: StoryBody
  full = ""                       # page text from the text loader / cache
  loading = false
  readLines: seq[RLine]
  readKey = ""                    # what readLines were built for
  readTop = 0
  requested: HashSet[int64]       # story ids queued for the text loader
  picked = false                  # the user moved to a story: shown in READ, it counts as read (not the automatic first one)
  # fetching
  refreshing = false
  refreshInfo = ""                # progress of the own fetching, in the top strip (the status line stays for messages)
  lastRefresh = 0.0
  reloadPending = false           # new stories arrived while fetching, the lists are reloaded at most every ReloadEverySec
  lastReload = 0.0
  daemon: DaemonSettings
  daemonRowid = 0'i64
  feedStatus = ""
  # look
  pageText = true
  wrapHeadlines = false          # a headline continues on a second line (list rows are two lines high)
  navCols = 32                   # feed list width in characters (drag the border or Settings)
  readPct = 55                   # READ pane, percent of the room right of the feed list
  dragging = 0                   # 1: dragging the border of the feed list, 2: the border of READ
  fontName = DefaultFont
  fontPt = DefaultPt
  dpiScale = 1'f32
  # layout of the last frame (mouse)
  lyW, lyNavW, lyCenX, lyCenW, lyReadX, lyY0, lyListY: float32
  lyListRows, lyNavRows, lyReadRows = 0
  hoverRow = -1
  deleting: NavRow                # :del waits for `y`: the feed or folder to delete (kind nkAll = nothing asked)

# ---------------------------------------------------------------- helpers
proc nowUnix(): int64 = getTime().toUnix

proc ageStr(seconds: int64): string =
  if seconds < 60: "now"
  elif seconds < 3600: $(seconds div 60) & "m"
  elif seconds < 86400: $(seconds div 3600) & "h"
  elif seconds < 86400 * 14: $(seconds div 86400) & "d"
  elif seconds div 86400 div 7 <= 52: $(seconds div 86400 div 7) & "w"
  else:
    let halves = seconds * 2 div (86400 * 365)   # years in steps of 0.5
    $(halves div 2) & (if halves mod 2 == 1: ".5y" else: "y")

proc ageHeat(age: int64): Color =
  const stops = [(0'i64, 0xff5722'u32), (900'i64, 0xff9800'u32), (3600'i64, 0xffca28'u32),
                 (21600'i64, 0x9ccc65'u32), (86400'i64, 0x26a69a'u32), (259200'i64, 0x546e7a'u32)]
  if age >= stops[^1][0]: return col(stops[^1][1])
  for i in 1 ..< stops.len:
    if age < stops[i][0]:
      let t = float32(age - stops[i - 1][0]) / float32(stops[i][0] - stops[i - 1][0])
      return lerp(col(stops[i - 1][1]), col(stops[i][1]), t)
  col(stops[^1][1])

proc feedColor(name: string): Color =
  ## A stable pastel colour per feed name (SignalGrid's hsl(hash, 0.55, 0.68)).
  var hash = 14695981039346656037'u64
  for c in name: hash = (hash xor c.uint64) * 1099511628211'u64
  let h = float32(hash mod 360)
  proc f(n: float32): float32 =
    let k = (n + h / 30) mod 12
    0.68 - 0.55 * min(0.68, 0.32) * max(-1'f32, min(min(k - 3, 9 - k), 1'f32))
  Color(r: f(0), g: f(8), b: f(4), a: 1)

proc wantsPage(feedText: string): bool = pageText and feedText.len < FeedFullChars

proc savePrefs() =
  try: prefsSeen = writePrefs(prefsPath, Prefs(font: fontName, fontPt: fontPt, pageText: pageText, wrapHeadlines: wrapHeadlines, navCols: navCols, readPct: readPct, daemon: daemon))
  except CatchableError as e: msg = "settings not saved: " & e.msg

proc loadPrefs() =
  let (p, text) = readPrefs(prefsPath, workDir)
  prefsSeen = text
  fontName = p.font
  fontPt = p.fontPt
  pageText = p.pageText
  wrapHeadlines = p.wrapHeadlines
  navCols = p.navCols
  readPct = p.readPct
  daemon = p.daemon

proc writeFeedsFile() =
  ## The subscriptions after a change made here. The watcher sees the write and finds the text it knows.
  try:
    let text = db.feedsToJson()
    if text != feedsSeen:
      writeFileAtomic(feedsPath, text)
      feedsSeen = text
  except CatchableError as e: msg = "feeds.json not saved: " & e.msg

proc applyFont() = gfxFont(fontName, float32(fontPt) * dpiScale)

# ---------------------------------------------------------------- model
proc currentId(): int64 = (if selPos < view.len: view[selPos].id else: 0)

proc starredCount(): int =
  let st = db.prepare("SELECT count(*) FROM story WHERE starred = 1")
  defer: finalize(st)
  if st.step(): result = int(st.colInt(0))

proc reloadCounts() =
  ## Feeds, folders and their unread counts; the selected SOURCES row stays selected while it exists.
  let keep = if navSel < nav.len: (nav[navSel].kind, nav[navSel].id) else: (nkAll, 0'i64)
  feedList = db.feedInfos()
  folderList = db.folderInfos(feedList)
  starred = starredCount()
  var total = 0
  for f in feedList: total += f.unread
  nav = @[NavRow(kind: nkAll, label: "ALL", unread: total), NavRow(kind: nkStar, label: "★ STARRED", unread: starred)]
  # folders always open, feeds below their folder; walked with a stack (reader2's buildTree)
  var subfolders = initTable[int64, seq[int]]()
  for i, f in folderList: subfolders.mgetOrPut(f.parent, @[]).add i
  var feedsIn = initTable[int64, seq[int]]()
  for i, f in feedList: feedsIn.mgetOrPut(f.folderId, @[]).add i
  var stack: seq[tuple[folder: bool, index, depth: int]]
  proc pushLevel(parent: int64, depth: int) =
    for i in countdown(feedsIn.getOrDefault(parent).high, 0): stack.add (false, feedsIn[parent][i], depth)
    for i in countdown(subfolders.getOrDefault(parent).high, 0): stack.add (true, subfolders[parent][i], depth)
  pushLevel(0, 0)
  var seen = initHashSet[int64]()   # a damaged parent loop cannot repeat folders forever
  while stack.len > 0:
    let todo = stack.pop()
    if todo.folder:
      let f = folderList[todo.index]
      if f.id in seen: continue
      seen.incl f.id
      # unread-only view: a folder's count covers everything below, so 0 means no feed with unread; the selected row stays
      if hideEmpty and f.unread == 0 and keep != (nkFolder, f.id): continue
      nav.add NavRow(kind: nkFolder, id: f.id, folderId: f.id, depth: todo.depth, label: f.name, unread: f.unread)
      pushLevel(f.id, todo.depth + 1)
    else:
      let f = feedList[todo.index]
      if hideEmpty and f.unread == 0 and keep != (nkFeed, f.id): continue
      nav.add NavRow(kind: nkFeed, id: f.id, folderId: f.folderId, depth: todo.depth, label: f.title, url: f.url,
                     unread: f.unread, failed: f.error.len > 0)
  navSel = 0
  for i, row in nav:
    if row.kind == keep[0] and row.id == keep[1]: navSel = i

proc recomputeHeat() =
  heatMap = db.heat(nowUnix())
  for i in 0 ..< grid.Hours: gspark[i] = 0
  for counts in heatMap.counts.values:
    for i in 0 ..< grid.Hours: gspark[i] += counts[i]

proc listRowH(): float32 = (if wrapHeadlines: rh * 2 else: rh)
proc listRows(): int = max(1, lyListRows)

proc ensureVisible() =
  let rows = listRows()
  let margin = min(2, rows div 4)
  if selPos < topPos + margin: topPos = max(0, selPos - margin)
  if selPos > topPos + rows - 1 - margin: topPos = max(0, selPos - rows + 1 + margin)

proc ensureNavVisible() =
  let rows = max(1, lyNavRows)
  if navSel < navTop: navTop = navSel
  if navSel >= navTop + rows: navTop = navSel - rows + 1

proc sortUp(): bool = (sortCol in {scAge, scSource, scTitle}) != sortRev   ## arrow up

proc sortView() =
  if sortCol == scNone: return
  let column = sortCol
  let reverse = sortRev
  view.sort(proc (a, b: StoryRow): int =
    result = case column
      of scAge: cmp(b.published, a.published)   # first order: newest first
      of scSource: cmp(a.feedTitle.toLowerAscii, b.feedTitle.toLowerAscii)
      of scTitle: cmp(a.title.toLowerAscii, b.title.toLowerAscii)
      of scNone: 0
    if result == 0: result = cmp(b.published, a.published)
    if reverse: result = -result)

proc rebuildView(keep = currentId()) =
  ## The story list of the selected source (or the search), sorted; `keep` stays selected when it is still in it.
  let row = nav[navSel]
  view = if query.strip().len > 0: db.storiesByIds(db.searchStories(query, 300))
         else: db.stories(feedId = (if row.kind == nkFeed: row.id else: 0), unreadOnly = unreadOnly,
                          starredOnly = row.kind == nkStar, folderId = (if row.kind == nkFolder: row.id else: 0))
  sortView()
  selPos = 0
  for i, s in view:
    if s.id == keep: selPos = i
  ensureVisible()

proc sortName(c: SortCol): string =
  case c
  of scAge: "age"
  of scSource: "source"
  of scTitle: "headline"
  of scNone: "time"

proc sortBy(c: SortCol) =
  ## A column title was clicked / its key pressed; the same column again reverses the order.
  if c == scNone: return
  if sortCol == c: sortRev = not sortRev
  else:
    sortCol = c
    sortRev = false
  rebuildView()
  msg = "sort: " & sortName(c) & " " & (if c == scAge: (if sortUp(): "newest first" else: "oldest first")
                                        else: (if sortUp(): "A-Z" else: "Z-A"))

proc showSource(): bool =
  ## The SOURCE column tells the stories of several feeds apart; the stories of one feed all have the same source.
  nav[navSel].kind != nkFeed or query.strip().len > 0

proc titleCol(): int = (if showSource(): 21 else: 9)   ## first character column of the headlines

proc headerCol(px: float32): SortCol =
  ## Column under x (pixels from the left of STORIES); mirrors drawStories.
  let c = px / cw
  if c < 3: scNone elif c < 9: scAge elif showSource() and c < 21: scSource else: scTitle

proc markRead(i: int, v: bool) =
  if i notin 0 ..< view.len or view[i].read == v: return
  db.setRead(view[i].id, v)
  view[i].read = v
  reloadCounts()

proc setFocus(p: Pane) =
  ## Leaving the headlines column: the selected headline counts as read now.
  if focus == pStories and p != pStories: markRead(selPos, true)
  focus = p

proc markViewRead() =
  db.exec("BEGIN")
  for s in view.mitems:
    if not s.read:
      db.setRead(s.id, true)
      s.read = true
  db.exec("COMMIT")
  reloadCounts()
  msg = "marked " & $view.len & " read"

proc markFeedRead() =
  ## The selected feed and every headline in it (also those beyond the list limit).
  if nav[navSel].kind != nkFeed:
    msg = "select a feed"
    return
  db.markAllRead(nav[navSel].id)
  reloadCounts()
  rebuildView()
  msg = "feed marked read"

# ---------------------------------------------------------------- full text
proc queuePage(i, priority: int) =
  ## Loads a story's page in the background, so its text is ready when it is shown.
  if i notin 0 ..< view.len: return
  let id = view[i].id
  if id in requested:
    queueText(hwnd, id, "", priority, onlyRaise = true)   # now selected / ahead: overtakes queued pages
    return
  if db.cachedText(id).found: return
  let b = db.storyBody(id)
  if b.url.len == 0 or not wantsPage(b.text): return
  requested.incl id
  queueText(hwnd, id, b.url, priority)

proc syncRead() =
  ## The READ pane follows the selected story; shown in READ counts as read.
  if selPos >= view.len:
    readFor = 0
    return
  if view[selPos].id == readFor: return
  readRow = view[selPos]
  readFor = readRow.id
  readTop = 0
  readKey = ""
  body = db.storyBody(readFor)
  let cached = db.cachedText(readFor)
  full = cached.text
  loading = not cached.found and body.url.len > 0 and wantsPage(body.text)
  for k in 0 .. Prefetch: queuePage(selPos + k, ReadingPriority + k)
  if showRead and picked: markRead(selPos, true)
  picked = false

proc collectTexts() =
  for done in pollText():
    if done.head: continue
    if done.error.len == 0: db.storeText(done.id, done.text, done.images)
    else: requested.excl done.id   # errors are not cached: the next selection tries again
    if done.id == readFor:
      full = done.text
      loading = false
      if done.error.len > 0: msg = "full text: " & done.error

proc readContent(): string =
  ## The longer of feed and page text; the feed's alone when it is complete or page text is off.
  if wantsPage(body.text) and full.len > body.text.len: full else: body.text

proc buildReadLines(cols: int) =
  readLines.setLen 0
  proc push(key, value: string, c: Color, bold = false) = readLines.add RLine(key: key, text: value, color: c, bold: bold)
  for line in wrap(body.title, cols): push("", line, cBright, true)
  push("", "", cText)
  let age = max(0'i64, nowUnix() - readRow.published)
  push("SRC", readRow.feedTitle, feedColor(readRow.feedTitle))
  if body.author.len > 0: push("BY", body.author, cText)
  push("TIME", fromUnix(readRow.published).local.format("yyyy-MM-dd HH:mm") & "  (" & ageStr(age) & " ago)", ageHeat(age))
  let content = cutUtf8(readContent(), MaxReadBytes)
  let words = content.splitWhitespace().len
  push("READ", $max(words div 220, 1) & " min  ·  " & $words & " words", cDim)
  if loading: push("", "loading full text ...", cHot)
  elif wantsPage(body.text) and full.len == 0 and body.url.len > 0:
    push("", "no full text found, feed text below (o opens the page)", cDimmer)
  push("", "", cText)
  for paragraph in content.split('\n'):
    let p = paragraph.strip()
    if p.len == 0 or p.startsWith(ImageMarker): continue   # pictures are not shown
    for line in wrap(p, cols): push("", line, cText)
    push("", "", cText)

# ---------------------------------------------------------------- fetching and the feed daemon
proc startRefreshNow(manual = true) =
  if refreshing: return
  lastRefresh = epochTime()
  if db.startRefresh(stateFile, defaultPolicy(manual), wakeContext, int(hwnd)):
    refreshing = true
    setTimer(RefreshTimer, 500)   # the fetcher notifies only at the end: show progress

proc collectRefresh() =
  let c = db.pollRefresh()
  if c.changed: reloadPending = true
  if reloadPending and (c.ready or epochTime() - lastReload > ReloadEverySec):   # not every 500 ms: ~16 ms per reload, 316 in 80 s measured
    reloadPending = false
    lastReload = epochTime()
    reloadCounts()
    rebuildView()
    recomputeHeat()
  if not c.ready:
    refreshInfo = "fetching " & $(c.outcome.feedsOk + c.outcome.feedsFailed) & " feeds, " & $c.outcome.newStories & " new"
    return
  refreshing = false
  refreshInfo = ""
  killTimer(RefreshTimer)
  msg = $c.outcome.newStories & " new stories, " & $c.outcome.feedsFailed & " feeds failed"

proc refreshNow() =
  if linkBuiltinActive(): startRefreshNow()
  else:
    linkRefresh()
    msg = "refresh asked from the feed daemon"

proc linkConfig(): LinkConfig =
  LinkConfig(appId: AppId, workDir: workDir, intervalMinutes: AutoRefreshSec div 60, maxAgeDays: 0,
             setting: daemon.setting, remoteUrl: daemon.url, remoteToken: daemon.token,
             remoteInsecure: daemon.insecure, remoteCall: daemonfeed.remoteCall, feeds: db.toEntries(),
             hwnd: int(hwnd), notify: wake)

proc reloadFeedsFile(startup = false) =
  ## feeds.json changed (or is read at start): the store is made to match it. At start nothing is reloaded, appInit does.
  let text = try: readFile(feedsPath) except CatchableError: return
  if text == feedsSeen: return
  feedsSeen = text
  let res = db.applyFeedsJson(text)
  if not res.ok:
    msg = "feeds.json not applied: " & res.error
    return
  if not startup:
    reloadCounts()
    rebuildView()
    recomputeHeat()
    linkSetFeeds(db.toEntries())
    if res.added > 0 and linkBuiltinActive(): startRefreshNow()
  msg = "feeds.json: " & $res.added & " added, " & $res.removed & " removed, " & $res.changed & " changed"

proc reloadPrefsFile() =
  ## settings.json changed: font, page text and daemon follow it.
  let text = try: readFile(prefsPath) except CatchableError: return
  if text == prefsSeen: return
  prefsSeen = text
  let parsed = parsePrefs(text)
  if not parsed.ok:
    msg = "settings.json is not valid JSON, the settings stay as they are"
    return
  let p = parsed.prefs
  if p.font != fontName or p.fontPt != fontPt:
    fontName = p.font
    fontPt = p.fontPt
    applyFont()
  if p.pageText != pageText:
    pageText = p.pageText
    readFor = 0                         # shown again with the new rule
  wrapHeadlines = p.wrapHeadlines
  navCols = p.navCols
  readPct = p.readPct
  if p.daemon != daemon:
    daemon = p.daemon
    daemonRowid = 0
    restartLink(linkConfig())

proc appFilesChanged*() =
  ## One of the watched files changed (WM_FILECHANGED); an editor writes in several steps, so wait a moment.
  setTimer(FileTimer, FileSettleMs)

proc collectLink() =
  ## Events of the feedlink thread: which way is active, new stories from the daemon, feed-list changes.
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    feedStatus = event.status
    if event.feedsChanged:
      var known = initHashSet[string]()
      for e in event.feeds: known.incl e.url
      for f in feedList:   # feeds added while the daemon was away are subscribed now
        if f.url notin known: linkAddFeed(f.url, f.title)
      if db.adoptDaemonFeeds(event.feeds):
        reloadCounts()
        writeFeedsFile()
    if event.modeChanged and event.mode == fmBuiltin: startRefreshNow(manual = false)   # the own fetching takes over
    if event.newData:
      var added = 0
      if daemon.setting == dsRemote: added = db.storeArticles(event.articles)
      else: (added, daemonRowid) = db.mergeDaemonRows(daemonDbPath(workDir), daemonRowid)
      if added > 0:
        reloadCounts()
        rebuildView()
        recomputeHeat()
      linkAck(event.upTo)

proc onSettingsOk(res: SettingsResult) =
    let shown = res.look.fonts[colReading]
    if shown.font != fontName or shown.size != fontPt or res.look.pageText != pageText or res.look.wrapHeadlines != wrapHeadlines or
       res.look.navCols != navCols or res.look.readPct != readPct:
      wrapHeadlines = res.look.wrapHeadlines
      navCols = clamp(res.look.navCols, NavCols.a, NavCols.b)
      readPct = clamp(res.look.readPct, ReadPcts.a, ReadPcts.b)
      fontName = shown.font; fontPt = clamp(shown.size, 8, 40); pageText = res.look.pageText
      applyFont(); savePrefs()
    if res.feedsChanged:
      db.applyFeedRows(res.feeds)
      navSel = 0
      reloadCounts()
      rebuildView(0)
      writeFeedsFile()
    if res.daemon != daemon:
      daemon = res.daemon
      savePrefs()
      daemonRowid = 0                  # a different daemon, a different feeds.db position
      restartLink(linkConfig())
    if res.feedsChanged:
      linkSetFeeds(db.toEntries())     # after a restart too: restartLink drops queued commands
      if linkBuiltinActive(): startRefreshNow()
    invalidate()

proc openSettings() =
  var look = defaultLook()
  look.fonts[colReading] = ColumnFont(font: fontName, size: fontPt)
  look.pageText = pageText
  look.wrapHeadlines = wrapHeadlines
  look.navCols = navCols
  look.readPct = readPct
  showSettings(hwnd, db.feedRows(), daemon, look, onSettingsOk, lookTab = false, displayTab = true)

# ---------------------------------------------------------------- commands
proc selectedFolder(): int64 =
  ## Where :add and :folder put things: the selected folder, or the selected feed's folder.
  let row = nav[navSel]
  if row.kind in {nkFolder, nkFeed}: row.folderId else: 0

proc addFeedCmd(args: seq[string]) =
  if args.len == 0:
    msg = "usage: :add <url> [folder]"
    return
  let rows = cleanFeedRows(@[FeedRow(url: args[0], enabled: true)])
  if rows.len == 0:
    msg = "not a valid http(s) address"
    return
  for f in feedList:
    if f.url == rows[0].url:
      msg = "already in the list"
      return
  let outcome = checkFeed(rows[0].url, 10, "reader/0.1", "")   # blocks up to 10 s, like reader2's "Add feed"
  let problem = feedCheckMessage(outcome.status)
  if problem.len > 0:
    msg = problem
    return
  var folder = selectedFolder()
  if args.len > 1:
    let name = args[1 .. ^1].join(" ")
    folder = 0
    for f in folderList:
      if cmpIgnoreCase(f.name, name) == 0: folder = f.id
    if folder == 0: folder = db.addFolder(name)
  let title = outcome.title.splitWhitespace().join(" ")
  discard db.addFeed(rows[0].url, (if title.len > 0: title else: rows[0].name), folder)
  reloadCounts()
  writeFeedsFile()
  linkAddFeed(rows[0].url, title)
  if linkBuiltinActive(): startRefreshNow()
  msg = "feed added: " & (if title.len > 0: title else: rows[0].url)

proc storyCount(feedId: int64): int =
  let st = db.prepare("SELECT count(*) FROM story WHERE feed_id = ?1")
  defer: finalize(st)
  st.bindInt(1, feedId)
  if st.step(): result = int(st.colInt(0))

proc deleteCmd() =
  ## Asks first; `y` deletes (confirmDelete), any other key keeps it.
  let row = nav[navSel]
  case row.kind
  of nkFeed:
    msg = "delete feed " & row.label & " and its " & $storyCount(row.id) & " stories?  y = delete, any other key = keep"
  of nkFolder:
    msg = "delete folder " & row.label & " (its feeds stay, at the top level)?  y = delete, any other key = keep"
  else:
    msg = "select a feed or a folder in SOURCES first"
    return
  deleting = row

proc confirmDelete(yes: bool) =
  let row = deleting
  deleting = NavRow()
  if not yes:
    msg = "nothing deleted"
    return
  case row.kind
  of nkFeed:
    db.exec("DELETE FROM feed WHERE id = " & $row.id)   # its stories go with it (as the settings window does)
    linkRemoveFeed(row.url)
    msg = "deleted feed " & row.label
  of nkFolder:
    db.deleteFolder(row.id)
    msg = "deleted folder " & row.label & " (its feeds stay, at the top level)"
  else: return
  navSel = 0
  reloadCounts()
  rebuildView(0)
  writeFeedsFile()

proc importCmd(args: seq[string]) =
  let path = args.join(" ").strip(chars = {'"', ' '})
  if path.len == 0:
    msg = "usage: :import <file.opml>"
    return
  try:
    let res = db.importOpml(readFile(path))
    msg = "imported " & $res.feeds & " feeds, " & $res.folders & " new folders, " & $res.skipped & " skipped"
  except CatchableError as e:
    msg = "import failed: " & e.msg
    return
  reloadCounts()
  rebuildView()
  writeFeedsFile()
  linkSetFeeds(db.toEntries())
  if linkBuiltinActive(): startRefreshNow()

proc fontCmd(args: seq[string]) =
  ## :font [name] N
  var words = args
  if words.len > 0:
    try:
      fontPt = clamp(parseInt(words[^1]), 8, 40)
      words.setLen(words.len - 1)
    except ValueError: discard
  if words.len > 0: fontName = words.join(" ")
  applyFont()
  savePrefs()
  msg = "font: " & gfxName() & " " & $fontPt & (if words.len > 0 and gfxName() != fontName: "  (" & fontName & " not found)" else: "")

proc runCmd(line: string) =
  let (name, args) = parseCommand(line)
  case name
  of "": discard
  of "q", "quit": quitApp()
  of "add": addFeedCmd(args)
  of "del": deleteCmd()
  of "folder":
    if args.len == 0: msg = "usage: :folder <name>"
    else:
      discard db.addFolder(args.join(" "), selectedFolder())
      reloadCounts()
      writeFeedsFile()
      msg = "folder added: " & args.join(" ")
  of "import": importCmd(args)
  of "font": fontCmd(args)
  of "fulltext":
    let v = if args.len > 0: onOff(args[0]) else: -1
    if v < 0: msg = "full text from the page: " & (if pageText: "on" else: "off") & "  (:fulltext on|off)"
    else:
      pageText = v == 1
      savePrefs()
      readFor = 0                      # shown again with the new rule
      msg = "full text from the page " & (if pageText: "on" else: "off")
  of "read": markViewRead()
  of "refresh": refreshNow()
  of "settings": openSettings()
  of "help": showHelp = true
  else: msg = "unknown command: " & name

# ---------------------------------------------------------------- input
proc readMax(): int = max(0, readLines.len - lyReadRows)

proc selectStory(p: int) =
  ## Selecting another headline leaves the current one: that counts as read.
  let n = clamp(p, 0, view.high)
  if n != selPos: markRead(selPos, true)
  selPos = n
  picked = true
  ensureVisible()

proc moveSel(delta: int) =
  case focus
  of pSources:
    let n = clamp(navSel + delta, 0, nav.high)
    if n != navSel:
      navSel = n
      ensureNavVisible()
      query = ""
      rebuildView(0)
      topPos = 0
  of pStories:
    if view.len > 0: selectStory(selPos + delta)
  of pRead: readTop = clamp(readTop + delta, 0, readMax())

proc gotoSel(p: int) =
  case focus
  of pSources: moveSel(p - navSel)
  of pStories:
    if view.len > 0: selectStory(p)
  of pRead: readTop = clamp(p, 0, readMax())

proc lastIndex(): int =
  case focus
  of pSources: nav.high
  of pStories: view.high
  of pRead: readMax()

proc pageRows(): int =
  case focus
  of pSources: max(1, lyNavRows - 1)
  of pStories: listRows() - 1
  of pRead: max(1, lyReadRows - 2)

proc stepFeed(delta: int) =
  let n = clamp(navSel + delta, 0, nav.high)
  if n != navSel:
    navSel = n
    ensureNavVisible()
    query = ""
    rebuildView(0)
    topPos = 0

proc maxPane(): Pane = (if showRead and lyReadRows > 0: pRead else: pStories)

proc nextUnread(dir: int) =
  var i = selPos + dir
  while i >= 0 and i < view.len:
    if not view[i].read:
      selectStory(i)
      return
    i += dir
  msg = "no more unread"

proc openSel() =
  if selPos < view.len:
    openUrl(db.storyBody(view[selPos].id).url)
    markRead(selPos, true)

proc normalChar(ch: int) =
  if ch >= 128: return
  let a = pending.press(chr(ch))
  if a.key == '\0':
    invalidate()                       # shows the count
    return
  let n = max(1, a.count)
  msg = ""
  case a.key
  of 'j': moveSel(n)
  of 'k': moveSel(-n)
  of 'g': gotoSel(if a.count > 0: a.count - 1 else: 0)
  of 'G': gotoSel(if a.count > 0: a.count - 1 else: lastIndex())
  of 'h':
    setFocus(Pane(max(0, ord(focus) - 1)))
  of 'l': setFocus(Pane(min(ord(maxPane()), ord(focus) + 1)))
  of 'J': stepFeed(n)
  of 'K': stepFeed(-n)
  of 'b':
    if focus == pRead: moveSel(-pageRows())
  of 'o': openSel()
  of 'm':
    if selPos < view.len: markRead(selPos, not view[selPos].read)
  of 'M': markViewRead()
  of 'r': markFeedRead()
  of 'u':
    unreadOnly = not unreadOnly
    rebuildView()
  of 'e':
    hideEmpty = not hideEmpty
    reloadCounts()
    rebuildView()
  of 's':
    if selPos < view.len:
      db.toggleStar(view[selPos].id)
      view[selPos].starred = not view[selPos].starred
      reloadCounts()
  of 'S':
    navSel = (if nav[navSel].kind == nkStar: 0 else: 1)
    ensureNavVisible()
    query = ""
    rebuildView(0)
  of '/': mode = mSearch
  of ':':
    mode = mCmd
    cmdBuf = ""
  of 'R': refreshNow()
  of 'n': nextUnread(1)
  of 'N': nextUnread(-1)
  of 'p':
    showRead = not showRead
    if not showRead and focus == pRead: focus = pStories
  of 'a': sortBy(scAge)
  of 'f': sortBy(scSource)
  of 't': sortBy(scTitle)
  of 'w':
    sortCol = scNone
    sortRev = false
    rebuildView()
    msg = "sort: time"
  of 'y':
    if selPos < view.len:
      toClipboard(db.storyBody(view[selPos].id).url)
      msg = "link copied"
  of '?': showHelp = true
  of ',': openSettings()
  of '+', '=':
    fontPt = min(40, fontPt + 1)
    applyFont()
    savePrefs()
  of '-':
    fontPt = max(8, fontPt - 1)
    applyFont()
    savePrefs()
  else: discard
  invalidate()

proc pushUtf8(s: var string, ch: int) =
  if ch < 0x80: s.add char(ch)
  elif ch < 0x800:
    s.add char(0xC0 or (ch shr 6)); s.add char(0x80 or (ch and 0x3F))
  else:
    s.add char(0xE0 or (ch shr 12)); s.add char(0x80 or ((ch shr 6) and 0x3F)); s.add char(0x80 or (ch and 0x3F))

proc popUtf8(s: var string) =
  while s.len > 0:
    let last = s[^1].ord
    s.setLen(s.len - 1)
    if (last and 0xC0) != 0x80: break

proc searchTyped() =
  ## Live search; 1-2 letters match too much of the index (60-200 ms), so they wait for the third (or Enter).
  if query.runeLen == 0 or query.runeLen >= 3: rebuildView(0)

proc inputChar(ch: int) =
  let target = if mode == mSearch: addr query else: addr cmdBuf
  case ch
  of 27:
    if mode == mSearch:
      query = ""
      rebuildView()
    mode = mNormal
  of 13:
    let was = mode
    mode = mNormal
    if was == mCmd:
      let line = cmdBuf
      cmdBuf = ""
      runCmd(line)
    else:
      if query.runeLen in 1 .. 2: rebuildView(0)
      focus = pStories
  of 8:
    if target[].len == 0: mode = mNormal
    else:
      popUtf8(target[])
      if mode == mSearch: searchTyped()
  else:
    if ch >= 32:
      pushUtf8(target[], ch)
      if mode == mSearch: searchTyped()
  invalidate()

proc onKeyDown(key: Key, letter: char): bool =
  ## Returns true when handled.
  if showHelp:
    showHelp = false
    invalidate()
    return true
  if mode != mNormal: return false
  if key == kLetter and not ctrlDown(): return false   # plain letters come as characters (counts stay pending)
  if deleting.kind != nkAll:                           # :del asked: Esc, Enter, arrows ... keep the feed
    confirmDelete(false)
    invalidate()
    return true
  let n = max(1, pending.count)
  pending = Pending()
  case key
  of kDown: moveSel(n)
  of kUp: moveSel(-n)
  of kPageDown: moveSel(pageRows())
  of kPageUp: moveSel(-pageRows())
  of kHome: gotoSel(0)
  of kEnd: gotoSel(lastIndex())
  of kEnter:
    if focus == pSources: focus = pStories else: openSel()
  of kEsc:
    if query.len > 0:
      query = ""
      rebuildView()
    elif unreadOnly:
      unreadOnly = false
      rebuildView()
    else: focus = pStories
  of kTab: setFocus(if focus >= maxPane(): pSources else: succ(focus))
  of kF1: showHelp = true
  of kLeft:
    setFocus(Pane(max(0, ord(focus) - 1)))
  of kRight: setFocus(Pane(min(ord(maxPane()), ord(focus) + 1)))
  of kSpace:
    if focus == pRead: moveSel(pageRows())
    elif selPos < view.len: markRead(selPos, not view[selPos].read)
  of kLetter:
    if not ctrlDown(): return false
    case letter
    of 'D': moveSel(max(1, pageRows() div 2))
    of 'U': moveSel(-max(1, pageRows() div 2))
    of 'F': mode = mSearch
    of 'L': refreshNow()
    else: return false
  else: return false
  invalidate()
  true

# ---------------------------------------------------------------- drawing
proc panelTitle(x, y, w: float32, title: string, focused: bool) =
  fillRect(x, y, w, rh, cRow)
  text(x + cw, y, title, if focused: cAccent else: cDim, true)
  hline(x, y + rh - 1, w, if focused: cAccent else: cLine)

proc sparkBars(x, y, w, h: float32, vals: openArray[int], c: Color) =
  var top = 1
  for v in vals: top = max(top, v)
  let barWidth = w / vals.len.float32
  for i, v in vals:
    let barHeight = if v == 0: 1'f32 else: max(2'f32, h * v.float32 / top.float32)
    fillRect(x + i.float32 * barWidth, y + h - barHeight, max(1'f32, barWidth - 1), barHeight, if v == 0: cDimmer else: c)

proc drawHeader(w: float32) =
  fillRect(0, 0, w, rh, cBar)
  text(cw, 0, "READER", cAccent, true)
  text(cw * 9, 0, now().format("HH:mm"), cDim)
  text(cw * 16, 0, "48h", cDim)
  sparkBars(cw * 20, 3, cw * 24, rh - 6, gspark, cHot)
  var unread, bad = 0
  for f in feedList:
    unread += f.unread
    if f.error.len > 0: inc bad
  var x = cw * 46
  text(x, 0, "UNREAD", cDim); text(x + cw * 7, 0, $unread, cAccent, true)
  x += cw * float32(7 + ($unread).len + 2)
  text(x, 0, "FEEDS", cDim)
  let good = $(feedList.len - bad) & "/" & $feedList.len
  text(x + cw * 6, 0, good, cGood, true)
  if bad > 0: text(x + cw * float32(6 + good.len + 1), 0, $bad & " err", cBad, true)
  if refreshing: textR(w - cw, 0, (if refreshInfo.len > 0: refreshInfo else: "fetching"), cWarn, true)
  elif feedStatus.len > 0: textR(w - cw, 0, feedStatus.fit(max(10, int((w - cw * 70) / cw))), cDim)
  hline(0, rh - 1, w, cLine)

proc drawNav(x, y0, w, h: float32) =
  fillRect(x, y0, w, h, cPanel)
  panelTitle(x, y0, w, "SOURCES", focus == pSources)
  lyNavRows = int((h - rh) / rh)
  ensureNavVisible()
  let cols = int(w / cw)
  for r in 0 ..< lyNavRows:
    let i = navTop + r
    if i >= nav.len: break
    let y = y0 + rh * float32(r + 1)
    let row = nav[i]
    if i == navSel:
      fillRect(x, y, w, rh, if focus == pSources: cSel else: cSelDim)
      fillRect(x, y, 2, rh, cAccent)
    let indent = float32(row.depth * 2)
    case row.kind
    of nkAll:
      text(x + cw, y, "ALL", cText, true)
      if row.unread > 0: textR(x + w - cw, y, $row.unread, cAccent, true)
    of nkStar:
      text(x + cw, y, row.label, cStar, true)
      if row.unread > 0: textR(x + w - cw, y, $row.unread, cStar)
    of nkFolder:
      let label = row.label.fit(max(4, cols - int(indent) - 8))
      text(x + cw * (1 + indent), y, label, cDim, true)
      let lineX = x + cw * (indent + float32(label.runeLen) + 2)
      hline(lineX, y + rh / 2, x + w - cw * 7 - lineX, cLine)
      if row.unread > 0: textR(x + w - cw, y, $row.unread, cText)
    of nkFeed:
      dot(x + cw * (1.5 + indent), y + rh / 2, 3, if row.failed: cBad else: cGood)
      let nameCols = max(4, cols - 3 - int(indent) - 4 - 9)
      text(x + cw * (3 + indent), y, row.label.fit(nameCols), if row.unread > 0: cText else: cDim)
      if row.unread > 0: textR(x + w - cw * 9.5, y, $row.unread, cAccent, true)
      let counts = heatMap.counts.getOrDefault(row.id)
      sparkBars(x + w - cw * 9, y + 3, cw * 8, rh - 6, counts[grid.Hours - 24 .. ^1], feedColor(row.label))

proc drawStories(x, y0, w, h: float32) =
  fillRect(x, y0, w, h, cBg)
  panelTitle(x, y0, w, "STORIES", focus == pStories)
  var info = if query.strip().len > 0: "search" else: nav[navSel].label
  if unreadOnly and query.strip().len == 0: info.add "  [unread]"
  if sortCol != scNone: info.add "  [by " & sortName(sortCol) & "]"
  if query.len > 0: info.add "  /" & query
  let countText = (if view.len == 0: "0" else: $(selPos + 1)) & "/" & $view.len
  text(x + cw * 10, y0, info.fit(max(4, int(w / cw) - 12 - countText.len)), cDim)
  textR(x + w - cw, y0, countText, cDim)
  let headerY = y0 + rh
  fillRect(x, headerY, w, rh, cPanel)
  let cols = int(w / cw)
  proc colTitle(cx: float32, c: SortCol, label: string) =
    let active = sortCol == c
    text(x + cw * cx, headerY, label, if active: cAccent else: cDimmer, true)
    if active: text(x + cw * (cx + label.runeLen.float32), headerY, if sortUp(): "▲" else: "▼", cAccent, true)
  colTitle(3, scAge, "AGE")
  if showSource(): colTitle(9, scSource, "SOURCE")
  colTitle(titleCol().float32, scTitle, "HEADLINE")
  lyListY = headerY + rh
  let rowH = listRowH()
  lyListRows = int((y0 + h - lyListY) / rowH)
  ensureVisible()
  let now = nowUnix()
  let withSource = showSource()
  let titleX = titleCol()
  for r in 0 ..< lyListRows:
    let p = topPos + r
    if p >= view.len: break
    let story = addr view[p]
    let y = lyListY + rowH * float32(r)
    let isSel = p == selPos
    if isSel:
      fillRect(x, y, w, rowH, if focus == pStories: cSel else: cSelDim)
      fillRect(x, y, 4, rowH, cAccent)
      if focus == pStories:
        hline(x, y, w, cAccent.withA(0.5))
        hline(x, y + rowH - 1, w, cAccent.withA(0.5))
    elif r == hoverRow:
      fillRect(x, y, w, rowH, cHover)
      fillRect(x, y, 2, rowH, cDimmer)
    elif p mod 2 == 1:
      fillRect(x, y, w, rowH, cStripe)
    let age = max(0'i64, now - story.published)
    let heatColor = ageHeat(age)
    if not story.read: dot(x + cw * 1, y + rh / 2, 3, cAccent)
    if story.starred: text(x + cw * 1.8, y, "★", cStar, true)
    fillRect(x + cw * 3, y + 1, cw * 5 - 2, rh - 2, heatColor.withA(if story.read: 0.07 else: 0.2))
    textR(x + cw * 8 - 3, y, ageStr(age), if story.read: lerp(heatColor, cDim, 0.6) else: heatColor, not story.read)
    if withSource:
      let fc = feedColor(story.feedTitle)
      text(x + cw * 9, y, story.feedTitle.fit(11), if story.read: lerp(fc, cDim, 0.6) else: fc)
    let lit = isSel and focus == pStories   # a selected row in an unfocused column shows its read state
    let textColor = if lit: cBright elif story.read: cDim else: cBright
    let room = max(1, cols - titleX - 1)   # wrap() would loop on 0
    if wrapHeadlines:
      let lines = wrap(story.title, room)
      text(x + cw * titleX.float32, y, (if lines.len > 0: lines[0] else: ""), textColor, not story.read or lit)
      if lines.len > 1: text(x + cw * titleX.float32, y + rh, lines[1 .. ^1].join(" ").fit(room), textColor, not story.read or lit)
    else:
      text(x + cw * titleX.float32, y, story.title.fit(room), textColor, not story.read or lit)
  if view.len > lyListRows and lyListRows > 0:   # scrollbar
    let listH = lyListRows.float32 * rowH
    let thumbHeight = max(8'f32, listH * lyListRows.float32 / view.len.float32)
    let ty = lyListY + (listH - thumbHeight) * topPos.float32 / float32(max(1, view.len - lyListRows))
    fillRect(x + w - 3, ty, 2, thumbHeight, cDimmer)

proc drawRead(x, y0, w, h: float32) =
  fillRect(x, y0, w, h, cPanel)
  panelTitle(x, y0, w, "READ", focus == pRead)
  lyReadRows = max(1, int((h - rh * 1.5) / rh))
  if readFor == 0:
    text(x + cw, y0 + rh * 2, "no story selected", cDimmer)
    return
  let cols = max(10, int(w / cw) - 3)
  let key = $readFor & "|" & $cols & "|" & $full.len & "|" & $loading & "|" & $pageText
  if key != readKey:
    buildReadLines(cols)
    readKey = key
  readTop = clamp(readTop, 0, readMax())
  textR(x + w - cw, y0, (if readLines.len <= lyReadRows: "all" else: $(100 * min(readTop + lyReadRows, readLines.len) div readLines.len) & "%"), cDim)
  let tx = x + cw
  var y = y0 + rh * 1.5
  for i in readTop ..< min(readLines.len, readTop + lyReadRows):
    let line = readLines[i]
    if line.key.len > 0:
      text(tx, y, line.key, cDimmer, true)
      text(tx + cw * KeyCols, y, line.text.fit(cols - KeyCols), line.color, line.bold)
    else: text(tx, y, line.text, line.color, line.bold)
    y += rh
  if readLines.len > lyReadRows:   # scrollbar
    let listH = lyReadRows.float32 * rh
    let thumbHeight = max(8'f32, listH * lyReadRows.float32 / readLines.len.float32)
    let ty = y0 + rh * 1.5 + (listH - thumbHeight) * readTop.float32 / float32(max(1, readMax()))
    fillRect(x + w - 3, ty, 2, thumbHeight, cDimmer)

const HelpLines = [
  "NAVIGATION", "  j k / arrows     move          gg G / Home End   first / last",
  "  Ctrl-d Ctrl-u    half page     5j  12G           counted moves",
  "  h l / Tab        focus sources <-> stories <-> read",
  "  J K              next / previous source",
  "  n N              next / prev unread",
  "  in READ: j k line, Space / b page, gg G start / end",
  "", "ACTIONS",
  "  Enter / o        open in browser (marks read)",
  "  m / Space        toggle read   M  mark all in view read",
  "  r                mark the selected feed and all its headlines read",
  "  s                star          S  starred view",
  "  u                unread only   w  sort by time",
  "  e                hide / show empty feeds and folders",
  "  a f t            sort by age / source / title (again = reverse)",
  "                   or click a column title",
  "  y                copy link     p  toggle the READ pane",
  "  R                refresh       + -  font size     ,  settings",
  "", "COMMAND LINE",
  "  /text            full-text search (Esc clears)",
  "  :add <url> [folder]   :del   :folder <name>   :import <file.opml>",
  "  :font [name] N   :fulltext on|off   :read   :refresh   :settings   :q",
  "", "  Esc closes this help"]

proc drawHelp(w, h: float32) =
  var cols = 0
  for line in HelpLines: cols = max(cols, line.runeLen)
  cols = min(cols + 3, max(20, int(w / cw)))
  let boxW = cw * float32(cols)
  let boxH = rh * float32(HelpLines.len + 2)
  let x = max(0'f32, (w - boxW) / 2)
  let y = max(0'f32, (h - boxH) / 2)
  fillRect(x - 2, y - 2, boxW + 4, boxH + 4, cAccent)
  fillRect(x, y, boxW, boxH, cBar)
  for i, line in HelpLines:
    let head = line.len > 0 and line[0] != ' '
    text(x + cw, y + rh * float32(i + 1), line, if head: cAccent else: cText, head)

proc drawStatus(y, w: float32) =
  fillRect(0, y, w, rh, cBar)
  hline(0, y, w, cLine)
  let (label, c) = case mode
    of mNormal: (" NORMAL ", cAccent)
    of mSearch: (" SEARCH ", cWarn)
    of mCmd: (" COMMAND ", cHot)
  fillRect(0, y + 1, cw * float32(label.len), rh - 1, c)
  text(0, y, label, cBg, true)
  let x = cw * float32(label.len + 1)
  case mode
  of mSearch:
    text(x, y, "/" & query, cBright)
    fillRect(x + cw * float32(query.runeLen + 1), y + 3, cw * 0.6, rh - 6, cBright)
  of mCmd:
    text(x, y, ":" & cmdBuf, cBright)
    fillRect(x + cw * float32(cmdBuf.runeLen + 1), y + 3, cw * 0.6, rh - 6, cBright)
  of mNormal:
    if msg.len > 0: text(x, y, msg.fit(max(10, int((w - x) / cw) - 8)), if deleting.kind != nkAll: cHot else: cText, deleting.kind != nkAll)
    else: text(x, y, "? help   j/k move   Enter open   / search   : command   R refresh   , settings", cDimmer)
    if pending.count > 0 or pending.g:
      textR(w - cw, y, (if pending.count > 0: $pending.count else: "") & (if pending.g: "g" else: ""), cWarn, true)

proc render() =
  collectLink()
  if refreshing: collectRefresh()
  elif linkBuiltinActive() and epochTime() - lastRefresh > AutoRefreshSec: startRefreshNow(manual = false)
  collectTexts()
  syncRead()
  if not gfxHasTarget():
    if not gfxEnsureTarget(): return
  let (w, h) = clientSize()
  gfxBegin()
  clear(cBg)
  drawHeader(w)
  let y0 = rh
  let y1 = h - rh
  let cols = w / cw
  let navW = if cols >= 70: floor(cw * navCols.float32) else: 0'f32
  # at least 30 characters stay for the stories, however wide the other panes are set
  let readW = if showRead and cols >= 110: floor(min((w - navW) * readPct.float32 / 100, w - navW - cw * 30)) else: 0'f32
  lyW = w
  lyNavW = navW
  lyCenX = navW
  lyCenW = w - navW - readW
  lyReadX = w - readW
  lyY0 = y0
  if navW > 0:
    drawNav(0, y0, navW, y1 - y0)
    vline(navW - 1, y0, y1 - y0, cLine)
  else: lyNavRows = 0
  drawStories(navW, y0, lyCenW, y1 - y0)
  if readW > 0:
    vline(lyReadX, y0, y1 - y0, cLine)
    drawRead(lyReadX + 1, y0, readW - 1, y1 - y0)
  else:
    lyReadRows = 0
    if focus == pRead: focus = pStories
  drawStatus(y1, w)
  if showHelp: drawHelp(w, h)
  if not gfxEnd():
    gfxDropTarget()
    invalidate()


# ---------------------------------------------------------------- entry points for the window procedure
proc appInit*(database: PDb, dir, feedState: string) =
  db = database
  workDir = dir
  stateFile = feedState
  prefsPath = dir / "settings.json"
  feedsPath = dir / "feeds.json"
  loadPrefs()
  if fileExists(feedsPath): reloadFeedsFile(startup = true)
  else: writeFeedsFile()
  reloadCounts()
  recomputeHeat()
  rebuildView(0)

proc appFont*(dpi: float32): (string, float32) =
  dpiScale = dpi
  (fontName, float32(fontPt) * dpiScale)

proc appSetDpi*(scale: float32) =
  dpiScale = scale
  applyFont()

proc appShown*() =
  ## The window is visible: clock timer and the feed link. Its first event starts the own fetching when no daemon runs.
  setTimer(ClockTimer, 30_000)
  watchFiles(workDir, @["settings.json", "feeds.json"])
  startLink(linkConfig())

proc appRender*() = render()

proc appKey*(key: Key, letter: char): bool = onKeyDown(key, letter)

proc appChar*(ch: int) =
  ## A typed character (Esc = 27, Enter = 13, Backspace = 8 included).
  if showHelp:
    if ch in [27, ord('q'), ord('?')]:
      showHelp = false
      invalidate()
    return
  if mode != mNormal: inputChar(ch)
  elif deleting.kind != nkAll:
    if ch >= 32:
      confirmDelete(ch in [ord('y'), ord('Y')])
      invalidate()
  elif ch > 32 and not ctrlDown(): normalChar(ch)   # Space comes as kSpace

proc appTimer*(id: int) =
  if id == FileTimer:
    killTimer(FileTimer)
    reloadPrefsFile()
    reloadFeedsFile()
  if id == ClockTimer:
    let minute = nowUnix() div 60
    if minute != lastMinute:
      lastMinute = minute
      recomputeHeat()
  invalidate()

proc rowAt(y: float32): int = int((y - lyListY) / listRowH())

proc appWheel*(up: int, ctrl: bool, mx: float32) =
  if ctrl:
    fontPt = clamp(fontPt + (if up > 0: 1 else: -1), 8, 40)
    applyFont()
    savePrefs()
  elif lyReadRows > 0 and mx >= lyReadX:
    readTop = clamp(readTop - up * 3, 0, readMax())
  else:
    setFocus(if mx < lyNavW: pSources else: pStories)
    moveSel(-up * 3)
  invalidate()

proc borderAt(mx: float32): int =
  ## 1: the border between the feed list and the stories, 2: between the stories and READ (4 px either side), else 0.
  if lyNavW > 0 and abs(mx - lyNavW) <= 4: 1
  elif lyReadRows > 0 and abs(mx - lyReadX) <= 4: 2
  else: 0

proc appOverBorder*(mx: float32): bool = dragging != 0 or borderAt(mx) != 0

proc appMouseUp*() =
  if dragging != 0:
    dragging = 0
    savePrefs()

proc appMouseMove*(mx, my: float32) =
  if dragging == 1:
    navCols = clamp(int(round(mx / cw)), NavCols.a, NavCols.b)
    invalidate()
    return
  if dragging == 2:
    readPct = clamp(int(round((lyW - mx) / max(1'f32, lyW - lyNavW) * 100)), ReadPcts.a, ReadPcts.b)
    invalidate()
    return
  let row = if mx >= lyCenX and mx < lyCenX + lyCenW and my >= lyListY and topPos + rowAt(my) < view.len: rowAt(my) else: -1
  if row != hoverRow:
    hoverRow = row
    invalidate()

proc appMouseLeave*() =
  if hoverRow != -1:
    hoverRow = -1
    invalidate()

proc appClick*(mx, my: float32, double: bool) =
  if my < lyY0 + rh: return
  dragging = borderAt(mx)
  if dragging != 0: return
  if mx < lyNavW:
    setFocus(pSources)
    let i = navTop + int((my - lyY0 - rh) / rh)
    if i >= 0 and i < nav.len and i != navSel:
      navSel = i
      query = ""
      rebuildView(0)
      topPos = 0
  elif mx < lyCenX + lyCenW:
    focus = pStories
    if my < lyListY: sortBy(headerCol(mx - lyCenX))
    else:
      let p = topPos + rowAt(my)
      if p >= 0 and p < view.len:
        selectStory(p)
        if double: openSel()
  elif lyReadRows > 0:
    setFocus(pRead)
    if double: openSel()
  invalidate()

proc appShutdown*() =
  killTimer(ClockTimer)
  stopLink()   # the thread only; the daemon keeps running for the other programs
