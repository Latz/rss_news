## Article identity used for de-duplication across refreshes and restarts.

import std/[strutils, uri]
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

proc stableHash(text: string): uint64 =
  ## FNV-1a: fixed by definition, unlike std/hashes.hash, which may change
  ## between Nim versions -- these keys are persisted in the seen file.
  result = 14695981039346656037'u64
  for ch in text:
    result = (result xor uint64(ch.uint8)) * 1099511628211'u64

proc contentKey*(feedUrl, guid, link, title, summary: string): string =
  ## Priority: guid (namespaced by feed -- only unique within one) ->
  ## normalised link (only for items WITHOUT a guid; shared across feeds, so
  ## such a story from two feeds collapses -- items with a guid never do) ->
  ## hash of title+summary (namespaced by feed). Apps with their
  ## own article type call this with its fields.
  if guid.len > 0: feedUrl & "#" & guid
  elif link.len > 0: normalizeLink(link)
  else: feedUrl & "#" & toHex(stableHash(title & "\n" & summary))

proc headlineKey*[T](item: T): string =
  ## contentKey of any article type with feedUrl, guid, link, title and summary
  ## fields (FeedItem, and the apps' own Headline types).
  contentKey(item.feedUrl, item.guid, item.link, item.title, item.summary)

proc itemKey*(item: FeedItem): string = headlineKey(item)
