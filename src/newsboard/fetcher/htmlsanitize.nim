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

import std/[strutils, unicode]

const SkippedBodyTags = ["script", "style"]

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

proc firstImageSrc*(html: string): string =
  ## `src` of the first <img> tag in raw HTML ("" if none or not a plain URL). Protocol-relative
  ## URLs get https:; data: URIs are ignored.
  let lowered = html.toLowerAscii()
  var tagStart = lowered.find("<img")
  while tagStart >= 0:
    let tagEnd = lowered.find('>', tagStart)
    if tagEnd < 0: return ""
    let srcAt = lowered.find("src=", tagStart)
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
      let gtIdx = raw.find('>', pos + 1)
      if gtIdx < 0:
        # No closing '>' anywhere ahead -- treat the rest as literal text.
        stripped.add(raw[pos .. ^1])
        break

      if name in SkippedBodyTags and not isClosing:
        let closeTag = "</" & name
        let closeIdx = raw.toLowerAscii().find(closeTag, gtIdx + 1)
        if closeIdx < 0:
          break # unterminated <script>/<style>: drop the rest
        let afterClose = raw.find('>', closeIdx)
        pos = if afterClose >= 0: afterClose + 1 else: raw.len
        continue

      pos = gtIdx + 1
    else:
      stripped.add(raw[pos])
      inc pos

  collapseWhitespace(decodeEntities(stripped))
