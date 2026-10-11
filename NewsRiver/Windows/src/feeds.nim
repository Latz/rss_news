## Tolerant RSS 2.0 / Atom / RDF parser. Hand-rolled scanner: real-world feeds are routinely
## not well-formed XML (stray entities, mixed encodings), which std/parsexml rejects.
import std/[strutils, unicode, times]
import types

type TagHit = object
  attrs, inner: string
  selfClosing: bool
  next: int

proc fnv64*(s: string): string =
  var h = 0xcbf29ce484222325'u64
  for c in s:
    h = (h xor uint64(ord(c))) * 0x100000001b3'u64
  toHex(h, 16).toLowerAscii

proc findTagStart(s, name: string, start: int): int =
  var i = start
  while true:
    i = s.find('<' & name, i)
    if i < 0: return -1
    let c = i + 1 + name.len
    if c < s.len and s[c] in {' ', '>', '/', '\t', '\r', '\n'}: return i
    i = c

proc nextTag(s, name: string, start: int, hit: var TagHit): bool =
  let i = findTagStart(s, name, start)
  if i < 0: return false
  let gt = s.find('>', i)
  if gt < 0: return false
  hit.attrs = s[i + 1 + name.len ..< gt]
  hit.selfClosing = hit.attrs.endsWith("/")
  if hit.selfClosing:
    hit.inner = ""
    hit.next = gt + 1
  else:
    let close = s.find("</" & name & ">", gt + 1)
    if close < 0:
      hit.inner = ""
      hit.next = gt + 1
    else:
      hit.inner = s[gt + 1 ..< close]
      hit.next = close + name.len + 3
  true

proc firstTag(s, name: string): string =
  var h: TagHit
  if nextTag(s, name, 0, h): h.inner else: ""

proc attr(attrs, name: string): string =
  var i = 0
  while true:
    i = attrs.find(name & "=", i)
    if i < 0: return ""
    if i == 0 or attrs[i - 1] in {' ', '\t', '\r', '\n'}:
      let q = i + name.len + 1
      if q < attrs.len and attrs[q] in {'"', '\''}:
        let e = attrs.find(attrs[q], q + 1)
        if e > 0: return attrs[q + 1 ..< e]
        return ""
    inc i

# ---- text cleanup ------------------------------------------------------------------------------
const named = [("amp", "&"), ("lt", "<"), ("gt", ">"), ("quot", "\""), ("apos", "'"),
  ("nbsp", " "), ("auml", "ä"), ("ouml", "ö"), ("uuml", "ü"), ("Auml", "Ä"), ("Ouml", "Ö"),
  ("Uuml", "Ü"), ("szlig", "ß"), ("ndash", "–"), ("mdash", "—"), ("hellip", "…"),
  ("laquo", "«"), ("raquo", "»"), ("lsquo", "‘"), ("rsquo", "’"), ("ldquo", "“"),
  ("rdquo", "”"), ("bdquo", "„"), ("euro", "€"), ("copy", "©")]

proc decodeEntities(s: string): string =
  if '&' notin s: return s
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i + 1)
      if semi > 0 and semi - i <= 10:
        let ent = s[i + 1 ..< semi]
        var done = false
        if ent.len > 1 and ent[0] == '#':
          try:
            let cp = if ent[1] in {'x', 'X'}: parseHexInt(ent[2 .. ^1]) else: parseInt(ent[1 .. ^1])
            if cp > 0 and cp < 0x110000:
              result.add Rune(cp).toUTF8
              done = true
          except ValueError: discard
        else:
          for (n, v) in named:
            if ent == n:
              result.add v
              done = true
              break
        if done:
          i = semi + 1
          continue
    result.add s[i]
    inc i

proc stripTags(s: string): string =
  if '<' notin s: return s
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '<' and i + 1 < s.len and (s[i + 1].isAlphaAscii or s[i + 1] in {'/', '!'}):
      let e = s.find('>', i)
      if e < 0: break
      result.add ' '
      i = e + 1
    else:
      result.add s[i]
      inc i

proc cleanText(raw: string): string =
  var s = raw.strip
  if s.startsWith("<![CDATA["):
    s = s[9 .. ^1]
    if s.endsWith("]]>"): s.setLen s.len - 3
  else:
    s = decodeEntities(s)
  s = decodeEntities(stripTags(s))
  var prevSpace = true
  result = newStringOfCap(s.len)
  for c in s:
    if c in {' ', '\t', '\r', '\n'}:
      if not prevSpace: result.add ' '
      prevSpace = true
    else:
      result.add c
      prevSpace = false
  result.removeSuffix ' '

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

# ---- dates -------------------------------------------------------------------------------------
proc parseDate*(s: string, fallback: int64): int64 =
  let t = s.strip
  if t.len < 8: return fallback
  try:
    var y, mo, d, hh, mm, ss, off: int
    if t[0].isDigit and t.len >= 10 and t[4] == '-':
      y = parseInt(t[0 .. 3]); mo = parseInt(t[5 .. 6]); d = parseInt(t[8 .. 9])
      var i = 10
      if t.len >= 16 and t[10] in {'T', ' '}:
        hh = parseInt(t[11 .. 12]); mm = parseInt(t[14 .. 15]); i = 16
        if t.len >= 19 and t[16] == ':':
          ss = parseInt(t[17 .. 18]); i = 19
        if i < t.len and t[i] == '.':
          inc i
          while i < t.len and t[i].isDigit: inc i
        if i < t.len and t[i] in {'+', '-'} and t.len >= i + 6:
          off = parseInt(t[i + 1 .. i + 2]) * 3600 + parseInt(t[i + 4 .. i + 5]) * 60
          if t[i] == '-': off = -off
    else:
      let parts = strutils.splitWhitespace(t.replace(",", " "))
      var k = 0
      if not parts[0][0].isDigit: inc k
      d = parseInt(parts[k])
      let mon = parts[k + 1].toLowerAscii[0 .. 2]
      mo = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"].find(mon) + 1
      if mo == 0: return fallback
      y = parseInt(parts[k + 2])
      if y < 100: y += 2000
      let tm = parts[k + 3].split(':')
      hh = parseInt(tm[0]); mm = parseInt(tm[1])
      if tm.len > 2: ss = parseInt(tm[2])
      if parts.len > k + 4:
        let z = parts[k + 4]
        if z[0] in {'+', '-'} and z.len >= 5:
          off = parseInt(z[1 .. 2]) * 3600 + parseInt(z[3 .. 4]) * 60
          if z[0] == '-': off = -off
        elif z == "EST": off = -5 * 3600
        elif z == "EDT": off = -4 * 3600
        elif z == "PST": off = -8 * 3600
        elif z == "PDT": off = -7 * 3600
    result = dateTime(y, Month(mo), d, hh, mm, ss, 0, utc()).toTime.toUnix - off
  except CatchableError:
    result = fallback

# ---- feed --------------------------------------------------------------------------------------
proc latin1ToUtf8(s: string): string =
  result = newStringOfCap(s.len + s.len div 8)
  for c in s:
    if ord(c) < 128: result.add c
    else:
      result.add char(0xC0 or (ord(c) shr 6))
      result.add char(0x80 or (ord(c) and 0x3F))

proc normalizeEncoding*(body: string): string =
  let head = body[0 ..< min(body.len, 200)].toLowerAscii
  if "iso-8859-1" in head or "windows-1252" in head or "iso-8859-15" in head: latin1ToUtf8(body)
  else: body

proc pickLink(block1: string): string =
  var h: TagHit
  var pos = 0
  while nextTag(block1, "link", pos, h):
    pos = h.next
    let href = attr(h.attrs, "href")
    if href.len > 0:
      let rel = attr(h.attrs, "rel")
      if rel.len == 0 or rel == "alternate": return decodeEntities(href).strip
    else:
      var t = h.inner.strip
      if t.startsWith("<![CDATA["): t = t[9 ..< max(9, t.len - 3)]
      if t.startsWith("http"): return decodeEntities(t).strip
  let g = cleanText(firstTag(block1, "guid"))
  if g.startsWith("http"): g else: ""

proc parseFeed*(xml: string, now: int64): tuple[title: string, items: seq[Article]] =
  let firstItem = min(
    (let a = xml.find("<item"); if a < 0: xml.len else: a),
    (let b = xml.find("<entry"); if b < 0: xml.len else: b))
  result.title = cleanText(firstTag(xml[0 ..< firstItem], "title"))
  for tag in ["item", "entry"]:
    var h: TagHit
    var pos = 0
    while nextTag(xml, tag, pos, h):
      pos = h.next
      let b = h.inner
      var a: Article
      a.title = truncate(cleanText(firstTag(b, "title")), 220)
      a.url = pickLink(b)
      if a.title.len == 0 or a.url.len == 0: continue
      for t in ["description", "summary", "content:encoded", "content"]:
        let c = cleanText(firstTag(b, t))
        if c.len > 0:
          a.teaser = truncate(c, 280)
          break
      if a.teaser.startsWith("Article URL:") or a.teaser == a.title: a.teaser = ""
      var ds = ""
      for t in ["pubDate", "published", "updated", "dc:date"]:
        ds = firstTag(b, t)
        if ds.len > 0: break
      a.publishedAt = min(parseDate(ds, now), now)
      var th: TagHit
      for t in ["media:thumbnail", "media:content", "enclosure"]:
        if nextTag(b, t, 0, th):
          let u = attr(th.attrs, "url")
          if u.len > 0:
            a.imageUrl = decodeEntities(u)
            break
      a.domain = hostOf(a.url)
      a.id = fnv64(a.url)
      result.items.add a
    if result.items.len > 0: break
