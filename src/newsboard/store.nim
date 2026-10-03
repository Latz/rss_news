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
    let n = parseJson(text)
    if n.kind == JObject:
      for k, v in n:
        if v.kind == JInt: result[k] = v.getBiggestInt()
  except CatchableError:
    result.clear()

proc trimSeen*(seen: Table[string, int64], cap: int = MaxSeenKeys): Table[string, int64] =
  ## Keeps the `cap` most recently seen keys.
  if seen.len <= cap: return seen
  var entries: seq[(string, int64)]
  for k, v in seen: entries.add((k, v))
  entries.sort(proc(a, b: (string, int64)): int = cmp(b[1], a[1]))
  result = initTable[string, int64]()
  for i in 0 ..< cap: result[entries[i][0]] = entries[i][1]

proc loadSeen*(path: string = seenFile()): Table[string, int64] =
  if fileExists(path):
    try: return parseSeen(readFile(path))
    except CatchableError: discard
  initTable[string, int64]()

proc saveSeen*(seen: Table[string, int64], path: string = seenFile()) =
  createDir(path.parentDir)
  var n = newJObject()
  for k, v in trimSeen(seen): n[k] = %v
  writeFileAtomic(path, n.pretty)

# -- article cache --------------------------------------------------------

proc toJson*(h: Headline): JsonNode =
  %*{"title": h.title, "link": h.link, "summary": h.summary, "feedTitle": h.feedTitle,
     "published": h.published, "publishedTime": h.publishedTime.toUnix(), "guid": h.guid,
     "feedUrl": h.feedUrl, "category": h.category, "firstSeen": h.firstSeenTime.toUnix(),
     "aiDone": h.aiDone, "aiTries": h.aiTries, "score": h.score, "aiSummary": h.aiSummary,
     "heroTitle": h.heroTitle, "reasoning": h.reasoning, "clusterOf": h.clusterOf, "timeless": h.timeless,
     "contentType": h.contentType, "emb": h.emb}

proc headlineFromJson*(n: JsonNode): Headline =
  proc s(key: string): string =
    if n.hasKey(key) and n[key].kind == JString: n[key].str else: ""
  proc i(key: string): int =
    if n.hasKey(key) and n[key].kind == JInt: n[key].getInt() else: 0
  result = Headline(title: s("title"), link: s("link"), summary: s("summary"),
                    feedTitle: s("feedTitle"), published: s("published"), guid: s("guid"),
                    feedUrl: s("feedUrl"), category: s("category"), aiSummary: s("aiSummary"),
                    heroTitle: s("heroTitle"), reasoning: s("reasoning"), clusterOf: s("clusterOf"), contentType: s("contentType"),
                    publishedTime: fromUnix(i("publishedTime")), firstSeenTime: fromUnix(i("firstSeen")),
                    aiTries: i("aiTries"), score: i("score"))
  if n.hasKey("emb") and n["emb"].kind == JArray:
    for x in n["emb"]:
      if x.kind == JInt: result.emb.add(int16(clamp(x.getInt(), -10000, 10000)))
  result.timeless = n.hasKey("timeless") and n["timeless"].kind == JBool and n["timeless"].getBool()
  result.aiDone = n.hasKey("aiDone") and n["aiDone"].kind == JBool and n["aiDone"].getBool()

proc loadArticles*(path: string = articlesFile()): seq[Headline] =
  if not fileExists(path): return @[]
  try:
    let n = parseJson(readFile(path))
    if n.kind == JArray:
      for item in n:
        if item.kind == JObject:
          let h = headlineFromJson(item)
          if h.title.len > 0: result.add(h)
  except CatchableError:
    result = @[]

proc newestFirst*(items: seq[Headline]): seq[Headline] =
  result = items
  result.sort(proc(a, b: Headline): int = cmp(b.displayTime().toUnix(), a.displayTime().toUnix()))

proc saveArticles*(items: seq[Headline], path: string = articlesFile()) =
  createDir(path.parentDir)
  var kept = newestFirst(items)
  if kept.len > MaxStoredArticles: kept.setLen(MaxStoredArticles)
  var arr = newJArray()
  for h in kept: arr.add(toJson(h))
  writeFileAtomic(path, arr.pretty)

# -- click log ------------------------------------------------------------

const
  MaxStoredClicks* = 200
  ClickHalfLifeDays* = 14.0   # a click counts half as much after this many days

type ClickEntry* = object
  title*, source*, category*: string
  time*: int64

proc recordClick*(clicks: var seq[ClickEntry], h: Headline, now: Time = getTime()) =
  ## Newest first; clicking the same article again just moves it to the front.
  clicks.keepItIf(it.title != h.title)
  clicks.insert(ClickEntry(title: h.title, source: h.feedTitle, category: h.category,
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
  var cats, srcs = initTable[string, float]()
  let nowUnix = now.toUnix()
  for c in clicks:
    let w = clickWeight(c.time, nowUnix, halfLifeDays)
    if c.category.len > 0: cats[c.category] = cats.getOrDefault(c.category) + w
    if c.source.len > 0: srcs[c.source] = srcs.getOrDefault(c.source) + w
  result.total = clicks.len
  proc ranked(t: Table[string, float]): seq[tuple[name: string, n: float]] =
    for k, v in t: result.add((name: k, n: v))
    result.sort(proc(a, b: tuple[name: string, n: float]): int =
      if a.n != b.n: cmp(b.n, a.n) else: cmp(a.name, b.name))
  result.categories = ranked(cats)
  result.sources = ranked(srcs)

proc loadClicks*(path: string = clicksFile()): seq[ClickEntry] =
  if not fileExists(path): return @[]
  try:
    let n = parseJson(readFile(path))
    if n.kind == JArray:
      for e in n:
        if e.kind == JObject and e.hasKey("title") and e["title"].kind == JString:
          result.add(ClickEntry(title: e["title"].str, source: e{"source"}.getStr(),
                                category: e{"category"}.getStr(), time: e{"time"}.getBiggestInt()))
  except CatchableError:
    result = @[]

proc saveClicks*(clicks: seq[ClickEntry], path: string = clicksFile()) =
  createDir(path.parentDir)
  var arr = newJArray()
  for c in clicks:
    arr.add(%*{"title": c.title, "source": c.source, "category": c.category, "time": c.time})
  writeFileAtomic(path, arr.pretty)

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

proc formatTokens*(n: int): string =
  if n < 1000: $n else: formatFloat(n.float / 1000, ffDecimal, 1).replace('.', ',') & "k"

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
    let n = parseJson(readFile(path))
    result = UsageDay(date: n{"date"}.getStr(), requests: n{"requests"}.getInt(), promptTokens: n{"prompt"}.getInt(),
                      cachedTokens: n{"cached"}.getInt(), completionTokens: n{"completion"}.getInt(),
                      embedTokens: n{"embed"}.getInt())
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
    let n = parseJson(readFile(path))
    if n.kind != JObject: return
    for url, v in n:
      if v.kind != JObject: continue
      var st = defaultFeedState()
      if v.hasKey("etag") and v["etag"].kind == JString: st.etag = v["etag"].str
      if v.hasKey("lastModified") and v["lastModified"].kind == JString: st.lastModified = v["lastModified"].str
      var counts: array[4, int]
      for idx, key in ["noChange", "errors", "notFound", "status"]:
        if v.hasKey(key) and v[key].kind == JInt: counts[idx] = v[key].getInt()
      st.consecutiveNoChangeCount = counts[0]; st.consecutiveErrorCount = counts[1]
      st.consecutive404Count = counts[2]; st.lastStatus = counts[3]
      proc at(key: string, dflt: Time): Time =
        if v.hasKey(key) and v[key].kind == JInt: fromUnix(v[key].getBiggestInt()) else: dflt
      st.lastCheckedAt = at("checked", st.lastCheckedAt)
      st.lastSuccessAt = at("success", st.lastSuccessAt)
      st.nextEligibleCheck = at("next", st.nextEligibleCheck)
      if v.hasKey("disabled") and v["disabled"].kind == JBool: st.disabled = v["disabled"].getBool()
      result[url] = st
  except CatchableError:
    result.clear()

proc saveFeedStates*(states: Table[string, FeedState], path: string = feedStateFile()) =
  createDir(path.parentDir)
  var n = newJObject()
  for url, st in states:
    n[url] = %*{"etag": st.etag, "lastModified": st.lastModified,
                "noChange": st.consecutiveNoChangeCount, "errors": st.consecutiveErrorCount,
                "notFound": st.consecutive404Count, "status": st.lastStatus,
                "checked": st.lastCheckedAt.toUnix(), "success": st.lastSuccessAt.toUnix(),
                "next": st.nextEligibleCheck.toUnix(), "disabled": st.disabled}
  writeFileAtomic(path, n.pretty)

# -- merging fetched items into the board ---------------------------------

proc mergeNew*(board: var seq[Headline], fetched: seq[Headline], seen: var Table[string, int64],
               feeds: FeedsConfig, now: Time = getTime(), minTeaserChars: int = 0): seq[int] =
  ## Adds only articles whose key isn't in `seen` (or already on the board),
  ## stamping source name/category from feeds.json and firstSeenTime. Returns
  ## the board indices of the new articles. Near-duplicates of existing articles
  ## are added already clustered (`clusterOf` set) and are never sent to the AI;
  ## advertising and description-less podcast episodes are classified locally (junk.nim).
  var have = initHashSet[string]()
  var prints: seq[Fingerprint]
  for h in board:
    have.incl headlineKey(h)
    prints.add(fingerprint(h))
  for item in fetched:
    let key = headlineKey(item)
    if key in have or item.title.len == 0: continue
    if seen.hasKey(key):
      continue # seen before but aged out of the cache: don't resurrect it
    var h = item
    h.summary = stripPaywallBoilerplate(h.summary)   # "Lesen Sie weiter mit Abo" is not a summary
    if minTeaserChars > 0 and h.summary.len < minTeaserChars:
      seen[key] = now.toUnix()   # optional hard filter: remembered, so it is not re-examined every refresh
      continue
    let feed = feeds.feedFor(h.feedUrl)
    if feed.name.len > 0: h.feedTitle = feed.name
    h.category = feed.category
    h.firstSeenTime = now
    seen[key] = now.toUnix()
    have.incl key
    case judge(h)   # locally decided: never sent to the AI
    of jkAdvertising:       # hidden by the view (content type "sponsored")
      h.contentType = "sponsored"; h.aiDone = true; h.score = 1
    of jkPodcastNoContent:  # a podcast episode without description: low-value roundup (capped)
      h.contentType = "roundup"; h.aiDone = true; h.score = 3
    of jkKeep: discard
    # near-duplicate of an article already on the board (agency copy)? Fold it into
    # that story right away: no AI call needed, it also works with the AI off.
    let fp = fingerprint(h)
    for j in 0 ..< prints.len:
      if nearDuplicate(fp, prints[j]):
        h.clusterOf = headlineKey(board[leadIndex(board, keyIndex(board), j)])
        break
    prints.add(fp)
    board.add(h)
    result.add(board.high)
