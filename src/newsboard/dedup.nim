## Article identity used for de-duplication across refreshes and restarts.

import std/[strutils, hashes, uri, tables]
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
