## Article identity used for de-duplication across refreshes and restarts.

import std/[strutils, hashes, uri, tables, sets, unicode, sequtils, times, algorithm]
import ./model
import feedcore/identity
export identity.headlineKey # article identity, shared with the loader

proc keyIndex*(board: seq[Headline]): Table[string, int] =
  ## headlineKey -> board index (first occurrence wins).
  result = initTable[string, int]()
  for index, headline in board:
    let key = headlineKey(headline)
    if not result.hasKey(key): result[key] = index

proc leadIndex*(board: seq[Headline], byKey: Table[string, int], articleIndex: int): int =
  ## Board index of the lead article of the story article `articleIndex` belongs to
  ## (itself when it has no `clusterOf`, or its lead is no longer on the board).
  ## The chain length is bounded so a corrupt file can never loop forever.
  var current = articleIndex
  for _ in 0 ..< 16:
    let leadKey = board[current].clusterOf
    if leadKey.len == 0 or not byKey.hasKey(leadKey): return current
    let next = byKey[leadKey]
    if next == current: return current
    current = next
  current

proc publisherOf*(h: Headline): string =
  ## The publisher behind an article's feed, used to count "independent" sources:
  ## the registrable domain of the feed URL (www.spiegel.de and spiegel.de/wirtschaft
  ## are one publisher; bbc.co.uk keeps three labels). Falls back to the raw feed
  ## URL or the feed title when the URL has no host.
  var host = ""
  try: host = parseUri(h.feedUrl).hostname.toLowerAscii()
  except ValueError: discard
  if host.len == 0: return if h.feedUrl.len > 0: h.feedUrl else: h.feedTitle
  let labels = host.split('.')
  if labels.len <= 2: return host
  let topLevelDomain = labels[^1]
  let secondLevelLabel = labels[^2]
  let labelCount = if topLevelDomain.len == 2 and secondLevelLabel in ["co", "com", "org", "net", "gov", "ac", "edu"]: 3 else: 2
  labels[max(0, labels.len - labelCount) .. ^1].join(".")

# -- near-duplicate detection (local, no AI) -----------------------------------
## Agency items are often reprinted verbatim or with tiny edits by several feeds.
## Two signals, both cheap enough to compare a new article with the whole board
## (<= ~300 articles, so exact Jaccard is used; MinHash/SimHash would only pay off
## at millions of items):
##  1. normalised-title hash: lower-cased, punctuation and stopwords removed;
##  2. Jaccard similarity of word bigrams over the title + first 30 teaser words >= 85 %.
## Bigrams rather than trigrams: one changed word costs 2 bigrams, so a
## single-word edit in a ~35 word text still scores about 89 %.

const
  NearDupThreshold* = 0.85
  MinShingles*      = 4      # shorter texts are only compared by their title hash
  MinTitleWords*    = 3
  FingerprintTeaserWords = 30

const StopwordsText = staticRead("stopwords.txt")   # one word per line, '#' starts a comment line

proc loadStopwords(text: string): HashSet[string] =
  result = initHashSet[string]()
  for line in text.splitLines():
    let word = line.strip().toLowerAscii()
    if word.len > 0 and not word.startsWith('#'): result.incl(word)

let Stopwords = loadStopwords(StopwordsText)

type Fingerprint* = object
  titleHash*: string                # "" when the title is too short to be meaningful
  shingles*: HashSet[string]        # word bigrams of title + teaser start

proc normalizedWords*(text: string): seq[string] =
  ## Lower-cased words (letters and digits only), stopwords and 1-letter words dropped.
  ## Byte loop with an ASCII fast path: lower-casing the whole text and a string per rune made this the
  ## cost of training the rating model (3,000 titles: ~150 ms on the UI thread).
  var currentWord = ""
  template flush() =
    if currentWord.len > 1 and currentWord notin Stopwords: result.add(currentWord)
    currentWord.setLen(0)
  var pos = 0
  while pos < text.len:
    let c = text[pos]
    if c.ord < 128:
      if c in {'A'..'Z'}: currentWord.add(char(c.ord + 32))
      elif c in {'a'..'z'} or c in Digits: currentWord.add(c)
      else: flush()
      inc pos
    else:
      var rune: Rune
      fastRuneAt(text, pos, rune, true)
      let lower = rune.toLower()
      if lower.isAlpha(): currentWord.add(lower) else: flush()
  flush()

proc fingerprint*(h: Headline): Fingerprint =
  let titleWords = normalizedWords(h.title)
  if titleWords.len >= MinTitleWords: result.titleHash = $hash(titleWords.join(" "))
  let teaserWords = normalizedWords(h.summary)   # cut by words, not characters: an edit that
  let words = titleWords & teaserWords[0 ..< min(teaserWords.len, FingerprintTeaserWords)]  # shifts the text must not shift the cut
  result.shingles = initHashSet[string]()
  for pos in 0 ..< words.len - 1: result.shingles.incl(words[pos] & " " & words[pos + 1])

# Fingerprints and title stems are asked for again and again (every view recompute, every merge, every
# clustering) for the same few hundred articles: remembered per text, which is all they depend on.
# Refs, so a lookup copies nothing. Per thread; emptied when it outgrows MemoSize.
const MemoSize = 4000

var fingerprintMemo {.threadvar.}: Table[string, ref Fingerprint]

proc fingerprintOf*(h: Headline): ref Fingerprint =
  ## `fingerprint(h)`, remembered.
  let memoKey = h.title & "\x00" & h.summary
  result = fingerprintMemo.getOrDefault(memoKey)
  if result.isNil:
    if fingerprintMemo.len >= MemoSize: fingerprintMemo.clear()
    result = new Fingerprint
    result[] = fingerprint(h)
    fingerprintMemo[memoKey] = result

proc sharedCount*(first, second: HashSet[string]): int =
  ## card(first * second) without building the intersection set (these run pairwise over the board).
  if first.len <= second.len:
    for item in first:
      if item in second: inc result
  else:
    for item in second:
      if item in first: inc result

proc jaccard*(first, second: HashSet[string]): float =
  if first.len == 0 or second.len == 0: return 0.0
  let intersection = sharedCount(first, second)
  intersection.float / (first.len + second.len - intersection).float

proc nearDuplicate*(first, second: Fingerprint): bool =
  ## Same normalised title, or >= 85 % bigram overlap (only for texts long enough to judge).
  if first.titleHash.len > 0 and first.titleHash == second.titleHash: return true
  first.shingles.len >= MinShingles and second.shingles.len >= MinShingles and
    jaccard(first.shingles, second.shingles) >= NearDupThreshold

type NearDuplicateIndex* = object
  ## All fingerprints seen so far, indexed by title hash and by bigram, so a new article is compared
  ## only with the ones that share something instead of with every article (thousands on a first
  ## daemon import). Answers exactly what a scan with `nearDuplicate` would: the first match.
  shingleCounts: seq[int32]   # per indexed fingerprint
  byTitle: Table[string, int]
  byShingle: Table[string, seq[int32]]

proc add*(index: var NearDuplicateIndex, print: Fingerprint) =
  let position = index.shingleCounts.len
  index.shingleCounts.add(int32(print.shingles.len))
  if print.titleHash.len > 0 and not index.byTitle.hasKey(print.titleHash): index.byTitle[print.titleHash] = position
  if print.shingles.len >= MinShingles:
    for shingle in print.shingles: index.byShingle.mgetOrPut(shingle, @[]).add(int32(position))

proc firstNearDuplicate*(index: NearDuplicateIndex, print: Fingerprint): int =
  ## Position of the first indexed fingerprint that is a near-duplicate of `print`, or -1.
  result = -1
  if print.titleHash.len > 0 and index.byTitle.hasKey(print.titleHash): result = index.byTitle[print.titleHash]
  if print.shingles.len < MinShingles: return
  var shared = initTable[int32, int]()
  for shingle in print.shingles:
    if shingle in index.byShingle:
      for position in index.byShingle[shingle]: shared.mgetOrPut(position, 0).inc
  for position, count in shared:
    if result >= 0 and position.int >= result: continue
    let other = index.shingleCounts[position].int   # indexed only when >= MinShingles
    if count.float / (print.shingles.len + other - count).float >= NearDupThreshold: result = position.int

# -- same-event detection on titles (local, no AI) -------------------------------
## Reworded headlines of one event ("Trump kündigt Dieselimport aus Russland an" / "... große
## Dieselieferungen aus Russland an") are no agency copies, so nearDuplicate misses them. Title words
## are cut to a 5-letter stem (German compounds and inflections share their start: Dieselimport /
## Dieselieferungen -> "diese") and compared by overlap. A shared person plus a generic verb plus a
## country is not enough: 3 stems need 60 % overlap, 4 or more need 40 %.

const
  StemLength*             = 5
  EventMinShared*         = 3
  EventOverlapFewShared*  = 0.6   # exactly EventMinShared shared stems
  EventManyShared*        = 4
  EventOverlapManyShared* = 0.4
  EventWindowSeconds*     = 24 * 3600

proc titleStems*(title: string): HashSet[string] =
  result = initHashSet[string]()
  for word in normalizedWords(title):
    let runes = word.toRunes()
    result.incl($runes[0 ..< min(runes.len, StemLength)])

var stemsMemo {.threadvar.}: Table[string, ref HashSet[string]]

proc titleStemsOf*(title: string): ref HashSet[string] =
  ## `titleStems(title)`, remembered (see fingerprintOf).
  result = stemsMemo.getOrDefault(title)
  if result.isNil:
    if stemsMemo.len >= MemoSize: stemsMemo.clear()
    result = new HashSet[string]
    result[] = titleStems(title)
    stemsMemo[title] = result

const KickerMaxWords* = 2   # "Literatur: ...", "Business-Ticker: ..." – a section label, not part of the news

proc kickerStems*(title: string): HashSet[string] =
  ## Stems that only the kicker brings (the short label before the first ": "), so a feed that prefixes
  ## its section does not dilute the overlap with an otherwise equal title. Empty without a kicker.
  result = initHashSet[string]()
  let colon = title.find(": ")
  if colon < 0: return
  let kicker = titleStems(title[0 ..< colon])
  if kicker.len == 0 or normalizedWords(title[0 ..< colon]).len > KickerMaxWords: return
  result = kicker - titleStems(title[colon + 2 .. ^1])

var kickerMemo {.threadvar.}: Table[string, ref HashSet[string]]

proc kickerStemsOf*(title: string): ref HashSet[string] =
  ## `kickerStems(title)`, remembered (see fingerprintOf).
  result = kickerMemo.getOrDefault(title)
  if result.isNil:
    if kickerMemo.len >= MemoSize: kickerMemo.clear()
    result = new HashSet[string]
    result[] = kickerStems(title)
    kickerMemo[title] = result

proc unshared(kicker, other: HashSet[string]): int =
  for stem in kicker:
    if stem notin other: inc result

proc sameEventShared(shared, firstLen, secondLen: int): bool =
  ## sameEvent's rule, from the number of shared stems (lengths without the kicker stems the other title lacks).
  if shared < EventMinShared: return false
  let overlap = shared.float / (firstLen + secondLen - shared).float
  if shared >= EventManyShared: overlap >= EventOverlapManyShared else: overlap >= EventOverlapFewShared

proc sameEvent*(first, second: HashSet[string],
                firstKicker = initHashSet[string](); secondKicker = initHashSet[string]()): bool =
  ## `firstKicker`/`secondKicker`: kickerStems of the titles; their stems count only when the other title has them too.
  sameEventShared(sharedCount(first, second), first.len - unshared(firstKicker, second),
                  second.len - unshared(secondKicker, first))

proc clusterSimilarTitles*(board: var seq[Headline]): int =
  ## Folds reworded reports of one event (within EventWindowSeconds) into the story of the oldest one.
  ## Articles that already belong to a story, and advertising, are left alone; a lead that itself
  ## joins an older story takes its followers with it. Compares every article with all older ones in the
  ## window that share a stem (inverted index), call it once per refresh. Returns the number of articles newly attached.
  let stems = board.mapIt(titleStemsOf(it.title))
  let kickers = board.mapIt(kickerStemsOf(it.title))
  let times = board.mapIt(it.displayTime().toUnix())
  var oldestFirst = toSeq(0 ..< board.len)
  oldestFirst.sort(proc (left, right: int): int = cmp((times[left], right), (times[right], left)))
  let byKey = keyIndex(board)   # keys do not change while clusterOf is rewritten
  var windowStart = 0           # oldestFirst is sorted by time: the older articles within the window start here
  var postings = initTable[string, seq[int32]]()   # stem -> positions in oldestFirst that have it, ascending
  var sharedWith = newSeq[int32](board.len)        # by position: stems shared with the current article
  var touched: seq[int32]
  for position, articleIndex in oldestFirst:
    while times[articleIndex] - times[oldestFirst[windowStart]] > EventWindowSeconds: inc windowStart
    let articleStems = stems[articleIndex]
    if board[articleIndex].clusterOf.len == 0 and board[articleIndex].contentType != "sponsored":
      touched.setLen(0)
      for stem in articleStems[]:
        if stem notin postings: continue
        for olderPosition in postings[stem]:
          if olderPosition < windowStart: continue
          if sharedWith[olderPosition] == 0: touched.add(olderPosition)
          inc sharedWith[olderPosition]
      touched.sort()   # oldest first, as a scan of the window would meet them (ties keep the older story)
      var bestLead = -1
      var bestOverlap = 0.0
      for olderPosition in touched:
        let shared = sharedWith[olderPosition].int
        sharedWith[olderPosition] = 0
        let olderIndex = oldestFirst[olderPosition]
        if board[olderIndex].contentType == "sponsored": continue
        if shared < EventMinShared: continue
        let articleLen = articleStems[].len - unshared(kickers[articleIndex][], stems[olderIndex][])
        let olderLen = stems[olderIndex][].len - unshared(kickers[olderIndex][], articleStems[])
        if not sameEventShared(shared, articleLen, olderLen): continue
        let leadBoardIndex = leadIndex(board, byKey, olderIndex)
        if leadBoardIndex == articleIndex: continue
        let overlap = shared.float / (articleLen + olderLen - shared).float
        if overlap > bestOverlap: (bestOverlap = overlap; bestLead = leadBoardIndex)
      if bestLead >= 0:
        let leadKey = headlineKey(board[bestLead])
        let articleKey = headlineKey(board[articleIndex])
        for other in 0 ..< board.len:
          if other != articleIndex and board[other].clusterOf == articleKey: board[other].clusterOf = leadKey
        board[articleIndex].clusterOf = leadKey
        inc result
    for stem in articleStems[]: postings.mgetOrPut(stem, @[]).add(int32(position))

# -- mentions (fallback ranking when the AI has not rated a story) --------------

const
  MentionWindowSeconds* = 24 * 3600
  MentionMinSharedWords* = 3
  MentionMinOverlap* = 0.25
  BurstWindowSeconds* = 2 * 3600   # "at the same time" for the burst count

proc contentWordSet(headline: Headline): HashSet[string] =
  let teaserWords = normalizedWords(headline.summary)
  toHashSet(normalizedWords(headline.title) & teaserWords[0 ..< min(teaserWords.len, FingerprintTeaserWords)])

var contentWordsMemo {.threadvar.}: Table[string, ref HashSet[string]]

proc contentWordsOf(headline: Headline): ref HashSet[string] =
  ## `contentWordSet(headline)`, remembered (see fingerprintOf).
  let memoKey = headline.title & "\x00" & headline.summary
  result = contentWordsMemo.getOrDefault(memoKey)
  if result.isNil:
    if contentWordsMemo.len >= MemoSize: contentWordsMemo.clear()
    result = new HashSet[string]
    result[] = contentWordSet(headline)
    contentWordsMemo[memoKey] = result

proc rememberTexts*(headline: Headline) =
  ## Fills the memos clustering and mention counting will ask for, so that work happens where it is
  ## spread out (the merge slices) instead of all at once after the merge.
  discard titleStemsOf(headline.title)
  discard kickerStemsOf(headline.title)
  discard contentWordsOf(headline)

proc countMentions*(board: var seq[Headline]) =
  ## Sets `mentions` of every article to the number of distinct publishers (its own included) that
  ## report the same story within +-MentionWindowSeconds: >= 3 shared content words and >= 25 %
  ## word overlap; `burst` counts the same within +-BurstWindowSeconds (a story breaking everywhere at once).
  ## Pairwise on the whole board, so call it once per refresh, not per frame.
  let wordSets = board.mapIt(contentWordsOf(it))
  let publishers = board.mapIt(publisherOf(it))
  let displayTimes = board.mapIt(it.displayTime().toUnix())
  # inverted index word -> articles, so only articles that share a word are compared and the shared
  # words are counted on the way (no set intersection per pair)
  var postings = initTable[string, seq[int32]]()
  for i in 0 ..< board.len:
    for word in wordSets[i][]: postings.mgetOrPut(word, @[]).add(int32(i))
  var sharedWith = newSeq[int32](board.len)
  var touched: seq[int32]
  for i in 0 ..< board.len:
    touched.setLen(0)
    for word in wordSets[i][]:
      for j in postings[word]:
        if j.int == i: continue
        if sharedWith[j] == 0: touched.add(j)
        inc sharedWith[j]
    var covering = toHashSet([publishers[i]])
    var burstCovering = toHashSet([publishers[i]])   # the same, but only within BurstWindowSeconds
    for j in touched:
      let shared = sharedWith[j].int
      sharedWith[j] = 0
      let distance = abs(displayTimes[i] - displayTimes[j])
      if distance > MentionWindowSeconds or shared < MentionMinSharedWords: continue
      if shared.float / (wordSets[i][].len + wordSets[j][].len - shared).float >= MentionMinOverlap:
        covering.incl(publishers[j])
        if distance <= BurstWindowSeconds: burstCovering.incl(publishers[j])
    board[i].mentions = covering.len
    board[i].burst = burstCovering.len
