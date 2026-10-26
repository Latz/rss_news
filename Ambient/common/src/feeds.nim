## Fetching and parsing through feedcore (common/feedcore), headline cleanup and clustering.
import std/[strutils, sets, algorithm, times, tables, sequtils]
from std/unicode import Rune, toUTF8
import feedcore/[http, parser, fetcher, statestore]
import types

# ---------------------------------------------------------------- text utils

proc decodeEntities*(text: string): string =
  if '&' notin text: return text
  result = newStringOfCap(text.len)
  var i = 0
  while i < text.len:
    if text[i] == '&':
      let semi = text.find(';', i + 1)
      if semi > i and semi - i <= 10:
        let ent = text[i + 1 ..< semi]
        var done = true
        case ent
        of "amp": result.add '&'
        of "lt": result.add '<'
        of "gt": result.add '>'
        of "quot": result.add '"'
        of "apos": result.add '\''
        of "nbsp": result.add ' '
        of "hellip": result.add "…"
        of "ndash": result.add "–"
        of "mdash": result.add "—"
        else:
          if ent.len > 1 and ent[0] == '#':
            try:
              let code = if ent[1] in {'x', 'X'}: parseHexInt(ent[2 .. ^1])
                         else: parseInt(ent[1 .. ^1])
              result.add Rune(code).toUTF8
            except ValueError:
              done = false
          else:
            done = false
        if done:
          i = semi + 1
          continue
    result.add text[i]
    inc i

proc stripTags*(text: string): string =
  result = newStringOfCap(text.len)
  var i = 0
  while i < text.len:
    if text[i] == '<' and i + 1 < text.len and (text[i + 1].isAlphaAscii or text[i + 1] in {'/', '!'}):
      let endPos = text.find('>', i)
      if endPos < 0: break
      i = endPos + 1
      result.add ' '
    else:
      result.add text[i]
      inc i

proc collapseWs*(text: string): string =
  var prevSpace = true
  for character in text:
    if character in {' ', '\t', '\r', '\n', '\xA0'}:
      if not prevSpace: result.add ' '
      prevSpace = true
    else:
      result.add character
      prevSpace = false
  result.strip

proc unwrapCdata(text: string): string =
  let trimmed = text.strip
  if trimmed.startsWith("<![CDATA[") and trimmed.endsWith("]]>"):
    trimmed[9 ..< trimmed.len - 3]
  else: text

proc cleanText*(raw: string): string =
  collapseWs(decodeEntities(stripTags(decodeEntities(unwrapCdata(raw)))))

proc summarize*(raw: string, title = "", maxChars = 170): string =
  ## Local extractive teaser: first two sentences of the cleaned description.
  var cleaned = cleanText(raw)
  if cleaned.startsWith(title) and title.len > 0: cleaned = cleaned[title.len .. ^1].strip(chars = {' ', ':', '-'})
  if cleaned.len == 0: return ""
  var sentences = 0
  var cut = cleaned.len
  var i = 0
  while i < cleaned.len:
    if cleaned[i] in {'.', '!', '?'} and (i + 1 >= cleaned.len or cleaned[i + 1] == ' ') and i > 12:
      inc sentences
      if sentences == 2:
        cut = i + 1
        break
    inc i
  result = cleaned[0 ..< cut]
  if result.len > maxChars:
    var limit = maxChars
    while limit > maxChars div 2 and result[limit] != ' ': dec limit
    result = result[0 ..< limit].strip(chars = {' ', ',', ';', ':'}) & "…"

proc priorityFromTitle*(title: string): PriorityLevel =
  let lowered = title.toLowerAscii
  if "eilmeldung" in lowered or "breaking" in lowered or "+++" in lowered or lowered.startsWith("live:"): plBreaking
  else: plNormal

proc toHeadline*(item: FeedItem, publisher: string, nowT: int64, h: var HeadlineItem): bool =
  ## One feedcore item -> headline; only items with a title and an http(s) link are kept.
  let title = cleanText(item.title)
  let link = item.link.strip
  if title.len == 0 or not (link.startsWith("http://") or link.startsWith("https://")): return false
  var date = item.publishedTime.toUnix
  if date <= 0 or date > nowT + 3600: date = nowT
  h = HeadlineItem(
    id: link, title: title, summary: summarize(if item.summary.len > 0: item.summary else: item.body, title), url: link,
    publisher: publisher, pubTime: date, priority: priorityFromTitle(title),
    publishers: @[publisher])
  true

proc parseFeed*(raw: string, publisher: string, nowT: int64): seq[HeadlineItem] =
  ## feedcore parses (charset, XML repair, RSS/Atom/JSON Feed); only items with an http(s) link are kept.
  let parsed = parser.parseFeed(raw)
  if not parsed.ok: return
  for item in parsed.items:
    var h: HeadlineItem
    if toHeadline(item, publisher, nowT, h): result.add h

# ---------------------------------------------------------------- clustering

proc tokens(t: string): HashSet[string] =
  for w in t.toLowerAscii.split({' ', ',', '.', ':', ';', '-', '"', '\'', '?', '!', '(', ')', '|', '/'}):
    if w.len >= 4: result.incl w

proc jaccard(first, second: HashSet[string]): float =
  if first.len == 0 or second.len == 0: return 0
  let inter = (first * second).len
  inter / (first.len + second.len - inter)

proc mergeClusters*(items: seq[HeadlineItem], nowT: int64): seq[HeadlineItem] =
  ## Drops duplicate URLs and folds near-identical titles from different
  ## publishers into one item (priority -> plHigh, all publishers listed).
  var sorted = items
  sorted.sort(proc(left, right: HeadlineItem): int = cmp(right.pubTime, left.pubTime))
  var toks: seq[HashSet[string]]
  var seen = initHashSet[string]()
  for item in sorted:
    if nowT - item.pubTime > 48 * 3600 or item.id in seen: continue
    seen.incl item.id
    let titleTokens = tokens(item.title)
    var merged = false
    for i in 0 ..< result.len:
      if jaccard(titleTokens, toks[i]) >= 0.5:
        if item.publisher notin result[i].publishers:
          result[i].publishers.add item.publisher
        if result[i].priority < plHigh: result[i].priority = plHigh
        merged = true
        break
    if not merged:
      result.add item
      toks.add titleTokens
    if result.len >= 200: break
  for item in result.mitems:
    if item.priority == plNormal and nowT - item.pubTime > 24 * 3600: item.priority = plLow

# ---------------------------------------------------------------- fetching (feedcore)

proc fetchUrl*(session: HttpSession, url: string): string =
  ## Returns "" on any failure.
  try:
    let response = httpGet(session, url, 15000)
    if response.statusCode == 200: response.body else: ""
  except CatchableError: ""

proc loadAll*(feeds: seq[FeedSource], nowT: int64): seq[HeadlineItem] =
  ## One blocking pass over all feeds on one session (no schedule, no state); the apps use `OwnFetch` below instead.
  var all: seq[HeadlineItem]
  let session = openSession("GlanceNews/1.0")
  defer: closeSession(session)
  for feed in feeds:
    let body = fetchUrl(session, feed.url)
    if body.len > 0: all.add parseFeed(body, feed.name, nowT)
  mergeClusters(all, nowT)

# ---------------------------------------------------------------- own fetching (feedcore fetcher)

type OwnFetch* = object
  ## The own fetching when no feeddaemon delivers: feedcore's fetcher keeps a schedule, a backoff and the HTTP
  ## validators per feed (`states`, saved in `statePath`); `lastGood` is what each feed returned last, so a feed that
  ## is not due, answered 304 or failed this cycle keeps its headlines.
  statePath*: string
  states: Table[string, FeedState]
  lastGood: Table[string, seq[FeedItem]]
  loaded: bool

proc startOwnFetch*(feed: var OwnFetch, feeds: seq[FeedSource], refreshMin: int, bypassSchedule: bool,
                    notify: NotifyProc, context: int): bool =
  ## Starts one cycle over all feeds; `notify(context)` is called on the fetch thread when it is done, then the UI
  ## thread calls `collectOwnFetch`. `bypassSchedule` (manual refresh, mode change): fetch every feed now.
  ## False while the previous cycle has not been collected.
  if not feed.loaded:
    feed.states = loadFeedStates(feed.statePath)
    feed.loaded = true
  let urls = feeds.mapIt(it.url)
  let policy = FetchPolicy(timeoutSec: 15, maxItemsPerFeed: 100, maxAgeSeconds: 0, bypassSchedule: bypassSchedule,
    bypassDisabled: bypassSchedule, notFoundThreshold: DefaultNotFoundThreshold,
    baseIntervalSec: max(refreshMin, 1) * 60, userAgent: "GlanceNews/1.0", maxWorkers: 6, jitterPercent: 10)
  fetchAllAsync(urls, withoutConditionalForUncached(feed.states, urls, feed.lastGood), initHashSet[string](),
                policy, notify, context)

proc headlinesFromResults*(feeds: seq[FeedSource], results: seq[FeedResult],
                           lastGood: var Table[string, seq[FeedItem]], nowT: int64): seq[HeadlineItem] =
  ## All feeds' headlines of this cycle (cached ones for feeds that were not fetched), clustered.
  let merged = mergeFetchResults(feeds.mapIt(it.url), results, lastGood)
  var all: seq[HeadlineItem]
  for i, mergedItem in merged:
    if i >= feeds.len: break
    for item in mergedItem.items:
      var h: HeadlineItem
      if toHeadline(item, feeds[i].name, nowT, h): all.add h
  mergeClusters(all, nowT)

proc collectOwnFetch*(feed: var OwnFetch, feeds: seq[FeedSource], nowT: int64): tuple[ready: bool, items: seq[HeadlineItem]] =
  ## Call when notified. `ready` is false while the cycle still runs.
  let (ready, results) = pollResults()
  if not ready: return
  result.ready = true
  for fetched in results: feed.states[fetched.url] = fetched.newState
  result.items = headlinesFromResults(feeds, results, feed.lastGood, nowT)
  feed.states = pruneFeedStates(feed.states, feeds.mapIt(it.url))
  saveFeedStates(feed.states, feed.statePath)
