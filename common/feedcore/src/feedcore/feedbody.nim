## Parses a fetched feed body (RSS or Atom) into headlines: date parsing,
## malformed-XML repair, and newest-first ordering/capping.

import std/[strutils, xmlparser, xmltree, streams, times, sequtils, algorithm]
import ./types
import ./feedparse
import ./htmlsanitize
import ./jsonfeed

const PublishedDateFormats* = [
  "ddd, dd MMM yyyy HH:mm:ss ZZZ",
  "ddd, d MMM yyyy HH:mm:ss ZZZ",   # single-digit day (Spiegel and others)
  "d MMM yyyy HH:mm:ss ZZZ",
  "dd MMM yyyy HH:mm:ss ZZZ",
  "ddd, dd MMM yyyy HH:mm:ss 'GMT'",
  "ddd, d MMM yyyy HH:mm:ss 'GMT'",    # single-digit day with a literal GMT
  "yyyy-MM-dd'T'HH:mm:sszzz",
  "yyyy-MM-dd'T'HH:mm:ss'Z'",
  "yyyy-MM-dd HH:mm:ss",
  "ddd, dd MMM yyyy HH:mm ZZZ",          # no seconds
  "ddd, d MMM yyyy HH:mm ZZZ",
  "yyyy-MM-dd'T'HH:mmzzz",
  "yyyy-MM-dd'T'HH:mm:ss",               # no zone: UTC
  "yyyy-MM-dd",
]

const NamedZones = [("CEST", "+0200"), ("CET", "+0100"), ("EEST", "+0300"), ("EET", "+0200"), ("BST", "+0100"),
                    ("EDT", "-0400"), ("EST", "-0500"), ("CDT", "-0500"), ("CST", "-0600"),
                    ("MDT", "-0600"), ("MST", "-0700"), ("PDT", "-0700"), ("PST", "-0800"),
                    ("UTC", "+0000"), ("UT", "+0000"), ("Z", "+0000")]

proc normalizeDate(s: string): string =
  ## What the strict formats above do not take: a named zone ("CEST") becomes its offset, fractional seconds go.
  result = s
  let space = result.rfind(' ')
  if space > 0:
    let zone = result[space + 1 .. ^1].toUpperAscii()
    for (name, offset) in NamedZones:
      if zone == name and name != "Z":
        result = result[0 ..< space + 1] & offset
        break
  let dot = result.find('.')
  if dot > 0 and result.find('T') in 0 ..< dot:
    var stop = dot + 1
    while stop < result.len and result[stop].isDigit: inc stop
    result = result[0 ..< dot] & result[stop .. ^1]

var lastDateFormat {.threadvar.}: int ## index of the format that matched last: a feed uses one format throughout

const DateFormats = (proc (): seq[TimeFormat] =
  for pattern in PublishedDateFormats: result.add initTimeFormat(pattern))()
  ## PublishedDateFormats parsed once, at compile time, instead of on every parse() call

proc parsePublished*(s: string): Time =
  let trimmed = s.strip()
  if trimmed.len > 0:
    let normalized = normalizeDate(trimmed)
    # what normalizeDate changed (a named zone, fractional seconds) parses only normalized: the string as
    # it is would first fail every format, and each miss raises
    let candidates = if normalized == trimmed: @[trimmed] else: @[normalized, trimmed]
    for candidate in candidates:
      # the last matching format first -- parse() raises on every miss, which is slow per item
      for attempt in -1 ..< PublishedDateFormats.len:
        let index = if attempt < 0: lastDateFormat else: attempt
        if attempt >= 0 and index == lastDateFormat: continue
        try:
          let parsed = candidate.parse(DateFormats[index], utc()).toTime()
          lastDateFormat = index
          return parsed
        except CatchableError:
          discard
  fromUnix(0)

proc withPublishedTime(headlines: seq[FeedItem]): seq[FeedItem] =
  result = headlines
  for headline in result.mitems:
    headline.publishedTime = parsePublished(headline.published)

const
  EditorialMinItems* = 5              # fewer dated items: the order says nothing
  ChronologicalConcordance* = 0.85    # share of item pairs in time order (either direction) from which a feed
                                      # counts as chronological -- updated items out of place do not change that

proc isEditorialOrder*(items: seq[FeedItem]): bool =
  ## True when the document order of a feed clearly is not a time order: over all pairs of dated items,
  ## neither "newer first" nor "older first" holds for at least ChronologicalConcordance of them. A
  ## newest-first feed with a few updated (re-dated) items stays chronological (Tagesschau ~93 %), a
  ## curated section feed is editorial (Guardian environment ~71 %).
  var times: seq[int64]
  for headline in items:
    if headline.publishedTime.toUnix() > 0: times.add(headline.publishedTime.toUnix())
  if times.len < EditorialMinItems: return false
  var newerFirst, olderFirst = 0
  for first in 0 ..< times.len:
    for second in first + 1 ..< times.len:
      if times[first] > times[second]: inc newerFirst
      elif times[first] < times[second]: inc olderFirst
  let ordered = newerFirst + olderFirst
  if ordered == 0: return false
  max(newerFirst, olderFirst).float / ordered.float < ChronologicalConcordance

proc withFeedPositions(headlines: seq[FeedItem]): seq[FeedItem] =
  ## Stamps the 1-based document position on every item of an editorially sorted feed (before the
  ## items are re-sorted by time); a chronological feed keeps 0.
  result = headlines
  if isEditorialOrder(headlines):
    for index, headline in result.mpairs: headline.feedPos = index + 1

proc newestFirst*(headlines: seq[FeedItem], maxItems, maxAgeSecs: int): seq[FeedItem] =
  result = headlines
  result.sort proc(left, right: FeedItem): int =
    cmp(right.publishedTime.toUnix(), left.publishedTime.toUnix())
  if maxAgeSecs > 0:
    let cutoff = getTime() - initDuration(seconds = maxAgeSecs)
    # An item without a (parsable) date cannot be judged old, so it stays.
    result = result.filterIt(it.publishedTime.toUnix() <= 0 or it.publishedTime >= cutoff)
  if maxItems > 0 and result.len > maxItems:
    result.setLen(maxItems)

proc preRepairXml*(body: string): string =
  ## Escapes a bare '&' that isn't part of a recognized entity reference
  ## (amp/lt/gt/quot/apos, or a numeric &#NNN;/&#xHH; reference) to "&amp;"
  ## -- the single most common real-world malformed-feed issue -- via one
  ## left-to-right scan. A genuine entity is copied through unchanged (and
  ## therefore never double-escaped). Also strips a leading UTF-8 BOM as a
  ## defensive second pass (charset.transcodeToUtf8 should already have
  ## handled this, but this keeps preRepairXml safe to call standalone).
  let hasBom = body.len >= 3 and body[0] == '\xEF' and body[1] == '\xBB' and body[2] == '\xBF'
  result = newStringOfCap(body.len)
  var pos = if hasBom: 3 else: 0
  var cdata = body.find("<![CDATA[", pos)
  while pos < body.len:
    # the text up to the next '&' (found by memchr) goes over in one piece, unless a CDATA section starts first
    var amp = body.findChar('&', pos)
    if amp < 0: amp = body.len
    if cdata >= 0 and cdata < amp:
      # CDATA is literal text: a bare '&' in it must stay as it is
      let cdataEnd = body.find("]]>", cdata + 9)
      let stop = if cdataEnd < 0: body.len else: cdataEnd + 3
      result.addRange(body, pos, stop - 1)
      pos = stop
      cdata = body.find("<![CDATA[", pos)
      continue
    result.addRange(body, pos, amp - 1)
    pos = amp
    if pos < body.len:
      let lookaheadEnd = min(pos + 11, body.len)
      var isEntity = false
      let entityStart = pos + 1
      if entityStart < body.len and body[entityStart] == '#':
        var scanPos = entityStart + 1
        if scanPos < body.len and (body[scanPos] == 'x' or body[scanPos] == 'X'):
          inc scanPos
          let hexStart = scanPos
          while scanPos < lookaheadEnd and body[scanPos] in HexDigits:
            inc scanPos
          if scanPos > hexStart and scanPos < body.len and body[scanPos] == ';':
            isEntity = true
        else:
          let decStart = scanPos
          while scanPos < lookaheadEnd and body[scanPos].isDigit():
            inc scanPos
          if scanPos > decStart and scanPos < body.len and body[scanPos] == ';':
            isEntity = true
      elif entityStart < body.len:
        var scanPos = entityStart
        while scanPos < lookaheadEnd and body[scanPos].isAlphaAscii():
          inc scanPos
        if scanPos > entityStart and scanPos < body.len and body[scanPos] == ';' and
           body[entityStart ..< scanPos] in ["amp", "lt", "gt", "quot", "apos"]:
          isEntity = true
      if isEntity:
        result.add('&')
      else:
        result.add("&amp;")
      inc pos

proc notAFeedReason*(body: string): string =
  ## "" if `body` may be a feed; otherwise why it is certainly none: empty, JSON, or an HTML page
  ## (the usual outcome of a dead feed URL -- redirected to the site or an error page). For HTML the
  ## feed the page advertises is named, so the user can fix the subscription.
  var start = 0
  if body.len >= 3 and body.startsWith("\xEF\xBB\xBF"): start = 3
  while start < body.len and body[start] in Whitespace: inc start
  if start >= body.len: return "empty response"
  if body[start] in {'{', '['}: return "not a feed: JSON"
  # Walk the prolog (XML declaration, comments, DOCTYPE) to the first real element: an HTML page
  # is a document whose doctype or root element is "html". Looking only there keeps a feed whose
  # comment or description merely mentions <html> from being rejected.
  var pos = start
  var isHtml = false
  while pos < body.len:
    while pos < body.len and body[pos] in Whitespace: inc pos
    if pos >= body.len or body[pos] != '<': break
    if body.continuesWith("<?", pos):
      let finish = body.find("?>", pos + 2)
      if finish < 0: break
      pos = finish + 2
    elif body.continuesWith("<!--", pos):
      let finish = body.find("-->", pos + 4)
      if finish < 0: break
      pos = finish + 3
    elif body.continuesWithLower("<!doctype", pos):
      var nameAt = pos + 9
      while nameAt < body.len and body[nameAt] in Whitespace: inc nameAt
      if body.continuesWithLower("html", nameAt):
        isHtml = true
        break
      let finish = body.findChar('>', pos)
      if finish < 0: break
      pos = finish + 1
    else:
      isHtml = body.continuesWithLower("<html", pos) and
               (pos + 5 >= body.len or body[pos + 5] in Whitespace + {'>', '/'})
      break
  if not isHtml: return ""
  result = "not a feed: HTML page"
  let advertised = findFeedLink(body)
  if advertised.len > 0: result.add " (advertises feed: " & advertised & ")"

proc feedTtlMinutes*(body: string): int =
  ## The channel's RSS <ttl> (minutes between refreshes), 0 if absent or not a positive number. Only
  ## the head of the document is searched, and only before the first <item>, so no tree is needed.
  let head = body[0 ..< min(body.len, 32 * 1024)]
  let open = head.find("<ttl>")
  if open < 0: return 0
  let firstItem = head.find("<item")
  if firstItem >= 0 and firstItem < open: return 0
  let close = head.find("</ttl>", open)
  if close < 0: return 0
  try: max(parseInt(head[open + 5 ..< close].strip()), 0)
  except ValueError: 0

proc parseFeedBody*(body: string, maxItems, maxAgeSecs: int, keepHtml = false): tuple[items: seq[FeedItem], ok: bool, error: string] =
  var root: XmlNode
  var jsonStart = if body.startsWith("\xEF\xBB\xBF"): 3 else: 0
  while jsonStart < body.len and body[jsonStart] in Whitespace: inc jsonStart
  if jsonStart < body.len and body[jsonStart] == '{':   # JSON Feed
    let json = parseJsonFeedItems(body[jsonStart .. ^1])
    if not json.ok: return (@[], false, json.error)
    let items = json.items.withPublishedTime().withFeedPositions()
    return (newestFirst(items, maxItems, maxAgeSecs), true, "")
  let notFeed = notAFeedReason(body)
  if notFeed.len > 0:
    return (@[], false, notFeed)
  try:
    root = parseXML(newStringStream(preRepairXml(body)))
  except CatchableError as err:
    return (@[], false, "invalid XML: " & err.msg.splitLines()[0])

  let channel = root.child("channel")
  if channel != nil:
    # <description> is required by the RSS spec but left out by many real feeds (OBS, WinFuture,
    # AvaxNews, ...); title and link are what identify a channel.
    if channel.child("title") == nil or channel.child("link") == nil:
      return (@[], false, "malformed RSS: missing title/link")
    try:
      let items = parseRssHeadlines(channel, (if root.tag == "rdf:RDF": root else: nil), keepHtml).withPublishedTime().withFeedPositions()
      return (newestFirst(items, maxItems, maxAgeSecs), true, "")
    except CatchableError as err:
      return (@[], false, "RSS parse error: " & err.msg.splitLines()[0])

  if root.tag == "feed":
    # Atom 0.3 feeds (still around, e.g. Movable Type) say <modified> where Atom 1.0 says <updated>
    if root.child("title") == nil or
       (root.child("id") == nil and root.child("updated") == nil and root.child("modified") == nil):
      return (@[], false, "malformed Atom: missing title or id/updated")
    try:
      let items = parseAtomHeadlines(root, keepHtml).withPublishedTime().withFeedPositions()
      return (newestFirst(items, maxItems, maxAgeSecs), true, "")
    except CatchableError as err:
      return (@[], false, "Atom parse error: " & err.msg.splitLines()[0])

  return (@[], false, "unrecognized feed format (root: <" & root.tag & ">)")
