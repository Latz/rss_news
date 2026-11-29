## The main window: a dense, keyboard-first layout in the style of SignalGrid on glassui.
## Top strip, SOURCES (folders and feeds), STORIES (one line each), READ (full text of the selected story),
## or instead of STORIES + READ the time grid (stories per feed and hour). All state is in `Reader`.
import std/[times, unicode, sets, tables, strutils, uri, os, algorithm]
import winim/lean
import winim/shell
import glassui/[glassdialog, imguilite]
import feedcore/htmlsanitize
import store, queries, refresh, fulltext, grid
import textloader, imageloader, daemonfeed, settings, settingsdlg, askdlg, tray
import feedcore/[fetcher, feedrules]
import feedlink
from feedbackend import nil
from feedbackend import fmBuiltin, dsRemote

const
  Width = 1400'i32         # default window size; the user resizes it
  Height = 860'i32
  MinWidth = 900'i32
  MinHeight = 500'i32
  ClockTimer = 2
  RefreshTimer = 3
  WaitTimer = 4            # repaints while the reading pane waits for the text and pictures
  WaitSec = 2.0            # how long the text of a selected story is held back for its full text and pictures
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
  KeptTextureBytes = 256_000_000   # decoded reading-size pictures kept before those of other stories are freed
  UploadsPerFrame = 6      # decoded pictures turned into textures per frame; the rest follow in the next frames
  KeptThumbs = 120
  ReadingPriority = -10    # image queue: the selected story's pictures first, then the stories after it, then thumbnails
  FeedFullChars = 1200     # a feed text this long is the article itself; shorter ones are teasers (page text wanted)
  CardH = 104'f32          # magazine: one card per story
  ThumbW = 132'f32
  ThumbH = 88'f32
  HeatRgb = 0xFF8C42          # SignalGrid's heat orange
  TrayGlyph = "\xEE\xA4\xA1"       # segmdl2 U+E921 ChromeMinimize: close to tray
  MaximizeGlyph = "\xEE\xA4\xA2"   # U+E922 ChromeMaximize
  RestoreGlyph = "\xEE\xA4\xA3"    # U+E923 ChromeRestore
  KeyHelp = "j/k story  J/K feed  space/b page  o open  m read  s star  u unread  r refresh  / search  g grid  , settings  Esc quit"

var k = 1'f32   # text scale of the column being drawn: its size / 17 (tab Darstellung); distances grow with it

proc px(v: float32): float32 = v * k
proc rowH(): float32 = Row * k

type
  TreeRow = object
    isFolder: bool
    id: int64
    folderId: int64             # where the context menu adds: the folder itself, or the feed's folder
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
    collapsed: HashSet[int64]   # folders closed by a double click (kept in layout.txt)
    look: LookSettings          # tab Darstellung: pictures, layout, reading font / size / line spacing
    reading: bool               # layout Titelliste: the selected story is open in place of the list
    images: seq[string]         # picture addresses of the selected story
    textures: Table[string, Texture]
    noImage: HashSet[string]    # failed or too small: not loaded again
    imageRequested: HashSet[string]
    fullWanted: HashSet[string]   # pictures asked for at reading size (not only as a thumbnail)
    thumbs: Table[string, Texture]
    thumbWanted: HashSet[string]
    thumbsDrawn: HashSet[string]  # thumbnails on screen in the last frame (kept when thumbs are freed)
    cardPictures: Table[int64, string]   # magazine: story id -> its thumbnail ("" = none)
    cardUnknown: HashSet[int64]          # ... no feed picture, page not loaded yet (asked again when that changes)
    headRequested: HashSet[int64]        # magazine cards whose page start (share image) was asked for
    timingSince: float                   # READER2_TIMING: epochTime of the first magazine frame after a (re)load,
                                         # -1 = list reloaded (clock starts with the next frame), 0 = measured
    feedPicture: string                  # the selected story's own feed picture: lead image when the article has none
    teasers: Table[int64, string]
    selectedAt: float           # epochTime of the selection (the reading pane waits up to WaitSec)
    search: string              # fixed-capacity edit buffer
    focusSearch, scrollSel, toTop: bool
    pageScroll: float32
    gridView: bool
    heat: Heat
    status: string
    refreshing: bool
    lastRefresh: float
    daemonInfo: seq[feedbackend.FeedInfo]   # the daemon's per-feed state (check intervals for the settings window)
    daemonRowid: int64          # highest feeds.db rowid already stored (daemon mode)
    daemon: DaemonSettings      # settings.txt: which way fetches
    sourcesW, storiesW: float32
    winW, winH: int32           # window size from layout.txt, for the start
    maximized: bool             # filling the monitor's work area (title-bar button); restoreRect = the window before
    savedLayout: string         # layoutState as last written to layout.txt
    restoreRect: RECT
    menuFolder: int64           # SOURCES right click this frame: the folder to add to (0 = top level), -1 = none
    menuAt: int64               # the folder of the open context menu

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
      r.tree.add TreeRow(isFolder: true, id: f.id, folderId: f.id, depth: todo.depth, label: f.name, unread: f.unread)
      if f.id notin r.collapsed: pushLevel(f.id, todo.depth + 1)
    else:
      let f = r.feeds[todo.index]
      r.tree.add TreeRow(id: f.id, folderId: f.folderId, depth: todo.depth, label: f.title, unread: f.unread, failed: f.error.len > 0)

proc reloadCounts(r: Reader) =
  r.feeds = r.db.feedInfos()
  r.buildTree(r.db.folderInfos(r.feeds))
  if r.gridView: r.heat = r.db.heat(getTime().toUnix())

proc reload(r: Reader) =
  ## Re-reads feeds and the story list; the selected story stays selected when it is still in the list.
  r.reloadCounts()
  r.cardPictures.clear(); r.cardUnknown.clear()   # a refresh may have brought feed pictures
  r.timingSince = -1
  let keep = if r.sel in 0 ..< r.shown.len: r.shown[r.sel].id else: 0
  let query = fromBuffer(r.search).strip()
  r.shown = if query.len > 0: r.db.storiesByIds(r.db.searchStories(query, 300))
            elif r.cellHour > 0: r.db.storiesByIds(r.db.cellIds(r.feedId, r.cellHour))
            else: r.db.stories(r.feedId, r.unreadOnly, folderId = r.folderId)
  r.sel = -1
  for i, s in r.shown:
    if s.id == keep: r.sel = i

proc logTiming(r: Reader, line: string) =
  ## With the environment variable READER2_TIMING set: one line in timing.log next to the database (measurements).
  if existsEnv("READER2_TIMING"):
    try:
      let log = open(r.stateFile.parentDir / "timing.log", fmAppend)
      log.writeLine(now().format("yyyy-MM-dd HH:mm:ss") & "  " & line)
      log.close()
    except CatchableError: discard

proc request(r: Reader, url: string, priority: int, thumbOnly: bool) =
  ## Asks the image loader for `url` once; asked again, it only moves up in the queue.
  let asked = url in r.imageRequested
  r.imageRequested.incl url
  queueImage(r.dialog.hwnd, url, priority, thumbOnly, onlyRaise = asked)

proc loadImages(r: Reader, urls: seq[string], priority = ReadingPriority) =
  ## Queues the pictures not loaded yet (only while pictures are shown).
  if not r.look.showImages: return
  for url in urls:
    r.fullWanted.incl url
    if url notin r.textures and url notin r.noImage: r.request(url, priority, thumbOnly = false)

proc loadThumb(r: Reader, url: string, priority: int) =
  ## A magazine thumbnail; 0 = in view, higher = further away. Dropped again when it scrolls far out (retainThumbs).
  r.thumbWanted.incl url
  if url notin r.thumbs and url notin r.noImage: r.request(url, priority, thumbOnly = true)

proc setImages(r: Reader, urls: seq[string]) =
  ## The selected story's pictures.
  r.images = urls
  r.loadImages(urls)

proc wantsPageText(r: Reader, feedText: string): bool =
  ## The article page is loaded for its text: switched on (tab Darstellung) and the feed carries only a teaser.
  r.look.pageText and (feedText.len < FeedFullChars or '\n' notin feedText)

proc queue(r: Reader, i: int, priority = ReadingPriority) =
  ## Loads a story's page (text and picture list) and its pictures ahead, so they are ready when it is shown.
  if i notin 0 ..< r.shown.len: return
  let id = r.shown[i].id
  let images = r.db.cachedImages(id)
  r.loadImages(images.urls, priority)
  if id in r.requested:
    queueText(r.dialog.hwnd, id, "", priority, onlyRaise = true)   # now selected / ahead: overtakes queued pages
    return
  # a cached page is loaded again once when pictures are shown and its pictures were never collected
  if r.db.cachedText(id).found and (not r.look.showImages or images.known): return
  let body = r.db.storyBody(id)
  if not r.look.showImages and not (r.wantsPageText(body.text) and (i == r.sel or body.text.len < FeedFullChars)): return   # neither text nor pictures needed from the page
  r.requested.incl id
  queueText(r.dialog.hwnd, id, body.url, priority)

proc picturesPending(r: Reader): bool =
  if r.look.showImages:
    for url in r.images:
      if url in r.imageRequested: return true
    if r.images.len == 0 and r.feedPicture in r.imageRequested: return true   # the lead image (see drawRead)

proc collectImages(r: Reader) =
  ## Inside the frame: a texture belongs to the window's GPU device.
  ## The loader threads decoded the pictures already; here they are only uploaded, a few per frame.
  let (arrived, more) = pollImages(UploadsPerFrame)
  for loaded in arrived:
    let url = loaded.url
    r.imageRequested.excl url
    if loaded.failed:
      r.noImage.incl url; continue
    for (pixels, isThumb) in [(loaded.thumb, true), (loaded.full, false)]:
      if pixels.data.len == 0: continue
      var texture = createTexture(pixels)
      if texture.handle != nil and texture.width >= 80 and texture.height >= 50:
        if isThumb: r.thumbs[url] = texture else: r.textures[url] = texture
      else:
        texture.free()   # icons and spacers are no pictures
        r.noImage.incl url
    # a size asked for while this one was loading: once more, now from the disk cache
    if url notin r.noImage:
      if url in r.fullWanted and url notin r.textures: r.request(url, ReadingPriority, thumbOnly = false)
      if url in r.thumbWanted and url notin r.thumbs: r.request(url, 0, thumbOnly = true)
  if more: discard InvalidateRect(r.dialog.hwnd, nil, FALSE)   # the next frame takes the rest
  if r.thumbs.len > KeptThumbs:
    var gone: seq[string]
    for url in r.thumbs.keys:
      if url notin r.thumbsDrawn: gone.add url
    for url in gone:
      r.thumbs[url].free(); r.thumbs.del url
  var bytes = 0
  for texture in r.textures.values: bytes += texture.width * texture.height * 4
  if bytes > KeptTextureBytes:
    var gone: seq[string]
    for url in r.textures.keys:
      if url notin r.images and url != r.feedPicture: gone.add url
    for url in gone:
      r.textures[url].free(); r.textures.del url

proc select(r: Reader, i: int) =
  if i notin 0 ..< r.shown.len: return
  r.sel = i
  let id = r.shown[i].id
  r.body = r.db.storyBody(id)
  let cached = r.db.cachedText(id)
  r.full = cached.text
  r.textState = if not cached.found and r.body.url.len > 0 and r.wantsPageText(r.body.text): tsLoading else: tsDone
  r.images = r.db.cachedImages(id).urls   # the page's pictures arrive with its text when it is not cached yet
  r.feedPicture = r.db.storyImageUrl(id)
  if r.feedPicture.len > 0: r.loadImages(@[r.feedPicture])
  r.selectedAt = epochTime()
  for k in 0 .. Prefetch: r.queue(i + k, priority = ReadingPriority + k)   # also loads the pictures, the selected story's first
  if not r.shown[i].read:
    r.db.setRead(id); r.shown[i].read = true   # stays in an unread-only list until the next reload
    r.reloadCounts()
  r.scrollSel = true; r.toTop = true

proc collectTexts(r: Reader) =
  for done in pollText():
    if done.head:   # a magazine card's share image ("" on failure too: not asked again)
      if done.error.len == 0: r.db.storeShareImage(done.id, done.headImage)   # kept: not asked again after a restart
      r.cardPictures[done.id] = done.headImage; r.cardUnknown.excl done.id
      r.logTiming("head job for story " & $done.id & " back: " & (if done.error.len > 0: done.error else: done.headImage))
      continue
    if done.error.len == 0:
      r.db.storeText(done.id, done.text, done.images)
      r.cardPictures.del done.id; r.cardUnknown.excl done.id   # its thumbnail is looked up again: the feed's, else now the page's
      r.loadImages(done.images, ReadingPriority + Prefetch)   # a story loaded ahead: its pictures too
    else: r.requested.excl done.id   # errors are not cached: the next selection tries again
    if r.sel in 0 ..< r.shown.len and r.shown[r.sel].id == done.id:
      r.full = done.text; r.textState = tsDone
      r.images = done.images
      if done.error.len > 0: r.status = "Full text: " & done.error

proc redrawTick(hwnd: HWND, msg: UINT, id: UINT_PTR, time: DWORD) {.stdcall.} =
  discard msg; discard time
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
    if event.infoValid: r.daemonInfo = event.info
    if event.modeChanged or event.newData: linkRequestInfo()   # the intervals are known before the settings are opened
    if event.modeChanged and event.mode == fmBuiltin: r.startRefreshNow(manual = false)   # the own fetching takes over
    if event.newData:
      var added = 0
      if r.daemon.setting == dsRemote: added = r.db.storeArticles(event.articles)   # external: the articles came over HTTP
      else: (added, r.daemonRowid) = r.db.mergeDaemonRows(daemonDbPath(r.stateFile.parentDir), r.daemonRowid)
      if added > 0: r.reload()
      linkAck(event.upTo)   # the stories are stored: acknowledge exactly that far

proc linkConfig(r: Reader): LinkConfig =
  ## How the feedlink thread is started: the local pipe daemon, an external one over HTTP, or none.
  LinkConfig(maxIntervalMinutes: 1440, appId: DaemonAppId, workDir: r.stateFile.parentDir, intervalMinutes: AutoRefreshSec div 60, maxAgeDays: 0,
             setting: r.daemon.setting, remoteUrl: r.daemon.url, remoteToken: r.daemon.token,
             remoteInsecure: r.daemon.insecure, remoteCall: daemonfeed.remoteCall, feeds: r.db.toEntries(),
             hwnd: int(r.dialog.hwnd),
             notify: proc (target: int, msg: uint32) {.nimcall, gcsafe.} = discard InvalidateRect(HWND(target), nil, FALSE))

proc openSettings(r: Reader) =
  linkRequestInfo()   # fresher intervals the next time
  showSettings(r.dialog.hwnd, r.db.feedRows(), r.daemon, r.look, daemonInfo = (if linkBuiltinActive(): @[] else: r.daemonInfo), onOk = proc (res: SettingsResult) =
    if res.look != r.look:
      try: saveLook(r.stateFile.parentDir, res.look)
      except CatchableError as e: r.status = "Settings not saved: " & e.msg
      if res.look.layout != r.look.layout: r.reading = false
      r.look = res.look
      r.setImages(r.images)   # pictures switched on: load the current story's pictures now
    if res.feedsChanged:
      r.db.applyFeedRows(res.feeds)
      r.feedId = 0; r.folderId = 0; r.cellHour = 0; r.sel = -1   # the selected feed may be gone
      r.reload()
    if res.daemon != r.daemon:
      try: saveDaemonSettings(r.stateFile.parentDir, res.daemon)
      except CatchableError as e: r.status = "Settings not saved: " & e.msg
      r.daemon = res.daemon
      r.daemonRowid = 0                # a different daemon, a different feeds.db position
      restartLink(r.linkConfig())
    if res.feedsChanged:
      linkSetFeeds(r.db.toEntries())   # after a restart too: restartLink drops queued commands
      if linkBuiltinActive(): r.startRefreshNow())

proc openInBrowser(url: string) =
  if url.len > 0: discard ShellExecuteW(HWND(0), newWideCString("open"), newWideCString(url), nil, nil, SW_SHOWNORMAL)

proc pickSource(r: Reader, row: TreeRow) =
  r.feedId = if row.isFolder: 0 else: row.id
  r.folderId = if row.isFolder: row.id else: 0
  r.cellHour = 0; r.search = toBuffer("", 256); r.sel = -1; r.reading = false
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
    of ' ': r.pageScroll = pageH - 3 * rowH()
    of 'b': r.pageScroll = -(pageH - 3 * rowH())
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
    of ',': r.openSettings()
    of '\r':   # layout Titelliste: open the selected story in place of the list
      if r.look.layout == lyTitles and r.sel >= 0: r.reading = true
    of '\b': r.reading = false   # ... and back to the list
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
  cursor(px(70), StripY); text($unread & " unread")
  cursor(px(180), StripY); textMuted($r.feeds.len & " feeds")
  if failed > 0:
    cursor(px(260), StripY); textColored($failed & " failing", 0xE05A4F)
  cursor(px(360), StripY); textMuted(if r.unreadOnly: "[UNREAD]" else: "[ALL]")
  cursor(px(440), StripY); textColored(if r.gridView: "[GRID]" else: "[LIST]", HeatRgb)
  cursor(px(520), StripY); itemWidth(px(260))
  if r.focusSearch: focusNext(); r.focusSearch = false
  if input("##search", r.search):
    r.cellHour = 0; r.sel = -1; r.reload()
  let (winW, _) = r.dialog.size
  let statusW = winW.float32 - px(110) - px(800) - 12   # up to the Settings button
  cursor(px(800), StripY); help(cut(r.status, max(int(statusW / px(6.5)), 0)))
  cursor(winW.float32 - px(110), StripY - 6)
  if button("Settings", px(92), px(26)): r.openSettings()

proc addFeedTo(r: Reader, folder: int64, url: string): string =
  ## The context menu's "Add feed": checked first (blocks up to 10 s), then stored, handed to the daemon and fetched.
  let rows = cleanFeedRows(@[FeedRow(url: url, enabled: true)])
  if rows.len == 0: return "Not a valid http(s) address."
  for f in r.feeds:
    if f.url == rows[0].url: return "This feed is already in the list."
  let outcome = checkFeed(rows[0].url, 10, "reader2/0.1", "")
  let problem = feedCheckMessage(outcome.status)
  if problem.len > 0: return problem
  let title = strutils.splitWhitespace(outcome.title).join(" ")
  discard r.db.addFeed(rows[0].url, (if title.len > 0: title else: rows[0].name), folder)
  r.reloadCounts()
  linkAddFeed(rows[0].url, title)
  if linkBuiltinActive(): r.startRefreshNow()
  r.status = "Feed added: " & (if title.len > 0: title else: rows[0].name)
  ""

proc sourceMenu(r: Reader) =
  ## Right click in SOURCES: add a feed or a folder where the click was (into a folder, next to a feed, or top level).
  ## A glass popup; the dialogs open after the frame, so the menu is gone before they block.
  if r.menuFolder >= 0:
    r.menuAt = r.menuFolder
    openPopup("##sourcemenu")
  if beginPopup("##sourcemenu"):
    let folder = r.menuAt
    if popupItem("Add feed …"):
      r.dialog.runAfterFrame(proc () =
        ask(r.dialog.hwnd, "Add feed", "Address of the RSS/Atom feed", "Checking feed …",
            proc (url: string): string = r.addFeedTo(folder, url)))
    if popupItem("Add folder …"):
      r.dialog.runAfterFrame(proc () =
        ask(r.dialog.hwnd, "Add folder", "Name of the new folder", "",
            proc (name: string): string =
              discard r.db.addFolder(name, folder); r.reloadCounts(); ""))
    endPopup()

proc drawSources(r: Reader, h: float32) =
  var pick = -1
  var toggle = 0'i64
  r.menuFolder = -1
  if beginList("##sources", 14, ColumnsY, r.sourcesW, h):
    cursor(4, 4)
    if selectable("##all", r.sourcesW - 20, rowH() - 2): r.feedId = 0; r.folderId = 0; r.cellHour = 0; r.reload()
    if itemRightClicked(): r.menuFolder = 0
    cursor(10, px(6)); textScaled("ALL", 1, r.feedId == 0 and r.folderId == 0)
    var y = 4 + rowH()
    for i, row in r.tree:
      let x = 10 + float32(min(row.depth, 6)) * px(12)
      let on = (row.isFolder and row.id == r.folderId) or (not row.isFolder and row.id == r.feedId and r.folderId == 0)
      cursor(4, y)
      if selectable("##t" & $i, r.sourcesW - 20, rowH() - 2): pick = i
      if itemRightClicked(): r.menuFolder = row.folderId
      if row.isFolder and itemDoubleClicked(): toggle = row.id
      if on: ensureVisible()
      if row.failed:
        cursor(x - 7, y + px(8)); rect(4, 4, 0xE05A4F)
      if row.isFolder:
        cursor(x, y + px(5)); icon(if row.id in r.collapsed: "\xEE\x9D\xAC" else: "\xEE\x9C\x8D", 0.6)   # segmdl2 ChevronRight / ChevronDown
      cursor(if row.isFolder: x + px(14) else: x, y + px(2))
      let label = cut(if row.isFolder: row.label.toUpper() else: row.label, int((r.sourcesW - px(74)) / px(8)) - min(row.depth, 6) * 2)
      if row.isFolder: textScaled(label, 0.85, on) elif row.unread > 0: textScaled(label, 1, on) else: textMuted(label)
      if row.unread > 0:
        cursor(r.sourcesW - px(50), y + px(3)); help($row.unread)
      y += rowH()
  endCard()
  if pick >= 0: r.pickSource(r.tree[pick])
  if toggle != 0:   # double click on a folder: open / close it
    if toggle in r.collapsed: r.collapsed.excl toggle else: r.collapsed.incl toggle
    r.reloadCounts()
  r.sourceMenu()   # outside the list: the popup is opened and drawn at the window's ID level

proc drawStories(r: Reader, x, w, h: float32) =
  var pick = -1
  # one feed listed (not a search, which spans all feeds): its name in every row is noise
  let oneFeed = r.feedId != 0 and fromBuffer(r.search).strip().len == 0
  if beginList("##stories", x, ColumnsY, w, h):
    let titleX = if oneFeed: px(52) else: px(180)
    let wrap = max(w - 20 - titleX - 8, 60)   # headlines wrap; each row is as high as its headline
    var y = 4'f32
    for i, s in r.shown:
      let title = (if s.starred: "* " else: "") & s.title
      let rowH = max(rowH(), textHeight(title, wrap) + 6)
      cursor(4, y)
      if selectable("##s" & $s.id, w - 20, rowH - 2): pick = i
      if i == r.sel:
        cursor(4, y); rect(3, rowH - 2, HeatRgb)
        if r.scrollSel: ensureVisible()
      cursor(12, y + px(2)); textColored(age(s.published), ageColor(s.published))
      if not oneFeed:
        cursor(px(52), y + px(3)); help(cut(s.feedTitle, 16))
      cursor(titleX, y + px(2))
      if s.read: textMutedWrapped(title, wrap) else: textWrapped(title, wrap)
      if i < r.shown.high:
        cursor(12, y + rowH - 1); rect(w - 36, 1, 0x7A828C, 0.25)   # thin divider between the headlines
      y += rowH
    if r.shown.len == 0:
      cursor(10, 6); textMuted("Nothing to show.")
  endCard()
  r.scrollSel = false
  if pick >= 0:
    r.select(pick)
    if r.look.layout == lyTitles: r.reading = true

proc cardPicture(r: Reader, id: int64): tuple[url: string, known: bool] =
  ## Magazine thumbnail: the feed's own picture of the story, else the article's first picture once its page was
  ## loaded, else the page's share image once its start was loaded. known = false: none of these yet.
  if id in r.cardPictures: return (r.cardPictures[id], true)
  if id in r.cardUnknown: return ("", false)
  var url = r.db.storyThumbUrl(id)   # the feed's smaller variant when it offers one
  if url.len == 0:
    let cached = r.db.cachedImages(id)
    if cached.known:
      if cached.urls.len > 0: url = cached.urls[0]
    else:
      let share = r.db.cachedShareImage(id)   # the page's share image (magazine head job)
      if not share.known:
        r.cardUnknown.incl id
        return ("", false)
      url = share.url
  r.cardPictures[id] = url
  (url, true)

proc teaser(r: Reader, id: int64): string =
  if id notin r.teasers:
    r.teasers[id] = strutils.splitWhitespace(cutUtf8(r.db.storyBody(id).text, 600)).join(" ")
  r.teasers[id]

proc drawMagazine(r: Reader, x, w, h: float32) =
  ## Layout Magazin: one card per story with thumbnail, age, source, title and the start of the feed text.
  ## Thumbnails: the feed's own picture (smaller variant when offered), else the article's first one when its page was
  ## loaded already, else the page's share image (only the start of the page is loaded, for the cards in view).
  ## Known thumbnails are also loaded one screen above and below; those further away leave the queue.
  var pick = -1
  var firstSeen, lastSeen = -1
  var wanted: HashSet[string]
  var wantedPages: HashSet[int64]
  var waiting = 0   # cards in view whose thumbnail is still to come (READER2_TIMING)
  if r.timingSince < 0: r.timingSince = epochTime()
  r.thumbsDrawn.clear()
  if beginList("##magazine", x, ColumnsY, w, h):
    for i, s in r.shown:
      let y = 4 + float32(i) * px(CardH)
      cursor(4, y)
      if selectable("##m" & $s.id, w - 20, px(CardH) - 4): pick = i
      if i == r.sel:
        cursor(4, y); rect(3, px(CardH) - 4, HeatRgb)
        if r.scrollSel: ensureVisible()
      if not itemVisible(): continue   # out of view: nothing to draw or load
      if firstSeen < 0: firstSeen = i
      lastSeen = i
      var tx = 14'f32
      if r.look.showImages:
        let (picture, known) = r.cardPicture(s.id)
        if not known:   # no feed picture: the start of its page tells the share image
          inc waiting
          if s.id notin r.headRequested:
            r.headRequested.incl s.id
            r.logTiming("head job for story " & $s.id & " (" & s.feedTitle & ")")
            queueText(r.dialog.hwnd, s.id, r.db.storyBody(s.id).url, 0, droppable = true, head = true)
          wantedPages.incl s.id
        if picture.len > 0:
          wanted.incl picture
          cursor(14, y + 6)
          if picture in r.thumbs:
            r.thumbs[picture].imageCover(px(ThumbW), px(ThumbH)); r.thumbsDrawn.incl picture
          else:
            rect(px(ThumbW), px(ThumbH), 0x7A828C, 0.08)   # its place is kept while it loads, so nothing moves
            if picture notin r.noImage: inc waiting
            r.loadThumb(picture, 0)
        tx = 14 + px(ThumbW) + 12   # with or without a picture: all titles start in one column
      let textW = max(w - 20 - tx - 10, 60)
      let perLine = max(int(textW / px(7.5)), 10)
      cursor(tx, y + px(4)); textColored(age(s.published), ageColor(s.published))
      cursor(tx + px(40), y + px(5)); help(cut(s.feedTitle, 40))
      cursor(tx, y + px(24))
      let title = cut((if s.starred: "* " else: "") & s.title, perLine * 2)
      if s.read: textMutedWrapped(title, textW) else: textWrapped(title, textW)
      let titleH = textHeight(title, textW)
      if titleH < px(40):   # room for the start of the text below a one-line title
        cursor(tx, y + px(28) + titleH); help(cut(r.teaser(s.id), perLine * 2), textW)
      if i < r.shown.high:
        cursor(12, y + px(CardH) - 2); rect(w - 36, 1, 0x7A828C, 0.25)
    if r.shown.len == 0:
      cursor(10, 6); textMuted("Nothing to show.")
  endCard()
  if r.look.showImages:
    if firstSeen >= 0:   # one screen ahead in both directions, nearer first; no page loads for these
      let screen = lastSeen - firstSeen + 1
      for j in max(firstSeen - screen, 0) .. min(lastSeen + screen, r.shown.high):
        if j in firstSeen .. lastSeen: continue
        let picture = r.cardPicture(r.shown[j].id).url
        if picture.len > 0:
          wanted.incl picture
          r.loadThumb(picture, 1 + (if j < firstSeen: firstSeen - j else: j - lastSeen))
    for url in retainThumbs(wanted): r.imageRequested.excl url   # scrolled far away: not loaded after all
    for id in retainPages(wantedPages): r.headRequested.excl id
  if r.timingSince > 0 and waiting == 0 and firstSeen >= 0 and r.look.showImages:
    r.logTiming("magazine: " & $(lastSeen - firstSeen + 1) & " cards in view complete after " &
                $int((epochTime() - r.timingSince) * 1000) & " ms")
    r.timingSince = 0
  r.scrollSel = false
  if pick >= 0: r.select(pick)

proc drawPicture(r: Reader, url: string, w: float32, drawn: var seq[Texture]) =
  ## One picture of the story at the column width (at most its own size); the same picture under another address
  ## (another size) only once.
  if url notin r.textures: return
  let t = r.textures[url]
  for other in drawn:
    if samePicture(t, other): return
  drawn.add t
  let shownW = min(w - 40, t.width.float32)
  text(" "); t.image(shownW, shownW * t.height.float32 / t.width.float32)

proc face(column: ColumnFont): pointer =
  ## A column's font (tab Darstellung); nil = Segoe UI, the normal font with its fall-backs (CJK, icons).
  if column.font == ReadingFonts[0][0]: nil else: font(fontFile(column.font))

template inColumn(r: Reader, column: Column, body: untyped) =
  ## Draws `body` in the font and size of one column of the main window; its distances scale with the size.
  let columnFont = r.look.fonts[column]
  k = columnFont.size.float32 / NormalFont.size.float32
  pushFont(face(columnFont), columnFont.size.float32)
  body
  popFont()
  k = 1

proc bodyText(r: Reader, content: string, wrap: float32) =
  ## The article text, also in the line spacing of the tab Darstellung.
  let reading = r.look.fonts[colReading]
  textFlow(content, wrap, face(reading), reading.size.float32, r.look.lineSpacing.float32 / 100)

proc drawRead(r: Reader, x, w, h: float32, back = false) =
  ## `back`: layout Titelliste, the story stands in place of the list; a button (and Backspace) returns to it.
  if beginList("##read", x, ColumnsY, w, h):
    if r.toTop: scrollTo(0); r.toTop = false
    if r.pageScroll != 0: scrollBy(r.pageScroll); r.pageScroll = 0
    if back:
      cursor(12, 8)
      if button("< Back to the list", px(170), px(26)): r.reading = false
    if r.sel < 0:
      cursor(12, 10); textMuted("Select a story (j/k).")
    else:
      let s = r.shown[r.sel]
      let pageText = r.wantsPageText(r.body.text)
      # the longer of feed and page text (some feeds carry more than the page extraction finds); the feed's alone when
      # its text is complete or page text is switched off
      let content = if pageText and preferPage(r.body.text, r.full): r.full else: r.body.text
      let words = strutils.splitWhitespace(content).len
      var host = ""
      try: host = parseUri(r.body.url).hostname except CatchableError: discard
      cursor(12, if back: px(44) else: 8'f32); headline(r.body.title, w - 40)
      if itemLink(): openInBrowser(r.body.url)   # the headline opens the article page, like `o`
      var meta = s.feedTitle
      if r.body.author.len > 0: meta.add "  ·  " & r.body.author
      meta.add "  ·  " & fromUnix(s.published).local.format("yyyy-MM-dd HH:mm") & "  ·  " & $max(words div 220, 1) & " min"
      if host.len > 0: meta.add "  ·  " & host
      help(meta, w - 40)
      let shown = plainText(cutUtf8(content, MaxReadBytes))   # reader2 shows no inline styles
      var drawn: seq[Texture]
      if r.look.showImages:   # pictures without a place in the text (above the text block, or the feed text is shown) first
        for url in r.images:
          if ImageMarker & url notin shown: r.drawPicture(url, w, drawn)
        if r.images.len == 0 and r.feedPicture.len > 0 and r.textState == tsDone:   # the article has none: the feed's
          r.drawPicture(r.feedPicture, w, drawn)
      # the text waits (at most WaitSec) for the full text and the pictures, so nothing moves once it is shown
      if (r.textState == tsLoading or r.picturesPending()) and epochTime() - r.selectedAt < WaitSec:
        discard SetTimer(r.dialog.hwnd, WaitTimer, 250, redrawTick)   # ends the wait on time even when nothing arrives
        text(" "); textColored("loading ...", HeatRgb)
        endCard()
        return
      discard KillTimer(r.dialog.hwnd, WaitTimer)
      case r.textState
      of tsLoading: textColored("loading full text ...", HeatRgb)
      of tsDone:
        if pageText and r.full.len == 0 and r.body.url.len > 0: textMuted("no full text found, feed text below (o opens the page)")
      of tsNone: discard
      text(" ")
      var rest = shown   # the text, with each picture where the article has it
      while true:
        let at = rest.find(ImageMarker)
        if at < 0: break
        var stop = rest.find('\n', at)
        if stop < 0: stop = rest.len
        let before = rest[0 ..< at].strip()
        if before.len > 0: r.bodyText(before, w - 40)
        if r.look.showImages: r.drawPicture(rest[at + ImageMarker.len ..< stop], w, drawn)
        rest = rest[stop .. ^1]
      r.bodyText(rest.strip(), w - 40)
      text(" ")
  endCard()

proc drawGrid(r: Reader, x, w, h: float32) =
  let LabelW = px(190)
  let cw = (w - LabelW - 30) / grid.Hours.float32
  var pick: tuple[feed, hour: int64]
  if beginList("##grid", x, ColumnsY, w, h):
    for col in countup(0, grid.Hours - 1, 6):   # hour labels every 6 hours, oldest left
      cursor(LabelW + float32(col) * cw, 4)
      help(fromUnix((r.heat.firstHour + col) * 3600).local.format("HH") & "h")
    var y = 4 + rowH()
    for f in r.feeds:
      let counts = r.heat.counts.getOrDefault(f.id)
      cursor(4, y)
      if selectable("##g" & $f.id, w - 20, rowH() - 2):
        let col = int((itemMouseX() - LabelW + 4) / cw)
        if col in 0 ..< grid.Hours and counts[col] > 0: pick = (f.id, r.heat.firstHour + col)
      cursor(10, y + px(3)); help(cut(f.title, 24))
      for col in 0 ..< grid.Hours:
        cursor(LabelW + float32(col) * cw, y + 2)
        let level = r.heat.level(counts[col])
        rect(cw - 1, rowH() - 6, HeatRgb, if level > 0: level else: 0.06)
      y += rowH()
  endCard()
  if pick.feed != 0:
    r.feedId = pick.feed; r.folderId = 0; r.cellHour = pick.hour; r.gridView = false
    r.search = toBuffer("", 256); r.sel = -1; r.reload()
    r.status = $r.shown.len & " stories " & fromUnix(pick.hour * 3600).local.format("ddd HH") & ":00" & " (pick a feed to leave)"

proc layoutFile(r: Reader): string = r.stateFile.parentDir / "layout.txt"

proc layoutState(r: Reader): string =
  ## What layout.txt keeps besides the sizes: the selected feed or folder and the closed folders.
  if r.feedId != 0: result = "feed:" & $r.feedId
  elif r.folderId != 0: result = "folder:" & $r.folderId
  var closed: seq[int64]
  for id in r.collapsed: closed.add id
  closed.sort()
  for id in closed: result.add " " & $id

proc loadLayout(r: Reader) =
  ## "sourcesW storiesW windowW windowH [feed:<id> | folder:<id>] folderId..." (the selection, the closed folders);
  ## missing or broken values: the defaults.
  r.sourcesW = SourcesW; r.storiesW = StoriesW; r.winW = Width; r.winH = Height
  var parts: seq[string]
  try: parts = strutils.splitWhitespace(readFile(r.layoutFile))
  except CatchableError: return
  try:
    if parts.len >= 2:   # older files have only the two column widths
      r.sourcesW = max(parseFloat(parts[0]).float32, MinColumn); r.storiesW = max(parseFloat(parts[1]).float32, MinColumn)
    if parts.len >= 4:
      r.winW = max(int32(parseInt(parts[2])), MinWidth); r.winH = max(int32(parseInt(parts[3])), MinHeight)
  except ValueError: discard
  for token in parts[min(4, parts.len) .. ^1]:
    try:
      if token.startsWith("feed:"): r.feedId = parseBiggestInt(token[5 .. ^1])
      elif token.startsWith("folder:"): r.folderId = parseBiggestInt(token[7 .. ^1])
      else: r.collapsed.incl parseBiggestInt(token)
    except ValueError: discard

proc saveLayout(r: Reader) =
  var (w, h) = r.dialog.size
  if r.maximized:   # the size to come back to, not the monitor's
    w = r.restoreRect.right - r.restoreRect.left; h = r.restoreRect.bottom - r.restoreRect.top
  r.savedLayout = r.layoutState()
  try: writeFile(r.layoutFile, $int(r.sourcesW) & " " & $int(r.storiesW) & " " & $w & " " & $h & " " & r.savedLayout)
  except CatchableError: discard   # a convenience; a read-only folder must not block closing

proc toggleMaximize(r: Reader) =
  ## Fills the work area of the window's monitor (taskbar stays visible), or goes back to the size and place before.
  ## Called after a frame: resizing re-creates the back buffer.
  let hwnd = r.dialog.hwnd
  var area: RECT
  if r.maximized:
    area = r.restoreRect
  else:
    discard GetWindowRect(hwnd, addr r.restoreRect)
    var info = MONITORINFO(cbSize: DWORD(sizeof(MONITORINFO)))
    discard GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), addr info)
    area = info.rcWork
  r.maximized = not r.maximized
  discard SetWindowPos(hwnd, 0, area.left, area.top, area.right - area.left, area.bottom - area.top,
                       SWP_NOZORDER or SWP_NOACTIVATE)

proc toTray(r: Reader) =
  var unread = 0
  for f in r.feeds: unread += f.unread
  hideToTray(r.dialog.hwnd, "reader2 - " & $unread & " unread",
             proc () = discard PostMessageW(r.dialog.hwnd, WM_CLOSE, 0, 0))   # "Quit" in the tray menu

proc drawTitleButtons(r: Reader) =
  ## Left of the close button: maximize / restore, and "close to tray" (segmdl2 ChromeMaximize / ChromeRestore,
  ## ChromeMinimize). The window changes after the frame.
  if titleButton((if r.maximized: RestoreGlyph else: MaximizeGlyph) & "##maximize", 1):
    r.dialog.runAfterFrame(proc () = r.toggleMaximize())
  if titleButton(TrayGlyph & "##tray", 2):
    r.dialog.runAfterFrame(proc () = r.toTray())

proc draw(r: Reader) =
  r.collectLink()
  if r.refreshing: r.collectRefresh()
  elif linkBuiltinActive() and epochTime() - r.lastRefresh > AutoRefreshSec: r.startRefreshNow(manual = false)
  r.collectTexts()
  r.collectImages()
  let (winW, winH) = r.dialog.size
  let width = winW.float32
  let h = winH.float32 - ColumnsY - px(32)
  r.handleKeys(h)
  r.drawTitleButtons()
  r.drawStrip()
  r.inColumn(colSources): r.drawSources(h)
  let x = 14 + r.sourcesW + Gap
  let twoColumns = not r.gridView and r.look.layout != lyTitles   # list | reading pane, with a border between
  if r.gridView:
    r.inColumn(colStories): r.drawGrid(x, width - x - 14, h)
  elif r.look.layout == lyTitles:
    if r.reading and r.sel >= 0:
      r.inColumn(colReading): r.drawRead(x, width - x - 14, h, back = true)
    else:
      r.inColumn(colStories): r.drawStories(x, width - x - 14, h)
  else:
    r.inColumn(colStories):
      if r.look.layout == lyMagazine: r.drawMagazine(x, r.storiesW, h) else: r.drawStories(x, r.storiesW, h)
    let rx = x + r.storiesW + Gap
    r.inColumn(colReading): r.drawRead(rx, width - rx - 14, h)
  # column borders, drawn last so they sit on top; each column keeps at least MinColumn
  let rightOfSources = if twoColumns: r.storiesW + Gap + MinColumn else: MinColumn
  r.sourcesW = clamp(r.sourcesW + splitter("##split1", x - Gap, ColumnsY, Gap, h), MinColumn, width - 28 - Gap - rightOfSources)
  if twoColumns:
    r.storiesW = clamp(r.storiesW + splitter("##split2", x + r.storiesW, ColumnsY, Gap, h), MinColumn, width - x - 14 - Gap - MinColumn)
  cursor(18, winH.float32 - px(26)); help(if r.look.layout == lyTitles: KeyHelp & "  Enter open  Backspace list" else: KeyHelp)
  if r.layoutState() != r.savedLayout: r.saveLayout()   # a folder opened / closed or another source picked: kept at once

proc openMainWindow*(db: PDb, stateFile: string, onClosed: proc ()) =
  let r = Reader(db: db, stateFile: stateFile, search: toBuffer("", 256), sel: -1, status: "Ready")
  r.loadLayout()
  block validSelection:   # the source picked last time may be gone (deleted, or a folder removed)
    let table = if r.feedId != 0: "feed" elif r.folderId != 0: "folder" else: ""
    if table.len == 0: break validSelection
    let st = db.prepare("SELECT 1 FROM " & table & " WHERE id = ?1")
    defer: finalize(st)
    st.bindInt(1, if r.feedId != 0: r.feedId else: r.folderId)
    if not st.step(): (r.feedId = 0; r.folderId = 0)
  r.savedLayout = r.layoutState()
  r.daemon = loadDaemonSettings(stateFile.parentDir)
  r.look = loadLook(stateFile.parentDir)
  setImageCache(stateFile.parentDir / "images")
  r.reload()
  r.dialog = openGlassDialog(0, "reader2", r.winW, r.winH, 30, false, proc (d: GlassDialog) = r.draw(),
                             proc () = r.saveLayout(); removeTrayIcon(); stopLink(); onClosed())
  r.dialog.makeResizable(MinWidth, MinHeight)
  r.dialog.setTitleButtons(2)
  discard SetTimer(r.dialog.hwnd, ClockTimer, 30_000, redrawTick)   # clock, auto refresh and refresh progress
  # which way fetches is decided on the feedlink thread; its first event starts the own fetching when there is no daemon
  startLink(r.linkConfig())
