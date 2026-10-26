## The editor: dedupe, cluster, score and select stories, then assign newspaper roles.
## Heuristics only (no network AI): recency, cross-source coverage, feed prominence, substance, imagery.
import std/[strutils, sets, tables, algorithm, math, unicode]
import model, feed, store, typo

type
  Candidate* = object
    item*: RawItem
    id*: string
    tokens: HashSet[string]
    size*: int                 # how many feeds covered this story
    publishers: HashSet[string]
    score*: float32

const Stop = ["der", "die", "das", "und", "ein", "eine", "einer", "eines", "einem", "einen", "mit", "für", "von",
              "dem", "den", "des", "auf", "ist", "sind", "wird", "werden", "nach", "bei", "zum", "zur", "aus",
              "the", "and", "for", "with", "that", "this", "from", "have", "will", "about", "after", "into",
              "über", "wie", "was", "wer", "wegen", "mehr", "noch", "auch", "oder", "aber", "nicht", "gegen"]

proc normUrl*(url: string): string =
  ## Canonical form for dedupe: no fragment, no tracking parameters, no trailing slash on the path.
  var cleaned = url.strip()
  let h = cleaned.find('#')
  if h >= 0: cleaned = cleaned[0 ..< h]
  var path = cleaned
  var query = ""
  let queryStart = cleaned.find('?')
  if queryStart >= 0:
    path = cleaned[0 ..< queryStart]
    var keep: seq[string]
    for pair in cleaned[queryStart + 1 .. ^1].split('&'):
      let k = pair.split('=')[0].toLowerAscii
      if pair.len > 0 and not (k.startsWith("utm_") or k in ["wt_mc", "at_medium", "at_campaign", "ref", "cmp", "xtor", "fbclid", "gclid"]):
        keep.add pair
    if keep.len > 0: query = "?" & keep.join("&")
  path.strip(chars = {'/'}, leading = false) & query

proc tokenize(title: string): HashSet[string] =
  var cur = ""
  for rune in title.toLower.runes:
    if rune.isAlpha or (int(rune) >= 0x30 and int(rune) <= 0x39): cur.add rune.toUTF8
    else:
      if cur.len >= 4 and cur notin Stop: result.incl cur
      cur.setLen 0
  if cur.len >= 4 and cur notin Stop: result.incl cur

proc jaccard(first, second: HashSet[string]): float =
  if first.len == 0 or second.len == 0: return 0
  let inter = (first * second).len
  float(inter) / float(first.len + second.len - inter)

proc substance(item: RawItem): int = max(item.content.len, item.teaser.len)

proc cluster*(items: seq[RawItem], seen: Table[string, int64], now: int64): seq[Candidate] =
  ## Merges the same story reported by several feeds; drops stale and already-printed items.
  for item in items:
    let id = articleId normUrl item.link
    if id in seen: continue
    if item.published > 0 and now - item.published > 48 * 3600: continue
    if substance(item) < 40: continue                              # headline-only noise
    let lowerTitle = item.title.toLowerAscii
    if (lowerTitle.startsWith("tagesschau ") or lowerTitle.startsWith("tagesthemen ")) and " uhr" in lowerTitle: continue   # video bulletins
    let toks = tokenize item.title
    var merged = false
    for candidate in result.mitems:
      if candidate.id == id or jaccard(candidate.tokens, toks) >= 0.5:
        inc candidate.size
        candidate.publishers.incl item.publisher
        if substance(item) > substance(candidate.item):       # keep the more substantial telling
          candidate.item = item
          candidate.id = id
          candidate.tokens = toks
        merged = true
        break
    if not merged:
      result.add Candidate(item: item, id: id, tokens: toks, size: 1, publishers: [item.publisher].toHashSet)

proc scoreOf(candidate: Candidate, now: int64): float32 =
  let item = candidate.item
  let ageH = if item.published > 0: max(0.0, float(now - item.published) / 3600.0) else: 12.0
  let recency = exp(-ageH / 10.0)
  let coverage = min(1.0, float(candidate.size - 1) / 3.0)
  let rank = 1.0 - float(item.feedRank) / float(max(item.feedSize, 1))
  let body = min(1.0, float(substance item) / 2500.0)
  let image = if item.imageUrl.len > 0: 1.0 else: 0.0
  float32(0.30 * recency + 0.28 * coverage + 0.17 * rank + 0.15 * body + 0.10 * image)

proc select*(cands: var seq[Candidate], n: int, now: int64): seq[Candidate] =
  ## Greedy pick with a mild publisher-diversity penalty so one feed cannot own the front page.
  for candidate in cands.mitems: candidate.score = scoreOf(candidate, now)
  var pool = cands
  var perPub = initCountTable[string]()
  while result.len < n and pool.len > 0:
    var best = 0
    var bestV = -1e9'f32
    for i, candidate in pool:
      let value = candidate.score - 0.07'f32 * float32(perPub.getOrDefault(candidate.item.publisher))
      if value > bestV: bestV = value; best = i
    let pick = pool[best]
    pool.delete best
    perPub.inc pick.item.publisher
    result.add pick

proc toArticle*(candidate: Candidate): Article =
  let item = candidate.item
  var teaser = cleanText item.teaser
  var full = cleanText item.content
  if full.len == 0 and teaser.len > 500: full = teaser          # long description doubles as body
  if teaser.len == 0 and full.len > 0: teaser = full.split("\n\n")[0]
  if teaser.len > 360:
    let cut = teaser.rfind(' ', 0, 340)
    teaser = teaser[0 ..< max(cut, 1)] & "…"
  let german = looksGerman(item.title & " " & teaser & " " & full)
  Article(id: candidate.id, title: typography(item.title, german), author: item.author, teaser: typography(teaser, german),
          fullContent: typography(full, german), url: normUrl item.link, publisher: item.publisher,
          imageUrl: item.imageUrl, publishedAt: item.published, score: candidate.score, category: item.category)

proc dropSharedParagraphs*(arts: var seq[Article]) =
  ## Page extraction sometimes grabs site-wide boxes (news tickers, footers). A paragraph that shows up
  ## in two or more different articles is boilerplate by definition: remove it everywhere.
  proc key(text: string): string = text.toLowerAscii[0 ..< min(text.len, 70)]
  var count = initCountTable[string]()
  for article in arts:
    var seenHere: seq[string]
    for text in article.fullContent.split("\n\n"):
      let k = key text
      if text.len > 30 and k notin seenHere:
        seenHere.add k
        count.inc k
  for article in arts.mitems:
    var keep: seq[string]
    for text in article.fullContent.split("\n\n"):
      if text.len <= 30 or count.getOrDefault(key text) < 2: keep.add text
    article.fullContent = keep.join("\n\n")

proc assignRoles*(picks: seq[Article], maxItems: int): tuple[order: seq[string], arts: Table[string, Article]] =
  ## Lead = best story (preferring one with a picture among the top three), features = the two most
  ## substantial long reads, secondaries = next best, everything else is a brief.
  var left = picks
  # lead: the best of the top five that has real substance, preferring one with a picture
  var lead = -1
  for pass in 0 .. 2:
    for i in 0 ..< min(5, left.len):
      let body = max(left[i].fullContent.len, left[i].teaser.len)
      let ok = case pass
        of 0: left[i].imageUrl.len > 0 and body >= 900
        of 1: body >= 900
        else: left[i].imageUrl.len > 0 and body >= 300
      if ok:
        lead = i
        break
    if lead >= 0: break
  if lead < 0 and left.len > 0: lead = 0
  var leadA: seq[Article]
  if lead >= 0:
    var article = left[lead]
    article.role = roleLeadStory
    leadA.add article
    left.delete lead
  # features: longest bodies among the remaining top 12
  var featIdx: seq[int]
  var lenIdx: seq[(int, int)]
  for i in 0 ..< min(12, left.len): lenIdx.add (left[i].fullContent.len, i)
  lenIdx.sort(proc(article, right: (int, int)): int = cmp(right[0], article[0]))
  for (l, i) in lenIdx:
    if l >= 2200 and featIdx.len < 2: featIdx.add i
  var features, secondary, briefs: seq[Article]
  let secMax = if maxItems >= 20: 8 else: 6
  for i, a0 in left:
    var article = a0
    if i in featIdx:
      article.role = roleFeature
      features.add article
    elif secondary.len < secMax and (article.fullContent.len >= 500 or article.teaser.len >= 200):
      article.role = roleSecondary
      secondary.add article
    else:
      article.role = roleBrief
      briefs.add article
  for grp in [leadA, secondary, features, briefs]:
    for article in grp:
      result.order.add article.id
      result.arts[article.id] = article
