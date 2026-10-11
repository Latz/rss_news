## Tolerant, allocation-light RSS 2.0 / Atom scanner (no full XML parse).
import std/strutils

type RawItem* = object
  title*, link*, summary*: string
  ts*: int64

proc daysFromCivil(y0, m, d: int): int64 =
  let y = if m <= 2: y0 - 1 else: y0
  let era = (if y >= 0: y else: y - 399) div 400
  let yoe = y - era * 400
  let doy = (153 * (m + (if m > 2: -3 else: 9)) + 2) div 5 + d - 1
  let doe = yoe * 365 + yoe div 4 - yoe div 100 + doy
  int64(era * 146097 + doe - 719468)

const months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

proc zoneOffset(z: string): int =
  let s = z.strip()
  if s.len == 0: return 0
  if s[0] in {'+', '-'} and s.len >= 5:
    let digits = s[1..^1].replace(":", "")
    if digits.len >= 4 and digits[0..3].allCharsInSet(Digits):
      let v = parseInt(digits[0..1]) * 3600 + parseInt(digits[2..3]) * 60
      return if s[0] == '-': -v else: v
  case s.toUpperAscii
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
  else: 0

proc parseDate*(s0: string): int64 =
  ## Handles RFC 822 and ISO 8601. Returns 0 when unparseable.
  let s = s0.strip()
  if s.len < 8: return 0
  try:
    if s.len >= 10 and s[4] == '-' and s[7] == '-':
      let y = parseInt(s[0..3])
      let mo = parseInt(s[5..6])
      let d = parseInt(s[8..9])
      var h, mi, se, off = 0
      if s.len >= 16 and s[10] in {'T', 't', ' '}:
        h = parseInt(s[11..12])
        mi = parseInt(s[14..15])
        var p = 16
        if p + 2 < s.len and s[p] == ':':
          se = parseInt(s[p+1..p+2])
          p += 3
        if p < s.len and s[p] == '.':
          inc p
          while p < s.len and s[p] in Digits: inc p
        if p < s.len: off = zoneOffset(s[p..^1])
      return daysFromCivil(y, mo, d) * 86400 + h * 3600 + mi * 60 + se - off
    # RFC 822: [Day,] D Mon YYYY HH:MM[:SS] zone
    var t = s
    let comma = t.find(',')
    if comma >= 0: t = t[comma+1..^1]
    let parts = t.splitWhitespace()
    if parts.len < 4 or parts[1].len < 3: return 0
    let d = parseInt(parts[0])
    let mo = months.find(parts[1][0..2].toLowerAscii) + 1
    if mo == 0: return 0
    var y = parseInt(parts[2])
    if y < 100: y += (if y < 70: 2000 else: 1900)
    let hms = parts[3].split(':')
    let h = parseInt(hms[0])
    let mi = if hms.len > 1: parseInt(hms[1]) else: 0
    let se = if hms.len > 2: parseInt(hms[2]) else: 0
    let off = if parts.len > 4: zoneOffset(parts[4]) else: 0
    return daysFromCivil(y, mo, d) * 86400 + h * 3600 + mi * 60 + se - off
  except ValueError:
    return 0

proc utf8(cp: int): string =
  if cp < 0x80: result = $char(cp)
  elif cp < 0x800:
    result = $char(0xC0 or (cp shr 6)) & $char(0x80 or (cp and 0x3F))
  elif cp < 0x10000:
    result = $char(0xE0 or (cp shr 12)) & $char(0x80 or ((cp shr 6) and 0x3F)) &
             $char(0x80 or (cp and 0x3F))
  else:
    result = $char(0xF0 or (cp shr 18)) & $char(0x80 or ((cp shr 12) and 0x3F)) &
             $char(0x80 or ((cp shr 6) and 0x3F)) & $char(0x80 or (cp and 0x3F))

proc decodeEntities(s: string): string =
  if '&' notin s: return s
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i, min(s.high, i + 10))
      if semi > 0:
        let e = s[i+1..semi-1]
        var rep = ""
        case e
        of "amp": rep = "&"
        of "lt": rep = "<"
        of "gt": rep = ">"
        of "quot": rep = "\""
        of "apos": rep = "'"
        of "nbsp": rep = " "
        else:
          if e.len > 1 and e[0] == '#':
            try:
              let cp = if e[1] in {'x', 'X'}: parseHexInt(e[2..^1]) else: parseInt(e[1..^1])
              if cp > 0 and cp < 0x110000: rep = utf8(cp)
            except ValueError: discard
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
    elif c == '>': inTag = false
    elif not inTag: result.add c

proc cleanText(raw: string): string =
  var s = raw.strip()
  if s.startsWith("<![CDATA["):
    s = s[9..^1]
    if s.endsWith("]]>"): s.setLen(s.len - 3)
    s = stripTags(s)
  else:
    s = decodeEntities(s)
    if '<' in s: s = stripTags(s)
  s = decodeEntities(s)
  result = newStringOfCap(s.len)
  var sp = false
  for c in s:
    if c in {' ', '\t', '\r', '\n'}:
      sp = true
    else:
      if sp and result.len > 0: result.add ' '
      sp = false
      result.add c

proc tagContent(b: string, tag: string): string =
  ## Content of the first <tag ...>...</tag>; "" if missing.
  var p = 0
  while true:
    p = b.find('<' & tag, p)
    if p < 0: return ""
    let q = p + tag.len + 1
    if q < b.len and b[q] in {'>', ' ', '\t', '\r', '\n', '/'}:
      let gt = b.find('>', q)
      if gt < 0: return ""
      if b[gt-1] == '/': return ""
      let e = b.find("</" & tag & ">", gt)
      if e < 0: return ""
      return b[gt+1..e-1]
    p = q

proc atomLink(b: string): string =
  var p = 0
  while true:
    p = b.find("<link", p)
    if p < 0: return ""
    let gt = b.find('>', p)
    if gt < 0: return ""
    let tagText = b[p..gt]
    let h = tagText.find("href=")
    if h >= 0 and ("rel=\"alternate\"" in tagText or "rel=" notin tagText):
      let qc = tagText[h+5]
      let e = tagText.find(qc, h+6)
      if e > 0: return decodeEntities(tagText[h+6..e-1])
    p = gt

proc parseFeed*(xml: string): seq[RawItem] =
  let atom = xml.find("<entry") >= 0 and xml.find("<item") < 0
  let open = if atom: "<entry" else: "<item"
  let close = if atom: "</entry>" else: "</item>"
  var p = 0
  while true:
    let s = xml.find(open, p)
    if s < 0: break
    let e = xml.find(close, s)
    if e < 0: break
    p = e + close.len
    let b = xml[s..e]
    var it: RawItem
    it.title = cleanText(tagContent(b, "title"))
    if atom: it.link = atomLink(b)
    else:
      it.link = cleanText(tagContent(b, "link"))
      if it.link.len == 0: it.link = cleanText(tagContent(b, "guid"))
    var d = tagContent(b, "pubDate")
    if d.len == 0: d = tagContent(b, "published")
    if d.len == 0: d = tagContent(b, "updated")
    if d.len == 0: d = tagContent(b, "dc:date")
    it.ts = parseDate(cleanText(d))
    var sm = tagContent(b, "description")
    if sm.len == 0: sm = tagContent(b, "summary")
    if sm.len == 0: sm = tagContent(b, "content")
    it.summary = cleanText(sm)
    if it.summary.len > 300: it.summary.setLen(300)
    if it.title.len > 0 and it.link.len > 0 and it.ts > 0:
      result.add it
