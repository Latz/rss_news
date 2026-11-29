## Ingest thread: owns the SQLite connection and feedcore's fetcher. Per cycle it
##   fetch (feedcore, own threads) -> score (X,Y) -> write SQLite -> send new points to the UI -> postUi(ueNewData).
## The UI thread only talks to it through two Channels and never does I/O itself.
## Where the articles come from is the business of `feedbackend`: with the feeddaemon running it fetches and writes them
## into matrix.db and this thread only reads (loadPoints, clustering) and acknowledges; without it the cycle above runs.
## Idle cost is zero: the thread sleeps in `workerSleep` until a command, a fetch result or the refresh timer.
import std/[tables, sets, times, uri, strutils]
import feedcore/[fetcher, types, statestore]
import feedbackend, feedsdb
import ./[model, store, scoring, config, cluster, habits, daemonlink, uitypes]
import platform

const
  UserAgent = "EchoChamber/0.1"
  PruneAfterDays = 60

var
  uiChan*: Channel[UiMsg]
  cmdChan: Channel[Cmd]
  thread: Thread[void]

uiChan.open()
cmdChan.open()

proc notifyWake(ctx: int) {.nimcall, gcsafe.} =
  discard ctx
  workerWake()

proc hostOfUrl(url: string): string =
  try:
    result = parseUri(url).hostname.toLowerAscii()
    if result.startsWith("www."): result = result[4 .. ^1]
  except CatchableError: discard

proc cutUtf8(text: string, n: int): string =
  if text.len <= n: return text
  var cut = n
  while cut > 0 and (ord(text[cut]) and 0xC0) == 0x80: dec cut
  text[0 ..< cut] & "…"

proc toPoint(item: FeedItem, now: int64): Dot =
  let scores = scoreText(item.title, item.summary, item.body)
  let timestamp = item.publishedTime.toUnix
  Dot(id: articleId(item.link), title: item.title, url: item.link, domain: hostOfUrl(item.link),
        teaser: cutUtf8(item.summary, 300), publishedAt: (if timestamp > 0: min(timestamp, now) else: now),
        x: scores.x, y: scores.y)

proc toPoint(article: DbArticle, now: int64): Dot =
  ## An article pulled from an external daemon, scored here like one from the own fetch cycle.
  let scores = scoreText(article.title, article.summary, article.content)
  Dot(id: articleId(article.url), title: article.title, url: article.url, domain: hostOfUrl(article.url), teaser: cutUtf8(article.summary, 300),
      publishedAt: (if article.publishedAt > 0: min(article.publishedAt, now) else: now), x: scores.x, y: scores.y)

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

proc newBackend(context: FetchCtx, feeds: seq[FeedCfg], workDir: string, settings: Settings): FeedBackend =
  ## The own fetch cycle stays in workerBody; the hooks only switch it on and off and hand it the feed list.
  var hooks: BuiltinHooks
  hooks.begin = proc() =
    context.ownFetching = true
    context.refreshWanted = true
  hooks.stop = proc() = context.ownFetching = false
  hooks.applyFeeds = proc(list: seq[FeedEntry]) =
    context.urls.setLen(0)
    context.names.clear()
    for feed in list:
      if feed.enabled:
        context.urls.add feed.url
        context.names[feed.url] = if feed.name.len > 0: feed.name else: hostOfUrl(feed.url)
  hooks.refresh = proc() = context.refreshWanted = true
  let remote = settings.daemonRemote and settings.daemonUrl.len > 0
  var cfg = AutoConfig(maxIntervalMinutes: 1440, appId: AppName, workDir: workDir, intervalMinutes: settings.refreshMinutes,
                       maxAgeDays: settings.maxAgeDays,
                       setting: (if remote: dsRemote elif settings.useDaemon: dsAuto else: dsNever),
                       remoteUrl: settings.daemonUrl, remoteToken: settings.daemonToken,
                       remoteInsecure: settings.daemonInsecure, remoteCall: daemonlink.remoteCall)
  cfg.loadFeeds = proc(): seq[FeedEntry] =
    for feed in feeds: result.add FeedEntry(url: feed.url, name: feed.name, enabled: feed.enabled)
  cfg.saveFeeds = proc(list: seq[FeedEntry]) =
    var feedCfgs: seq[FeedCfg]
    for feed in list: feedCfgs.add FeedCfg(url: feed.url, name: feed.name, enabled: feed.enabled)
    saveFeeds(feedCfgs)
  context.auto = newAutoBackend(cfg, hooks)
  result = context.auto

proc workerBody() =
  proc post(message: sink UiMsg) =
    uiChan.send(message)
    postUi(ueNewData)

  var settings: Settings
  var feeds: seq[FeedCfg]
  var store: Store
  var states: Table[string, FeedState]
  try:
    settings = loadSettings()
    feeds = loadFeeds()
    store = openStore(dataFile("matrix.db"))
    states = loadFeedStates(dataFile("feedstate.json"))
  except CatchableError as e:
    post(UiMsg(kind: umStatus, text: "Start failed: " & e.msg))
    return

  let nowT = getTime().toUnix
  store.pruneOlderThan(nowT - PruneAfterDays * 86400)
  let windowSec = int64(settings.maxAgeDays) * 86400

  var lastClusters: seq[ClusterInfo]

  proc sendHabits() =
    let now = getTime().toUnix
    post(UiMsg(kind: umHabits, habits: computeHabits(store.loadReads(now - windowSec), store.loadPoints(now - windowSec),
                                                     lastClusters, settings.maxAgeDays)))

  proc sendClusters() =
    ## Re-clusters the whole window (deterministic, ~60 ms per 500 articles), persists and publishes it.
    let now = getTime().toUnix
    lastClusters = clusterDots(store.loadPoints(now - windowSec))
    store.saveClusters(lastClusters, now)
    post(UiMsg(kind: umClusters, clusters: lastClusters))
    sendHabits()

  post(UiMsg(kind: umPoints, replace: true, points: store.loadPoints(nowT - windowSec)))
  sendClusters()

  let context = FetchCtx(refreshWanted: true, names: initTable[string, string]())
  var policy = FetchPolicy(timeoutSec: 15, maxItemsPerFeed: 60, maxAgeSeconds: settings.maxAgeDays * 86400,
                           bypassSchedule: true, notFoundThreshold: 8, baseIntervalSec: settings.refreshMinutes * 60,
                           userAgent: UserAgent, maxWorkers: 6)
  var inFlight = false
  var nextRefresh = getTime()
  let interval = initDuration(minutes = settings.refreshMinutes)
  context.backend = newBackend(context, feeds, dataFolder(), settings)

  proc postStatus(notice = "") =
    ## The status line always names the active way; a mode switch is announced in front of it, once.
    var text = context.backend.statusText()
    if context.backend.mode == fmBuiltin and context.fetchStatus.len > 0: text = context.fetchStatus & " · " & text
    if notice.len > 0: text = notice & " – " & text
    if text != context.shownStatus or notice.len > 0:
      context.shownStatus = text
      post(UiMsg(kind: umStatus, text: text))

  # runs after the first points are on screen: the daemon probe may block for a moment
  context.backend.start()
  postStatus(context.backend.takeNotice())

  while true:
    # --- commands from the UI
    var quit = false
    var habitsDirty = false
    while true:
      let received = cmdChan.tryRecv()
      if not received.dataAvailable: break
      case received.msg.kind
      of ckRefresh:
        context.backend.refreshNow()
        postStatus()
      of ckMarkRead:
        store.setRead(received.msg.id, received.msg.flag)
        if received.msg.flag:
          store.logRead(received.msg.id, getTime().toUnix)
          habitsDirty = true
      of ckBookmark: store.setBookmark(received.msg.id, received.msg.flag)
      of ckApplyFeeds:               # the settings window saved feeds.json: hand the list to the active way, fetch now
        var list: seq[FeedEntry]
        for feed in loadFeeds(): list.add FeedEntry(url: feed.url, name: feed.name, enabled: feed.enabled)
        context.backend.setFeeds(list)
        context.backend.refreshNow()
        postStatus()
      of ckApplyDaemon:              # the FeedDaemon tab changed the way of fetching: start the link anew
        settings = loadSettings()
        context.backend = newBackend(context, loadFeeds(), dataFolder(), settings)
        context.backend.start()
        postStatus(context.backend.takeNotice())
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
        store.beginTx()
        for received in results:
          states[received.url] = received.newState
          if not received.ok:
            inc failed
            if firstError.len == 0: firstError = context.names.getOrDefault(received.url, received.url) & ": " & received.error
            continue
          inc ok
          for item in received.items:
            if item.link.len == 0 or item.title.len == 0: continue
            let dot = toPoint(item, now)
            if store.insertArticle(dot, item.body, now): fresh.add dot
        store.commitTx()
        saveFeedStates(states, dataFile("feedstate.json"))
        context.fetchStatus = $ok & " feeds ok"
        if failed > 0: context.fetchStatus.add ", " & $failed & " failed (" & firstError & ")"
        context.fetchStatus.add ", " & $fresh.len & " new"
        if fresh.len > 0:
          post(UiMsg(kind: umPoints, replace: false, points: fresh))
          sendClusters()
        postStatus()
        nextRefresh = getTime() + interval

    # --- the feeddaemon: new articles are already in the DB, read them, then acknowledge exactly that far
    let polled = context.backend.pollForNew()
    if context.backend.mode == fmDaemon and inboxMode(context.auto):
      # articles delivered with the call: an external daemon (HTTP), or the Linux daemon, which has no database to share
      if polled.newData:
        let now = getTime().toUnix
        var fresh: seq[Dot]
        store.beginTx()
        for article in context.auto.takeRemoteArticles():
          if article.url.len == 0 or article.title.len == 0: continue
          let dot = toPoint(article, now)
          if store.insertArticle(dot, article.content, now): fresh.add dot
        store.commitTx()
        if fresh.len > 0:
          post(UiMsg(kind: umPoints, replace: false, points: fresh))
          sendClusters()
        context.backend.acknowledge(polled.upTo)
    elif polled.newData or (polled.modeChanged and context.backend.mode == fmDaemon):
      post(UiMsg(kind: umPoints, replace: true, points: store.loadPoints(getTime().toUnix - windowSec)))
      sendClusters()
      if polled.newData: context.backend.acknowledge(polled.upTo)
    postStatus(if polled.modeChanged: context.backend.takeNotice() else: "")

    # --- start a fetch cycle (builtin mode only)
    if context.ownFetching and not inFlight and (context.refreshWanted or getTime() >= nextRefresh):
      policy.bypassSchedule = context.refreshWanted
      policy.bypassDisabled = context.refreshWanted
      var seen = initHashSet[string]()
      for key in store.knownKeys(): seen.incl key
      if fetchAllAsync(context.urls, states, seen, policy, notifyWake, 0):
        inFlight = true
        context.refreshWanted = false
        context.fetchStatus = "Fetching " & $context.urls.len & " feeds…"
        postStatus()

    # --- sleep until something happens
    var waitMs = context.backend.waitMs()
    if not inFlight and context.ownFetching:
      let left = (nextRefresh - getTime()).inMilliseconds
      waitMs = min(waitMs, int(max(1000'i64, min(left, 3_600_000'i64))))
    if workerSleep(waitMs, backendPush(context.backend)): context.backend.pollSoon()   # a push from the daemon: ask right away

  store.close()

proc workerMain() {.thread.} =
  # feedcore's fetcher keeps its state in globals that only this thread touches
  {.cast(gcsafe).}:
    workerBody()

proc startWorker*() =
  workerInit()
  createThread(thread, workerMain)

proc sendCmd*(context: Cmd) =
  cmdChan.send(context)
  workerWake()

proc pollUi*(): tuple[ok: bool, msg: UiMsg] =
  let received = uiChan.tryRecv()
  (received.dataAvailable, received.msg)

proc stopWorker*() =
  ## Does not join: an in-flight fetch may take seconds and process exit ends the thread anyway
  ## (SQLite transactions are atomic, the WAL is replayed on the next start).
  sendCmd(Cmd(kind: ckQuit))
