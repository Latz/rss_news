## The main window: a glass window (glassui) with three columns -- feeds, stories, reading pane -- and a toolbar.
## All state is in `Reader`; `draw` runs once per frame and only ever reads it, changes are applied after the lists were drawn.
import std/[times, unicode, sets, tables]
import winim/lean
import winim/shell
import winim/inc/commdlg
import glassui/[glassdialog, imguilite]
import feedcore/[htmlsanitize, types]
import store, queries, refresh, opml

const
  Width = 1140'i32
  Height = 720'i32
  RefreshTimer = 2
  ToolbarY = 52'f32
  ColumnsY = 96'f32
  FeedsW = 250'f32
  FeedScale = 1.1'f32   # feed titles slightly larger than the normal text
  StoriesW = 390'f32
  Gap = 8'f32
  MaxBodyBytes = 30_000

type
  TreeRow = object
    kind: char                 # 'a' all stories, 'f' folder, 'e' feed
    id: int64
    depth: int
    label: string
    unread: int
  Reader = ref object
    db: PDb
    stateFile: string
    dialog: GlassDialog
    feeds: seq[FeedInfo]
    folders: seq[FolderInfo]
    tree: seq[TreeRow]
    open: HashSet[int64]       # expanded folders
    folderId: int64            # selected folder, 0 = none (feedId 0 and folderId 0 = all stories)
    shown: seq[StoryRow]
    feedId: int64              # 0 = all feeds
    unreadOnly, starredOnly: bool
    selected: int64            # story id, 0 = none
    body: StoryBody
    search, newUrl: string     # fixed-capacity edit buffers (glassui/imguilite)
    status: string
    refreshing: bool

proc cut(text: string, runes: int): string =
  if text.runeLen <= runes: text else: text.runeSubStr(0, runes) & "..."

proc whenText(t: int64): string =
  ## Time of day for today's stories, else the date as well; both in the user's Windows regional format.
  let d = fromUnix(t).local
  var st = SYSTEMTIME(wYear: WORD(d.year), wMonth: WORD(d.month.ord), wDay: WORD(d.monthday), wHour: WORD(d.hour), wMinute: WORD(d.minute))
  var buf: array[80, WCHAR]
  let today = now()
  if not (d.yearday == today.yearday and d.year == today.year):
    if GetDateFormatEx(LOCALE_NAME_USER_DEFAULT, DATE_SHORTDATE, addr st, nil, addr buf[0], 80, nil) > 0:
      result = $cast[WideCString](addr buf[0]) & " "
  if GetTimeFormatEx(LOCALE_NAME_USER_DEFAULT, TIME_NOSECONDS, addr st, nil, addr buf[0], 80) > 0:
    result.add $cast[WideCString](addr buf[0])

proc buildTree(r: Reader) =
  ## Flat rows of the visible tree, walked with an explicit stack: nesting depth is unlimited.
  var subfolders = initTable[int64, seq[int]]()      # parent -> indexes into r.folders (already sorted by name)
  for i, f in r.folders: subfolders.mgetOrPut(f.parent, @[]).add i
  var feedsIn = initTable[int64, seq[int]]()
  for i, f in r.feeds: feedsIn.mgetOrPut(f.folderId, @[]).add i
  var total = 0
  for f in r.feeds: total += f.unread
  r.tree = @[TreeRow(kind: 'a', label: "All stories", unread: total)]
  type Todo = tuple[kind: char, index, depth: int]
  var stack: seq[Todo]
  proc pushLevel(parent: int64, depth: int) =
    # pushed in reverse: folders first, then feeds, each in order
    for i in countdown(feedsIn.getOrDefault(parent).high, 0): stack.add (kind: 'e', index: feedsIn[parent][i], depth: depth)
    for i in countdown(subfolders.getOrDefault(parent).high, 0): stack.add (kind: 'f', index: subfolders[parent][i], depth: depth)
  pushLevel(0, 0)
  while stack.len > 0:
    let todo = stack.pop()
    if todo.kind == 'f':
      let f = r.folders[todo.index]
      r.tree.add TreeRow(kind: 'f', id: f.id, depth: todo.depth, label: f.name, unread: f.unread)
      if f.id in r.open: pushLevel(f.id, todo.depth + 1)
    else:
      let f = r.feeds[todo.index]
      r.tree.add TreeRow(kind: 'e', id: f.id, depth: todo.depth, label: f.title, unread: f.unread)

proc reload(r: Reader) =
  r.feeds = r.db.feedInfos()
  r.folders = r.db.folderInfos(r.feeds)
  r.buildTree()
  let query = fromBuffer(r.search).strip()
  r.shown = if query.len > 0: r.db.storiesByIds(r.db.searchStories(query))
            else: r.db.stories(r.feedId, r.unreadOnly, r.starredOnly, folderId = r.folderId)

proc select(r: Reader, id: int64) =
  r.selected = id
  r.body = r.db.storyBody(id)
  r.db.setRead(id)

proc redrawTick(hwnd: HWND, msg: UINT, id: UINT_PTR, time: DWORD) {.stdcall.} =
  discard InvalidateRect(hwnd, nil, FALSE)

proc startRefreshNow(r: Reader, manual = true) =
  if r.refreshing: return
  let hwnd = r.dialog.hwnd
  if r.db.startRefresh(r.stateFile, defaultPolicy(manual),
                       proc (context: int) {.nimcall, gcsafe.} = discard InvalidateRect(HWND(context), nil, FALSE), int(hwnd)):
    r.refreshing = true
    r.status = "Refreshing ..."
    discard SetTimer(hwnd, RefreshTimer, 500, redrawTick)   # the fetch thread only notifies at the end; repaint meanwhile

proc collect(r: Reader) =
  let c = r.db.pollRefresh()
  if c.changed: r.reload()
  if not c.ready:
    r.status = "Refreshing ... " & $(c.outcome.feedsOk + c.outcome.feedsFailed) & " feeds done, " & $c.outcome.newStories & " new stories"
    return
  r.refreshing = false
  discard KillTimer(r.dialog.hwnd, RefreshTimer)
  r.status = $c.outcome.newStories & " new stories, " & $c.outcome.feedsFailed & " feeds failed"
  r.reload()

proc addFeedFromInput(r: Reader) =
  let url = fromBuffer(r.newUrl).strip()
  if httpLinkOnly(url).len == 0:
    r.status = "Please enter an http(s) feed address."
    return
  discard r.db.addFeed(url)
  r.newUrl = toBuffer("")
  r.reload()
  r.startRefreshNow()

proc pickOpmlFile(owner: HWND): string =
  var name: array[1024, WCHAR]
  var ofn: OPENFILENAMEW
  ofn.lStructSize = DWORD(sizeof(ofn))
  ofn.hwndOwner = owner
  ofn.lpstrFile = addr name[0]
  ofn.nMaxFile = DWORD(name.len)
  ofn.lpstrFilter = newWideCString("OPML (*.opml;*.xml)\0*.opml;*.xml\0All files\0*.*\0")
  ofn.Flags = OFN_FILEMUSTEXIST or OFN_PATHMUSTEXIST or OFN_NOCHANGEDIR
  if GetOpenFileNameW(addr ofn) != 0: result = $cast[WideCString](addr name[0])

proc importFile(r: Reader) =
  let path = pickOpmlFile(r.dialog.hwnd)
  if path.len == 0: return
  try:
    let res = r.db.importOpml(readFile(path))
    r.status = "Imported " & $res.feeds & " feeds in " & $res.folders & " new folders (" & $res.skipped & " skipped)"
    r.reload()
  except CatchableError as e:
    r.status = "Import failed: " & e.msg

proc drawToolbar(r: Reader) =
  cursor(14, ToolbarY)
  if button("Refresh", 84, 0): r.startRefreshNow()
  sameLine()
  var changed = checkbox("Unread only", r.unreadOnly)
  sameLine()
  changed = checkbox("Starred", r.starredOnly) or changed
  sameLine()
  if button("Mark all read", 110, 0):
    r.db.markAllRead(r.feedId); changed = true
  sameLine(); itemWidth(170)
  changed = input("##search", r.search) or changed
  sameLine(); itemWidth(250)
  discard input("##newurl", r.newUrl)
  sameLine()
  if button("Add feed", 84, 0): r.addFeedFromInput()
  sameLine()
  if button("Import OPML", 100, 0):
    r.status = "Choose an OPML file ..."
    r.dialog.runAfterFrame(proc () = r.importFile())
  if changed: r.reload()

proc drawFeeds(r: Reader, h: float32) =
  var pickKind = ' '
  var pickId = 0'i64
  var toggle = 0'i64
  if beginList("##feeds", 14, ColumnsY, FeedsW, h):
    var y = 6'f32
    for row in r.tree:
      let indent = float32(min(row.depth, 8)) * 12      # drawing only: deeper levels share the last indent
      let selected = case row.kind
        of 'a': r.feedId == 0 and r.folderId == 0
        of 'f': r.folderId == row.id
        else: r.feedId == row.id
      let count = if row.unread > 0: " (" & $row.unread & ")" else: ""
      let x = 6 + indent
      let w = FeedsW - 24 - indent
      let iconW = if row.kind == 'f': 28'f32 else: 0
      cursor(x, y)
      if selectable("##f" & row.kind & $row.id, w, 30):
        # one row for icon and title (shared hover); a click on the folder icon opens/closes instead of selecting
        if itemMouseX() < iconW: toggle = row.id
        else: pickKind = row.kind; pickId = row.id
      if row.kind == 'f':
        cursor(x + 7, y + 7)
        icon(if row.id in r.open: "" else: "", FeedScale)   # Segoe MDL2: open / closed folder
      cursor(x + iconW + 8, y + 5)
      let label = cut(row.label, 24 - int(indent / 6))
      textScaled(label, FeedScale, selected)
      if count.len > 0:
        cursor(x + w - 50, y + 5); textMuted(count)
      y += 34
    if r.feeds.len == 0:
      cursor(10, y); textMuted("No feeds yet: add an address or import an OPML file.")
  endCard()
  if toggle != 0:
    if toggle in r.open: r.open.excl toggle else: r.open.incl toggle
    r.buildTree()
  if pickKind != ' ':
    r.feedId = if pickKind == 'e': pickId else: 0
    r.folderId = if pickKind == 'f': pickId else: 0
    r.search = toBuffer("", 256); r.reload()

proc drawStories(r: Reader, h: float32) =
  var pick = 0'i64
  if beginList("##stories", 14 + FeedsW + Gap, ColumnsY, StoriesW, h):
    var y = 6'f32
    let textW = StoriesW - 44
    for s in r.shown:
      let title = (if s.starred: "* " else: "") & s.title
      let rowH = headlineHeight(title, textW) + 34
      cursor(6, y)
      if selectable("##s" & $s.id, StoriesW - 24, rowH - 4): pick = s.id
      cursor(14, y + 4)
      headline(title, textW, s.read)
      cursor(14, y + rowH - 24); textMuted(whenText(s.published) & "  ·  " & (if s.author.len > 0: s.author else: s.feedTitle))
      y += rowH
    if r.shown.len == 0:
      cursor(10, y); textMuted("Nothing to show.")
    else:
      cursor(6, y + h - 40); text(" ")  # scroll room below the list: the last headline can reach the top
  endCard()
  if pick != 0:
    r.select(pick); r.reload()

proc drawReading(r: Reader, h: float32) =
  let x = 14 + FeedsW + Gap + StoriesW + Gap
  let w = Width.float32 - x - 14
  if beginList("##reading", x, ColumnsY, w, h):
    if r.selected == 0:
      cursor(10, 10); textMuted("Select a story.")
    else:
      cursor(10, 8)
      if button("Open", 70, 0) and r.body.url.len > 0:
        discard ShellExecuteW(HWND(0), newWideCString("open"), newWideCString(r.body.url), nil, nil, SW_SHOWNORMAL)
      sameLine()
      if button("Star", 60, 0):
        r.db.toggleStar(r.selected); r.reload()
      sameLine()
      if button("Unread", 80, 0):
        r.db.setRead(r.selected, false); r.reload()
      cursor(10, 48); textWrapped(r.body.title, w - 40)
      if r.body.author.len > 0:
        textMuted(r.body.author)
      cursor(10, 110); textWrapped(cutUtf8(r.body.text, MaxBodyBytes), w - 40)
  endCard()

proc draw(r: Reader) =
  if r.refreshing: r.collect()
  r.drawToolbar()
  let h = Height.float32 - ColumnsY - 34
  r.drawFeeds(h); r.drawStories(h); r.drawReading(h)
  cursor(18, Height.float32 - 28); textMuted(r.status)

proc openMainWindow*(db: PDb, stateFile: string, onClosed: proc ()) =
  let r = Reader(db: db, stateFile: stateFile, search: toBuffer("", 256), newUrl: toBuffer("", 1024), status: "Ready")
  r.reload()
  r.dialog = openGlassDialog(0, "Reader", Width, Height, 40, false, proc (d: GlassDialog) = r.draw(), onClosed)
  r.startRefreshNow(manual = false)
