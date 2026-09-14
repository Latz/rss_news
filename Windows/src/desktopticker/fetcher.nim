## Fetches and parses RSS/Atom feeds in a background thread, posting results
## back via a global channel that the main loop polls every 50ms.
## One thread per refresh cycle fetches all feeds sequentially (WinHTTP is
## fast enough for a handful of feeds; avoids thread-pool complexity).

import std/[strutils, xmlparser, xmltree, streams, times, algorithm, sequtils]
import ./model
import ./feedparse
import ./winhttp

var resultChannel*: Channel[seq[FeedResult]]
resultChannel.open()

type FetchArgs = object
  urls:            seq[string]
  timeoutMs:       int
  maxItemsPerFeed: int
  maxAgeSeconds:   int

const PublishedDateFormats = [
  "ddd, dd MMM yyyy HH:mm:ss ZZZ",
  "dd MMM yyyy HH:mm:ss ZZZ",
  "ddd, dd MMM yyyy HH:mm:ss 'GMT'",
  "yyyy-MM-dd'T'HH:mm:sszzz",
  "yyyy-MM-dd'T'HH:mm:ss'Z'",
  "yyyy-MM-dd HH:mm:ss",
]

proc parsePublished*(s: string): Time =
  let trimmed = s.strip()
  if trimmed.len > 0:
    for fmt in PublishedDateFormats:
      try:
        return trimmed.parse(fmt, utc()).toTime()
      except CatchableError:
        discard
  fromUnix(0)

proc withPublishedTime(headlines: seq[Headline]): seq[Headline] =
  result = headlines
  for h in result.mitems:
    h.publishedTime = parsePublished(h.published)

proc newestFirst*(headlines: seq[Headline], maxItems, maxAgeSecs: int): seq[Headline] =
  result = headlines
  result.sort proc(a, b: Headline): int =
    cmp(b.publishedTime.toUnix(), a.publishedTime.toUnix())
  if maxAgeSecs > 0:
    let cutoff = getTime() - initDuration(seconds = maxAgeSecs)
    result = result.filterIt(it.publishedTime >= cutoff)
  if maxItems > 0 and result.len > maxItems:
    result.setLen(maxItems)

proc parseFeedBody*(body: string, maxItems, maxAgeSecs: int): tuple[items: seq[Headline], ok: bool, error: string] =
  var root: XmlNode
  try:
    root = parseXML(newStringStream(body))
  except CatchableError as e:
    return (@[], false, "invalid XML: " & e.msg.splitLines()[0])

  let channel = root.child("channel")
  if channel != nil:
    if channel.child("title") == nil or channel.child("link") == nil or
       channel.child("description") == nil:
      return (@[], false, "malformed RSS: missing title/link/description")
    try:
      let items = parseRssHeadlines(channel).withPublishedTime()
      return (newestFirst(items, maxItems, maxAgeSecs), true, "")
    except CatchableError as e:
      return (@[], false, "RSS parse error: " & e.msg.splitLines()[0])

  if root.tag == "feed":
    if root.child("id") == nil or root.child("title") == nil or root.child("updated") == nil:
      return (@[], false, "malformed Atom: missing id/title/updated")
    try:
      let items = parseAtomHeadlines(root).withPublishedTime()
      return (newestFirst(items, maxItems, maxAgeSecs), true, "")
    except CatchableError as e:
      return (@[], false, "Atom parse error: " & e.msg.splitLines()[0])

  return (@[], false, "unrecognized feed format (root: <" & root.tag & ">)")

proc fetchThreadProc(args: FetchArgs) {.thread.} =
  var results: seq[FeedResult] = @[]
  for url in args.urls:
    var r = FeedResult(url: url)
    try:
      let body = httpGet(url, args.timeoutMs)
      let parsed = parseFeedBody(body, args.maxItemsPerFeed, args.maxAgeSeconds)
      r.ok    = parsed.ok
      r.error = parsed.error
      r.items = parsed.items
    except CatchableError as e:
      r.ok    = false
      r.error = e.msg.splitLines()[0]
    results.add(r)
  resultChannel.send(results)

var fetchThread: Thread[FetchArgs]

proc fetchAllAsync*(urls: seq[string], timeoutSec, maxItemsPerFeed, maxAgeSeconds: int) =
  ## Kicks off a background fetch of all `urls`. Call pollResults() on a
  ## timer to collect the outcome. Only one fetch runs at a time; calling
  ## this while a previous fetch is still running starts a new thread and
  ## the old result will be discarded by the next pollResults().
  let args = FetchArgs(
    urls:            urls,
    timeoutMs:       timeoutSec * 1000,
    maxItemsPerFeed: maxItemsPerFeed,
    maxAgeSeconds:   maxAgeSeconds,
  )
  createThread(fetchThread, fetchThreadProc, args)

proc pollResults*(): tuple[ready: bool, results: seq[FeedResult]] =
  ## Non-blocking: returns (true, results) if a fetch completed since the
  ## last call, (false, @[]) otherwise.
  let r = resultChannel.tryRecv()
  if r.dataAvailable:
    (true, r.msg)
  else:
    (false, @[])
