## PaperRadar: scientific literature and patent monitor, a dense Direct2D grid over the feed daemon's papers.
##
## Pipeline: ingestion (daemon rows or own fetch) -> relevance score -> deterministic gist -> PDF vault, all stored
## in %APPDATA%\PaperRadar\paperradar.db and shown through windows of rows (limit/offset) of that database.
## All four phases are in place: Enter opens the paper's PDF (fetching it first if it is not in the vault yet),
## v reveals it in Explorer, a opens the slide-up inspector (gist, then full abstract).
##
##   paperradar.exe              run
##   paperradar.exe --selftest   open the window on a sample database, exercise windowing, search, inspector,
##                               Enter/v (shell commands are only logged, nothing is launched), exit
##   paperradar.exe --shot FILE  same, and save a screenshot of the window as BMP
##   paperradar.exe --download-test ARXIV_ID   fetch one PDF into a temporary vault (network), exit
import std/[monotimes, os, strutils, times]
import appinfo, config, ingest, sample
import db/paper_repo
import engine/[downloader, vault]
import host
import feedcore/feedrules
when defined(windows):
  import winim/lean
  import ui/[gridmodel, viewport, feedswin, palette]
  import gfx/[com, theme]
else:
  # Wayland (../../Wayland/src includes this file): the same window API on Qt
  import ui/[gridmodel, palette]
  import viewportqt, feedswinqt
  import gfxqt/[com, theme]
import std/json
import types, topics

const
  WindowSize = 300             ## rows held in memory

var
  v: Viewport
  query: PageQuery
  removeTopicName = ""         ## topic the user asked to stop watching once (x); the second press confirms
  removeTopicAt = 0'i64

when defined(windows):
  proc setDpiAwareness(ctx: pointer): BOOL {.stdcall, dynlib: "user32", importc: "SetProcessDpiAwarenessContext".}

proc nowMs(): int64 = getMonoTime().ticks div 1_000_000   ## monotonic milliseconds (for the double press of x)

proc refreshInfo() =
  var parts: seq[string]
  if sourceText.len > 0: parts.add sourceText
  if downloadsBusy() or dlTotal > 0:
    parts.add "PDF " & $dlDone & "/" & $dlTotal & (if dlFailed > 0: " (" & $dlFailed & " failed)" else: "")
  if dlLastError.len > 0 and dlFailed > 0: parts.add dlLastError
  if v.state.activeFilterCategory.len > 0: parts.add "cat:" & v.state.activeFilterCategory
  if v.state.activeTopic.len > 0: parts.add "topic:" & (if v.state.activeTopic == "*": "all watched" else: v.state.activeTopic)
  let fresh = repo.watchNewTotal()
  if fresh > 0:
    var per: seq[string]
    for summary in repo.watchSummary():
      if summary.fresh > 0: per.add summary.topic & " " & $summary.fresh
    parts.add "watch: " & $fresh & " new (" & per.join(", ") & ")"
  v.info = parts.join(" · ")
  v.setTitle(if fresh > 0: "PaperRadar — " & $fresh & " new in watched topics" else: "PaperRadar")
  v.invalidate()

proc loadWindow() =
  ## Reloads the window of rows around what is on screen; the filtered total stays as it is.
  let total = v.state.totalItems
  let base = windowStart(v.state.scrollOffset, v.rowsOnScreen, WindowSize, total)
  v.setWindow(repo.loadPage(query, WindowSize, base), base, total)

proc reload() =
  ## Recounts the filtered list (filter or data changed) and reloads the window.
  let total = repo.countPapers(query)
  v.state.totalItems = total
  v.state.scrollOffset = clamp(v.state.scrollOffset, 0, max(0, total - v.rowsOnScreen))
  loadWindow()

proc resetQuery() =
  query.text = v.state.searchQuery
  query.category = v.state.activeFilterCategory
  query.topic = v.state.activeTopic
  v.state.selectedRow = 0
  v.state.scrollOffset = 0
  reload()
  refreshInfo()

# ---- new data --------------------------------------------------------------------------------------------

proc afterNewData(added: int) =
  discard added
  let before = v.state.totalItems
  let wasScrolled = v.state.scrollOffset > 0
  reload()
  let delta = v.state.totalItems - before
  if wasScrolled and delta > 0:                 # newest first: keep the user's place instead of the row number
    v.state.selectedRow += delta
    v.state.scrollOffset += delta
    v.state.ensureVisible(v.heightDip)
    loadWindow()

# ---- watched topics --------------------------------------------------------------------------------------

proc markSeen(id: int64) =
  ## The paper was looked at: its unseen topic matches count as seen (grid dot, counters and title follow).
  repo.markWatchSeen(id)
  for i in 0 ..< v.items.len:
    if v.items[i].id == id: v.items[i].watchNew = false
  refreshInfo()

proc cycleTopic(viewport: Viewport) =
  ## w: no filter -> any watched topic -> each topic -> no filter.
  if watched.len == 0:
    viewport.status = "no watched topics yet: search with /, then press s to watch it"
    return
  var names = @["", "*"]
  for topic in watched: names.add topic.name
  let i = names.find(viewport.state.activeTopic)        # unknown name (topic gone): -1 -> first entry
  viewport.state.activeTopic = names[(i + 1) mod names.len]
  resetQuery()

proc saveTopic(viewport: Viewport) =
  ## s: the search text becomes a new topic, or another term of the topic that is selected with w.
  viewport.status = watchSearch(viewport.state.searchQuery, viewport.state.activeTopic, viewport.state.activeFilterCategory)
  refreshInfo()

proc stopWatching(viewport: Viewport) =
  ## x: a second press within 5 s confirms.
  let name = viewport.state.activeTopic
  if name.len == 0 or name == "*":
    viewport.status = "select a topic with w first, then press x to stop watching it"
    return
  let now = nowMs()
  if removeTopicName == name and now - removeTopicAt < 5000:
    dropTopic(name)
    removeTopicName = ""
    viewport.state.activeTopic = ""
    resetQuery()
    viewport.status = "stopped watching '" & name & "'"
  else:
    removeTopicName = name
    removeTopicAt = now
    viewport.status = "press x again within 5 s to stop watching '" & name & "'"

# ---- window ----------------------------------------------------------------------------------------------

proc onAction(viewport: Viewport, action: GridAction) =
  case action
  of gaQueryChanged: resetQuery()
  of gaCycleTopic: cycleTopic(viewport)
  of gaSaveTopic: saveTopic(viewport)
  of gaRemoveTopic: stopWatching(viewport)
  of gaMarkSeen:
    repo.markAllWatchSeen(query)
    loadWindow()
    refreshInfo()
    viewport.status = "marked as seen"
  of gaTheme:
    let mode = nextMode(viewport.themeMode)
    viewport.applyTheme(mode)
    if not dryShell: saveSetting(configPath(), "theme", %($mode))
    viewport.status = "theme: " & $mode & (if mode == tmAuto: " (follows Windows, now " & (if paletteDark: "dark" else: "light") & ")" else: "")
  of gaFeeds:
    try:
      openFeedsWindow(viewport.hwnd, appInfo().userAgent, feedRows(),
                      proc (rows: seq[FeedRow]) =
                        if applyFeedRows(rows): refreshInfo())
    except GfxError as e:
      viewport.status = "feed window: " & e.msg
  of gaCycleCategory:
    let cats = @[""] & repo.categories()
    var i = cats.find(viewport.state.activeFilterCategory)
    i = (i + 1) mod cats.len                    # unknown (category vanished): find = -1 -> first entry
    viewport.state.activeFilterCategory = cats[i]
    resetQuery()
  of gaOpenPdf:
    let k = viewport.selectedPaper
    if k < 0: return
    let detail = repo.loadDetail(viewport.items[k].id)       # fresh: the grid rows are a snapshot
    if detail.watchNew: markSeen(detail.id)
    let (msg, disk) = openPdf(detail)
    if disk: loadWindow()                       # the PDF column follows the disk
    viewport.status = msg
    viewport.syncDetail(force = true)
  of gaReveal:
    let k = viewport.selectedPaper
    if k < 0: return
    let detail = repo.loadDetail(viewport.items[k].id)
    if detail.watchNew: markSeen(detail.id)
    let (msg, disk) = revealPdf(detail)
    if disk: loadWindow()
    viewport.status = msg
    viewport.syncDetail(force = true)
  else: discard                                  # gaToggleAbstract: the viewport loads the selected paper's detail

proc onMessage(msg: UINT, wParam: WPARAM, lParam: LPARAM): bool =
  discard lParam
  handleMessage(msg, wParam)

# ---- self test -------------------------------------------------------------------------------------------

when defined(windows):
  proc pump(milliseconds: int64) =
    var message: MSG
    let t0 = GetTickCount64()
    while GetTickCount64() - t0 < milliseconds:
      while PeekMessageW(addr message, 0, 0, 0, PM_REMOVE) != 0:
        discard TranslateMessage(addr message)
        discard DispatchMessageW(addr message)
      Sleep(2)

  proc saveShot(hwnd: HWND, path: string) =
    var rect: RECT
    discard GetWindowRect(hwnd, addr rect)
    let w = rect.right - rect.left
    let h = rect.bottom - rect.top
    let screen = GetDC(0)
    let mem = CreateCompatibleDC(screen)
    let bmp = CreateCompatibleBitmap(screen, w, h)
    discard SelectObject(mem, bmp)
    # PrintWindow with PW_RENDERFULLCONTENT (2) renders the window itself, so another window in front of it
    # (the user's browser) never ends up in the screenshot; BitBlt from the screen is only the fallback
    if PrintWindow(hwnd, mem, 2) == 0:
      echo "PrintWindow failed: no screenshot"           # never fall back to the screen: it may show other windows
      return
    var bitmapInfo: BITMAPINFOHEADER
    bitmapInfo.biSize = DWORD(sizeof(bitmapInfo)); bitmapInfo.biWidth = w; bitmapInfo.biHeight = h; bitmapInfo.biPlanes = 1; bitmapInfo.biBitCount = 24
    let stride = ((w * 3 + 3) div 4) * 4
    var pix = newString(stride * h)
    discard GetDIBits(mem, bmp, 0, UINT(h), addr pix[0], cast[ptr BITMAPINFO](addr bitmapInfo), DIB_RGB_COLORS)
    var fileHeader: BITMAPFILEHEADER
    fileHeader.bfType = 0x4D42
    fileHeader.bfOffBits = DWORD(sizeof(fileHeader) + sizeof(bitmapInfo))
    fileHeader.bfSize = fileHeader.bfOffBits + DWORD(pix.len)
    var file = open(path, fmWrite)
    discard file.writeBuffer(addr fileHeader, sizeof(fileHeader))
    discard file.writeBuffer(addr bitmapInfo, sizeof(bitmapInfo))
    discard file.writeBuffer(addr pix[0], pix.len)
    file.close()
    echo "screenshot: ", path

  proc describe(label: string) =
    let k = v.selectedPaper
    echo label, ": total ", v.state.totalItems, ", window [", v.base, ", ", v.base + v.items.len, "), selected row ",
         v.state.selectedRow, " -> ", (if k >= 0: v.items[k].title else: "(not loaded)")

  proc runSelfTest(shotPath: string) =
    repo = openRepo(":memory:")
    repo.initFeeds()
    let now = getTime().toUnix
    let t0 = GetTickCount64()
    repo.execScript("BEGIN;")
    for paper in sampleCorpus(800, now, scoreCfg):
      discard repo.upsertPaper("sample:" & $paper.id, paper, now)
    repo.execScript("COMMIT;")
    echo "800 sample papers scored, summarized and stored: ", GetTickCount64() - t0, " ms"
    reload()
    v.show()
    pump(400)
    echo "first frame after show: ", v.firstPaintMs, " ms (paint ", v.lastPaintMs, " ms), rows on screen: ", v.rowsOnScreen
    describe("start")
    v.press('G'); pump(50); describe("after G (window must follow)")
    v.press('g'); pump(50); describe("after g")
    for _ in 1 .. 250: v.press('j')
    pump(50); describe("after 250 x j")
    v.press('g')
    for character in "/fuzz": v.press(character)
    pump(50); describe("search 'fuzz'")
    v.pressKey(gridmodel.VkReturn); pump(20)
    v.press('c'); pump(50); describe("category " & v.state.activeFilterCategory)
    v.pressKey(gridmodel.VkEscape); pump(50); describe("after Esc (filters cleared)")
    # ---- phase 4: inspector ----
    var failures = 0
    proc expect(name: string, ok: bool) =
      echo (if ok: "PASS  " else: "FAIL  "), name
      if not ok: inc failures
    v.press('g'); pump(30)
    let fullRows = v.rowsOnScreen              # depends on the screen size: compare with it, never with a fixed number
    v.press('a'); pump(300)
    expect("a opens the inspector on the gist", v.state.inspectorOpen and not v.state.abstractFull and v.slideProgress == 1)
    expect("the inspector holds the selected paper's gist", v.detail.gistSummary.len == 3 and v.detail.abstractRaw.len > 0)
    expect("the grid made room (rows on screen shrank)", v.rowsOnScreen < fullRows and v.state.selectedRow < v.state.scrollOffset + v.rowsOnScreen)
    if shotPath.len > 0: saveShot(v.hwnd, shotPath)
    v.press('j'); pump(50)
    expect("moving the selection loads the next paper", v.detail.id == v.items[v.selectedPaper].id)
    v.press('a'); pump(100)
    expect("a again shows the full abstract", v.state.abstractFull)
    if shotPath.len > 0: saveShot(v.hwnd, shotPath.changeFileExt("") & "_abstract.bmp")
    v.pressKey(gridmodel.VkEscape); pump(300)
    expect("Esc closes the drawer and the grid is full height again", not v.state.inspectorOpen and v.slideProgress == 0 and
           v.rowsOnScreen == fullRows)
    # ---- phase 4: Enter and v against a temporary vault ----
    let root = getTempDir() / "paperradar_p4_test"
    removeDir(root)
    vaultDir = root
    var testPaper = PaperItem(arxivId: "2699.00001", title: "Vault test paper", category: "cs.SE", publishedAt: now + 100,
                       abstractRaw: "One. Two. Three.")
    let tid = repo.upsertPaper("arxiv:2699.00001", testPaper, now).id
    testPaper.id = tid
    let file = vaultPath(root, testPaper)
    createDir(parentDir(file))
    writeFile(file, "%PDF-1.4 test")
    reload()
    v.press('g'); pump(30)
    expect("the new paper is the first row", v.items[v.selectedPaper].id == tid)
    shellLog.setLen(0)
    v.pressKey(gridmodel.VkReturn); pump(30)
    expect("Enter opens the vault file", shellLog == @[file])
    expect("... and the database learned that the PDF is there", repo.loadDetail(tid).isPdfDownloaded)
    shellLog.setLen(0)
    v.press('v'); pump(30)
    expect("v reveals it in Explorer", shellLog == @["explorer.exe /select,\"" & file & "\""])
    removeFile(file)
    shellLog.setLen(0)
    v.pressKey(gridmodel.VkReturn); pump(30)
    expect("a deleted file opens nothing and makes the paper pending again",
           shellLog.len == 0 and not repo.loadDetail(tid).isPdfDownloaded and v.status == "this paper has no PDF link")
    v.press('v'); pump(30)
    expect("v without a file opens the folder", shellLog == @[parentDir(file)] and v.status == "no PDF yet: opened the folder")
    removeDir(root)
    # ---- watched topics ----
    proc windowTitle(): string =
      var buffer = newWString(256)
      let n = GetWindowTextW(v.hwnd, &buffer, 256)
      buffer.setLen(n)
      $buffer
    proc typeSearch(text: string) =
      v.press('/')
      for character in text: v.press(character)
      v.pressKey(gridmodel.VkReturn)
      pump(30)
    v.pressKey(gridmodel.VkEscape); pump(30)
    expect("start: nothing filtered", v.state.activeTopic == "" and v.state.searchQuery == "")
    v.press('w'); pump(20)
    expect("w without topics says how to create one", v.status.startsWith("no watched topics"))
    v.press('s'); pump(20)
    expect("s without a search asks for one", v.status.startsWith("type a search first"))
    typeSearch("memory safety")
    let searchHits = v.state.totalItems
    expect("the search finds papers", searchHits > 0)
    v.press('s'); pump(30)
    expect("s turns the search into a topic", watched.len == 1 and watched[0].terms == @["memory safety"] and
           v.status.startsWith("watching 'memory safety'"))
    expect("papers already there are shown as seen: no counter, no dot", repo.watchNewTotal() == 0 and
           windowTitle() == "PaperRadar")
    v.press('s'); pump(20)
    expect("saving the same name again is refused", v.status.startsWith("already watching") and watched.len == 1)
    v.pressKey(gridmodel.VkEscape); pump(30)
    v.press('w'); pump(30)
    expect("w: any watched topic", v.state.activeTopic == "*" and v.state.totalItems >= searchHits)
    let topicHits = v.state.totalItems
    v.press('w'); pump(30)
    expect("w: the topic itself", v.state.activeTopic == "memory safety" and v.state.totalItems == topicHits)
    v.press('w'); pump(30)
    expect("w: back to everything", v.state.activeTopic == "" and v.state.totalItems > topicHits)
    # a new paper that matches arrives
    let entry = RawEntry(guid: "g-new", title: "A fresh look at memory safety", link: "https://arxiv.org/abs/2699.12345",
                         feedUrl: "https://rss.arxiv.org/rss/cs.SE", body: "We study memory safety in practice.",
                         published: now + 500)
    expect("a new matching paper is stored", repo.storeEntries(scoreCfg, @[entry], watched) == 1)
    reload(); refreshInfo(); pump(30)
    expect("it is an unseen hit (dot, counter, window title)", repo.watchNewTotal() == 1 and v.items[0].watchNew and
           "1 new in watched topics" in windowTitle() and "watch: 1 new" in v.info)
    if shotPath.len > 0: saveShot(v.hwnd, shotPath.changeFileExt("") & "_watch.bmp")
    v.press('g'); v.press('a'); pump(300)
    expect("looking at it in the inspector marks it seen", repo.watchNewTotal() == 0 and not v.items[0].watchNew and
           windowTitle() == "PaperRadar" and "memory safety" in v.detail.topics)
    v.pressKey(gridmodel.VkEscape); pump(300)
    let entry2 = RawEntry(guid: "g-new2", title: "Memory safety again", link: "https://arxiv.org/abs/2699.12346",
                          feedUrl: "https://rss.arxiv.org/rss/cs.SE", body: "More on memory safety.", published: now + 600)
    discard repo.storeEntries(scoreCfg, @[entry2], watched)
    reload(); refreshInfo(); pump(30)
    expect("a second unseen hit", repo.watchNewTotal() == 1)
    v.press('m'); pump(30)
    expect("m marks the view as seen", repo.watchNewTotal() == 0 and v.status == "marked as seen")
    # add a term to the topic, then stop watching it
    v.press('w'); v.press('w'); pump(30)
    expect("the topic is selected", v.state.activeTopic == "memory safety")
    typeSearch("fuzz")
    v.press('s'); pump(30)
    expect("s adds the search as a term of the selected topic", watched[0].terms == @["memory safety", "fuzz"] and
           v.status.startsWith("added 'fuzz'"))
    v.press('s'); pump(20)
    expect("the same term twice is refused", v.status.startsWith("'memory safety' already has the term"))
    v.press('x'); pump(20)
    expect("x asks for a second press", v.status.startsWith("press x again") and watched.len == 1)
    v.press('x'); pump(30)
    expect("the second x stops watching", watched.len == 0 and v.state.activeTopic == "" and repo.watchSummary().len == 0 and
           v.status == "stopped watching 'memory safety'")
    v.press('x'); pump(20)
    expect("x without a selected topic explains", v.status.startsWith("select a topic with w first"))
    # ---- theme ----
    v.applyTheme(tmDark)
    expect("the dark palette is set", paletteDark and pal.bgCol == DarkPalette.bgCol)
    v.press('t'); pump(50)
    expect("t cycles dark -> auto", v.themeMode == tmAuto and paletteDark == systemUsesDark())
    v.press('t'); pump(50)
    expect("t cycles auto -> light", v.themeMode == tmLight and not paletteDark and pal.bgCol == LightPalette.bgCol)
    if shotPath.len > 0: saveShot(v.hwnd, shotPath.changeFileExt("") & "_light.bmp")
    v.press('t'); pump(50)
    expect("t cycles light -> dark", v.themeMode == tmDark and paletteDark and v.status.startsWith("theme: dark"))
    v.press('t'); v.press('t'); pump(30)
    expect("... and the choice is not written in a self test", not fileExists(configPath()) or loadConfig().theme != "light")
    v.applyTheme(tmDark)
    # ---- feed manager window ----
    discard repo.addFeed("https://a.example.org/rss", "Alpha")
    discard repo.addFeed("https://b.example.org/rss", "Beta")
    checkFeedHook = proc (url: string): tuple[status, title: string] =
      (if "bad" in url: ("Not a valid feed", "") else: ("OK", "Test  Feed"))
    v.press('f'); pump(300)
    let feedsHandle = feedsWindow()
    expect("f opens the feed manager window", feedsHandle != 0 and IsWindowEnabled(v.hwnd) == 0)
    if feedsHandle != 0:
      proc fchar(character: char) = discard SendMessageW(feedsHandle, WM_CHAR, WPARAM(ord(character)), 0)
      proc fkey(virtualKey: int) = discard SendMessageW(feedsHandle, WM_KEYDOWN, WPARAM(virtualKey), 0)
      pump(50)
      if shotPath.len > 0: saveShot(feedsHandle, shotPath.changeFileExt("") & "_feeds.bmp")
      fchar('j'); fchar(' '); pump(30)
      expect("space switches the selected feed off in the database", not repo.listFeeds[1].enabled and repo.listFeeds[0].enabled)
      fkey(0x0D); pump(30)
      expect("Enter switches it on again", repo.listFeeds[1].enabled)
      fchar('d'); pump(20)
      expect("d once only asks", repo.listFeeds.len == 2)
      fchar('d'); pump(30)
      expect("d twice deletes the feed, the papers stay", repo.listFeeds.len == 1 and repo.countPapers(PageQuery()) > 0)
      fchar('a')
      for character in "https://bad.example.org/x": fchar(character)
      fkey(0x0D); pump(30)
      expect("an invalid feed is not added", repo.listFeeds.len == 1)
      for _ in 1 .. 25: fchar(char(8))
      for character in "https://new.example.org/rss": fchar(character)
      fkey(0x0D); pump(30)
      expect("a valid address is added with the feed's own title", repo.listFeeds.len == 2 and repo.listFeeds[1].name == "Test Feed" and
             repo.listFeeds[1].url == "https://new.example.org/rss")
      if shotPath.len > 0: saveShot(feedsHandle, shotPath.changeFileExt("") & "_feeds2.bmp")
      fkey(0x1B); pump(200)
      expect("Esc closes the window and the main window works again", feedsWindow() == 0 and IsWindowEnabled(v.hwnd) != 0)
    # ---- help (real window messages: a key sends WM_KEYDOWN and then WM_CHAR) ----
    proc sendChar(character: char) = discard SendMessageW(v.hwnd, WM_CHAR, WPARAM(ord(character)), 0)
    proc sendKey(virtualKey: int) = discard SendMessageW(v.hwnd, WM_KEYDOWN, WPARAM(virtualKey), 0)
    v.pressKey(gridmodel.VkEscape); pump(30)
    # Ctrl+S in the search box: keeps the filter and watches it as a topic, without Enter first
    v.press('/')
    for character in "kernel": v.press(character)
    discard SendMessageW(v.hwnd, WM_CHAR, 0x13, 0)
    pump(30)
    expect("Ctrl+S in the search box watches the search as a topic", not v.state.searching and v.state.searchQuery == "kernel" and
           watched.len == 1 and watched[0].terms == @["kernel"] and v.status.startsWith("watching 'kernel'"))
    v.pressKey(gridmodel.VkEscape); pump(30)
    v.press('g'); pump(20)
    let rowBefore = v.state.selectedRow
    sendChar('?'); pump(30)
    expect("? opens the help", v.state.helpOpen)
    if shotPath.len > 0: saveShot(v.hwnd, shotPath.changeFileExt("") & "_help.bmp")
    sendKey(0x4A); sendChar('j'); pump(30)                   # the J key: WM_KEYDOWN, then WM_CHAR 'j'
    expect("a key closes the help and does not also move the selection", not v.state.helpOpen and
           v.state.selectedRow == rowBefore)
    sendChar('?'); pump(20)
    sendKey(0x1B); sendChar('\x1B'); pump(30)                # Esc
    expect("Esc closes it too, and the next key works again", not v.state.helpOpen)
    sendKey(0x4A); sendChar('j'); pump(30)
    expect("j moves down again afterwards", v.state.selectedRow == rowBefore + 1)
    sendChar('?'); pump(20)
    sendKey(0x25); pump(30)                                  # Left arrow: no WM_CHAR follows
    sendKey(0x4B); sendChar('k'); pump(30)                   # the next real key must not be swallowed
    expect("a key without a character does not swallow the next one", v.state.selectedRow == rowBefore)
    v.pressKey(gridmodel.VkEscape); pump(30)
    echo (if failures == 0: "inspector, Enter, v, watched topics and help: all passed" else: $failures & " check(s) FAILED")
    if failures > 0: quit(1)


  proc runDownloadTest(arxivId: string) =
    let root = getTempDir() / "paperradar_dl_test"
    removeDir(root)
    let paper = PaperItem(arxivId: arxivId, title: "download test", category: "cs.SE", publishedAt: getTime().toUnix,
                      pdfUrl: "https://arxiv.org/pdf/" & arxivId)
    let dest = vaultPath(root, paper)
    echo "target: ", dest
    discard startDownloads(@[DlJob(id: 1, url: paper.pdfUrl, dest: dest)], 0, uint32(WM_APP + 9))
    var waited = 0
    while waited < 90_000:
      let (ok, download) = pollDownload()
      if ok:
        echo "ok: ", download.ok, ", error: '", download.error, "', size: ", (if fileExists(dest): getFileSize(dest) else: -1'i64)
        removeDir(root)
        return
      Sleep(200)
      waited += 200
    echo "timeout"

  # ---- start -----------------------------------------------------------------------------------------------

  proc main() =
    setAppInfo(AppInfo(name: "PaperRadar", dataDirName: "PaperRadar", dbFileName: "paperradar.db",
                        daemonAppId: "paperradar", userAgent: "PaperRadar/0.1"))
    discard setDpiAwareness(cast[pointer](-4))   # per-monitor v2
    let args = commandLineParams()
    let k = args.find("--download-test")
    if k >= 0 and k + 1 < args.len:
      runDownloadTest(args[k + 1])
      return
    let selftest = "--selftest" in args or "--shot" in args
    if not selftest:
      discard CreateMutexW(nil, TRUE, "Local\\PaperRadarSingleton")
      if GetLastError() == ERROR_ALREADY_EXISTS: return
    dryShell = selftest
    initHost(selftest)
    query.minScore = cfg.minScore
    try:
      v = newViewport(onAction)
    except GfxError as e:
      discard MessageBoxW(0, newWideCString("Direct2D is not available: " & e.msg), "PaperRadar", MB_ICONERROR)
      return
    v.applyTheme(parseThemeMode(cfg.theme))
    v.onWindow = proc (viewport: Viewport) = loadWindow()
    hostWnd = v.hwnd
    onNewData = afterNewData
    onReload = reload
    onChanged = refreshInfo
    onStatus = proc (msg: string) = v.status = msg
    onDataChanged = proc () =
      loadWindow()
      v.syncDetail(force = true)                   # the open inspector shows the new vault state
    v.onMessage = onMessage
    v.loadDetail = proc (id: int64): PaperItem =
      result = repo.loadDetail(id)
      if result.watchNew:                          # looking at it in the inspector counts as seen (no reload here: setWindow would recurse)
        result.watchNew = false
        markSeen(id)
    v.vaultNote = proc (paper: PaperItem): string =
      if paper.isPdfDownloaded: "in vault: " & paper.localPdfPath
      elif paper.pdfUrl.len > 0: "PDF not downloaded (Enter fetches it)"
      else: "no PDF link"
    if selftest:
      let shotArg = args.find("--shot")
      runSelfTest(if shotArg >= 0 and shotArg + 1 < args.len: args[shotArg + 1] else: "")
      return
    openHost()
    reload()
    v.show()
    startHost()
    var message: MSG
    while GetMessageW(addr message, 0, 0, 0) > 0:
      discard TranslateMessage(addr message)
      discard DispatchMessageW(addr message)
    stopHost()

  main()
