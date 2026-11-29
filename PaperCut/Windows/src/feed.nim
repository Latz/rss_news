## Feeds through feedcore (fetch + parse), WinHTTP GET for article pages and pictures, HTML-to-text and light readability extraction.
## Pure functions only (no globals): safe to run on the worker thread.
import std/[strutils, times, unicode, tables]
import winim/lean
import winim/inc/winhttp
import feedcore/http
from feedcore/parser import nil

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
  var address = url
  result.secure = address.startsWith("https://")
  if result.secure: address = address[8 .. ^1]
  elif address.startsWith("http://"): address = address[7 .. ^1]
  var slash = address.find('/')
  let hostport = if slash < 0: address else: address[0 ..< slash]
  result.path = if slash < 0: "/" else: address[slash .. ^1]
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
  var size: DWORD = 4
  discard WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER, nil, addr code, addr size, nil)
  result.status = int code
  var counts = newSeq[uint16](256)
  var ctSz = DWORD(counts.len * 2)
  if WinHttpQueryHeaders(req, 1, nil, addr counts[0], addr ctSz, nil) != 0:     # 1 = CONTENT_TYPE
    result.contentType = $cast[WideCString](addr counts[0])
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
proc decodeEntities*(text: string): string =
  if '&' notin text: return text
  result = newStringOfCap(text.len)
  var i = 0
  while i < text.len:
    if text[i] == '&':
      let semi = text.find(';', i + 1)
      if semi > i and semi - i <= 10:
        let name = text[i + 1 ..< semi]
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
            var codepoint = 0
            try:
              if name[1] in {'x', 'X'}: codepoint = parseHexInt(name[2 .. ^1]) else: codepoint = parseInt(name[1 .. ^1])
              if codepoint > 0 and codepoint < 0x110000: rep = Rune(codepoint).toUTF8
            except ValueError: discard
        if rep.len > 0 or name in ["shy"]:
          result.add rep
          i = semi + 1
          continue
    result.add text[i]
    inc i

proc stripBlocks(text: string, tag: string): string =
  ## Removes <tag ...>...</tag> blocks (script, style, ...), case-insensitively.
  result = newStringOfCap(text.len)
  let low = text.toLowerAscii
  let open = "<" & tag
  let close = "</" & tag & ">"
  var i = 0
  while i < text.len:
    let tagStart = low.find(open, i)
    if tagStart < 0 or (tagStart + open.len < low.len and low[tagStart + open.len] notin {' ', '>', '\t', '\n', '\r', '/'}):
      if tagStart >= 0:
        result.add text[i ..< tagStart + open.len]
        i = tagStart + open.len
        continue
      result.add text[i .. ^1]
      break
    result.add text[i ..< tagStart]
    let closeAt = low.find(close, tagStart)
    if closeAt < 0: break
    i = closeAt + close.len

proc htmlToText*(html: string): string =
  var h = html
  for tag in ["script", "style", "noscript", "figure", "iframe", "svg", "form", "nav", "aside", "footer"]:
    h = stripBlocks(h, tag)
  var output = newStringOfCap(h.len)
  var i = 0
  while i < h.len:
    let character = h[i]
    if character == '<':
      if h.continuesWith("<!--", i):
        let endPos = h.find("-->", i)
        i = if endPos < 0: h.len else: endPos + 3
        continue
      let endPos = h.find('>', i)
      if endPos < 0: break
      var name = h[i + 1 ..< endPos].strip(chars = {'/', ' ', '\n', '\t', '\r'}).toLowerAscii
      let space = name.find({' ', '\n', '\t', '\r', '/'})
      if space > 0: name = name[0 ..< space]
      case name
      of "p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "tr", "section", "article", "ul", "ol":
        output.add "\n\n"
      of "br": output.add '\n'
      of "a", "span", "b", "i", "em", "strong", "u", "sup", "sub", "small", "abbr", "cite", "code", "mark",
         "font", "time", "q", "s", "big", "wbr", "bdi":
        discard                                   # inline markup: "<a>disk</a>, even" must stay "disk, even"
      else: output.add ' '
      i = endPos + 1
    else:
      output.add character
      inc i
  let decoded = decodeEntities(output)
  # normalise whitespace; keep paragraph breaks
  var paras: seq[string]
  for paragraph in decoded.split("\n\n"):
    var cleaned = paragraph.replace('\t', ' ').replace('\r', ' ').replace(" ", " ").replace("\n", " ")
    while "  " in cleaned: cleaned = cleaned.replace("  ", " ")
    cleaned = cleaned.strip()
    if cleaned.len > 0: paras.add cleaned
  paras.join("\n\n")

proc oneLine*(text: string): string = text.replace("\n\n", " ").replace('\n', ' ').strip()

proc findTagStart(text, low, name: string, start: int): int =
  ## Index of '<name' followed by whitespace, '>' or '/'; -1 if none.
  discard text
  let pat = "<" & name
  var i = start
  while true:
    i = low.find(pat, i)
    if i < 0: return -1
    let n = i + pat.len
    if n >= low.len or low[n] in {' ', '>', '/', '\t', '\n', '\r'}: return i
    i = n

proc elemInner(text, low, name: string, start = 0): tuple[inner: string, openStart, openEnd, closeEnd: int] =
  result = ("", -1, -1, -1)
  let tagStart = findTagStart(text, low, name, start)
  if tagStart < 0: return
  let closeBracket = low.find('>', tagStart)
  if closeBracket < 0: return
  result.openStart = tagStart
  result.openEnd = closeBracket + 1
  if low[closeBracket - 1] == '/':                   # self-closing
    result.closeEnd = closeBracket + 1
    return
  let close = "</" & name & ">"
  let closeAt = low.find(close, closeBracket)
  if closeAt < 0: return
  result.inner = text[closeBracket + 1 ..< closeAt]
  result.closeEnd = closeAt + close.len

proc attrOf(tag, attr: string): string =
  let low = tag.toLowerAscii
  var i = 0
  while true:
    i = low.find(attr & "=", i)
    if i < 0: return ""
    if i == 0 or low[i - 1] in {' ', '\t', '\n', '\r', '"', '\''}: break
    i += attr.len
  let valueStart = i + attr.len + 1
  if valueStart >= tag.len: return ""
  let quote = tag[valueStart]
  if quote in {'"', '\''}:
    let endPos = tag.find(quote, valueStart + 1)
    if endPos < 0: return ""
    return decodeEntities(tag[valueStart + 1 ..< endPos])
  var endPos = valueStart
  while endPos < tag.len and tag[endPos] notin {' ', '>', '/'}: inc endPos
  tag[valueStart ..< endPos]

iterator tags(text, low, name: string): string =
  ## Yields the full opening tag text of every <name ...> (attributes included).
  var i = 0
  while true:
    let tagStart = findTagStart(text, low, name, i)
    if tagStart < 0: break
    let closeBracket = low.find('>', tagStart)
    if closeBracket < 0: break
    yield text[tagStart .. closeBracket]
    i = closeBracket + 1

proc resolveUrl*(base, rel: string): string =
  let relValue = rel.strip()
  if relValue.len == 0: return ""
  if relValue.startsWith("http://") or relValue.startsWith("https://"): return relValue
  let secure = base.startsWith("https")
  let scheme = if secure: "https:" else: "http:"
  if relValue.startsWith("//"): return scheme & relValue
  let (_, host, port, path) = splitUrl(base)
  let origin = scheme & "//" & host & (if (secure and port == 443) or (not secure and port == 80): "" else: ":" & $port)
  if relValue.startsWith("/"): return origin & relValue
  let dir = path[0 .. path.rfind('/')]
  origin & dir & relValue

# ------------------------------------------------------------------ feed parsing (feedcore)
proc parseFeed*(xml: string, publisher: string, maxItems = 40, contentType = ""): seq[RawItem] =
  ## feedcore parses (charset, XML repair, RSS/Atom/JSON Feed); items without an http(s) link or title are dropped.
  let parsed = parser.parseFeed(xml, contentType, keepHtml = true)
  if not parsed.ok: return
  for feedItem in parsed.items:
    if result.len >= maxItems: break
    var item = RawItem(publisher: publisher)
    item.title = feedItem.title.oneLine
    item.link = feedItem.link.strip
    if not item.link.startsWith("http") or item.title.len == 0: continue
    item.teaser = feedItem.summary.oneLine
    if feedItem.body.len > 0: item.content = htmlToText(feedItem.html)   # body is only set for a full-content element (content:encoded / Atom content)
    item.author = feedItem.author.oneLine
    if feedItem.categories.len > 0: item.category = feedItem.categories[0].oneLine
    item.published = max(0'i64, feedItem.publishedTime.toUnix)
    if feedItem.imageUrl.len > 0: item.imageUrl = resolveUrl(item.link, feedItem.imageUrl)
    item.feedRank = if feedItem.feedPos > 0: feedItem.feedPos - 1 else: result.len   # editorial position, else newest first
    result.add item
  for i in 0 ..< result.len: result[i].feedSize = result.len

var feedSession {.threadvar.}: HttpSession

proc fetchFeed*(url, publisher: string, maxItems = 40): tuple[status: int, items: seq[RawItem], err: string] =
  ## Downloads (feedcore transport) and parses one feed. status 0 = network failure.
  try:
    if feedSession == nil: feedSession = openSession(UserAgent)
    let response = httpGet(feedSession, url, 12000)
    result.status = response.statusCode
    if response.statusCode == 200 and response.body.len > 0:
      result.items = parseFeed(response.body, publisher, maxItems, response.headers.getOrDefault("content-type"))
  except CatchableError as e:
    result.err = e.msg.splitLines()[0]

# ------------------------------------------------------------------ article page extraction
proc metaContent(html, low: string, keys: openArray[string]): string =
  for tag in tags(html, low, "meta"):
    let prop = (if attrOf(tag, "property").len > 0: attrOf(tag, "property") else: attrOf(tag, "name")).toLowerAscii
    if prop in keys:
      let content = attrOf(tag, "content")
      if content.len > 0: return content

proc extractPage*(html, url: string, maxChars = 9000): PageInfo =
  let low = html.toLowerAscii
  result.ogImage = resolveUrl(url, metaContent(html, low, ["og:image", "og:image:url", "twitter:image"]))
  result.ogDesc = htmlToText(metaContent(html, low, ["og:description", "description"])).oneLine
  # region: <article> if present, else <main>, else <body>
  var region = html
  for tag in ["article", "main", "body"]:
    let endPos = elemInner(html, low, tag)
    if endPos.openStart >= 0 and endPos.inner.len > 400:
      region = endPos.inner
      break
  let lowerRegion = region.toLowerAscii
  var paras: seq[string]
  var total = 0
  var pos = 0
  while total < maxChars:
    let endPos = elemInner(region, lowerRegion, "p", pos)
    if endPos.openStart < 0 or endPos.closeEnd < 0: break
    pos = endPos.closeEnd
    let title = htmlToText(endPos.inner).oneLine
    if title.len < 60: continue
    let lowerTag = title.toLowerAscii
    if "cookie" in lowerTag or "javascript" in lowerTag or "newsletter" in lowerTag or "abonnieren" in lowerTag or
       "all rights reserved" in lowerTag or "datenschutz" in lowerTag: continue
    paras.add title
    total += title.len
  result.text = paras.join("\n\n")
