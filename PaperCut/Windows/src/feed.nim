## WinHTTP client + tolerant RSS 2.0 / Atom parser + HTML-to-text + light readability extraction.
## Pure functions only (no globals): safe to run on the worker thread.
import std/[strutils, times, unicode]
import winim/lean
import winim/inc/winhttp

type
  HttpResult* = object
    status*: int
    body*: string
    contentType*: string

  RawItem* = object
    title*, link*, teaser*, content*, imageUrl*, author*, category*, publisher*: string
    published*: int64
    feedRank*: int            # position inside its feed (0 = top)
    feedSize*: int

  PageInfo* = object
    text*, ogImage*, ogDesc*: string

const UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Papercut/0.1 (+newspaper RSS reader)"

# ------------------------------------------------------------------ HTTP
proc splitUrl(url: string): tuple[secure: bool, host: string, port: int, path: string] =
  var u = url
  result.secure = u.startsWith("https://")
  if result.secure: u = u[8 .. ^1]
  elif u.startsWith("http://"): u = u[7 .. ^1]
  var slash = u.find('/')
  let hostport = if slash < 0: u else: u[0 ..< slash]
  result.path = if slash < 0: "/" else: u[slash .. ^1]
  let colon = hostport.rfind(':')
  if colon > 0 and hostport[colon + 1 .. ^1].allCharsInSet(Digits):
    result.host = hostport[0 ..< colon]
    result.port = parseInt(hostport[colon + 1 .. ^1])
  else:
    result.host = hostport
    result.port = if result.secure: 443 else: 80

proc httpGet*(url: string, timeoutMs = 12000, maxBytes = 4_000_000,
              accept = "application/rss+xml, application/atom+xml, application/xml, text/xml, text/html;q=0.8, */*;q=0.5"): HttpResult =
  let (secure, host, port, path) = splitUrl(url)
  if host.len == 0: return
  let ses = WinHttpOpen(newWideCString(UserAgent), 4, nil, nil, 0)   # 4 = automatic proxy (Win8.1+)
  if ses == nil: return
  defer: discard WinHttpCloseHandle(ses)
  discard WinHttpSetTimeouts(ses, 6000, 6000, int32 timeoutMs, int32 timeoutMs)
  let con = WinHttpConnect(ses, newWideCString(host), INTERNET_PORT port, 0)
  if con == nil: return
  defer: discard WinHttpCloseHandle(con)
  let req = WinHttpOpenRequest(con, newWideCString("GET"), newWideCString(path), nil, nil, nil,
                               if secure: WINHTTP_FLAG_SECURE else: 0)
  if req == nil: return
  defer: discard WinHttpCloseHandle(req)
  var decomp: DWORD = 3                                   # gzip + deflate, transparently
  discard WinHttpSetOption(req, 118, addr decomp, 4)
  let hdr = "Accept: " & accept & "\r\nAccept-Language: de-DE,de;q=0.9,en;q=0.6\r\n"
  discard WinHttpAddRequestHeaders(req, newWideCString(hdr), DWORD(-1), 0x20000000'i32 or 0x80000000'i32)
  if WinHttpSendRequest(req, nil, 0, nil, 0, 0, 0) == 0: return
  if WinHttpReceiveResponse(req, nil) == 0: return
  var code: DWORD
  var sz: DWORD = 4
  discard WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER, nil, addr code, addr sz, nil)
  result.status = int code
  var ct = newSeq[uint16](256)
  var ctSz = DWORD(ct.len * 2)
  if WinHttpQueryHeaders(req, 1, nil, addr ct[0], addr ctSz, nil) != 0:     # 1 = CONTENT_TYPE
    result.contentType = $cast[WideCString](addr ct[0])
  var buf = newString(16384)
  while true:
    var avail: DWORD
    if WinHttpQueryDataAvailable(req, addr avail) == 0 or avail == 0: break
    let want = int min(avail, DWORD buf.len)
    var got: DWORD
    if WinHttpReadData(req, addr buf[0], DWORD want, addr got) == 0 or got == 0: break
    result.body.add buf[0 ..< int got]
    if result.body.len > maxBytes: break

# ------------------------------------------------------------------ text helpers
proc decodeEntities*(s: string): string =
  if '&' notin s: return s
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semi = s.find(';', i + 1)
      if semi > i and semi - i <= 10:
        let name = s[i + 1 ..< semi]
        var rep = ""
        case name
        of "amp": rep = "&"
        of "lt": rep = "<"
        of "gt": rep = ">"
        of "quot": rep = "\""
        of "apos": rep = "'"
        of "nbsp": rep = " "
        of "auml": rep = "ä"
        of "ouml": rep = "ö"
        of "uuml": rep = "ü"
        of "Auml": rep = "Ä"
        of "Ouml": rep = "Ö"
        of "Uuml": rep = "Ü"
        of "szlig": rep = "ß"
        of "ndash": rep = "–"
        of "mdash": rep = "—"
        of "hellip": rep = "…"
        of "laquo": rep = "«"
        of "raquo": rep = "»"
        of "lsquo": rep = "‘"
        of "rsquo": rep = "’"
        of "ldquo": rep = "“"
        of "rdquo": rep = "”"
        of "bdquo": rep = "„"
        of "euro": rep = "€"
        of "shy": rep = ""
        else:
          if name.len > 1 and name[0] == '#':
            var cp = 0
            try:
              if name[1] in {'x', 'X'}: cp = parseHexInt(name[2 .. ^1]) else: cp = parseInt(name[1 .. ^1])
              if cp > 0 and cp < 0x110000: rep = Rune(cp).toUTF8
            except ValueError: discard
        if rep.len > 0 or name in ["shy"]:
          result.add rep
          i = semi + 1
          continue
    result.add s[i]
    inc i

proc stripBlocks(s: string, tag: string): string =
  ## Removes <tag ...>...</tag> blocks (script, style, ...), case-insensitively.
  result = newStringOfCap(s.len)
  let low = s.toLowerAscii
  let open = "<" & tag
  let close = "</" & tag & ">"
  var i = 0
  while i < s.len:
    let a = low.find(open, i)
    if a < 0 or (a + open.len < low.len and low[a + open.len] notin {' ', '>', '\t', '\n', '\r', '/'}):
      if a >= 0:
        result.add s[i ..< a + open.len]
        i = a + open.len
        continue
      result.add s[i .. ^1]
      break
    result.add s[i ..< a]
    let b = low.find(close, a)
    if b < 0: break
    i = b + close.len

proc htmlToText*(html: string): string =
  var h = html
  for t in ["script", "style", "noscript", "figure", "iframe", "svg", "form", "nav", "aside", "footer"]:
    h = stripBlocks(h, t)
  var o = newStringOfCap(h.len)
  var i = 0
  while i < h.len:
    let c = h[i]
    if c == '<':
      if h.continuesWith("<!--", i):
        let e = h.find("-->", i)
        i = if e < 0: h.len else: e + 3
        continue
      let e = h.find('>', i)
      if e < 0: break
      var name = h[i + 1 ..< e].strip(chars = {'/', ' ', '\n', '\t', '\r'}).toLowerAscii
      let sp = name.find({' ', '\n', '\t', '\r', '/'})
      if sp > 0: name = name[0 ..< sp]
      case name
      of "p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "tr", "section", "article", "ul", "ol":
        o.add "\n\n"
      of "br": o.add '\n'
      of "a", "span", "b", "i", "em", "strong", "u", "sup", "sub", "small", "abbr", "cite", "code", "mark",
         "font", "time", "q", "s", "big", "wbr", "bdi":
        discard                                   # inline markup: "<a>disk</a>, even" must stay "disk, even"
      else: o.add ' '
      i = e + 1
    else:
      o.add c
      inc i
  let d = decodeEntities(o)
  # normalise whitespace; keep paragraph breaks
  var paras: seq[string]
  for p in d.split("\n\n"):
    var q = p.replace('\t', ' ').replace('\r', ' ').replace(" ", " ").replace("\n", " ")
    while "  " in q: q = q.replace("  ", " ")
    q = q.strip()
    if q.len > 0: paras.add q
  paras.join("\n\n")

proc oneLine*(s: string): string = s.replace("\n\n", " ").replace('\n', ' ').strip()

# ------------------------------------------------------------------ dates
proc monthNum(m: string): int =
  const names = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
  let l = m.toLowerAscii
  for i, n in names:
    if l.startsWith(n): return i + 1
  0

proc tzOffsetSecs(tz: string): int =
  let t = tz.strip()
  if t.len == 0 or t in ["Z", "z", "GMT", "UTC", "UT"]: return 0
  case t
  of "EST": return -5 * 3600
  of "EDT": return -4 * 3600
  of "CST": return -6 * 3600
  of "CDT": return -5 * 3600
  of "PST": return -8 * 3600
  of "PDT": return -7 * 3600
  of "CET": return 3600
  of "CEST": return 7200
  else: discard
  if t[0] in {'+', '-'}:
    let sign = if t[0] == '-': -1 else: 1
    let digits = t[1 .. ^1].replace(":", "")
    if digits.len >= 4 and digits.allCharsInSet(Digits):
      return sign * (parseInt(digits[0 .. 1]) * 3600 + parseInt(digits[2 .. 3]) * 60)
  0

proc parseFeedDate*(raw: string): int64 =
  ## RFC 822 ("Mon, 05 Oct 2026 07:12:00 +0200") and ISO 8601 ("2026-10-05T07:12:00+02:00"). 0 = unknown.
  let s = raw.strip()
  if s.len < 8: return 0
  try:
    var y, mo, d, h, mi, sec, off: int
    if s.len >= 10 and s[4] == '-' and s[7] == '-':
      y = parseInt(s[0 .. 3]); mo = parseInt(s[5 .. 6]); d = parseInt(s[8 .. 9])
      if s.len >= 16 and s[10] in {'T', ' '}:
        h = parseInt(s[11 .. 12]); mi = parseInt(s[14 .. 15])
        var p = 16
        if s.len >= 19 and s[16] == ':':
          sec = parseInt(s[17 .. 18]); p = 19
        if p < s.len and s[p] == '.':
          inc p
          while p < s.len and s[p] in Digits: inc p
        off = tzOffsetSecs(s[p .. ^1])
    else:
      var t = s
      let comma = t.find(',')
      if comma >= 0: t = t[comma + 1 .. ^1].strip()
      let parts = strutils.splitWhitespace(t)
      if parts.len < 4: return 0
      d = parseInt(parts[0]); mo = monthNum(parts[1]); y = parseInt(parts[2])
      if y < 100: y += 2000
      let hms = parts[3].split(':')
      if hms.len >= 2:
        h = parseInt(hms[0]); mi = parseInt(hms[1])
        if hms.len > 2: sec = parseInt(hms[2])
      if parts.len > 4: off = tzOffsetSecs(parts[4])
    if mo < 1 or mo > 12: return 0
    let dt = dateTime(y, Month(mo), d, h, mi, sec, zone = utc())
    return dt.toTime.toUnix - off
  except CatchableError:
    return 0

# ------------------------------------------------------------------ tiny XML scanner
proc findTagStart(s, low, name: string, start: int): int =
  ## Index of '<name' followed by whitespace, '>' or '/'; -1 if none.
  let pat = "<" & name
  var i = start
  while true:
    i = low.find(pat, i)
    if i < 0: return -1
    let n = i + pat.len
    if n >= low.len or low[n] in {' ', '>', '/', '\t', '\n', '\r'}: return i
    i = n

proc elemInner(s, low, name: string, start = 0): tuple[inner: string, openStart, openEnd, closeEnd: int] =
  result = ("", -1, -1, -1)
  let a = findTagStart(s, low, name, start)
  if a < 0: return
  let gt = low.find('>', a)
  if gt < 0: return
  result.openStart = a
  result.openEnd = gt + 1
  if low[gt - 1] == '/':                   # self-closing
    result.closeEnd = gt + 1
    return
  let close = "</" & name & ">"
  let b = low.find(close, gt)
  if b < 0: return
  result.inner = s[gt + 1 ..< b]
  result.closeEnd = b + close.len

proc cdataOrText(inner: string): tuple[text: string, wasCdata: bool] =
  let t = inner.strip()
  if t.startsWith("<![CDATA["):
    let e = t.rfind("]]>")
    return (t[9 ..< (if e < 0: t.len else: e)], true)
  (t, false)

proc getText(blk, low, name: string): string =
  let e = elemInner(blk, low, name)
  if e.openStart < 0: return ""
  let (t, cd) = cdataOrText(e.inner)
  if cd: t else: decodeEntities(t)

proc attrOf(tag, attr: string): string =
  let low = tag.toLowerAscii
  var i = 0
  while true:
    i = low.find(attr & "=", i)
    if i < 0: return ""
    if i == 0 or low[i - 1] in {' ', '\t', '\n', '\r', '"', '\''}: break
    i += attr.len
  let q = i + attr.len + 1
  if q >= tag.len: return ""
  let quote = tag[q]
  if quote in {'"', '\''}:
    let e = tag.find(quote, q + 1)
    if e < 0: return ""
    return decodeEntities(tag[q + 1 ..< e])
  var e = q
  while e < tag.len and tag[e] notin {' ', '>', '/'}: inc e
  tag[q ..< e]

iterator tags(s, low, name: string): string =
  ## Yields the full opening tag text of every <name ...> (attributes included).
  var i = 0
  while true:
    let a = findTagStart(s, low, name, i)
    if a < 0: break
    let gt = low.find('>', a)
    if gt < 0: break
    yield s[a .. gt]
    i = gt + 1

proc looksLikeImage(url, mime: string): bool =
  let u = url.toLowerAscii.split('?')[0]
  mime.startsWith("image") or u.endsWith(".jpg") or u.endsWith(".jpeg") or u.endsWith(".png") or u.endsWith(".gif")

proc resolveUrl*(base, rel: string): string =
  let r = rel.strip()
  if r.len == 0: return ""
  if r.startsWith("http://") or r.startsWith("https://"): return r
  let secure = base.startsWith("https")
  let scheme = if secure: "https:" else: "http:"
  if r.startsWith("//"): return scheme & r
  let (_, host, port, path) = splitUrl(base)
  let origin = scheme & "//" & host & (if (secure and port == 443) or (not secure and port == 80): "" else: ":" & $port)
  if r.startsWith("/"): return origin & r
  let dir = path[0 .. path.rfind('/')]
  origin & dir & r

proc firstImgInHtml(html: string, base: string): string =
  let low = html.toLowerAscii
  for t in tags(html, low, "img"):
    var src = attrOf(t, "src")
    if src.len == 0: src = attrOf(t, "data-src")
    let w = attrOf(t, "width")
    if src.len == 0 or src.startsWith("data:"): continue
    if w.len > 0 and w.allCharsInSet(Digits) and parseInt(w) < 100: continue
    if "pixel" in src or "tracking" in src or "spacer" in src: continue
    return resolveUrl(base, src)

# ------------------------------------------------------------------ feed parsing
proc parseFeed*(xml: string, publisher: string, maxItems = 40): seq[RawItem] =
  let low = xml.toLowerAscii
  let isAtom = findTagStart(xml, low, "entry", 0) >= 0 and findTagStart(xml, low, "item", 0) < 0
  let itemTag = if isAtom: "entry" else: "item"
  var pos = 0
  var rank = 0
  while result.len < maxItems:
    let e = elemInner(xml, low, itemTag, pos)
    if e.openStart < 0 or e.closeEnd < 0: break
    pos = e.closeEnd
    let blk = e.inner
    let bl = blk.toLowerAscii
    var it = RawItem(publisher: publisher, feedRank: rank)
    inc rank
    it.title = htmlToText(getText(blk, bl, "title")).oneLine
    # link: <link>url</link> (RSS) or <link href=... rel=alternate/> (Atom)
    it.link = getText(blk, bl, "link").strip()
    if not it.link.startsWith("http"):
      it.link = ""
      for t in tags(blk, bl, "link"):
        let rel = attrOf(t, "rel")
        if rel.len == 0 or rel == "alternate":
          it.link = attrOf(t, "href")
          break
    if it.link.len == 0: it.link = getText(blk, bl, "guid").strip()
    if not it.link.startsWith("http") or it.title.len == 0: continue
    var contentHtml = getText(blk, bl, "content:encoded")
    if contentHtml.len == 0: contentHtml = getText(blk, bl, "content")
    let descHtml = block:
      let d = getText(blk, bl, "description")
      if d.len > 0: d else: getText(blk, bl, "summary")
    it.teaser = htmlToText(descHtml).oneLine
    if contentHtml.len > 0: it.content = htmlToText(contentHtml)
    it.author = htmlToText(getText(blk, bl, "dc:creator")).oneLine
    if it.author.len == 0:
      let a = elemInner(blk, bl, "author")
      if a.openStart >= 0:
        let nm = getText(a.inner, a.inner.toLowerAscii, "name")
        it.author = htmlToText(if nm.len > 0: nm else: decodeEntities(cdataOrText(a.inner).text)).oneLine
    it.category = htmlToText(getText(blk, bl, "category")).oneLine
    for key in ["pubdate", "published", "updated", "dc:date"]:
      let d = getText(blk, bl, key)
      if d.len > 0:
        it.published = parseFeedDate d
        if it.published > 0: break
    # image: media:content / media:thumbnail / enclosure / first <img>
    for t in tags(blk, bl, "media:content"):
      let u = attrOf(t, "url")
      if u.len > 0 and (attrOf(t, "medium") == "image" or looksLikeImage(u, attrOf(t, "type"))):
        it.imageUrl = u; break
    if it.imageUrl.len == 0:
      for t in tags(blk, bl, "media:thumbnail"):
        it.imageUrl = attrOf(t, "url"); break
    if it.imageUrl.len == 0:
      for t in tags(blk, bl, "enclosure"):
        let u = attrOf(t, "url")
        if looksLikeImage(u, attrOf(t, "type")): it.imageUrl = u; break
    if it.imageUrl.len == 0:
      it.imageUrl = firstImgInHtml(if contentHtml.len > 0: contentHtml else: descHtml, it.link)
    if it.imageUrl.len > 0: it.imageUrl = resolveUrl(it.link, it.imageUrl)
    result.add it
  for i in 0 ..< result.len: result[i].feedSize = result.len

# ------------------------------------------------------------------ article page extraction
proc metaContent(html, low: string, keys: openArray[string]): string =
  for t in tags(html, low, "meta"):
    let prop = (if attrOf(t, "property").len > 0: attrOf(t, "property") else: attrOf(t, "name")).toLowerAscii
    if prop in keys:
      let c = attrOf(t, "content")
      if c.len > 0: return c

proc extractPage*(html, url: string, maxChars = 9000): PageInfo =
  let low = html.toLowerAscii
  result.ogImage = resolveUrl(url, metaContent(html, low, ["og:image", "og:image:url", "twitter:image"]))
  result.ogDesc = htmlToText(metaContent(html, low, ["og:description", "description"])).oneLine
  # region: <article> if present, else <main>, else <body>
  var region = html
  for tag in ["article", "main", "body"]:
    let e = elemInner(html, low, tag)
    if e.openStart >= 0 and e.inner.len > 400:
      region = e.inner
      break
  let rl = region.toLowerAscii
  var paras: seq[string]
  var total = 0
  var pos = 0
  while total < maxChars:
    let e = elemInner(region, rl, "p", pos)
    if e.openStart < 0 or e.closeEnd < 0: break
    pos = e.closeEnd
    let t = htmlToText(e.inner).oneLine
    if t.len < 60: continue
    let tl = t.toLowerAscii
    if "cookie" in tl or "javascript" in tl or "newsletter" in tl or "abonnieren" in tl or
       "all rights reserved" in tl or "datenschutz" in tl: continue
    paras.add t
    total += t.len
  result.text = paras.join("\n\n")
