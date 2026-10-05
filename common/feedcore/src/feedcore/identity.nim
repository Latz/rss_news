## Article identity used for de-duplication across refreshes and restarts.

import std/[strutils, hashes, uri]
import ./types

proc normalizeLink*(link: string): string =
  ## Conservative URL normalisation: drops #fragment and one trailing slash,
  ## lowercases scheme+host. Path/query stay case-sensitive; tracking params
  ## (utm_*) are deliberately left alone.
  if link.len == 0: return link
  try:
    var parsed = parseUri(link)
    parsed.scheme = parsed.scheme.toLowerAscii()
    parsed.hostname = parsed.hostname.toLowerAscii()
    parsed.anchor = ""
    if parsed.path.len > 1 and parsed.path[^1] == '/':
      parsed.path = parsed.path[0 ..< ^1]
    $parsed
  except ValueError:
    link

proc contentKey*(feedUrl, guid, link, title, summary: string): string =
  ## Priority: guid (namespaced by feed -- only unique within one) ->
  ## normalised link (shared across feeds, so one story from two feeds
  ## collapses) -> hash of title+summary (namespaced by feed). Apps with their
  ## own article type call this with its fields.
  if guid.len > 0: feedUrl & "#" & guid
  elif link.len > 0: normalizeLink(link)
  else: feedUrl & "#" & $hash(title & "\n" & summary)

proc headlineKey*[T](item: T): string =
  ## contentKey of any article type with feedUrl, guid, link, title and summary
  ## fields (FeedItem, and the apps' own Headline types).
  contentKey(item.feedUrl, item.guid, item.link, item.title, item.summary)

proc itemKey*(item: FeedItem): string = headlineKey(item)
