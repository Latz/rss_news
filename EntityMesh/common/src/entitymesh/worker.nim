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
  workerWake()

proc hostOfUrl(url: string): string =
  try:
    result = parseUri(url).hostname.toLowerAscii()
    if result.startsWith("www."): result = result[4 .. ^1]
  except CatchableError: discard

proc cutUtf8(s: string, n: int): string =
  if s.len <= n: return s
  var cut = n
  while cut > 0 and (ord(s[cut]) and 0xC0) == 0x80: dec cut
  s[0 ..< cut]

# ---- feed items / daemon rows -> articles -----------------------------------------------------------------------------
proc toArticle(item: FeedItem, now: int64): NewArticle =
  let ts = item.publishedTime.toUnix
  NewArticle(id: articleId(item.link), title: item.title, teaser: cutUtf8(item.summary, 300),
             content: cutUtf8(item.body, 8000), url: item.link, domain: hostOfUrl(item.link), imageUrl: item.imageUrl,
             author: item.author, publishedAt: if ts > 0: min(ts, now) else: now)

proc toArticle(r: DbArticle): NewArticle =
  NewArticle(id: articleId(r.url), title: r.title, teaser: cutUtf8(r.summary, 300),
             content: cutUtf8(if r.content.len > 0: r.content else: r.summary, 8000), url: r.url,
             domain: hostOfUrl(r.url), publishedAt: if r.publishedAt > 0: r.publishedAt else: r.fetchedAt,
             imageUrl: r.imageUrl, author: r.author)

# ---- talking to the UI ------------------------------------------------------------------------------------------------
proc post(c: Ctx, m: sink UiMsg) =
  uiChan.send(m)
  postUi()

proc aiActive(c: Ctx): bool = c.ai.enabled and c.ai.apiKey.len > 0 and c.ai.model.len > 0

proc postStatus(c: Ctx, notice = "") =
  ## The status line always names the way the articles arrive; a mode switch is announced in front of it, once.
  var text = c.stats
  var way = c.backend.statusText()
  if c.backend.mode == fmBuiltin and c.fetchStatus.len > 0: way = c.fetchStatus & " · " & way
  if text.len > 0: text.add " · "
  text.add way
  if c.aiStatus.len > 0: text.add " · " & c.aiStatus
  if notice.len > 0: text = notice & " – " & text
  if text != c.shownStatus or notice.len > 0:
    c.shownStatus = text
    c.post(UiMsg(kind: umStatus, text: text))

proc postWatch(c: Ctx, force = false) =
  ## The watch list and its events, when something changed (asked for when a snapshot is built: no polling of its own).
  let events = c.st.watchEvents()
  let top = if events.len > 0: events[0].row else: 0'i64
  if not force and top == c.watchTop: return
  c.watchTop = top
  c.post(UiMsg(kind: umWatch, watched: c.st.watchedIds(), events: events, seenRow: c.st.watchSeen()))

proc publish(c: Ctx) =
  let t0 = epochTime()
  var snap = c.st.loadSnapshot(getTime().toUnix, c.maxNodes, c.minMentions, c.aiActive, c.withAuthors)
  let t1 = epochTime()
  snap.pending = c.st.hasUnprocessed(getTime().toUnix)
  let t2 = epochTime()
  let cl = detectClusters(snap.nodes.len, snap.edges, snap.adjStart, snap.adjEdge, snap.adjOther, snap.nodes)
  snap.cluster = cl.id
  snap.clusterKey = cl.key
  snap.clusterTop = cl.top
  snap.merges = mergeHints(snap.nodes, snap.adjStart, snap.adjOther, c.st.mergeDismissed())
  let t3 = epochTime()
  c.snap = snap
  if snap.articles == 0 and snap.totalEntities == 0:
    c.stats = "no articles analysed yet"
  else:
    c.stats = $snap.nodes.len & " of " & $snap.totalEntities & " entities · " & $snap.edges.len & " relations"
  c.post(UiMsg(kind: umSnapshot, snap: snap))
  c.postStatus()
  c.postWatch(c.watchTop < 0)
  c.publishPending = false
  c.lastPublish = epochTime()
  c.publishCost = c.lastPublish - t0
  if traceOn: stage("worker publish " & $snap.nodes.len & " nodes, " & $snap.edges.len & " edges: " &
                    formatFloat(c.publishCost * 1000, ffDecimal, 1) & " ms (load " &
                    formatFloat((t1 - t0) * 1000, ffDecimal, 1) & ", pending " & formatFloat((t2 - t1) * 1000, ffDecimal, 1) &
                    ", clusters + merge hints " & formatFloat((t3 - t2) * 1000, ffDecimal, 1) & ")")

proc publishSoon(c: Ctx) =
  ## A snapshot for progress only (a batch of a backlog, an AI verdict): skipped while the last one is younger than
  ## 5x what it cost to build (at least 2 s), so a big graph is not rebuilt back to back; `flushPublish` posts it later.
  if epochTime() - c.lastPublish < max(2.0, 5 * c.publishCost): c.publishPending = true
  else: c.publish()

proc flushPublish(c: Ctx) =
  if c.publishPending: c.publish()

# ---- the AI -----------------------------------------------------------------------------------------------------------
const
  AiTop = 150                  ## only the strongest nodes are judged: that is what gets named and looked at
  EntBatch = 30
  PairBatch = 25
  PairsTotal = 200             ## upper bound of judged pairs
  StaleSec = 3 * 86400         ## a verdict on an entity is renewed after this long (the news move on)
  AiSweepMentions = 3          ## entities below the top nodes are judged from this many mentions on ...
  AiSweepPerDay = 10           ## ... at most this many requests a day (~33k tokens in)

proc sweepToday(c: Ctx, now: int64): int =
  ## Requests of the sweep so far today (UTC day); the counter starts anew with each day.
  let day = now div 86400
  if c.sweepDay != day: (c.sweepDay = day; c.sweepN = 0)
  c.sweepN

proc tokens(n: int): string =
  if n < 1000: $n
  elif n < 1_000_000: formatFloat(n / 1000, ffDecimal, 1) & "k"
  else: formatFloat(n / 1_000_000, ffDecimal, 2) & "M"

proc aiLine(c: Ctx): string =
  ## "AI <model>: 48 rated, 6 hidden · 12 requests, 38.4k in / 5.1k out this session · 210k / 30.2k in total"
  let (n, hidden) = c.st.aiCounts()
  let total = c.st.aiUsage()
  result = "AI " & c.ai.model & ": " & $n & " rated" & (if hidden > 0: ", " & $hidden & " hidden" else: "")
  result.add " · " & $c.sessReq & " requests, " & tokens(c.sessIn) & " in / " & tokens(c.sessOut) & " out this session"
  if total.requests > 0: result.add " · " & tokens(total.inTok) & " / " & tokens(total.outTok) & " in total"

proc countUsage(c: Ctx) =
  let u = aiclient.lastUsage
  inc c.sessReq
  c.sessIn += u.inTok
  c.sessOut += u.outTok
  c.st.addAiUsage(1, u.inTok, u.outTok)

proc aiStep(c: Ctx, now: int64): bool =
  ## One request: a batch of unjudged entities of the snapshot, else a batch of its co-occurrence pairs. Returns
  ## whether it asked (then there may be more). Raises on a failed request; nothing is stored in that case.
  let nodes = c.snap.nodes
  let top = min(nodes.len, AiTop)
  let rated = c.st.ratedAt()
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
      var it = EntItem(id: nodes[i].id, name: nodes[i].name, kind: nodes[i].kind, mentions: int(nodes[i].mentions))
      for h in c.st.headlines(nodes[i].id, 3): it.headlines.add h.title
      items.add it
    c.aiStatus = "AI rating…"
    c.st.saveRatings(rateEntities(c.ai, items), now)
    c.countUsage()
    result = true
  elif c.sweepToday(now) < AiSweepPerDay and (let cand = c.st.unratedCandidates(AiSweepMentions, EntBatch); cand.len > 0):
    # beyond the strongest nodes: junk the extraction made with a few mentions only; capped per day to bound the cost
    var items: seq[EntItem]
    for e in cand:
      var it = EntItem(id: e.id, name: e.name, kind: e.kind, mentions: e.mentions)
      for h in c.st.headlines(e.id, 3): it.headlines.add h.title
      items.add it
    c.aiStatus = "AI rating…"
    c.st.saveRatings(rateEntities(c.ai, items), now)
    c.countUsage()
    inc c.sweepN
    result = true
  else:
    let done = c.st.ratedPairs()
    if done.len >= PairsTotal: return false
    var cand: seq[(float32, int)]
    for k, e in c.snap.edges:
      if e.kind != rkCo or int(e.a) >= top or int(e.b) >= top: continue
      let lo = min(nodes[e.a].id, nodes[e.b].id)
      let hi = max(nodes[e.a].id, nodes[e.b].id)
      if ((lo shl 32) or hi) notin done: cand.add (e.w, k)
    if cand.len == 0: return false
    cand.sort(proc(x, y: (float32, int)): int = cmp(y[0], x[0]))
    cand.setLen(min(cand.len, PairBatch))
    var items: seq[PairItem]
    var empty: seq[RelRating]
    for (_, k) in cand:
      let e = c.snap.edges[k]
      let swap = nodes[e.a].id > nodes[e.b].id
      let (a, b) = if swap: (nodes[e.b], nodes[e.a]) else: (nodes[e.a], nodes[e.b])
      let hl = c.st.pairHeadlines(a.id, b.id, 2)
      if hl.len == 0: empty.add RelRating(lo: a.id, hi: b.id, kind: rkCo)   # nothing to judge by: settled as it is
      else: items.add PairItem(lo: a.id, hi: b.id, nameLo: a.name, nameHi: b.name, headlines: hl)
    c.aiStatus = "AI rating…"
    if items.len > 0:
      empty.add ratePairs(c.ai, items)
      c.countUsage()
    c.st.saveRelRatings(empty, now)
    result = true
  c.aiStatus = c.aiLine()

# ---- the backend ------------------------------------------------------------------------------------------------------
proc newBackend(c: Ctx, feeds: seq[FeedCfg]): AutoBackend =
  ## The own fetch cycle stays in the loop below; the hooks only switch it on and off and hand it the feed list.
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
  var cfg = AutoConfig(appId: AppName, workDir: dataDir(), intervalMinutes: c.settings.refreshMinutes,
                       maxAgeDays: c.settings.maxAgeDays,
                       setting: (if c.settings.useDaemon: dsAuto else: dsNever))
  cfg.loadFeeds = proc(): seq[FeedEntry] =
    for f in loadFeeds(): result.add FeedEntry(url: f.url, name: f.name, enabled: f.enabled)   # fresh: the settings may have edited them
  cfg.saveFeeds = proc(list: seq[FeedEntry]) =
    var cs: seq[FeedCfg]
    for f in list: cs.add FeedCfg(url: f.url, name: f.name, enabled: f.enabled)
    saveFeeds(cs)
  result = newAutoBackend(cfg, hooks)

proc takeDaemonRows(c: Ctx, now: int64): int =
  ## Articles the daemon delivered into feeds.db since the last look.
  let (rows, last) = drainDaemonRows(dataFile("feeds.db"), c.lastRowid)
  var list: seq[NewArticle]
  for r in rows: list.add toArticle(r)
  result = c.st.addArticles(list, now)
  c.lastRowid = last

proc takeInbox(c: Ctx, now: int64): int =
  ## Articles that arrived with the daemon call itself (the Linux daemon has no feeds.db to share, a remote one neither).
  var list: seq[NewArticle]
  for r in c.auto.takeRemoteArticles(): list.add toArticle(r)
  result = c.st.addArticles(list, now)

proc finishFetch(c: Ctx, results: seq[FeedResult], now: int64): int =
  var ok, failed = 0
  var firstError = ""
  var list: seq[NewArticle]
  for r in results:
    c.states[r.url] = r.newState
    if not r.ok:
      inc failed
      if firstError.len == 0: firstError = c.names.getOrDefault(r.url, r.url) & ": " & r.error
      continue
    inc ok
    for item in r.items:
      if item.link.len > 0 and item.title.len > 0: list.add toArticle(item, now)
  result = c.st.addArticles(list, now)
  saveFeedStates(c.states, dataFile("feedstate.json"))
  c.fetchStatus = $ok & " feeds ok"
  if failed > 0: c.fetchStatus.add ", " & $failed & " failed (" & firstError & ")"
  c.fetchStatus.add ", " & $result & " new"

proc startFetch(c: Ctx) =
  c.policy.bypassSchedule = c.refreshWanted
  c.policy.bypassDisabled = c.refreshWanted
  var seen = initHashSet[string]()
  for u in c.st.knownUrls(): seen.incl u
  if fetchAllAsync(c.urls, c.states, seen, c.policy, notifyWake, 0):
    c.inFlight = true
    c.refreshWanted = false
    c.fetchStatus = "fetching " & $c.urls.len & " feeds…"
    c.postStatus()
  else:
    # nothing is due (the fetcher keeps its own per-feed schedule): look again at the next cycle, do not spin
    c.refreshWanted = false
    c.nextRefresh = getTime() + initDuration(minutes = c.settings.refreshMinutes)

proc fileStamp(path: string): string =
  ## Size and modification time of a database and its WAL: opening a database for reading touches only the -shm file,
  ## so this tells real writes from our own reads (which would otherwise make the folder watcher fire forever).
  for f in [path, path & "-wal"]:
    try: result.add $getFileSize(f) & "@" & $getLastModificationTime(f).toUnix & ";"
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

proc workerBody(a: WorkerArgs) =
  let c = Ctx(maxNodes: a.maxNodes, minMentions: a.minMentions, names: initTable[string, string](), matrixDirty: true,
               watchTop: -1, withAuthors: a.withAuthors)
  try:
    c.settings = loadSettings()
    c.ai = loadAi()
    c.states = loadFeedStates(dataFile("feedstate.json"))
    c.st = openStore(dbPath())
  except CatchableError as e:
    uiChan.send(UiMsg(kind: umStatus, text: "Cannot open the database: " & e.msg))
    postUi()
    return
  let feeds = loadFeeds()
  c.policy = FetchPolicy(timeoutSec: 15, maxItemsPerFeed: 60, maxAgeSeconds: c.settings.maxAgeDays * 86400,
                         bypassSchedule: true, notFoundThreshold: 8, baseIntervalSec: c.settings.refreshMinutes * 60,
                         userAgent: UserAgent, maxWorkers: 6)
  c.auto = newBackend(c, feeds)
  c.backend = c.auto

  # the stored graph first: the first picture must not wait for the daemon probe (which may block for a moment)
  c.publish()
  try:                                             # bylines of articles from before EntityMesh kept them
    discard c.st.backfillAuthors(dataFile("feeds.db"))
    while c.st.analyzeAuthors(getTime().toUnix) > 0: discard
  except CatchableError: discard
  c.backend.start()
  c.postStatus(c.backend.takeNotice())
  c.nextRefresh = getTime()

  let mx = matrixPath()
  if mx.len > 0: watchDir(mx.parentDir)            # the daemon's deliveries are found by its status poll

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
          c.backend.refreshNow()
          c.matrixDirty = true
          c.matrixForce = true
          dirty = true
        of ckLimit:
          c.maxNodes = r.msg.value
          dirty = true
        of ckMerge:
          try:
            if r.msg.ids.len == 2 and c.st.mergeEntities(r.msg.ids[0], r.msg.ids[1]): dirty = true
          except CatchableError as e: c.post(UiMsg(kind: umStatus, text: "Merging failed: " & e.msg))
        of ckMergeNo:
          try:
            if r.msg.ids.len == 2: c.st.dismissMerge(r.msg.ids[0], r.msg.ids[1])
          except CatchableError: discard
        of ckBlock:
          try:
            c.st.setBlocked(r.msg.entityId, r.msg.value != 0)
            dirty = true
          except CatchableError: discard
        of ckSetType:
          try:
            c.st.setType(r.msg.entityId, EntityType(clamp(r.msg.value, 0, ord(EntityType.high))))
            dirty = true
          except CatchableError: discard
        of ckAuthors:
          c.withAuthors = r.msg.value != 0
          dirty = true
        of ckWatch:
          try:
            c.st.setWatch(r.msg.entityId, r.msg.value != 0)
            c.postWatch(true)
          except CatchableError: discard
        of ckWatchSeen:
          try:
            c.st.setWatchSeen(c.watchTop)
            c.postWatch(true)
          except CatchableError: discard
        of ckAiReload:
          c.ai = loadAi()
          c.aiRetryAt = 0
          c.aiStatus = ""
          dirty = true
        of ckFeedsReload:                              # the settings window changed feeds.json
          var list: seq[FeedEntry]
          for f in loadFeeds(): list.add FeedEntry(url: f.url, name: f.name, enabled: f.enabled)
          c.backend.setFeeds(list)
          c.refreshWanted = true
        of ckDetail:
          try:
            let src = c.st.sourcesOf(r.msg.entityId)
            c.post(UiMsg(kind: umDetail, entityId: r.msg.entityId, headlines: c.st.headlines(r.msg.entityId, 100),
                         aliases: c.st.aliasesOf(r.msg.entityId), perDay: c.st.articlesPerDay(r.msg.entityId, now),
                         srcDomains: src.domains, srcCounts: src.counts, srcTotal: src.total))
          except CatchableError: discard
        of ckPath:
          try:
            var m = UiMsg(kind: umPath, pathIds: r.msg.ids)
            for k in 0 ..< max(0, r.msg.ids.len - 1):
              let (art, cnt) = c.st.hopArticle(r.msg.ids[k], r.msg.ids[k + 1])
              m.hops.add art
              m.hopCount.add int32(cnt)
            c.post(m)
          except CatchableError: discard
      if quit: break

      # --- a finished own fetch
      if c.inFlight:
        let (ready, results) = pollResults()
        if ready:
          c.inFlight = false
          discard c.finishFetch(results, now)
          c.nextRefresh = getTime() + initDuration(minutes = c.settings.refreshMinutes)
          c.postStatus()
      # --- the feeddaemon: new articles are in feeds.db; take them, then acknowledge exactly that far
      let polled = c.backend.pollForNew()
      if c.backend.mode == fmDaemon and inboxMode(c.auto):
        if polled.newData:
          discard c.takeInbox(now)
          c.backend.acknowledge(polled.upTo)
      elif polled.newData or (polled.modeChanged and c.backend.mode == fmDaemon):
        discard c.takeDaemonRows(now)
        if polled.newData: c.backend.acknowledge(polled.upTo)
      if c.matrixDirty:
        c.matrixDirty = false
        let stamp = fileStamp(mx)
        if stamp != c.mxStamp or c.matrixForce:
          c.matrixForce = false
          discard c.st.importFrom(mx, now)
          c.mxStamp = fileStamp(mx)
      c.postStatus(if polled.modeChanged: c.backend.takeNotice() else: "")
      # --- an own fetch cycle (builtin mode only)
      if c.ownFetching and not c.inFlight and (c.refreshWanted or getTime() >= c.nextRefresh): c.startFetch()

      # --- analysis
      if c.st.hasUnprocessed(now):
        c.shownStatus = ""
        c.post(UiMsg(kind: umStatus, text: if c.st.reanalysing: "Analysing all articles again (improved extraction)…"
                                           else: "Analysing new articles…"))
        var total = 0
        while true:
          let ta = epochTime()
          let done = c.st.analyze(now, if c.st.reanalysing: 2000 else: 250, 1)   # big batches: fewer commits
          if done == 0: break
          if traceOn: stage("worker analyze " & $done & " articles: " & formatFloat((epochTime() - ta) * 1000, ffDecimal, 1) & " ms")
          total += done
          if total mod 1000 < 250: c.publishSoon()       # first pictures while a big backlog is worked off
        while c.st.analyzeAuthors(now) > 0: discard      # the bylines of what was just analysed
        c.st.rebaseWatchIfDone(now)
        dirty = true
      if dirty:
        c.publish()
        dirty = false
      # --- the AI: one batch per turn, so commands and new articles are never held up for longer than one request
      c.aiMore = false
      if c.aiActive and now >= c.aiRetryAt:
        try:
          c.aiMore = c.aiStep(now)
          if c.aiMore: c.publishSoon()                       # the verdicts change the picture (at most every few seconds)
          else:
            c.flushPublish()
          if not c.aiMore and (c.aiStatus.len == 0 or c.aiStatus == "AI rating…"):
            c.aiStatus = c.aiLine()                          # idle: show the totals
            c.postStatus()
        except CatchableError as e:
          c.aiRetryAt = now + 300
          c.aiStatus = "AI error: " & e.msg & " (retry in 5 min)"
          c.postStatus()
      else:
        c.flushPublish()                                     # no AI work now: post what was held back
    except CatchableError as e:
      c.post(UiMsg(kind: umStatus, text: "Database error: " & e.msg))
      workerSettle(5000)                                 # busy / locked: try again soon

    # --- sleep until something happens
    var waitMs = c.backend.waitMs()
    if c.aiMore: waitMs = 200
    if c.ownFetching and not c.inFlight:
      waitMs = min(waitMs, int(max(1000'i64, min((c.nextRefresh - getTime()).inMilliseconds, 3_600_000'i64))))
    case workerSleep(waitMs, backendPush(c.backend))
    of wkPush: c.backend.pollSoon()                     # the daemon delivered: ask for the status right away
    of wkDir:
      c.matrixDirty = true
      workerSettle(1500)                                # let a burst of writes finish (a command ends the wait early)
    of wkOther: discard
  c.st.close()

proc workerMain(a: WorkerArgs) {.thread.} =
  # feedcore's fetcher keeps its state in globals that only this thread touches
  {.cast(gcsafe).}:
    workerBody(a)

proc startWorker*(withAuthors = false) =
  ## withAuthors: the first snapshot already holds the authors (the AUTHOR chip was on when the window was closed).
  workerInit()
  when defined(windows): createThread(imgThread, imageMain)
  createThread(thread, workerMain, WorkerArgs(
    maxNodes: max(10, envInt("ENTITYMESH_MAX_NODES", 5000)), minMentions: max(1, envInt("ENTITYMESH_MIN_MENTIONS", 2)),
    withAuthors: withAuthors))

proc sendCmd*(c: Cmd) =
  cmdChan.send(c)
  workerWake()

proc pollUi*(): tuple[ok: bool, msg: UiMsg] =
  let r = uiChan.tryRecv()
  (r.dataAvailable, r.msg)

proc stopWorker*() =
  ## Does not join: an analysis batch is one transaction and an in-flight fetch may take seconds; ending the
  ## process is safe (SQLite is atomic, the daemon keeps serving).
  sendCmd(Cmd(kind: ckQuit))
