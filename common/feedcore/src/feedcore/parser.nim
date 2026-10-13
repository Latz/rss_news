## Standalone entry point for parsing a feed you already have in memory --
## no network, no threads, no platform dependencies beyond charset.nim.
## Handles what the fetcher does between "bytes arrived" and "items": charset
## detection/transcoding, XML repair, RSS 2.0/1.0, Atom and JSON Feed parsing, plain-text
## sanitising, newest-first ordering and capping.
##
##   let parsed = parseFeed(rawBytes, contentType = "application/rss+xml; charset=iso-8859-1")
##   if parsed.ok: for item in parsed.items: echo item.title

import ./[types, charset, feedbody]

export types, feedbody.PublishedDateFormats, feedbody.parsePublished

proc parseFeed*(raw: string, contentType = "", maxItems = 0, maxAgeSecs = 0,
                feedUrl = "", keepHtml = false): tuple[items: seq[FeedItem], ok: bool, error: string] =
  ## `raw` is the response body as received (decompressed, not yet in UTF-8).
  ## `contentType` is the Content-Type header if known (its charset= wins).
  ## maxItems/maxAgeSecs of 0 mean "no limit". `feedUrl` is stamped on every
  ## item (needed for de-dup keys). `keepHtml`: also fill FeedItem.html with the raw markup of the full
  ## content (off by default: it can be large). Never raises.
  let prefix = raw[0 ..< min(1024, raw.len)]
  result = parseFeedBody(transcodeToUtf8(raw, detectCharset(contentType, prefix)), maxItems, maxAgeSecs, keepHtml)
  if result.ok and feedUrl.len > 0:
    for item in result.items.mitems: item.feedUrl = feedUrl
