## Ingest thread: owns the SQLite connection and feedcore's fetcher. Per cycle it
##   fetch (feedcore, own threads) -> score (X,Y) -> write SQLite -> send new points to the UI -> PostMessageW.
## The UI thread only talks to it through two Channels and never does I/O itself.
## Where the articles come from is the business of `feedbackend`: with the feeddaemon running it fetches and writes them
## into matrix.db and this thread only reads (loadPoints, clustering) and acknowledges; without it the cycle above runs.
## Idle cost is zero: the thread sleeps in WaitForSingleObject until a command, a fetch result or the refresh timer.
import std/[tables, sets, times, uri, strutils, os]
import winim/lean
import feedcore/[fetcher, types, statestore]
import feedbackend, feedsdb
import ./[model, store, scoring, config, cluster, habits, daemonlink]

const
  WM_NEW_DATA_READY* = WM_APP + 1
  UserAgent = "EchoChamber/0.1"
  PruneAfterDays = 60

type WorkerArgs = object
  hwnd: int
  wake: int

var
  uiChan*: Channel[UiMsg]
  cmdChan: Channel[Cmd]
  wakeEvent: HANDLE
  thread: Thread[WorkerArgs]

uiChan.open()
cmdChan.open()

proc notifyWake(ctx: int) {.nimcall, gcsafe.} =
  discard SetEvent(cast[HANDLE](ctx))

proc hostOfUrl(url: string): string =
  try:
    result = parseUri(url).hostname.toLowerAscii()
    if result.startsWith("www."): result = result[4 .. ^1]
  except CatchableError: discard

proc cutUtf8(s: string, n: int): string =
  if s.len <= n: return s
  var cut = n
  while cut > 0 and (ord(s[cut]) and 0xC0) == 0x80: dec cut
  s[0 ..< cut] & "…"

proc toPoint(item: FeedItem, now: int64): Dot =
  let sc = scoreText(item.title, item.summary, item.body)
  let ts = item.publishedTime.toUnix
  Dot(id: articleId(item.link), title: item.title, url: item.link, domain: hostOfUrl(item.link),
        teaser: cutUtf8(item.summary, 300), publishedAt: (if ts > 0: min(ts, now) else: now),
        x: sc.x, y: sc.y)

proc toPoint(a: DbArticle, now: int64): Dot =
  ## An article pulled from an external daemon, scored here like one from the own fetch cycle.
  let sc = scoreText(a.title, a.summary, a.content)
  Dot(id: articleId(a.url), title: a.title, url: a.url, domain: hostOfUrl(a.url), teaser: cutUtf8(a.summary, 300),
      publishedAt: (if a.publishedAt > 0: min(a.publishedAt, now) else: now), x: sc.x, y: sc.y)

type FetchCtx = ref object
  ## What the builtin hooks and the status line share with the worker loop.
  ownFetching: bool                  # builtin mode: this thread runs the fetch cycle
  refreshWanted: bool
  urls: seq[string]
  names: Table[string, string]
  fetchStatus: string                # last result of the own fetch cycle (builtin mode)
  shownStatus: string
  backend: FeedBackend
  auto: AutoBackend                  # the same object, to reach the remote inbox

proc newBackend(c: FetchCtx, feeds: seq[FeedCfg], workDir: string, settings: Settings): FeedBackend =
  ## The own fetch cycle stays in workerBody; the hooks only switch it on and off and hand it the feed list.
  var hooks: BuiltinHooks
  hooks.begin = proc() =
    c.ownFetching = true
    c.refreshWanted = true
  hooks.stop = proc() = c.ownFetching = false
  hooks.applyFeeds = proc(list: seq[FeedEntry]) =
    c.urls.setLen(0)
    c.names.clear()
    for f in list:
      if f.enabled:
        c.urls.add f.url
        c.names[f.url] = if f.name.len > 0: f.name else: hostOfUrl(f.url)
  hooks.refresh = proc() = c.refreshWanted = true
  let remote = settings.daemonRemote and settings.daemonUrl.len > 0
  var cfg = AutoConfig(appId: AppName, workDir: workDir, intervalMinutes: settings.refreshMinutes,
                       maxAgeDays: settings.maxAgeDays,
                       setting: (if remote: dsRemote elif settings.useDaemon: dsAuto else: dsNever),
                       remoteUrl: settings.daemonUrl, remoteToken: settings.daemonToken,
                       remoteInsecure: settings.daemonInsecure, remoteCall: daemonlink.remoteCall)
  cfg.loadFeeds = proc(): seq[FeedEntry] =
    for f in feeds: result.add FeedEntry(url: f.url, name: f.name, enabled: f.enabled)
  cfg.saveFeeds = proc(list: seq[FeedEntry]) =
    var cs: seq[FeedCfg]
    for f in list: cs.add FeedCfg(url: f.url, name: f.name, enabled: f.enabled)
    saveFeeds(cs)
  c.auto = newAutoBackend(cfg, hooks)
  result = c.auto

proc workerBody(a: WorkerArgs) =
  let hwnd = cast[HWND](a.hwnd)
  let wake = cast[HANDLE](a.wake)
  proc post(m: sink UiMsg) =
    uiChan.send(m)
    discard PostMessageW(hwnd, WM_NEW_DATA_READY, 0, 0)

  var settings: Settings
  var feeds: seq[FeedCfg]
  var st: Store
  var states: Table[string, FeedState]
  try:
    settings = loadSettings()
    feeds = loadFeeds()
    st = openStore(dataFile("matrix.db"))
    states = loadFeedStates(dataFile("feedstate.json"))
  except CatchableError as e:
    post(UiMsg(kind: umStatus, text: "Start failed: " & e.msg))
    return

  let nowT = getTime().toUnix
  st.pruneOlderThan(nowT - PruneAfterDays * 86400)
  let windowSec = int64(settings.maxAgeDays) * 86400

  var lastClusters: seq[ClusterInfo]

  proc sendHabits() =
    let now = getTime().toUnix
    post(UiMsg(kind: umHabits, habits: computeHabits(st.loadReads(now - windowSec), st.loadPoints(now - windowSec),
                                                     lastClusters, settings.maxAgeDays)))

  proc sendClusters() =
    ## Re-clusters the whole window (deterministic, ~60 ms per 500 articles), persists and publishes it.
    let now = getTime().toUnix
    lastClusters = clusterDots(st.loadPoints(now - windowSec))
    st.saveClusters(lastClusters, now)
    post(UiMsg(kind: umClusters, clusters: lastClusters))
    sendHabits()

  post(UiMsg(kind: umPoints, replace: true, points: st.loadPoints(nowT - windowSec)))
  sendClusters()

  let c = FetchCtx(refreshWanted: true, names: initTable[string, string]())
  var policy = FetchPolicy(timeoutSec: 15, maxItemsPerFeed: 60, maxAgeSeconds: settings.maxAgeDays * 86400,
                           bypassSchedule: true, notFoundThreshold: 8, baseIntervalSec: settings.refreshMinutes * 60,
                           userAgent: UserAgent, maxWorkers: 6)
  var inFlight = false
  var nextRefresh = getTime()
  let interval = initDuration(minutes = settings.refreshMinutes)
  c.backend = newBackend(c, feeds, dataFile("x").parentDir, settings)

  proc postStatus(notice = "") =
    ## The status line always names the active way; a mode switch is announced in front of it, once.
    var text = c.backend.statusText()
    if c.backend.mode == fmBuiltin and c.fetchStatus.len > 0: text = c.fetchStatus & " · " & text
    if notice.len > 0: text = notice & " – " & text
    if text != c.shownStatus or notice.len > 0:
      c.shownStatus = text
      post(UiMsg(kind: umStatus, text: text))

  # runs after the first points are on screen: the daemon probe may block for a moment
  c.backend.start()
  postStatus(c.backend.takeNotice())

  while true:
    # --- commands from the UI
    var quit = false
    var habitsDirty = false
    while true:
      let r = cmdChan.tryRecv()
      if not r.dataAvailable: break
      case r.msg.kind
      of ckRefresh:
        c.backend.refreshNow()
        postStatus()
      of ckMarkRead:
        st.setRead(r.msg.id, r.msg.flag)
        if r.msg.flag:
          st.logRead(r.msg.id, getTime().toUnix)
          habitsDirty = true
      of ckBookmark: st.setBookmark(r.msg.id, r.msg.flag)
      of ckApplyFeeds:               # the settings window saved feeds.json: hand the list to the active way, fetch now
        var list: seq[FeedEntry]
        for f in loadFeeds(): list.add FeedEntry(url: f.url, name: f.name, enabled: f.enabled)
        c.backend.setFeeds(list)
        c.backend.refreshNow()
        postStatus()
      of ckApplyDaemon:              # the FeedDaemon tab changed the way of fetching: start the link anew
        settings = loadSettings()
        c.backend = newBackend(c, loadFeeds(), dataFile("x").parentDir, settings)
        c.backend.start()
        postStatus(c.backend.takeNotice())
      of ckQuit: quit = true
    if quit: break
    if habitsDirty: sendHabits()

    # --- finished fetch
    if inFlight:
      let (ready, results) = pollResults()
      if ready:
        inFlight = false
        let now = getTime().toUnix
        var fresh: seq[Dot]
        var ok, failed = 0
        var firstError = ""
        st.beginTx()
        for r in results:
          states[r.url] = r.newState
          if not r.ok:
            inc failed
            if firstError.len == 0: firstError = c.names.getOrDefault(r.url, r.url) & ": " & r.error
            continue
          inc ok
          for item in r.items:
            if item.link.len == 0 or item.title.len == 0: continue
            let p = toPoint(item, now)
            if st.insertArticle(p, item.body, now): fresh.add p
        st.commitTx()
        saveFeedStates(states, dataFile("feedstate.json"))
        c.fetchStatus = $ok & " feeds ok"
        if failed > 0: c.fetchStatus.add ", " & $failed & " failed (" & firstError & ")"
        c.fetchStatus.add ", " & $fresh.len & " new"
        if fresh.len > 0:
          post(UiMsg(kind: umPoints, replace: false, points: fresh))
          sendClusters()
        postStatus()
        nextRefresh = getTime() + interval

    # --- the feeddaemon: new articles are already in the DB, read them, then acknowledge exactly that far
    let polled = c.backend.pollForNew()
    if c.backend.mode == fmDaemon and c.auto.daemonBackend.isRemote:
      # external daemon: the articles come over HTTP (the daemon cannot write into this PC's matrix.db)
      if polled.newData:
        let now = getTime().toUnix
        var fresh: seq[Dot]
        st.beginTx()
        for a in c.auto.takeRemoteArticles():
          if a.url.len == 0 or a.title.len == 0: continue
          let p = toPoint(a, now)
          if st.insertArticle(p, a.content, now): fresh.add p
        st.commitTx()
        if fresh.len > 0:
          post(UiMsg(kind: umPoints, replace: false, points: fresh))
          sendClusters()
        c.backend.acknowledge(polled.upTo)
    elif polled.newData or (polled.modeChanged and c.backend.mode == fmDaemon):
      post(UiMsg(kind: umPoints, replace: true, points: st.loadPoints(getTime().toUnix - windowSec)))
      sendClusters()
      if polled.newData: c.backend.acknowledge(polled.upTo)
    postStatus(if polled.modeChanged: c.backend.takeNotice() else: "")

    # --- start a fetch cycle (builtin mode only)
    if c.ownFetching and not inFlight and (c.refreshWanted or getTime() >= nextRefresh):
      policy.bypassSchedule = c.refreshWanted
      policy.bypassDisabled = c.refreshWanted
      var seen = initHashSet[string]()
      for u in st.knownKeys(): seen.incl u
      if fetchAllAsync(c.urls, states, seen, policy, notifyWake, a.wake):
        inFlight = true
        c.refreshWanted = false
        c.fetchStatus = "Fetching " & $c.urls.len & " feeds…"
        postStatus()

    # --- sleep until something happens
    var waitMs = DWORD(c.backend.waitMs())
    if not inFlight and c.ownFetching:
      let left = (nextRefresh - getTime()).inMilliseconds
      waitMs = min(waitMs, DWORD(max(1000'i64, min(left, 3_600_000'i64))))
    let push = c.backend.wakeHandle()                 # the daemon's delivery event, 0 = polling only
    if push == 0:
      discard WaitForSingleObject(wake, waitMs)
    else:
      var hs = [wake, push]
      if WaitForMultipleObjects(2, addr hs[0], FALSE, waitMs) == WAIT_OBJECT_0 + 1: c.backend.pollSoon()

  st.close()

proc workerMain(a: WorkerArgs) {.thread.} =
  # feedcore's fetcher keeps its state in globals that only this thread touches
  {.cast(gcsafe).}:
    workerBody(a)

proc startWorker*(hwnd: HWND) =
  wakeEvent = CreateEventW(nil, FALSE, FALSE, nil)
  createThread(thread, workerMain, WorkerArgs(hwnd: cast[int](hwnd), wake: cast[int](wakeEvent)))

proc sendCmd*(c: Cmd) =
  cmdChan.send(c)
  discard SetEvent(wakeEvent)

proc pollUi*(): tuple[ok: bool, msg: UiMsg] =
  let r = uiChan.tryRecv()
  (r.dataAvailable, r.msg)

proc stopWorker*() =
  ## Does not join: an in-flight fetch may take seconds and process exit ends the thread anyway
  ## (SQLite transactions are atomic, the WAL is replayed on the next start).
  sendCmd(Cmd(kind: ckQuit))
