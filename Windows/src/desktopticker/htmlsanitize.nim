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

proc tagNameAt(s: string, start: int): string =
  ## Reads an ASCII tag name (letters/digits/-) starting at `start` (just
  ## after '<' or '</'). Returns "" if there isn't one there.
  var i = start
  while i < s.len and (s[i].isAlphaAscii() or s[i].isDigit() or s[i] == '-'):
    inc i
  s[start ..< i].toLowerAscii()

proc decodeEntities(s: string): string =
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let semiIdx = s.find(';', i + 1, min(i + 12, s.len - 1))
      if semiIdx > i:
        let name = s[i + 1 ..< semiIdx]
        case name
        of "amp": result.add('&'); i = semiIdx + 1; continue
        of "lt": result.add('<'); i = semiIdx + 1; continue
        of "gt": result.add('>'); i = semiIdx + 1; continue
        of "quot": result.add('"'); i = semiIdx + 1; continue
        of "apos": result.add('\''); i = semiIdx + 1; continue
        of "nbsp": result.add(' '); i = semiIdx + 1; continue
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
                i = semiIdx + 1
                continue
            except ValueError:
              discard
      result.add(s[i])
      inc i
    else:
      result.add(s[i])
      inc i

proc collapseWhitespace(s: string): string =
  result = newStringOfCap(s.len)
  var lastWasSpace = false
  for ch in s:
    if ch in Whitespace:
      if not lastWasSpace:
        result.add(' ')
      lastWasSpace = true
    else:
      result.add(ch)
      lastWasSpace = false
  result = result.strip()

proc sanitizeToPlainText*(raw: string): string =
  ## Strips ALL tags (dropping <script>/<style> bodies and HTML comments
  ## entirely), decodes common entities, and collapses whitespace. An
  ## unterminated '<' (no following '>' before the end of input) is treated
  ## as literal text from that point on rather than silently swallowed, so
  ## one malformed snippet can't eat the rest of a feed item's content.
  var stripped = newStringOfCap(raw.len)
  var i = 0
  while i < raw.len:
    if raw[i] == '<':
      if raw.len - i >= 4 and raw[i+1] == '!' and raw[i+2] == '-' and raw[i+3] == '-':
        let closeIdx = raw.find("-->", i + 4)
        if closeIdx < 0:
          break # unterminated comment: drop the rest rather than guess
        i = closeIdx + 3
        continue

      let isClosing = i + 1 < raw.len and raw[i+1] == '/'
      let nameStart = if isClosing: i + 2 else: i + 1
      let name = tagNameAt(raw, nameStart)
      let gtIdx = raw.find('>', i + 1)
      if gtIdx < 0:
        # No closing '>' anywhere ahead -- treat the rest as literal text.
        stripped.add(raw[i .. ^1])
        break

      if name in SkippedBodyTags and not isClosing:
        let closeTag = "</" & name
        let closeIdx = raw.toLowerAscii().find(closeTag, gtIdx + 1)
        if closeIdx < 0:
          break # unterminated <script>/<style>: drop the rest
        let afterClose = raw.find('>', closeIdx)
        i = if afterClose >= 0: afterClose + 1 else: raw.len
        continue

      i = gtIdx + 1
    else:
      stripped.add(raw[i])
      inc i

  collapseWhitespace(decodeEntities(stripped))
