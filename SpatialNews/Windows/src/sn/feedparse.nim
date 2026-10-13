## Feeds through feedcore (fetch + parse, common/feedcore); plus the small entity/attribute helpers the page scanning uses.
import std/[strutils, times, tables]
from std/unicode import Rune, `$`
import feedcore/http
from feedcore/parser import nil

type RawItem* = object
  title*, link*, desc*, content*, image*: string
  published*: int64

proc isNameEnd(c: char): bool = c in {' ', '>', '/', '\t', '\r', '\n'}

proc findOpen(s, name: string, start: int): int =
  ## index of "<name" followed by a tag-name terminator, or -1
  let pat = "<" & name
  var i = start
  while true:
    i = s.find(pat, i)
    if i < 0: return -1
    let e = i + pat.len
    if e < s.len and isNameEnd(s[e]): return i
    i = e

proc attrOf*(tag, attr: string): string =
  for q in ['"', '\'']:
    let pat = attr & "=" & q
    var i = tag.find(pat)
    while i >= 0:
      if i == 0 or tag[i - 1] in {' ', '\t', '\r', '\n'}:
        let st = i + pat.len
        let e = tag.find(q, st)
        return if e >= 0: tag[st ..< e] else: ""
      i = tag.find(pat, i + 1)
  ""

proc namedEntity(n: string): string =
  case n
  of "amp": "&"
  of "lt": "<"
  of "gt": ">"
  of "quot": "\""
  of "apos": "'"
  of "nbsp": " "
  of "mdash": "\xE2\x80\x94"
  of "ndash": "\xE2\x80\x93"
  of "hellip": "\xE2\x80\xA6"
  of "lsquo": "\xE2\x80\x98"
  of "rsquo": "\xE2\x80\x99"
  of "ldquo": "\xE2\x80\x9C"
  of "rdquo": "\xE2\x80\x9D"
  of "bull", "middot": "\xC2\xB7"
  of "copy": "\xC2\xA9"
  of "euro": "\xE2\x82\xAC"
  of "auml": "\xC3\xA4"
  of "ouml": "\xC3\xB6"
  of "uuml": "\xC3\xBC"
  of "Auml": "\xC3\x84"
  of "Ouml": "\xC3\x96"
  of "Uuml": "\xC3\x9C"
  of "szlig": "\xC3\x9F"
  of "eacute": "\xC3\xA9"
  of "egrave": "\xC3\xA8"
  of "laquo": "\xC2\xAB"
  of "raquo": "\xC2\xBB"
  else: ""

proc decodeEntities*(s: string): string =
  if '&' notin s: return s
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i)
      if semi > i + 1 and semi - i <= 10:
        let ent = s[i + 1 ..< semi]
        var rep = ""
        if ent[0] == '#' and ent.len > 1:
          try:
            let cp = if ent[1] in {'x', 'X'}: parseHexInt(ent[2 .. ^1]) else: parseInt(ent[1 .. ^1])
            if cp > 0 and cp < 0x110000: rep = $Rune(cp)
          except ValueError: discard
        else:
          rep = namedEntity(ent)
        if rep.len > 0:
          result.add rep
          i = semi + 1
          continue
    result.add s[i]
    inc i

proc parseFeed*(data: string, contentType = ""): seq[RawItem] =
  ## feedcore parses (charset, XML repair, RSS 1.0/2.0, Atom, JSON Feed); items need a title and a link.
  let parsed = parser.parseFeed(data, contentType)
  if not parsed.ok: return
  for fi in parsed.items:
    var it = RawItem(title: fi.title, link: fi.link.strip, image: fi.imageUrl,
                     desc: if fi.summary.len > 0: fi.summary else: fi.body,
                     content: fi.body, published: max(0'i64, fi.publishedTime.toUnix))
    if it.title.len > 0 and it.link.len > 0: result.add it

var feedSession {.threadvar.}: HttpSession

proc fetchFeed*(url: string): tuple[ok: bool, items: seq[RawItem], err: string] =
  ## Downloads through feedcore (WinHTTP backend) and parses one feed.
  try:
    if feedSession == nil: feedSession = openSession("Mozilla/5.0 (Windows NT 10.0; Win64; x64) SpatialNews/0.1")
    let r = httpGet(feedSession, url, 15000)
    if r.statusCode < 200 or r.statusCode >= 300:
      result.err = "http " & $r.statusCode
      return
    result.items = parseFeed(r.body, r.headers.getOrDefault("content-type"))
    result.ok = result.items.len > 0
    if not result.ok: result.err = "no items"
  except CatchableError as e:
    result.err = e.msg.splitLines()[0]
