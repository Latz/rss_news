## Worker thread: owns the SQLite connection and everything that may block.
##   articles   come from the feeddaemon when it runs (it fetches into feeds.db, this thread reads and acknowledges), from
##              the program's own feedcore fetch cycle when it does not (feedbackend.AutoBackend picks and switches),
##              and from EchoChamber's matrix.db as an extra read-only source
##   analysis   every new article once: entities and relations into the database
##   snapshots  the strongest entities with their decayed edges, posted to the UI
## Then it sleeps (platform.workerSleep) until a command, a fetch result, a change of the data folders or the next
## daemon poll is due. Nothing polls faster than the backend asks for.
import std/[os, strutils, times, tables, sets, uri, algorithm]
import feedcore/[fetcher, types, statestore]
import feedcore/http as fhttp
import feedbackend, feedadapter, feedsdb
import ./[model, store, config, aiclient, airate, clustering, hints]
import feedremote
import ./[uitypes, trace]
import entitymesh/platform            # per platform (Windows/src, Linux/src)

const UserAgent = "EntityMesh/0.1"

type
  WorkerArgs = object
    maxNodes, minMentions: int
    withAuthors: bool

  Ctx = ref object
    st: Store
    settings: Settings
    maxNodes, minMentions: int
    stats, shownStatus, fetchStatus: string
    auto: AutoBackend
    backend: FeedBackend             ## = auto
    ownFetching, refreshWanted, inFlight: bool
    urls: seq[string]
    names: Table[string, string]
    states: Table[string, FeedState]
    policy: FetchPolicy
    nextRefresh: Time
    lastRowid: int64                 ## feeds.db rows already taken over
    matrixDirty, matrixForce: bool
    mxStamp: string                  ## size + time of matrix.db(-wal) at the last import
    ai: AiCfg                        ## the LLM configuration (gear button); see aiActive
    snap: Snapshot                   ## the last snapshot posted: the AI judges its strongest nodes
    aiMore: bool                     ## the last AI step did work, so another may follow right away
    aiRetryAt: int64                 ## after a failed request: not before this time
    aiStatus: string
    sweepDay: int64                  ## the day (unix / 86400) sweepN counts for
    sweepN: int                      ## requests the AI sweep over weaker entities made that day
    sessIn, sessOut, sessReq: int    ## tokens / requests spent since the program started
    lastPublish: float               ## epochTime of the last snapshot and what it cost (seconds): see publishSoon
    publishCost: float
    publishPending: bool             ## a progress snapshot was skipped; the next quiet moment posts it
    watchTop: int64                  ## the newest watch event posted (-1: nothing posted yet)
    withAuthors: bool                ## the snapshot holds the people of the bylines (the AUTHOR chip is on)

var
  uiChan*: Channel[UiMsg]
  cmdChan: Channel[Cmd]
  thread: Thread[WorkerArgs]

uiChan.open()
cmdChan.open()

proc envInt(name: string, default: int): int =
  try: result = parseInt(getEnv(name, $default))
  except ValueError: result = default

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
  text[0 ..< cut]

# ---- feed items / daemon rows -> articles -----------------------------------------------------------------------------
proc toArticle(item: FeedItem, now: int64): NewArticle =
  let timestamp = item.publishedTime.toUnix
  NewArticle(id: articleId(item.link), title: item.title, teaser: cutUtf8(item.summary, 300),
             content: cutUtf8(item.body, 8000), url: item.link, domain: hostOfUrl(item.link), imageUrl: item.imageUrl,
             author: item.author, publishedAt: if timestamp > 0: min(timestamp, now) else: now)

proc toArticle(article: DbArticle): NewArticle =
  NewArticle(id: articleId(article.url), title: article.title, teaser: cutUtf8(article.summary, 300),
             content: cutUtf8(if article.content.len > 0: article.content else: article.summary, 8000), url: article.url,
             domain: hostOfUrl(article.url), publishedAt: if article.publishedAt > 0: article.publishedAt else: article.fetchedAt,
             imageUrl: article.imageUrl, author: article.author)

# ---- talking to the UI ------------------------------------------------------------------------------------------------
proc post(context: Ctx, message: sink UiMsg) =
  discard context
  uiChan.send(message)
  postUi()

proc aiActive(context: Ctx): bool = context.ai.enabled and context.ai.apiKey.len > 0 and context.ai.model.len > 0

proc postStatus(context: Ctx, notice = "") =
  ## The status line always names the way the articles arrive; a mode switch is announced in front of it, once.
  var text = context.stats
  var way = context.backend.statusText()
  if context.backend.mode == fmBuiltin and context.fetchStatus.len > 0: way = context.fetchStatus & " · " & way
  if text.len > 0: text.add " · "
  text.add way
  if context.aiStatus.len > 0: text.add " · " & context.aiStatus
  if notice.len > 0: text = notice & " – " & text
  if text != context.shownStatus or notice.len > 0:
    context.shownStatus = text
    context.post(UiMsg(kind: umStatus, text: text))

proc postWatch(context: Ctx, force = false) =
  ## The watch list and its events, when something changed (asked for when a snapshot is built: no polling of its own).
  let events = context.st.watchEvents()
  let top = if events.len > 0: events[0].row else: 0'i64
  if not force and top == context.watchTop: return
  context.watchTop = top
  context.post(UiMsg(kind: umWatch, watched: context.st.watchedIds(), events: events, seenRow: context.st.watchSeen()))

proc publish(context: Ctx) =
  let started = epochTime()
  var snap = context.st.loadSnapshot(getTime().toUnix, context.maxNodes, context.minMentions, context.aiActive, context.withAuthors)
  let afterLoad = epochTime()
  snap.pending = context.st.hasUnprocessed(getTime().toUnix)
  let afterLayout = epochTime()
  let clusters = detectClusters(snap.nodes.len, snap.edges, snap.adjStart, snap.adjEdge, snap.adjOther, snap.nodes)
  snap.cluster = clusters.id
  snap.clusterKey = clusters.key
  snap.clusterTop = clusters.top
  snap.merges = mergeHints(snap.nodes, snap.adjStart, snap.adjOther, context.st.mergeDismissed())
  let afterSend = epochTime()
  context.snap = snap
  if snap.articles == 0 and snap.totalEntities == 0:
    context.stats = "no articles analysed yet"
  else:
    context.stats = $snap.nodes.len & " of " & $snap.totalEntities & " entities · " & $snap.edges.len & " relations"
  context.post(UiMsg(kind: umSnapshot, snap: snap))
  context.postStatus()
  context.postWatch(context.watchTop < 0)
  context.publishPending = false
  context.lastPublish = epochTime()
  context.publishCost = context.lastPublish - started
  if traceOn: stage("worker publish " & $snap.nodes.len & " nodes, " & $snap.edges.len & " edges: " &
                    formatFloat(context.publishCost * 1000, ffDecimal, 1) & " ms (load " &
                    formatFloat((afterLoad - started) * 1000, ffDecimal, 1) & ", pending " & formatFloat((afterLayout - afterLoad) * 1000, ffDecimal, 1) &
                    ", clusters + merge hints " & formatFloat((afterSend - afterLayout) * 1000, ffDecimal, 1) & ")")

proc publishSoon(context: Ctx) =
  ## A snapshot for progress only (a batch of a backlog, an AI verdict): skipped while the last one is younger than
  ## 5x what it cost to build (at least 2 s), so a big graph is not rebuilt back to back; `flushPublish` posts it later.
  if epochTime() - context.lastPublish < max(2.0, 5 * context.publishCost): context.publishPending = true
  else: context.publish()

proc flushPublish(context: Ctx) =
  if context.publishPending: context.publish()

# ---- the AI -----------------------------------------------------------------------------------------------------------
const
  AiTop = 150                  ## only the strongest nodes are judged: that is what gets named and looked at
  EntBatch = 30
  PairBatch = 25
  PairsTotal = 200             ## upper bound of judged pairs
  StaleSec = 3 * 86400         ## a verdict on an entity is renewed after this long (the news move on)
  AiSweepMentions = 3          ## entities below the top nodes are judged from this many mentions on ...
  AiSweepPerDay = 10           ## ... at most this many requests a day (~33k tokens in)

proc sweepToday(context: Ctx, now: int64): int =
  ## Requests of the sweep so far today (UTC day); the counter starts anew with each day.
  let day = now div 86400
  if context.sweepDay != day: (context.sweepDay = day; context.sweepN = 0)
  context.sweepN

proc tokens(n: int): string =
  if n < 1000: $n
  elif n < 1_000_000: formatFloat(n / 1000, ffDecimal, 1) & "k"
  else: formatFloat(n / 1_000_000, ffDecimal, 2) & "M"

proc aiLine(context: Ctx): string =
  ## "AI <model>: 48 rated, 6 hidden · 12 requests, 38.4k in / 5.1k out this session · 210k / 30.2k in total"
  let (n, hidden) = context.st.aiCounts()
  let total = context.st.aiUsage()
  result = "AI " & context.ai.model & ": " & $n & " rated" & (if hidden > 0: ", " & $hidden & " hidden" else: "")
  result.add " · " & $context.sessReq & " requests, " & tokens(context.sessIn) & " in / " & tokens(context.sessOut) & " out this session"
  if total.requests > 0: result.add " · " & tokens(total.inTok) & " / " & tokens(total.outTok) & " in total"

proc countUsage(context: Ctx) =
  let usage = aiclient.lastUsage
  inc context.sessReq
  context.sessIn += usage.inTok
  context.sessOut += usage.outTok
  context.st.addAiUsage(1, usage.inTok, usage.outTok)

proc aiStep(context: Ctx, now: int64): bool =
  ## One request: a batch of unjudged entities of the snapshot, else a batch of its co-occurrence pairs. Returns
  ## whether it asked (then there may be more). Raises on a failed request; nothing is stored in that case.
  let nodes = context.snap.nodes
  let top = min(nodes.len, AiTop)
  let rated = context.st.ratedAt()
  var todo: seq[int]
  for i in 0 ..< top:
    if nodes[i].id notin rated and nodes[i].kind != etAuthor: todo.add i     # a byline needs no judgement
  if todo.len == 0:
    for i in 0 ..< top:
      if nodes[i].id in rated and rated[nodes[i].id] < now - StaleSec: todo.add i
  if todo.len > 0:
    todo.setLen(min(todo.len, EntBatch))
    var items: seq[EntItem]
    for i in todo:
      var item = EntItem(id: nodes[i].id, name: nodes[i].name, kind: nodes[i].kind, mentions: int(nodes[i].mentions))
      for h in context.st.headlines(nodes[i].id, 3): item.headlines.add h.title
      items.add item
    context.aiStatus = "AI rating…"
    context.st.saveRatings(rateEntities(context.ai, items), now)
    context.countUsage()
    result = true
  elif context.sweepToday(now) < AiSweepPerDay and (let cand = context.st.unratedCandidates(AiSweepMentions, EntBatch); cand.len > 0):
    # beyond the strongest nodes: junk the extraction made with a few mentions only; capped per day to bound the cost
    var items: seq[EntItem]
    for candidate in cand:
      var item = EntItem(id: candidate.id, name: candidate.name, kind: candidate.kind, mentions: candidate.mentions)
      for h in context.st.headlines(candidate.id, 3): item.headlines.add h.title
      items.add item
    context.aiStatus = "AI rating…"
    context.st.saveRatings(rateEntities(context.ai, items), now)
    context.countUsage()
    inc context.sweepN
    result = true
  else:
    let done = context.st.ratedPairs()
    if done.len >= PairsTotal: return false
    var cand: seq[(float32, int)]
    for k, candidate in context.snap.edges:
      if candidate.kind != rkCo or int(candidate.a) >= top or int(candidate.b) >= top: continue
      let lo = min(nodes[candidate.a].id, nodes[candidate.b].id)
      let hi = max(nodes[candidate.a].id, nodes[candidate.b].id)
      if ((lo shl 32) or hi) notin done: cand.add (candidate.w, k)
    if cand.len == 0: return false
    cand.sort(proc(x, y: (float32, int)): int = cmp(y[0], x[0]))
    cand.setLen(min(cand.len, PairBatch))
    var items: seq[PairItem]
    var empty: seq[RelRating]
    for (_, k) in cand:
      let candidate = context.snap.edges[k]
      let swap = nodes[candidate.a].id > nodes[candidate.b].id
      let (first, second) = if swap: (nodes[candidate.b], nodes[candidate.a]) else: (nodes[candidate.a], nodes[candidate.b])
      let headlines = context.st.pairHeadlines(first.id, second.id, 2)
      if headlines.len == 0: empty.add RelRating(lo: first.id, hi: second.id, kind: rkCo)   # nothing to judge by: settled as it is
      else: items.add PairItem(lo: first.id, hi: second.id, nameLo: first.name, nameHi: second.name, headlines: headlines)
    context.aiStatus = "AI rating…"
    if items.len > 0:
      empty.add ratePairs(context.ai, items)
      context.countUsage()
    context.st.saveRelRatings(empty, now)
    result = true
  context.aiStatus = context.aiLine()

# ---- the backend ------------------------------------------------------------------------------------------------------
proc newBackend(context: Ctx, feeds: seq[FeedCfg]): AutoBackend =
  ## The own fetch cycle stays in the loop below; the hooks only switch it on and off and hand it the feed list.
  discard feeds
  var hooks: BuiltinHooks
  hooks.begin = proc() =
    context.ownFetching = true
    context.refreshWanted = true
  hooks.stop = proc() = context.ownFetching = false
  hooks.applyFeeds = proc(list: seq[FeedEntry]) =
    context.urls.setLen(0)
    context.names.clear()
    for file in list:
      if file.enabled:
        context.urls.add file.url
        context.names[file.url] = if file.name.len > 0: file.name else: hostOfUrl(file.url)
  hooks.refresh = proc() = context.refreshWanted = true
  var cfg = AutoConfig(maxIntervalMinutes: 1440, appId: AppName, workDir: dataDir(), intervalMinutes: context.settings.refreshMinutes,
                       maxAgeDays: context.settings.maxAgeDays,
                       setting: (if context.settings.daemonRemote: dsRemote elif context.settings.useDaemon: dsAuto else: dsNever),
                       remoteUrl: context.settings.daemonUrl, remoteToken: context.settings.daemonToken,
                       remoteInsecure: context.settings.daemonInsecure, remoteCall: remoteCall)
  cfg.loadFeeds = proc(): seq[FeedEntry] =
    for file in loadFeeds(): result.add FeedEntry(url: file.url, name: file.name, enabled: file.enabled)   # fresh: the settings may have edited them
  cfg.saveFeeds = proc(list: seq[FeedEntry]) =
    var feedCfgs: seq[FeedCfg]
    for file in list: feedCfgs.add FeedCfg(url: file.url, name: file.name, enabled: file.enabled)
    saveFeeds(feedCfgs)
  result = newAutoBackend(cfg, hooks)

proc takeDaemonRows(context: Ctx, now: int64): int =
  ## Articles the daemon delivered into feeds.db since the last look.
  let (rows, last) = drainDaemonRows(dataFile("feeds.db"), context.lastRowid)
  var list: seq[NewArticle]
  for article in rows: list.add toArticle(article)
  result = context.st.addArticles(list, now)
  context.lastRowid = last

proc takeInbox(context: Ctx, now: int64): int =
  ## Articles that arrived with the daemon call itself (the Linux daemon has no feeds.db to share, a remote one neither).
  var list: seq[NewArticle]
  for article in context.auto.takeRemoteArticles(): list.add toArticle(article)
  result = context.st.addArticles(list, now)

proc finishFetch(context: Ctx, results: seq[FeedResult], now: int64): int =
  var ok, failed = 0
  var firstError = ""
  var list: seq[NewArticle]
  for r in results:
    context.states[r.url] = r.newState
    if not r.ok:
      inc failed
      if firstError.len == 0: firstError = context.names.getOrDefault(r.url, r.url) & ": " & r.error
      continue
    inc ok
    for item in r.items:
      if item.link.len > 0 and item.title.len > 0: list.add toArticle(item, now)
  result = context.st.addArticles(list, now)
  saveFeedStates(context.states, dataFile("feedstate.json"))
  context.fetchStatus = $ok & " feeds ok"
  if failed > 0: context.fetchStatus.add ", " & $failed & " failed (" & firstError & ")"
  context.fetchStatus.add ", " & $result & " new"

proc startFetch(context: Ctx) =
  context.policy.bypassSchedule = context.refreshWanted
  context.policy.bypassDisabled = context.refreshWanted
  var seen = initHashSet[string]()
  for url in context.st.knownUrls(): seen.incl url
  if fetchAllAsync(context.urls, context.states, seen, context.policy, notifyWake, 0):
    context.inFlight = true
    context.refreshWanted = false
    context.fetchStatus = "fetching " & $context.urls.len & " feeds…"
    context.postStatus()
  else:
    # nothing is due (the fetcher keeps its own per-feed schedule): look again at the next cycle, do not spin
    context.refreshWanted = false
    context.nextRefresh = getTime() + initDuration(minutes = context.settings.refreshMinutes)

proc fileStamp(path: string): string =
  ## Size and modification time of a database and its WAL: opening a database for reading touches only the -shm file,
  ## so this tells real writes from our own reads (which would otherwise make the folder watcher fire forever).
  for file in [path, path & "-wal"]:
    try: result.add $getFileSize(file) & "@" & $getLastModificationTime(file).toUnix & ";"
    except CatchableError: result.add "-;"

# ---- lead images: fetched on a thread of their own (the worker must not wait for a slow server) ---------------------
when defined(windows):
  var
    imgReq: Channel[string]
    imgThread: Thread[void]
  imgReq.open()

  proc imageMain() {.thread.} =
    {.cast(gcsafe).}:
      let dir = dataDir() / "imgcache"
      try:
        createDir(dir)
        for f in walkFiles(dir / "*"):                     # housekeeping: a month is long enough
          if getLastModificationTime(f) < getTime() - initDuration(days = 30): removeFile(f)
      except CatchableError: discard
      let session = fhttp.openSession(UserAgent)
      while true:
        let url = imgReq.recv()
        if url.len == 0: break
        let path = dir / articleId(url)
        var ok = false
        try:
          ok = fileExists(path) and getFileSize(path) > 0
          if not ok and (url.startsWith("http://") or url.startsWith("https://")):
            let r = fhttp.httpGet(session, url, 15_000)
            if r.statusCode == 200 and r.body.len > 200 and r.body.len <= 6_000_000:
              writeFile(path, r.body)
              ok = true
        except CatchableError: ok = false
        uiChan.send(UiMsg(kind: umImage, imageUrl: url, imagePath: if ok: path else: ""))
        postUi()

proc workerBody(args: WorkerArgs) =
  let context = Ctx(maxNodes: args.maxNodes, minMentions: args.minMentions, names: initTable[string, string](), matrixDirty: true,
               watchTop: -1, withAuthors: args.withAuthors)
  try:
    context.settings = loadSettings()
    context.ai = loadAi()
    context.states = loadFeedStates(dataFile("feedstate.json"))
    context.st = openStore(dbPath())
  except CatchableError as e:
    uiChan.send(UiMsg(kind: umStatus, text: "Cannot open the database: " & e.msg))
    postUi()
    return
  let feeds = loadFeeds()
  context.policy = FetchPolicy(timeoutSec: 15, maxItemsPerFeed: 60, maxAgeSeconds: context.settings.maxAgeDays * 86400,
                         bypassSchedule: true, notFoundThreshold: 8, baseIntervalSec: context.settings.refreshMinutes * 60,
                         userAgent: UserAgent, maxWorkers: 6)
  context.auto = newBackend(context, feeds)
  context.backend = context.auto

  # the stored graph first: the first picture must not wait for the daemon probe (which may block for a moment)
  context.publish()
  try:                                             # bylines of articles from before EntityMesh kept them
    discard context.st.backfillAuthors(dataFile("feeds.db"))
    while context.st.analyzeAuthors(getTime().toUnix) > 0: discard
  except CatchableError: discard
  context.backend.start()
  context.postStatus(context.backend.takeNotice())
  context.nextRefresh = getTime()

  let matrix = matrixPath()
  if matrix.len > 0: watchDir(matrix.parentDir)            # the daemon's deliveries are found by its status poll

  var quit = false
  var dirty = false
  while not quit:
    try:
      let now = getTime().toUnix
      # --- commands from the UI
      while true:
        let r = cmdChan.tryRecv()
        if not r.dataAvailable: break
        case r.msg.kind
        of ckImage:
          when defined(windows): imgReq.send(r.msg.url)
        of ckQuit:
          quit = true
          when defined(windows): imgReq.send("")
        of ckRefresh:
          context.backend.refreshNow()
          context.matrixDirty = true
          context.matrixForce = true
          dirty = true
        of ckLimit:
          context.maxNodes = r.msg.value
          dirty = true
        of ckMerge:
          try:
            if r.msg.ids.len == 2 and context.st.mergeEntities(r.msg.ids[0], r.msg.ids[1]): dirty = true
          except CatchableError as e: context.post(UiMsg(kind: umStatus, text: "Merging failed: " & e.msg))
        of ckMergeNo:
          try:
            if r.msg.ids.len == 2: context.st.dismissMerge(r.msg.ids[0], r.msg.ids[1])
          except CatchableError: discard
        of ckBlock:
          try:
            context.st.setBlocked(r.msg.entityId, r.msg.value != 0)
            dirty = true
          except CatchableError: discard
        of ckSetType:
          try:
            context.st.setType(r.msg.entityId, EntityType(clamp(r.msg.value, 0, ord(EntityType.high))))
            dirty = true
          except CatchableError: discard
        of ckAuthors:
          context.withAuthors = r.msg.value != 0
          dirty = true
        of ckWatch:
          try:
            context.st.setWatch(r.msg.entityId, r.msg.value != 0)
            context.postWatch(true)
          except CatchableError: discard
        of ckWatchSeen:
          try:
            context.st.setWatchSeen(context.watchTop)
            context.postWatch(true)
          except CatchableError: discard
        of ckAiReload:
          context.ai = loadAi()
          context.aiRetryAt = 0
          context.aiStatus = ""
          dirty = true
        of ckFeedsReload:                              # the settings window changed feeds.json
          var list: seq[FeedEntry]
          for file in loadFeeds(): list.add FeedEntry(url: file.url, name: file.name, enabled: file.enabled)
          context.backend.setFeeds(list)
          context.refreshWanted = true
        of ckDetail:
          try:
            let src = context.st.sourcesOf(r.msg.entityId)
            context.post(UiMsg(kind: umDetail, entityId: r.msg.entityId, headlines: context.st.headlines(r.msg.entityId, 100),
                         aliases: context.st.aliasesOf(r.msg.entityId), perDay: context.st.articlesPerDay(r.msg.entityId, now),
                         srcDomains: src.domains, srcCounts: src.counts, srcTotal: src.total))
          except CatchableError: discard
        of ckPath:
          try:
            var message = UiMsg(kind: umPath, pathIds: r.msg.ids)
            for k in 0 ..< max(0, r.msg.ids.len - 1):
              let (art, cnt) = context.st.hopArticle(r.msg.ids[k], r.msg.ids[k + 1])
              message.hops.add art
              message.hopCount.add int32(cnt)
            context.post(message)
          except CatchableError: discard
      if quit: break

      # --- a finished own fetch
      if context.inFlight:
        let (ready, results) = pollResults()
        if ready:
          context.inFlight = false
          discard context.finishFetch(results, now)
          context.nextRefresh = getTime() + initDuration(minutes = context.settings.refreshMinutes)
          context.postStatus()
      # --- the feeddaemon: new articles are in feeds.db; take them, then acknowledge exactly that far
      let polled = context.backend.pollForNew()
      if context.backend.mode == fmDaemon and inboxMode(context.auto):
        if polled.newData:
          discard context.takeInbox(now)
          context.backend.acknowledge(polled.upTo)
      elif polled.newData or (polled.modeChanged and context.backend.mode == fmDaemon):
        discard context.takeDaemonRows(now)
        if polled.newData: context.backend.acknowledge(polled.upTo)
      if context.matrixDirty:
        context.matrixDirty = false
        let stamp = fileStamp(matrix)
        if stamp != context.mxStamp or context.matrixForce:
          context.matrixForce = false
          discard context.st.importFrom(matrix, now)
          context.mxStamp = fileStamp(matrix)
      context.postStatus(if polled.modeChanged: context.backend.takeNotice() else: "")
      # --- an own fetch cycle (builtin mode only)
      if context.ownFetching and not context.inFlight and (context.refreshWanted or getTime() >= context.nextRefresh): context.startFetch()

      # --- analysis
      if context.st.hasUnprocessed(now):
        context.shownStatus = ""
        context.post(UiMsg(kind: umStatus, text: if context.st.reanalysing: "Analysing all articles again (improved extraction)…"
                                           else: "Analysing new articles…"))
        var total = 0
        while true:
          let startTime = epochTime()
          let done = context.st.analyze(now, if context.st.reanalysing: 2000 else: 250, 1)   # big batches: fewer commits
          if done == 0: break
          if traceOn: stage("worker analyze " & $done & " articles: " & formatFloat((epochTime() - startTime) * 1000, ffDecimal, 1) & " ms")
          total += done
          if total mod 1000 < 250: context.publishSoon()       # first pictures while a big backlog is worked off
        while context.st.analyzeAuthors(now) > 0: discard      # the bylines of what was just analysed
        context.st.rebaseWatchIfDone(now)
        dirty = true
      if dirty:
        context.publish()
        dirty = false
      # --- the AI: one batch per turn, so commands and new articles are never held up for longer than one request
      context.aiMore = false
      if context.aiActive and now >= context.aiRetryAt:
        try:
          context.aiMore = context.aiStep(now)
          if context.aiMore: context.publishSoon()                       # the verdicts change the picture (at most every few seconds)
          else:
            context.flushPublish()
          if not context.aiMore and (context.aiStatus.len == 0 or context.aiStatus == "AI rating…"):
            context.aiStatus = context.aiLine()                          # idle: show the totals
            context.postStatus()
        except CatchableError as e:
          context.aiRetryAt = now + 300
          context.aiStatus = "AI error: " & e.msg & " (retry in 5 min)"
          context.postStatus()
      else:
        context.flushPublish()                                     # no AI work now: post what was held back
    except CatchableError as e:
      context.post(UiMsg(kind: umStatus, text: "Database error: " & e.msg))
      workerSettle(5000)                                 # busy / locked: try again soon

    # --- sleep until something happens
    var waitMs = context.backend.waitMs()
    if context.aiMore: waitMs = 200
    if context.ownFetching and not context.inFlight:
      waitMs = min(waitMs, int(max(1000'i64, min((context.nextRefresh - getTime()).inMilliseconds, 3_600_000'i64))))
    case workerSleep(waitMs, backendPush(context.backend))
    of wkPush: context.backend.pollSoon()                     # the daemon delivered: ask for the status right away
    of wkDir:
      context.matrixDirty = true
      workerSettle(1500)                                # let a burst of writes finish (a command ends the wait early)
    of wkOther: discard
  context.st.close()

proc workerMain(args: WorkerArgs) {.thread.} =
  # feedcore's fetcher keeps its state in globals that only this thread touches
  {.cast(gcsafe).}:
    workerBody(args)

proc startWorker*(withAuthors = false) =
  ## withAuthors: the first snapshot already holds the authors (the AUTHOR chip was on when the window was closed).
  workerInit()
  when defined(windows): createThread(imgThread, imageMain)
  createThread(thread, workerMain, WorkerArgs(
    maxNodes: max(10, envInt("ENTITYMESH_MAX_NODES", 5000)), minMentions: max(1, envInt("ENTITYMESH_MIN_MENTIONS", 2)),
    withAuthors: withAuthors))

proc sendCmd*(context: Cmd) =
  cmdChan.send(context)
  workerWake()

proc pollUi*(): tuple[ok: bool, msg: UiMsg] =
  let r = uiChan.tryRecv()
  (r.dataAvailable, r.msg)

proc stopWorker*() =
  ## Does not join: an analysis batch is one transaction and an in-flight fetch may take seconds; ending the
  ## process is safe (SQLite is atomic, the daemon keeps serving).
  sendCmd(Cmd(kind: ckQuit))
