## Fetching and parsing through feedcore (common/feedcore), headline cleanup and clustering.
import std/[strutils, sets, algorithm, times]
from std/unicode import Rune, toUTF8
import feedcore/[http, parser]
import types

# ---------------------------------------------------------------- text utils

proc decodeEntities*(s: string): string =
  if '&' notin s: return s
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i + 1)
      if semi > i and semi - i <= 10:
        let ent = s[i + 1 ..< semi]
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
    result.add s[i]
    inc i

proc stripTags*(s: string): string =
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '<' and i + 1 < s.len and (s[i + 1].isAlphaAscii or s[i + 1] in {'/', '!'}):
      let e = s.find('>', i)
      if e < 0: break
      i = e + 1
      result.add ' '
    else:
      result.add s[i]
      inc i

proc collapseWs*(s: string): string =
  var prevSpace = true
  for c in s:
    if c in {' ', '\t', '\r', '\n', '\xA0'}:
      if not prevSpace: result.add ' '
      prevSpace = true
    else:
      result.add c
      prevSpace = false
  result.strip

proc unwrapCdata(s: string): string =
  let t = s.strip
  if t.startsWith("<![CDATA[") and t.endsWith("]]>"):
    t[9 ..< t.len - 3]
  else: s

proc cleanText*(raw: string): string =
  collapseWs(decodeEntities(stripTags(decodeEntities(unwrapCdata(raw)))))

proc summarize*(raw: string, title = "", maxChars = 170): string =
  ## Local extractive teaser: first two sentences of the cleaned description.
  var t = cleanText(raw)
  if t.startsWith(title) and title.len > 0: t = t[title.len .. ^1].strip(chars = {' ', ':', '-'})
  if t.len == 0: return ""
  var sentences = 0
  var cut = t.len
  var i = 0
  while i < t.len:
    if t[i] in {'.', '!', '?'} and (i + 1 >= t.len or t[i + 1] == ' ') and i > 12:
      inc sentences
      if sentences == 2:
        cut = i + 1
        break
    inc i
  result = t[0 ..< cut]
  if result.len > maxChars:
    var e = maxChars
    while e > maxChars div 2 and result[e] != ' ': dec e
    result = result[0 ..< e].strip(chars = {' ', ',', ';', ':'}) & "…"

proc priorityFromTitle*(t: string): PriorityLevel =
  let l = t.toLowerAscii
  if "eilmeldung" in l or "breaking" in l or "+++" in l or l.startsWith("live:"): plBreaking
  else: plNormal

proc parseFeed*(raw: string, publisher: string, nowT: int64): seq[HeadlineItem] =
  ## feedcore parses (charset, XML repair, RSS/Atom/JSON Feed); only items with an http(s) link are kept.
  let parsed = parser.parseFeed(raw)
  if not parsed.ok: return
  for it in parsed.items:
    let title = cleanText(it.title)
    let link = it.link.strip
    if title.len == 0 or not (link.startsWith("http://") or link.startsWith("https://")): continue
    var date = it.publishedTime.toUnix
    if date <= 0 or date > nowT + 3600: date = nowT
    result.add HeadlineItem(
      id: link, title: title, summary: summarize(if it.summary.len > 0: it.summary else: it.body, title), url: link,
      publisher: publisher, pubTime: date, priority: priorityFromTitle(title),
      publishers: @[publisher])

# ---------------------------------------------------------------- clustering

proc tokens(t: string): HashSet[string] =
  for w in t.toLowerAscii.split({' ', ',', '.', ':', ';', '-', '"', '\'', '?', '!', '(', ')', '|', '/'}):
    if w.len >= 4: result.incl w

proc jaccard(a, b: HashSet[string]): float =
  if a.len == 0 or b.len == 0: return 0
  let inter = (a * b).len
  inter / (a.len + b.len - inter)

proc mergeClusters*(items: seq[HeadlineItem], nowT: int64): seq[HeadlineItem] =
  ## Drops duplicate URLs and folds near-identical titles from different
  ## publishers into one item (priority -> plHigh, all publishers listed).
  var sorted = items
  sorted.sort(proc(a, b: HeadlineItem): int = cmp(b.pubTime, a.pubTime))
  var toks: seq[HashSet[string]]
  var seen = initHashSet[string]()
  for it in sorted:
    if nowT - it.pubTime > 48 * 3600 or it.id in seen: continue
    seen.incl it.id
    let tk = tokens(it.title)
    var merged = false
    for i in 0 ..< result.len:
      if jaccard(tk, toks[i]) >= 0.5:
        if it.publisher notin result[i].publishers:
          result[i].publishers.add it.publisher
        if result[i].priority < plHigh: result[i].priority = plHigh
        merged = true
        break
    if not merged:
      result.add it
      toks.add tk
    if result.len >= 200: break
  for it in result.mitems:
    if it.priority == plNormal and nowT - it.pubTime > 24 * 3600: it.priority = plLow

# ---------------------------------------------------------------- fetching (feedcore)

proc fetchUrl*(session: HttpSession, url: string): string =
  ## Returns "" on any failure.
  try:
    let r = httpGet(session, url, 15000)
    if r.statusCode == 200: r.body else: ""
  except CatchableError: ""

proc loadAll*(feeds: seq[FeedSource], nowT: int64): seq[HeadlineItem] =
  var all: seq[HeadlineItem]
  let session = openSession("GlanceNews/1.0")
  defer: closeSession(session)
  for f in feeds:
    let body = fetchUrl(session, f.url)
    if body.len > 0: all.add parseFeed(body, f.name, nowT)
  mergeClusters(all, nowT)
