## Parses a fetched feed body (RSS or Atom) into headlines: date parsing,
## malformed-XML repair, and newest-first ordering/capping.

import std/[strutils, xmlparser, xmltree, streams, times, sequtils, algorithm]
import ./types
import ./identity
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

proc normalizeDate(dateText: string): string =
  ## What the strict formats above do not take: a named zone ("CEST") becomes its offset, fractional seconds go.
  result = dateText
  let lastSpacePos = result.rfind(' ')
  if lastSpacePos > 0:
    let zoneName = result[lastSpacePos + 1 .. ^1].toUpperAscii()
    for (name, offset) in NamedZones:
      if zoneName == name and name != "Z":
        result = result[0 ..< lastSpacePos + 1] & offset
        break
  let fractionDotPos = result.find('.')
  if fractionDotPos > 0 and result.find('T') in 0 ..< fractionDotPos:
    var fractionEnd = fractionDotPos + 1
    while fractionEnd < result.len and result[fractionEnd].isDigit: inc fractionEnd
    result = result[0 ..< fractionDotPos] & result[fractionEnd .. ^1]

var lastDateFormat {.threadvar.}: int ## index of the format that matched last: a feed uses one format throughout

const DateFormats = (proc (): seq[TimeFormat] =
  for pattern in PublishedDateFormats: result.add initTimeFormat(pattern))()
  ## PublishedDateFormats parsed once, at compile time, instead of on every parse() call

proc parseKnownFormat(dateText: string, parsed: var Time): bool =
  ## `dateText` in one of PublishedDateFormats; false if none fits.
  # the last matching format first -- parse() raises on every miss, which is slow per item
  for attempt in -1 ..< PublishedDateFormats.len:
    let index = if attempt < 0: lastDateFormat else: attempt
    if attempt >= 0 and index == lastDateFormat: continue
    try:
      parsed = dateText.parse(DateFormats[index], utc()).toTime()
      lastDateFormat = index
      return true
    except CatchableError:
      discard

proc parsePublished*(dateText: string): Time =
  let trimmed = dateText.strip()
  if trimmed.len > 0:
    let normalized = normalizeDate(trimmed)
    # what normalizeDate changed (a named zone, fractional seconds) parses only normalized: the string as
    # it is would first fail every format, and each miss raises
    let candidates = if normalized == trimmed: @[trimmed] else: @[normalized, trimmed]
    for candidate in candidates:
      var parsed: Time
      if candidate.parseKnownFormat(parsed): return parsed
  fromUnix(0)

proc withPublishedTime(headlines: seq[FeedItem]): seq[FeedItem] =
  result = headlines
  for headline in result.mitems:
    headline.publishedTime = parsePublished(headline.published)
    if headline.title.strip().len == 0:   # untitled item: its date (else the fetch time) stands in
      # the key of an item without guid and link hashes its title, which would change on every fetch:
      # pin it to the content before the title is generated
      if headline.guid.len == 0 and headline.link.len == 0:
        headline.guid = "untitled:" & contentKey("", "", "", "", headline.summary & "\n" & headline.published)
      headline.title =
        if headline.publishedTime.toUnix() > 0: headline.publishedTime.utc.format("yyyy-MM-dd HH:mm")
        else: getTime().local.format("yyyy-MM-dd HH:mm")   # fetch time in local time

const
  EditorialMinItems* = 5              # fewer dated items: the order says nothing
  ChronologicalConcordance* = 0.85    # share of item pairs in time order (either direction) from which a feed
                                      # counts as chronological -- updated items out of place do not change that

proc isEditorialOrder*(items: seq[FeedItem]): bool =
  ## True when the document order of a feed clearly is not a time order: over all pairs of dated items,
  ## neither "newer first" nor "older first" holds for at least ChronologicalConcordance of them. A
  ## newest-first feed with a few updated (re-dated) items stays chronological (Tagesschau ~93 %), a
  ## curated section feed is editorial (Guardian environment ~71 %).
  var publishedUnixTimes: seq[int64]
  for headline in items:
    if headline.publishedTime.toUnix() > 0: publishedUnixTimes.add(headline.publishedTime.toUnix())
  if publishedUnixTimes.len < EditorialMinItems: return false
  var newerFirstPairs, olderFirstPairs = 0
  for earlierIndex in 0 ..< publishedUnixTimes.len:
    for laterIndex in earlierIndex + 1 ..< publishedUnixTimes.len:
      if publishedUnixTimes[earlierIndex] > publishedUnixTimes[laterIndex]: inc newerFirstPairs
      elif publishedUnixTimes[earlierIndex] < publishedUnixTimes[laterIndex]: inc olderFirstPairs
  let orderedPairs = newerFirstPairs + olderFirstPairs
  if orderedPairs == 0: return false
  max(newerFirstPairs, olderFirstPairs).float / orderedPairs.float < ChronologicalConcordance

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

proc isNumericReferenceAt(body: string, startPos, lookaheadEnd: int): bool =
  ## True when digits (or 'x' and hex digits) and a ';' start at `startPos`, just after "&#".
  let isHex = startPos < body.len and body[startPos] in {'x', 'X'}
  let digits = if isHex: HexDigits else: Digits
  let digitsStart = if isHex: startPos + 1 else: startPos
  var scanPos = digitsStart
  while scanPos < lookaheadEnd and body[scanPos] in digits: inc scanPos
  scanPos > digitsStart and scanPos < body.len and body[scanPos] == ';'

proc isEntityAt(body: string, ampersandPos: int): bool =
  ## True when body[ampersandPos] ('&') starts amp/lt/gt/quot/apos or a numeric reference with its ';'
  ## (looking at most 11 bytes ahead), without allocating.
  let lookaheadEnd = min(ampersandPos + 11, body.len)
  let entityStart = ampersandPos + 1
  if entityStart >= body.len: return false
  if body[entityStart] == '#': return isNumericReferenceAt(body, entityStart + 1, lookaheadEnd)
  var scanPos = entityStart
  while scanPos < lookaheadEnd and body[scanPos].isAlphaAscii(): inc scanPos
  if scanPos == entityStart or scanPos >= body.len or body[scanPos] != ';': return false
  template named(word: string): bool =
    scanPos - entityStart == word.len and body.continuesWith(word, entityStart)
  named("amp") or named("lt") or named("gt") or named("quot") or named("apos")

proc findCdataStart(body: string, startPos: int): int =
  var pos = startPos
  while true:
    pos = body.findChar('<', pos)
    if pos < 0 or body.continuesWith("![CDATA[", pos + 1): return pos
    inc pos

type CdataSearch = object
  ## CDATA is literal text: a bare '&' in it must stay as it is. Only a bare '&' needs to know
  ## whether it sits in CDATA, so the sections are looked for lazily, never ahead of the scan.
  searchFrom: int   # no CDATA section start is missed from here on
  nextStart: int    # first CDATA start at or after searchFrom, -2 not looked up yet

proc sectionEndAt(cdata: var CdataSearch, body: string, pos: int): int =
  ## End of the CDATA section holding `pos`, -1 if there is none. `pos` never goes back between two calls.
  while true:
    if cdata.nextStart == -2: cdata.nextStart = findCdataStart(body, cdata.searchFrom)
    if cdata.nextStart < 0 or cdata.nextStart > pos: return -1
    let cdataEnd = body.find("]]>", cdata.nextStart + 9)
    let sectionEnd = if cdataEnd < 0: body.len else: cdataEnd + 3
    cdata.searchFrom = sectionEnd
    cdata.nextStart = -2
    if pos < sectionEnd: return sectionEnd

proc repairScan(body: string, startPos: int, repaired: var string, dryRun: bool): bool =
  ## One left-to-right scan for a bare '&'. Returns true when there is one; unless `dryRun`, the
  ## repaired text from `startPos` on is appended to `repaired`. Text between two changes goes over in
  ## one piece, genuine entities are left in place.
  var pos = startPos
  var mark = startPos       # body[mark ..] has not been copied yet
  var cdata = CdataSearch(searchFrom: startPos, nextStart: -2)
  while pos < body.len:
    let ampersandPos = body.findChar('&', pos)
    if ampersandPos < 0: break
    if isEntityAt(body, ampersandPos):
      pos = ampersandPos + 1
      continue
    let cdataSectionEnd = cdata.sectionEndAt(body, ampersandPos)
    if cdataSectionEnd >= 0:
      pos = cdataSectionEnd
      continue
    result = true
    if dryRun: return
    repaired.addRange(body, mark, ampersandPos - 1)
    repaired.add("&amp;")
    mark = ampersandPos + 1
    pos = ampersandPos + 1
  if result and not dryRun: repaired.addRange(body, mark, body.len - 1)

proc hasBom(body: string): bool =
  body.len >= 3 and body[0] == '\xEF' and body[1] == '\xBB' and body[2] == '\xBF'

proc xmlNeedsRepair*(body: string): bool =
  ## Whether preRepairXml would change `body`; when not, the caller can parse `body` itself and
  ## save the copy.
  var unusedOutput = ""
  hasBom(body) or repairScan(body, 0, unusedOutput, dryRun = true)

proc preRepairXml*(body: string): string =
  ## Escapes a bare '&' that isn't part of a recognized entity reference
  ## (amp/lt/gt/quot/apos, or a numeric &#NNN;/&#xHH; reference) to "&amp;"
  ## -- the single most common real-world malformed-feed issue -- via one
  ## left-to-right scan. A genuine entity is copied through unchanged (and
  ## therefore never double-escaped). Also strips a leading UTF-8 BOM as a
  ## defensive second pass (charset.transcodeToUtf8 should already have
  ## handled this, but this keeps preRepairXml safe to call standalone).
  let contentStart = if hasBom(body): 3 else: 0
  result = newStringOfCap(body.len)
  if not repairScan(body, contentStart, result, dryRun = false):
    result.addRange(body, contentStart, body.len - 1)

proc skipSpaces(body: string, startPos: int): int =
  ## The first position from `startPos` on that is no whitespace.
  result = startPos
  while result < body.len and body[result] in Whitespace: inc result

proc contentStartOf(body: string): int =
  ## Where the document starts, after a UTF-8 BOM and whitespace.
  body.skipSpaces(if hasBom(body): 3 else: 0)

proc isHtmlTagAt(body: string, pos: int): bool =
  body.continuesWithLower("<html", pos) and (pos + 5 >= body.len or body[pos + 5] in Whitespace + {'>', '/'})

proc prologPartEnd(body: string, pos: int): int =
  ## Index after the XML declaration, comment or DOCTYPE at `pos`, -1 if it is not closed.
  let closing = if body.continuesWith("<?", pos): "?>"
                elif body.continuesWith("<!--", pos): "-->"
                else: ">"
  let closingPos = body.find(closing, pos + (if closing == "-->": 4 else: 2))
  if closingPos < 0: -1 else: closingPos + closing.len

proc isHtmlDocument(body: string, contentStart: int): bool =
  ## Walks the prolog (XML declaration, comments, DOCTYPE) to the first real element: an HTML page
  ## is a document whose doctype or root element is "html". Looking only there keeps a feed whose
  ## comment or description merely mentions <html> from being rejected.
  var pos = contentStart
  while pos >= 0:   # -1: a part of the prolog that is not closed
    pos = body.skipSpaces(pos)
    if pos >= body.len or body[pos] != '<': break
    let isDoctype = body.continuesWithLower("<!doctype", pos)
    if isDoctype and body.continuesWithLower("html", body.skipSpaces(pos + 9)): return true
    if not (isDoctype or body.continuesWith("<?", pos) or body.continuesWith("<!--", pos)): return body.isHtmlTagAt(pos)
    pos = body.prologPartEnd(pos)

proc notAFeedReason*(body: string): string =
  ## "" if `body` may be a feed; otherwise why it is certainly none: empty, JSON, or an HTML page
  ## (the usual outcome of a dead feed URL -- redirected to the site or an error page). For HTML the
  ## feed the page advertises is named, so the user can fix the subscription.
  let contentStart = contentStartOf(body)
  if contentStart >= body.len: return "empty response"
  if body[contentStart] in {'{', '['}: return "not a feed: JSON"
  if not isHtmlDocument(body, contentStart): return ""
  result = "not a feed: HTML page"
  let advertisedFeedUrl = findFeedLink(body)
  if advertisedFeedUrl.len > 0: result.add " (advertises feed: " & advertisedFeedUrl & ")"

proc feedTtlMinutes*(body: string): int =
  ## The channel's RSS <ttl> (minutes between refreshes), 0 if absent or not a positive number. Only
  ## the head of the document is searched, and only before the first <item>, so no tree is needed.
  let head = body[0 ..< min(body.len, 32 * 1024)]
  let ttlOpenPos = head.find("<ttl>")
  if ttlOpenPos < 0: return 0
  let firstItemPos = head.find("<item")
  if firstItemPos >= 0 and firstItemPos < ttlOpenPos: return 0
  let ttlClosePos = head.find("</ttl>", ttlOpenPos)
  if ttlClosePos < 0: return 0
  try: max(parseInt(head[ttlOpenPos + 5 ..< ttlClosePos].strip()), 0)
  except ValueError: 0

const MaxXmlDepth = 400   # same bound as fastxml; the stdlib parser recurses per level and a stack overflow kills the process

proc xmlTooDeep(xml: string): bool =
  ## Cheap scan of the element nesting (comments/CDATA are not skipped, which only over-counts).
  var depth = 0
  var pos = 0
  while pos + 1 < xml.len:
    let tagStart = pos
    inc pos
    if xml[tagStart] != '<': continue
    let tagFirstChar = xml[pos]
    if tagFirstChar == '/': dec depth
    elif tagFirstChar in {'a'..'z', 'A'..'Z', '_', ':'}:
      inc depth
      if depth > MaxXmlDepth: return true
      let tagEnd = xml.find('>', pos)
      if tagEnd < 0: return false
      if xml[tagEnd - 1] == '/': dec depth
      pos = tagEnd + 1

type FeedBodyResult = tuple[items: seq[FeedItem], ok: bool, error: string]

proc parseRssBody(root, channel: XmlNode, maxItems, maxAgeSecs: int, keepHtml: bool): FeedBodyResult =
  # <description> is required by the RSS spec but left out by many real feeds (OBS, WinFuture,
  # AvaxNews, ...); title and link are what identify a channel.
  if channel.child("title") == nil or channel.child("link") == nil:
    return (@[], false, "malformed RSS: missing title/link")
  try:
    let items = parseRssHeadlines(channel, (if root.tag == "rdf:RDF": root else: nil), keepHtml).withPublishedTime().withFeedPositions()
    (newestFirst(items, maxItems, maxAgeSecs), true, "")
  except CatchableError as err:
    (@[], false, "RSS parse error: " & err.msg.splitLines()[0])

proc parseAtomBody(root: XmlNode, maxItems, maxAgeSecs: int, keepHtml: bool): FeedBodyResult =
  # Atom 0.3 feeds (still around, e.g. Movable Type) say <modified> where Atom 1.0 says <updated>
  if root.child("title") == nil or
     (root.child("id") == nil and root.child("updated") == nil and root.child("modified") == nil):
    return (@[], false, "malformed Atom: missing title or id/updated")
  try:
    let items = parseAtomHeadlines(root, keepHtml).withPublishedTime().withFeedPositions()
    (newestFirst(items, maxItems, maxAgeSecs), true, "")
  except CatchableError as err:
    (@[], false, "Atom parse error: " & err.msg.splitLines()[0])

proc parseJsonBody(json: string, maxItems, maxAgeSecs: int): FeedBodyResult =
  let jsonFeed = parseJsonFeedItems(json)
  if not jsonFeed.ok: return (@[], false, jsonFeed.error)
  let items = jsonFeed.items.withPublishedTime().withFeedPositions()
  (newestFirst(items, maxItems, maxAgeSecs), true, "")

proc xmlRootOf(body: string): tuple[root: XmlNode, error: string] =
  ## The document's root element; nil with the reason if it is no XML.
  try:
    let repaired = if xmlNeedsRepair(body): preRepairXml(body) else: ""
    template xml: string = (if repaired.len > 0: repaired else: body)
    when not defined(stdxml):
      result.root = parseXmlFast(xml)   # nil: not plain well-formed XML, the stdlib parser decides (and words the error)
    if result.root == nil:
      if xmlTooDeep(xml): result.error = "invalid XML: nested too deeply"
      else: result.root = parseXML(newStringStream(xml))
  except CatchableError as err:
    result = (nil, "invalid XML: " & err.msg.splitLines()[0])

proc parseFeedBody*(body: string, maxItems, maxAgeSecs: int, keepHtml = false): tuple[items: seq[FeedItem], ok: bool, error: string] =
  let contentStart = contentStartOf(body)
  if contentStart < body.len and body[contentStart] == '{':   # JSON Feed
    return parseJsonBody(body[contentStart .. ^1], maxItems, maxAgeSecs)
  let notFeed = notAFeedReason(body)
  if notFeed.len > 0:
    return (@[], false, notFeed)
  let (root, error) = xmlRootOf(body)
  if root == nil: result = (@[], false, error)
  elif root.child("channel") != nil: result = parseRssBody(root, root.child("channel"), maxItems, maxAgeSecs, keepHtml)
  elif root.tag == "feed": result = parseAtomBody(root, maxItems, maxAgeSecs, keepHtml)
  else: result = (@[], false, "unrecognized feed format (root: <" & root.tag & ">)")
