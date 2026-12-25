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

proc packedTagName(text: string, nameStart, nameEnd: int): uint64 =
  ## The first 8 bytes of a tag name, lowercased and packed into one number: names in the lists below
  ## differ there or in length, so one integer compare rejects a list entry.
  for index in nameStart ..< min(nameEnd, nameStart + 8):
    let character = text[index]
    result = (result shl 8) or uint64(ord(if character in {'A' .. 'Z'}: char(ord(character) + 32) else: character))

proc packedNames(names: openArray[string]): seq[uint64] =
  for name in names: result.add packedTagName(name, 0, name.len)

const
  SkippedBodyKeys = packedNames(SkippedBodyTags)
  BlockSlots = 128  ## open-addressing table over BlockTags, indexed by blockSlot(); entry + 1, 0 = free

func blockSlot(key: uint64, nameLen: int): int =
  int(((key xor (uint64(nameLen) shl 58)) * 0x9E3779B97F4A7C15'u64) shr 57)

func buildBlockTable(): tuple[keys: array[BlockSlots, uint64], names: array[BlockSlots, int8]] =
  for index, name in BlockTags:
    let key = packedTagName(name, 0, name.len)
    var slot = blockSlot(key, name.len)
    while result.names[slot] != 0: slot = (slot + 1) mod BlockSlots
    result.keys[slot] = key
    result.names[slot] = int8(index + 1)

const BlockTable = buildBlockTable()

{.push checks: off.}
proc findChar*(text: string, searchedChar: char, startPos = 0): int =
  ## Index of the first `searchedChar` in `text` from `startPos` on, -1 if none. Tests eight bytes per step: strutils.find
  ## goes through msvcrt's memchr, ~1 ns per byte on a long stretch without a match; this ~0.2 ns.
  const lowBitOfEachByte = 0x0101010101010101'u64
  const highBitOfEachByte = 0x8080808080808080'u64
  var scanPos = max(startPos, 0)
  let repeatedChar = lowBitOfEachByte * uint64(ord(searchedChar))
  while scanPos + 8 <= text.len:
    var eightBytes: uint64
    copyMem(addr eightBytes, unsafeAddr text[scanPos], 8)
    let xorWithChar = eightBytes xor repeatedChar
    let matchingBytes = (xorWithChar - lowBitOfEachByte) and not xorWithChar and highBitOfEachByte  # lowest set bit = first matching byte (little endian)
    if matchingBytes != 0: return scanPos + countTrailingZeroBits(matchingBytes) div 8
    scanPos += 8
  while scanPos < text.len:
    if text[scanPos] == searchedChar: return scanPos
    inc scanPos
  -1
{.pop.}

proc addRange*(target: var string, source: string, firstIndex, lastIndex: int) =
  ## Appends source[firstIndex .. lastIndex] in one copy (an empty range appends nothing), without the
  ## temporary string a slice would allocate.
  if lastIndex < firstIndex: return
  let oldLen = target.len
  target.setLen(oldLen + lastIndex - firstIndex + 1)
  copyMem(addr target[oldLen], unsafeAddr source[firstIndex], lastIndex - firstIndex + 1)

proc continuesWithLower*(text, lowerSub: string, startPos: int): bool =
  ## True when `text` continues with `lowerSub` (lowercase ASCII) at `startPos`, ignoring ASCII case. Used
  ## instead of a lowered copy of the whole text: strutils.toLowerAscii(string) costs ~35 ns per
  ## byte in a -d:release build, more than parsing the XML.
  if startPos < 0 or startPos + lowerSub.len > text.len: return false
  for index, expectedChar in lowerSub:
    let actualChar = text[startPos + index]
    if (if actualChar in {'A' .. 'Z'}: char(ord(actualChar) + 32) else: actualChar) != expectedChar: return false
  true

proc secondByteFits(text, lowerSub: string, candidatePos: int): bool {.inline.} =
  ## Rules out most candidates of findLower (every '<' of a tag, for "<img") before the full compare.
  if lowerSub.len < 2: return true
  let secondChar = text[candidatePos + 1]
  (if secondChar in {'A' .. 'Z'}: char(ord(secondChar) + 32) else: secondChar) == lowerSub[1]

proc findLower*(text, lowerSub: string, startPos = 0): int =
  ## Index of the first `lowerSub` (lowercase ASCII) in `text` from `startPos` on, ignoring ASCII case; -1 if none.
  if lowerSub.len == 0: return startPos
  let firstChar = lowerSub[0]
  let firstCharUpper = firstChar.toUpperAscii()
  var candidatePos = max(startPos, 0)
  while candidatePos <= text.len - lowerSub.len:
    candidatePos = if firstChar == firstCharUpper: text.findChar(firstChar, candidatePos) else: text.find({firstChar, firstCharUpper}, candidatePos)
    if candidatePos < 0 or candidatePos > text.len - lowerSub.len: return -1
    if text.secondByteFits(lowerSub, candidatePos) and text.continuesWithLower(lowerSub, candidatePos): return candidatePos
    inc candidatePos
  -1

proc tagNameEnd(text: string, nameStart: int): int =
  ## End of the ASCII tag name (letters/digits/-) starting at `nameStart` (just
  ## after '<' or '</'); `nameStart` itself if there isn't one there.
  result = nameStart
  while result < text.len and (text[result].isAlphaAscii() or text[result].isDigit() or text[result] == '-'):
    inc result

proc isBlockTag(text: string, nameStart, nameEnd: int): bool =
  ## Whether the tag name text[nameStart ..< nameEnd] is one of BlockTags, ignoring case: a hash probe
  ## instead of a pass over all of them (it runs for every tag of every text).
  let nameLen = nameEnd - nameStart
  if nameLen < 1 or nameLen > 10: return false
  let key = packedTagName(text, nameStart, nameEnd)
  var slot = blockSlot(key, nameLen)
  while BlockTable.names[slot] != 0:
    if BlockTable.keys[slot] == key:
      let name = BlockTags[int(BlockTable.names[slot]) - 1]
      # the key holds the first 8 bytes: a longer name still has to match in the rest
      if name.len == nameLen and (nameLen <= 8 or text.continuesWithLower(name, nameStart)):
        return true
    slot = (slot + 1) mod BlockSlots
  false

proc tagNameIn(text: string, nameStart, nameEnd: int, names: openArray[string], keys: openArray[uint64]): string =
  ## The entry of `names` (lowercase; `keys` their packedTagName) that the tag name text[nameStart ..< nameEnd] is,
  ## ignoring case; "" if none.
  let key = packedTagName(text, nameStart, nameEnd)
  for index, name in names:
    if keys[index] == key and name.len == nameEnd - nameStart and text.continuesWithLower(name, nameStart): return name
  ""

proc addNumericEntity(output: var string, entityName: string): bool =
  ## Appends the character of "#8364" / "#x20AC"; false: no number or no such character.
  try:
    let codePoint = if entityName.len > 2 and (entityName[1] == 'x' or entityName[1] == 'X'):
                       parseHexInt(entityName[2 .. ^1])
                     else:
                       parseInt(entityName[1 .. ^1])
    # A codePoint outside the valid Unicode scalar range (or a
    # surrogate half) would make `Rune(codePoint)` raise a
    # RangeDefect -- a Defect, not a CatchableError, so it can't
    # be caught below and would crash the whole process. Bounds-
    # check first and fall through to literal text instead, same
    # as any other unparseable entity.
    if codePoint in 0 .. 0x10FFFF and codePoint notin 0xD800 .. 0xDFFF:
      output.add(Rune(codePoint).toUTF8())
      result = true
  except ValueError:
    discard

proc addEntity(output: var string, entityName: string): bool =
  ## Appends what `entityName` (without '&' and ';') stands for; false: unknown, it stays literal text.
  case entityName
  of "amp": output.add('&')
  of "lt": output.add('<')
  of "gt": output.add('>')
  of "quot": output.add('"')
  of "apos": output.add('\'')
  of "nbsp": output.add(' ')
  else:
    for (namedEntity, replacement) in NamedEntities:
      if entityName == namedEntity:
        output.add(replacement)
        return true
    return entityName.len > 1 and entityName[0] == '#' and output.addNumericEntity(entityName)
  true

proc decodeEntities(text: string): string =
  result = newStringOfCap(text.len)
  var pos = 0
  while pos < text.len:
    if text[pos] == '&':
      let semicolonPos = text.find(';', pos + 1, min(pos + 12, text.len - 1))
      if semicolonPos > pos and result.addEntity(text[pos + 1 ..< semicolonPos]):
        pos = semicolonPos + 1
        continue
      result.add(text[pos])
      inc pos
    else:
      # text up to the next '&' goes over in one piece
      var nextAmpersandPos = text.findChar('&', pos + 1)
      if nextAmpersandPos < 0: nextAmpersandPos = text.len
      result.addRange(text, pos, nextAmpersandPos - 1)
      pos = nextAmpersandPos

const IsWhitespace = block:
  var table: array[256, uint8]
  for character in Whitespace: table[ord(character)] = 1
  table

func isThreeByteSpace(firstByte, secondByte, thirdByte: char): bool =
  (firstByte == '\xE1' and secondByte == '\x9A' and thirdByte == '\x80') or            # U+1680
    (firstByte == '\xE2' and secondByte == '\x80' and thirdByte in {'\x80' .. '\x8A', '\xA8', '\xA9', '\xAF'}) or  # U+2000..200A, 2028, 2029, 202F
    (firstByte == '\xE2' and secondByte == '\x81' and thirdByte == '\x9F') or            # U+205F
    (firstByte == '\xE3' and secondByte == '\x80' and thirdByte == '\x80')               # U+3000

func unicodeSpaceAt(text: string, startPos: int): int =
  ## Byte length of the Unicode space (the runes unicode.strip removes) that starts at `startPos`, 0 if none.
  let remainingBytes = text.len - startPos
  let firstByte = text[startPos]
  if firstByte in {'\t' .. '\r', ' '}: return 1
  if firstByte == '\xC2' and remainingBytes >= 2 and text[startPos + 1] in {'\x85', '\xA0'}: return 2
  if remainingBytes >= 3 and isThreeByteSpace(firstByte, text[startPos + 1], text[startPos + 2]): return 3
  0

proc stripUnicodeSpaces(text: string): string =
  ## What unicode.strip(text) returns, but for any bytes: unicode.strip raises an IndexDefect or
  ## RangeDefect (not a CatchableError, so nothing downstream catches it) on invalid UTF-8 at either
  ## end -- a feed with one stray 0xFF byte could end the process. Here such a byte is not a space.
  var contentStart = 0
  while contentStart < text.len:
    let spaceLen = unicodeSpaceAt(text, contentStart)
    if spaceLen == 0: break
    contentStart += spaceLen
  var contentEnd = text.len   # one past the last byte kept
  while contentEnd > contentStart:
    # the spaces are 1 to 3 bytes long; the shortest fitting match ending at `contentEnd` wins
    var spaceLen = 0
    for candidateLen in 1 .. min(3, contentEnd - contentStart):
      if unicodeSpaceAt(text, contentEnd - candidateLen) == candidateLen:
        spaceLen = candidateLen
        break
    if spaceLen == 0: break
    contentEnd -= spaceLen
  text[contentStart ..< contentEnd]

{.push checks: off.}
proc copyWord(text: string, output: var string, readPos, writeCount: var int) {.inline.} =
  ## Copies up to the next byte <= 0x20, eight bytes per step.
  const lowBitOfEachByte = 0x0101010101010101'u64
  const highBitOfEachByte = 0x8080808080808080'u64
  while readPos + 8 <= text.len:
    var eightBytes: uint64
    copyMem(addr eightBytes, unsafeAddr text[readPos], 8)
    let controlBytes = (eightBytes - lowBitOfEachByte * 0x21'u64) and not eightBytes and highBitOfEachByte  # lowest set bit = first byte < 0x21 (little endian)
    copyMem(addr output[writeCount], addr eightBytes, 8)  # the bytes after the first low one are overwritten later
    if controlBytes != 0:
      let runLen = countTrailingZeroBits(controlBytes) div 8
      writeCount += runLen
      readPos += runLen
      return
    writeCount += 8
    readPos += 8
  while readPos < text.len and text[readPos].ord > 0x20:
    output[writeCount] = text[readPos]
    inc writeCount
    inc readPos
{.pop.}

proc trimEnds(text: var string) =
  ## What collapseWhitespace leaves at the ends: one space at the back, Unicode spaces (no-break space, ...) at either.
  if text.len > 0 and text[^1] == ' ': text.setLen(text.len - 1)
  if text.len > 0 and (text[0].ord >= 0x80 or text[^1].ord >= 0x80):   # each Unicode space starts with a byte >= 0x80
    text = stripUnicodeSpaces(text)

proc collapseWhitespace(text: string): string =
  ## Every whitespace run becomes one space, none at either end (as strip() would leave it).
  result = newString(text.len)
  var writeCount = 0
  var readPos = 0
  # Eight bytes per step through the runs of non-whitespace (copyWord): a byte below 0x21 may be whitespace and is looked
  # at alone. Checks are off (`for character in text` asserts the length on every step, which costs ~3 ns per byte in a
  # -d:release build): writeCount never passes readPos, so a word written at writeCount stays inside the string.
  {.push checks: off.}
  while readPos < text.len:
    text.copyWord(result, readPos, writeCount)
    if readPos >= text.len: break
    let character = text[readPos]
    if IsWhitespace[ord(character)] != 0:
      while readPos < text.len and IsWhitespace[ord(text[readPos])] != 0: inc readPos
      if writeCount > 0:
        result[writeCount] = ' '
        inc writeCount
    else:   # another control character: kept as it is
      result[writeCount] = character
      inc writeCount
      inc readPos
  {.pop.}
  result.setLen(writeCount)
  result.trimEnds()

proc cutUtf8*(text: string, maxBytes: int): string =
  ## `text` cut to at most `maxBytes` bytes without splitting a UTF-8 character.
  if text.len <= maxBytes: return text
  var cutPos = maxBytes
  while cutPos > 0 and (text[cutPos].ord and 0xC0) == 0x80: dec cutPos
  text[0 ..< cutPos]

proc cleanImageUrl*(url: string): string =
  ## Accepts plain http(s) URLs (protocol-relative ones get https:), not SVG, not absurdly long.
  let trimmed = url.strip()
  let lowered = trimmed.toLowerAscii()
  if trimmed.len == 0 or trimmed.len > 2000 or lowered.endsWith(".svg"): return ""
  if trimmed.startsWith("//"): "https:" & trimmed
  elif lowered.startsWith("http://") or lowered.startsWith("https://"): trimmed
  else: ""

proc srcUrl(html: string, tagStart, tagEnd: int): string =
  ## The quoted `src` of the tag in html[tagStart .. tagEnd] as an http(s) URL, "" if it has none.
  var srcAttrPos = html.findLower("src=", tagStart)
  while srcAttrPos > 0 and srcAttrPos < tagEnd and html[srcAttrPos - 1] notin Whitespace:
    srcAttrPos = html.findLower("src=", srcAttrPos + 1)  # data-src= and the like are not the src attribute
  if srcAttrPos < 0 or srcAttrPos >= tagEnd or srcAttrPos + 5 >= html.len: return ""
  let quote = html[srcAttrPos + 4]
  if quote notin {'"', '\''}: return ""
  let valueEnd = html.find(quote, srcAttrPos + 5)
  if valueEnd <= srcAttrPos + 5 or valueEnd > tagEnd: return ""
  let url = html[srcAttrPos + 5 ..< valueEnd].strip()
  if url.startsWith("//"): "https:" & url
  elif url.startsWith("http://") or url.startsWith("https://"): url
  else: ""

proc firstImageSrc*(html: string): string =
  ## `src` of the first <img> tag in raw HTML ("" if none or not a plain URL). Protocol-relative
  ## URLs get https:; data: URIs are ignored.
  var tagStart = html.findLower("<img")
  while tagStart >= 0:
    let tagEnd = html.findChar('>', tagStart)
    if tagEnd < 0: return ""
    let url = html.srcUrl(tagStart, tagEnd)
    if url.len > 0: return url
    tagStart = html.findLower("<img", tagEnd)
  ""

const TextSlack = 64   ## how far past `stopAt` stripTags copies a long run of text

proc skippedBodyEnd(raw, tagName: string, bodyStart: int): int =
  ## Index after the closing tag of a <script> / <style> whose body starts at `bodyStart`, -1 if there is none.
  let closeTagPos = raw.findLower("</" & tagName, bodyStart)
  if closeTagPos < 0: return -1
  let closeTagEnd = raw.findChar('>', closeTagPos)
  if closeTagEnd >= 0: closeTagEnd + 1 else: raw.len

proc skipMarkup(raw: string, pos: var int, stripped: var string): bool =
  ## Moves `pos` past the tag or comment that starts there ('<'), a <script> / <style> with its body; a '<' that starts
  ## none is text. False: nothing is left to do, the rest of `raw` was dropped or taken as text.
  if raw.continuesWith("<!--", pos):
    let commentEnd = raw.find("-->", pos + 4)
    if commentEnd < 0: return false # unterminated comment: drop the rest rather than guess
    pos = commentEnd + 3
    return true

  let isClosing = pos + 1 < raw.len and raw[pos+1] == '/'
  let nameStart = if isClosing: pos + 2 else: pos + 1
  let nameEnd = tagNameEnd(raw, nameStart)
  if nameEnd == nameStart and not (pos + 1 < raw.len and raw[pos+1] in {'!', '?'}):
    # "a < b": no tag name follows, so this is text, not markup
    stripped.add('<')
    inc pos
    return true
  let tagClosePos = raw.findChar('>', pos + 1)
  if tagClosePos < 0:
    # No closing '>' anywhere ahead -- treat the rest as literal text.
    stripped.add(raw[pos .. ^1])
    return false

  let skippedTagName = if isClosing: "" else: raw.tagNameIn(nameStart, nameEnd, SkippedBodyTags, SkippedBodyKeys)
  if skippedTagName.len > 0:
    pos = raw.skippedBodyEnd(skippedTagName, tagClosePos + 1)
    return pos >= 0 # unterminated <script>/<style>: drop the rest

  if raw.isBlockTag(nameStart, nameEnd): stripped.add(' ')
  pos = tagClosePos + 1
  true

proc takeText(raw: string, pos: var int, stripped: var string, stopAt: int): bool =
  ## Text up to the next '<' goes over in one piece. False: only its head did, `stopAt` is reached.
  var textEnd = raw.findChar('<', pos + 1)
  if textEnd < 0: textEnd = raw.len
  if stopAt > 0 and stripped.len + (textEnd - pos) > stopAt + TextSlack:
    # a long run of text: only what is wanted (plus some slack) goes over; the caller treats the
    # head like any other that was cut early, so the rest of the run is not worked through
    stripped.addRange(raw, pos, pos + stopAt + TextSlack - stripped.len - 1)
    return false
  stripped.addRange(raw, pos, textEnd - 1)
  pos = textEnd
  true

proc stripTags(raw: string, stopAt: int): tuple[text: string, complete: bool] =
  ## The tag-stripping pass of sanitizeToPlainText. With `stopAt` > 0 it ends early, between two
  ## pieces of markup or text, once that much text is collected (`complete` is then false).
  var stripped = newStringOfCap(if stopAt > 0: min(raw.len, stopAt + 4096) else: raw.len)
  var pos = 0
  while pos < raw.len:
    if stopAt > 0 and stripped.len >= stopAt:
      return (stripped, false)
    if raw[pos] == '<':
      if not raw.skipMarkup(pos, stripped): break
    elif not raw.takeText(pos, stripped, stopAt): return (stripped, false)
  (stripped, true)

proc htmlToText*(raw: string): string =
  ## Tags removed and entities decoded, but spaces and line breaks kept as they are (for <pre>).
  decodeEntities(stripTags(raw, 0).text)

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

proc attrValueAt(tag: string, afterEquals: int): string =
  ## The quoted or unquoted value that follows an attribute's '='.
  var valuePos = afterEquals
  while valuePos < tag.len and tag[valuePos] == ' ': inc valuePos
  if valuePos >= tag.len: return ""
  if tag[valuePos] in {'"', '\''}:
    let closingQuotePos = tag.find(tag[valuePos], valuePos + 1)
    return if closingQuotePos > valuePos: decodeEntities(tag[valuePos + 1 ..< closingQuotePos]).strip() else: ""
  var valueEnd = valuePos
  while valueEnd < tag.len and tag[valueEnd] notin Whitespace + {'>'}: inc valueEnd
  decodeEntities(tag[valuePos ..< valueEnd]).strip()

proc attrValue*(tag, name: string): string =
  ## Value of the attribute `name` inside one tag ("" if absent): either quote style, or unquoted;
  ## HTML entities decoded.
  let lowered = tag.toLowerAscii()
  var searchPos = 0
  while true:
    let namePos = lowered.find(name, searchPos)
    if namePos < 0: return ""
    var valuePos = namePos + name.len
    while valuePos < tag.len and tag[valuePos] == ' ': inc valuePos
    if (namePos == 0 or tag[namePos - 1] in Whitespace) and valuePos < tag.len and tag[valuePos] == '=':
      return attrValueAt(tag, valuePos + 1)
    searchPos = namePos + 1

proc resolveImageUrl(url, pageUrl: string): string =
  ## Absolute and protocol-relative URLs as they are; relative ones are resolved against the page.
  result = cleanImageUrl(url)
  if result.len > 0 or url.strip().len == 0: return
  try:
    result = cleanImageUrl($combine(parseUri(pageUrl), parseUri(url.strip())))
  except ValueError:
    result = ""

proc metaImages(head: string): array[5, string] =
  ## The content of the <meta> image tags, in the order findPageImage prefers them.
  const imageKeys = ["og:image", "og:image:secure_url", "og:image:url", "twitter:image", "twitter:image:src"]
  var tagPos = head.findLower("<meta")
  while tagPos >= 0:
    let tagEnd = head.findChar('>', tagPos)
    if tagEnd < 0: break
    let tag = head[tagPos .. tagEnd]
    var key = attrValue(tag, "property").toLowerAscii()
    if key.len == 0: key = attrValue(tag, "name").toLowerAscii()
    let keyIndex = imageKeys.find(key)
    if keyIndex >= 0 and result[keyIndex].len == 0: result[keyIndex] = attrValue(tag, "content")
    tagPos = head.findLower("<meta", tagEnd)

proc linkedImage(head, pageUrl: string): string =
  ## The first usable <link rel="image_src" href=...>, "" if none.
  var tagPos = head.findLower("<link")
  while tagPos >= 0:
    let tagEnd = head.findChar('>', tagPos)
    if tagEnd < 0: break
    let tag = head[tagPos .. tagEnd]
    if attrValue(tag, "rel").toLowerAscii() == "image_src":
      let url = resolveImageUrl(attrValue(tag, "href"), pageUrl)
      if url.len > 0: return url
    tagPos = head.findLower("<link", tagEnd)

proc findPageImage*(html, pageUrl: string): string =
  ## The article's lead image from its page: og:image, og:image:secure_url, og:image:url, twitter:image,
  ## twitter:image:src (in this priority, <meta property|name=... content=...>), else
  ## <link rel="image_src" href=...>. Only the <head> is looked at. "" if there is none.
  let headEnd = html.findLower("</head>")
  let head = if headEnd >= 0: html[0 ..< headEnd] else: html
  for candidate in metaImages(head):
    let url = resolveImageUrl(candidate, pageUrl)
    if url.len > 0: return url
  linkedImage(head, pageUrl)

proc findFeedLink*(html: string): string =
  ## Feed autodiscovery: the href of the first <link rel="alternate" type="application/rss+xml |
  ## atom+xml | feed+json"> of an HTML page, as written (may be relative). "" if the page advertises none.
  var tagPos = html.findLower("<link")
  while tagPos >= 0:
    let tagEnd = html.findChar('>', tagPos)
    if tagEnd < 0: break
    let tag = html[tagPos .. tagEnd]
    let typeAttr = attrValue(tag, "type").toLowerAscii()
    if "alternate" in attrValue(tag, "rel").toLowerAscii() and
       typeAttr in ["application/rss+xml", "application/atom+xml", "application/feed+json"]:
      let href = attrValue(tag, "href")
      if href.len > 0: return href
    tagPos = html.findLower("<link", tagEnd)
  ""
