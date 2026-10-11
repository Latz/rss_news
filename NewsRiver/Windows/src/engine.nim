## Scoring, cross-publisher clustering, query filtering and per-column list building.
import std/[tables, algorithm, strutils, unicode, sets, math]
import types

const
  clusterWindowSecs = 72 * 3600
  maxColumnItems = 2000

let stopwords = toHashSet([
  "dass", "eine", "einen", "einer", "eines", "einem", "sich", "oder", "auch", "nach", "über",
  "wird", "werden", "wurde", "wurden", "sind", "sein", "nicht", "noch", "aber", "mehr", "wegen",
  "gegen", "zwischen", "sagt", "sollen", "kann", "können", "alle", "neue", "neuer", "neues",
  "what", "with", "from", "this", "that", "have", "will", "your", "after", "about", "over",
  "into", "more", "than", "their", "they", "been", "were", "says", "just"])

proc tokens*(s: string): seq[string] =
  ## lowercase word tokens (>=4 bytes, no stopwords), deduplicated
  let l = unicode.toLower(s)
  var cur = ""
  var seen = initHashSet[string]()
  template flush() =
    if cur.len >= 4 and cur notin stopwords and cur notin seen:
      seen.incl cur
      result.add cur
    cur.setLen 0
  for c in l:
    if c in {'a'..'z', '0'..'9'} or c.ord >= 128: cur.add c
    else: flush()
  flush()

# ---- scoring & clustering ----------------------------------------------------------------------
proc ufFind(p: var seq[int], x: int): int =
  var r = x
  while p[r] != r: r = p[r]
  var c = x
  while p[c] != r:
    let n = p[c]
    p[c] = r
    c = n
  r

proc recluster*(st: var NewsRiverState, now: int64) =
  ## Groups articles of the last 72h whose titles share enough tokens, then re-scores them.
  var ids: seq[string]
  for id, a in st.articles:
    if now - a.publishedAt <= clusterWindowSecs: ids.add id
  var toks = newSeq[seq[string]](ids.len)
  var index = initTable[string, seq[int]]()
  var parent = newSeq[int](ids.len)
  for i, id in ids:
    parent[i] = i
    toks[i] = tokens(st.articles[id].title)
  var cand = initTable[int, int]()
  for i in 0 ..< ids.len:
    cand.clear()
    for t in toks[i]:
      index.withValue(t, posting):
        if posting[].len <= 80:
          for j in posting[]: cand.mgetOrPut(j, 0).inc
    for j, shared in cand:
      let small = min(toks[i].len, toks[j].len)
      if small == 0: continue
      let sim = shared / small
      if (shared >= 3 and sim >= 0.5) or (shared >= 2 and small <= 4 and sim >= 0.6):
        let a = ufFind(parent, i)
        let b = ufFind(parent, j)
        if a != b: parent[a] = b
    for t in toks[i]: index.mgetOrPut(t, @[]).add i
  var groups = initTable[int, seq[int]]()
  for i in 0 ..< ids.len: groups.mgetOrPut(ufFind(parent, i), @[]).add i
  for _, members in groups:
    var cid = ids[members[0]]
    var domains = initHashSet[string]()
    for m in members:
      if ids[m] < cid: cid = ids[m]
      domains.incl st.articles[ids[m]].domain
    for m in members:
      let id = ids[m]
      st.articles.withValue(id, a):
        a.clusterId = cid
        a.sources.setLen 0
        if members.len > 1:
          for d in domains:
            if d != a.domain and a.sources.len < 6: a.sources.add d
        # importance 1..10: coverage breadth + recency + urgency words
        var s = 1 + min(5, (domains.len - 1) * 2)
        let age = now - a.publishedAt
        if age < 2 * 3600: s += 3
        elif age < 6 * 3600: s += 2
        elif age < 24 * 3600: s += 1
        let lt = unicode.toLower(a.title)
        if "eilmeldung" in lt or "breaking" in lt or "exklusiv" in lt or "live" in lt: s += 1
        a.importanceScore = int8(clamp(s, 1, 10))
  for id, a in st.articles.mpairs:
    if a.clusterId.len == 0: a.clusterId = id
    if a.importanceScore == 0: a.importanceScore = 1

# ---- query language ----------------------------------------------------------------------------
# open source linux | -kernel "ki" | python
#   whitespace = AND, | = OR, leading - = NOT, "quoted phrase". Words match as prefixes
#   (whole-word when <= 3 chars). No regex: that would pull in PCRE.
type
  Term = object
    word: string
    neg, phrase: bool
  Query* = seq[seq[Term]]

proc parseQuery*(q: string): Query =
  var group: seq[Term]
  var i = 0
  while i < q.len:
    let c = q[i]
    if c in {' ', '\t'}: inc i
    elif c == '|':
      if group.len > 0: result.add group
      group = @[]
      inc i
    else:
      var neg = false
      if c == '-' and i + 1 < q.len:
        neg = true
        inc i
      var phrase = false
      var w = ""
      if i < q.len and q[i] == '"':
        phrase = true
        inc i
        while i < q.len and q[i] != '"':
          w.add q[i]
          inc i
        inc i
      else:
        while i < q.len and q[i] notin {' ', '\t', '|'}:
          w.add q[i]
          inc i
      if w.len > 0: group.add Term(word: unicode.toLower(w), neg: neg, phrase: phrase)
  if group.len > 0: result.add group

proc isWordChar(c: char): bool = c in {'a'..'z', '0'..'9'} or c.ord >= 128

proc hasWord(text, w: string): bool =
  var i = 0
  let whole = w.len <= 3
  while true:
    i = text.find(w, i)
    if i < 0: return false
    let before = i == 0 or not isWordChar(text[i - 1])
    let e = i + w.len
    let after = not whole or e >= text.len or not isWordChar(text[e])
    if before and after: return true
    inc i

proc matches*(q: Query, a: Article): bool =
  if q.len == 0: return true
  let text = unicode.toLower(a.title & " " & a.teaser)
  for group in q:
    var ok = true
    for t in group:
      let hit = if t.phrase: t.word in text else: hasWord(text, t.word)
      if hit == t.neg:
        ok = false
        break
    if ok: return true
  false

# ---- relation & column lists -------------------------------------------------------------------
proc related*(st: NewsRiverState, selId: string, now: int64): seq[string] =
  ## Other coverage of the same story: same cluster, or shared title tokens.
  if selId notin st.articles: return
  let sel = st.articles[selId]
  let st1 = tokens(sel.title)
  let need = if st1.len <= 2: 1 else: 2
  var scored: seq[(int, int64, string)]
  for id, a in st.articles:
    if id == selId or now - a.publishedAt > 14 * 86400: continue
    var shared = 0
    if a.clusterId == sel.clusterId: shared = 100
    else:
      for t in tokens(a.title):
        if t in st1: inc shared
    if shared >= need: scored.add (shared, a.publishedAt, id)
  scored.sort(proc(x, y: (int, int64, string)): int =
    result = cmp(y[0], x[0])
    if result == 0: result = cmp(y[1], x[1]))
  for s in scored[0 ..< min(scored.len, maxColumnItems)]: result.add s[2]

proc columnIndex*(st: NewsRiverState, id: string): int =
  for i, c in st.columns:
    if c.id == id: return i
  -1

proc rebuildColumn*(st: var NewsRiverState, idx: int, now: int64) =
  let col = st.columns[idx]
  var ids: seq[string]
  let q = parseQuery(col.filterQuery)

  var feedSet = initHashSet[string]()
  var catSet = initHashSet[string]()
  for s in col.sources:
    if s.startsWith("#"): catSet.incl s[1 .. ^1]
    else: feedSet.incl s
  let restrict = feedSet.len + catSet.len > 0

  template passes(a: Article): bool =
    a.importanceScore >= col.minImportanceScore and q.matches(a)

  if col.parentColumnId.len > 0 and col.kind != ckBookmarks:
    let pi = columnIndex(st, col.parentColumnId)
    let sel = if pi >= 0: st.views[st.columns[pi].id].selectedId else: ""
    for id in related(st, sel, now):
      if passes(st.articles[id]): ids.add id
    st.views[col.id].items = ids
    return

  case col.kind
  of ckBookmarks:
    for id, a in st.articles:
      if a.bookmarked: ids.add id
  of ckFeedGroup, ckSmartSearch:
    for id, a in st.articles:
      if restrict and a.feedUrl notin feedSet and a.category notin catSet: continue
      if passes(a): ids.add id
  of ckClusterStream:
    var best = initTable[string, string]()   # clusterId -> representative article
    for id, a in st.articles:
      if a.sources.len == 0 or not passes(a): continue
      if restrict and a.feedUrl notin feedSet and a.category notin catSet: continue
      if a.clusterId notin best: best[a.clusterId] = id
      else:
        let b = st.articles[best[a.clusterId]]
        if (a.importanceScore, a.publishedAt) > (b.importanceScore, b.publishedAt):
          best[a.clusterId] = id
    for _, id in best: ids.add id

  let byScore = col.sortMode == smScore or col.kind == ckClusterStream
  var keyed = newSeq[(int, int64, string)](ids.len)
  for i, id in ids:
    let a = st.articles[id]
    let sc = if byScore: int(a.importanceScore) else: 0
    keyed[i] = (sc, a.publishedAt, id)
  keyed.sort(proc(x, y: (int, int64, string)): int =
    result = cmp(y[0], x[0])
    if result == 0: result = cmp(y[1], x[1]))
  ids.setLen min(ids.len, maxColumnItems)
  for i in 0 ..< ids.len: ids[i] = keyed[i][2]
  st.views[col.id].items = ids
