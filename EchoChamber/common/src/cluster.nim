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

proc isWordRune(rune: Rune): bool = rune.isAlpha or (int(rune) >= 0x30 and int(rune) <= 0x39)

proc keywords*(title, teaser: string): seq[(string, string)] =
  ## (stem, surface form) pairs, unique by stem.
  var seen = initHashSet[string]()
  let text = title & " . " & teaser
  var i = 0
  while i < text.len:
    var rune: Rune
    let start = i
    fastRuneAt(text, i, rune)
    if isWordRune(rune):
      var j = i
      while j < text.len:
        var nextRune: Rune
        var k = j
        fastRuneAt(text, k, nextRune)
        if isWordRune(nextRune): j = k else: break
      let w = text[start ..< j]
      i = j
      let low = w.toLower
      let capital = rune.isUpper
      let n = low.runeLen
      if low in stopWords: continue
      if n < (if capital: 3 else: 5): continue
      let stemmed = stem(low)
      if stemmed notin seen:
        seen.incl stemmed
        result.add (stemmed, w)

proc clusterDots*(dots: seq[Dot]): seq[ClusterInfo] =
  let n = dots.len
  if n < 2: return
  var order = newSeq[int](n)
  for i in 0 ..< n: order[i] = i
  order.sort(proc (left, right: int): int =
    result = cmp(dots[left].publishedAt, dots[right].publishedAt)
    if result == 0: result = cmp(dots[left].id, dots[right].id))

  # intern stems
  var vocab = initTable[string, int32]()
  var surface: seq[string]
  var docFreq: seq[int32]
  var docToks = newSeq[seq[int32]](n)
  for i in order:   # interning in time order keeps ids and surface forms independent of input order
    for (s, w) in keywords(dots[i].title, dots[i].teaser):
      var id: int32
      if vocab.hasKey(s): id = vocab[s]
      else:
        id = int32(surface.len)
        vocab[s] = id
        surface.add w
        docFreq.add 0
      inc docFreq[id]
      docToks[i].add id
  let maxDf = max(8, n div 25)
  var idf = newSeq[float64](surface.len)
  for term in 0 ..< surface.len:
    idf[term] = if docFreq[term] >= 2 and docFreq[term] <= maxDf: ln(1.0 + float64(n) / float64(docFreq[term])) else: 0.0

  var cls: seq[Cl]
  var inverted = initTable[int32, seq[int32]]()
  for docIndex in order:
    var toks: seq[int32]
    for term in docToks[docIndex]:
      if idf[term] > 0: toks.add term
    if toks.len == 0: continue
    var docNorm = 0.0
    for term in toks: docNorm += idf[term] * idf[term]
    docNorm = sqrt(docNorm)
    var dotp = initTable[int32, float64]()
    var shared = initTable[int32, int]()
    for term in toks:
      if not inverted.hasKey(term): continue
      for cluster in inverted[term]:
        let clusterPtr = addr cls[cluster]
        dotp[cluster] = dotp.getOrDefault(cluster) + idf[term] * idf[term] * float64(clusterPtr.counts[term]) / float64(clusterPtr.size)
        shared[cluster] = shared.getOrDefault(cluster) + 1
    var best = -1
    var bestSim = SimThreshold
    for cluster, dotProduct in dotp:
      if shared[cluster] < MinShared: continue
      if dots[docIndex].publishedAt - cls[cluster].lastTs > MaxClusterAgeSec: continue
      let norm = sqrt(cls[cluster].sumsq) / float64(cls[cluster].size)
      let sim = dotProduct / (docNorm * norm)
      if sim > bestSim or (sim == bestSim and best >= 0 and cluster < best.int32):
        best = int(cluster); bestSim = sim
    if best < 0:
      best = cls.len
      cls.add Cl(counts: initTable[int32, int32]())
    let clusterPtr = addr cls[best]
    for term in toks:
      let cnt = clusterPtr.counts.getOrDefault(term)
      clusterPtr.sumsq += idf[term] * idf[term] * float64((cnt + 1) * (cnt + 1) - cnt * cnt)
      clusterPtr.counts[term] = cnt + 1
      if cnt == 0:
        if not inverted.hasKey(term): inverted[term] = @[]
        inverted[term].add int32(best)
    inc clusterPtr.size
    clusterPtr.lastTs = max(clusterPtr.lastTs, dots[docIndex].publishedAt)
    clusterPtr.members.add docIndex

  for cluster in cls:
    if cluster.size < 2: continue
    var info = ClusterInfo(id: "c" & dots[cluster.members[0]].id, cx: 0, cy: 0, minX: 1e9'f32, maxX: -1e9'f32)
    var pubs = initHashSet[string]()
    for member in cluster.members:
      info.memberIds.add dots[member].id
      pubs.incl dots[member].domain
      info.cx += dots[member].x; info.cy += dots[member].y
      info.minX = min(info.minX, dots[member].x); info.maxX = max(info.maxX, dots[member].x)
    info.cx /= float32(cluster.size); info.cy /= float32(cluster.size)
    info.publishers = pubs.len
    if info.publishers < 2: continue     # one outlet's own series is not a cross-publisher story
    var ranked: seq[(float64, int32)]
    for term, cnt in cluster.counts:
      if cnt >= 2: ranked.add (float64(cnt) * idf[term], term)
    ranked.sort(proc (left, right: (float64, int32)): int =
      result = cmp(right[0], left[0])
      if result == 0: result = cmp(left[1], right[1]))
    var words: seq[string]
    for k in 0 ..< min(NameWords, ranked.len): words.add surface[ranked[k][1]]
    info.name = words.join(" · ")
    if info.name.len == 0: continue
    result.add info
  result.sort(proc (left, right: ClusterInfo): int =
    result = cmp(right.memberIds.len, left.memberIds.len)
    if result == 0: result = cmp(left.id, right.id))
