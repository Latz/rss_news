## Topic coverage ("how many sources mention this") and related-story lookup.
import std/[strutils, tables, bitops, sets, math, unicode]
import types

const Stop = ["that", "this", "with", "from", "have", "will", "your", "about", "after", "what",
  "when", "into", "more", "been", "than", "their", "they", "over", "says", "just", "were", "does",
  "could", "would", "should", "here", "there", "which", "while", "being", "also", "only",
  "make", "makes", "made", "first", "year", "years", "week", "news", "report", "reports",
  # German: the feeds are mostly German now, these would count as shared topic words
  "nach", "eine", "einer", "einem", "einen", "eines", "nicht", "auch", "gegen", "beim", "noch", "über", "unter",
  "sind", "wird", "werden", "wurde", "wieder", "schon", "mehr", "sein", "seine", "ihre", "ihren", "ihrer", "diese",
  "dieser", "dieses", "durch", "zwischen", "dass", "oder", "aber", "wenn", "weil", "sich", "dann", "doch", "kann",
  "soll", "will", "muss", "heute", "jetzt", "neue", "neuer", "neues", "neuen", "alle", "viele", "ganz", "erst",
  "drei", "vier", "fünf", "sechs", "sieben", "acht", "zehn", "hundert", "tausende", "hunderte", "mehrere", "warum",
  "live", "ticker", "video", "bilder", "fotos", "newsblog", "liveblog", "kommentar", "analyse", "interview"]

var stopSet = initHashSet[string]()
for w in Stop: stopSet.incl w

proc tokens*(title: string): seq[string] =
  ## Lowercase words of at least 4 letters, umlauts and ß included ("Fußball-Bundesliga" stays one word).
  var cur = ""
  var letters = 0
  template flush =
    if letters >= 4 and cur notin stopSet and cur notin result: result.add cur
    cur.setLen 0
    letters = 0
  var pos = 0
  while pos < title.len:
    let ch = title[pos]
    if ch.ord < 128:                                       # fast path, no rune decoding
      if ch in {'a' .. 'z', 'A' .. 'Z', '0' .. '9', '-'}:
        cur.add toLowerAscii(ch)
        inc letters
      else: flush()
      inc pos
    else:
      var rune: Rune
      fastRuneAt(title, pos, rune, true)
      if rune.isAlpha:
        cur.add $rune.toLower
        inc letters
      else: flush()
  flush()

const
  StemRunes* = 5          ## serbien / serbischer -> serbi, explosionen -> explo
  SameTitleWeight* = 0.3  ## weighted share of title stems that makes two reports one story (tuned on real feeds)
  SameTitleStems = 3      ## and at least this many shared stems
  GenericStem = 60        ## a stem in more titles than this is too generic to find candidates by

proc stem*(word: string): string =
  ## The first StemRunes characters of a word, cut on a UTF-8 boundary.
  var runes = 0
  var cut = 0
  while cut < word.len and runes < StemRunes:
    inc cut
    while cut < word.len and (word[cut].ord and 0xC0) == 0x80: inc cut
    inc runes
  word[0 ..< cut]

proc titleStems*(title: string): seq[string] =
  ## Stems of the meaningful title words, hyphenated words split: the local, AI-free key of a story.
  for token in tokens(title):
    for part in token.split('-'):
      if part.runeLen < 4 or part in stopSet or part.allCharsInSet(Digits): continue
      let s = stem(part)
      if s notin result: result.add s

type TitleIndex* = object
  ## Title stems as numbers, each weighted by rarity over the whole list; rows are added one by one.
  rows: seq[seq[int32]]       # stem ids of every title, by position
  total: seq[float]           # summed weight of each title
  weight: seq[float]          # by stem id
  postings: seq[seq[int32]]   # stem id -> positions added so far
  times: seq[int64]
  stamp: seq[int32]           # candidate dedup per query

proc initTitleIndex*(titles: seq[seq[string]], times: seq[int64]): TitleIndex =
  var ids = initTable[string, int32]()
  var counts: seq[int]
  for stems in titles:
    var row: seq[int32]
    for s in stems:
      let id = ids.mgetOrPut(s, int32(ids.len))
      if id.int == counts.len: counts.add 0
      inc counts[id]
      row.add id
    result.rows.add row
  for count in counts: result.weight.add ln(titles.len.float / count.float)
  for row in result.rows:
    var sum = 0.0
    for id in row: sum += result.weight[id]
    result.total.add sum
  result.postings.setLen counts.len
  result.times = times
  result.stamp = newSeq[int32](titles.len)

proc similarTitle*(index: var TitleIndex, pos: int, maxSecs: int64): bool =
  ## A title added before reports the same event: weighted Jaccard of the stems >= SameTitleWeight.
  let mine = index.rows[pos]
  for id in mine:
    if index.postings[id].len > GenericStem: continue
    for other in index.postings[id]:
      if index.stamp[other] == int32(pos + 1): continue
      index.stamp[other] = int32(pos + 1)
      if abs(index.times[other] - index.times[pos]) > maxSecs: continue
      var shared = 0.0
      var count = 0
      for s in mine:
        if s in index.rows[other]:
          shared += index.weight[s]
          inc count
      let both = index.total[pos] + index.total[other] - shared
      if count >= SameTitleStems and both > 0 and shared / both >= SameTitleWeight: return true

proc add*(index: var TitleIndex, pos: int) =
  for id in index.rows[pos]: index.postings[id].add int32(pos)

proc storyTokens*(story: Story): seq[string] =
  ## Title tokens plus the AI keywords: English names make the same event meet across languages.
  result = tokens(story.title)
  if story.kw.len > 0:
    for token in tokens(story.kw):
      if token notin result: result.add token

const SigWindow* = 1500    ## only the newest stories get signatures / cover

proc sigOf(toks: seq[string]): array[4, uint64] =
  for token in toks:
    let bucket = int(fnv64(token) mod 256)
    result[bucket shr 6] = result[bucket shr 6] or (1'u64 shl (bucket and 63))

proc recomputeCover*(stories: var seq[Story], now: int64) =
  ## cover = number of distinct feeds with a story that shares >= 2 meaningful
  ## title tokens with this one (a pair overlap, not just a common word).
  var post = initTable[string, seq[int32]]()
  var toks: seq[seq[string]]
  for i in 0 ..< stories.len:
    stories[i].cover = 0
    if now - stories[i].t > 48 * 3600 or i >= SigWindow: break   # newest-first; bound the O(n) work
    toks.add storyTokens(stories[i])
    stories[i].sig = sigOf(toks[i])
    for token in toks[i]:
      post.mgetOrPut(token, @[]).add int32(i)
  for i in 0 ..< toks.len:
    var overlap = initTable[int32, int]()
    for token in toks[i]:
      let postings = post[token]
      if postings.len > 60: continue                          # too generic to be a signal
      for j in postings:
        if j != int32(i): overlap.mgetOrPut(j, 0).inc
    var mask = 1'u64 shl (stories[i].feed and 63)
    var found = false
    for j, count in overlap:
      if count >= 2 and stories[j].feed != stories[i].feed:
        mask = mask or (1'u64 shl (stories[j].feed and 63))
        found = true
    if found: stories[i].cover = uint8(min(countSetBits(mask), 99))

proc related*(stories: seq[Story], sel: int, limit = 6): seq[int] =
  let base = storyTokens(stories[sel])
  if base.len == 0: return
  let baseSignature = sigOf(base)
  var scored: seq[(int, int)]
  for i in 0 ..< min(stories.len, SigWindow):
    if i == sel: continue
    if abs(stories[i].t - stories[sel].t) > 72 * 3600: continue
    if stories[i].feed == stories[sel].feed: continue
    var bits = 0
    for k in 0 ..< 4: bits += countSetBits(baseSignature[k] and stories[i].sig[k])
    if bits < 2: continue                       # cheap prefilter, then verify exactly
    var shared = 0
    for token in storyTokens(stories[i]):
      if token in base: inc shared
    if shared >= 2: scored.add (shared, i)
  for _ in 0 ..< limit:
    var bestIndex = -1
    for k in 0 ..< scored.len:
      if scored[k][0] > 0 and (bestIndex < 0 or scored[k][0] > scored[bestIndex][0]): bestIndex = k
    if bestIndex < 0: break
    result.add scored[bestIndex][1]
    scored[bestIndex][0] = 0
