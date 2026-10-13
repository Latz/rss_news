## Feed parsing through feedcore (common/feedcore: charset detection, XML repair, RSS 2.0/1.0, Atom, JSON Feed);
## this module maps its items to Articles and keeps the small text helpers the rest of the program uses.
import std/[strutils, times]
import feedcore/parser
import types

proc fnv64*(s: string): string =
  var h = 0xcbf29ce484222325'u64
  for c in s:
    h = (h xor uint64(ord(c))) * 0x100000001b3'u64
  toHex(h, 16).toLowerAscii

proc truncate*(s: string, n: int): string =
  if s.len <= n: return s
  var cut = n
  while cut > 0 and (ord(s[cut]) and 0xC0) == 0x80: dec cut
  s[0 ..< cut] & "…"

proc hostOf*(url: string): string =
  var r = url
  let p = r.find("://")
  if p >= 0: r = r[p + 3 .. ^1]
  let e = r.find({'/', '?', '#', ':'})
  if e >= 0: r = r[0 ..< e]
  r = r.toLowerAscii
  if r.startsWith("www."): r = r[4 .. ^1]
  r

proc parseFeed*(raw: string, now: int64): tuple[title: string, items: seq[Article]] =
  ## `raw` is the response body as received (decompressed, any charset). A body that is no feed gives no items.
  let parsed = parser.parseFeed(raw)
  if not parsed.ok: return
  if parsed.items.len > 0: result.title = parsed.items[0].feedTitle.strip
  for it in parsed.items:
    var a: Article
    a.title = truncate(it.title, 220)
    a.url = it.link.strip
    if a.title.len == 0 or a.url.len == 0: continue
    a.teaser = truncate(if it.summary.len > 0: it.summary else: it.body, 280)
    if a.teaser.startsWith("Article URL:") or a.teaser == a.title: a.teaser = ""
    let t = it.publishedTime.toUnix
    a.publishedAt = min(if t > 0: t else: now, now)
    a.imageUrl = it.imageUrl
    a.domain = hostOf(a.url)
    a.id = fnv64(a.url)
    result.items.add a
