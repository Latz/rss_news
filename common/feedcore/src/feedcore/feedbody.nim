## Parses a fetched feed body (RSS or Atom) into headlines: date parsing,
## malformed-XML repair, and newest-first ordering/capping.

import std/[strutils, xmlparser, xmltree, streams, times, sequtils, algorithm]
import ./types
import ./fastxml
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

proc isEntityAt(body: string, amp: int): bool =
  ## True when body[amp] ('&') starts amp/lt/gt/quot/apos or a numeric reference with its ';'
  ## (looking at most 11 bytes ahead), without allocating.
  let lookaheadEnd = min(amp + 11, body.len)
  let entityStart = amp + 1
  if entityStart >= body.len: return false
  var scanPos = entityStart
  if body[entityStart] == '#':
    inc scanPos
    if scanPos < body.len and (body[scanPos] == 'x' or body[scanPos] == 'X'):
      inc scanPos
      let hexStart = scanPos
      while scanPos < lookaheadEnd and body[scanPos] in HexDigits: inc scanPos
      return scanPos > hexStart and scanPos < body.len and body[scanPos] == ';'
    let decStart = scanPos
    while scanPos < lookaheadEnd and body[scanPos] in {'0' .. '9'}: inc scanPos
    return scanPos > decStart and scanPos < body.len and body[scanPos] == ';'
  while scanPos < lookaheadEnd and body[scanPos].isAlphaAscii(): inc scanPos
  if scanPos == entityStart or scanPos >= body.len or body[scanPos] != ';': return false
  template named(word: string): bool =
    scanPos - entityStart == word.len and body.continuesWith(word, entityStart)
  named("amp") or named("lt") or named("gt") or named("quot") or named("apos")

proc findCdataStart(body: string, start: int): int =
  var k = start
  while true:
    k = body.findChar('<', k)
    if k < 0 or body.continuesWith("![CDATA[", k + 1): return k
    inc k

proc repairScan(body: string, start: int, dest: var string, dry: bool): bool =
  ## One left-to-right scan for a bare '&'. Returns true when there is one; unless `dry`, the
  ## repaired text from `start` on is appended to `dest`. Text between two changes goes over in
  ## one piece, genuine entities are left in place.
  var pos = start
  var mark = start       # body[mark ..] has not been copied yet
  # CDATA is literal text: a bare '&' in it must stay as it is. Only a bare '&' needs to know
  # whether it sits in CDATA, so the sections are looked for lazily, never ahead of the scan.
  var cdataFrom = start  # no CDATA section start is missed from here on
  var cdataNext = -2     # first CDATA start at or after cdataFrom, -2 not looked up yet
  while pos < body.len:
    let amp = body.findChar('&', pos)
    if amp < 0: break
    if isEntityAt(body, amp):
      pos = amp + 1
      continue
    var stop = -1        # end of the CDATA section holding amp, if there is one
    while true:
      if cdataNext == -2: cdataNext = findCdataStart(body, cdataFrom)
      if cdataNext < 0 or cdataNext > amp: break
      let cdataEnd = body.find("]]>", cdataNext + 9)
      let sectionEnd = if cdataEnd < 0: body.len else: cdataEnd + 3
      cdataFrom = sectionEnd
      cdataNext = -2
      if amp < sectionEnd:
        stop = sectionEnd
        break
    if stop >= 0:
      pos = stop
      continue
    result = true
    if dry: return
    dest.addRange(body, mark, amp - 1)
    dest.add("&amp;")
    mark = amp + 1
    pos = amp + 1
  if result and not dry: dest.addRange(body, mark, body.len - 1)

proc hasBom(body: string): bool =
  body.len >= 3 and body[0] == '\xEF' and body[1] == '\xBB' and body[2] == '\xBF'

proc xmlNeedsRepair*(body: string): bool =
  ## Whether preRepairXml would change `body`; when not, the caller can parse `body` itself and
  ## save the copy.
  var none = ""
  hasBom(body) or repairScan(body, 0, none, dry = true)

proc preRepairXml*(body: string): string =
  ## Escapes a bare '&' that isn't part of a recognized entity reference
  ## (amp/lt/gt/quot/apos, or a numeric &#NNN;/&#xHH; reference) to "&amp;"
  ## -- the single most common real-world malformed-feed issue -- via one
  ## left-to-right scan. A genuine entity is copied through unchanged (and
  ## therefore never double-escaped). Also strips a leading UTF-8 BOM as a
  ## defensive second pass (charset.transcodeToUtf8 should already have
  ## handled this, but this keeps preRepairXml safe to call standalone).
  let start = if hasBom(body): 3 else: 0
  result = newStringOfCap(body.len)
  if not repairScan(body, start, result, dry = false):
    result.addRange(body, start, body.len - 1)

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

const MaxXmlDepth = 400   # same bound as fastxml; the stdlib parser recurses per level and a stack overflow kills the process

proc xmlTooDeep(xml: string): bool =
  ## Cheap scan of the element nesting (comments/CDATA are not skipped, which only over-counts).
  var depth = 0
  var i = 0
  while i < xml.len:
    if xml[i] == '<' and i + 1 < xml.len:
      let c = xml[i + 1]
      if c == '/': dec depth
      elif c in {'a'..'z', 'A'..'Z', '_', ':'}:
        inc depth
        if depth > MaxXmlDepth: return true
        let e = xml.find('>', i)
        if e < 0: return false
        if xml[e - 1] == '/': dec depth
        i = e
    inc i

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
    let repaired = if xmlNeedsRepair(body): preRepairXml(body) else: ""
    template xml: string = (if repaired.len > 0: repaired else: body)
    when not defined(stdxml):
      root = parseXmlFast(xml)   # nil: not plain well-formed XML, the stdlib parser decides (and words the error)
    if root == nil:
      if xmlTooDeep(xml): return (@[], false, "invalid XML: nested too deeply")
      root = parseXML(newStringStream(xml))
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
