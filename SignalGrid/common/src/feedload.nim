## Own fetching (no feeddaemon): download and parse through common/feedcore, then convert its FeedItems to Stories.
## feedcore/http picks the transport: winhttp_backend on Windows, stdhttp_backend elsewhere (the platform puts it on the path).
import std/[strutils, times, tables]
from std/unicode import runeLen, runeOffset
import feedcore/[types as fctypes, http, parser]
import types

type LoadResult* = object
  ok*, notModified*: bool
  err*, etag*, lastMod*: string
  items*: seq[Story]

var session {.threadvar.}: HttpSession

proc truncRunes(text: string, n: int): string =
  if text.runeLen <= n: text else: text[0 ..< text.runeOffset(n)] & "…"

proc toStory(item: FeedItem, feedUrl: string, now: int64): Story =
  let link = item.link.strip
  var title = item.title.strip
  if title.len == 0: title = link
  var published = item.publishedTime.toUnix
  if published <= 0 or published > now: published = now
  let guid = item.guid.strip
  Story(title: truncRunes(title, 300), link: link, t: published,
        summary: truncRunes(if item.summary.len > 0: item.summary else: item.body, 500),
        id: fnv64(feedUrl & "|" & (if guid.len > 0: guid else: link & title)))

proc loadFeed*(url, etag, lastMod: string, now: int64): LoadResult =
  ## Never raises. 304 = ok + notModified; a body without entries is an error ("no entries").
  if session == nil: session = openSession()
  try:
    let response = httpGet(session, url, 15000, etag, lastMod)
    result.etag = response.headers.getOrDefault("etag")
    result.lastMod = response.headers.getOrDefault("last-modified")
    if response.statusCode == 304:
      result.ok = true
      result.notModified = true
    elif response.statusCode < 200 or response.statusCode >= 300:
      result.err = "HTTP " & $response.statusCode
    else:
      let parsed = parseFeed(response.body, response.headers.getOrDefault("content-type"), feedUrl = url)
      if not parsed.ok:
        result.err = parsed.error
        return
      for item in parsed.items:
        let story = toStory(item, url, now)
        if story.title.len > 0: result.items.add story
      result.ok = result.items.len > 0
      if not result.ok: result.err = "no entries"
  except CatchableError as e:
    result.err = e.msg.splitLines()[0]
