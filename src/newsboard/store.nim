## State / DB: everything that must survive a restart, as small JSON files in
## the data dir.
##   seen.json       articleKey -> unix time first seen (dedup; capped, oldest dropped)
##   articles.json   the newest articles incl. AI results, so a restart neither
##                   empties the board nor re-sends rated articles to the AI
##   feedstate.json  per-feed ETag/Last-Modified/backoff state

import std/[json, os, tables, times, algorithm, sets, sequtils, math, strutils]
import ./atomicwrite, ./model, ./dedup, ./config, ./junk

const
  MaxSeenKeys*    = 2000
  MaxStoredArticles* = 300

proc seenFile*(): string = dataDir() / "seen.json"
proc articlesFile*(): string = dataDir() / "articles.json"
proc clicksFile*(): string = dataDir() / "clicks.json"
proc usageFile*(): string = dataDir() / "usage.json"
proc feedStateFile*(): string = dataDir() / "feedstate.json"

# -- seen keys ------------------------------------------------------------

proc parseSeen*(text: string): Table[string, int64] =
  result = initTable[string, int64]()
  try:
    let root = parseJson(text)
    if root.kind == JObject:
      for key, seenAt in root:
        if seenAt.kind == JInt: result[key] = seenAt.getBiggestInt()
  except CatchableError:
    result.clear()

proc trimSeen*(seen: Table[string, int64], cap: int = MaxSeenKeys): Table[string, int64] =
  ## Keeps the `cap` most recently seen keys.
  if seen.len <= cap: return seen
  var entries: seq[(string, int64)]
  for key, seenAt in seen: entries.add((key, seenAt))
  entries.sort(proc(first, second: (string, int64)): int = cmp(second[1], first[1]))
  result = initTable[string, int64]()
  for rank in 0 ..< cap: result[entries[rank][0]] = entries[rank][1]

proc loadSeen*(path: string = seenFile()): Table[string, int64] =
  if fileExists(path):
    try: return parseSeen(readFile(path))
    except CatchableError: discard
  initTable[string, int64]()

proc saveSeen*(seen: Table[string, int64], path: string = seenFile()) =
  createDir(path.parentDir)
  var root = newJObject()
  for key, seenAt in trimSeen(seen): root[key] = %seenAt
  writeFileAtomic(path, root.pretty)

# -- article cache --------------------------------------------------------

proc toJson*(headline: Headline): JsonNode =
  %*{"title": headline.title, "link": headline.link, "summary": headline.summary, "body": headline.body, "imageUrl": headline.imageUrl, "feedPos": headline.feedPos, "topSince": headline.topSince,
     "feedTitle": headline.feedTitle,
     "published": headline.published, "publishedTime": headline.publishedTime.toUnix(), "guid": headline.guid,
     "feedUrl": headline.feedUrl, "category": headline.category, "firstSeen": headline.firstSeenTime.toUnix(),
     "aiDone": headline.aiDone, "aiTries": headline.aiTries, "score": headline.score, "aiSummary": headline.aiSummary,
     "heroTitle": headline.heroTitle, "reasoning": headline.reasoning, "clusterOf": headline.clusterOf, "timeless": headline.timeless,
     "contentType": headline.contentType, "emb": headline.emb}

proc headlineFromJson*(node: JsonNode): Headline =
  proc stringOf(key: string): string =
    if node.hasKey(key) and node[key].kind == JString: node[key].str else: ""
  proc intOf(key: string): int =
    if node.hasKey(key) and node[key].kind == JInt: node[key].getInt() else: 0
  result = Headline(title: stringOf("title"), link: stringOf("link"), summary: stripPlaceholder(stringOf("summary")), body: stripPlaceholder(stringOf("body")), imageUrl: stringOf("imageUrl"),
                    feedTitle: stringOf("feedTitle"), published: stringOf("published"), guid: stringOf("guid"),
                    feedUrl: stringOf("feedUrl"), category: stringOf("category"), aiSummary: stringOf("aiSummary"),
                    heroTitle: stringOf("heroTitle"), reasoning: stringOf("reasoning"), clusterOf: stringOf("clusterOf"), contentType: stringOf("contentType"),
                    publishedTime: fromUnix(intOf("publishedTime")), firstSeenTime: fromUnix(intOf("firstSeen")),
                    aiTries: intOf("aiTries"), score: intOf("score"), feedPos: intOf("feedPos"))
  if node.hasKey("topSince") and node["topSince"].kind == JInt: result.topSince = node["topSince"].getBiggestInt()
  if node.hasKey("emb") and node["emb"].kind == JArray:
    for component in node["emb"]:
      if component.kind == JInt: result.emb.add(int16(clamp(component.getInt(), -10000, 10000)))
  result.timeless = node.hasKey("timeless") and node["timeless"].kind == JBool and node["timeless"].getBool()
  result.aiDone = node.hasKey("aiDone") and node["aiDone"].kind == JBool and node["aiDone"].getBool()

proc loadArticles*(path: string = articlesFile()): seq[Headline] =
  if not fileExists(path): return @[]
  try:
    let root = parseJson(readFile(path))
    if root.kind == JArray:
      for item in root:
        if item.kind == JObject:
          let headline = headlineFromJson(item)
          if headline.title.len > 0: result.add(headline)
  except CatchableError:
    result = @[]

proc newestFirst*(items: seq[Headline]): seq[Headline] =
  result = items
  result.sort(proc(a, b: Headline): int = cmp(b.displayTime().toUnix(), a.displayTime().toUnix()))

proc saveArticles*(items: seq[Headline], path: string = articlesFile()) =
  createDir(path.parentDir)
  var kept = newestFirst(items)
  if kept.len > MaxStoredArticles: kept.setLen(MaxStoredArticles)
  var articlesJson = newJArray()
  for headline in kept: articlesJson.add(toJson(headline))
  writeFileAtomic(path, articlesJson.pretty)

# -- click log ------------------------------------------------------------

const
  MaxStoredClicks* = 200
  ClickHalfLifeDays* = 14.0   # a click counts half as much after this many days

type ClickEntry* = object
  title*, source*, category*: string
  time*: int64

proc recordClick*(clicks: var seq[ClickEntry], headline: Headline, now: Time = getTime()) =
  ## Newest first; clicking the same article again just moves it to the front.
  clicks.keepItIf(it.title != headline.title)
  clicks.insert(ClickEntry(title: headline.title, source: headline.feedTitle, category: headline.category,
                           time: now.toUnix()), 0)
  if clicks.len > MaxStoredClicks: clicks.setLen(MaxStoredClicks)

proc clickWeight*(clickTime, now: int64, halfLifeDays: float = ClickHalfLifeDays): float =
  ## Exponential decay: 1.0 for a click right now, 0.5 after one half-life, ...
  ## (a click "in the future", e.g. clock change, counts as fresh).
  let ageDays = max(0.0, (now - clickTime).float / 86400.0)
  pow(0.5, ageDays / halfLifeDays)

proc clickStats*(clicks: seq[ClickEntry], now: Time = getTime(),
                 halfLifeDays: float = ClickHalfLifeDays): ClickStats =
  ## Time-weighted click count per category and per source, highest first
  ## (ties by name). Recent clicks dominate, so changing interests show up
  ## within a couple of weeks instead of being drowned by old history.
  var categoryWeights, sourceWeights = initTable[string, float]()
  let nowUnix = now.toUnix()
  for click in clicks:
    let weight = clickWeight(click.time, nowUnix, halfLifeDays)
    if click.category.len > 0: categoryWeights[click.category] = categoryWeights.getOrDefault(click.category) + weight
    if click.source.len > 0: sourceWeights[click.source] = sourceWeights.getOrDefault(click.source) + weight
  result.total = clicks.len
  proc ranked(weights: Table[string, float]): seq[tuple[name: string, n: float]] =
    for name, weight in weights: result.add((name: name, n: weight))
    result.sort(proc(first, second: tuple[name: string, n: float]): int =
      if first.n != second.n: cmp(second.n, first.n) else: cmp(first.name, second.name))
  result.categories = ranked(categoryWeights)
  result.sources = ranked(sourceWeights)

proc loadClicks*(path: string = clicksFile()): seq[ClickEntry] =
  if not fileExists(path): return @[]
  try:
    let root = parseJson(readFile(path))
    if root.kind == JArray:
      for entry in root:
        if entry.kind == JObject and entry.hasKey("title") and entry["title"].kind == JString:
          result.add(ClickEntry(title: entry["title"].str, source: entry{"source"}.getStr(),
                                category: entry{"category"}.getStr(), time: entry{"time"}.getBiggestInt()))
  except CatchableError:
    result = @[]

proc saveClicks*(clicks: seq[ClickEntry], path: string = clicksFile()) =
  createDir(path.parentDir)
  var clicksJson = newJArray()
  for click in clicks:
    clicksJson.add(%*{"title": click.title, "source": click.source, "category": click.category, "time": click.time})
  writeFileAtomic(path, clicksJson.pretty)

# -- explicit feedback: saved / dismissed articles -----------------------------

const MaxStoredSignals* = 300

type SignalEntry* = object
  key*, title*, source*, category*: string   # key = headlineKey of the story's lead
  kind*: SignalKind
  time*: int64

proc signalsFile*(): string = dataDir() / "signals.json"
proc topicsFile*(): string = dataDir() / "topics.json"

proc recordSignal*(signals: var seq[SignalEntry], headline: Headline, kind: SignalKind, now: Time = getTime()) =
  ## Newest first. A story has at most one signal: a later one (save after dismiss) replaces it.
  let key = headlineKey(headline)
  signals.keepItIf(it.key != key)
  signals.insert(SignalEntry(key: key, title: headline.title, source: headline.feedTitle,
                             category: headline.category, kind: kind, time: now.toUnix()), 0)
  if signals.len > MaxStoredSignals: signals.setLen(MaxStoredSignals)

proc dismissedKeys*(signals: seq[SignalEntry]): HashSet[string] =
  result = initHashSet[string]()
  for signal in signals:
    if signal.kind == skDismiss: result.incl(signal.key)

proc signalTitles*(signals: seq[SignalEntry], kind: SignalKind, limit: int): seq[string] =
  ## Titles of the newest `limit` signals of a kind.
  for signal in signals:
    if signal.kind == kind and signal.title notin result:
      result.add(signal.title)
      if result.len >= limit: break

proc loadSignals*(path: string = signalsFile()): seq[SignalEntry] =
  if not fileExists(path): return @[]
  try:
    let root = parseJson(readFile(path))
    if root.kind == JArray:
      for entry in root:
        if entry.kind == JObject and entry{"key"}.getStr().len > 0:
          result.add(SignalEntry(key: entry{"key"}.getStr(), title: entry{"title"}.getStr(), source: entry{"source"}.getStr(),
                                 category: entry{"category"}.getStr(),
                                 kind: (if entry{"kind"}.getStr() == "save": skSave else: skDismiss),
                                 time: entry{"time"}.getBiggestInt()))
  except CatchableError:
    result = @[]

proc saveSignals*(signals: seq[SignalEntry], path: string = signalsFile()) =
  createDir(path.parentDir)
  var signalsJson = newJArray()
  for signal in signals:
    signalsJson.add(%*{"key": signal.key, "title": signal.title, "source": signal.source, "category": signal.category,
                       "kind": (if signal.kind == skSave: "save" else: "dismiss"), "time": signal.time})
  writeFileAtomic(path, signalsJson.pretty)

proc loadTopics*(path: string = topicsFile()): TopicHints =
  ## topics.json: {"user_interests": {"boost_topics": [...], "suppress_topics": [...]}, "updatedAt": n, "pending": n}
  if not fileExists(path): return
  try:
    let root = parseJson(readFile(path))
    let interests = root{"user_interests"}
    for topic in interests{"boost_topics"}.getElems(): result.boost.add(topic.getStr())
    for topic in interests{"suppress_topics"}.getElems(): result.suppress.add(topic.getStr())
    result.updatedAt = root{"updatedAt"}.getBiggestInt()
    result.pending = root{"pending"}.getInt()
  except CatchableError:
    result = TopicHints()

proc saveTopics*(hints: TopicHints, path: string = topicsFile()) =
  createDir(path.parentDir)
  writeFileAtomic(path, (%*{"user_interests": {"boost_topics": hints.boost, "suppress_topics": hints.suppress},
                            "updatedAt": hints.updatedAt, "pending": hints.pending}).pretty)

# -- token usage ----------------------------------------------------------

type UsageDay* = object
  ## Today's API consumption (local date); rolls over at midnight.
  date*: string
  requests*, promptTokens*, cachedTokens*, completionTokens*, embedTokens*: int

proc today(now: Time): string = now.local().format("yyyy-MM-dd")

proc addUsage*(day: var UsageDay, usage: TokenUsage, embedTokens: int = 0, now: Time = getTime()) =
  if day.date != today(now): day = UsageDay(date: today(now))
  inc day.requests
  day.promptTokens += usage.promptTokens
  day.cachedTokens += usage.cachedTokens
  day.completionTokens += usage.completionTokens
  day.embedTokens += embedTokens

proc formatTokens*(tokenCount: int): string =
  if tokenCount < 1000: $tokenCount else: formatFloat(tokenCount.float / 1000, ffDecimal, 1).replace('.', ',') & "k"

proc usageText*(day: UsageDay, now: Time = getTime()): string =
  ## "heute 9,4k Tokens (62 % gecacht)" -- "" when nothing was used today.
  if day.date != today(now) or day.requests == 0: return ""
  let total = day.promptTokens + day.completionTokens + day.embedTokens
  result = "heute " & formatTokens(total) & " Tokens"
  if day.promptTokens > 0 and day.cachedTokens > 0:
    result.add(" (" & $(day.cachedTokens * 100 div day.promptTokens) & " % gecacht)")

proc loadUsage*(path: string = usageFile()): UsageDay =
  if not fileExists(path): return
  try:
    let root = parseJson(readFile(path))
    result = UsageDay(date: root{"date"}.getStr(), requests: root{"requests"}.getInt(), promptTokens: root{"prompt"}.getInt(),
                      cachedTokens: root{"cached"}.getInt(), completionTokens: root{"completion"}.getInt(),
                      embedTokens: root{"embed"}.getInt())
  except CatchableError:
    result = UsageDay()

proc saveUsage*(day: UsageDay, path: string = usageFile()) =
  createDir(path.parentDir)
  writeFileAtomic(path, $(%*{"date": day.date, "requests": day.requests, "prompt": day.promptTokens,
                              "cached": day.cachedTokens, "completion": day.completionTokens,
                              "embed": day.embedTokens}))

# -- feed state -----------------------------------------------------------

proc loadFeedStates*(path: string = feedStateFile()): Table[string, FeedState] =
  result = initTable[string, FeedState]()
  if not fileExists(path): return
  try:
    let root = parseJson(readFile(path))
    if root.kind != JObject: return
    for url, stateNode in root:
      if stateNode.kind != JObject: continue
      var state = defaultFeedState()
      if stateNode.hasKey("etag") and stateNode["etag"].kind == JString: state.etag = stateNode["etag"].str
      if stateNode.hasKey("lastModified") and stateNode["lastModified"].kind == JString: state.lastModified = stateNode["lastModified"].str
      var counts: array[4, int]
      for countIndex, key in ["noChange", "errors", "notFound", "status"]:
        if stateNode.hasKey(key) and stateNode[key].kind == JInt: counts[countIndex] = stateNode[key].getInt()
      state.consecutiveNoChangeCount = counts[0]; state.consecutiveErrorCount = counts[1]
      state.consecutive404Count = counts[2]; state.lastStatus = counts[3]
      proc timeAt(key: string, fallback: Time): Time =
        if stateNode.hasKey(key) and stateNode[key].kind == JInt: fromUnix(stateNode[key].getBiggestInt()) else: fallback
      state.lastCheckedAt = timeAt("checked", state.lastCheckedAt)
      state.lastSuccessAt = timeAt("success", state.lastSuccessAt)
      state.nextEligibleCheck = timeAt("next", state.nextEligibleCheck)
      if stateNode.hasKey("disabled") and stateNode["disabled"].kind == JBool: state.disabled = stateNode["disabled"].getBool()
      result[url] = state
  except CatchableError:
    result.clear()

proc saveFeedStates*(states: Table[string, FeedState], path: string = feedStateFile()) =
  createDir(path.parentDir)
  var root = newJObject()
  for url, state in states:
    root[url] = %*{"etag": state.etag, "lastModified": state.lastModified,
                   "noChange": state.consecutiveNoChangeCount, "errors": state.consecutiveErrorCount,
                   "notFound": state.consecutive404Count, "status": state.lastStatus,
                   "checked": state.lastCheckedAt.toUnix(), "success": state.lastSuccessAt.toUnix(),
                   "next": state.nextEligibleCheck.toUnix(), "disabled": state.disabled}
  writeFileAtomic(path, root.pretty)

# -- merging fetched items into the board ---------------------------------

proc updateFeedRanks*(board: var seq[Headline], fetched: seq[Headline], now: Time = getTime()) =
  ## Known articles are not merged again, so their place in the feed is refreshed here from the items
  ## just fetched: `feedPos` follows the feed, `topSince` starts when an article enters the first
  ## EditorialKeepSlots places and is cleared when it leaves them. Articles not in `fetched` keep theirs.
  var positions = initTable[string, int]()
  for item in fetched: positions[headlineKey(item)] = item.feedPos
  for headline in board.mitems:
    let key = headlineKey(headline)
    if not positions.hasKey(key): continue
    headline.feedPos = positions[key]
    if headline.feedPos in 1 .. EditorialKeepSlots:
      if headline.topSince == 0: headline.topSince = now.toUnix()
    else:
      headline.topSince = 0

proc mergeNew*(board: var seq[Headline], fetched: seq[Headline], seen: var Table[string, int64],
               feeds: FeedsConfig, now: Time = getTime(), minTeaserChars: int = 0): seq[int] =
  ## Adds only articles whose key isn't in `seen` (or already on the board),
  ## stamping source name/category from feeds.json and firstSeenTime. Returns
  ## the board indices of the new articles. Near-duplicates of existing articles
  ## are added already clustered (`clusterOf` set) and are never sent to the AI;
  ## advertising and description-less podcast episodes are classified locally (junk.nim).
  var have = initHashSet[string]()
  var boardFingerprints: seq[Fingerprint]
  for existing in board:
    have.incl headlineKey(existing)
    boardFingerprints.add(fingerprint(existing))
  for item in fetched:
    let key = headlineKey(item)
    if key in have or item.title.len == 0: continue
    if seen.hasKey(key):
      continue # seen before but aged out of the cache: don't resurrect it
    var headline = item
    headline.summary = stripPaywallBoilerplate(stripPlaceholder(headline.summary))
    headline.body = stripPaywallBoilerplate(stripPlaceholder(headline.body))   # "Lesen Sie weiter mit Abo" is not a summary
    if minTeaserChars > 0 and headline.summary.len < minTeaserChars:
      seen[key] = now.toUnix()   # optional hard filter: remembered, so it is not re-examined every refresh
      continue
    let feed = feeds.feedFor(headline.feedUrl)
    if feed.name.len > 0: headline.feedTitle = feed.name
    # the category is assigned by the AI (the feed's own category field is ignored)
    headline.firstSeenTime = now
    if headline.feedPos in 1 .. EditorialKeepSlots: headline.topSince = now.toUnix()
    seen[key] = now.toUnix()
    have.incl key
    case judge(headline)   # locally decided: never sent to the AI
    of jkAdvertising:       # hidden by the view (content type "sponsored")
      headline.contentType = "sponsored"; headline.aiDone = true; headline.score = 1
    of jkPodcastNoContent:  # a podcast episode without description: low-value roundup (capped)
      headline.contentType = "roundup"; headline.aiDone = true; headline.score = 3
    of jkKeep: discard
    # near-duplicate of an article already on the board (agency copy)? Fold it into
    # that story right away: no AI call needed, it also works with the AI off.
    let newFingerprint = fingerprint(headline)
    for boardIndex in 0 ..< boardFingerprints.len:
      if nearDuplicate(newFingerprint, boardFingerprints[boardIndex]):
        headline.clusterOf = headlineKey(board[leadIndex(board, keyIndex(board), boardIndex)])
        break
    boardFingerprints.add(newFingerprint)
    board.add(headline)
    result.add(board.high)
