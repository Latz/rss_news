## Article identity used for de-duplication across refreshes and restarts.

import std/[strutils, hashes, uri]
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
