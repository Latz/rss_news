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

proc normUrl*(u: string): string =
  ## Canonical form for dedupe: no fragment, no tracking parameters, no trailing slash on the path.
  var s = u.strip()
  let h = s.find('#')
  if h >= 0: s = s[0 ..< h]
  var path = s
  var query = ""
  let q = s.find('?')
  if q >= 0:
    path = s[0 ..< q]
    var keep: seq[string]
    for kv in s[q + 1 .. ^1].split('&'):
      let k = kv.split('=')[0].toLowerAscii
      if kv.len > 0 and not (k.startsWith("utm_") or k in ["wt_mc", "at_medium", "at_campaign", "ref", "cmp", "xtor", "fbclid", "gclid"]):
        keep.add kv
    if keep.len > 0: query = "?" & keep.join("&")
  path.strip(chars = {'/'}, leading = false) & query

proc tokenize(title: string): HashSet[string] =
  var cur = ""
  for r in title.toLower.runes:
    if r.isAlpha or (int(r) >= 0x30 and int(r) <= 0x39): cur.add r.toUTF8
    else:
      if cur.len >= 4 and cur notin Stop: result.incl cur
      cur.setLen 0
  if cur.len >= 4 and cur notin Stop: result.incl cur

proc jaccard(a, b: HashSet[string]): float =
  if a.len == 0 or b.len == 0: return 0
  let inter = (a * b).len
  float(inter) / float(a.len + b.len - inter)

proc substance(it: RawItem): int = max(it.content.len, it.teaser.len)

proc cluster*(items: seq[RawItem], seen: Table[string, int64], now: int64): seq[Candidate] =
  ## Merges the same story reported by several feeds; drops stale and already-printed items.
  for it in items:
    let id = articleId normUrl it.link
    if id in seen: continue
    if it.published > 0 and now - it.published > 48 * 3600: continue
    if substance(it) < 40: continue                              # headline-only noise
    let tl = it.title.toLowerAscii
    if (tl.startsWith("tagesschau ") or tl.startsWith("tagesthemen ")) and " uhr" in tl: continue   # video bulletins
    let toks = tokenize it.title
    var merged = false
    for c in result.mitems:
      if c.id == id or jaccard(c.tokens, toks) >= 0.5:
        inc c.size
        c.publishers.incl it.publisher
        if substance(it) > substance(c.item):       # keep the more substantial telling
          c.item = it
          c.id = id
          c.tokens = toks
        merged = true
        break
    if not merged:
      result.add Candidate(item: it, id: id, tokens: toks, size: 1, publishers: [it.publisher].toHashSet)

proc scoreOf(c: Candidate, now: int64): float32 =
  let it = c.item
  let ageH = if it.published > 0: max(0.0, float(now - it.published) / 3600.0) else: 12.0
  let recency = exp(-ageH / 10.0)
  let coverage = min(1.0, float(c.size - 1) / 3.0)
  let rank = 1.0 - float(it.feedRank) / float(max(it.feedSize, 1))
  let body = min(1.0, float(substance it) / 2500.0)
  let image = if it.imageUrl.len > 0: 1.0 else: 0.0
  float32(0.30 * recency + 0.28 * coverage + 0.17 * rank + 0.15 * body + 0.10 * image)

proc select*(cands: var seq[Candidate], n: int, now: int64): seq[Candidate] =
  ## Greedy pick with a mild publisher-diversity penalty so one feed cannot own the front page.
  for c in cands.mitems: c.score = scoreOf(c, now)
  var pool = cands
  var perPub = initCountTable[string]()
  while result.len < n and pool.len > 0:
    var best = 0
    var bestV = -1e9'f32
    for i, c in pool:
      let v = c.score - 0.07'f32 * float32(perPub.getOrDefault(c.item.publisher))
      if v > bestV: bestV = v; best = i
    let pick = pool[best]
    pool.delete best
    perPub.inc pick.item.publisher
    result.add pick

proc toArticle*(c: Candidate): Article =
  let it = c.item
  var teaser = cleanText it.teaser
  var full = cleanText it.content
  if full.len == 0 and teaser.len > 500: full = teaser          # long description doubles as body
  if teaser.len == 0 and full.len > 0: teaser = full.split("\n\n")[0]
  if teaser.len > 360:
    let cut = teaser.rfind(' ', 0, 340)
    teaser = teaser[0 ..< max(cut, 1)] & "…"
  let de = looksGerman(it.title & " " & teaser & " " & full)
  Article(id: c.id, title: typography(it.title, de), author: it.author, teaser: typography(teaser, de),
          fullContent: typography(full, de), url: normUrl it.link, publisher: it.publisher,
          imageUrl: it.imageUrl, publishedAt: it.published, score: c.score, category: it.category)

proc dropSharedParagraphs*(arts: var seq[Article]) =
  ## Page extraction sometimes grabs site-wide boxes (news tickers, footers). A paragraph that shows up
  ## in two or more different articles is boilerplate by definition: remove it everywhere.
  proc key(p: string): string = p.toLowerAscii[0 ..< min(p.len, 70)]
  var count = initCountTable[string]()
  for a in arts:
    var seenHere: seq[string]
    for p in a.fullContent.split("\n\n"):
      let k = key p
      if p.len > 30 and k notin seenHere:
        seenHere.add k
        count.inc k
  for a in arts.mitems:
    var keep: seq[string]
    for p in a.fullContent.split("\n\n"):
      if p.len <= 30 or count.getOrDefault(key p) < 2: keep.add p
    a.fullContent = keep.join("\n\n")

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
    var a = left[lead]
    a.role = roleLeadStory
    leadA.add a
    left.delete lead
  # features: longest bodies among the remaining top 12
  var featIdx: seq[int]
  var lenIdx: seq[(int, int)]
  for i in 0 ..< min(12, left.len): lenIdx.add (left[i].fullContent.len, i)
  lenIdx.sort(proc(a, b: (int, int)): int = cmp(b[0], a[0]))
  for (l, i) in lenIdx:
    if l >= 2200 and featIdx.len < 2: featIdx.add i
  var features, secondary, briefs: seq[Article]
  let secMax = if maxItems >= 20: 8 else: 6
  for i, a0 in left:
    var a = a0
    if i in featIdx:
      a.role = roleFeature
      features.add a
    elif secondary.len < secMax and (a.fullContent.len >= 500 or a.teaser.len >= 200):
      a.role = roleSecondary
      secondary.add a
    else:
      a.role = roleBrief
      briefs.add a
  for grp in [leadA, secondary, features, briefs]:
    for a in grp:
      result.order.add a.id
      result.arts[a.id] = a
