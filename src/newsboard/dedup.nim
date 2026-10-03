## Article identity used for de-duplication across refreshes and restarts.

import std/[strutils, hashes, uri, tables, sets, unicode]
import ./model

proc normalizeLink(link: string): string =
  ## Conservative URL normalisation: drops #fragment and one trailing slash,
  ## lowercases scheme+host. Tracking params are deliberately left alone.
  if link.len == 0: return link
  try:
    var u = parseUri(link)
    u.scheme = u.scheme.toLowerAscii()
    u.hostname = u.hostname.toLowerAscii()
    u.anchor = ""
    if u.path.len > 1 and u.path[^1] == '/':
      u.path = u.path[0 ..< ^1]
    $u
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
  for i, h in board:
    let key = headlineKey(h)
    if not result.hasKey(key): result[key] = i

proc leadIndex*(board: seq[Headline], byKey: Table[string, int], i: int): int =
  ## Board index of the lead article of the story article `i` belongs to
  ## (itself when it has no `clusterOf`, or its lead is no longer on the board).
  ## The chain length is bounded so a corrupt file can never loop forever.
  var cur = i
  for _ in 0 ..< 16:
    let k = board[cur].clusterOf
    if k.len == 0 or not byKey.hasKey(k): return cur
    let nxt = byKey[k]
    if nxt == cur: return cur
    cur = nxt
  cur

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
  let tld = labels[^1]
  let second = labels[^2]
  let take = if tld.len == 2 and second in ["co", "com", "org", "net", "gov", "ac", "edu"]: 3 else: 2
  labels[max(0, labels.len - take) .. ^1].join(".")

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
  var word = ""
  proc flush(words: var seq[string], word: var string) =
    if word.len > 1 and word notin Stopwords: words.add(word)
    word = ""
  for r in text.toLower().runes:
    if r.isAlpha() or (r.int < 128 and char(r.int) in Digits): word.add(r.toUTF8())
    else: flush(result, word)
  flush(result, word)

proc fingerprint*(h: Headline): Fingerprint =
  let titleWords = normalizedWords(h.title)
  if titleWords.len >= MinTitleWords: result.titleHash = $hash(titleWords.join(" "))
  let teaserWords = normalizedWords(h.summary)   # cut by words, not characters: an edit that
  let words = titleWords & teaserWords[0 ..< min(teaserWords.len, FingerprintTeaserWords)]  # shifts the text must not shift the cut
  result.shingles = initHashSet[string]()
  for i in 0 ..< words.len - 1: result.shingles.incl(words[i] & " " & words[i + 1])

proc jaccard*(a, b: HashSet[string]): float =
  if a.len == 0 or b.len == 0: return 0.0
  let inter = card(a * b)
  inter.float / (a.len + b.len - inter).float

proc nearDuplicate*(a, b: Fingerprint): bool =
  ## Same normalised title, or >= 85 % bigram overlap (only for texts long enough to judge).
  if a.titleHash.len > 0 and a.titleHash == b.titleHash: return true
  a.shingles.len >= MinShingles and b.shingles.len >= MinShingles and
    jaccard(a.shingles, b.shingles) >= NearDupThreshold
