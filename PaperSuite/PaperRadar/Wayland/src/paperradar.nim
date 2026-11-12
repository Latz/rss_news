## PaperRadar (Linux / Wayland): the program of ../../Windows/src/paperradar.nim (included: the same actions, data
## and host) on Qt windows (viewportqt, feedswinqt). Data in $XDG_DATA_HOME/paperradar.
##
##   paperradar              run
##   paperradar --selftest   open the window on a sample database, drive it with key presses (shell commands are only
##                           logged), exit with 1 on a failed check
##   paperradar --shot FILE  same, and save screenshots of the windows (PNG)
include "../../Windows/src/paperradar.nim"
import qtwin

proc pumpQt(milliseconds: int) =
  ## Lets Qt deliver events and paint for a while (self test).
  let until = nowMs() + milliseconds
  while nowMs() < until:
    processEvents()
    sleep(2)

proc runSelfTestQt(shotPath: string) =
  repo = openRepo(":memory:")
  repo.initFeeds()
  let now = getTime().toUnix
  repo.execScript("BEGIN;")
  for paper in sampleCorpus(800, now, scoreCfg):
    discard repo.upsertPaper("sample:" & $paper.id, paper, now)
  repo.execScript("COMMIT;")
  reload()
  v.show(maximized = false)
  pumpQt(500)
  var failures = 0
  proc expect(name: string, ok: bool) =
    echo (if ok: "PASS  " else: "FAIL  "), name
    if not ok: inc failures
  proc shot(name: string) =
    if shotPath.len > 0:
      repaintNow(v.hwnd)
      let path = shotPath.changeFileExt("") & name & ".png"
      echo "screenshot: ", path, (if saveGrab(v.hwnd, path): "" else: " (failed)")
  proc typeSearch(text: string) =
    v.press('/')
    for character in text: v.press(character)
    v.pressKey(gridmodel.VkReturn)
    pumpQt(30)
  expect("800 sample papers listed", v.state.totalItems == 800)
  shot("")
  v.press('G'); pumpQt(30)
  expect("G jumps to the end and the window of rows follows", v.state.selectedRow == 799 and v.selectedPaper >= 0)
  v.press('g'); pumpQt(30)
  for _ in 1 .. 250: v.press('j')
  pumpQt(30)
  expect("250 x j", v.state.selectedRow == 250 and v.selectedPaper >= 0)
  v.press('g')
  typeSearch("fuzz")
  expect("search narrows the list", v.state.totalItems > 0 and v.state.totalItems < 800)
  v.pressKey(gridmodel.VkEscape); pumpQt(30)
  expect("Esc clears the filters", v.state.totalItems == 800)
  # inspector
  v.press('g'); pumpQt(30)
  let fullRows = v.rowsOnScreen
  v.press('a'); pumpQt(400)
  expect("a opens the inspector on the gist", v.state.inspectorOpen and not v.state.abstractFull and v.slideProgress == 1)
  expect("the inspector holds the selected paper's gist", v.detail.gistSummary.len == 3 and v.detail.abstractRaw.len > 0)
  expect("the grid made room", v.rowsOnScreen < fullRows)
  shot("_inspector")
  v.press('a'); pumpQt(100)
  expect("a again shows the full abstract", v.state.abstractFull)
  v.pressKey(gridmodel.VkEscape); pumpQt(400)
  expect("Esc closes the drawer", not v.state.inspectorOpen and v.slideProgress == 0 and v.rowsOnScreen == fullRows)
  # Enter and v against a temporary vault
  let root = getTempDir() / "paperradar_wl_vault"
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
  v.press('g'); pumpQt(30)
  shellLog.setLen(0)
  v.pressKey(gridmodel.VkReturn); pumpQt(30)
  expect("Enter opens the vault file", shellLog == @[file] and repo.loadDetail(tid).isPdfDownloaded)
  shellLog.setLen(0)
  v.press('v'); pumpQt(30)
  expect("v shows it in the file manager", shellLog == @["reveal " & file])
  removeDir(root)
  # watched topics
  v.press('s'); pumpQt(20)
  expect("s without a search asks for one", v.status.startsWith("type a search first"))
  typeSearch("memory safety")
  v.press('s'); pumpQt(30)
  expect("s turns the search into a topic", watched.len == 1 and v.status.startsWith("watching 'memory safety'"))
  v.pressKey(gridmodel.VkEscape); pumpQt(30)
  let entry = RawEntry(guid: "g-new", title: "A fresh look at memory safety", link: "https://arxiv.org/abs/2699.12345",
                       feedUrl: "https://rss.arxiv.org/rss/cs.SE", body: "We study memory safety in practice.",
                       published: now + 500)
  expect("a new matching paper is stored", repo.storeEntries(scoreCfg, @[entry], watched) == 1)
  reload(); refreshInfo(); pumpQt(30)
  expect("it is an unseen hit (dot, counter, window title)", repo.watchNewTotal() == 1 and v.items[0].watchNew and
         "1 new in watched topics" in v.title)
  shot("_watch")
  v.press('w'); v.press('w'); pumpQt(30)
  v.press('x'); v.press('x'); pumpQt(30)
  expect("x x stops watching", watched.len == 0)
  # keys as the window gets them: virtual key, then the character
  v.press('g'); pumpQt(20)
  let rowBefore = v.state.selectedRow
  v.sendKey(0, "?"); pumpQt(30)
  expect("? opens the help", v.state.helpOpen)
  shot("_help")
  v.sendKey(0x4A, "j"); pumpQt(30)
  expect("a key closes the help and does not also move the selection", not v.state.helpOpen and v.state.selectedRow == rowBefore)
  v.sendKey(0x4A, "j"); pumpQt(30)
  expect("j moves down afterwards", v.state.selectedRow == rowBefore + 1)
  v.pressKey(gridmodel.VkEscape)
  v.press('/')
  for character in "kernel": v.press(character)
  v.sendKey(0x53, "\x13"); pumpQt(30)                      # Ctrl+S in the search box
  expect("Ctrl+S in the search box watches the search", not v.state.searching and watched.len == 1 and watched[0].terms == @["kernel"])
  v.pressKey(gridmodel.VkEscape); pumpQt(30)
  # theme
  v.applyTheme(tmDark)
  v.press('t'); pumpQt(30)
  expect("t cycles dark -> auto", v.themeMode == tmAuto and paletteDark == systemUsesDark())
  v.press('t'); pumpQt(30)
  expect("t cycles auto -> light", v.themeMode == tmLight and not paletteDark)
  shot("_light")
  v.press('t'); pumpQt(30)
  v.applyTheme(tmDark)
  # feed manager window
  discard repo.addFeed("https://a.example.org/rss", "Alpha")
  discard repo.addFeed("https://b.example.org/rss", "Beta")
  checkFeedHook = proc (url: string): tuple[status, title: string] =
    (if "bad" in url: ("Not a valid feed", "") else: ("OK", "Test  Feed"))
  v.press('f'); pumpQt(300)
  expect("f opens the feed manager window", feedsWindow() != 0)
  if feedsWindow() != 0:
    if shotPath.len > 0:
      repaintNow(feedsWindow())
      discard saveGrab(feedsWindow(), shotPath.changeFileExt("") & "_feeds.png")
    feedsKey(0x4A, "j"); feedsKey(0x20, " "); pumpQt(30)
    expect("space switches the selected feed off", not repo.listFeeds[1].enabled and repo.listFeeds[0].enabled)
    feedsKey(0x0D, "\r"); pumpQt(30)
    expect("Enter switches it on again", repo.listFeeds[1].enabled)
    feedsKey(0x44, "d"); feedsKey(0x44, "d"); pumpQt(30)
    expect("d d deletes the feed", repo.listFeeds.len == 1)
    feedsKey(0x41, "a")
    for character in "https://new.example.org/rss": feedsKey(0, $character)
    feedsKey(0x0D, "\r"); pumpQt(30)
    expect("a valid address is added with the feed's own title", repo.listFeeds.len == 2 and repo.listFeeds[1].name == "Test Feed")
    feedsKey(0x1B, "\x1B"); pumpQt(200)
    expect("Esc closes the window", feedsWindow() == 0)
  echo (if failures == 0: "self test: all passed" else: $failures & " check(s) FAILED")
  if failures > 0: quit(1)

proc mainWayland() =
  setAppInfo(AppInfo(name: "PaperRadar", dataDirName: "PaperRadar", dbFileName: "paperradar.db",
                     daemonAppId: "paperradar", userAgent: "PaperRadar/0.1"))
  let args = commandLineParams()
  let selftest = "--selftest" in args or "--shot" in args
  initQt("de.latz.paperradar", "PaperRadar")
  dryShell = selftest
  initHost(selftest)
  query.minScore = cfg.minScore
  v = newViewport(onAction)
  v.applyTheme(parseThemeMode(cfg.theme))
  v.onWindow = proc (viewport: Viewport) = loadWindow()
  v.onClosed = proc () = quitLoop()
  hostWnd = v.hwnd
  onNewData = afterNewData
  onReload = reload
  onChanged = refreshInfo
  onStatus = proc (msg: string) = v.status = msg
  onAlert = proc () =
    if not isActive(v.hwnd): alert(v.hwnd)
  onDataChanged = proc () =
    loadWindow()
    v.syncDetail(force = true)
  v.onMessage = onMessage
  v.loadDetail = proc (id: int64): PaperItem =
    result = repo.loadDetail(id)
    if result.watchNew:
      result.watchNew = false
      markSeen(id)
  v.vaultNote = proc (paper: PaperItem): string =
    if paper.isPdfDownloaded: "in vault: " & paper.localPdfPath
    elif paper.pdfUrl.len > 0: "PDF not downloaded (Enter fetches it)"
    else: "no PDF link"
  if selftest:
    let shotArg = args.find("--shot")
    runSelfTestQt(if shotArg >= 0 and shotArg + 1 < args.len: args[shotArg + 1] else: "")
    return
  openHost()
  reload()
  v.show()
  startHost()
  runLoop()
  stopHost()

mainWayland()
