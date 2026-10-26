## Feeds through feedcore (fetch + parse, common/feedcore); plus the small entity/attribute helpers the page scanning uses.
import std/[strutils, times, tables]
from std/unicode import Rune, `$`
import feedcore/http
from feedcore/parser import nil

type RawItem* = object
  title*, link*, desc*, content*, image*: string
  published*: int64

proc isNameEnd(character: char): bool = character in {' ', '>', '/', '\t', '\r', '\n'}

proc findOpen(text, name: string, start: int): int =
  ## index of "<name" followed by a tag-name terminator, or -1
  let pat = "<" & name
  var i = start
  while true:
    i = text.find(pat, i)
    if i < 0: return -1
    let endPos = i + pat.len
    if endPos < text.len and isNameEnd(text[endPos]): return i
    i = endPos

proc attrOf*(tag, attr: string): string =
  for quote in ['"', '\'']:
    let pat = attr & "=" & quote
    var i = tag.find(pat)
    while i >= 0:
      if i == 0 or tag[i - 1] in {' ', '\t', '\r', '\n'}:
        let start = i + pat.len
        let endPos = tag.find(quote, start)
        return if endPos >= 0: tag[start ..< endPos] else: ""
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

proc decodeEntities*(text: string): string =
  if '&' notin text: return text
  result = newStringOfCap(text.len)
  var i = 0
  while i < text.len:
    if text[i] == '&':
      let semi = text.find(';', i)
      if semi > i + 1 and semi - i <= 10:
        let ent = text[i + 1 ..< semi]
        var rep = ""
        if ent[0] == '#' and ent.len > 1:
          try:
            let codepoint = if ent[1] in {'x', 'X'}: parseHexInt(ent[2 .. ^1]) else: parseInt(ent[1 .. ^1])
            if codepoint > 0 and codepoint < 0x110000: rep = $Rune(codepoint)
          except ValueError: discard
        else:
          rep = namedEntity(ent)
        if rep.len > 0:
          result.add rep
          i = semi + 1
          continue
    result.add text[i]
    inc i

proc parseFeed*(data: string, contentType = ""): seq[RawItem] =
  ## feedcore parses (charset, XML repair, RSS 1.0/2.0, Atom, JSON Feed); items need a title and a link.
  let parsed = parser.parseFeed(data, contentType)
  if not parsed.ok: return
  for feedItem in parsed.items:
    var item = RawItem(title: feedItem.title, link: feedItem.link.strip, image: feedItem.imageUrl,
                     desc: if feedItem.summary.len > 0: feedItem.summary else: feedItem.body,
                     content: feedItem.body, published: max(0'i64, feedItem.publishedTime.toUnix))
    if item.title.len > 0 and item.link.len > 0: result.add item

var feedSession {.threadvar.}: HttpSession

proc fetchFeed*(url: string): tuple[ok: bool, items: seq[RawItem], err: string] =
  ## Downloads through feedcore (WinHTTP backend) and parses one feed.
  try:
    if feedSession == nil: feedSession = openSession("Mozilla/5.0 (Windows NT 10.0; Win64; x64) SpatialNews/0.1")
    let response = httpGet(feedSession, url, 15000)
    if response.statusCode < 200 or response.statusCode >= 300:
      result.err = "http " & $response.statusCode
      return
    result.items = parseFeed(response.body, response.headers.getOrDefault("content-type"))
    result.ok = result.items.len > 0
    if not result.ok: result.err = "no items"
  except CatchableError as e:
    result.err = e.msg.splitLines()[0]
