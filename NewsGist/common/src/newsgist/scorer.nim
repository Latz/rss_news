## Extractive ranking: term frequency x position bias x title overlap x length penalty.
## Analysis is computed once per article; select() is what the slider calls.
import std/[tables, sets, algorithm, math]
import ./[tokenizer, stopwords]

const
  TitleWeight = 1.0
  LeadFraction = 0.2
  LeadWeight = 1.5
  MinWords = 4
  MaxWords = 45

type
  Analysis* = object
    text*: string
    sents*: seq[Slice[int]]   ## byte spans into text
    scores*: seq[float]
    rank*: seq[int]           ## sentence indices, best first
    paraBreak*: seq[bool]     ## true if a blank line precedes the sentence

func sentence*(a: Analysis, i: int): string = a.text[a.sents[i]]

func lengthPenalty(words: int): float =
  if words < MinWords: 0.3
  elif words > MaxWords: max(0.3, MaxWords / words)
  else: 1.0

proc analyze*(text: string, title = ""): Analysis =
  ## `title` (optional): sentences sharing content words with it are boosted by up to 1 + TitleWeight.
  result.text = text
  result.sents = splitSentences(text)
  let n = result.sents.len
  result.scores = newSeq[float](n)
  result.paraBreak = newSeq[bool](n)
  if n == 0: return

  var tf = initTable[string, int]()
  var sentWords = newSeq[seq[string]](n)
  var totalWords = newSeq[int](n)
  for i, sp in result.sents:
    for w in text[sp].wordsLower:
      inc totalWords[i]
      if w.len < 2 or isStopWord(w): continue
      sentWords[i].add w
      tf.mgetOrPut(w, 0).inc

  var titleWords = initHashSet[string]()
  for w in title.wordsLower:
    if w.len >= 2 and not isStopWord(w): titleWords.incl w

  for i, sp in result.sents:
    var sum = 0.0
    for w in sentWords[i]: sum += tf[w].float
    var titleBoost = 1.0
    if titleWords.len > 0:
      var seen = initHashSet[string]()
      for w in sentWords[i]:
        if w in titleWords: seen.incl w
      titleBoost += TitleWeight * seen.len.float / titleWords.len.float
    let wc = totalWords[i]
    # normalised by sqrt(length) so long sentences do not win by size alone
    let base = if sentWords[i].len == 0: 0.0 else: sum / sqrt(sentWords[i].len.float)
    let pos = if i.float < n.float * LeadFraction: LeadWeight else: 1.0
    result.scores[i] = base * pos * titleBoost * lengthPenalty(wc)
    if i > 0:
      var nl = 0
      for p in result.sents[i - 1].b + 1 ..< sp.a:
        if text[p] == '\n': inc nl
      result.paraBreak[i] = nl >= 2

  result.rank = newSeq[int](n)
  for i in 0 ..< n: result.rank[i] = i
  let sc = result.scores
  result.rank.sort(proc(x, y: int): int =
    if sc[x] != sc[y]: cmp(sc[y], sc[x])
    else: cmp(x, y))                       # ties: earlier sentence first

func keepCount*(n: int, ratio: float): int =
  if n == 0: 0 else: clamp(int(round(n.float * ratio)), 1, n)

func select*(a: Analysis, ratio: float): seq[int] =
  ## Indices of the retained sentences in original order.
  let k = keepCount(a.sents.len, ratio)
  result = a.rank[0 ..< k]
  result.sort()
