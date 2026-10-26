## Topic coverage ("how many sources mention this") and related-story lookup.
import std/[strutils, tables, bitops, sets]
import types

const Stop = ["that", "this", "with", "from", "have", "will", "your", "about", "after", "what",
  "when", "into", "more", "been", "than", "their", "they", "over", "says", "just", "were", "does",
  "could", "would", "should", "here", "there", "which", "while", "being", "also", "only",
  "make", "makes", "made", "first", "year", "years", "week", "news", "report", "reports"]

var stopSet = initHashSet[string]()
for w in Stop: stopSet.incl w

proc tokens*(title: string): seq[string] =
  var cur = ""
  template flush =
    if cur.len >= 4 and cur notin stopSet and cur notin result: result.add cur
    cur.setLen 0
  for ch in title:
    if ch in {'a' .. 'z', 'A' .. 'Z', '0' .. '9', '-'}: cur.add toLowerAscii(ch)
    else: flush()
  flush()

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
