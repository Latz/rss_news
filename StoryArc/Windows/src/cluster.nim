## Offline heuristic story clustering and causal-graph construction.
##
## Pipeline (deterministic, rebuilt from the article list; ~ms for 10k items):
##   1. tokenize title+snippet -> interned term ids, document frequencies
##   2. idf weights; ubiquitous / singleton terms get weight 0
##   3. articles processed chronologically; each joins the story whose profile
##      covers the largest idf-weighted share of the article (inverted index),
##      or opens a new story
##   4. inside a story each article gets a causal parent (most similar earlier
##      article), a novelty score (turning points) and a branch row
import std/[tables, math, algorithm, strutils, unicode, sequtils]
import model

const
  JoinThreshold = 0.42'f32
  RareDf {.intdefine.} = 12            ## a shared term this rare is real evidence of the same topic
  MaxDfDiv {.intdefine.} = 25          ## terms in more than n/MaxDfDiv articles are filler (weight 0)
  RareMin {.intdefine.} = 2            ## how many rare shared terms count as evidence (a single one may be a filler like "zahl")
  ManyShared {.intdefine.} = 3         ## ...or this many shared weighted terms of any rarity
  MaxGapSecs = 21 * 86400
  ParentWindow = 80
  MaxRows = 7
  TurningNovelty = 0.5'f32

const stopWords = [
  # english
  "the", "and", "for", "with", "that", "this", "from", "have", "has", "had", "are", "was", "were",
  "will", "would", "could", "should", "its", "his", "her", "their", "they", "them", "than", "then",
  "into", "over", "after", "before", "about", "more", "most", "new", "says", "said", "say", "not",
  "but", "you", "your", "can", "may", "how", "why", "what", "who", "when", "where", "which", "out",
  "all", "one", "two", "also", "been", "being", "just", "here", "there", "now", "off", "get", "gets",
  # german
  "der", "die", "das", "und", "ist", "für", "mit", "von", "den", "dem", "des", "ein", "eine", "einen",
  "einer", "auf", "sich", "nicht", "auch", "wie", "nach", "bei", "aus", "wird", "wurde", "sind", "hat",
  "haben", "mehr", "oder", "zum", "zur", "über", "als", "um", "nur", "noch", "dass", "sein", "ihre",
  # editorial furniture: broadcasters and reporter roles say nothing about the topic
  "ard", "zdf", "swr", "ndr", "wdr", "mdr", "rbb", "dlf", "tagesschau", "tagesthemen", "korrespondent",
  "korrespondentin", "reporter", "reporterin",
]

# --- title preprocessing -------------------------------------------------------------------------------------------
# Correspondent items read "\"Quote\", Name, ARD Berlin, zum Rücktritt von X": the speaker is noise, the topic starts at
# "zum/zur/zu/über". Digest titles ("A, B, C") mix several topics and must not pull other articles into a story.

proc segments(title: string): seq[string] =
  for part in title.split(','): result.add part.strip()

proc wordCount(text: string): int = strutils.splitWhitespace(text).len

proc looksLikePerson(seg: string): bool =
  var words = strutils.splitWhitespace(seg)
  while words.len > 0 and words[0] in ["Prof.", "Dr.", "Prof", "Dr"]: words.delete(0)
  if words.len < 2 or words.len > 4: return false
  for w in words:
    if not isUpper(w.runeAt(0)): return false
  true

proc leadsTopic(seg: string): bool =
  let lowered = seg.toLowerAscii
  lowered.startsWith("zu ") or lowered.startsWith("zum ") or lowered.startsWith("zur ") or lowered.startsWith("über ") or
    lowered.startsWith("mit informationen")

proc isQuoteStart(title: string): bool =
  title.startsWith("\"") or title.startsWith("„") or title.startsWith("“") or title.startsWith("»")

proc cleanTitle*(title: string): string =
  ## Title without the speaker preamble of correspondent items; unchanged for ordinary headlines.
  var segs = title.segments
  if segs.len < 2: return title
  let quoted = isQuoteStart(title)
  var skip = if quoted: 1 else: 0
  var k = -1
  for i in skip + (if quoted: 0 else: 1) ..< segs.len:
    if leadsTopic(segs[i]): (k = i; break)
  if k < 0:
    # `"Quote", ARD-Reporter zur Festnahme ...`: only the quote goes
    return if quoted: segs[1 .. ^1].join(", ") else: title
  if not (quoted or looksLikePerson(segs[0])) or k - skip > 4: return title
  for i in skip ..< k:
    if segs[i].anyIt(it in Digits): return title     # "Ex-BND-Chef Hanning, 82, zu ..." is a headline, not a speaker
  segs[k .. ^1].join(", ")

proc isDigest*(title: string): bool =
  ## "A, B, C" listing of short items: several topics in one title.
  let segs = title.segments
  if segs.len < 3: return false
  for segment in segs:
    if wordCount(segment) > 4 or leadsTopic(segment): return false
  true

type Engine = object
  vocab: Table[string, int32]
  stop: Table[string, bool]
  df: seq[int32]
  w: seq[float32]

proc intern(engine: var Engine, tok: string): int32 =
  result = engine.vocab.getOrDefault(tok, -1)
  if result < 0:
    result = int32(engine.df.len)
    engine.vocab[tok] = result
    engine.df.add 0

proc tokenize(engine: var Engine, text: string, outTerms: var seq[int32]) =
  var tok = newStringOfCap(24)
  template flush() =
    if tok.len >= 3:
      # crude suffix stripping
      if tok.len > 5 and tok.endsWith("ing"): tok.setLen(tok.len - 3)
      elif tok.len > 4 and tok.endsWith("ed"): tok.setLen(tok.len - 2)
      elif tok.len > 4 and tok.endsWith("es"): tok.setLen(tok.len - 2)
      elif tok.len > 3 and tok[^1] == 's' and tok[^2] != 's': tok.setLen(tok.len - 1)
      if tok.len >= 3 and not engine.stop.hasKey(tok): outTerms.add engine.intern(tok)
    tok.setLen(0)
  for character in text:
    if character in {'a'..'z', '0'..'9'} or character.ord >= 128: tok.add character
    elif character in {'A'..'Z'}: tok.add char(character.ord + 32)
    else: flush()
  flush()

proc pairSim(first, second: seq[int32], w: seq[float32], weightA, weightB: float32): float32 =
  var i, j = 0
  var shared = 0'f32
  while i < first.len and j < second.len:
    if first[i] == second[j]:
      shared += w[first[i]]
      inc i; inc j
    elif first[i] < second[j]: inc i
    else: inc j
  if weightA <= 0 or weightB <= 0: 0'f32 else: shared / sqrt(weightA * weightB)

proc cluster*(arts: var seq[Article]): seq[Story] =
  ## Rebuilds story assignment for every article. `arts` is re-sorted by timestamp.
  arts.sort(proc(x, y: Article): int = cmp(x.ts, y.ts))
  var engine: Engine
  for stopWord in stopWords: engine.stop[stopWord] = true
  let n = arts.len
  if n == 0: return

  # recurring series: one title seen 3+ times over more than a day ("tagesschau in Einfacher Sprache")
  var seenTitle = initTable[string, tuple[n: int, first, last: int64]]()
  for article in arts:
    let k = article.title.toLowerAscii
    var seen = seenTitle.getOrDefault(k, (0, article.ts, article.ts))
    inc seen.n
    seen.last = article.ts
    seenTitle[k] = seen

  # 1. terms
  var buf: seq[int32]
  for article in arts.mitems:
    buf.setLen(0)
    let seen = seenTitle[article.title.toLowerAscii]
    if not ((seen.n >= 3 and seen.last - seen.first > 86400) or isDigest(article.title)):
      engine.tokenize(cleanTitle(article.title), buf)
      if article.snippet != article.title: engine.tokenize(article.snippet, buf)   # tagesschau repeats the title as snippet
    buf.sort()
    article.terms.setLen(0)
    var prev = -1'i32
    for title in buf:
      if title != prev: article.terms.add title
      prev = title
    for title in article.terms: inc engine.df[title]

  # 2. weights
  let maxDf = max(6, n div MaxDfDiv)
  engine.w = newSeq[float32](engine.df.len)
  for title in 0 ..< engine.df.len:
    let docFreq = engine.df[title]
    engine.w[title] = if docFreq < 2 or docFreq > maxDf: 0'f32 else: float32(ln((n + 1).float / (docFreq.float + 0.5)))
  for article in arts.mitems:
    article.wsum = 0
    for title in article.terms: article.wsum += engine.w[title]

  # 3. chronological assignment
  # inv[term]: the stories using the term, each with how many of its articles do; the count sits in the entry so the
  # hot candidate loop below needs no hash lookup (that was ~11M lookups per run at 20k articles)
  var inv = newSeq[seq[tuple[story, count: int32]]](engine.df.len)
  var prof = initTable[int64, int32]()    # (story, term) -> position in inv[term]
  var acc: seq[float32]
  var cnt: seq[int32]
  var touched: seq[int32]
  var rare: seq[int32]       # per candidate story: shared terms with df <= RareDf

  for articleIndex in 0 ..< n:
    template article: untyped = arts[articleIndex]
    touched.setLen(0)
    if article.wsum > 0:
      for title in article.terms:
        let weight = engine.w[title]
        if weight <= 0: continue
        for entry in inv[title]:
          let stopWord = entry.story
          if article.ts - result[stopWord].last > MaxGapSecs: continue
          if cnt[stopWord] == 0: touched.add stopWord
          let count = entry.count
          acc[stopWord] += weight * (if count >= 2 or result[stopWord].arts.len <= 2: 1.0'f32 else: 0.75'f32)
          inc cnt[stopWord]
          if engine.df[title] <= RareDf: inc rare[stopWord]
    var best = -1'i32
    var bestScore = 0'f32
    for stopWord in touched:
      let score = acc[stopWord] / article.wsum
      if cnt[stopWord] >= 2 and score >= JoinThreshold and score > bestScore and
         (rare[stopWord] >= RareMin or cnt[stopWord] >= ManyShared):
        bestScore = score
        best = stopWord
    if best < 0:
      best = int32(result.len)
      result.add Story(first: article.ts, last: article.ts)
      acc.add 0
      cnt.add 0
      rare.add 0
      article.parent = -1
      article.novelty = 0
    else:
      article.novelty = max(0'f32, 1'f32 - bestScore)
      # causal parent: most similar among the story's recent articles
      template sa: untyped = result[best].arts
      var bestParent = -1'i32
      var bestSim = -1'f32
      for k in countdown(sa.high, max(0, sa.len - ParentWindow)):
        template b: untyped = arts[sa[k]]
        let similarity = pairSim(article.terms, b.terms, engine.w, article.wsum, b.wsum)
        if similarity > bestSim:
          bestSim = similarity
          bestParent = sa[k]
      article.parent = bestParent
      article.sim = max(bestSim, 0'f32)
      article.turning = article.novelty >= TurningNovelty and sa.len >= 2
    article.story = best
    for stopWord in touched:
      acc[stopWord] = 0
      cnt[stopWord] = 0
      rare[stopWord] = 0
    result[best].arts.add int32(articleIndex)
    result[best].last = article.ts
    for title in article.terms:
      if engine.w[title] <= 0: continue
      let key = (int64(best) shl 32) or int64(title)
      let position = prof.getOrDefault(key, -1)
      if position < 0:
        prof[key] = int32(inv[title].len)
        inv[title].add (best, 1'i32)
      else: inc inv[title][position].count

  # 4. branch rows
  for story in result.mitems:
    var lastInRow: array[MaxRows, int32]
    for seen in 0 ..< MaxRows: lastInRow[seen] = -1
    var used = 0
    for articleIndex in story.arts:
      template article: untyped = arts[articleIndex]
      var seen = 0
      if article.parent >= 0:
        let parentSub = int(arts[article.parent].sub)
        if lastInRow[parentSub] == article.parent: seen = parentSub
        else: seen = min(used, MaxRows - 1)
      article.sub = int16(seen)
      lastInRow[seen] = articleIndex
      used = max(used, seen + 1)
    story.rows = int16(max(used, 1))
