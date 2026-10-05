## Newsboard entry point: loads config + state, creates the window and wires
## the pipeline  timer -> feed fetch (threads) -> dedup/merge -> AI rating of
## NEW articles only (one batched request, optional) -> window.
## Without an API key, or when the AI fails, the raw RSS data is shown as-is.

import std/[tables, sets, sequtils, times, os, strutils, json]
import winim/lean
import winim/shell
import winsys
import newsboard/[config, model, dedup, store, fetcher, trend, categories, localrank]
import newsboard/fetcher/imagefetch
import newsboard/ai/[aiservice, aithread, embeddings, topics]
import newsboard/ui/[app, settingsdialog, palette]

var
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
  tabs: seq[string]                  # category tabs: the reader's preferred ones, then the AI's (categories.nim)
  autoTabOrder: seq[string]          # the AI's part of `tabs`, remembered in categories.json
  topicHints: TopicHints             # topics learned from the reader's behaviour (topics.json)
  usageDay: UsageDay                 # today's API token consumption (usage.json)

proc refreshTabs() =
  ## Recomputes the tabs from the preferred categories and the AI's categories of the recent articles.
  let preferred = normalizeCategories(settings.ai.preferredCategories)
  let updated = updateTabs(preferred, autoTabOrder, board.filterIt(not isExcluded(it, settings.ai.excludedTerms)))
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
  let pending = pendingForAi(board, settings.ai.maxBatch, settings.ai.maxAgeHours, excluded = settings.ai.excludedTerms)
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
  settings.ai.excludedTerms = normalizeTerms(aiSettings.excludedTerms)
  settings.ai.avoidedCategories = @[]   # a category is either preferred or avoided
  for name in normalizeCategories(aiSettings.avoidedCategories):
    if not settings.ai.preferredCategories.anyIt(sameCategory(it, name)): settings.ai.avoidedCategories.add(name)
  saveSettings(settings)
  setViewOptions(settings.subRows, settings.heroMaxAgeHours, settings.ai.minScore,
                 settings.heroHoldHours, settings.heroBreakScore, settings.ai.preferredCategories, settings.ai.avoidedCategories,
                 settings.ai.excludedTerms)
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
  discard fetchAllAsync(urls, states, seenKeys, policy, wakeWindow, int(gApp.hwnd))

proc onFetchDone() =
  let (ready, results) = pollResults()
  if not ready: return
  for feedResult in results: feedStates[feedResult.url] = feedResult.newState
  saveFeedStates(feedStates)
  let merged = mergeFetchResults(enabledUrls(feedsCfg), results, lastGoodItems)
  var fetched: seq[Headline]
  for feedResult in merged:
    if feedResult.ok:
      for item in feedResult.items: fetched.add(item.toHeadline())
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

proc promptPreview(): string =
  ## The request the next AI call would send (same inputs as `startAi`): the still-unrated articles, or the
  ## newest ones as a sample when nothing is pending. The JSON schema of the response is left out.
  var pending = pendingForAi(board, settings.ai.maxBatch, settings.ai.maxAgeHours, excluded = settings.ai.excludedTerms)
  var heading = "KI-PROMPT (nächste Anfrage, " & $pending.len & " offene Meldungen)"
  if pending.len == 0:
    for boardIndex in 0 ..< min(board.len, 5): pending.add(boardIndex)
    heading = "KI-PROMPT (Beispiel mit den " & $pending.len & " neuesten Meldungen – nichts offen)"
  if pending.len == 0: return "KI-PROMPT: noch keine Meldungen vorhanden."
  let context = knownContext(board, pending, pending.mapIt(board[it]))
  let items = toAiItems(pending.mapIt(board[it]), snippetChars = settings.ai.snippetChars)
  let body = buildRequestBody(items, tabs, settings.ai.model, settings.ai.interests,
                              if settings.ai.useClicks: clickStats(clicks) else: ClickStats(),
                              context.items, settings.ai.reasoning,
                              topics = (if settings.ai.useClicks: topicHints else: TopicHints()),
                              preferred = settings.ai.preferredCategories, avoided = settings.ai.avoidedCategories)
  let request = parseJson(body)
  result = heading & " · Modell " & request["model"].getStr() & ", temperature 0\n\n"
  for message in request["messages"]:
    result.add("[" & message["role"].getStr() & "]\n" & message["content"].getStr() & "\n\n")
  result.add("(" & $body.len & " Zeichen Anfrage-JSON inkl. Antwort-Schema)")

proc debugReport(): string =
  ## Snapshot for the settings window's "Debug" button. Never contains the API key.
  proc stamp(moment: Time): string =
    if moment.toUnix() <= 0: "nie" else: moment.local().format("dd.MM. HH:mm:ss")
  var lines: seq[string]
  lines.add("DATEN")
  lines.add("  Ordner:   " & dataDir())
  lines.add("  feeds:    " & feedsFile() & (if fileExists(feedsFile()): "" else: "  (fehlt)"))
  lines.add("  settings: " & settingsFile() & (if fileExists(settingsFile()): "" else: "  (fehlt)"))
  lines.add("")
  lines.add("MELDUNGEN")
  let rated = board.countIt(it.aiDone)
  lines.add("  " & $board.len & " gespeichert, " & $rated & " bewertet, " & $(board.len - rated) & " unbewertet")
  lines.add("  Tabs: " & tabs.join(", "))
  lines.add("  Klicks: " & $clicks.len & ", Merken/Ausblenden: " & $signals.len)
  lines.add("  Letzte Aktualisierung: " & stamp(gApp.lastUpdate))
  lines.add("")
  lines.add("KI")
  lines.add("  Status: " & aiStatus())
  lines.add("  Aktiviert: " & $settings.ai.enabled & ", Key vorhanden: " & $(effectiveApiKey(settings.ai).len > 0))
  lines.add("  Modell: " & settings.ai.model & ", Endpunkt: " & settings.ai.baseUrl)
  lines.add("  Min-Score: " & $settings.ai.minScore & ", Batch: " & $settings.ai.maxBatch)
  lines.add("  Nutzung heute: " & (let used = usageText(usageDay); if used.len > 0: used else: "–"))
  lines.add("  Gelernt: " & $topicHints.boost.len & " mehr davon, " & $topicHints.suppress.len & " weniger davon")
  lines.add("")
  lines.add("FEEDS (" & $feedsCfg.feeds.len & ", Intervall " & $settings.refreshMinutes & " min)")
  for feed in feedsCfg.feeds:
    let state = feedStates.getOrDefault(feed.url)
    lines.add("  " & (if feed.enabled: "[x] " else: "[ ] ") & (if feed.name.len > 0: feed.name else: feed.url))
    var detail = "      HTTP " & $state.lastStatus & ", Fehler in Folge: " & $state.consecutiveErrorCount &
                 ", letzter Erfolg: " & stamp(state.lastSuccessAt)
    if state.disabled: detail.add(", AUTOMATISCH DEAKTIVIERT")
    if state.consecutive404Count > 0: detail.add(", 404 x" & $state.consecutive404Count)
    lines.add(detail)
  lines.add("")
  lines.add(promptPreview())
  lines.join("\n")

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

  gThemeMode = themeModeOf(settings.theme)   # before the window: its palette follows the reader's choice
  let hwnd = createMainWindow(settings.windowX.int32, settings.windowY.int32,
                              settings.windowW.int32, settings.windowH.int32, settings.alwaysOnTop, settings.windowOpacity)
  setViewOptions(settings.subRows, settings.heroMaxAgeHours, settings.ai.minScore,
                 settings.heroHoldHours, settings.heroBreakScore, settings.ai.preferredCategories, settings.ai.avoidedCategories,
                 settings.ai.excludedTerms)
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
        if not eligibleForAi(headline, settings.ai.maxAgeHours) or isExcluded(headline, settings.ai.excludedTerms): continue   # too old to be re-rated: keep its rating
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
    feedsCfg.feeds,
    proc (feeds: seq[FeedDef]) =   # the feed list edited in the settings window
      feedsCfg.feeds = feeds
      for feed in feeds:
        if feed.category.len > 0 and feed.category notin feedsCfg.categories: feedsCfg.categories.add(feed.category)
      try: saveFeeds(feedsCfg)
      except CatchableError: setStatus("feeds.json konnte nicht gespeichert werden")
      doRefresh(manual = true),   # new feeds are fetched at once
    debugReport,
    proc (): int = settings.windowOpacity,
    proc (percent: int, save: bool) =   # the opacity slider of the advanced settings: live, saved with OK
      setWindowOpacity(percent)
      if save:
        settings.windowOpacity = clamp(percent, MinWindowOpacity, 100)
        saveSettings(settings),
    proc (): int = ord(themeModeOf(settings.theme)),
    proc (mode: int, save: bool) =   # the colour scheme radio buttons: live, saved with OK
      let chosen = ThemeMode(clamp(mode, 0, ord(high(ThemeMode))))
      setThemeMode(chosen)
      if save:
        settings.theme = themeName(chosen)
        saveSettings(settings))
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
