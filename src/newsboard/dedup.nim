## Article identity used for de-duplication across refreshes and restarts.

import std/[strutils, hashes, uri, tables, sets, unicode, sequtils, times]
import ./model

proc normalizeLink(link: string): string =
  ## Conservative URL normalisation: drops #fragment and one trailing slash,
  ## lowercases scheme+host. Tracking params are deliberately left alone.
  if link.len == 0: return link
  try:
    var uri = parseUri(link)
    uri.scheme = uri.scheme.toLowerAscii()
    uri.hostname = uri.hostname.toLowerAscii()
    uri.anchor = ""
    if uri.path.len > 1 and uri.path[^1] == '/':
      uri.path = uri.path[0 ..< ^1]
    $uri
  except ValueError:
    link

proc headlineKey*(h: Headline): string =
  ## Priority: guid (namespaced by feed, only unique within a feed) ->
  ## normalised link (shared across feeds, so the same story from two feeds
  ## collapses) -> hash of title+summary.
  if h.guid.len > 0: h.feedUrl & "#" & h.guid
  elif h.link.len > 0: normalizeLink(h.link)
  else: h.feedUrl & "#" & $hash(h.title & "\n" & h.summary)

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
  Stopwords = ["der", "die", "das", "den", "dem", "des", "ein", "eine", "einer", "eines", "einem", "einen",
               "und", "oder", "aber", "mit", "von", "zu", "zum", "zur", "im", "in", "am", "an", "auf", "aus",
               "bei", "fuer", "für", "nach", "ueber", "über", "um", "wie", "wird", "werden", "ist", "sind",
               "war", "hat", "haben", "nicht", "auch", "es", "sich", "als", "dass", "the", "a", "an", "of",
               "to", "on", "for", "and", "or", "at", "by", "is", "are", "was", "with", "from"]

type Fingerprint* = object
  titleHash*: string                # "" when the title is too short to be meaningful
  shingles*: HashSet[string]        # word bigrams of title + teaser start

proc normalizedWords*(text: string): seq[string] =
  ## Lower-cased words (letters and digits only), stopwords and 1-letter words dropped.
  var currentWord = ""
  proc flush(words: var seq[string], word: var string) =
    if word.len > 1 and word notin Stopwords: words.add(word)
    word = ""
  for rune in text.toLower().runes:
    if rune.isAlpha() or (rune.int < 128 and char(rune.int) in Digits): currentWord.add(rune.toUTF8())
    else: flush(result, currentWord)
  flush(result, currentWord)

proc fingerprint*(h: Headline): Fingerprint =
  let titleWords = normalizedWords(h.title)
  if titleWords.len >= MinTitleWords: result.titleHash = $hash(titleWords.join(" "))
  let teaserWords = normalizedWords(h.summary)   # cut by words, not characters: an edit that
  let words = titleWords & teaserWords[0 ..< min(teaserWords.len, FingerprintTeaserWords)]  # shifts the text must not shift the cut
  result.shingles = initHashSet[string]()
  for pos in 0 ..< words.len - 1: result.shingles.incl(words[pos] & " " & words[pos + 1])

proc jaccard*(first, second: HashSet[string]): float =
  if first.len == 0 or second.len == 0: return 0.0
  let intersection = card(first * second)
  intersection.float / (first.len + second.len - intersection).float

proc nearDuplicate*(first, second: Fingerprint): bool =
  ## Same normalised title, or >= 85 % bigram overlap (only for texts long enough to judge).
  if first.titleHash.len > 0 and first.titleHash == second.titleHash: return true
  first.shingles.len >= MinShingles and second.shingles.len >= MinShingles and
    jaccard(first.shingles, second.shingles) >= NearDupThreshold

# -- mentions (fallback ranking when the AI has not rated a story) --------------

const
  MentionWindowSeconds* = 24 * 3600
  MentionMinSharedWords* = 3
  MentionMinOverlap* = 0.25
  BurstWindowSeconds* = 2 * 3600   # "at the same time" for the burst count

proc contentWordSet(headline: Headline): HashSet[string] =
  let teaserWords = normalizedWords(headline.summary)
  toHashSet(normalizedWords(headline.title) & teaserWords[0 ..< min(teaserWords.len, FingerprintTeaserWords)])

proc countMentions*(board: var seq[Headline]) =
  ## Sets `mentions` of every article to the number of distinct publishers (its own included) that
  ## report the same story within +-MentionWindowSeconds: >= 3 shared content words and >= 25 %
  ## word overlap; `burst` counts the same within +-BurstWindowSeconds (a story breaking everywhere at once).
  ## Pairwise on the whole board, so call it once per refresh, not per frame.
  let wordSets = board.mapIt(contentWordSet(it))
  let publishers = board.mapIt(publisherOf(it))
  let displayTimes = board.mapIt(it.displayTime().toUnix())
  for i in 0 ..< board.len:
    var covering = toHashSet([publishers[i]])
    var burstCovering = toHashSet([publishers[i]])   # the same, but only within BurstWindowSeconds
    for j in 0 ..< board.len:
      if j == i: continue
      let distance = abs(displayTimes[i] - displayTimes[j])
      if distance > MentionWindowSeconds: continue
      let inBurst = distance <= BurstWindowSeconds
      if publishers[j] in covering and (not inBurst or publishers[j] in burstCovering): continue
      let shared = card(wordSets[i] * wordSets[j])
      if shared >= MentionMinSharedWords and
         shared.float / (wordSets[i].len + wordSets[j].len - shared).float >= MentionMinOverlap:
        covering.incl(publishers[j])
        if inBurst: burstCovering.incl(publishers[j])
    board[i].mentions = covering.len
    board[i].burst = burstCovering.len
