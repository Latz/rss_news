## Parses a fetched feed body (RSS or Atom) into headlines: date parsing,
## malformed-XML repair, and newest-first ordering/capping.

import std/[strutils, xmlparser, xmltree, streams, times, sequtils, algorithm]
import ../model
import ../feedparse

const PublishedDateFormats* = [
  "ddd, dd MMM yyyy HH:mm:ss ZZZ",
  "dd MMM yyyy HH:mm:ss ZZZ",
  "ddd, dd MMM yyyy HH:mm:ss 'GMT'",
  "yyyy-MM-dd'T'HH:mm:sszzz",
  "yyyy-MM-dd'T'HH:mm:ss'Z'",
  "yyyy-MM-dd HH:mm:ss",
]

proc parsePublished*(s: string): Time =
  let trimmed = s.strip()
  if trimmed.len > 0:
    for fmt in PublishedDateFormats:
      try:
        return trimmed.parse(fmt, utc()).toTime()
      except CatchableError:
        discard
  fromUnix(0)

proc withPublishedTime(headlines: seq[Headline]): seq[Headline] =
  result = headlines
  for h in result.mitems:
    h.publishedTime = parsePublished(h.published)

proc newestFirst*(headlines: seq[Headline], maxItems, maxAgeSecs: int): seq[Headline] =
  result = headlines
  result.sort proc(a, b: Headline): int =
    cmp(b.publishedTime.toUnix(), a.publishedTime.toUnix())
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
  var s = body
  if s.len >= 3 and s[0] == '\xEF' and s[1] == '\xBB' and s[2] == '\xBF':
    s = s[3 .. ^1]
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let lookaheadEnd = min(i + 11, s.len)
      var isEntity = false
      let j = i + 1
      if j < s.len and s[j] == '#':
        var k = j + 1
        if k < s.len and (s[k] == 'x' or s[k] == 'X'):
          inc k
          let hexStart = k
          while k < lookaheadEnd and s[k] in HexDigits:
            inc k
          if k > hexStart and k < s.len and s[k] == ';':
            isEntity = true
        else:
          let decStart = k
          while k < lookaheadEnd and s[k].isDigit():
            inc k
          if k > decStart and k < s.len and s[k] == ';':
            isEntity = true
      elif j < s.len:
        var k = j
        while k < lookaheadEnd and s[k].isAlphaAscii():
          inc k
        if k > j and k < s.len and s[k] == ';' and s[j ..< k] in ["amp", "lt", "gt", "quot", "apos"]:
          isEntity = true
      if isEntity:
        result.add('&')
      else:
        result.add("&amp;")
      inc i
    else:
      result.add(s[i])
      inc i

proc parseFeedBody*(body: string, maxItems, maxAgeSecs: int): tuple[items: seq[Headline], ok: bool, error: string] =
  var root: XmlNode
  try:
    root = parseXML(newStringStream(preRepairXml(body)))
  except CatchableError as e:
    return (@[], false, "invalid XML: " & e.msg.splitLines()[0])

  let channel = root.child("channel")
  if channel != nil:
    if channel.child("title") == nil or channel.child("link") == nil or
       channel.child("description") == nil:
      return (@[], false, "malformed RSS: missing title/link/description")
    try:
      let items = parseRssHeadlines(channel).withPublishedTime()
      return (newestFirst(items, maxItems, maxAgeSecs), true, "")
    except CatchableError as e:
      return (@[], false, "RSS parse error: " & e.msg.splitLines()[0])

  if root.tag == "feed":
    if root.child("id") == nil or root.child("title") == nil or root.child("updated") == nil:
      return (@[], false, "malformed Atom: missing id/title/updated")
    try:
      let items = parseAtomHeadlines(root).withPublishedTime()
      return (newestFirst(items, maxItems, maxAgeSecs), true, "")
    except CatchableError as e:
      return (@[], false, "Atom parse error: " & e.msg.splitLines()[0])

  return (@[], false, "unrecognized feed format (root: <" & root.tag & ">)")
