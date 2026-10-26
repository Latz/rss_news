## Contrast of one story's coverage: which articles sit at the sceptical and the optimistic end,
## and what wording differs between the two halves.
import std/[unicode, algorithm, tables, sets]
import ./[model, lexicon, cluster]

const
  MinSpread* = 0.05'f32    ## below this tone difference the coverage counts as uniform
  MaxTerms = 5

type
  Contrast* = object
    order*: seq[int]                      ## indices into the input, ascending tone
    left*, right*: int                    ## index of the most sceptical / most optimistic article (-1 if none)
    spread*: float32                      ## tone difference between the two
    leftTerms*, rightTerms*: seq[string]  ## tone-carrying words used (negative on the left, positive on the right)
    leftOnly*, rightOnly*: seq[string]    ## keywords that appear only in one half of the coverage

proc splitWords(text: string): seq[string] =
  var i = 0
  while i < text.len:
    var rune: Rune
    let start = i
    fastRuneAt(text, i, rune)
    if rune.isAlpha:
      var j = i
      while j < text.len:
        var nextRune: Rune
        var k = j
        fastRuneAt(text, k, nextRune)
        if nextRune.isAlpha: j = k else: break
      result.add text[start ..< j]
      i = j

proc toneTerms(dots: openArray[Dot], idxs: seq[int], negative: bool): seq[string] =
  var best = initTable[string, float32]()     # lowercase word -> |weight|
  for i in idxs:
    for w in splitWords(dots[i].title & " " & dots[i].teaser):
      let low = w.toLower
      if low.runeLen < 4: continue
      var entry: Entry
      if lookup(lgUnknown, low, entry) and entry.w != 0 and (entry.w < 0) == negative:
        best[low] = max(best.getOrDefault(low), abs(entry.w))
  var ranked: seq[(float32, string)]
  for w, left in best: ranked.add (left, w)
  ranked.sort(proc (left, right: (float32, string)): int =
    result = cmp(right[0], left[0])
    if result == 0: result = cmp(left[1], right[1]))
  for k in 0 ..< min(MaxTerms, ranked.len): result.add ranked[k][1]

proc onlyWords(dots: openArray[Dot], left, right: seq[int]): seq[string] =
  var inB = initHashSet[string]()
  for i in right:
    for (word, _) in keywords(dots[i].title, dots[i].teaser): inB.incl word
  var count = initTable[string, int]()
  var surf = initTable[string, string]()
  for i in left:
    for (word, w) in keywords(dots[i].title, dots[i].teaser):
      if word in inB: continue
      count[word] = count.getOrDefault(word) + 1
      if not surf.hasKey(word): surf[word] = w
  var ranked: seq[(int, string)]
  for word, wordCount in count: ranked.add (wordCount, word)
  ranked.sort(proc (x, y: (int, string)): int =
    result = cmp(y[0], x[0])
    if result == 0: result = cmp(surf[x[1]].len, surf[y[1]].len) * -1
    if result == 0: result = cmp(x[1], y[1]))
  for k in 0 ..< min(MaxTerms, ranked.len): result.add surf[ranked[k][1]]

proc compareStory*(dots: seq[Dot]): Contrast =
  ## `dots` are the articles of one story. Needs at least two to say anything.
  result.left = -1; result.right = -1
  let n = dots.len
  if n == 0: return
  result.order = newSeq[int](n)
  for i in 0 ..< n: result.order[i] = i
  result.order.sort(proc (left, right: int): int =
    result = cmp(dots[left].x, dots[right].x)
    if result == 0: result = cmp(dots[left].id, dots[right].id))
  result.left = result.order[0]
  result.right = result.order[n - 1]
  result.spread = dots[result.right].x - dots[result.left].x
  if n < 2: return
  let half = n div 2
  let lower = result.order[0 ..< half]
  let upper = result.order[n - half ..< n]
  result.leftTerms = toneTerms(dots, lower, true)
  result.rightTerms = toneTerms(dots, upper, false)
  result.leftOnly = onlyWords(dots, lower, upper)
  result.rightOnly = onlyWords(dots, upper, lower)
