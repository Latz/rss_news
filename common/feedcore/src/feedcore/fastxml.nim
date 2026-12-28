## Fast tree builder for well-formed feed bodies, producing the same XmlNode tree as
## std/xmlparser (minus one thing: adjacent text pieces, e.g. "a &amp; b", come out as one
## text node instead of several; every reader here concatenates them anyway).
##
## The stdlib parser appends token text one character at a time, and a body with escaped
## HTML (&lt;p&gt;...) turns into thousands of tiny nodes. This one scans the string by
## index, copies text in slices and merges adjacent text.
##
## It only handles documents the stdlib parser would accept without a single error.
## Anything else (malformed markup, NUL bytes, unquoted attributes, bare ampersands, ...)
## makes `parseXmlFast` return nil so the caller can run the stdlib parser, which keeps
## the exact error messages and its leniency for the rest.

import std/[xmltree, strtabs, strutils, parseutils, unicode]

const
  NameStartChars = {'A'..'Z', 'a'..'z', '_', ':', '\128'..'\255'}
  NameChars = NameStartChars + {'0'..'9', '.', '-'}
  WhitespaceChars = {' ', '\t', '\r', '\n'}
  MaxElementDepth = 400

type EntityResult = enum entityInvalid, entityDecodedText, entityNamed

proc charAtOrNul(source: string, index: int): char {.inline.} =
  if index < source.len: source[index] else: '\0'

proc skipWhitespace(source: string, pos: var int) {.inline.} =
  while pos < source.len and source[pos] in WhitespaceChars: inc pos

proc scanName(source: string, pos: var int): string =
  ## "" when no name starts at pos
  let sourceLen = source.len
  var nameEnd = pos
  if nameEnd >= sourceLen or source[nameEnd] notin NameStartChars: return ""
  inc nameEnd
  while nameEnd < sourceLen and source[nameEnd] in NameChars: inc nameEnd
  result = source[pos ..< nameEnd]
  pos = nameEnd

proc findTerminator(source: string, first, second, third: char, startPos: int): int =
  ## index of the first `first second third` (second and third may repeat first) at or after
  ## startPos, -1 if none; a memchr hop per candidate, strutils.find(string) would build a
  ## skip table on every call
  var candidate = startPos
  while true:
    candidate = source.find(first, candidate)
    if candidate < 0 or candidate + 2 >= source.len: return -1
    if source[candidate + 1] == second and source[candidate + 2] == third: return candidate
    inc candidate

proc findProcessingInstructionEnd(source: string, startPos: int): int =
  ## index of the "?" of the first "?>" at or after startPos, -1 if none
  var candidate = startPos
  while true:
    candidate = source.find('?', candidate)
    if candidate < 0 or candidate + 1 >= source.len: return -1
    if source[candidate + 1] == '>': return candidate
    inc candidate

proc addWithNormalizedNewlines(target: var string, source: string, fromPos, untilPos: int) =
  ## appends source[fromPos ..< untilPos], CR LF and lone CR becoming LF
  if untilPos <= fromPos: return
  if source.find('\r', fromPos, untilPos - 1) < 0:
    let oldLen = target.len
    target.setLen(oldLen + untilPos - fromPos)
    copyMem(addr target[oldLen], unsafeAddr source[fromPos], untilPos - fromPos)
    return
  var pos = fromPos
  while pos < untilPos:
    let currentChar = source[pos]
    if currentChar == '\r':
      target.add '\n'
      if pos + 1 < untilPos and source[pos + 1] == '\n': inc pos
    else:
      target.add currentChar
    inc pos

proc sliceWithNormalizedNewlines(source: string, fromPos, untilPos: int): string =
  if untilPos <= fromPos: return ""
  if source.find('\r', fromPos, untilPos - 1) < 0: return source[fromPos ..< untilPos]
  result = newStringOfCap(untilPos - fromPos)
  addWithNormalizedNewlines(result, source, fromPos, untilPos)

proc parseCharacterNumber(source: string, pos: var int, decoded: var string): bool =
  ## pos just behind "&#"; false unless 1 to 8 digits follow
  let isHex = charAtOrNul(source, pos) == 'x'
  if isHex: inc pos
  let digitChars = if isHex: HexDigits else: Digits
  let digitsStart = pos
  while charAtOrNul(source, pos) in digitChars: inc pos
  if pos - digitsStart notin 1 .. 8: return false
  var codePoint = 0
  if isHex: discard parseHex(source, codePoint, digitsStart, pos - digitsStart)
  else:
    for index in digitsStart ..< pos: codePoint = codePoint * 10 + (ord(source[index]) - ord('0'))
  if codePoint > high(int32): return false   # no Rune: the conversion would end the program
  decoded.add toUTF8(Rune(codePoint))
  true

proc isAt(source: string, pos: int, name: static string): bool {.inline.} =
  ## strutils.continuesWith, unrolled: escaped HTML is mostly entities, this shows in the parse time
  for offset in 0 ..< name.len:
    if charAtOrNul(source, pos + offset) != name[offset]: return false
  true

proc decodePredefinedEntity(source: string, pos: var int, decoded: var string): bool {.inline.} =
  ## pos just behind the '&'; stops at the ';'
  template decode(name: static string, character: char) =
    if isAt(source, pos, name):
      decoded.add character
      inc pos, name.len - 1
      return true
  decode("lt;", '<')
  decode("gt;", '>')
  decode("amp;", '&')
  decode("quot;", '"')
  decode("apos;", '\'')

proc parseEntity(source: string, pos: var int, decoded: var string): EntityResult =
  ## source[pos] == '&'. Mirrors parsexml.parseEntity; for entityNamed `decoded` only gets
  ## the name.
  var entityPos = pos + 1
  result = entityDecodedText
  if charAtOrNul(source, entityPos) == '#':
    inc entityPos
    if not parseCharacterNumber(source, entityPos, decoded): return entityInvalid
  elif not decodePredefinedEntity(source, entityPos, decoded):
    let entityName = scanName(source, entityPos)
    if entityName.len == 0: return entityInvalid
    if charAtOrNul(source, entityPos) == ';':
      result = entityNamed
    else:
      decoded.add '&'
    decoded.add entityName
  if charAtOrNul(source, entityPos) == ';': inc entityPos
  pos = entityPos

proc plainValueEnd(source: string, startPos: int, quote: char): int =
  ## index of the closing quote when the value can be copied as it is, else -1
  result = startPos
  var previousChar = ' '
  while result < source.len and source[result] != quote:
    let currentChar = source[result]
    if currentChar in {'&', '\t', '\r', '\n'} or (currentChar == ' ' and previousChar == ' '): return -1
    previousChar = currentChar
    inc result
  if result >= source.len or previousChar == ' ': return -1

proc parseAttrValue(source: string, pos: var int, quote: char, value: var string): bool =
  ## source[pos] is the first character after the opening quote. Same value rules as the
  ## stdlib: runs of white space collapse to one space and are dropped at the end (Nim up to
  ## 2.4.0 turned "a /b" into "a/ b"; that bug is not copied).
  let plainEnd = plainValueEnd(source, pos, quote)
  if plainEnd >= 0:
    value = source[pos ..< plainEnd]
    pos = plainEnd + 1
    return true
  var hasPendingSpace = false
  while pos < source.len:
    let currentChar = source[pos]
    if currentChar in WhitespaceChars:
      hasPendingSpace = true
      inc pos
      continue
    if currentChar == quote:
      inc pos
      return true
    if hasPendingSpace: value.add ' '
    hasPendingSpace = false
    if currentChar == '&':
      if parseEntity(source, pos, value) == entityInvalid: return false
    else:
      value.add currentChar
      inc pos

proc skipDeclaration(document: string, pos: var int): bool =
  ## pos at "<!": skips a doctype-style declaration with nested <...>; false when unterminated
  var unclosedBrackets = 0
  var declarationPos = pos + 2
  while true:
    if declarationPos >= document.len: return false
    let declarationChar = document[declarationPos]
    if declarationChar == '<': inc unclosedBrackets
    elif declarationChar == '>':
      if unclosedBrackets <= 0: break
      dec unclosedBrackets
    inc declarationPos
  pos = declarationPos + 1
  true

proc skipInstruction(document: string, pos: var int): bool =
  ## pos at "<?"; false when it has no name or no end
  inc pos, 2
  if scanName(document, pos).len == 0: return false
  let instructionEnd = findProcessingInstructionEnd(document, pos)
  if instructionEnd < 0: return false
  pos = instructionEnd + 2
  true

proc skipPrologDeclaration(document: string, pos: var int): bool =
  ## pos at "<!": a comment or the doctype; CDATA has no place before the root
  if document.continuesWith("[CDATA[", pos + 2): return false
  if not document.continuesWith("--", pos + 2): return skipDeclaration(document, pos)
  let commentEnd = findTerminator(document, '-', '-', '>', pos + 4)
  if commentEnd < 0: return false
  pos = commentEnd + 3
  true

proc skipProlog(document: string, pos: var int): bool =
  ## white space, comments, processing instructions, doctype, up to the root start tag; false when
  ## the document has to go to the stdlib parser
  while true:
    skipWhitespace(document, pos)
    if charAtOrNul(document, pos) != '<': return false
    let next = charAtOrNul(document, pos + 1)
    if next notin {'?', '!', '/'}: return true
    let skipped = if next == '?': skipInstruction(document, pos)
                  else: next == '!' and skipPrologDeclaration(document, pos)
    if not skipped: return false

proc parseAttribute(document: string, pos: var int, attributes: StringTableRef): bool =
  ## name = "value" and the white space behind it
  let attributeName = scanName(document, pos)
  if attributeName.len == 0: return false
  skipWhitespace(document, pos)
  if charAtOrNul(document, pos) != '=': return false
  inc pos
  skipWhitespace(document, pos)
  let quoteChar = charAtOrNul(document, pos)
  if quoteChar notin {'"', '\''}: return false
  inc pos
  var attributeValue = ""
  result = parseAttrValue(document, pos, quoteChar, attributeValue)
  if result:
    attributes[attributeName] = attributeValue
    skipWhitespace(document, pos)

proc parseStartTag(document: string, pos: var int, element: var XmlNode, isEmptyElement: var bool): bool =
  ## pos just behind the '<'; false when the tag is not plain well-formed markup
  let elementName = scanName(document, pos)
  if elementName.len == 0: return false
  element = newElement(elementName)
  skipWhitespace(document, pos)
  if charAtOrNul(document, pos) in NameStartChars:
    let attributes = newStringTable()
    while charAtOrNul(document, pos) notin {'>', '/'}:
      if not parseAttribute(document, pos, attributes): return false
    element.attrs = attributes
  isEmptyElement = charAtOrNul(document, pos) == '/'
  if isEmptyElement: inc pos
  if charAtOrNul(document, pos) != '>': return false
  inc pos
  true

type TreeState = object
  pos: int
  rootElement: XmlNode
  openElements: seq[XmlNode]
  pendingText: string     # text collected since the last non-text token
  nextTagStart: int       # position of the next '<' after pos, -1 when not looked up yet
  keepWhitespace: bool    # last token was text, an entity or a comment: white space after it is kept

# The steps below read one token at state.pos; false: the document has to go to the stdlib parser.
# {.inline.} on the ones that run per piece of text: without it the parse takes a third longer (-d:release).

proc flushPendingText(state: var TreeState) =
  if state.pendingText.len > 0:
    state.openElements[^1].add newText(move state.pendingText)
    state.pendingText = ""

proc closeElement(document: string, state: var TreeState): bool =
  flushPendingText(state)
  inc state.pos, 2
  let closingName = scanName(document, state.pos)
  if closingName.len == 0 or state.openElements.len == 0 or closingName != state.openElements[^1].tag: return false
  skipWhitespace(document, state.pos)
  if charAtOrNul(document, state.pos) != '>': return false
  inc state.pos
  discard state.openElements.pop()
  state.keepWhitespace = false
  true

proc addCData(document: string, state: var TreeState): bool =
  if state.openElements.len == 0: return false
  flushPendingText(state)
  let cdataEnd = findTerminator(document, ']', ']', '>', state.pos + 9)
  if cdataEnd < 0: return false
  state.openElements[^1].add newCData(sliceWithNormalizedNewlines(document, state.pos + 9, cdataEnd))
  state.pos = cdataEnd + 3
  state.keepWhitespace = false
  true

proc addComment(document: string, state: var TreeState): bool =
  flushPendingText(state)
  let commentEnd = findTerminator(document, '-', '-', '>', state.pos + 4)
  if commentEnd < 0: return false
  state.openElements[^1].add newComment(sliceWithNormalizedNewlines(document, state.pos + 4, commentEnd))
  state.pos = commentEnd + 3
  # Nim >= 2.4 drops the white space right after a comment, older stdlibs keep it
  state.keepWhitespace = NimMajor == 2 and NimMinor < 4
  true

proc readDeclaration(document: string, state: var TreeState): bool =
  ## "<!": CDATA, comment or a declaration to skip
  if document.continuesWith("[CDATA[", state.pos + 2): return addCData(document, state)
  if document.continuesWith("--", state.pos + 2): return addComment(document, state)
  flushPendingText(state)
  state.keepWhitespace = false
  skipDeclaration(document, state.pos)

proc readInstruction(document: string, state: var TreeState): bool =
  flushPendingText(state)
  state.keepWhitespace = false
  skipInstruction(document, state.pos)

proc openElement(document: string, state: var TreeState): bool =
  flushPendingText(state)
  inc state.pos
  var element: XmlNode
  var isEmptyElement = false
  if not parseStartTag(document, state.pos, element, isEmptyElement): return false
  if state.openElements.len > 0: state.openElements[^1].add element
  else: state.rootElement = element
  if not isEmptyElement:
    if state.openElements.len >= MaxElementDepth: return false
    state.openElements.add element
  state.keepWhitespace = false
  true

proc readMarkup(document: string, state: var TreeState): bool =
  case charAtOrNul(document, state.pos + 1)
  of '/': closeElement(document, state)
  of '!': readDeclaration(document, state)
  of '?': readInstruction(document, state)
  else: openElement(document, state)

proc readWhitespace(document: string, state: var TreeState) {.inline.} =
  let whitespaceStart = state.pos
  skipWhitespace(document, state.pos)
  if state.keepWhitespace: addWithNormalizedNewlines(state.pendingText, document, whitespaceStart, state.pos)
  # a whitespace token, kept or dropped, is never followed by another one; the token that
  # follows decides again
  state.keepWhitespace = false

proc readEntity(document: string, state: var TreeState): bool {.inline.} =
  var entityText = ""
  case parseEntity(document, state.pos, entityText)
  of entityInvalid: return false
  of entityDecodedText: state.pendingText.add entityText
  of entityNamed:
    flushPendingText(state)
    state.openElements[^1].add newEntity(entityText)
  state.keepWhitespace = true
  true

proc readText(document: string, state: var TreeState): bool {.inline.} =
  if state.pos >= document.len: return false
  # memchr hops: a byte loop here dominates the whole parse. The next '<' is remembered
  # because text with many entities would otherwise rescan up to it after every one.
  if state.nextTagStart <= state.pos:
    state.nextTagStart = document.find('<', state.pos + 1)
    if state.nextTagStart < 0: state.nextTagStart = document.len
  var textEnd = state.nextTagStart
  if state.nextTagStart - state.pos > 1:
    let ampersandPos = document.find('&', state.pos + 1, state.nextTagStart - 1)
    if ampersandPos >= 0: textEnd = ampersandPos
  addWithNormalizedNewlines(state.pendingText, document, state.pos, textEnd)
  state.pos = textEnd
  state.keepWhitespace = true
  true

proc parseXmlFast*(document: string): XmlNode =
  ## nil: the caller has to use the stdlib parser for this document
  if document.len == 0 or '\0' in document: return nil
  var state = TreeState(nextTagStart: -1)
  if not skipProlog(document, state.pos): return nil
  while state.rootElement == nil or state.openElements.len > 0:   # skipProlog stopped at the root's start tag
    var isPlain = true
    case charAtOrNul(document, state.pos)
    of '<': isPlain = readMarkup(document, state)
    of ' ', '\t', '\r', '\n': readWhitespace(document, state)
    of '&': isPlain = readEntity(document, state)
    else: isPlain = readText(document, state)
    if not isPlain: return nil
  state.rootElement
