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

proc truncRunes(s: string, n: int): string =
  if s.runeLen <= n: s else: s[0 ..< s.runeOffset(n)] & "…"

proc toStory(it: FeedItem, feedUrl: string, now: int64): Story =
  let link = it.link.strip
  var title = it.title.strip
  if title.len == 0: title = link
  var t = it.publishedTime.toUnix
  if t <= 0 or t > now: t = now
  let guid = it.guid.strip
  Story(title: truncRunes(title, 300), link: link, t: t,
        summary: truncRunes(if it.summary.len > 0: it.summary else: it.body, 500),
        id: fnv64(feedUrl & "|" & (if guid.len > 0: guid else: link & title)))

proc loadFeed*(url, etag, lastMod: string, now: int64): LoadResult =
  ## Never raises. 304 = ok + notModified; a body without entries is an error ("no entries").
  if session == nil: session = openSession()
  try:
    let r = httpGet(session, url, 15000, etag, lastMod)
    result.etag = r.headers.getOrDefault("etag")
    result.lastMod = r.headers.getOrDefault("last-modified")
    if r.statusCode == 304:
      result.ok = true
      result.notModified = true
    elif r.statusCode < 200 or r.statusCode >= 300:
      result.err = "HTTP " & $r.statusCode
    else:
      let p = parseFeed(r.body, r.headers.getOrDefault("content-type"), feedUrl = url)
      if not p.ok:
        result.err = p.error
        return
      for it in p.items:
        let s = toStory(it, url, now)
        if s.title.len > 0: result.items.add s
      result.ok = result.items.len > 0
      if not result.ok: result.err = "no entries"
  except CatchableError as e:
    result.err = e.msg.splitLines()[0]
