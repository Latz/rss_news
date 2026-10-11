## RSS 2.0 / RSS 1.0 (RDF) / Atom parsing -> ParsedFeed, plus HTML -> Markdown.
import std/[strutils, times]
import xml, ../model/types

type
  ParsedItem* = object
    guid*, title*, link*, author*, content*, teaser*, category*: string
    published*: int64
    itemType*: FeedItemType

  ParsedFeed* = object
    title*, kind*: string
    items*: seq[ParsedItem]

# ------------------------------------------------------------------ dates ---

const months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

proc zoneOffset(z: string): int =
  ## seconds east of UTC
  case z.toUpperAscii
  of "", "Z", "GMT", "UT", "UTC": 0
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
    if s.len >= 5 and s[0] in {'+', '-'}:
      let sign = if s[0] == '-': -1 else: 1
      s.removePrefix({'+', '-'})
      s = s.replace(":", "")
      try: return sign * (parseInt(s[0 ..< 2]) * 3600 + parseInt(s[2 ..< 4]) * 60)
      except ValueError: discard
    0

proc mkUnix(y, mo, d, h, mi, s, off: int): int64 =
  try:
    dateTime(y, Month(mo), MonthdayRange(d), HourRange(h), MinuteRange(mi), SecondRange(s), zone = utc()).toTime.toUnix - off
  except CatchableError, RangeDefect: 0

proc parseRfc822(s: string): int64 =
  # "Tue, 10 Jun 2003 04:00:00 +0200" (day name and seconds optional)
  var t = s.strip.replace(",", " ").splitWhitespace
  if t.len > 0 and t[0].len >= 3 and t[0][0].isAlphaAscii and t[0].toLowerAscii[0 ..< 3] notin months: t.delete(0)
  if t.len < 4: return 0
  try:
    let d = parseInt(t[0])
    let mo = months.find(t[1].toLowerAscii[0 ..< min(3, t[1].len)]) + 1
    var y = parseInt(t[2])
    if y < 100: y += (if y < 70: 2000 else: 1900)
    let hms = t[3].split(':')
    let h = parseInt(hms[0])
    let mi = if hms.len > 1: parseInt(hms[1]) else: 0
    let sec = if hms.len > 2: parseInt(hms[2]) else: 0
    if mo == 0: return 0
    mkUnix(y, mo, d, h, mi, sec, zoneOffset(if t.len > 4: t[4] else: ""))
  except ValueError: 0

proc parseRfc3339(s: string): int64 =
  let t = s.strip
  if t.len < 10: return 0
  try:
    let y = parseInt(t[0 ..< 4])
    let mo = parseInt(t[5 ..< 7])
    let d = parseInt(t[8 ..< 10])
    var h, mi, sec = 0
    var zone = ""
    if t.len >= 16:
      h = parseInt(t[11 ..< 13]); mi = parseInt(t[14 ..< 16])
      var p = 16
      if t.len >= 19 and t[16] == ':':
        sec = parseInt(t[17 ..< 19]); p = 19
      if p < t.len and t[p] == '.':
        inc p
        while p < t.len and t[p].isDigit: inc p
      zone = t[p .. ^1]
    mkUnix(y, mo, d, h, mi, sec, zoneOffset(zone))
  except ValueError: 0

proc parseDate*(s: string): int64 =
  let t = s.strip
  if t.len == 0: return 0
  if t.len >= 10 and t[4] == '-' and t[7] == '-': parseRfc3339(t) else: parseRfc822(t)

# ---------------------------------------------------------- html -> markdown ---

proc rawAttr(tag, name: string): string =
  let low = tag.toLowerAscii
  var p = low.find(name & "=")
  if p < 0: return ""
  p += name.len + 1
  if p >= tag.len: return ""
  let q = tag[p]
  if q in {'"', '\''}:
    let e = tag.find(q, p + 1)
    return decodeEntities(tag[p + 1 ..< (if e < 0: tag.len else: e)])
  var e = p
  while e < tag.len and tag[e] notin {' ', '>', '/'}: inc e
  decodeEntities(tag[p ..< e])

proc htmlToMarkdown*(html: string): string =
  var o = newStringOfCap(html.len)
  var inPre = false
  var skipUntil = ""
  var hrefs: seq[string]
  var i = 0
  let n = html.len
  proc nl(o: var string, k: int) =
    var have = 0
    var j = o.len - 1
    while j >= 0 and o[j] == '\n' and have < k: inc have; dec j
    for _ in have ..< k: o.add '\n'
  while i < n:
    if html[i] != '<':
      let j = html.find('<', i)
      let e = if j < 0: n else: j
      if skipUntil.len == 0:
        var txt = decodeEntities(html[i ..< e])
        if inPre: o.add txt
        else:
          txt = txt.replace('\n', ' ').replace('\t', ' ').replace('\r', ' ')
          while "  " in txt: txt = txt.replace("  ", " ")
          if o.len == 0 or o[^1] == '\n': txt = txt.strip(trailing = false)
          o.add txt
      i = e
      continue
    let e = html.find('>', i)
    if e < 0: break
    var tag = html[i + 1 ..< e]
    i = e + 1
    if tag.startsWith("!--"):
      let c = html.find("-->", i - tag.len - 2)
      i = if c < 0: n else: c + 3
      continue
    let closing = tag.startsWith("/")
    if closing: tag = tag[1 .. ^1]
    var name = ""
    for ch in tag:
      if ch in {' ', '\t', '\r', '\L', '/'}: break
      name.add ch.toLowerAscii
    if skipUntil.len > 0:
      if closing and name == skipUntil: skipUntil = ""
      continue
    case name
    of "script", "style":
      if not closing: skipUntil = name
    of "pre":
      if closing: (inPre = false; o.nl(1); o.add "```"; o.nl(2))
      else: (o.nl(2); o.add "```"; o.add '\n'; inPre = true)
    of "code":
      if not inPre: o.add '`'
    of "h1", "h2", "h3", "h4", "h5", "h6":
      o.nl(2)
      if not closing: o.add repeat('#', ord(name[1]) - ord('0')) & " "
    of "p", "div", "section", "article", "table", "tr", "ul", "ol", "figure", "header", "footer":
      o.nl(2)
    of "br":
      o.add '\n'
    of "li":
      if not closing: (o.nl(1); o.add "- ")
    of "blockquote":
      if not closing: (o.nl(2); o.add "> ") else: o.nl(2)
    of "strong", "b":
      o.add "**"
    of "em", "i":
      o.add "*"
    of "a":
      if closing:
        if hrefs.len > 0:
          let h = hrefs.pop
          if h.len > 0: o.add "](" & h & ")"
      else:
        let h = rawAttr(tag, "href")
        hrefs.add h
        if h.len > 0: o.add "["
    of "img":
      let alt = rawAttr(tag, "alt")
      o.add "[img" & (if alt.len > 0: ": " & alt else: "") & "]"
    else: discard
  # collapse 3+ newlines, trim
  var res = o.strip
  while "\n\n\n" in res: res = res.replace("\n\n\n", "\n\n")
  res

# ----------------------------------------------------------------- parsing ---

proc detectType*(title, link: string): FeedItemType =
  let t = title.toLowerAscii
  if "cve-" in t: return fitCVE
  if "/releases" in link or t.startsWith("release") or " release" in t or
     (t.len > 1 and t[0] == 'v' and t[1].isDigit): return fitReleaseNote
  fitArticle

proc teaserOf*(md: string): string =
  for line in md.splitLines:
    let l = line.strip
    if l.len > 0 and not l.startsWith("#") and not l.startsWith("```"):
      return l[0 ..< min(l.len, 200)]

proc collect(n: Node, name: string, acc: var seq[Node], depth = 0) =
  if depth > 4: return
  for k in n.kids:
    if k.name == name: acc.add k
    else: collect(k, name, acc, depth + 1)

proc bodyOf(raw: string, isHtml: bool): string =
  if raw.strip.len == 0: return ""
  if isHtml or '<' in raw: htmlToMarkdown(raw) else: raw.strip

proc parseFeed*(body: string): ParsedFeed =
  let root = parseXml(body)
  var items: seq[Node]
  var kind = "rss"
  collect(root, "item", items)
  if items.len == 0:
    collect(root, "entry", items)
    kind = "atom"
  result.kind = kind
  let ch = block:
    var c: seq[Node]
    collect(root, "channel", c)
    if c.len == 0: collect(root, "feed", c)
    if c.len > 0: c[0] else: nil
  if ch != nil: result.title = ch.childText("title")
  for it in items:
    var p: ParsedItem
    p.title = decodeEntities(it.childText("title")).replace('\n', ' ')
    if kind == "rss":
      p.link = it.childText("link")
      p.guid = it.childText("guid", "link", "title")
      p.author = it.childText("dc:creator", "author", "itunes:author")
      p.published = parseDate(it.childText("pubDate", "dc:date", "published"))
      let enc = it.childText("content:encoded")
      p.content = bodyOf(if enc.len > 0: enc else: it.childText("description"), true)
      p.category = it.childText("category")
    else:
      for l in it.children("link"):
        let rel = l.attr("rel")
        if p.link.len == 0 and (rel == "" or rel == "alternate"): p.link = l.attr("href")
      if p.link.len == 0: p.link = it.childText("link")
      p.guid = it.childText("id")
      if p.guid.len == 0: p.guid = if p.link.len > 0: p.link else: p.title
      let a = it.child("author")
      if a != nil: p.author = a.childText("name")
      p.published = parseDate(it.childText("published", "updated"))
      let c = it.child("content")
      let raw = if c != nil and c.text.strip.len > 0: c.text else: it.childText("summary")
      p.content = bodyOf(raw, true)
      let cat = it.child("category")
      if cat != nil: p.category = cat.attr("term")
    if p.title.len == 0: p.title = p.link
    if p.guid.len == 0: p.guid = p.link & p.title
    p.teaser = teaserOf(p.content)
    p.itemType = detectType(p.title, p.link)
    result.items.add p
