## Feed-Abruf und -Parsing (RSS 2.0 und Atom) mit `httpclient` und `xmlparser`.
##
## Gewaehlt wurde die Stdlib (`parsexml`/`xmltree`): keine Zusatzabhaengigkeit,
## und das Parsen laeuft lenient (Fehler im XML werden gesammelt, nicht geworfen),
## da echte Feeds oft kleine Syntaxfehler enthalten.
import std/[httpclient, parsexml, streams, strutils, times, xmltree, xmlparser]

type
  FeedError* = object of CatchableError

  FeedItem* = object
    guid*, title*, link*, summary*: string
    published*: int64            ## Unix-Zeit, 0 = unbekannt

  ParsedFeed* = object
    title*: string
    items*: seq[FeedItem]

const
  UserAgent = "MyzelReader/0.1"
  MonthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep",
    "oct", "nov", "dec"]

proc stripHtml*(s: string): string =
  ## Entfernt Tags, dekodiert haeufige Entities und normalisiert Leerraum.
  var buf = newStringOfCap(s.len)
  var inTag = false
  for c in s:
    if c == '<': inTag = true; buf.add ' '
    elif c == '>': inTag = false
    elif not inTag: buf.add c
  buf = buf.multiReplace(("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"),
    ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"))
  result = buf.splitWhitespace().join(" ")

proc zoneOffsetSeconds(z: string): int =
  ## Offset einer RFC-822/ISO-Zeitzone in Sekunden (0 bei Unbekanntem).
  if z.len >= 5 and z[0] in {'+', '-'}:
    let digits = z[1 .. ^1].replace(":", "")
    if digits.len >= 4 and digits[0 .. 3].allCharsInSet(Digits):
      result = parseInt(digits[0 .. 1]) * 3600 + parseInt(digits[2 .. 3]) * 60
      if z[0] == '-': result = -result
  else:
    case z.toUpperAscii
    of "EST": result = -5 * 3600
    of "EDT": result = -4 * 3600
    of "CST": result = -6 * 3600
    of "CDT": result = -5 * 3600
    of "PST": result = -8 * 3600
    of "PDT": result = -7 * 3600
    else: discard

proc toUnix(year, month, day, h, m, s, offset: int): int64 =
  dateTime(year, Month(month), MonthdayRange(day), HourRange(h), MinuteRange(m),
    SecondRange(s), zone = utc()).toTime.toUnix - offset

proc parseRfc822*(s: string): int64 =
  ## Parst "Mon, 02 Jan 2006 15:04:05 +0100"/"GMT"; liefert 0 bei Fehlern.
  var parts = s.splitWhitespace()
  if parts.len > 0 and parts[0].endsWith(","): parts.delete(0)
  if parts.len < 4: return 0
  try:
    let day = parseInt(parts[0])
    let mon = MonthNames.find(parts[1].toLowerAscii[0 .. min(2, parts[1].high)])
    if mon < 0: return 0
    var year = parseInt(parts[2])
    if year < 50: year += 2000
    elif year < 100: year += 1900
    let t = parts[3].split(':')
    let off = if parts.len > 4: zoneOffsetSeconds(parts[4]) else: 0
    result = toUnix(year, mon + 1, day, parseInt(t[0]), parseInt(t[1]),
      (if t.len > 2: parseInt(t[2]) else: 0), off)
  except CatchableError:
    result = 0

proc parseIso8601*(s: string): int64 =
  ## Parst "2006-01-02T15:04:05(.123)(Z|+01:00)"; liefert 0 bei Fehlern.
  let str = s.strip()
  if str.len < 10: return 0
  try:
    let year = parseInt(str[0 .. 3])
    let month = parseInt(str[5 .. 6])
    let day = parseInt(str[8 .. 9])
    var h, m, sec, off = 0
    if str.len >= 16 and str[10] in {'T', ' '}:
      h = parseInt(str[11 .. 12])
      m = parseInt(str[14 .. 15])
      var pos = 16
      if str.len >= 19 and str[16] == ':':
        sec = parseInt(str[17 .. 18])
        pos = 19
      if pos < str.len and str[pos] == '.':
        inc pos
        while pos < str.len and str[pos] in Digits: inc pos
      if pos < str.len and str[pos] != 'Z':
        off = zoneOffsetSeconds(str[pos .. ^1])
    result = toUnix(year, month, day, h, m, sec, off)
  except CatchableError:
    result = 0

proc nodeText(n: XmlNode): string =
  ## Text inkl. CDATA (`innerText` ueberspringt CDATA-Abschnitte).
  for c in n:
    case c.kind
    of xnText, xnCData, xnEntity: result.add c.text
    of xnElement: result.add nodeText(c)
    else: discard

proc childText(n: XmlNode, tag: string): string =
  let c = n.child(tag)
  if c.isNil: "" else: nodeText(c).strip()

proc firstText(n: XmlNode, tags: openArray[string]): string =
  for t in tags:
    result = childText(n, t)
    if result.len > 0: return

proc atomLink(entry: XmlNode): string =
  for l in entry.findAll("link"):
    let rel = l.attr("rel")
    if rel == "" or rel == "alternate":
      return l.attr("href")

proc parseFeed*(xml: string): ParsedFeed =
  ## Parst RSS 2.0 oder Atom; wirft `FeedError` bei unbekanntem Format.
  var errors: seq[string]
  var root: XmlNode
  try:
    root = parseXml(newStringStream(xml), "feed", errors,
      {allowUnquotedAttribs, allowEmptyAttribs})
  except CatchableError as e:
    raise newException(FeedError, "XML nicht lesbar: " & e.msg)
  if root.isNil:
    raise newException(FeedError, "Leeres XML")
  case root.tag
  of "rss", "rdf:RDF":
    let channel = if root.tag == "rss": root.child("channel") else: root
    if channel.isNil: raise newException(FeedError, "RSS ohne <channel>")
    result.title = childText(channel, "title")
    for it in channel.findAll("item"):
      var item = FeedItem(
        title: stripHtml(childText(it, "title")),
        link: childText(it, "link"),
        guid: childText(it, "guid"),
        summary: stripHtml(firstText(it, ["description", "content:encoded"])))
      item.published = parseRfc822(firstText(it, ["pubDate", "dc:date"]))
      if item.published == 0:
        item.published = parseIso8601(childText(it, "dc:date"))
      if item.guid.len == 0: item.guid = item.link
      if item.guid.len == 0: item.guid = item.title
      if item.title.len > 0: result.items.add item
  of "feed":
    result.title = childText(root, "title")
    for e in root.findAll("entry"):
      var item = FeedItem(
        title: stripHtml(childText(e, "title")),
        link: atomLink(e),
        guid: childText(e, "id"),
        summary: stripHtml(firstText(e, ["summary", "content"])))
      item.published = parseIso8601(firstText(e, ["published", "updated"]))
      if item.guid.len == 0: item.guid = item.link
      if item.guid.len == 0: item.guid = item.title
      if item.title.len > 0: result.items.add item
  else:
    raise newException(FeedError, "Unbekanntes Feed-Format: <" & root.tag & ">")

proc fetchUrl*(url: string, timeoutMs = 15_000): string =
  ## Laedt `url` mit Timeout; wirft `FeedError` bei Netz- oder HTTP-Fehlern.
  let client = newHttpClient(userAgent = UserAgent, timeout = timeoutMs,
    maxRedirects = 5)
  defer: client.close()
  try:
    result = client.getContent(url)
  except CatchableError as e:
    raise newException(FeedError, e.msg)
