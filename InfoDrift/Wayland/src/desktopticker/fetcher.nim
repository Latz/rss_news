## Fetches and parses RSS/Atom feeds concurrently, one HTTP request per
## feed with its own timeout, and reduces each feed's items down to the
## newest maxItemsPerFeed (optionally also dropping anything older than
## maxAgeSeconds) before they ever reach the ticker widget.

import std/[asyncdispatch, httpclient, strutils, xmlparser, xmltree, streams, times, algorithm, sequtils]
import ./model
import ./feedparse

proc firstLine(msg: string): string =
  ## Async exceptions carry a full traceback in .msg; only the first line
  ## is useful as a compact error string.
  msg.splitLines()[0]

const
  # Best-effort coverage of the timestamp formats feeds actually use in
  # practice: RSS's RFC822 pubDate (with/without weekday, numeric offset or
  # literal GMT) and Atom's ISO8601 published/updated (numeric offset or Z).
  PublishedDateFormats = [
    "ddd, dd MMM yyyy HH:mm:ss ZZZ",
    "dd MMM yyyy HH:mm:ss ZZZ",
    "ddd, dd MMM yyyy HH:mm:ss 'GMT'",
    "yyyy-MM-dd'T'HH:mm:sszzz",
    "yyyy-MM-dd'T'HH:mm:ss'Z'",
    "yyyy-MM-dd HH:mm:ss",
  ]

proc parsePublished(published: string): Time =
  ## Tries each known feed timestamp format in turn until one parses.
  ## Unparseable or empty dates sort as the epoch (oldest) rather than
  ## raising, so a feed with an odd date format just sorts last instead of
  ## breaking the newest-first ordering for every other item.
  let trimmed = published.strip()
  if trimmed.len > 0:
    for fmt in PublishedDateFormats:
      try:
        return trimmed.parse(fmt, utc()).toTime()
      except CatchableError:
        discard
  fromUnix(0)

proc newestFirst(headlines: seq[Headline], maxItems: int, maxAgeSeconds: int): seq[Headline] =
  ## Sorts a single feed's items newest-first, then (if configured) drops
  ## anything older than maxAgeSeconds and caps the remainder to
  ## maxItemsPerFeed -- both 0/disabled by default.
  result = headlines
  result.sort proc(left, right: Headline): int =
    cmp(right.publishedTime.toUnix(), left.publishedTime.toUnix())
  if maxAgeSeconds > 0:
    let cutoff = getTime() - initDuration(seconds = maxAgeSeconds)
    result = result.filterIt(it.publishedTime >= cutoff)
  if maxItems > 0 and result.len > maxItems:
    result.setLen(maxItems)

proc withPublishedTime(headlines: seq[Headline]): seq[Headline] =
  result = headlines
  for h in result.mitems:
    h.publishedTime = parsePublished(h.published)

proc parseFeedBody(body: string, maxItemsPerFeed: int, maxAgeSeconds: int): tuple[items: seq[Headline], ok: bool, error: string] =
  ## Sniffs whether `body` is RSS or Atom by its root XML structure and
  ## dispatches to the matching parser. Uses our own feedparse module
  ## (rather than feednim) working directly off this already-parsed tree --
  ## see feedparse.nim for why: feednim's <summary>/<description> extraction
  ## silently drops CDATA-wrapped text, and its CDATA sniffing separately
  ## does an unchecked slice that crashes on short text. We still validate
  ## the fields we need are present before parsing, so a bad feed becomes an
  ## ok:false result instead of a nil-deref or a malformed Headline.
  var root: XmlNode
  try:
    root = parseXML(newStringStream(body))
  except CatchableError as e:
    return (@[], false, "invalid XML: " & firstLine(e.msg))

  # RSS 2.0 and RSS 1.0/RDF both wrap a <channel> element as a direct child
  # of the root, regardless of the root tag itself.
  let channel = root.child("channel")
  if channel != nil:
    if channel.child("title") == nil or channel.child("link") == nil or
       channel.child("description") == nil:
      return (@[], false, "malformed RSS: channel missing title/link/description")
    try:
      let items = parseRssHeadlines(channel).withPublishedTime()
      return (newestFirst(items, maxItemsPerFeed, maxAgeSeconds), true, "")
    except CatchableError as e:
      return (@[], false, "RSS parse error: " & firstLine(e.msg))

  if root.tag == "feed":
    if root.child("id") == nil or root.child("title") == nil or root.child("updated") == nil:
      return (@[], false, "malformed Atom: feed missing id/title/updated")
    try:
      let items = parseAtomHeadlines(root).withPublishedTime()
      return (newestFirst(items, maxItemsPerFeed, maxAgeSeconds), true, "")
    except CatchableError as e:
      return (@[], false, "Atom parse error: " & firstLine(e.msg))

  return (@[], false, "unrecognized feed format (root element: <" & root.tag & ">)")

proc fetchFeed(url: string, timeoutMs: int, maxItemsPerFeed: int, maxAgeSeconds: int): Future[FeedResult] {.async.} =
  ## Downloads and parses a single feed, turning every failure mode
  ## (network error, timeout, bad XML, malformed feed) into an
  ## ok:false FeedResult with a message rather than letting it raise --
  ## one dead feed should never take down the others in fetchAllAsync.
  var client = newAsyncHttpClient()
  let bodyFut = client.getContent(url)
  var completed = false
  try:
    completed = await withTimeout(bodyFut, timeoutMs)
  except CatchableError as e:
    client.close()
    return FeedResult(url: url, ok: false, error: firstLine(e.msg))

  if not completed:
    client.close()
    return FeedResult(url: url, ok: false, error: "timeout after " & $timeoutMs & "ms")
  client.close()

  let body = bodyFut.read()
  let parsed = parseFeedBody(body, maxItemsPerFeed, maxAgeSeconds)
  return FeedResult(url: url, ok: parsed.ok, error: parsed.error, items: parsed.items)

proc fetchAllAsync*(feeds: seq[string], timeoutSec: int, maxItemsPerFeed: int, maxAgeSeconds: int): Future[seq[FeedResult]] {.async.} =
  ## Fetches every configured feed concurrently (not one after another) and
  ## waits for all of them, whether they succeeded or not -- doRefresh in
  ## desktopticker.nim then just skips any FeedResult with ok == false.
  let timeoutMs = timeoutSec * 1000
  var futs: seq[Future[FeedResult]] = @[]
  for url in feeds:
    futs.add(fetchFeed(url, timeoutMs, maxItemsPerFeed, maxAgeSeconds))
  result = await all(futs)
