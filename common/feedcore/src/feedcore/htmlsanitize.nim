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

import std/[strutils, unicode, uri]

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

proc tagNameAt(text: string, start: int): string =
  ## Reads an ASCII tag name (letters/digits/-) starting at `start` (just
  ## after '<' or '</'). Returns "" if there isn't one there.
  var pos = start
  while pos < text.len and (text[pos].isAlphaAscii() or text[pos].isDigit() or text[pos] == '-'):
    inc pos
  text[start ..< pos].toLowerAscii()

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
      result.add(text[pos])
      inc pos

proc collapseWhitespace(text: string): string =
  result = newStringOfCap(text.len)
  var lastWasSpace = false
  for ch in text:
    if ch in Whitespace:
      if not lastWasSpace:
        result.add(' ')
      lastWasSpace = true
    else:
      result.add(ch)
      lastWasSpace = false
  result = result.strip()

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
  let lowered = html.toLowerAscii()
  var tagStart = lowered.find("<img")
  while tagStart >= 0:
    let tagEnd = lowered.find('>', tagStart)
    if tagEnd < 0: return ""
    var srcAt = lowered.find("src=", tagStart)
    while srcAt > 0 and srcAt < tagEnd and lowered[srcAt - 1] notin Whitespace:
      srcAt = lowered.find("src=", srcAt + 1)  # data-src= and the like are not the src attribute
    if srcAt >= 0 and srcAt < tagEnd and srcAt + 5 < html.len:
      let quote = html[srcAt + 4]
      if quote in {'"', '\''}:
        let valueEnd = html.find(quote, srcAt + 5)
        if valueEnd > srcAt + 5 and valueEnd <= tagEnd:
          let url = html[srcAt + 5 ..< valueEnd].strip()
          if url.startsWith("//"): return "https:" & url
          if url.startsWith("http://") or url.startsWith("https://"): return url
    tagStart = lowered.find("<img", tagEnd)
  ""

proc sanitizeToPlainText*(raw: string): string =
  ## Strips ALL tags (dropping <script>/<style> bodies and HTML comments
  ## entirely), decodes common entities, and collapses whitespace. An
  ## unterminated '<' (no following '>' before the end of input) is treated
  ## as literal text from that point on rather than silently swallowed, so
  ## one malformed snippet can't eat the rest of a feed item's content.
  var stripped = newStringOfCap(raw.len)
  var loweredRaw = ""  # computed once, on the first <script>/<style>
  var pos = 0
  while pos < raw.len:
    if raw[pos] == '<':
      if raw.len - pos >= 4 and raw[pos+1] == '!' and raw[pos+2] == '-' and raw[pos+3] == '-':
        let closeIdx = raw.find("-->", pos + 4)
        if closeIdx < 0:
          break # unterminated comment: drop the rest rather than guess
        pos = closeIdx + 3
        continue

      let isClosing = pos + 1 < raw.len and raw[pos+1] == '/'
      let nameStart = if isClosing: pos + 2 else: pos + 1
      let name = tagNameAt(raw, nameStart)
      if name.len == 0 and not (pos + 1 < raw.len and raw[pos+1] in {'!', '?'}):
        # "a < b": no tag name follows, so this is text, not markup
        stripped.add('<')
        inc pos
        continue
      let gtIdx = raw.find('>', pos + 1)
      if gtIdx < 0:
        # No closing '>' anywhere ahead -- treat the rest as literal text.
        stripped.add(raw[pos .. ^1])
        break

      if name in SkippedBodyTags and not isClosing:
        let closeTag = "</" & name
        if loweredRaw.len != raw.len: loweredRaw = raw.toLowerAscii()
        let closeIdx = loweredRaw.find(closeTag, gtIdx + 1)
        if closeIdx < 0:
          break # unterminated <script>/<style>: drop the rest
        let afterClose = raw.find('>', closeIdx)
        pos = if afterClose >= 0: afterClose + 1 else: raw.len
        continue

      if name in BlockTags: stripped.add(' ')
      pos = gtIdx + 1
    else:
      stripped.add(raw[pos])
      inc pos

  collapseWhitespace(decodeEntities(stripped))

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
  let headEnd = html.toLowerAscii().find("</head>")
  let head = if headEnd >= 0: html[0 ..< headEnd] else: html
  let lowered = head.toLowerAscii()
  const wanted = ["og:image", "og:image:secure_url", "og:image:url", "twitter:image", "twitter:image:src"]
  var found: array[5, string]
  var pos = lowered.find("<meta")
  while pos >= 0:
    let tagEnd = lowered.find('>', pos)
    if tagEnd < 0: break
    let tag = head[pos .. tagEnd]
    var key = attrValue(tag, "property").toLowerAscii()
    if key.len == 0: key = attrValue(tag, "name").toLowerAscii()
    let index = wanted.find(key)
    if index >= 0 and found[index].len == 0: found[index] = attrValue(tag, "content")
    pos = lowered.find("<meta", tagEnd)
  for candidate in found:
    let url = resolveImageUrl(candidate, pageUrl)
    if url.len > 0: return url
  pos = lowered.find("<link")
  while pos >= 0:
    let tagEnd = lowered.find('>', pos)
    if tagEnd < 0: break
    let tag = head[pos .. tagEnd]
    if attrValue(tag, "rel").toLowerAscii() == "image_src":
      let url = resolveImageUrl(attrValue(tag, "href"), pageUrl)
      if url.len > 0: return url
    pos = lowered.find("<link", tagEnd)
  ""

proc findFeedLink*(html: string): string =
  ## Feed autodiscovery: the href of the first <link rel="alternate" type="application/rss+xml |
  ## atom+xml | feed+json"> of an HTML page, as written (may be relative). "" if the page advertises none.
  let lowered = html.toLowerAscii()
  var pos = lowered.find("<link")
  while pos >= 0:
    let tagEnd = lowered.find('>', pos)
    if tagEnd < 0: break
    let tag = html[pos .. tagEnd]
    let kind = attrValue(tag, "type").toLowerAscii()
    if "alternate" in attrValue(tag, "rel").toLowerAscii() and
       kind in ["application/rss+xml", "application/atom+xml", "application/feed+json"]:
      let href = attrValue(tag, "href")
      if href.len > 0: return href
    pos = lowered.find("<link", tagEnd)
  ""
