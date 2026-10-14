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

proc segments(t: string): seq[string] =
  for p in t.split(','): result.add p.strip()

proc wordCount(s: string): int = strutils.splitWhitespace(s).len

proc looksLikePerson(seg: string): bool =
  var ws = strutils.splitWhitespace(seg)
  while ws.len > 0 and ws[0] in ["Prof.", "Dr.", "Prof", "Dr"]: ws.delete(0)
  if ws.len < 2 or ws.len > 4: return false
  for w in ws:
    if not isUpper(w.runeAt(0)): return false
  true

proc leadsTopic(seg: string): bool =
  let l = seg.toLowerAscii
  l.startsWith("zu ") or l.startsWith("zum ") or l.startsWith("zur ") or l.startsWith("über ") or
    l.startsWith("mit informationen")

proc isQuoteStart(t: string): bool =
  t.startsWith("\"") or t.startsWith("„") or t.startsWith("“") or t.startsWith("»")

proc cleanTitle*(t: string): string =
  ## Title without the speaker preamble of correspondent items; unchanged for ordinary headlines.
  var segs = t.segments
  if segs.len < 2: return t
  let quoted = isQuoteStart(t)
  var skip = if quoted: 1 else: 0
  var k = -1
  for i in skip + (if quoted: 0 else: 1) ..< segs.len:
    if leadsTopic(segs[i]): (k = i; break)
  if k < 0:
    # `"Quote", ARD-Reporter zur Festnahme ...`: only the quote goes
    return if quoted: segs[1 .. ^1].join(", ") else: t
  if not (quoted or looksLikePerson(segs[0])) or k - skip > 4: return t
  for i in skip ..< k:
    if segs[i].anyIt(it in Digits): return t     # "Ex-BND-Chef Hanning, 82, zu ..." is a headline, not a speaker
  segs[k .. ^1].join(", ")

proc isDigest*(t: string): bool =
  ## "A, B, C" listing of short items: several topics in one title.
  let segs = t.segments
  if segs.len < 3: return false
  for s in segs:
    if wordCount(s) > 4 or leadsTopic(s): return false
  true

type Engine = object
  vocab: Table[string, int32]
  stop: Table[string, bool]
  df: seq[int32]
  w: seq[float32]

proc intern(e: var Engine, tok: string): int32 =
  result = e.vocab.getOrDefault(tok, -1)
  if result < 0:
    result = int32(e.df.len)
    e.vocab[tok] = result
    e.df.add 0

proc tokenize(e: var Engine, text: string, outTerms: var seq[int32]) =
  var tok = newStringOfCap(24)
  template flush() =
    if tok.len >= 3:
      # crude suffix stripping
      if tok.len > 5 and tok.endsWith("ing"): tok.setLen(tok.len - 3)
      elif tok.len > 4 and tok.endsWith("ed"): tok.setLen(tok.len - 2)
      elif tok.len > 4 and tok.endsWith("es"): tok.setLen(tok.len - 2)
      elif tok.len > 3 and tok[^1] == 's' and tok[^2] != 's': tok.setLen(tok.len - 1)
      if tok.len >= 3 and not e.stop.hasKey(tok): outTerms.add e.intern(tok)
    tok.setLen(0)
  for c in text:
    if c in {'a'..'z', '0'..'9'} or c.ord >= 128: tok.add c
    elif c in {'A'..'Z'}: tok.add char(c.ord + 32)
    else: flush()
  flush()

proc pairSim(a, b: seq[int32], w: seq[float32], wa, wb: float32): float32 =
  var i, j = 0
  var shared = 0'f32
  while i < a.len and j < b.len:
    if a[i] == b[j]:
      shared += w[a[i]]
      inc i; inc j
    elif a[i] < b[j]: inc i
    else: inc j
  if wa <= 0 or wb <= 0: 0'f32 else: shared / sqrt(wa * wb)

proc cluster*(arts: var seq[Article]): seq[Story] =
  ## Rebuilds story assignment for every article. `arts` is re-sorted by timestamp.
  arts.sort(proc(x, y: Article): int = cmp(x.ts, y.ts))
  var e: Engine
  for s in stopWords: e.stop[s] = true
  let n = arts.len
  if n == 0: return

  # recurring series: one title seen 3+ times over more than a day ("tagesschau in Einfacher Sprache")
  var seenTitle = initTable[string, tuple[n: int, first, last: int64]]()
  for a in arts:
    let k = a.title.toLowerAscii
    var r = seenTitle.getOrDefault(k, (0, a.ts, a.ts))
    inc r.n
    r.last = a.ts
    seenTitle[k] = r

  # 1. terms
  var buf: seq[int32]
  for a in arts.mitems:
    buf.setLen(0)
    let r = seenTitle[a.title.toLowerAscii]
    if not ((r.n >= 3 and r.last - r.first > 86400) or isDigest(a.title)):
      e.tokenize(cleanTitle(a.title), buf)
      if a.snippet != a.title: e.tokenize(a.snippet, buf)   # tagesschau repeats the title as snippet
    buf.sort()
    a.terms.setLen(0)
    var prev = -1'i32
    for t in buf:
      if t != prev: a.terms.add t
      prev = t
    for t in a.terms: inc e.df[t]

  # 2. weights
  let maxDf = max(6, n div MaxDfDiv)
  e.w = newSeq[float32](e.df.len)
  for t in 0 ..< e.df.len:
    let d = e.df[t]
    e.w[t] = if d < 2 or d > maxDf: 0'f32 else: float32(ln((n + 1).float / (d.float + 0.5)))
  for a in arts.mitems:
    a.wsum = 0
    for t in a.terms: a.wsum += e.w[t]

  # 3. chronological assignment
  var inv = newSeq[seq[int32]](e.df.len)
  var prof = initTable[int64, int32]()
  var acc: seq[float32]
  var cnt: seq[int32]
  var touched: seq[int32]
  var rare: seq[int32]       # per candidate story: shared terms with df <= RareDf

  for ai in 0 ..< n:
    template a: untyped = arts[ai]
    touched.setLen(0)
    if a.wsum > 0:
      for t in a.terms:
        let wt = e.w[t]
        if wt <= 0: continue
        for s in inv[t]:
          if a.ts - result[s].last > MaxGapSecs: continue
          if cnt[s] == 0: touched.add s
          let c = prof.getOrDefault((int64(s) shl 32) or int64(t), 0)
          acc[s] += wt * (if c >= 2 or result[s].arts.len <= 2: 1.0'f32 else: 0.75'f32)
          inc cnt[s]
          if e.df[t] <= RareDf: inc rare[s]
    var best = -1'i32
    var bestScore = 0'f32
    for s in touched:
      let sc = acc[s] / a.wsum
      if cnt[s] >= 2 and sc >= JoinThreshold and sc > bestScore and
         (rare[s] >= RareMin or cnt[s] >= ManyShared):
        bestScore = sc
        best = s
    if best < 0:
      best = int32(result.len)
      result.add Story(first: a.ts, last: a.ts)
      acc.add 0
      cnt.add 0
      rare.add 0
      a.parent = -1
      a.novelty = 0
    else:
      a.novelty = max(0'f32, 1'f32 - bestScore)
      # causal parent: most similar among the story's recent articles
      template sa: untyped = result[best].arts
      var bp = -1'i32
      var bs = -1'f32
      for k in countdown(sa.high, max(0, sa.len - ParentWindow)):
        template b: untyped = arts[sa[k]]
        let sm = pairSim(a.terms, b.terms, e.w, a.wsum, b.wsum)
        if sm > bs:
          bs = sm
          bp = sa[k]
      a.parent = bp
      a.sim = max(bs, 0'f32)
      a.turning = a.novelty >= TurningNovelty and sa.len >= 2
    a.story = best
    for s in touched:
      acc[s] = 0
      cnt[s] = 0
      rare[s] = 0
    result[best].arts.add int32(ai)
    result[best].last = a.ts
    for t in a.terms:
      if e.w[t] <= 0: continue
      let key = (int64(best) shl 32) or int64(t)
      let c = prof.getOrDefault(key, 0)
      if c == 0: inv[t].add best
      prof[key] = c + 1

  # 4. branch rows
  for st in result.mitems:
    var lastInRow: array[MaxRows, int32]
    for r in 0 ..< MaxRows: lastInRow[r] = -1
    var used = 0
    for ai in st.arts:
      template a: untyped = arts[ai]
      var r = 0
      if a.parent >= 0:
        let pr = int(arts[a.parent].sub)
        if lastInRow[pr] == a.parent: r = pr
        else: r = min(used, MaxRows - 1)
      a.sub = int16(r)
      lastInRow[r] = ai
      used = max(used, r + 1)
    st.rows = int16(max(used, 1))
