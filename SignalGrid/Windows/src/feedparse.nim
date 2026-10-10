## Tolerant, allocation-light RSS 2.0 / Atom / RDF parser (no XML library).
import std/strutils
from std/unicode import Rune, runeLen, runeOffset, toUTF8
import types

const
  Months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
  TagEnd = {'>', ' ', '\t', '\r', '\n', '/'}

proc daysFromCivil(y: int, m, d: int): int64 =
  var yy = y.int64
  if m <= 2: dec yy
  let era = (if yy >= 0: yy else: yy - 399) div 400
  let yoe = yy - era * 400
  let mp = (m + 9) mod 12
  let doy = (153 * mp + 2) div 5 + d - 1
  let doe = yoe * 365 + yoe div 4 - yoe div 100 + doy
  era * 146097 + doe - 719468

proc zoneSecs(z: string): int =
  case z.toUpperAscii
  of "", "GMT", "UT", "UTC", "Z": 0
  of "EST": -5 * 3600
  of "EDT": -4 * 3600
  of "CST": -6 * 3600
  of "CDT": -5 * 3600
  of "MST": -7 * 3600
  of "MDT": -6 * 3600
  of "PST": -8 * 3600
  of "PDT": -7 * 3600
  else:
    var s = z
    if s.len >= 3 and s[0] in {'+', '-'}:
      let sign = if s[0] == '-': -1 else: 1
      s = s[1 .. ^1].replace(":", "")
      try:
        let h = parseInt(s[0 .. 1])
        let m = if s.len >= 4: parseInt(s[2 .. 3]) else: 0
        return sign * (h * 3600 + m * 60)
      except ValueError: discard
    0

proc parseDate*(raw: string): int64 =
  ## RFC 822 and ISO 8601 -> unix seconds, 0 on failure.
  let s = raw.strip
  if s.len < 8: return 0
  try:
    if s[0] in Digits and s.len >= 10 and s[4] == '-':
      let y = parseInt(s[0 .. 3])
      let mo = parseInt(s[5 .. 6])
      let d = parseInt(s[8 .. 9])
      var h, mi, sec, off = 0
      if s.len >= 16 and s[10] in {'T', ' ', 't'}:
        h = parseInt(s[11 .. 12])
        mi = parseInt(s[14 .. 15])
        var p = 16
        if s.len >= 19 and s[16] == ':':
          sec = parseInt(s[17 .. 18])
          p = 19
        if p < s.len and s[p] == '.':
          inc p
          while p < s.len and s[p] in Digits: inc p
        if p < s.len: off = zoneSecs(s[p .. ^1].strip)
      return daysFromCivil(y, mo, d) * 86400 + h * 3600 + mi * 60 + sec - off
    var tk = s.replace(",", " ").splitWhitespace
    if tk.len > 0 and tk[0][0] in Letters: tk.delete(0)
    if tk.len < 4: return 0
    let d = parseInt(tk[0])
    let mon = Months.find(tk[1][0 .. 2].toLowerAscii)
    if mon < 0: return 0
    var y = parseInt(tk[2])
    if y < 100: y += (if y < 70: 2000 else: 1900)
    let hms = tk[3].split(':')
    let h = parseInt(hms[0])
    let mi = if hms.len > 1: parseInt(hms[1]) else: 0
    let sec = if hms.len > 2: parseInt(hms[2]) else: 0
    let off = if tk.len > 4: zoneSecs(tk[4]) else: 0
    return daysFromCivil(y, mon + 1, d) * 86400 + h * 3600 + mi * 60 + sec - off
  except ValueError, IndexDefect:
    return 0

proc latin1ToUtf8(s: string): string =
  result = newStringOfCap(s.len + s.len div 8)
  for c in s:
    if c.ord < 0x80: result.add c
    else:
      result.add char(0xC0 or (c.ord shr 6))
      result.add char(0x80 or (c.ord and 0x3F))

const NamedEnt = [("amp", "&"), ("lt", "<"), ("gt", ">"), ("quot", "\""), ("apos", "'"),
  ("nbsp", " "), ("hellip", "…"), ("mdash", "—"), ("ndash", "–"), ("rsquo", "’"),
  ("lsquo", "‘"), ("ldquo", "“"), ("rdquo", "”"), ("copy", "©"), ("raquo", "»"), ("laquo", "«")]

proc decodeEntities*(s: string): string =
  if '&' notin s: return s
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i + 1)
      if semi > i + 1 and semi - i <= 10:
        let name = s[i + 1 ..< semi]
        var rep = ""
        if name[0] == '#':
          try:
            let n = if name.len > 1 and name[1] in {'x', 'X'}: parseHexInt(name[2 .. ^1])
                    else: parseInt(name[1 .. ^1])
            if n > 0 and n < 0x110000: rep = Rune(n).toUTF8
          except ValueError: discard
        else:
          for (k, v) in NamedEnt:
            if k == name:
              rep = v
              break
        if rep.len > 0:
          result.add rep
          i = semi + 1
          continue
    result.add s[i]
    inc i

proc stripTags(s: string): string =
  if '<' notin s: return s
  result = newStringOfCap(s.len)
  var depth = 0
  for c in s:
    if c == '<': inc depth; result.add ' '
    elif c == '>':
      if depth > 0: dec depth
    elif depth == 0: result.add c

proc unCdata(s: string): (string, bool) =
  let t = s.strip
  if t.startsWith("<![CDATA[") and t.endsWith("]]>"):
    (t[9 .. t.len - 4], true)
  else: (s, false)

proc collapse(s: string): string =
  result = newStringOfCap(s.len)
  var sp = true
  for c in s:
    if c in {' ', '\t', '\r', '\n'} or c == '\xA0':
      if not sp: result.add ' '
      sp = true
    else:
      result.add c
      sp = false
  if result.len > 0 and result[^1] == ' ': result.setLen(result.len - 1)

proc cleanText(raw: string, html: bool): string =
  var (t, cd) = unCdata(raw)
  if not cd: t = decodeEntities(t)
  if html or cd or '<' in t: t = stripTags(t)
  collapse(decodeEntities(t))

type Tag = object
  found: bool
  attrs, content: string
  next: int

proc findTag(b, name: string, start = 0): Tag =
  var pos = start
  let open = "<" & name
  while true:
    let i = b.find(open, pos)
    if i < 0: return
    let c = i + open.len
    if c >= b.len: return
    if b[c] notin TagEnd:
      pos = c
      continue
    let gt = b.find('>', c)
    if gt < 0: return
    result.found = true
    if b[gt - 1] == '/':
      result.attrs = b[c ..< gt - 1]
      result.next = gt + 1
    else:
      result.attrs = b[c ..< gt]
      let e = b.find("</" & name & ">", gt + 1)
      if e < 0: result.next = gt + 1
      else:
        result.content = b[gt + 1 ..< e]
        result.next = e + name.len + 3
    return

proc attr(attrs, name: string): string =
  var p = 0
  while true:
    let i = attrs.find(name & "=", p)
    if i < 0: return ""
    if i > 0 and attrs[i - 1] notin {' ', '\t', '\r', '\n'}:
      p = i + 1
      continue
    let q = i + name.len + 1
    if q >= attrs.len: return ""
    let quote = attrs[q]
    if quote notin {'"', '\''}: return ""
    let e = attrs.find(quote, q + 1)
    if e < 0: return ""
    return decodeEntities(attrs[q + 1 ..< e])

iterator blocks(xml, name: string): string =
  var pos = 0
  let open = "<" & name
  let close = "</" & name & ">"
  while true:
    let i = xml.find(open, pos)
    if i < 0: break
    let c = i + open.len
    if c >= xml.len: break
    if xml[c] notin TagEnd:
      pos = c
      continue
    let e = xml.find(close, c)
    if e < 0: break
    yield xml[c ..< e]
    pos = e + close.len

proc truncRunes(s: string, n: int): string =
  if s.len <= n: return s
  if s.runeLen <= n: return s
  s[0 ..< s.runeOffset(n)] & "…"

proc itemLink(b: string): string =
  var pos = 0
  var alt = ""
  while true:
    let t = findTag(b, "link", pos)
    if not t.found: break
    pos = t.next
    let href = attr(t.attrs, "href")
    let txt = cleanText(t.content, false).strip
    if txt.startsWith("http"): return txt
    if href.len > 0:
      let rel = attr(t.attrs, "rel")
      if rel == "" or rel == "alternate": return href
      if alt.len == 0 and rel != "self" and rel != "replies" and rel != "enclosure": alt = href
  alt

proc parseFeed*(xml: string, feedUrl: string, now: int64): seq[Story] =
  var x = xml
  if x.startsWith("\xEF\xBB\xBF"): x = x[3 .. ^1]
  let head = x[0 ..< min(200, x.len)].toLowerAscii
  if "iso-8859-1" in head or "windows-1252" in head: x = latin1ToUtf8(x)
  let isAtom = "<entry" in x and "<item" notin x
  for blk in blocks(x, if isAtom: "entry" else: "item"):
    var s: Story
    s.title = cleanText(findTag(blk, "title").content, false)
    s.link = itemLink(blk)
    var guid = cleanText(findTag(blk, "guid").content, false)
    if guid.len == 0: guid = cleanText(findTag(blk, "id").content, false)
    if s.link.len == 0 and guid.startsWith("http"): s.link = guid
    if s.title.len == 0: s.title = s.link
    if s.title.len == 0: continue
    for dt in ["pubDate", "published", "dc:date", "updated", "date"]:
      let t = findTag(blk, dt)
      if t.found:
        s.t = parseDate(cleanText(t.content, false))
        if s.t > 0: break
    if s.t <= 0 or s.t > now: s.t = now
    var sm = findTag(blk, "description")
    if not sm.found or sm.content.strip.len == 0: sm = findTag(blk, "summary")
    if not sm.found or sm.content.strip.len == 0: sm = findTag(blk, "content:encoded")
    if not sm.found or sm.content.strip.len == 0: sm = findTag(blk, "content")
    s.summary = truncRunes(cleanText(sm.content, true), 500)
    s.title = truncRunes(s.title, 300)
    s.id = fnv64(feedUrl & "|" & (if guid.len > 0: guid else: s.link & s.title))
    result.add s
