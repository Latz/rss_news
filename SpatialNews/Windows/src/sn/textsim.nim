## Tokenisation, TF-IDF vectors (unigram + title-bigram), cosine similarity,
## extractive one-sentence summaries. Pure Nim, no models.
import std/[strutils, tables, hashes, math, algorithm, sets]
import types

const stopList = [
  # English
  "the", "and", "for", "are", "but", "not", "you", "all", "any", "can", "had", "her", "was", "one",
  "our", "out", "has", "have", "his", "how", "its", "may", "new", "now", "old", "see", "two", "who",
  "why", "did", "get", "got", "let", "say", "says", "said", "she", "too", "use", "with", "that",
  "this", "from", "they", "will", "would", "there", "their", "what", "about", "which", "when",
  "been", "more", "than", "into", "over", "after", "before", "just", "also", "could", "should",
  "your", "them", "then", "were", "while", "where", "being", "other", "some", "most", "such",
  "only", "still", "here", "year", "years", "week", "today", "news", "first", "make", "makes",
  "http", "https", "www", "com", "html", "comments", "comment", "url", "article", "articles", "points",
  "link", "read", "live", "video", "photos", "photo", "watch", "latest", "update", "updates",
  "back", "amid", "against", "under", "between", "says", "report", "reports", "reportedly",
  # German
  "der", "die", "das", "und", "ein", "eine", "einer", "einen", "eines", "einem", "ist", "sind",
  "war", "wird", "werden", "wurde", "wurden", "nicht", "mit", "für", "von", "vom", "zum", "zur",
  "auf", "bei", "nach", "aus", "dem", "den", "des", "sich", "auch", "als", "wie", "oder", "aber",
  "nur", "noch", "über", "unter", "wenn", "dass", "hat", "haben", "kann", "soll", "will", "mehr",
  "neue", "neuen", "neuer", "gegen", "ohne", "zwischen", "durch", "diese", "dieser", "dieses",
  "ihre", "ihr", "seine", "sein", "schon", "bis", "jetzt", "heute", "wegen", "dazu", "dabei",
]

let stopwords = stopList.toHashSet

var termNames*: Table[uint32, string]    ## unigram hash -> display word (main thread only)

proc stem(w: string): string =
  if w.len > 4 and w.endsWith("s") and not w.endsWith("ss") and not w.endsWith("us"):
    w[0 ..< w.len - 1]
  else: w

proc words*(text: string): seq[string] =
  var cur = ""
  template flush() =
    if cur.len >= 3 and cur notin stopwords and not cur.allCharsInSet({'0' .. '9'}):
      result.add stem(cur)
    cur.setLen 0
  for c in text:
    if c.isAlphaNumeric or c.ord >= 128: cur.add toLowerAscii(c)
    else: flush()
  flush()

proc capTokens*(text: string): HashSet[string] =
  ## Lower-cased stems of capitalised words that are not sentence-initial (names, places).
  var cur = ""
  var idx = 0
  template flush() =
    if cur.len >= 3:
      let lw = cur.toLowerAscii
      if idx > 0 and cur[0] in {'A' .. 'Z'} and lw notin stopwords: result.incl stem(lw)
    if cur.len > 0: inc idx
    cur.setLen 0
  for c in text:
    if c.isAlphaNumeric or c.ord >= 128: cur.add c
    else: flush()
  flush()

proc uniHash(w: string): uint32 = uint32(hash(w) and 0x7fffffff)
proc biHash(a, b: string): uint32 = uint32(hash(a & " " & b) and 0x7fffffff) or 0x80000000'u32

proc buildVectors*(arts: var Table[string, Article], liked: Table[uint32, float32]) =
  ## Fills `vec` for every article (L2-normalised TF-IDF).
  var df = initTable[uint32, int]()
  var tfs: seq[(ptr Article, Table[uint32, float32])]
  for _, a in arts.mpairs:
    var tf = initTable[uint32, float32]()
    let tt = words(a.title)
    let caps = capTokens(a.title)
    for i, w in tt:
      let h = uniHash(w)
      termNames[h] = w
      tf[h] = tf.getOrDefault(h, 0) + (if w in caps: 3.5'f32 else: 2'f32)
      if i > 0: (let b = biHash(tt[i - 1], w); tf[b] = tf.getOrDefault(b, 0) + 2)
    var n = 0
    for w in words(a.teaser):
      let h = uniHash(w)
      if h notin termNames: termNames[h] = w
      tf[h] = tf.getOrDefault(h, 0) + 1
      inc n
      if n > 60: break
    for h in tf.keys: df[h] = df.getOrDefault(h, 0) + 1
    tfs.add (addr a, tf)
  let N = max(1, arts.len).float32
  for (a, tf) in tfs.mitems:
    var v: TermVec
    var norm = 0'f32
    for h, f in tf:
      let w = (1 + ln(f)) * ln(1 + N / df[h].float32)
      v.add (h, w)
      norm += w * w
    norm = sqrt(norm)
    if norm > 0:
      for e in v.mitems: e.w /= norm
    v.sort(proc(x, y: TermW): int = cmp(x.t, y.t))
    a.vec = v

proc dot*(a, b: TermVec): float32 =
  var i, j = 0
  while i < a.len and j < b.len:
    if a[i].t == b[j].t:
      result += a[i].w * b[j].w
      inc i
      inc j
    elif a[i].t < b[j].t: inc i
    else: inc j

type Centroid* = object
  w*: Table[uint32, float32]
  sumsq*: float32

proc add*(c: var Centroid, v: TermVec, scale: float32 = 1) =
  for (t, x) in v:
    let old = c.w.getOrDefault(t, 0)
    let nw = old + x * scale
    c.sumsq += nw * nw - old * old
    c.w[t] = nw

proc addCentroid*(c: var Centroid, o: Centroid) =
  if o.sumsq <= 0: return
  let s = 1 / sqrt(o.sumsq)
  for t, x in o.w:
    let old = c.w.getOrDefault(t, 0)
    let nw = old + x * s
    c.sumsq += nw * nw - old * old
    c.w[t] = nw

proc sim*(c: Centroid, v: TermVec): float32 =
  if c.sumsq <= 0: return 0
  var s = 0'f32
  for (t, x) in v:
    let w = c.w.getOrDefault(t, 0)
    if w != 0: s += w * x
  s / sqrt(c.sumsq)

proc simCC*(a, b: Centroid): float32 =
  if a.sumsq <= 0 or b.sumsq <= 0: return 0
  let (small, big) = if a.w.len <= b.w.len: (a, b) else: (b, a)
  var s = 0'f32
  for t, x in small.w:
    let y = big.w.getOrDefault(t, 0)
    if y != 0: s += x * y
  s / sqrt(a.sumsq * b.sumsq)

proc topTerms*(c: Centroid, n: int): seq[string] =
  var cand: seq[(float32, uint32)]
  for t, x in c.w:
    if (t and 0x80000000'u32) == 0 and t in termNames: cand.add (x, t)
  cand.sort(proc(a, b: (float32, uint32)): int = cmp(b[0], a[0]))
  for i in 0 ..< min(n, cand.len):
    var w = termNames[cand[i][1]]
    if w.len > 0 and w[0] in {'a' .. 'z'}: w[0] = w[0].toUpperAscii
    result.add w

proc extractSummary*(a: Article): string =
  ## Best single sentence of the teaser (earliest, informative, <= 170 chars).
  let src = if a.teaser.len > 0: a.teaser else: a.content
  if src.len == 0: return ""
  var sents: seq[string]
  var cur = ""
  for i, c in src:
    cur.add c
    if c in {'.', '!', '?'} and (i + 1 >= src.len or src[i + 1] == ' ') and cur.len > 25:
      sents.add cur.strip
      cur.setLen 0
  if cur.strip.len > 0: sents.add cur.strip
  var best = ""
  var bestScore = -1.0
  for i, s in sents:
    if s.len < 25: continue
    let score = 1.0 / (1 + i).float - abs(s.len - 110).float / 400
    if score > bestScore:
      bestScore = score
      best = s
  if best.len == 0: best = sents[0]
  if best.len > 170:
    var cut = best.rfind(' ', 0, 166)
    if cut < 60: cut = 166
    best = best[0 ..< cut] & "\xE2\x80\xA6"
  best
