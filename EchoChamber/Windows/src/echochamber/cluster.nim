## Offline topic clustering: articles about the same story (across publishers) are grouped by
## IDF-weighted cosine similarity of their title+teaser keywords. Deterministic: documents are
## processed oldest-first, so a re-run over the same data gives the same clusters and ids.
import std/[tables, unicode, math, algorithm, sets, strutils]
import ./model

const
  SimThreshold = 0.30        ## cosine between a document and a cluster centroid needed to join
  MinShared = 2              ## ... and at least this many shared keywords
  MaxClusterAgeSec = 3 * 86400  ## a story that was quiet for this long does not take new articles
  StemLen = 7                ## keywords are compared on their first 7 letters (merges inflections)
  NameWords = 3

const stopWords = [
  # de
  "der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "und", "oder", "aber",
  "ist", "sind", "war", "waren", "wird", "werden", "wurde", "wurden", "hat", "haben", "hatte", "nicht", "mit",
  "von", "vom", "zum", "zur", "für", "auf", "aus", "bei", "nach", "über", "unter", "auch", "noch", "nur", "sich",
  "wie", "was", "wer", "wir", "sie", "ihr", "ihre", "ihren", "seine", "seiner", "mehr", "als", "dass", "diese",
  "dieser", "dieses", "diesem", "gegen", "ohne", "sein", "kann", "soll", "sollen", "muss", "wegen", "durch",
  "zwischen", "jetzt", "heute", "neue", "neuen", "neuer", "neues", "wieder", "schon", "immer", "gibt", "macht",
  "geht", "sagt", "sagte", "will", "wollen", "bis", "seit", "dann", "sehr", "alle", "viele", "erste", "ersten",
  "zwei", "drei", "jahr", "jahre", "jahren", "prozent", "millionen", "milliarden", "bericht", "video", "foto",
  "podcast", "kolumne", "liveblog", "ticker", "news", "aktuell", "aktuelle", "aktuellen", "exklusiv", "analyse",
  "kommentar", "interview", "meinung", "überblick", "hintergrund", "porträt",
  # en
  "the", "and", "for", "that", "with", "this", "from", "have", "has", "had", "are", "was", "were", "will",
  "would", "could", "should", "been", "being", "their", "there", "they", "them", "than", "then", "what", "when",
  "where", "which", "while", "who", "whom", "why", "how", "after", "before", "about", "into", "over", "under",
  "more", "most", "some", "such", "only", "other", "also", "just", "your", "you", "his", "her", "its", "our",
  "says", "said", "say", "new", "not", "but", "can", "may", "much", "many", "very", "first", "last", "year",
  "years", "week", "today", "amid", "against", "between", "through", "during", "video", "watch", "live",
  "update", "updates", "latest", "report", "reports", "reveals", "reveal", "exclusive", "analysis", "opinion",
  "explained", "comment", "interview", "review", "breaking", "podcast", "newsletter"]

type
  Cl = object
    counts: Table[int32, int32]
    size: int
    sumsq: float64          ## sum over keywords of idf^2 * count^2
    lastTs: int64
    members: seq[int]

proc stem(w: string): string =
  var n = 0
  var i = 0
  while i < w.len and n < StemLen:
    i += runeLenAt(w, i)
    inc n
  w[0 ..< i]

proc isWordRune(r: Rune): bool = r.isAlpha or (int(r) >= 0x30 and int(r) <= 0x39)

proc keywords*(title, teaser: string): seq[(string, string)] =
  ## (stem, surface form) pairs, unique by stem.
  var seen = initHashSet[string]()
  let text = title & " . " & teaser
  var i = 0
  while i < text.len:
    var r: Rune
    let start = i
    fastRuneAt(text, i, r)
    if isWordRune(r):
      var j = i
      while j < text.len:
        var r2: Rune
        var k = j
        fastRuneAt(text, k, r2)
        if isWordRune(r2): j = k else: break
      let w = text[start ..< j]
      i = j
      let low = w.toLower
      let capital = r.isUpper
      let n = low.runeLen
      if low in stopWords: continue
      if n < (if capital: 3 else: 5): continue
      let s = stem(low)
      if s notin seen:
        seen.incl s
        result.add (s, w)

proc clusterDots*(dots: seq[Dot]): seq[ClusterInfo] =
  let n = dots.len
  if n < 2: return
  var order = newSeq[int](n)
  for i in 0 ..< n: order[i] = i
  order.sort(proc (a, b: int): int =
    result = cmp(dots[a].publishedAt, dots[b].publishedAt)
    if result == 0: result = cmp(dots[a].id, dots[b].id))

  # intern stems
  var vocab = initTable[string, int32]()
  var surface: seq[string]
  var df: seq[int32]
  var docToks = newSeq[seq[int32]](n)
  for i in order:   # interning in time order keeps ids and surface forms independent of input order
    for (s, w) in keywords(dots[i].title, dots[i].teaser):
      var id: int32
      if vocab.hasKey(s): id = vocab[s]
      else:
        id = int32(surface.len)
        vocab[s] = id
        surface.add w
        df.add 0
      inc df[id]
      docToks[i].add id
  let maxDf = max(8, n div 25)
  var idf = newSeq[float64](surface.len)
  for t in 0 ..< surface.len:
    idf[t] = if df[t] >= 2 and df[t] <= maxDf: ln(1.0 + float64(n) / float64(df[t])) else: 0.0

  var cls: seq[Cl]
  var inverted = initTable[int32, seq[int32]]()
  for di in order:
    var toks: seq[int32]
    for t in docToks[di]:
      if idf[t] > 0: toks.add t
    if toks.len == 0: continue
    var docNorm = 0.0
    for t in toks: docNorm += idf[t] * idf[t]
    docNorm = sqrt(docNorm)
    var dotp = initTable[int32, float64]()
    var shared = initTable[int32, int]()
    for t in toks:
      if not inverted.hasKey(t): continue
      for c in inverted[t]:
        let cc = addr cls[c]
        dotp[c] = dotp.getOrDefault(c) + idf[t] * idf[t] * float64(cc.counts[t]) / float64(cc.size)
        shared[c] = shared.getOrDefault(c) + 1
    var best = -1
    var bestSim = SimThreshold
    for c, d in dotp:
      if shared[c] < MinShared: continue
      if dots[di].publishedAt - cls[c].lastTs > MaxClusterAgeSec: continue
      let cn = sqrt(cls[c].sumsq) / float64(cls[c].size)
      let sim = d / (docNorm * cn)
      if sim > bestSim or (sim == bestSim and best >= 0 and c < best.int32):
        best = int(c); bestSim = sim
    if best < 0:
      best = cls.len
      cls.add Cl(counts: initTable[int32, int32]())
    let cc = addr cls[best]
    for t in toks:
      let cnt = cc.counts.getOrDefault(t)
      cc.sumsq += idf[t] * idf[t] * float64((cnt + 1) * (cnt + 1) - cnt * cnt)
      cc.counts[t] = cnt + 1
      if cnt == 0:
        if not inverted.hasKey(t): inverted[t] = @[]
        inverted[t].add int32(best)
    inc cc.size
    cc.lastTs = max(cc.lastTs, dots[di].publishedAt)
    cc.members.add di

  for c in cls:
    if c.size < 2: continue
    var info = ClusterInfo(id: "c" & dots[c.members[0]].id, cx: 0, cy: 0, minX: 1e9'f32, maxX: -1e9'f32)
    var pubs = initHashSet[string]()
    for m in c.members:
      info.memberIds.add dots[m].id
      pubs.incl dots[m].domain
      info.cx += dots[m].x; info.cy += dots[m].y
      info.minX = min(info.minX, dots[m].x); info.maxX = max(info.maxX, dots[m].x)
    info.cx /= float32(c.size); info.cy /= float32(c.size)
    info.publishers = pubs.len
    if info.publishers < 2: continue     # one outlet's own series is not a cross-publisher story
    var ranked: seq[(float64, int32)]
    for t, cnt in c.counts:
      if cnt >= 2: ranked.add (float64(cnt) * idf[t], t)
    ranked.sort(proc (a, b: (float64, int32)): int =
      result = cmp(b[0], a[0])
      if result == 0: result = cmp(a[1], b[1]))
    var words: seq[string]
    for k in 0 ..< min(NameWords, ranked.len): words.add surface[ranked[k][1]]
    info.name = words.join(" · ")
    if info.name.len == 0: continue
    result.add info
  result.sort(proc (a, b: ClusterInfo): int =
    result = cmp(b.memberIds.len, a.memberIds.len)
    if result == 0: result = cmp(a.id, b.id))
