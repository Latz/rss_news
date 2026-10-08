## Parses a fetched feed body (RSS or Atom) into headlines: date parsing,
## malformed-XML repair, and newest-first ordering/capping.

import std/[strutils, xmlparser, xmltree, streams, times, sequtils, algorithm]
import ./types
import ./feedparse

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

proc parsePublished*(s: string): Time =
  let trimmed = s.strip()
  if trimmed.len > 0:
    for candidate in [trimmed, normalizeDate(trimmed)]:
      for fmt in PublishedDateFormats:
        try:
          return candidate.parse(fmt, utc()).toTime()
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
    result = result.filterIt(it.publishedTime >= cutoff)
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
  var text = body
  if text.len >= 3 and text[0] == '\xEF' and text[1] == '\xBB' and text[2] == '\xBF':
    text = text[3 .. ^1]
  result = newStringOfCap(text.len)
  var pos = 0
  while pos < text.len:
    if text[pos] == '&':
      let lookaheadEnd = min(pos + 11, text.len)
      var isEntity = false
      let entityStart = pos + 1
      if entityStart < text.len and text[entityStart] == '#':
        var scanPos = entityStart + 1
        if scanPos < text.len and (text[scanPos] == 'x' or text[scanPos] == 'X'):
          inc scanPos
          let hexStart = scanPos
          while scanPos < lookaheadEnd and text[scanPos] in HexDigits:
            inc scanPos
          if scanPos > hexStart and scanPos < text.len and text[scanPos] == ';':
            isEntity = true
        else:
          let decStart = scanPos
          while scanPos < lookaheadEnd and text[scanPos].isDigit():
            inc scanPos
          if scanPos > decStart and scanPos < text.len and text[scanPos] == ';':
            isEntity = true
      elif entityStart < text.len:
        var scanPos = entityStart
        while scanPos < lookaheadEnd and text[scanPos].isAlphaAscii():
          inc scanPos
        if scanPos > entityStart and scanPos < text.len and text[scanPos] == ';' and
           text[entityStart ..< scanPos] in ["amp", "lt", "gt", "quot", "apos"]:
          isEntity = true
      if isEntity:
        result.add('&')
      else:
        result.add("&amp;")
      inc pos
    else:
      result.add(text[pos])
      inc pos

proc parseFeedBody*(body: string, maxItems, maxAgeSecs: int): tuple[items: seq[FeedItem], ok: bool, error: string] =
  var root: XmlNode
  try:
    root = parseXML(newStringStream(preRepairXml(body)))
  except CatchableError as err:
    return (@[], false, "invalid XML: " & err.msg.splitLines()[0])

  let channel = root.child("channel")
  if channel != nil:
    if channel.child("title") == nil or channel.child("link") == nil or
       channel.child("description") == nil:
      return (@[], false, "malformed RSS: missing title/link/description")
    try:
      let items = parseRssHeadlines(channel, (if root.tag == "rdf:RDF": root else: nil)).withPublishedTime().withFeedPositions()
      return (newestFirst(items, maxItems, maxAgeSecs), true, "")
    except CatchableError as err:
      return (@[], false, "RSS parse error: " & err.msg.splitLines()[0])

  if root.tag == "feed":
    if root.child("id") == nil or root.child("title") == nil or root.child("updated") == nil:
      return (@[], false, "malformed Atom: missing id/title/updated")
    try:
      let items = parseAtomHeadlines(root).withPublishedTime().withFeedPositions()
      return (newestFirst(items, maxItems, maxAgeSecs), true, "")
    except CatchableError as err:
      return (@[], false, "Atom parse error: " & err.msg.splitLines()[0])

  return (@[], false, "unrecognized feed format (root: <" & root.tag & ">)")
