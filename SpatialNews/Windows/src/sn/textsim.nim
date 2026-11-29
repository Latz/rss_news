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
  for character in text:
    if character.isAlphaNumeric or character.ord >= 128: cur.add toLowerAscii(character)
    else: flush()
  flush()

proc capTokens*(text: string): HashSet[string] =
  ## Lower-cased stems of capitalised words that are not sentence-initial (names, places).
  var cur = ""
  var idx = 0
  template flush() =
    if cur.len >= 3:
      let lowered = cur.toLowerAscii
      if idx > 0 and cur[0] in {'A' .. 'Z'} and lowered notin stopwords: result.incl stem(lowered)
    if cur.len > 0: inc idx
    cur.setLen 0
  for character in text:
    if character.isAlphaNumeric or character.ord >= 128: cur.add character
    else: flush()
  flush()

proc uniHash(w: string): uint32 = uint32(hash(w) and 0x7fffffff)
proc biHash(first, second: string): uint32 = uint32(hash(first & " " & second) and 0x7fffffff) or 0x80000000'u32

proc buildVectors*(arts: var Table[string, Article], liked: Table[uint32, float32]) =
  ## Fills `vec` for every article (L2-normalised TF-IDF).
  discard liked
  var docFreq = initTable[uint32, int]()
  var tfs: seq[(ptr Article, Table[uint32, float32])]
  for _, first in arts.mpairs:
    var termFreq = initTable[uint32, float32]()
    let titleWords = words(first.title)
    let caps = capTokens(first.title)
    for i, w in titleWords:
      let h = uniHash(w)
      termNames[h] = w
      termFreq[h] = termFreq.getOrDefault(h, 0) + (if w in caps: 3.5'f32 else: 2'f32)
      if i > 0: (let second = biHash(titleWords[i - 1], w); termFreq[second] = termFreq.getOrDefault(second, 0) + 2)
    var n = 0
    for w in words(first.teaser):
      let h = uniHash(w)
      if h notin termNames: termNames[h] = w
      termFreq[h] = termFreq.getOrDefault(h, 0) + 1
      inc n
      if n > 60: break
    for h in termFreq.keys: docFreq[h] = docFreq.getOrDefault(h, 0) + 1
    tfs.add (addr first, termFreq)
  let N = max(1, arts.len).float32
  for (first, termFreq) in tfs.mitems:
    var vector: TermVec
    var norm = 0'f32
    for h, frequency in termFreq:
      let w = (1 + ln(frequency)) * ln(1 + N / docFreq[h].float32)
      vector.add (h, w)
      norm += w * w
    norm = sqrt(norm)
    if norm > 0:
      for entry in vector.mitems: entry.w /= norm
    vector.sort(proc(x, y: TermW): int = cmp(x.t, y.t))
    first.vec = vector

proc dot*(first, second: TermVec): float32 =
  var i, j = 0
  while i < first.len and j < second.len:
    if first[i].t == second[j].t:
      result += first[i].w * second[j].w
      inc i
      inc j
    elif first[i].t < second[j].t: inc i
    else: inc j

type Centroid* = object
  w*: Table[uint32, float32]
  sumsq*: float32

proc add*(centroid: var Centroid, vector: TermVec, scale: float32 = 1) =
  for (t, x) in vector:
    let old = centroid.w.getOrDefault(t, 0)
    let newWeight = old + x * scale
    centroid.sumsq += newWeight * newWeight - old * old
    centroid.w[t] = newWeight

proc addCentroid*(centroid: var Centroid, other: Centroid) =
  if other.sumsq <= 0: return
  let scale = 1 / sqrt(other.sumsq)
  for term, x in other.w:
    let old = centroid.w.getOrDefault(term, 0)
    let newWeight = old + x * scale
    centroid.sumsq += newWeight * newWeight - old * old
    centroid.w[term] = newWeight

proc sim*(centroid: Centroid, vector: TermVec): float32 =
  if centroid.sumsq <= 0: return 0
  var s = 0'f32
  for (t, x) in vector:
    let w = centroid.w.getOrDefault(t, 0)
    if w != 0: s += w * x
  s / sqrt(centroid.sumsq)

proc simCC*(first, second: Centroid): float32 =
  if first.sumsq <= 0 or second.sumsq <= 0: return 0
  let (small, big) = if first.w.len <= second.w.len: (first, second) else: (second, first)
  var s = 0'f32
  for term, x in small.w:
    let y = big.w.getOrDefault(term, 0)
    if y != 0: s += x * y
  s / sqrt(first.sumsq * second.sumsq)

proc topTerms*(centroid: Centroid, n: int): seq[string] =
  var cand: seq[(float32, uint32)]
  for term, x in centroid.w:
    if (term and 0x80000000'u32) == 0 and term in termNames: cand.add (x, term)
  cand.sort(proc(first, second: (float32, uint32)): int = cmp(second[0], first[0]))
  for i in 0 ..< min(n, cand.len):
    var w = termNames[cand[i][1]]
    if w.len > 0 and w[0] in {'a' .. 'z'}: w[0] = w[0].toUpperAscii
    result.add w

proc extractSummary*(first: Article): string =
  ## Best single sentence of the teaser (earliest, informative, <= 170 chars).
  let src = if first.teaser.len > 0: first.teaser else: first.content
  if src.len == 0: return ""
  var sents: seq[string]
  var cur = ""
  for i, centroid in src:
    cur.add centroid
    if centroid in {'.', '!', '?'} and (i + 1 >= src.len or src[i + 1] == ' ') and cur.len > 25:
      sents.add cur.strip
      cur.setLen 0
  if cur.strip.len > 0: sents.add cur.strip
  var best = ""
  var bestScore = -1.0
  for i, sentence in sents:
    if sentence.len < 25: continue
    let score = 1.0 / (1 + i).float - abs(sentence.len - 110).float / 400
    if score > bestScore:
      bestScore = score
      best = sentence
  if best.len == 0: best = sents[0]
  if best.len > 170:
    var cut = best.rfind(' ', 0, 166)
    if cut < 60: cut = 166
    best = best[0 ..< cut] & "\xE2\x80\xA6"
  best
