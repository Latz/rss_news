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
import std/[atomics, hashes, os, strutils, times]
import winim/lean
import winim/inc/shellapi
import feedlink, feedbackend, feedadapter
import config, ingest, sample
import db/paper_repo
import engine/[downloader, scorer, vault]
import ui/[gridmodel, viewport]
import ui/win32/com
import types

const
  WmLink = WM_APP + 2
  WmFetched = WM_APP + 3
  WmDownload = WM_APP + 4
  TimerFetch = 2
  TimerDl = 3
  WindowSize = 300             ## rows held in memory
  DlBatch = 20
  MaxDlFailures = 3
  RescoreEverySec = 3600
  ScoreVersion = "2"           ## bump when the scorer's formula or defaults change: forces a rescore

var
  cfg: Config
  scoreCfg: ScoreConfig
  repo: Db                     # the UI thread's connection; worker threads open their own
  v: Viewport
  vaultDir: string
  query: PageQuery
  daemonRowid = 0'i64
  sourceText = ""
  dlTotal, dlDone, dlFailed = 0
  dlLastError = ""
  fetchBusy: Atomic[bool]
  fetchThread: Thread[string]
  fetchDone: Channel[FetchReport]
  feedsStamp = 0'i64
  repoPath = ""
  openAfter = 0'i64            ## the paper whose PDF is fetched because Enter was pressed: opened on arrival
  dryShell = false             ## self test: shell commands are logged, not run
  shellLog: seq[string]

fetchDone.open()

proc setDpiAwareness(ctx: pointer): BOOL {.stdcall, dynlib: "user32", importc: "SetProcessDpiAwarenessContext".}

# ---- shell: open a PDF, reveal it in Explorer --------------------------------------------------------------

proc shellRun(file, params: string) =
  if dryShell:
    shellLog.add file & (if params.len > 0: " " & params else: "")
  elif params.len > 0:
    discard ShellExecuteW(0, "open", file, params, nil, SW_SHOWNORMAL)
  else:
    discard ShellExecuteW(0, "open", file, nil, nil, SW_SHOWNORMAL)

proc revealInExplorer(path: string) = shellRun("explorer.exe", "/select,\"" & path & "\"")

proc localPdf(p: PaperItem): string =
  ## The paper's PDF if the file is really there, else "". The database follows the disk: a file the user deleted
  ## makes the paper pending again, a file that is there (earlier run) is recorded.
  let path = if p.localPdfPath.len > 0: p.localPdfPath else: vaultPath(vaultDir, p)
  if fileExists(path) and getFileSize(path) > 0:
    if not p.isPdfDownloaded: repo.markDownloaded(p.id, path)
    return path
  if p.isPdfDownloaded: repo.clearDownloaded(p.id)

# ---- rows ------------------------------------------------------------------------------------------------

proc refreshInfo() =
  var parts: seq[string]
  if sourceText.len > 0: parts.add sourceText
  if downloadsBusy() or dlTotal > 0:
    parts.add "PDF " & $dlDone & "/" & $dlTotal & (if dlFailed > 0: " (" & $dlFailed & " failed)" else: "")
  if dlLastError.len > 0 and dlFailed > 0: parts.add dlLastError
  if v.state.activeFilterCategory.len > 0: parts.add "cat:" & v.state.activeFilterCategory
  v.info = parts.join(" · ")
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
  v.state.selectedRow = 0
  v.state.scrollOffset = 0
  reload()
  refreshInfo()

# ---- vault -----------------------------------------------------------------------------------------------

proc queueDownloads(maxFailures: int) =
  if not cfg.autoDownload or downloadsBusy(): return
  var jobs: seq[DlJob]
  for p in repo.pendingDownloads(scoreCfg.vaultThreshold, maxFailures, DlBatch):
    jobs.add DlJob(id: p.id, url: p.pdfUrl, dest: vaultPath(vaultDir, p))
  if startDownloads(jobs, int(v.hwnd), uint32(WmDownload)):
    dlTotal += jobs.len
    refreshInfo()

proc onDownloads() =
  var changed = false
  while true:
    let (ok, r) = pollDownload()
    if not ok: break
    if r.ok:
      repo.markDownloaded(r.id, r.path)
      inc dlDone
      if r.id == openAfter:                      # Enter asked for this one
        openAfter = 0
        shellRun(r.path, "")
        v.status = "opened " & extractFilename(r.path)
    else:
      repo.markDownloadFailed(r.id)
      inc dlFailed
      dlLastError = r.error
      if r.id == openAfter:
        openAfter = 0
        v.status = "PDF download failed: " & r.error
    changed = true
  if changed:
    loadWindow()
    v.syncDetail(force = true)                   # the open inspector shows the new vault state
    # the next batch starts once the worker has ended; papers that already failed wait for the hourly retry
    discard SetTimer(v.hwnd, TimerDl, 2500, nil)
  refreshInfo()

# ---- new data --------------------------------------------------------------------------------------------

proc afterNewData(added: int) =
  if added <= 0: return
  let before = v.state.totalItems
  let wasScrolled = v.state.scrollOffset > 0
  reload()
  let delta = v.state.totalItems - before
  if wasScrolled and delta > 0:                 # newest first: keep the user's place instead of the row number
    v.state.selectedRow += delta
    v.state.scrollOffset += delta
    v.state.ensureVisible(v.heightDip)
    loadWindow()
  queueDownloads(1)
  refreshInfo()

proc rescoreIfStale() =
  ## Recency decays and the user may edit weights: scores are recomputed when the config changed or an hour passed.
  let cfgText = if fileExists(configPath()): readFile(configPath()) else: ""
  let sig = ScoreVersion & "|" & $hash(cfgText)
  let now = getTime().toUnix
  let last = try: parseBiggestInt(repo.getMeta("rescore_at")) except ValueError: 0'i64
  if sig != repo.getMeta("score_sig") or now - last > RescoreEverySec:
    discard repo.rescore(scoreCfg, now)
    repo.setMeta("score_sig", sig)
    repo.setMeta("rescore_at", $now)

# ---- own fetch -------------------------------------------------------------------------------------------

proc fetchMain(path: string) {.thread.} =
  {.cast(gcsafe).}:
    var rep: FetchReport
    try:
      let db = openRepo(path)
      db.initFeeds()
      rep = fetchAll(db, scoreCfg)
      db.close()
    except CatchableError as e:
      rep.failed = 1
      rep.firstError = e.msg.splitLines()[0]
    fetchDone.send(rep)
    discard PostMessageW(v.hwnd, UINT(WmFetched), 0, 0)

proc startFetch() =
  if fetchBusy.exchange(true): return
  sourceText = "built-in fetch running ..."
  refreshInfo()
  createThread(fetchThread, fetchMain, repoPath)

proc onFetched() =
  joinThread(fetchThread)
  fetchBusy.store(false)
  let rep = fetchDone.tryRecv().msg
  sourceText = if rep.failed > 0 and rep.firstError.len > 0: "built-in fetch · error: " & rep.firstError
               else: "built-in fetch · " & $rep.fetched & " feeds"
  afterNewData(rep.added)
  refreshInfo()

# ---- feeds and daemon -------------------------------------------------------------------------------------

proc feedsFile(): string = feedsFilePath(appDataDir())

proc syncFeeds(): bool =
  ## Picks up edits of feeds.txt; true if feeds were added.
  let path = feedsFile()
  let stamp = if fileExists(path): getLastModificationTime(path).toUnix else: 0'i64
  if stamp == feedsStamp: return false
  feedsStamp = stamp
  result = repo.syncFeedsFile(path) > 0
  if result: linkSetFeeds(feedEntries(repo))

proc onLinkEvents() =
  while true:
    let (ok, ev) = linkPoll()
    if not ok: break
    if ev.status.len > 0: sourceText = ev.status
    if ev.feedsChanged: discard repo.adoptDaemonFeeds(ev.feeds)
    if ev.modeChanged and ev.mode == fmBuiltin: startFetch()
    if ev.newData or (ev.modeChanged and ev.mode == fmDaemon):
      let (rows, last) = drainDaemonRows(appDataDir() / "feeds.db", daemonRowid)
      daemonRowid = last
      let added = repo.ingestDaemonRows(scoreCfg, rows)
      repo.setMeta("daemon_rowid", $daemonRowid)
      if ev.newData: linkAck(ev.upTo)           # only after the rows are committed
      afterNewData(added)
    refreshInfo()

# ---- window ----------------------------------------------------------------------------------------------

proc onAction(vp: Viewport, a: GridAction) =
  case a
  of gaQueryChanged: resetQuery()
  of gaCycleCategory:
    let cats = @[""] & repo.categories()
    var i = cats.find(vp.state.activeFilterCategory)
    i = (i + 1) mod cats.len                    # unknown (category vanished): find = -1 -> first entry
    vp.state.activeFilterCategory = cats[i]
    resetQuery()
  of gaOpenPdf:
    let k = vp.selectedPaper
    if k < 0: return
    let p = repo.loadDetail(vp.items[k].id)       # fresh: the grid rows are a snapshot
    let path = localPdf(p)
    if (path.len > 0) != p.isPdfDownloaded: loadWindow()   # the PDF column follows the disk
    if path.len > 0:
      shellRun(path, "")
      vp.status = "opened " & extractFilename(path)
    elif p.pdfUrl.len == 0:
      vp.status = "this paper has no PDF link"
    elif downloadsBusy():
      vp.status = "a download batch is running: press Enter again in a moment"
    else:
      # not in the vault (score below the threshold, or still queued): fetch it now, open it on arrival
      openAfter = p.id
      if startDownloads(@[DlJob(id: p.id, url: p.pdfUrl, dest: vaultPath(vaultDir, p))], int(vp.hwnd),
                        uint32(WmDownload), 0):
        inc dlTotal
        vp.status = "not in the vault yet: downloading ..."
      else:
        openAfter = 0
    vp.syncDetail(force = true)
  of gaReveal:
    let k = vp.selectedPaper
    if k < 0: return
    let p = repo.loadDetail(vp.items[k].id)
    let path = localPdf(p)
    if (path.len > 0) != p.isPdfDownloaded: loadWindow()
    let folder = parentDir(vaultPath(vaultDir, p))
    if path.len > 0:
      revealInExplorer(path)
      vp.status = "shown in Explorer"
    elif dirExists(folder):
      shellRun(folder, "")
      vp.status = "no PDF yet: opened the folder"
    elif dirExists(vaultDir):
      shellRun(vaultDir, "")
      vp.status = "no PDF yet: opened the vault"
    else:
      vp.status = "the vault folder does not exist yet (no PDF has been downloaded)"
    vp.syncDetail(force = true)
  else: discard                                  # gaToggleAbstract: the viewport loads the selected paper's detail

proc onMessage(msg: UINT, wParam: WPARAM, lParam: LPARAM): bool =
  case msg
  of UINT(WmLink): onLinkEvents()
  of UINT(WmFetched): onFetched()
  of UINT(WmDownload): onDownloads()
  of WM_TIMER:
    if wParam == TimerFetch:
      discard syncFeeds()
      repo.prune(cfg.keepDays, getTime().toUnix)
      rescoreIfStale()
      reload()
      if linkBuiltinActive(): startFetch()
      queueDownloads(MaxDlFailures)
    elif wParam == TimerDl:
      discard KillTimer(v.hwnd, TimerDl)
      queueDownloads(1)
    else: return false
  else: return false
  true

# ---- self test -------------------------------------------------------------------------------------------

proc pump(ms: int64) =
  var m: MSG
  let t0 = GetTickCount64()
  while GetTickCount64() - t0 < ms:
    while PeekMessageW(addr m, 0, 0, 0, PM_REMOVE) != 0:
      discard TranslateMessage(addr m)
      discard DispatchMessageW(addr m)
    Sleep(2)

proc saveShot(hwnd: HWND, path: string) =
  var r: RECT
  discard GetWindowRect(hwnd, addr r)
  let w = r.right - r.left
  let h = r.bottom - r.top
  let screen = GetDC(0)
  let mem = CreateCompatibleDC(screen)
  let bmp = CreateCompatibleBitmap(screen, w, h)
  discard SelectObject(mem, bmp)
  discard BitBlt(mem, 0, 0, w, h, screen, r.left, r.top, SRCCOPY or CAPTUREBLT)
  var bi: BITMAPINFOHEADER
  bi.biSize = DWORD(sizeof(bi)); bi.biWidth = w; bi.biHeight = h; bi.biPlanes = 1; bi.biBitCount = 24
  let stride = ((w * 3 + 3) div 4) * 4
  var pix = newString(stride * h)
  discard GetDIBits(mem, bmp, 0, UINT(h), addr pix[0], cast[ptr BITMAPINFO](addr bi), DIB_RGB_COLORS)
  var fh: BITMAPFILEHEADER
  fh.bfType = 0x4D42
  fh.bfOffBits = DWORD(sizeof(fh) + sizeof(bi))
  fh.bfSize = fh.bfOffBits + DWORD(pix.len)
  var f = open(path, fmWrite)
  discard f.writeBuffer(addr fh, sizeof(fh))
  discard f.writeBuffer(addr bi, sizeof(bi))
  discard f.writeBuffer(addr pix[0], pix.len)
  f.close()
  echo "screenshot: ", path

proc describe(label: string) =
  let k = v.selectedPaper
  echo label, ": total ", v.state.totalItems, ", window [", v.base, ", ", v.base + v.items.len, "), selected row ",
       v.state.selectedRow, " -> ", (if k >= 0: v.items[k].title else: "(not loaded)")

proc runSelfTest(shotPath: string) =
  repo = openRepo(":memory:")
  let now = getTime().toUnix
  let t0 = GetTickCount64()
  repo.execScript("BEGIN;")
  for p in sampleCorpus(800, now, scoreCfg):
    discard repo.upsertPaper("sample:" & $p.id, p, now)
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
  for c in "/fuzz": v.press(c)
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
  v.press('a'); pump(300)
  expect("a opens the inspector on the gist", v.state.inspectorOpen and not v.state.abstractFull and v.slideProgress == 1)
  expect("the inspector holds the selected paper's gist", v.detail.gistSummary.len == 3 and v.detail.abstractRaw.len > 0)
  expect("the grid made room (rows on screen shrank)", v.rowsOnScreen < 41 and v.state.selectedRow < v.state.scrollOffset + v.rowsOnScreen)
  if shotPath.len > 0: saveShot(v.hwnd, shotPath)
  v.press('j'); pump(50)
  expect("moving the selection loads the next paper", v.detail.id == v.items[v.selectedPaper].id)
  v.press('a'); pump(100)
  expect("a again shows the full abstract", v.state.abstractFull)
  if shotPath.len > 0: saveShot(v.hwnd, shotPath.changeFileExt("") & "_abstract.bmp")
  v.pressKey(gridmodel.VkEscape); pump(300)
  expect("Esc closes the drawer and the grid is full height again", not v.state.inspectorOpen and v.slideProgress == 0 and
         v.rowsOnScreen == 41)
  # ---- phase 4: Enter and v against a temporary vault ----
  let root = getTempDir() / "paperradar_p4_test"
  removeDir(root)
  vaultDir = root
  var tp = PaperItem(arxivId: "2699.00001", title: "Vault test paper", category: "cs.SE", publishedAt: now + 100,
                     abstractRaw: "One. Two. Three.")
  let tid = repo.upsertPaper("arxiv:2699.00001", tp, now).id
  tp.id = tid
  let file = vaultPath(root, tp)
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
  echo (if failures == 0: "inspector / Enter / v: all passed" else: $failures & " check(s) FAILED")
  if failures > 0: quit(1)


proc runDownloadTest(arxivId: string) =
  let root = getTempDir() / "paperradar_dl_test"
  removeDir(root)
  let p = PaperItem(arxivId: arxivId, title: "download test", category: "cs.SE", publishedAt: getTime().toUnix,
                    pdfUrl: "https://arxiv.org/pdf/" & arxivId)
  let dest = vaultPath(root, p)
  echo "target: ", dest
  discard startDownloads(@[DlJob(id: 1, url: p.pdfUrl, dest: dest)], 0, uint32(WM_APP + 9))
  var waited = 0
  while waited < 90_000:
    let (ok, r) = pollDownload()
    if ok:
      echo "ok: ", r.ok, ", error: '", r.error, "', size: ", (if fileExists(dest): getFileSize(dest) else: -1'i64)
      removeDir(root)
      return
    Sleep(200)
    waited += 200
  echo "timeout"

# ---- start -----------------------------------------------------------------------------------------------

proc main() =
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
  cfg = if selftest: defaultConfig() else: loadConfig()
  scoreCfg = scoreConfig(cfg)
  vaultDir = vaultRoot(cfg.vaultDir, getHomeDir())
  query.minScore = cfg.minScore
  try:
    v = newViewport(onAction)
  except GfxError as e:
    discard MessageBoxW(0, newWideCString("Direct2D is not available: " & e.msg), "PaperRadar", MB_ICONERROR)
    return
  v.onWindow = proc (vp: Viewport) = loadWindow()
  v.onMessage = onMessage
  v.loadDetail = proc (id: int64): PaperItem = repo.loadDetail(id)
  v.vaultNote = proc (p: PaperItem): string =
    if p.isPdfDownloaded: "in vault: " & p.localPdfPath
    elif p.pdfUrl.len > 0: "PDF not downloaded (Enter fetches it)"
    else: "no PDF link"
  if selftest:
    let s = args.find("--shot")
    runSelfTest(if s >= 0 and s + 1 < args.len: args[s + 1] else: "")
    return
  createDir(appDataDir())
  repoPath = dbPath()
  repo = openRepo(repoPath)
  repo.initFeeds()
  discard repo.syncFeedsFile(feedsFile())
  feedsStamp = getLastModificationTime(feedsFile()).toUnix
  daemonRowid = try: parseBiggestInt(repo.getMeta("daemon_rowid")) except ValueError: 0'i64
  repo.prune(cfg.keepDays, getTime().toUnix)
  rescoreIfStale()
  reload()
  v.show()
  discard SetTimer(v.hwnd, TimerFetch, UINT(cfg.intervalMin * 60_000), nil)
  startLink(LinkConfig(appId: DaemonAppId, workDir: appDataDir(), intervalMinutes: cfg.intervalMin, maxAgeDays: 0,
                       setting: (if cfg.feedDaemon == "never": dsNever else: dsAuto), feeds: feedEntries(repo),
                       hwnd: int(v.hwnd), msg: uint32(WmLink)))
  queueDownloads(MaxDlFailures)
  var m: MSG
  while GetMessageW(addr m, 0, 0, 0) > 0:
    discard TranslateMessage(addr m)
    discard DispatchMessageW(addr m)
  stopDownloads()
  stopLink()
  repo.close()

main()
