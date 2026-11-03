## State / DB: everything that must survive a restart, as small JSON files in
## the data dir.
##   seen.json       articleKey -> unix time first seen (dedup; capped, oldest dropped)
##   articles.json   the newest articles incl. AI results, so a restart neither
##                   empties the board nor re-sends rated articles to the AI
##   feedstate.json  per-feed ETag/Last-Modified/backoff state

import std/[json, os, tables, times, algorithm, sets, sequtils, math, strutils]
import feedcore/atomicwrite
from feedcore/statestore as feedstates import nil
from feedcore/seenstore as feedseen import nil
import ./model, ./dedup, ./config, ./junk, ./i18n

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
  for key, seenAt in feedseen.parseSeen(text): result[key] = seenAt

proc trimSeen*(seen: Table[string, int64], cap: int = MaxSeenKeys): Table[string, int64] =
  ## Keeps the `cap` most recently seen keys.
  for key, seenAt in feedseen.trimSeen(seen, cap): result[key] = seenAt

proc loadSeen*(path: string = seenFile()): Table[string, int64] =
  for key, seenAt in feedseen.loadSeen(path): result[key] = seenAt

proc saveSeen*(seen: Table[string, int64], path: string = seenFile()) =
  feedseen.saveSeen(seen, path, MaxSeenKeys)

# -- article cache --------------------------------------------------------

proc toJson*(headline: Headline): JsonNode =
  %*{"title": headline.title, "link": headline.link, "summary": headline.summary, "body": headline.body, "imageUrl": headline.imageUrl, "feedPos": headline.feedPos, "topSince": headline.topSince,
     "feedTitle": headline.feedTitle, "author": headline.author,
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
                    feedTitle: stringOf("feedTitle"), author: stringOf("author"), published: stringOf("published"), guid: stringOf("guid"),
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
  result.sort(proc(left, right: Headline): int = cmp(right.displayTime().toUnix(), left.displayTime().toUnix()))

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

# -- the AI's past ratings: what the local ranking learns title words from --------

const MaxStoredRatings* = 3000   # ~2 days of a busy feed list; the board itself keeps only MaxStoredArticles

type RatingSample* = object
  title*, source*: string
  score*: int

proc ratingsFile*(): string = dataDir() / "ratings.json"

proc recordRatings*(samples: var seq[RatingSample], board: seq[Headline]): bool =
  ## Adds the board's AI-rated stories that are not in `samples` yet (newest first, capped), so the learned
  ## ranking outlives the board: with the AI off, rated stories leave the board within hours. True if any was added.
  var known = initHashSet[string]()
  for sample in samples: known.incl sample.title
  var fresh: seq[RatingSample]
  for headline in board:   # newest first
    if headline.aiDone and headline.score > 0 and headline.contentType != "sponsored" and headline.title notin known:
      known.incl headline.title
      fresh.add RatingSample(title: headline.title, source: headline.feedTitle, score: headline.score)
  if fresh.len == 0: return false
  samples.insert(fresh, 0)
  if samples.len > MaxStoredRatings: samples.setLen(MaxStoredRatings)
  true

proc loadRatings*(path: string = ratingsFile()): seq[RatingSample] =
  if not fileExists(path): return @[]
  try:
    let root = parseJson(readFile(path))
    if root.kind == JArray:
      for entry in root:
        if entry.kind == JObject and entry{"title"}.getStr().len > 0 and entry{"score"}.getInt() > 0:
          result.add RatingSample(title: entry["title"].str, source: entry{"source"}.getStr(), score: entry["score"].getInt())
  except CatchableError:
    result = @[]

proc saveRatings*(samples: seq[RatingSample], path: string = ratingsFile()) =
  createDir(path.parentDir)
  var ratingsJson = newJArray()
  for sample in samples: ratingsJson.add(%*{"title": sample.title, "source": sample.source, "score": sample.score})
  writeFileAtomic(path, $ratingsJson)   # compact: up to MaxStoredRatings lines are read at every start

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
  if tokenCount < 1000: return $tokenCount
  let thousands = formatFloat(tokenCount.float / 1000, ffDecimal, 1)
  thousands.replace(".", decimalSeparator()) & "k"

proc usageText*(day: UsageDay, now: Time = getTime()): string =
  ## "heute 9,4k Tokens (62 % gecacht)" / "today 9.4k tokens (62 % cached)" -- "" when nothing was used today.
  if day.date != today(now) or day.requests == 0: return ""
  let total = day.promptTokens + day.completionTokens + day.embedTokens
  if day.promptTokens > 0 and day.cachedTokens > 0:
    trf("today {0} tokens ({1} % cached)", formatTokens(total), day.cachedTokens * 100 div day.promptTokens)
  else:
    trf("today {0} tokens", formatTokens(total))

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
  feedstates.loadFeedStates(path)

proc saveFeedStates*(states: Table[string, FeedState], path: string = feedStateFile()) =
  feedstates.saveFeedStates(states, path)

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

type MergeIndex* = object
  ## What `mergeNew` compares new articles with: the board's keys and fingerprints. Built once and kept
  ## current while articles are added, so a merge in slices does not fingerprint the whole board per slice.
  ## Valid while the board is only appended to (re-sorting or cutting it needs a new one).
  have: HashSet[string]
  prints: NearDuplicateIndex
  byKey: Table[string, int]   # headlineKey -> board index
  size: int                   # board length the index covers

proc initMergeIndex*(board: seq[Headline]): MergeIndex =
  result.have = initHashSet[string]()
  result.byKey = initTable[string, int]()
  for index, existing in board:
    let key = headlineKey(existing)
    result.have.incl key
    if not result.byKey.hasKey(key): result.byKey[key] = index
    result.prints.add(fingerprintOf(existing)[])
  result.size = board.len

proc covers*(index: MergeIndex, board: seq[Headline]): bool =
  ## Cheap guard: the board has not grown or shrunk behind the index's back.
  index.size == board.len

proc mergeNew*(board: var seq[Headline], index: var MergeIndex, fetched: seq[Headline], seen: var Table[string, int64],
               feeds: FeedsConfig, now: Time = getTime(), minTeaserChars: int = 0): seq[int] =
  ## Adds only articles whose key isn't in `seen` (or already on the board),
  ## stamping source name/category from feeds.json and firstSeenTime. Returns
  ## the board indices of the new articles. Near-duplicates of existing articles
  ## are added already clustered (`clusterOf` set) and are never sent to the AI;
  ## advertising and description-less podcast episodes are classified locally (junk.nim).
  ## `index` must cover `board` (initMergeIndex) and is kept current.
  for item in fetched:
    let key = headlineKey(item)
    if key in index.have:
      # an article cached before bylines were kept gets its author on the next delivery
      let known = index.byKey.getOrDefault(key, -1)
      if known >= 0 and item.author.len > 0 and board[known].author.len == 0: board[known].author = item.author
      continue
    if item.title.len == 0: continue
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
    # the feed's <category> (toHeadline), else the feeds.json category; the AI replaces it when it rates the article
    if headline.category.len == 0: headline.category = feedCategory(@[feed.category])
    headline.firstSeenTime = now
    if headline.feedPos in 1 .. EditorialKeepSlots: headline.topSince = now.toUnix()
    seen[key] = now.toUnix()
    index.have.incl key
    case judge(headline)   # locally decided: never sent to the AI
    of jkAdvertising:       # hidden by the view (content type "sponsored")
      headline.contentType = "sponsored"; headline.aiDone = true; headline.score = 1
    of jkPodcastNoContent:  # a podcast episode without description: low-value roundup (capped)
      headline.contentType = "roundup"; headline.aiDone = true; headline.score = 3
    of jkKeep: discard
    # near-duplicate of an article already on the board (agency copy)? Fold it into
    # that story right away: no AI call needed, it also works with the AI off.
    let newFingerprint = fingerprintOf(headline)
    let duplicateOf = index.prints.firstNearDuplicate(newFingerprint[])
    if duplicateOf >= 0: headline.clusterOf = headlineKey(board[leadIndex(board, index.byKey, duplicateOf)])
    index.prints.add(newFingerprint[])
    if not index.byKey.hasKey(key): index.byKey[key] = board.len
    rememberTexts(headline)
    board.add(headline)
    result.add(board.high)
  index.size = board.len

proc mergeNew*(board: var seq[Headline], fetched: seq[Headline], seen: var Table[string, int64],
               feeds: FeedsConfig, now: Time = getTime(), minTeaserChars: int = 0): seq[int] =
  ## mergeNew in one go (builds the index for this call).
  var index = initMergeIndex(board)
  mergeNew(board, index, fetched, seen, feeds, now, minTeaserChars)
