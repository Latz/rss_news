## Newsboard entry point: loads config + state, creates the window and wires
## the pipeline  timer -> feed fetch (threads) -> dedup/merge -> AI rating of
## NEW articles only (one batched request, optional) -> window.
## Without an API key, or when the AI fails, the raw RSS data is shown as-is.

import std/[tables, sets, sequtils, times, os]
import winim/lean
import winim/shell
import newsboard/[config, model, dedup, store, fetcher, trend, categories, localrank]
import newsboard/fetcher/imagefetch
import newsboard/ai/[aiservice, aithread, embeddings, topics]
import newsboard/ui/[app, settingsdialog]

var
  settings: Settings
  feedsCfg: FeedsConfig
  board: seq[Headline]               # newest first, capped (store.MaxStoredArticles)
  seen: Table[string, int64]
  feedStates: Table[string, FeedState]
  lastGoodItems: Table[string, seq[Headline]]
  aiKeysInFlight: seq[string]        # headlineKey of each article in the running AI batch
  aiKnownKeys: seq[string]           # ... and of the already-rated context articles sent with it
  aiFailed: bool
  embedKeys: seq[string]             # headlineKey of each article in the running embedding request
  clicks: seq[ClickEntry]            # reader's recent clicks, newest first
  signals: seq[SignalEntry]          # explicit feedback: saved / dismissed stories, newest first
  tabs: seq[string]                  # category tabs: the reader's preferred ones, then the AI's (categories.nim)
  autoTabOrder: seq[string]          # the AI's part of `tabs`, remembered in categories.json
  topicHints: TopicHints             # topics learned from the reader's behaviour (topics.json)
  usageDay: UsageDay                 # today's API token consumption (usage.json)

proc refreshTabs() =
  ## Recomputes the tabs from the preferred categories and the AI's categories of the recent articles.
  let preferred = normalizeCategories(settings.ai.preferredCategories)
  let updated = updateTabs(preferred, autoTabOrder, board)
  let order = automaticTabs(updated, preferred)
  if order != autoTabOrder:
    autoTabOrder = order
    saveTabs(autoTabOrder)
  if updated != tabs:
    tabs = updated
    setCategories(tabs)

proc refreshLocalRanking() =
  ## Unrated stories are ordered by what the reader reads / hides and by what the AI rated highly before.
  setLocalRanking(buildInterest(clicks, signals), trainRatingModel(board))

proc refreshUi() =
  refreshTabs()
  refreshLocalRanking()
  countMentions(board)   # fallback ranking signal for unrated stories
  setBoard(board)

proc saveState() =
  saveSeen(seen)
  saveArticles(board)
  saveTrend(gApp.trend)

proc aiStatus(): string =
  if not aiAvailable(settings.ai): "KI aus – lokale Sortierung"
  elif aiFailed: "KI nicht erreichbar – lokale Sortierung"
  else:
    let used = usageText(usageDay)
    if used.len > 0: "KI aktiv · " & used else: "KI aktiv"

proc startAi() =
  ## Sends all still-unrated articles as one batch (never articles already rated).
  if not aiAvailable(settings.ai):
    setStatus(aiStatus()); return
  if aiBusy(): return
  let pending = pendingForAi(board, settings.ai.maxBatch, settings.ai.maxAgeHours)
  if pending.len == 0: return
  aiKeysInFlight = pending.mapIt(headlineKey(board[it]))
  let context = knownContext(board, pending, pending.mapIt(board[it]))
  aiKnownKeys = context.indices.mapIt(headlineKey(board[it]))
  let items = toAiItems(pending.mapIt(board[it]), snippetChars = settings.ai.snippetChars)
  if rateAsync(settings.ai, items, tabs, clickStats(clicks), context.items, topicHints, gApp.hwnd, WM_AIDONE):
    setStatus("KI bewertet " & $items.len & " neue Meldungen…")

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
  discard topicsAsync(settings.ai, positive, negative, topicHints, gApp.hwnd, WM_TOPICSDONE)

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
  saveSettings(settings)
  setViewOptions(settings.subRows, settings.heroMaxAgeHours, settings.ai.minScore,
                 settings.heroHoldHours, settings.heroBreakScore, settings.ai.preferredCategories)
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
      if embedAsync(settings.ai, unembedded.mapIt(embeddingText(board[it])), gApp.hwnd, WM_EMBEDDONE):
        setStatus("Embeddings für " & $unembedded.len & " Meldungen…")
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
    setStatus(aiStatus() & (if merged > 0: " · " & $merged & " per Embedding gebündelt" else: ""))
  else:
    setStatus("Embeddings fehlgeschlagen (" & outcome.error & ") – KI clustert allein")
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
  var knownBoardIndices: seq[int]
  for key in aiKnownKeys: knownBoardIndices.add(keyToBoardIndex.getOrDefault(key, -1))
  applyRatings(board, batchIndices, outcome, knownBoardIndices)
  if outcome.ok:
    addUsage(usageDay, outcome.usage)
    saveUsage(usageDay)
  aiFailed = not outcome.ok
  aiKeysInFlight = @[]
  aiKnownKeys = @[]
  saveArticles(board)
  refreshUi()
  setStatus(if outcome.ok: aiStatus() else: "KI-Fehler (" & outcome.error & ") – lokale Sortierung")
  if outcome.ok: startAi() # more than maxBatch pending: next chunk

proc doRefresh(manual = false) =
  var feedIntervalSec: Table[string, int]
  let urls = enabledUrls(feedsCfg)
  let policy = FetchPolicy(
    timeoutSec: settings.feedTimeoutSec, maxItemsPerFeed: settings.maxItemsPerFeed, maxAgeSeconds: 0,
    bypassSchedule: manual, bypassDisabled: manual, notFoundThreshold: 8,
    baseIntervalSec: settings.refreshMinutes * 60, feedIntervalSec: feedIntervalSec,
    userAgent: DefaultUserAgent, proxy: "", maxWorkers: 6)
  let seenKeys = toHashSet(toSeq(seen.keys))
  let states = withoutConditionalForUncached(feedStates, urls, lastGoodItems)
  discard fetchAllAsync(urls, states, seenKeys, policy, gApp.hwnd, WM_FETCHDONE)

proc onFetchDone() =
  let (ready, results) = pollResults()
  if not ready: return
  for feedResult in results: feedStates[feedResult.url] = feedResult.newState
  saveFeedStates(feedStates)
  let merged = mergeFetchResults(enabledUrls(feedsCfg), results, lastGoodItems)
  var fetched: seq[Headline]
  for feedResult in merged:
    if feedResult.ok: fetched.add(feedResult.items)
  discard mergeNew(board, fetched, seen, feedsCfg, minTeaserChars = settings.minTeaserChars)
  updateFeedRanks(board, fetched)   # known articles: their place in editorially sorted feeds
  board = newestFirst(board)
  if board.len > MaxStoredArticles: board.setLen(MaxStoredArticles)
  gApp.lastUpdate = getTime()
  saveState()
  refreshUi()
  setStatus(aiStatus())
  startPipeline()

proc savePosition() =
  let rect = windowRect()
  if rect.w > 0 and rect.x > -30000:
    settings.windowX = rect.x; settings.windowY = rect.y; settings.windowW = rect.w; settings.windowH = rect.h
    saveSettings(settings)

proc openInEditor(path: string) =
  discard ShellExecuteW(HWND(0), newWideCString("open"), newWideCString("notepad.exe"),
                        newWideCString("\"" & path & "\""), nil, SW_SHOWNORMAL)

proc main() =
  settings = loadSettings()
  if not fileExists(settingsFile()): saveSettings(settings) # gives the user a file to put the API key in
  feedsCfg = loadFeeds()
  board = newestFirst(loadArticles())
  seen = loadSeen()
  clicks = loadClicks()
  signals = loadSignals()
  autoTabOrder = loadTabs()
  topicHints = loadTopics()
  usageDay = loadUsage()
  feedStates = loadFeedStates()
  gApp.trend = loadTrend()
  pruneImageCache()
  for headline in board: seen[headlineKey(headline)] = max(seen.getOrDefault(headlineKey(headline)), headline.firstSeenTime.toUnix())

  let hwnd = createMainWindow(settings.windowX.int32, settings.windowY.int32,
                              settings.windowW.int32, settings.windowH.int32, settings.alwaysOnTop)
  setViewOptions(settings.subRows, settings.heroMaxAgeHours, settings.ai.minScore,
                 settings.heroHoldHours, settings.heroBreakScore, settings.ai.preferredCategories)
  refreshTabs()
  setDismissed(dismissedKeys(signals))
  setStatus(aiStatus())
  if board.len > 0:
    gApp.lastUpdate = getTime()
    refreshUi()

  gApp.onFetchDone = onFetchDone
  gApp.onAiDone = onAiDone
  gApp.onEmbedDone = onEmbedDone
  gApp.onTopicsDone = onTopicsDone
  gApp.onTick = proc () =
    doRefresh()
    startTopics()
    startAi() # retries articles whose last AI attempt failed (capped by MaxAiTries)
  gApp.onRefresh = proc () = doRefresh(manual = true)
  gApp.onToggleTop = proc () =
    settings.alwaysOnTop = not settings.alwaysOnTop
    setAlwaysOnTop(settings.alwaysOnTop)
    saveSettings(settings)
  gApp.onGear = proc () =
    showSettingsDialog(gApp.hwnd, settings.ai, tabs, proc (aiSettings: AiSettings) =
      adoptAiSettings(aiSettings)
      for headline in board.mitems:
        if not headline.aiDone: headline.aiTries = 0   # a fixed key/model deserves a fresh try
      aiFailed = false
      setStatus(aiStatus())
      startAi(),
    proc (aiSettings: AiSettings): int =
      ## "Alle neu bewerten": saves the dialog's AI settings, then re-rates the newest
      ## maxBatch articles (one request). Old ratings stay visible until replaced.
      adoptAiSettings(aiSettings)
      aiFailed = false
      if not aiAvailable(settings.ai):
        setStatus(aiStatus()); return 0
      for boardIndex, headline in board.mpairs:
        if boardIndex >= settings.ai.maxBatch: break
        if not eligibleForAi(headline, settings.ai.maxAgeHours): continue   # too old to be re-rated: keep its rating
        headline.aiDone = false; headline.aiTries = 0; headline.clusterOf = ""   # re-rating also redoes the clustering
        result.inc
      startAi(),
    proc (): int =
      result = clicks.len
      clicks = @[]
      saveClicks(clicks),
    proc (): TopicHints = topicHints,
    proc () =
      topicHints = TopicHints()
      saveTopics(topicHints),
    proc () =   # "Kategorien zuruecksetzen": the AI's categories start over (the preferred ones stay)
      for headline in board.mitems: headline.category = ""
      autoTabOrder = @[]
      saveTabs(autoTabOrder)
      saveArticles(board)
      refreshUi())
  gApp.onArticleClick = proc (headline: Headline) =
    recordClick(clicks, headline)
    saveClicks(clicks)
    refreshLocalRanking()
    inc topicHints.pending
    saveTopics(topicHints)
  gApp.onPageImage = proc (link, imageUrl: string) =
    for headline in board.mitems:
      if headline.link == link and headline.imageUrl.len == 0: headline.imageUrl = imageUrl
    saveArticles(board)
    refreshUi()   # recompute: the hero now has a picture url
  gApp.onSignal = proc (headline: Headline, kind: SignalKind) =
    recordSignal(signals, headline, kind)
    saveSignals(signals)
    refreshLocalRanking()
    inc topicHints.pending
    saveTopics(topicHints)
    setDismissed(dismissedKeys(signals))   # a dismissed story disappears at once
    startTopics()
  gApp.onOpenFeeds = proc () = openInEditor(feedsFile())
  gApp.onOpenSettings = proc () = openInEditor(settingsFile())
  gApp.onGeom = savePosition
  gApp.onQuit = proc () =
    savePosition()
    saveState()
    discard DestroyWindow(hwnd)

  doRefresh(manual = true)

  var msg: MSG
  while GetMessageW(addr msg, 0, 0, 0) > 0:
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)

when isMainModule:
  main()
