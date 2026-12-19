## The program's control logic, the same on every platform: loads config + state, wires the pipeline
##   timer -> feed fetch (threads) -> dedup/merge -> AI rating of NEW articles only (one batched request,
##   optional) -> window
## and answers the window's callbacks. Without an API key, or when the AI fails, the raw RSS data is
## shown as-is. The platform (Windows / Linux) supplies the window and a few OS actions through `AppOps`
## and calls `runApp`.

import std/[tables, sets, sequtils, times, os, strutils, json]
import feedlink, feedbackend, feedpair
from std/nativesockets import getHostname
from daemonclient import daemonCall, isOk
import ./[config, model, dedup, store, fetcher, trend, categories, localrank, daemonfeed, i18n, eventlog, platform, prepare, feedhealth]
import ./fetcher/imagefetch
import ./ai/[aiservice, aithread, embeddings, topics]
import ./ui/[boardview, dialogkit, themecolors]

type
  AppOps* = object
    ## What the controller needs from the platform.
    langDirs*: seq[string]                                  ## folders with extra *.po files (besides the data folder)
    createWindow*: proc (x, y, width, height: int, onTop: bool, opacityPct: int)   ## creates and shows the main window
    pumpFrame*: proc ()                                     ## draws one frame now (between blocking load steps)
    windowRect*: proc (): tuple[x, y, w, h: int]
    setAlwaysOnTop*: proc (enabled: bool)
    openFile*: proc (path: string)                          ## opens a text file in an editor
    showSettings*: proc (services: SettingsServices)
    closeWindow*: proc ()
    runLoop*: proc ()                                       ## the platform's event loop; returns when the program ends

var
  gOps: AppOps
  settings: Settings
  feedsCfg: FeedsConfig
  board: seq[Headline]               # newest first, capped (store.MaxStoredArticles)
  seen: Table[string, int64]
  feedStates: Table[string, FeedState]
  lastGoodItems: Table[string, seq[FeedItem]]
  aiKeysInFlight: seq[string]        # headlineKey of each article in the running AI batch
  aiKnownKeys: seq[string]           # ... and of the already-rated context articles sent with it
  aiFailed: bool
  embedKeys: seq[string]             # headlineKey of each article in the running embedding request
  clicks: seq[ClickEntry]            # reader's recent clicks, newest first
  signals: seq[SignalEntry]          # explicit feedback: saved / dismissed stories, newest first
  ratings: seq[RatingSample]         # the AI's past ratings (ratings.json), newest first: what predictBase learns from
  ratingModel: RatingModel           # trained from `ratings`, retrained only when they change
  tabs: seq[string]                  # category tabs: the reader's preferred ones, then the AI's (categories.nim)
  autoTabOrder: seq[string]          # the AI's part of `tabs`, remembered in categories.json
  topicHints: TopicHints             # topics learned from the reader's behaviour (topics.json)
  usageDay: UsageDay                 # today's API token consumption (usage.json)
  feedStatus: string                 # where the articles come from, as the feedlink thread reports it
  daemonRowid: int64                 # highest feeds.db rowid already merged into the board (daemon mode)
  daemonCaughtUp: bool               # feeds.db was read once since the link started (articles acknowledged earlier are not re-announced)
  daemonInfo: seq[FeedInfo]          # the daemon's per-feed state, for the debug report
  pendingMerge: seq[Headline]        # fetched articles (own fetch or daemon), merged into the board slice by slice
  mergeIndex: MergeIndex             # the board's keys and fingerprints for those slices (store.nim)
  mergeIndexValid: bool              # false once the board was re-sorted or cut
  mergeActive: bool                  # a ueMergeStep is on its way (slices, then the two finishing steps)
  viewStepDue: bool                  # the merged board is sorted and saved: the next ueMergeStep shows it
  settleSince: float                 # epochTime since when the finishing steps wait for more daemon deliveries (0 = not waiting)
  lastDaemonData: float              # epochTime of the local daemon's last "new data" event
  mergedCount: int                   # articles merged since the last finishStore
  prepWanted: bool                   # a read was asked for while another one ran
  prepEpoch, prepEpochRun: int       # bumped when the daemon changes: a read of the old one is dropped
  ackPending, ackRun, mergeAck: int64   # daemon position to acknowledge: asked for / belonging to the running read / waiting for the merge

const
  MergeSlice = 100     # articles per slice of the UI thread
  MergePauseMs = 25    # pause between two slices
  StartFrameGap = 0.05 # seconds between two placeholder frames while the start-up data is read
  SettleSec = 1.5      # the daemon delivers feed by feed: sort+save+view wait this long after its last delivery ...
  MaxSettleSec = 4.0   # ... but never longer than this, so new articles still show up while deliveries keep coming
  SettlePollMs = 200

proc refreshTabs() =
  ## Recomputes the tabs from the preferred categories and the AI's categories of the recent articles.
  let preferred = normalizeCategories(settings.ai.preferredCategories)
  let dismissed = dismissedKeys(signals)
  let updated = updateTabs(preferred, autoTabOrder, board, hidden = proc (headline: Headline): bool =
    headlineKey(headline) in dismissed or isExcluded(headline, settings.ai.excludedTerms))
  let order = automaticTabs(updated, preferred)
  if order != autoTabOrder:
    autoTabOrder = order
    saveTabs(autoTabOrder)
  if updated != tabs:
    tabs = updated
    setCategories(tabs)

proc refreshLocalRanking() =
  ## Unrated stories are ordered by what the reader reads / hides and by what the AI rated highly before.
  if recordRatings(ratings, board):
    ratingModel = trainRatingModel(ratings)
    try: saveRatings(ratings)
    except CatchableError: discard   # only a cache of what the board showed: rebuilt as the AI rates
  setLocalRanking(buildInterest(clicks, signals), ratingModel)

proc refreshUi() =
  let held = recomputeHeld   # tabs, ranking and board each recompute the view: once, at the end, is enough
  recomputeHeld = true
  refreshTabs()
  refreshLocalRanking()
  countMentions(board)   # fallback ranking signal for unrated stories
  recomputeHeld = held
  setBoard(board)

proc saveState() =
  saveSeen(seen)
  saveArticles(board)
  saveTrend(gBoard.trend)

proc aiStatus(): string =
  if not aiAvailable(settings.ai): tr("AI off – local ranking")
  elif aiFailed: tr("AI unreachable – local ranking")
  else:
    let used = usageText(usageDay)
    if used.len > 0: trf("AI active · {0}", used) else: tr("AI active")

proc startAi() =
  ## Sends all still-unrated articles as one batch (never articles already rated).
  if not aiAvailable(settings.ai):
    setStatus(aiStatus()); return
  if aiBusy(): return
  let pending = pendingForAi(board, settings.ai.maxBatch, settings.ai.maxAgeHours, excluded = settings.ai.excludedTerms)
  if pending.len == 0: return
  aiKeysInFlight = pending.mapIt(headlineKey(board[it]))
  let context = knownContext(board, pending, pending.mapIt(board[it]))
  aiKnownKeys = context.indices.mapIt(headlineKey(board[it]))
  let items = toAiItems(pending.mapIt(board[it]), snippetChars = settings.ai.snippetChars)
  if rateAsync(settings.ai, items, tabs, clickStats(clicks), context.items, topicHints, gBoard.wakeTarget, uint32(ord(ueAiDone)), promptTexts()):
    setStatus(trn("AI is rating {0} new story…", "AI is rating {0} new stories…", items.len))

proc startGrouping() =
  ## Once everything is rated: one request over all recent story titles, so the AI also folds reports
  ## that arrived in different batches.
  if not aiAvailable(settings.ai) or aiBusy(): return
  let candidates = groupCandidates(board, settings.ai.excludedTerms)
  if candidates.len < 2: return
  aiKeysInFlight = candidates.mapIt(headlineKey(board[it]))
  discard groupAsync(settings.ai, candidates.mapIt(board[it].title), gBoard.wakeTarget, uint32(ord(ueAiDone)))

proc startTopics() =
  ## Distils saved / opened / dismissed titles into the boost / suppress lists once enough new
  ## signals have piled up (and at most every few hours).
  if not aiAvailable(settings.ai) or not settings.ai.useClicks or topicsBusy() or not topicsDue(topicHints): return
  var positive = signalTitles(signals, skSave, MaxTitlesPerGroup)
  for click in clicks:
    if positive.len >= MaxTitlesPerGroup: break
    if click.title notin positive: positive.add(click.title)
  let negative = signalTitles(signals, skDismiss, MaxTitlesPerGroup)
  if positive.len == 0 and negative.len == 0: return
  discard topicsAsync(settings.ai, positive, negative, topicHints, gBoard.wakeTarget, uint32(ord(ueTopicsDone)), promptTexts())

proc onTopicsDone() =
  let (ready, outcome) = pollTopics()
  if not ready: return
  topicHints.updatedAt = getTime().toUnix()   # on failure too: the next attempt waits for the gap
  if outcome.ok:
    topicHints.boost = outcome.hints.boost
    topicHints.suppress = outcome.hints.suppress
    topicHints.pending = 0
    addUsage(usageDay, outcome.usage)
    saveUsage(usageDay)
  saveTopics(topicHints)
  setStatus(aiStatus())

proc adoptAiSettings(aiSettings: AiSettings) =
  ## The settings window's values become the live settings (preferred categories cleaned up).
  settings.ai = aiSettings
  settings.ai.preferredCategories = normalizeCategories(aiSettings.preferredCategories)
  settings.ai.excludedTerms = normalizeTerms(aiSettings.excludedTerms)
  settings.ai.avoidedCategories = @[]   # a category is either preferred or avoided
  for name in normalizeCategories(aiSettings.avoidedCategories):
    if not settings.ai.preferredCategories.anyIt(sameCategory(it, name)): settings.ai.avoidedCategories.add(name)
  saveSettings(settings)
  setViewOptions(settings.subRows, settings.heroMaxAgeHours, settings.ai.minScore,
                 settings.heroHoldHours, settings.heroBreakScore, settings.ai.preferredCategories, settings.ai.avoidedCategories,
                 settings.ai.excludedTerms, settings.heroAgePenaltyPct, settings.perCategory)
  refreshTabs()

proc startPipeline() =
  ## Optional embedding stage first (cluster near-same stories so only one of them reaches
  ## the ranking LLM), then the AI. A failed or disabled embedding stage just continues.
  if embeddingsEnabled(settings.ai) and not embedBusy():
    var unembedded: seq[int]
    for boardIndex, headline in board:
      if headline.emb.len == 0 and headline.clusterOf.len == 0 and unembedded.len < MaxEmbedBatch: unembedded.add(boardIndex)
    if unembedded.len > 0:
      embedKeys = unembedded.mapIt(headlineKey(board[it]))
      if embedAsync(settings.ai, unembedded.mapIt(embeddingText(board[it])), gBoard.wakeTarget, uint32(ord(ueEmbedDone))):
        setStatus(trn("Embeddings for {0} story…", "Embeddings for {0} stories…", unembedded.len))
        return
  startAi()

proc onEmbedDone() =
  let (ready, outcome) = pollEmbed()
  if not ready: return
  var keyToBoardIndex = initTable[string, int]()
  for boardIndex, headline in board: keyToBoardIndex[headlineKey(headline)] = boardIndex
  if outcome.ok:
    var embedded: seq[int]
    for slot, key in embedKeys:
      let boardIndex = keyToBoardIndex.getOrDefault(key, -1)
      if boardIndex >= 0 and slot < outcome.vectors.len:
        board[boardIndex].emb = outcome.vectors[slot]
        embedded.add(boardIndex)
    let merged = clusterByEmbedding(board, embedded, settings.ai.clusterThreshold)
    addUsage(usageDay, TokenUsage(), embedTokens = outcome.tokens)
    saveUsage(usageDay)
    saveArticles(board)
    refreshUi()
    setStatus(aiStatus() & (if merged > 0: " · " & trf("{0} grouped by embedding", merged) else: ""))
  else:
    setStatus(trf("Embeddings failed ({0}) – the AI groups on its own", outcome.error))
  embedKeys = @[]
  startAi()

proc onAiDone() =
  let (ready, outcome) = pollAi()
  if not ready: return
  # the board may have been re-sorted while the request ran: map by key
  var batchIndices: seq[int]
  var keyToBoardIndex = initTable[string, int]()
  for boardIndex, headline in board: keyToBoardIndex[headlineKey(headline)] = boardIndex
  for key in aiKeysInFlight:
    batchIndices.add(keyToBoardIndex.getOrDefault(key, -1))
  if outcome.grouping:
    aiKeysInFlight = @[]
    if outcome.ok:
      let folded = applyGroups(board, batchIndices, outcome.groups)
      if folded > 0: logEvent(trf("{0} grouped by AI", folded))
      addUsage(usageDay, outcome.usage)
      saveUsage(usageDay)
      saveArticles(board)
      refreshUi()
      setStatus(aiStatus())
      startAi()   # articles that arrived while the request ran
    else:
      setStatus(trf("AI error ({0}) – local ranking", outcome.error))
    return
  var knownBoardIndices: seq[int]
  for key in aiKnownKeys: knownBoardIndices.add(keyToBoardIndex.getOrDefault(key, -1))
  applyRatings(board, batchIndices, outcome, knownBoardIndices)
  let grouped = clusterSimilarTitles(board)   # what the AI left apart
  if grouped > 0: logEvent(trf("{0} grouped by title", grouped))
  if outcome.ok:
    addUsage(usageDay, outcome.usage)
    saveUsage(usageDay)
  aiFailed = not outcome.ok
  aiKeysInFlight = @[]
  aiKnownKeys = @[]
  saveArticles(board)
  refreshUi()
  setStatus(if outcome.ok: aiStatus() else: trf("AI error ({0}) – local ranking", outcome.error))
  if outcome.ok:
    startAi() # more than maxBatch pending: next chunk
    if not aiBusy(): startGrouping()

proc wakeFetch(context: int) {.nimcall, gcsafe.} =
  ## Called on the fetch thread when its results are in.
  wakeUi(context, uint32(ord(ueFetchDone)))

proc doRefresh(manual = false) =
  ## Own fetching (feedcore) only while feedlink says the builtin way is active; with the daemon a manual
  ## refresh is passed on to it and the articles arrive through onFeedLink.
  if not linkBuiltinActive():
    if manual: linkRefresh()
    return
  var feedIntervalSec: Table[string, int]
  for feed in feedsCfg.feeds:
    if feed.refreshMinutes > 0: feedIntervalSec[feed.url] = feed.refreshMinutes * 60   # own interval of a feed
  let urls = enabledUrls(feedsCfg)
  let policy = FetchPolicy(
    timeoutSec: settings.feedTimeoutSec, maxItemsPerFeed: settings.maxItemsPerFeed, maxAgeSeconds: 0,
    bypassSchedule: manual, bypassDisabled: manual, notFoundThreshold: 8,
    baseIntervalSec: settings.refreshMinutes * 60, feedIntervalSec: feedIntervalSec,
    userAgent: settings.userAgent, proxy: settings.proxy, maxWorkers: settings.parallelRequests)
  let seenKeys = toHashSet(toSeq(seen.keys))
  let states = withoutConditionalForUncached(feedStates, urls, lastGoodItems)
  discard fetchAllAsync(urls, states, seenKeys, policy, wakeFetch, gBoard.wakeTarget)

proc finishStore(count: int) =
  ## First step after a merge into the board: order, cut, cluster, save.
  let started = epochTime()
  board = newestFirst(board)
  if board.len > MaxStoredArticles: board.setLen(MaxStoredArticles)
  mergeIndexValid = false   # positions changed
  logEvent(trf("Fetched {0} articles", count))
  let grouped = clusterSimilarTitles(board)   # reworded reports of one event become one story, before any AI tokens are spent
  if grouped > 0: logEvent(trf("{0} grouped by title", grouped))
  let clustered = epochTime()
  gBoard.lastUpdate = getTime()
  saveState()
  logEvent("timing ms: sort+cluster " & $int((clustered - started) * 1000) & ", save " & $int((epochTime() - clustered) * 1000))

proc finishView() =
  ## Second step: show the board and hand the new articles to the AI.
  let started = epochTime()
  refreshUi()
  setStatus(aiStatus())
  startPipeline()
  logEvent("timing ms: view+pipeline " & $int((epochTime() - started) * 1000))

proc queueMerge(headlines: seq[Headline]) =
  ## Hands articles to the sliced merge (onMergeStep); the two finishing steps follow once the queue is empty.
  ## With no articles only the finishing steps run (a refresh that brought nothing new still saves and re-ranks).
  pendingMerge.add headlines
  if not mergeActive:
    mergeActive = true
    wakeLater(gBoard.wakeTarget, uint32(ord(ueMergeStep)), 1)

proc takeFetched(fetched: seq[Headline], ranks: bool) =
  ## Freshly fetched articles (own fetch or external daemon) into the board, in slices like the daemon's DB rows.
  # The board keeps only MaxStoredArticles anyway: judging and fingerprinting thousands of older rows
  # would freeze the UI thread for nothing. The margin covers duplicates and junk.
  var candidates = fetched
  if not ranks and candidates.len > MaxStoredArticles * 2:
    candidates = newestFirst(candidates)
    candidates.setLen(MaxStoredArticles * 2)
  if ranks: updateFeedRanks(board, fetched)   # known articles: their place in editorially sorted feeds (new ones bring theirs)
  queueMerge(candidates)

proc startDaemonRead() =
  ## Reads feeds.db on a worker thread (prepare.nim); onDaemonRead takes the result. One read at a time: a request
  ## that arrives meanwhile is served by the next read, which starts from the then current position.
  if prepBusy():
    prepWanted = true
    return
  prepWanted = false
  ackRun = ackPending; ackPending = 0
  prepEpochRun = prepEpoch
  if not prepareDaemonAsync(daemonRowid, daemonDbPath(), MaxStoredArticles * 2, gBoard.wakeTarget, uint32(ord(ueDaemonRead))):
    prepWanted = true

proc acknowledgeDaemon() =
  if mergeAck > 0:
    linkAck(mergeAck)   # the articles are on the board and saved: acknowledge exactly that far
    mergeAck = 0
  linkRequestInfo()

proc onDaemonRead() =
  let (ready, outcome) = pollPrepared()
  if not ready: return
  if prepEpochRun == prepEpoch and outcome.ok:    # a read of a daemon that has been switched away from is dropped
    daemonRowid = outcome.lastRowid
    mergeAck = max(mergeAck, ackRun)
    if outcome.headlines.len > 0:
      queueMerge(outcome.headlines)
    elif not mergeActive:
      acknowledgeDaemon()
  if prepWanted: startDaemonRead()

proc onMergeStep() =
  ## One slice of the fetched articles into the board, then sort+save, then the view: the pause before each next
  ## step lets the window handle its input.
  if not mergeActive: return
  if viewStepDue:
    viewStepDue = false
    finishView()
    if pendingMerge.len > 0:   # arrived meanwhile: merged in the next run, which also acknowledges (mergeAck covers them)
      wakeLater(gBoard.wakeTarget, uint32(ord(ueMergeStep)), MergePauseMs)
    else:
      mergeActive = false
      if not linkBuiltinActive(): acknowledgeDaemon()
    return
  let count = min(MergeSlice, pendingMerge.len)
  if count > 0:
    if not mergeIndexValid or not mergeIndex.covers(board):
      mergeIndex = initMergeIndex(board)
      mergeIndexValid = true
    discard mergeNew(board, mergeIndex, pendingMerge[0 ..< count], seen, feedsCfg, minTeaserChars = settings.minTeaserChars)
    pendingMerge.delete(0 ..< count)
    mergedCount += count
  if pendingMerge.len > 0:
    wakeLater(gBoard.wakeTarget, uint32(ord(ueMergeStep)), MergePauseMs)
    return
  # One finishing pass for a burst of daemon deliveries instead of one per feed.
  let moreComing = prepBusy() or prepWanted or epochTime() - lastDaemonData < SettleSec
  if moreComing and not linkBuiltinActive():
    if settleSince == 0: settleSince = epochTime()
    if epochTime() - settleSince < MaxSettleSec:
      wakeLater(gBoard.wakeTarget, uint32(ord(ueMergeStep)), SettlePollMs)   # new rows are queued meanwhile and merged first
      return
  settleSince = 0
  let merged = mergedCount
  mergedCount = 0
  finishStore(merged)
  viewStepDue = true
  wakeLater(gBoard.wakeTarget, uint32(ord(ueMergeStep)), MergePauseMs)

var feedStateBase, feedHealthNote: string   # the feed source text and, appended to it, the feeds that look broken

proc publishFeedState(text: string) =
  feedStateBase = text
  setFeedState(text & feedHealthNote)

proc feedHealthRows(): seq[FeedHealth] =
  if not linkBuiltinActive() and daemonInfo.len > 0:   # the daemon reports errors and its own disabling, no last success
    for info in daemonInfo:
      let ours = feedsCfg.feeds.filterIt(it.url == info.url)
      result.add(FeedHealth(name: if info.name.len > 0: info.name else: info.url, enabled: ours.len == 0 or ours[0].enabled,
                            disabled: info.hasState and info.disabled, errors: info.consecutiveErrors))
  else:
    for feed in feedsCfg.feeds:
      let state = feedStates.getOrDefault(feed.url)
      result.add(FeedHealth(name: if feed.name.len > 0: feed.name else: feed.url, enabled: feed.enabled,
                            disabled: state.disabled, errors: state.consecutiveErrorCount, lastSuccess: state.lastSuccessAt))

proc daemonIntervals(): Table[string, int] =
  ## Seconds between the daemon's checks per feed, for the settings window ("" in builtin mode: nothing to show).
  linkRequestInfo()   # fresher for the next time
  if linkBuiltinActive(): return
  for info in daemonInfo:
    if info.intervalSec > 0: result[info.url] = info.intervalSec

proc updateFeedHealth() =
  let broken = unhealthyFeeds(feedHealthRows())
  let note = if broken.len == 0: "" else: " · " & trn("{0} feed with problems: {1}", "{0} feeds with problems: {1}", broken.len, broken.join(", "))
  if note == feedHealthNote: return
  feedHealthNote = note
  setFeedState(feedStateBase & note)

proc onFetchDone() =
  let (ready, results) = pollResults()
  if not ready: return
  for feedResult in results: feedStates[feedResult.url] = feedResult.newState
  saveFeedStates(feedStates)
  updateFeedHealth()
  let merged = mergeFetchResults(enabledUrls(feedsCfg), results, lastGoodItems)
  var fetched: seq[Headline]
  for feedResult in merged:
    if feedResult.ok:
      for item in feedResult.items: fetched.add(item.toHeadline())
  takeFetched(fetched, ranks = true)

proc linkConfig(): LinkConfig =
  ## How the feedlink thread is started: the local pipe daemon, an external one over HTTP, or none.
  let remote = settings.daemonRemote and settings.daemonUrl.len > 0
  LinkConfig(maxIntervalMinutes: 1440, appId: DaemonAppId, workDir: dataDir(), intervalMinutes: settings.refreshMinutes, maxAgeDays: 0,
             setting: (if remote: dsRemote elif settings.useDaemon: dsAuto else: dsNever),
             remoteUrl: settings.daemonUrl, remoteToken: settings.daemonToken,
             remoteInsecure: settings.daemonInsecure, remoteCall: daemonfeed.remoteCall,
             feeds: toEntries(feedsCfg), hwnd: gBoard.wakeTarget, msg: uint32(ord(ueFeedLink)), notify: wakeUi)

proc applyDaemonChoice(choice: DaemonChoice) =
  ## The settings window's FeedDaemon tab: save it, and restart the link when the way of fetching changed.
  let url = normalizeDaemonUrl(choice.url)
  let useRemote = choice.useRemote and url.len > 0
  let useLocal = choice.useLocal and not useRemote
  let changed = useRemote != settings.daemonRemote or useLocal != settings.useDaemon or
                (useRemote and (url != settings.daemonUrl or choice.token != settings.daemonToken or
                                choice.insecure != settings.daemonInsecure))
  settings.daemonRemote = useRemote
  settings.useDaemon = useLocal
  settings.daemonUrl = url           # kept even when switched off, so the address is not lost
  settings.daemonToken = choice.token
  settings.daemonInsecure = choice.insecure
  saveSettings(settings)
  if changed:
    daemonRowid = 0                  # a different daemon, a different feeds.db position
    daemonCaughtUp = false
    inc prepEpoch
    ackPending = 0; mergeAck = 0
    restartLink(linkConfig())

proc onFeedLink() =
  ## Events of the feedlink thread: which way is active, new articles from the daemon, feed-list changes.
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    publishFeedState(localizeFeedText(event.status))
    feedStatus = event.status
    if event.feedsChanged and adoptDaemonFeeds(feedsCfg, event.feeds):
      try: saveFeeds(feedsCfg)
      except CatchableError: setStatus(tr("feeds.json could not be saved"))
    if event.infoValid:
      daemonInfo = event.info
      updateFeedHealth()
    if event.modeChanged:
      if event.noticeIsNews: publishFeedState(localizeFeedText(event.notice & " – " & event.status))   # shown once, the next update replaces it
      if event.mode == fmBuiltin: doRefresh(manual = true)   # the own fetching takes over now
      else: linkRequestInfo()
    let catchUp = not daemonCaughtUp and event.mode == fmDaemon and not settings.daemonRemote
    if catchUp: daemonCaughtUp = true
    if event.newData or catchUp:
      if event.articles.len > 0:         # external daemon: the articles came over HTTP
        if event.newData: mergeAck = max(mergeAck, event.upTo)   # acknowledged once they are on the board and saved
        takeFetched(event.articles.map(toHeadline), ranks = false)
      else:                              # local daemon: feeds.db is read on a worker thread, merged in slices, then acknowledged
        if event.newData:
          ackPending = max(ackPending, event.upTo)
          lastDaemonData = epochTime()
        startDaemonRead()

proc savePosition() =
  let rect = gOps.windowRect()
  if rect.w > 0 and rect.x > -30000:
    settings.windowX = rect.x; settings.windowY = rect.y; settings.windowW = rect.w; settings.windowH = rect.h
    saveSettings(settings)

proc promptPreview(): string =
  ## The request the next AI call would send (same inputs as `startAi`): the still-unrated articles, or the
  ## newest ones as a sample when nothing is pending. The JSON schema of the response is left out.
  var pending = pendingForAi(board, settings.ai.maxBatch, settings.ai.maxAgeHours, excluded = settings.ai.excludedTerms)
  var heading = trf("AI PROMPT (next request, {0} open stories)", pending.len)
  if pending.len == 0:
    for boardIndex in 0 ..< min(board.len, 5): pending.add(boardIndex)
    heading = trf("AI PROMPT (example with the {0} newest stories – nothing open)", pending.len)
  if pending.len == 0: return tr("AI PROMPT: no stories yet.")
  let context = knownContext(board, pending, pending.mapIt(board[it]))
  let items = toAiItems(pending.mapIt(board[it]), snippetChars = settings.ai.snippetChars)
  let body = buildRequestBody(items, tabs, settings.ai.model, settings.ai.interests,
                              if settings.ai.useClicks: clickStats(clicks) else: ClickStats(),
                              context.items, settings.ai.reasoning,
                              topics = (if settings.ai.useClicks: topicHints else: TopicHints()),
                              preferred = settings.ai.preferredCategories, avoided = settings.ai.avoidedCategories)
  let request = parseJson(body)
  result = trf("{0} · model {1}, temperature 0", heading, request["model"].getStr()) & "\n\n"
  for message in request["messages"]:
    result.add("[" & message["role"].getStr() & "]\n" & message["content"].getStr() & "\n\n")
  result.add(trf("({0} characters of request JSON incl. answer schema)", body.len))

proc debugReport(): string =
  ## Snapshot for the settings window's "Debug" button. Never contains the API key.
  proc stamp(moment: Time): string =
    if moment.toUnix() <= 0: tr("never") else: moment.local().format(tr("MMM d HH:mm:ss"))
  var lines: seq[string]
  lines.add(tr("DATA"))
  lines.add("  " & trf("folder:   {0}", dataDir()))
  let missing = "  " & tr("(missing)")
  lines.add("  feeds:    " & feedsFile() & (if fileExists(feedsFile()): "" else: missing))
  lines.add("  settings: " & settingsFile() & (if fileExists(settingsFile()): "" else: missing))
  lines.add("")
  lines.add(tr("STORIES"))
  let rated = board.countIt(it.aiDone)
  lines.add("  " & trf("{0} stored, {1} rated, {2} unrated", board.len, rated, (board.len - rated)))
  lines.add("  Tabs: " & tabs.mapIt(displayCategory(it)).join(", "))
  lines.add("  " & trf("Clicks: {0}, saved/hidden: {1}", clicks.len, signals.len))
  lines.add("  " & trf("Last refresh: {0}", stamp(gBoard.lastUpdate)))
  lines.add("")
  lines.add(tr("AI"))
  lines.add("  Status: " & aiStatus())
  lines.add("  " & trf("Enabled: {0}, key present: {1}", settings.ai.enabled, (effectiveApiKey(settings.ai).len > 0)))
  lines.add("  " & trf("Model: {0}, endpoint: {1}", settings.ai.model, settings.ai.baseUrl))
  lines.add("  " & trf("Min score: {0}, batch: {1}", settings.ai.minScore, settings.ai.maxBatch))
  lines.add("  " & trf("Usage today: {0}", (let used = usageText(usageDay); if used.len > 0: used else: "–")))
  lines.add("  " & trf("Learned: {0} more of this, {1} less of this", topicHints.boost.len, topicHints.suppress.len))
  lines.add("")
  lines.add(tr("FEED SOURCE"))
  lines.add("  " & (if feedStatus.len > 0: localizeFeedText(feedStatus) else: tr("being determined…")))
  lines.add("")
  lines.add(trf("FEEDS ({0}, interval {1} min)", feedsCfg.feeds.len, settings.refreshMinutes))
  if feedHealthNote.len > 0: lines.add("  " & feedHealthNote[" · ".len .. ^1])
  linkRequestInfo()   # refreshes daemonInfo for the next time the report is opened
  if not linkBuiltinActive() and daemonInfo.len > 0:
    lines.add(feedLines(daemonInfo))
  else:
    for feed in feedsCfg.feeds:
      let state = feedStates.getOrDefault(feed.url)
      lines.add("  " & (if feed.enabled: "[x] " else: "[ ] ") & (if feed.name.len > 0: feed.name else: feed.url))
      var detail = "      " & trf("HTTP {0}, consecutive errors: {1}, last success: {2}", state.lastStatus,
                                     state.consecutiveErrorCount, stamp(state.lastSuccessAt))
      if state.disabled: detail.add(", " & tr("DISABLED AUTOMATICALLY"))
      if state.consecutive404Count > 0: detail.add(", 404 x" & $state.consecutive404Count)
      lines.add(detail)
  lines.add("")
  lines.add(tr("LOG"))
  for entry in logLines(): lines.add("  " & entry)
  lines.add("")
  lines.add(promptPreview())
  lines.join("\n")

proc runApp*(ops: AppOps) =
  gOps = ops
  settings = loadSettings()
  if not fileExists(settingsFile()): saveSettings(settings) # gives the user a file to put the API key in
  initLanguages(settings.language, ops.langDirs & @[dataDir() / "lang"])   # before the window: every text follows the reader's choice
  gThemeMode = themeModeOf(settings.theme)   # before the window: its palette follows the reader's choice
  ops.createWindow(settings.windowX, settings.windowY, settings.windowW, settings.windowH, settings.alwaysOnTop,
                   settings.windowOpacity)   # first paint now (loading placeholders); the data below is read while the window is already up
  var lastFrame = epochTime()
  proc pumpFrame() =
    # a frame waits for the display's refresh: only when the placeholder animation has really moved on
    if epochTime() - lastFrame >= StartFrameGap:
      ops.pumpFrame()
      lastFrame = epochTime()
  feedsCfg = loadFeeds()
  gBoard.feedBias = feedBiasOf(feedsCfg)
  pumpFrame()
  board = newestFirst(loadArticles())
  pumpFrame()
  seen = loadSeen()
  pumpFrame()
  clicks = loadClicks()
  pumpFrame()
  signals = loadSignals()
  pumpFrame()
  ratings = loadRatings()
  ratingModel = trainRatingModel(ratings)
  pumpFrame()
  autoTabOrder = loadTabs()
  pumpFrame()
  topicHints = loadTopics()
  pumpFrame()
  usageDay = loadUsage()
  pumpFrame()
  feedStates = loadFeedStates()
  pumpFrame()
  gBoard.trend = loadTrend()
  pruneImageCache()
  pumpFrame()
  for headline in board: seen[headlineKey(headline)] = max(seen.getOrDefault(headlineKey(headline)), headline.firstSeenTime.toUnix())
  for headline in board.mitems:   # stamped with a placeholder feeds.json category before parseFeeds dropped it
    if not headline.aiDone and isOldDefaultCategory(headline.feedUrl, headline.category): headline.category = ""

  setViewOptions(settings.subRows, settings.heroMaxAgeHours, settings.ai.minScore,
                 settings.heroHoldHours, settings.heroBreakScore, settings.ai.preferredCategories, settings.ai.avoidedCategories,
                 settings.ai.excludedTerms, settings.heroAgePenaltyPct, settings.perCategory)
  pumpFrame()
  recomputeHeld = true
  refreshTabs()
  setDismissed(dismissedKeys(signals))
  setStatus(aiStatus())
  if board.len > 0:
    gBoard.lastUpdate = getTime()
    refreshUi()
  recomputeHeld = false
  recompute(gBoard)
  requestRender()

  gBoard.onFetchDone = onFetchDone
  gBoard.onFeedLink = onFeedLink
  gBoard.onDaemonRead = onDaemonRead
  gBoard.onMergeStep = onMergeStep
  gBoard.onAiDone = onAiDone
  gBoard.onEmbedDone = onEmbedDone
  gBoard.onTopicsDone = onTopicsDone
  gBoard.onTick = proc () =
    doRefresh()
    startTopics()
    startAi() # retries articles whose last AI attempt failed (capped by MaxAiTries)
  gBoard.onRefresh = proc () =
    if linkBuiltinActive(): linkRefresh()   # the link looks for the daemon again now instead of at its next ping
    doRefresh(manual = true)
  gBoard.onToggleTop = proc () =
    settings.alwaysOnTop = not settings.alwaysOnTop
    ops.setAlwaysOnTop(settings.alwaysOnTop)
    saveSettings(settings)
  gBoard.onGear = proc () =
    ops.showSettings(SettingsServices(
      ai: settings.ai,
      categories: tabs,
      feeds: feedsCfg.feeds,
      feedIntervals: daemonIntervals(),
      onSave: proc (aiSettings: AiSettings) =
        adoptAiSettings(aiSettings)
        for headline in board.mitems:
          if not headline.aiDone: headline.aiTries = 0   # a fixed key/model deserves a fresh try
        aiFailed = false
        setStatus(aiStatus())
        startAi(),
      onRerate: proc (aiSettings: AiSettings): int =
        ## "Alle neu bewerten": saves the dialog's AI settings, then re-rates the newest
        ## maxBatch articles (one request). Old ratings stay visible until replaced.
        adoptAiSettings(aiSettings)
        aiFailed = false
        if not aiAvailable(settings.ai):
          setStatus(aiStatus()); return 0
        for boardIndex, headline in board.mpairs:
          if boardIndex >= settings.ai.maxBatch: break
          if not eligibleForAi(headline, settings.ai.maxAgeHours) or isExcluded(headline, settings.ai.excludedTerms): continue   # too old to be re-rated: keep its rating
          headline.aiDone = false; headline.aiTries = 0; headline.clusterOf = ""   # re-rating also redoes the clustering
          result.inc
        startAi(),
      onClearClicks: proc (): int =
        result = clicks.len
        clicks = @[]
        saveClicks(clicks),
      getTopics: proc (): TopicHints = topicHints,
      onResetTopics: proc () =
        topicHints = TopicHints()
        saveTopics(topicHints),
      onSaveFeeds: proc (feeds: seq[FeedDef]) =   # the feed list edited in the settings window
        feedsCfg.feeds = feeds
        setFeedBias(feedBiasOf(feedsCfg))
        for feed in feeds:
          if feed.category.len > 0 and feed.category notin feedsCfg.categories: feedsCfg.categories.add(feed.category)
        try: saveFeeds(feedsCfg)
        except CatchableError: setStatus(tr("feeds.json could not be saved"))
        linkSetFeeds(toEntries(feedsCfg))   # the daemon (if it is the active way) takes over the new list
        doRefresh(manual = true),   # new feeds are fetched at once
      getDebug: debugReport,
      getOpacity: proc (): int = settings.windowOpacity,
      onOpacity: proc (percent: int, save: bool) =   # the opacity slider of the advanced settings: live, saved with OK
        setWindowOpacity(percent)
        if save:
          settings.windowOpacity = clamp(percent, MinWindowOpacity, 100)
          saveSettings(settings),
      getTheme: proc (): int = ord(themeModeOf(settings.theme)),
      onTheme: proc (mode: int, save: bool) =   # the colour scheme radio buttons: live, saved with OK
        let chosen = ThemeMode(clamp(mode, 0, ord(high(ThemeMode))))
        setThemeMode(chosen)
        if save:
          settings.theme = themeName(chosen)
          saveSettings(settings),
      getLanguage: proc (): string = settings.language,
      onLanguage: proc (language: string, save: bool) =   # the language choice: live, saved with OK
        setLanguage(language)
        refreshUi()          # tab labels and status texts are built from the current language
        setStatus(aiStatus())
        if feedStatus.len > 0: publishFeedState(localizeFeedText(feedStatus))
        if save:
          settings.language = language
          saveSettings(settings),
      getTuning: proc (): Tuning =
        Tuning(heroMaxAgeHours: settings.heroMaxAgeHours, heroHoldHours: settings.heroHoldHours,
               heroBreakScore: settings.heroBreakScore, heroAgePenaltyPct: settings.heroAgePenaltyPct, subRows: settings.subRows, perCategory: settings.perCategory),
      onTuning: proc (tuning: Tuning) =   # the "Tuning" tab of the advanced settings (OK)
        settings.heroMaxAgeHours = clamp(tuning.heroMaxAgeHours, 1, 24 * 14)
        settings.heroHoldHours = clamp(tuning.heroHoldHours, 0, 24)
        settings.heroBreakScore = clamp(tuning.heroBreakScore, 1, 10)
        settings.heroAgePenaltyPct = clamp(tuning.heroAgePenaltyPct, 0, 100)
        settings.subRows = clamp(tuning.subRows, 5, 7)
        settings.perCategory = clamp(tuning.perCategory, 0, 30)
        saveSettings(settings)
        adoptAiSettings(settings.ai),   # re-applies the view options
      getNetwork: proc (): Network =
        Network(feedTimeoutSec: settings.feedTimeoutSec, parallelRequests: settings.parallelRequests,
                userAgent: settings.userAgent, proxy: settings.proxy),
      onNetwork: proc (network: Network) =   # the System tab (OK); applies from the next refresh
        settings.feedTimeoutSec = clamp(network.feedTimeoutSec, 3, 120)
        settings.parallelRequests = clamp(network.parallelRequests, 1, 16)
        settings.userAgent = if network.userAgent.strip().len > 0: network.userAgent.strip() else: DefaultUserAgent
        settings.proxy = network.proxy.strip()
        saveSettings(settings),
      daemon: DaemonHooks(
        initial: DaemonChoice(useLocal: settings.useDaemon and not settings.daemonRemote, useRemote: settings.daemonRemote,
                              url: settings.daemonUrl, token: settings.daemonToken, insecure: settings.daemonInsecure),
        localFound: proc (): bool = daemonCall(%*{"action": "ping"}).isOk,
        testRemote: proc (url, token: string, insecure: bool): string = checkRemote(url, token, insecure),
        requestAccess: proc (url: string, insecure: bool): tuple[requestId, code, error: string] =
          pairStart(remoteCall, url, insecure, DaemonAppId, getHostname()),
        checkAccess: proc (url: string, insecure: bool, requestId: string): tuple[state, token, error: string] =
          pairCheck(remoteCall, url, insecure, requestId),
        onSave: applyDaemonChoice)))
  gBoard.onArticleClick = proc (headline: Headline) =
    recordClick(clicks, headline)
    saveClicks(clicks)
    refreshLocalRanking()
    inc topicHints.pending
    saveTopics(topicHints)
  gBoard.onPageImage = proc (link, imageUrl: string) =
    for headline in board.mitems:
      if headline.link == link and headline.imageUrl.len == 0: headline.imageUrl = imageUrl
    if mergeActive: return   # mid-merge board (unclustered, uncut): finishStore saves and finishView shows it shortly
    saveArticles(board)
    refreshUi()   # recompute: the hero now has a picture url
  gBoard.onSignal = proc (headline: Headline, kind: SignalKind) =
    recordSignal(signals, headline, kind)
    saveSignals(signals)
    refreshLocalRanking()
    inc topicHints.pending
    saveTopics(topicHints)
    setDismissed(dismissedKeys(signals))   # a dismissed story disappears at once
    refreshTabs()                          # and so does a tab it was the last story of
    startTopics()
  gBoard.onOpenFeeds = proc () = ops.openFile(feedsFile())
  gBoard.onOpenSettings = proc () = ops.openFile(settingsFile())
  gBoard.onGeom = savePosition
  gBoard.onOpacity = proc (percent: int) =
    settings.windowOpacity = percent
    saveSettings(settings)
  gBoard.onQuit = proc () =
    stopLink()   # the thread only; the daemon keeps serving the board
    savePosition()
    saveState()
    ops.closeWindow()

  # which way fetches (daemon or the own feedcore loop) is decided on the feedlink thread; its first event
  # (onFeedLink) starts the own fetching when there is no daemon
  createDir(dataDir())
  startLink(linkConfig())

  ops.runLoop()
