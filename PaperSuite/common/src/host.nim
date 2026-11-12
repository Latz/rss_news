## What both programs do around the window: the database, the feed daemon link or the own fetch, PDF downloads,
## the watched topics, shell calls. State lives in this module (one window per process); the program reacts through
## a few hooks and hands the window messages it does not know to `handleMessage`.
##
## Order at startup: `initHost` (config) -> program creates its window and sets `hostWnd` -> `openHost` (database)
## -> program loads its first rows -> `startHost` (timers, daemon, downloads). `stopHost` at the end.
import std/[atomics, hashes, os, strutils, times]
when defined(windows):
  import winim/lean
  import winim/inc/shellapi
else:
  import std/osproc
import uipost
export uipost
import feedlink, feedbackend, feedadapter
import feedcore/feedrules
import config, ingest
import db/paper_repo
import engine/[downloader, scorer, vault]
import types, topics

const
  WmLink* = WM_APP + 2
  WmFetched* = WM_APP + 3
  WmDownload* = WM_APP + 4
  TimerFetch* = 2
  TimerDl = 3
  DlBatch = 20
  MaxDlFailures = 3
  RescoreEverySec = 3600
  ScoreVersion = "2"           ## bump when the scorer's formula or defaults change: forces a rescore

var
  cfg*: Config
  scoreCfg*: ScoreConfig
  repo*: Db                    ## the UI thread's connection; worker threads open their own
  hostWnd*: HWND
  vaultDir*: string
  watched*: seq[Topic]         ## the watched topics; the fetch thread only reads it
  sourceText*: string          ## where new papers come from (daemon status / built-in fetch)
  dlTotal*, dlDone*, dlFailed*: int
  dlLastError*: string
  german*: bool                ## messages in German (PaperDesk) instead of English (PaperRadar)
  dryShell*: bool              ## self test: shell commands are logged, not run
  shellLog*: seq[string]
  # hooks
  onNewData*: proc (added: int)   ## rows were added: reload the list (keep the user's place)
  onReload*: proc ()              ## periodic: recount and reload
  onDataChanged*: proc ()         ## row contents changed (a PDF arrived): reload the loaded rows
  onChanged*: proc ()             ## counters / source text changed: redraw the status
  onStatus*: proc (msg: string)   ## a one-line message for the user
  onAlert*: proc ()               ## Linux: new matches while the window is not in front (Windows flashes the taskbar)
  # private
  daemonRowid = 0'i64
  fetchBusy: Atomic[bool]
  fetchThread: Thread[tuple[path: string, onlyOpenAlex: bool]]
  fetchDone: Channel[FetchReport]
  feedsStamp = 0'i64
  unsentFeeds: seq[string]     ## new lines of feeds.txt the daemon may not hold yet: kept on, then handed over
  repoPath = ""
  openAfter = 0'i64            ## the paper whose PDF is fetched because it was asked for: opened on arrival
  watchBeforeFetch = 0

fetchDone.open()

template changed() =
  if onChanged != nil: onChanged()

proc tr(english, germanText: string): string = (if german: germanText else: english)

template say(msg: string) =
  if onStatus != nil: onStatus(msg)

proc initHost*(selftest: bool) =
  cfg = if selftest: defaultConfig() else: loadConfig()
  scoreCfg = scoreConfig(cfg)
  vaultDir = vaultRoot(cfg.vaultDir, getHomeDir())
  installFeedCheck(cfg.openAlexKey)            # the feed editors accept OpenAlex addresses

# ---- shell ----------------------------------------------------------------------------------------------------

proc shellRun*(file, params: string) =
  if dryShell:
    shellLog.add file & (if params.len > 0: " " & params else: "")
    return
  when defined(windows):
    if params.len > 0:
      discard ShellExecuteW(0, "open", file, params, nil, SW_SHOWNORMAL)
    else:
      discard ShellExecuteW(0, "open", file, nil, nil, SW_SHOWNORMAL)
  else:
    # the desktop's default application for the file, folder or URL (params: only for the file manager call below)
    try:
      let command = if file == "dbus-send": file else: "xdg-open"
      let args = if file == "dbus-send": params.split('\t') else: @[file]
      let process = startProcess(command, args = args, options = {poUsePath, poDaemon})
      process.close()
    except CatchableError: discard

when defined(windows):
  proc revealInExplorer*(path: string) = shellRun("explorer.exe", "/select,\"" & path & "\"")
else:
  proc revealInExplorer*(path: string) =
    ## The file selected in the file manager (org.freedesktop.FileManager1, Dolphin / Nautilus); in a self test logged
    ## as "reveal <path>".
    if dryShell:
      shellLog.add "reveal " & path
      return
    shellRun("dbus-send", ["--session", "--type=method_call", "--dest=org.freedesktop.FileManager1",
                           "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1.ShowItems",
                           "array:string:file://" & path, "string:"].join("\t"))

proc openUrl*(url: string) = shellRun(url, "")

proc flashIfAway() =
  ## The taskbar button flashes until the window is in front again (only when it is not in front now).
  when defined(windows):
    if GetForegroundWindow() == hostWnd: return
    var flashInfo = FLASHWINFO(cbSize: UINT(sizeof(FLASHWINFO)), hwnd: hostWnd, dwFlags: DWORD(FLASHW_TRAY or FLASHW_TIMERNOFG),
                        uCount: 0, dwTimeout: 0)
    discard FlashWindowEx(addr flashInfo)
  else:
    if onAlert != nil: onAlert()

# ---- the vault ------------------------------------------------------------------------------------------------

proc localPdf*(paper: PaperItem): string =
  ## The paper's PDF if the file is really there, else "". The database follows the disk: a file the user deleted
  ## makes the paper pending again, a file that is there (earlier run) is recorded.
  let path = if paper.localPdfPath.len > 0: paper.localPdfPath else: vaultPath(vaultDir, paper)
  if fileExists(path) and getFileSize(path) > 0:
    if not paper.isPdfDownloaded: repo.markDownloaded(paper.id, path)
    return path
  if paper.isPdfDownloaded: repo.clearDownloaded(paper.id)

proc queueDownloads*(maxFailures: int) =
  if not cfg.autoDownload or downloadsBusy(): return
  var jobs: seq[DlJob]
  for paper in repo.pendingDownloads(scoreCfg.vaultThreshold, maxFailures, DlBatch):
    jobs.add DlJob(id: paper.id, url: paper.pdfUrl, dest: vaultPath(vaultDir, paper))
  if startDownloads(jobs, int(hostWnd), uint32(WmDownload)):
    dlTotal += jobs.len
    changed()

proc onDownloads() =
  var any = false
  while true:
    let (ok, download) = pollDownload()
    if not ok: break
    if download.ok:
      repo.markDownloaded(download.id, download.path)
      inc dlDone
      if download.id == openAfter:                      # it was asked for
        openAfter = 0
        shellRun(download.path, "")
        say tr("opened ", "geöffnet: ") & extractFilename(download.path)
    else:
      repo.markDownloadFailed(download.id)
      inc dlFailed
      dlLastError = download.error
      if download.id == openAfter:
        openAfter = 0
        say tr("PDF download failed: ", "PDF-Download fehlgeschlagen: ") & download.error
    any = true
  if any:
    if onDataChanged != nil: onDataChanged()
    # the next batch starts once the worker has ended; papers that already failed wait for the hourly retry
    startTimer(hostWnd, TimerDl, 2500)
  changed()

proc openPdf*(paper: PaperItem): tuple[status: string, diskChanged: bool] =
  ## Opens the paper's PDF; fetches it first if it is not in the vault (it opens on arrival). `p` must be fresh
  ## (loadDetail), the list rows are a snapshot. `diskChanged`: the "PDF" flag of the paper changed.
  let path = localPdf(paper)
  result.diskChanged = (path.len > 0) != paper.isPdfDownloaded
  if path.len > 0:
    shellRun(path, "")
    result.status = tr("opened ", "geöffnet: ") & extractFilename(path)
  elif paper.pdfUrl.len == 0:
    result.status = tr("this paper has no PDF link", "dieses Paper hat keinen PDF-Link")
  elif downloadsBusy():
    result.status = tr("a download batch is running: try again in a moment", "gerade läuft ein Download-Stapel: gleich noch einmal versuchen")
  else:
    openAfter = paper.id
    if startDownloads(@[DlJob(id: paper.id, url: paper.pdfUrl, dest: vaultPath(vaultDir, paper))], int(hostWnd),
                      uint32(WmDownload), 0):
      inc dlTotal
      result.status = tr("not in the vault yet: downloading ...", "noch nicht im Vault: wird geladen ...")
    else:
      openAfter = 0

proc revealPdf*(paper: PaperItem): tuple[status: string, diskChanged: bool] =
  ## Shows the PDF in Explorer; without a PDF the paper's folder, or the vault.
  let path = localPdf(paper)
  result.diskChanged = (path.len > 0) != paper.isPdfDownloaded
  let folder = parentDir(vaultPath(vaultDir, paper))
  if path.len > 0:
    revealInExplorer(path)
    result.status = when defined(windows): tr("shown in Explorer", "im Explorer gezeigt")
                    else: tr("shown in the file manager", "im Dateimanager gezeigt")
  elif dirExists(folder):
    shellRun(folder, "")
    result.status = tr("no PDF yet: opened the folder", "noch kein PDF: Ordner geöffnet")
  elif dirExists(vaultDir):
    shellRun(vaultDir, "")
    result.status = tr("no PDF yet: opened the vault", "noch kein PDF: Vault geöffnet")
  else:
    result.status = tr("the vault folder does not exist yet (no PDF has been downloaded)", "der Vault-Ordner existiert noch nicht (noch kein PDF geladen)")

# ---- new data -------------------------------------------------------------------------------------------------

proc afterNewData(added: int, watchBefore = -1) =
  if added <= 0: return
  if onNewData != nil: onNewData(added)
  queueDownloads(1)
  changed()
  if watchBefore >= 0 and repo.watchNewTotal() > watchBefore: flashIfAway()   # new matches of a watched topic

proc rescoreIfStale*() =
  ## Recency decays and the user may edit weights: scores are recomputed when the config changed or an hour passed.
  let cfgText = if fileExists(configPath()): readFile(configPath()) else: ""
  let sig = ScoreVersion & "|" & $hash(cfgText)
  let now = getTime().toUnix
  let last = try: parseBiggestInt(repo.getMeta("rescore_at")) except ValueError: 0'i64
  if sig != repo.getMeta("score_sig") or now - last > RescoreEverySec:
    discard repo.rescore(scoreCfg, now)
    repo.setMeta("score_sig", sig)
    repo.setMeta("rescore_at", $now)

# ---- own fetch ------------------------------------------------------------------------------------------------

proc fetchMain(job: tuple[path: string, onlyOpenAlex: bool]) {.thread.} =
  {.cast(gcsafe).}:
    var rep: FetchReport
    try:
      let db = openRepo(job.path)
      db.initFeeds()
      rep = fetchAll(db, scoreCfg, watched, openAlexKey = cfg.openAlexKey, onlyOpenAlex = job.onlyOpenAlex,
                     stateFile = parentDir(job.path) / FeedStateFile)
      db.close()
    except CatchableError as e:
      rep.failed = 1
      rep.firstError = e.msg.splitLines()[0]
    fetchDone.send(rep)
    postToWindow(int(hostWnd), uint32(WmFetched))

proc startFetch*(onlyOpenAlex = false) =
  ## The own fetch. `onlyOpenAlex`: with the feed daemon running it fetches the RSS feeds, the OpenAlex ones stay ours.
  if fetchBusy.exchange(true): return
  watchBeforeFetch = repo.watchNewTotal()
  sourceText = "built-in fetch running ..."
  changed()
  createThread(fetchThread, fetchMain, (repoPath, onlyOpenAlex))

proc onFetched() =
  joinThread(fetchThread)
  fetchBusy.store(false)
  let rep = fetchDone.tryRecv().msg
  sourceText = if rep.failed > 0 and rep.firstError.len > 0: "built-in fetch · error: " & rep.firstError
               else: "built-in fetch · " & $rep.fetched & " feeds"
  afterNewData(rep.added, watchBeforeFetch)
  changed()

# ---- feeds and daemon -----------------------------------------------------------------------------------------

proc feedsFile(): string = feedsFilePath(appDataDir())

proc syncFeeds(): bool =
  ## Picks up edits of feeds.txt; true if feeds were added.
  let path = feedsFile()
  let stamp = if fileExists(path): getLastModificationTime(path).toUnix else: 0'i64
  if stamp == feedsStamp: return false
  feedsStamp = stamp
  let added = repo.syncFeedsFile(path)
  result = added.len > 0
  if result:
    unsentFeeds.add added
    linkSetFeeds(feedEntries(repo))

proc onLinkEvents() =
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    if event.status.len > 0: sourceText = event.status
    if event.feedsChanged:
      # the daemon's list wins, except for feeds added to feeds.txt it has not been told about (it only takes the
      # program's list when it holds none for it): they stay on and the daemon gets the full list
      discard repo.adoptDaemonFeeds(event.feeds, unsentFeeds)
      if unsentFeeds.len > 0:
        unsentFeeds.setLen(0)
        linkSetFeeds(feedEntries(repo))
    if event.modeChanged and event.mode == fmBuiltin: startFetch()
    if event.newData or (event.modeChanged and event.mode == fmDaemon):
      when defined(windows):                          # the Windows daemon delivers into its feeds.db
        let (rows, last) = drainDaemonRows(appDataDir() / "feeds.db", daemonRowid)
        daemonRowid = last
      else:                                           # the Linux daemon has none: the articles come with the event
        let rows = event.articles
      let watchBefore = repo.watchNewTotal()
      let added = repo.ingestDaemonRows(scoreCfg, rows, watched)
      repo.setMeta("daemon_rowid", $daemonRowid)
      if event.newData: linkAck(event.upTo)           # only after the rows are committed
      afterNewData(added, watchBefore)
    changed()

# ---- watched topics -------------------------------------------------------------------------------------------

proc hasTopic(name: string): bool =
  for topic in watched:
    if topic.name.toLowerAscii == name.toLowerAscii: return true

proc watchSearch*(text: string, activeTopic, category: string): string =
  ## The search text becomes a new topic, or another term of the topic `activeTopic` ("" = none, "*" = all
  ## watched). Returns the message for the user.
  let text = text.splitWhitespace.join(" ")
  if text.len == 0:
    return tr("type a search first, then watch it", "erst etwas suchen, dann beobachten")
  if activeTopic == "*":
    return tr("pick one topic to add a term to it, or clear the topic filter to create a new topic", "ein einzelnes Thema wählen, um einen Begriff zu ergänzen, oder den Themenfilter aufheben, um ein neues Thema anzulegen")
  if activeTopic.len > 0:
    if repo.addTermToTopic(activeTopic, text):
      watched = repo.listTopics
      var n = 0
      for topic in watched:
        if topic.name.toLowerAscii == activeTopic.toLowerAscii: n = repo.rematchTopic(topic)
      result = tr("added '" & text & "' to '" & activeTopic & "': " & $n & " papers match the topic (shown as seen)",
                  "'" & text & "' zu '" & activeTopic & "' hinzugefügt: " & $n & " Papers passen zum Thema (als gesehen)")
    else:
      result = tr("'" & activeTopic & "' already has the term '" & text & "'", "'" & activeTopic & "' hat den Begriff '" & text & "' schon")
  else:
    let topic = Topic(name: cleanTopicName(text), terms: @[text], category: category)
    if repo.addTopic(topic):
      watched = repo.listTopics
      let n = repo.rematchTopic(topic)
      result = tr("watching '" & topic.name & "': " & $n & " papers match so far (shown as seen), new ones get a dot",
                  "'" & topic.name & "' wird beobachtet: bisher " & $n & " Papers (als gesehen), neue bekommen einen Punkt")
    elif hasTopic(topic.name):
      result = tr("already watching '" & topic.name & "' (select it, then a new search adds a term)",
                  "'" & topic.name & "' wird schon beobachtet (Thema wählen, dann ergänzt eine neue Suche einen Begriff)")
    else:
      result = tr("at most " & $MaxTopics & " watched topics: stop one first", "höchstens " & $MaxTopics & " beobachtete Themen: erst eins beenden")

proc saveTopic*(topic: Topic, isNew: bool): tuple[ok: bool, msg: string] =
  ## A topic from the topic dialog: a new one, or new terms / category for the topic of that name. The terms are
  ## cleaned like typed text (`parseTerms`). `ok` false: nothing changed and `msg` says why; otherwise `msg` is the
  ## message for the status bar.
  var topic = Topic(name: cleanTopicName(topic.name), terms: parseTerms(topic.terms.join("\n")), category: topic.category.strip)
  if topic.name.len == 0: return (false, tr("the topic needs a name", "das Thema braucht einen Namen"))
  if topic.terms.len == 0: return (false, tr("enter at least one keyword", "mindestens ein Keyword eingeben"))
  if isNew:
    if hasTopic(topic.name):
      return (false, tr("'" & topic.name & "' is already watched: pick another name", "'" & topic.name & "' wird schon beobachtet: anderen Namen wählen"))
    if not repo.addTopic(topic):
      return (false, tr("at most " & $MaxTopics & " watched topics: stop one first", "höchstens " & $MaxTopics & " beobachtete Themen: erst eins beenden"))
    watched = repo.listTopics
    let n = repo.rematchTopic(topic)
    (true, tr("watching '" & topic.name & "': " & $n & " papers match so far (shown as seen), new ones get a dot",
              "'" & topic.name & "' wird beobachtet: bisher " & $n & " Papers (als gesehen), neue bekommen einen Punkt"))
  else:
    let n = repo.replaceTopic(topic)
    if n < 0: return (false, tr("'" & topic.name & "' is no longer watched", "'" & topic.name & "' wird nicht mehr beobachtet"))
    watched = repo.listTopics
    (true, tr("'" & topic.name & "' changed: " & $topic.terms.len & " keywords, " & $n & " papers match",
              "'" & topic.name & "' geändert: " & $topic.terms.len & " Keywords, " & $n & " Papers passen"))

proc feedRows*(): seq[FeedRow] =
  ## The program's feeds as rows of a feed editor.
  for feed in repo.listFeeds: result.add FeedRow(url: feed.url, name: feed.name, enabled: feed.enabled)

proc applyFeedRows*(rows: seq[FeedRow]): bool =
  ## The feed list of a feed editor becomes the program's list: database, feeds.txt, daemon, and a fetch for the new
  ## state. In a self test (`dryShell`) only the database changes. True if the list changed.
  result = repo.applyFeedList(rows)
  if not result or dryShell: return
  rewriteFeedsFile(feedsFilePath(appDataDir()), rows)
  linkSetFeeds(feedEntries(repo))
  if linkBuiltinActive(): startFetch()
  elif repo.listFeeds.hasOpenAlexFeeds: startFetch(onlyOpenAlex = true)

proc dropTopic*(name: string) =
  repo.removeTopic(name)
  watched = repo.listTopics

# ---- messages, start, stop ------------------------------------------------------------------------------------

proc handleMessage*(msg: UINT, wParam: WPARAM): bool =
  ## Link, fetch, download and timer messages; false for everything else.
  case msg
  of UINT(WmLink): onLinkEvents()
  of UINT(WmFetched): onFetched()
  of UINT(WmDownload): onDownloads()
  of WM_TIMER:
    if wParam == TimerFetch:
      discard syncFeeds()
      repo.prune(cfg.keepDays, getTime().toUnix)
      rescoreIfStale()
      if onReload != nil: onReload()
      if linkBuiltinActive(): startFetch()
      elif repo.listFeeds.hasOpenAlexFeeds: startFetch(onlyOpenAlex = true)     # asks only when 6 hours have passed
      queueDownloads(MaxDlFailures)
    elif wParam == TimerDl:
      stopTimer(hostWnd, TimerDl)
      queueDownloads(1)
    else: return false
  else: return false
  true

proc openHost*() =
  ## The database, the feed list, the topics; prunes and rescores.
  createDir(appDataDir())
  repoPath = dbPath()
  repo = openRepo(repoPath)
  repo.initFeeds()
  watched = repo.listTopics
  unsentFeeds = repo.syncFeedsFile(feedsFile())
  feedsStamp = getLastModificationTime(feedsFile()).toUnix
  daemonRowid = try: parseBiggestInt(repo.getMeta("daemon_rowid")) except ValueError: 0'i64
  repo.prune(cfg.keepDays, getTime().toUnix)
  rescoreIfStale()

proc startHost*() =
  ## Timers, daemon link, first downloads; needs `hostWnd` and the first rows on screen.
  startTimer(hostWnd, TimerFetch, cfg.intervalMin * 60_000)
  var link = LinkConfig(maxIntervalMinutes: 1440, appId: daemonAppId(), workDir: appDataDir(), intervalMinutes: cfg.intervalMin, maxAgeDays: 0,
                        setting: (if cfg.feedDaemon == "never": dsNever else: dsAuto), feeds: feedEntries(repo),
                        hwnd: int(hostWnd), msg: uint32(WmLink))
  when not defined(windows): link.notify = postToWindow    # no message queue to post to: the window's hook wakes it
  startLink(link)
  queueDownloads(MaxDlFailures)
  # The daemon only delivers what it has not delivered before: with an empty database (first start, deleted
  # database, feeds the daemon already marked as seen) one own fetch fills it. Duplicates merge by identity.
  if repo.countPapers(PageQuery()) == 0: startFetch()

proc stopHost*() =
  stopDownloads()
  stopLink()
  repo.close()
