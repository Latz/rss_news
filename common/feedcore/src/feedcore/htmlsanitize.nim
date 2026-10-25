## Strips markup from feed title/summary text down to plain text.
##
## Headline.summary is only ever rendered as plain GDI text (see
## tickerwindow.nim's showTooltip, which uses DrawTextW) -- there is no HTML
## interpretation anywhere downstream. So the simplest and safest transform
## is removing all markup rather than maintaining an allow/deny tag list:
## this also inherently strips <script>, <iframe>, inline event-handler
## attributes, and <img>-based tracking pixels, as a side effect of no tag
## or attribute of any kind surviving, rather than as special cases.
##
## Hand-rolled single-pass scan rather than std/re/PCRE, consistent with
## this project shipping a self-contained static exe.

import std/[strutils, unicode, uri, bitops]

const
  SkippedBodyTags = ["script", "style"]
  BlockTags = ["br", "p", "div", "li", "ul", "ol", "tr", "td", "th", "table", "h1", "h2", "h3", "h4",
               "h5", "h6", "blockquote", "hr", "section", "article", "pre", "figure", "figcaption",
               "header", "footer", "dd", "dt", "dl"]  ## tags that separate words (a space replaces them)
  NamedEntities = [("auml", "ä"), ("ouml", "ö"), ("uuml", "ü"), ("Auml", "Ä"), ("Ouml", "Ö"), ("Uuml", "Ü"),
                   ("szlig", "ß"), ("eacute", "é"), ("egrave", "è"), ("ecirc", "ê"), ("euml", "ë"),
                   ("aacute", "á"), ("agrave", "à"), ("acirc", "â"), ("atilde", "ã"), ("aring", "å"),
                   ("iacute", "í"), ("icirc", "î"), ("iuml", "ï"), ("oacute", "ó"), ("ocirc", "ô"),
                   ("otilde", "õ"), ("oslash", "ø"), ("uacute", "ú"), ("ugrave", "ù"), ("ucirc", "û"),
                   ("ccedil", "ç"), ("ntilde", "ñ"), ("Eacute", "É"), ("Aacute", "Á"), ("Ccedil", "Ç"),
                   ("aelig", "æ"), ("AElig", "Æ"), ("yuml", "ÿ"),
                   ("ndash", "–"), ("mdash", "—"), ("hellip", "…"), ("lsquo", "‘"), ("rsquo", "’"),
                   ("sbquo", "‚"), ("ldquo", "“"), ("rdquo", "”"), ("bdquo", "„"), ("laquo", "«"),
                   ("raquo", "»"), ("lsaquo", "‹"), ("rsaquo", "›"), ("bull", "•"), ("middot", "·"),
                   ("euro", "€"), ("pound", "£"), ("yen", "¥"), ("cent", "¢"), ("copy", "©"),
                   ("reg", "®"), ("trade", "™"), ("deg", "°"), ("plusmn", "±"), ("times", "×"),
                   ("divide", "÷"), ("sect", "§"), ("para", "¶"), ("frac12", "½"), ("frac14", "¼"),
                   ("frac34", "¾"), ("sup2", "²"), ("sup3", "³"), ("micro", "µ"), ("shy", ""),
                   ("zwnj", ""), ("zwj", ""), ("thinsp", " "), ("ensp", " "), ("emsp", " ")]

proc packedTagName(text: string, start, stop: int): uint64 =
  ## The first 8 bytes of a tag name, lowercased and packed into one number: names in the lists below
  ## differ there or in length, so one integer compare rejects a list entry.
  for index in start ..< min(stop, start + 8):
    let ch = text[index]
    result = (result shl 8) or uint64(ord(if ch in {'A' .. 'Z'}: char(ord(ch) + 32) else: ch))

proc packedNames(names: openArray[string]): seq[uint64] =
  for name in names: result.add packedTagName(name, 0, name.len)

const
  SkippedBodyKeys = packedNames(SkippedBodyTags)
  BlockKeys = packedNames(BlockTags)

{.push checks: off.}
proc findChar*(text: string, ch: char, start = 0): int =
  ## Index of the first `ch` in `text` from `start` on, -1 if none. Tests eight bytes per step: strutils.find
  ## goes through msvcrt's memchr, ~1 ns per byte on a long stretch without a match; this ~0.2 ns.
  const ones = 0x0101010101010101'u64
  const highs = 0x8080808080808080'u64
  var pos = max(start, 0)
  let pattern = ones * uint64(ord(ch))
  while pos + 8 <= text.len:
    var word: uint64
    copyMem(addr word, unsafeAddr text[pos], 8)
    let diff = word xor pattern
    let zeroBytes = (diff - ones) and not diff and highs  # lowest set bit = first matching byte (little endian)
    if zeroBytes != 0: return pos + countTrailingZeroBits(zeroBytes) div 8
    pos += 8
  while pos < text.len:
    if text[pos] == ch: return pos
    inc pos
  -1
{.pop.}

proc addRange*(dest: var string, src: string, first, last: int) =
  ## Appends src[first .. last] in one copy (an empty range appends nothing), without the
  ## temporary string a slice would allocate.
  if last < first: return
  let start = dest.len
  dest.setLen(start + last - first + 1)
  copyMem(addr dest[start], unsafeAddr src[first], last - first + 1)

proc continuesWithLower*(text, lowerSub: string, at: int): bool =
  ## True when `text` continues with `lowerSub` (lowercase ASCII) at `at`, ignoring ASCII case. Used
  ## instead of a lowered copy of the whole text: strutils.toLowerAscii(string) costs ~35 ns per
  ## byte in a -d:release build, more than parsing the XML.
  if at < 0 or at + lowerSub.len > text.len: return false
  for index, wanted in lowerSub:
    let ch = text[at + index]
    if (if ch in {'A' .. 'Z'}: char(ord(ch) + 32) else: ch) != wanted: return false
  true

proc findLower*(text, lowerSub: string, start = 0): int =
  ## Index of the first `lowerSub` (lowercase ASCII) in `text` from `start` on, ignoring ASCII case; -1 if none.
  if lowerSub.len == 0: return start
  let first = lowerSub[0]
  let firstUpper = first.toUpperAscii()
  var pos = max(start, 0)
  while pos <= text.len - lowerSub.len:
    pos = if first == firstUpper: text.findChar(first, pos) else: text.find({first, firstUpper}, pos)
    if pos < 0 or pos > text.len - lowerSub.len: return -1
    if text.continuesWithLower(lowerSub, pos): return pos
    inc pos
  -1

proc tagNameEnd(text: string, start: int): int =
  ## End of the ASCII tag name (letters/digits/-) starting at `start` (just
  ## after '<' or '</'); `start` itself if there isn't one there.
  result = start
  while result < text.len and (text[result].isAlphaAscii() or text[result].isDigit() or text[result] == '-'):
    inc result

proc tagNameIn(text: string, start, stop: int, names: openArray[string], keys: openArray[uint64]): string =
  ## The entry of `names` (lowercase; `keys` their packedTagName) that the tag name text[start ..< stop] is,
  ## ignoring case; "" if none.
  let key = packedTagName(text, start, stop)
  for index, name in names:
    if keys[index] == key and name.len == stop - start and text.continuesWithLower(name, start): return name
  ""

proc decodeEntities(text: string): string =
  result = newStringOfCap(text.len)
  var pos = 0
  while pos < text.len:
    if text[pos] == '&':
      let semiIdx = text.find(';', pos + 1, min(pos + 12, text.len - 1))
      if semiIdx > pos:
        let name = text[pos + 1 ..< semiIdx]
        case name
        of "amp": result.add('&'); pos = semiIdx + 1; continue
        of "lt": result.add('<'); pos = semiIdx + 1; continue
        of "gt": result.add('>'); pos = semiIdx + 1; continue
        of "quot": result.add('"'); pos = semiIdx + 1; continue
        of "apos": result.add('\''); pos = semiIdx + 1; continue
        of "nbsp": result.add(' '); pos = semiIdx + 1; continue
        else:
          var named = false
          for (entity, replacement) in NamedEntities:
            if name == entity:
              result.add(replacement)
              named = true
              break
          if named:
            pos = semiIdx + 1
            continue
          if name.len > 1 and name[0] == '#':
            try:
              let codepoint = if name.len > 2 and (name[1] == 'x' or name[1] == 'X'):
                                 parseHexInt(name[2 .. ^1])
                               else:
                                 parseInt(name[1 .. ^1])
              # A codepoint outside the valid Unicode scalar range (or a
              # surrogate half) would make `Rune(codepoint)` raise a
              # RangeDefect -- a Defect, not a CatchableError, so it can't
              # be caught below and would crash the whole process. Bounds-
              # check first and fall through to literal text instead, same
              # as any other unparseable entity.
              if codepoint >= 0 and codepoint <= 0x10FFFF and
                 not (codepoint >= 0xD800 and codepoint <= 0xDFFF):
                result.add(Rune(codepoint).toUTF8())
                pos = semiIdx + 1
                continue
            except ValueError:
              discard
      result.add(text[pos])
      inc pos
    else:
      # text up to the next '&' goes over in one piece
      var stop = text.findChar('&', pos + 1)
      if stop < 0: stop = text.len
      result.addRange(text, pos, stop - 1)
      pos = stop

proc collapseWhitespace(text: string): string =
  ## Every whitespace run becomes one space, none at either end (as strip() would leave it).
  result = newString(text.len)
  var count = 0
  var lastWasSpace = true  # true at the start: no leading space
  # an index loop with checks off: `for ch in text` asserts the length on every step, which (like the
  # bounds checks) costs ~3 ns per byte in a -d:release build; count never passes index, so all stay in range
  {.push checks: off.}
  for index in 0 ..< text.len:
    let ch = text[index]
    if ch in Whitespace:
      if not lastWasSpace:
        result[count] = ' '
        inc count
      lastWasSpace = true
    else:
      result[count] = ch
      inc count
      lastWasSpace = false
  {.pop.}
  if count > 0 and result[count - 1] == ' ': dec count
  result.setLen(count)
  # Unicode spaces (no-break space, ...) at either end go too; each starts with a byte >= 0x80
  if count > 0 and (result[0].ord >= 0x80 or result[count - 1].ord >= 0x80):
    result = unicode.strip(result)

proc cutUtf8*(text: string, maxBytes: int): string =
  ## `text` cut to at most `maxBytes` bytes without splitting a UTF-8 character.
  if text.len <= maxBytes: return text
  var cut = maxBytes
  while cut > 0 and (text[cut].ord and 0xC0) == 0x80: dec cut
  text[0 ..< cut]

proc cleanImageUrl*(url: string): string =
  ## Accepts plain http(s) URLs (protocol-relative ones get https:), not SVG, not absurdly long.
  let trimmed = url.strip()
  let lowered = trimmed.toLowerAscii()
  if trimmed.len == 0 or trimmed.len > 2000 or lowered.endsWith(".svg"): return ""
  if trimmed.startsWith("//"): "https:" & trimmed
  elif lowered.startsWith("http://") or lowered.startsWith("https://"): trimmed
  else: ""

proc firstImageSrc*(html: string): string =
  ## `src` of the first <img> tag in raw HTML ("" if none or not a plain URL). Protocol-relative
  ## URLs get https:; data: URIs are ignored.
  var tagStart = html.findLower("<img")
  while tagStart >= 0:
    let tagEnd = html.findChar('>', tagStart)
    if tagEnd < 0: return ""
    var srcAt = html.findLower("src=", tagStart)
    while srcAt > 0 and srcAt < tagEnd and html[srcAt - 1] notin Whitespace:
      srcAt = html.findLower("src=", srcAt + 1)  # data-src= and the like are not the src attribute
    if srcAt >= 0 and srcAt < tagEnd and srcAt + 5 < html.len:
      let quote = html[srcAt + 4]
      if quote in {'"', '\''}:
        let valueEnd = html.find(quote, srcAt + 5)
        if valueEnd > srcAt + 5 and valueEnd <= tagEnd:
          let url = html[srcAt + 5 ..< valueEnd].strip()
          if url.startsWith("//"): return "https:" & url
          if url.startsWith("http://") or url.startsWith("https://"): return url
    tagStart = html.findLower("<img", tagEnd)
  ""

proc stripTags(raw: string, stopAt: int): tuple[text: string, complete: bool] =
  ## The tag-stripping pass of sanitizeToPlainText. With `stopAt` > 0 it ends early, between two
  ## pieces of markup or text, once that much text is collected (`complete` is then false).
  var stripped = newStringOfCap(if stopAt > 0: min(raw.len, stopAt + 4096) else: raw.len)
  var pos = 0
  while pos < raw.len:
    if stopAt > 0 and stripped.len >= stopAt:
      return (stripped, false)
    if raw[pos] == '<':
      if raw.len - pos >= 4 and raw[pos+1] == '!' and raw[pos+2] == '-' and raw[pos+3] == '-':
        let closeIdx = raw.find("-->", pos + 4)
        if closeIdx < 0:
          break # unterminated comment: drop the rest rather than guess
        pos = closeIdx + 3
        continue

      let isClosing = pos + 1 < raw.len and raw[pos+1] == '/'
      let nameStart = if isClosing: pos + 2 else: pos + 1
      let nameEnd = tagNameEnd(raw, nameStart)
      if nameEnd == nameStart and not (pos + 1 < raw.len and raw[pos+1] in {'!', '?'}):
        # "a < b": no tag name follows, so this is text, not markup
        stripped.add('<')
        inc pos
        continue
      let gtIdx = raw.findChar('>', pos + 1)
      if gtIdx < 0:
        # No closing '>' anywhere ahead -- treat the rest as literal text.
        stripped.add(raw[pos .. ^1])
        break

      let skipped = if isClosing: "" else: raw.tagNameIn(nameStart, nameEnd, SkippedBodyTags, SkippedBodyKeys)
      if skipped.len > 0:
        let closeIdx = raw.findLower("</" & skipped, gtIdx + 1)
        if closeIdx < 0:
          break # unterminated <script>/<style>: drop the rest
        let afterClose = raw.findChar('>', closeIdx)
        pos = if afterClose >= 0: afterClose + 1 else: raw.len
        continue

      if raw.tagNameIn(nameStart, nameEnd, BlockTags, BlockKeys).len > 0: stripped.add(' ')
      pos = gtIdx + 1
    else:
      # text up to the next '<' goes over in one piece
      var stop = raw.findChar('<', pos + 1)
      if stop < 0: stop = raw.len
      stripped.addRange(raw, pos, stop - 1)
      pos = stop
  (stripped, true)

proc sanitizeToPlainText*(raw: string, maxBytes = 0): string =
  ## Strips ALL tags (dropping <script>/<style> bodies and HTML comments
  ## entirely), decodes common entities, and collapses whitespace. An
  ## unterminated '<' (no following '>' before the end of input) is treated
  ## as literal text from that point on rather than silently swallowed, so
  ## one malformed snippet can't eat the rest of a feed item's content.
  ## `maxBytes` > 0: the result cut to that many bytes (cutUtf8), exactly as cutting the full result,
  ## but only the head of `raw` is worked through.
  if maxBytes <= 0:
    return collapseWhitespace(decodeEntities(stripTags(raw, 0).text))
  # Text stripped from a head of `raw` decodes and collapses to the same result as the whole, except
  # at its very end (an entity cut in two, a trailing space): what lies 32+ bytes before that end is final.
  let head = stripTags(raw, 4 * maxBytes + 64)
  let text = collapseWhitespace(decodeEntities(head.text))
  if head.complete or text.len >= maxBytes + 32:
    return cutUtf8(text, maxBytes)
  cutUtf8(collapseWhitespace(decodeEntities(stripTags(raw, 0).text)), maxBytes)

# -- the lead image of an article page (fallback when the feed names none) ---------

proc attrValue(tag, name: string): string =
  ## Value of the attribute `name` inside one tag ("" if absent): either quote style, or unquoted;
  ## HTML entities decoded.
  let lowered = tag.toLowerAscii()
  var pos = 0
  while true:
    let at = lowered.find(name, pos)
    if at < 0: return ""
    var after = at + name.len
    while after < tag.len and tag[after] == ' ': inc after
    if (at == 0 or tag[at - 1] in Whitespace) and after < tag.len and tag[after] == '=':
      inc after
      while after < tag.len and tag[after] == ' ': inc after
      if after >= tag.len: return ""
      if tag[after] in {'"', '\''}:
        let close = tag.find(tag[after], after + 1)
        return if close > after: decodeEntities(tag[after + 1 ..< close]).strip() else: ""
      var finish = after
      while finish < tag.len and tag[finish] notin Whitespace + {'>'}: inc finish
      return decodeEntities(tag[after ..< finish]).strip()
    pos = at + 1

proc resolveImageUrl(url, pageUrl: string): string =
  ## Absolute and protocol-relative URLs as they are; relative ones are resolved against the page.
  result = cleanImageUrl(url)
  if result.len > 0 or url.strip().len == 0: return
  try:
    result = cleanImageUrl($combine(parseUri(pageUrl), parseUri(url.strip())))
  except ValueError:
    result = ""

proc findPageImage*(html, pageUrl: string): string =
  ## The article's lead image from its page: og:image, og:image:secure_url, og:image:url, twitter:image,
  ## twitter:image:src (in this priority, <meta property|name=... content=...>), else
  ## <link rel="image_src" href=...>. Only the <head> is looked at. "" if there is none.
  let headEnd = html.findLower("</head>")
  let head = if headEnd >= 0: html[0 ..< headEnd] else: html
  const wanted = ["og:image", "og:image:secure_url", "og:image:url", "twitter:image", "twitter:image:src"]
  var found: array[5, string]
  var pos = head.findLower("<meta")
  while pos >= 0:
    let tagEnd = head.findChar('>', pos)
    if tagEnd < 0: break
    let tag = head[pos .. tagEnd]
    var key = attrValue(tag, "property").toLowerAscii()
    if key.len == 0: key = attrValue(tag, "name").toLowerAscii()
    let index = wanted.find(key)
    if index >= 0 and found[index].len == 0: found[index] = attrValue(tag, "content")
    pos = head.findLower("<meta", tagEnd)
  for candidate in found:
    let url = resolveImageUrl(candidate, pageUrl)
    if url.len > 0: return url
  pos = head.findLower("<link")
  while pos >= 0:
    let tagEnd = head.findChar('>', pos)
    if tagEnd < 0: break
    let tag = head[pos .. tagEnd]
    if attrValue(tag, "rel").toLowerAscii() == "image_src":
      let url = resolveImageUrl(attrValue(tag, "href"), pageUrl)
      if url.len > 0: return url
    pos = head.findLower("<link", tagEnd)
  ""

proc findFeedLink*(html: string): string =
  ## Feed autodiscovery: the href of the first <link rel="alternate" type="application/rss+xml |
  ## atom+xml | feed+json"> of an HTML page, as written (may be relative). "" if the page advertises none.
  var pos = html.findLower("<link")
  while pos >= 0:
    let tagEnd = html.findChar('>', pos)
    if tagEnd < 0: break
    let tag = html[pos .. tagEnd]
    let kind = attrValue(tag, "type").toLowerAscii()
    if "alternate" in attrValue(tag, "rel").toLowerAscii() and
       kind in ["application/rss+xml", "application/atom+xml", "application/feed+json"]:
      let href = attrValue(tag, "href")
      if href.len > 0: return href
    pos = html.findLower("<link", tagEnd)
  ""
