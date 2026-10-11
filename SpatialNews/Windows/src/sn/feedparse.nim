## Tolerant RSS 2.0 / Atom / RSS 1.0 scanner (no XML parser: real-world feeds are often malformed).
import std/[strutils, times]
from std/unicode import Rune, `$`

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

proc tagInner(s, name: string, start = 0): string =
  let o = findOpen(s, name, start)
  if o < 0: return ""
  let gt = s.find('>', o)
  if gt < 0 or s[gt - 1] == '/': return ""
  let c = s.find("</" & name & ">", gt)
  if c < 0: return ""
  s[gt + 1 ..< c]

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

proc stripTags(s: string): string =
  result = newStringOfCap(s.len)
  var inTag = false
  for c in s:
    if c == '<':
      inTag = true
      result.add ' '
    elif c == '>' and inTag:
      inTag = false
    elif not inTag:
      result.add c

proc plainText(raw: string): string =
  var s = raw.strip
  var cdata = false
  if s.startsWith("<![CDATA["):
    s = s[9 .. ^1]
    let e = s.rfind("]]>")
    if e >= 0: s = s[0 ..< e]
    cdata = true
  if not cdata: s = decodeEntities(s)   # escaped HTML (&lt;p&gt;) becomes real markup
  s = decodeEntities(stripTags(s))
  s.splitWhitespace().join(" ")

# ------------------------------------------------------------------ dates
proc monthIdx(m: string): int =
  const names = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
  let l = m.toLowerAscii
  for i, n in names:
    if l.startsWith(n): return i + 1

proc tzOffset(tz: string): int =
  case tz.toUpperAscii
  of "", "GMT", "UT", "UTC", "Z": 0
  of "EST": -5 * 3600
  of "EDT": -4 * 3600
  of "CST": -6 * 3600
  of "CDT": -5 * 3600
  of "MST": -7 * 3600
  of "MDT": -6 * 3600
  of "PST": -8 * 3600
  of "PDT": -7 * 3600
  of "CET": 3600
  of "CEST": 7200
  else:
    if tz.len >= 5 and tz[0] in {'+', '-'}:
      let sign = if tz[0] == '-': -1 else: 1
      let digits = tz[1 .. ^1].replace(":", "")
      try:
        sign * (parseInt(digits[0 .. 1]) * 3600 + parseInt(digits[2 .. 3]) * 60)
      except ValueError: 0
    else: 0

proc mkEpoch(y, mo, d, h, mi, s, off: int): int64 =
  try:
    if mo < 1 or mo > 12: return 0
    dateTime(y, Month(mo), d, h, mi, s, 0, utc()).toTime.toUnix - off
  except CatchableError, RangeDefect: 0

proc parseDate*(raw: string): int64 =
  let s = raw.strip
  if s.len < 8: return 0
  try:
    if s.len >= 10 and s[4] == '-':
      let y = parseInt(s[0 .. 3])
      let mo = parseInt(s[5 .. 6])
      let d = parseInt(s[8 .. 9])
      var h, mi, sec, off = 0
      if s.len >= 16:
        h = parseInt(s[11 .. 12])
        mi = parseInt(s[14 .. 15])
        if s.len >= 19 and s[16] == ':': sec = parseInt(s[17 .. 18])
        var p = 19
        if p < s.len and s[p] == '.':
          inc p
          while p < s.len and s[p].isDigit: inc p
        if p < s.len: off = tzOffset(s[p .. ^1])
      return mkEpoch(y, mo, d, h, mi, sec, off)
    var parts = s.replace(",", " ").splitWhitespace()
    if parts.len > 0 and parts[0][0].isAlphaAscii: parts.delete(0)
    if parts.len < 4: return 0
    let d = parseInt(parts[0])
    let mo = monthIdx(parts[1])
    var y = parseInt(parts[2])
    if y < 100: y += (if y < 70: 2000 else: 1900)
    let tm = parts[3].split(':')
    let h = parseInt(tm[0])
    let mi = if tm.len > 1: parseInt(tm[1]) else: 0
    let sec = if tm.len > 2: parseInt(tm[2]) else: 0
    mkEpoch(y, mo, d, h, mi, sec, if parts.len > 4: tzOffset(parts[4]) else: 0)
  except ValueError: 0

# ------------------------------------------------------------------ items
proc itemLink(b: string): string =
  var pos = 0
  while true:
    let o = findOpen(b, "link", pos)
    if o < 0: break
    let gt = b.find('>', o)
    if gt < 0: break
    let tag = b[o .. gt]
    let href = attrOf(tag, "href")
    if href.len > 0:
      let rel = attrOf(tag, "rel")
      if rel.len == 0 or rel == "alternate": return decodeEntities(href)
    elif b[gt - 1] != '/':
      let c = b.find("</link>", gt)
      if c > 0:
        let t = plainText(b[gt + 1 ..< c])
        if t.startsWith("http"): return t
    pos = gt
  let g = plainText(tagInner(b, "guid"))
  if g.startsWith("http"): g else: ""

proc looksLikeImage(u: string): bool =
  let l = u.toLowerAscii.split('?')[0]
  l.endsWith(".jpg") or l.endsWith(".jpeg") or l.endsWith(".png") or l.endsWith(".webp") or
    l.endsWith(".gif")

proc itemImage(b, rawHtml: string): string =
  for name in ["media:content", "media:thumbnail", "enclosure", "itunes:image"]:
    var pos = 0
    while true:
      let o = findOpen(b, name, pos)
      if o < 0: break
      let gt = b.find('>', o)
      if gt < 0: break
      let tag = b[o .. gt]
      var u = attrOf(tag, "url")
      if u.len == 0: u = attrOf(tag, "href")
      let typ = attrOf(tag, "type")
      let med = attrOf(tag, "medium")
      if u.startsWith("http") and not typ.startsWith("video") and med != "video" and
         (name == "media:thumbnail" or typ.startsWith("image") or med == "image" or
          (typ.len == 0 and looksLikeImage(u))):
        return decodeEntities(u)
      pos = gt
  var h = rawHtml
  if "&lt;img" in h: h = decodeEntities(h)
  let i = h.find("<img")
  if i >= 0:
    let e = h.find('>', i)
    if e > i:
      let src = attrOf(h[i .. e], "src")
      if src.startsWith("http"): return decodeEntities(src)

proc parseItem(b: string): RawItem =
  result.title = plainText(tagInner(b, "title"))
  var rawDesc = tagInner(b, "description")
  if rawDesc.len == 0: rawDesc = tagInner(b, "summary")
  let rawContent = block:
    let c = tagInner(b, "content:encoded")
    if c.len > 0: c else: tagInner(b, "content")
  if rawDesc.len == 0: rawDesc = rawContent
  result.desc = plainText(rawDesc)
  result.content = plainText(rawContent)
  if result.content.len > 2000: result.content.setLen(2000)
  result.link = itemLink(b)
  result.image = itemImage(b, rawContent & rawDesc)
  for dn in ["pubDate", "published", "updated", "dc:date"]:
    let d = plainText(tagInner(b, dn))
    if d.len > 0:
      result.published = parseDate(d)
      if result.published > 0: break

proc fixEncoding(data: string): string =
  let head = data[0 ..< min(data.len, 200)].toLowerAscii
  if "iso-8859-1" in head or "windows-1252" in head or "latin1" in head:
    result = newStringOfCap(data.len + data.len div 8)
    for c in data:
      if c.ord < 0x80: result.add c
      else:
        result.add char(0xC0 or (c.ord shr 6))
        result.add char(0x80 or (c.ord and 0x3F))
  else:
    result = data

proc parseFeed*(data: string): seq[RawItem] =
  let s = fixEncoding(data)
  let isAtom = findOpen(s, "entry", 0) >= 0 and findOpen(s, "item", 0) < 0
  let tag = if isAtom: "entry" else: "item"
  let closeTag = "</" & tag & ">"
  var pos = 0
  while true:
    let o = findOpen(s, tag, pos)
    if o < 0: break
    let gt = s.find('>', o)
    if gt < 0: break
    let e = s.find(closeTag, gt)
    if e < 0: break
    let it = parseItem(s[gt + 1 ..< e])
    if it.title.len > 0 and it.link.len > 0: result.add it
    pos = e + closeTag.len
