## The links of the READ text: numbered while it is built, found again under a column, opened in the browser.
##
## Input:  the text with its link marks (numberLinks), a line and column of READ (linkAt), a link's number (openLink).
## Output: the text with "[n]" after each link and their addresses in shownLinks; the number there, 0 = none; the page opened.
import std/strutils
import fulltext
import win
import ../state/state
import storytext
import gettext_i18n

useDomain "feedmatrix"

proc isBareLink(content: string, position: int): bool =
  ## An http(s) address starts here, at the start of a word.
  ## Input:  content: the text; position: index into it
  ## Output: true: an address starts there
  (content.continuesWith("http://", position) or content.continuesWith("https://", position)) and
    (position == 0 or content[position - 1] in Whitespace + StyleMarks + {'(', '<', '"', '\''})

proc bareLinkEnd(content: string, start: int): int =
  ## Where the address ends; the punctuation after it does not belong to it.
  ## Input:  content: the text; start: where the address begins
  ## Output: the index after its last character
  result = start
  while result < content.len and content[result] notin Whitespace + StyleMarks + {'<', '>', '"'}: inc result
  while result > start and content[result - 1] in {'.', ',', ';', ':', '!', '?', ')', ']', '}', '\''}: dec result

proc lineEndAt(content: string, position: int): int =
  ## Where the line ends.
  ## Input:  content: the text; position: index into it
  ## Output: index of the line break, content.len = the last line
  let lineEnd = content.find('\n', position)
  if lineEnd < 0: content.len else: lineEnd

proc pageLink(index: int): string =
  ## The address of a link of the page text.
  ## Input:  index: counted from 0
  ## Output: the address, "" = unknown
  if index < loadedPageLinks.len: loadedPageLinks[index] else: ""

proc linkNumber(index: int): string =
  ## What follows the link in the text, nothing while its address is not known.
  ## Input:  index: index into shownLinks
  ## Output: "[n]" or ""
  if shownLinks[index].len > 0: "[" & $(index + 1) & "]" else: ""

proc numberLinks*(content: string): string =
  ## `content` with "[n]" after each link whose address is known: `7o` opens link 7 (shownLinks). A bare
  ## http(s) address in the text becomes a link too. Link marks have addresses only in the page text.
  ## Input:  content: the text with its marks
  ## Output: the text with the numbers; shownLinks
  let markAddresses = pageShown()
  shownLinks.setLen 0
  var open: seq[int]   # the links being read, innermost last
  var marks = 0        # link marks seen so far: the index into loadedPageLinks
  var position = 0
  var paragraphStart = true
  while position < content.len:
    let character = content[position]
    if paragraphStart and (content.continuesWith(ImageMarker, position) or character == PreMark):
      let stop = content.lineEndAt(position)   # a picture's address / code: as it is
      result.add content[position ..< stop]
      position = stop
      continue
    paragraphStart = character == '\n'
    if character == LinkOn:
      open.add shownLinks.len
      shownLinks.add(if markAddresses: pageLink(marks) else: "")
      inc marks
    elif character == LinkOff and open.len > 0:
      let linkIndex = open.pop
      result.add character
      result.add linkNumber(linkIndex)
      inc position
      continue
    elif open.len == 0 and content.isBareLink(position):
      let stop = content.bareLinkEnd(position)
      shownLinks.add content[position ..< stop]
      result.add LinkOn & content[position ..< stop] & LinkOff & "[" & $shownLinks.len & "]"
      position = stop
      continue
    result.add character
    inc position

proc openLinksAt(lineText: string, col: int): tuple[position, depth: int] =
  ## Where column `col` is in the line and how many links are open there; 0 also when the line is shorter.
  ## Input:  lineText: the line with its marks; col: the column
  ## Output: position: index into the line; depth: the number of open links
  var shown = 0
  while result.position < lineText.len:
    let character = lineText[result.position]
    if character == LinkOn: inc result.depth
    elif character == LinkOff: result.depth = max(0, result.depth - 1)
    elif character notin StyleMarks and (ord(character) and 0xC0) != 0x80:
      if shown == col: return
      inc shown
    inc result.position
  result.depth = 0

proc linkEnd(lineText: string, start: int, depth: var int): int =
  ## The mark that ends the outermost of the `depth` open links, -1 = not in this line.
  ## Input:  lineText: the line with its marks; start: index to begin at; depth: links open there
  ## Output: the mark's index; `depth` counted on to there
  for position in start ..< lineText.len:
    if lineText[position] == LinkOn: inc depth
    elif lineText[position] == LinkOff:
      dec depth
      if depth <= 0: return position
  -1

proc numberAfter(lineText: string, position: int): int =
  ## The n of a "[n]" right after `position`, 0 if there is none.
  ## Input:  lineText: the line; position: index of the link's end mark
  ## Output: the number, 0 = none
  let rest = lineText[position + 1 .. ^1]
  let close = rest.find(']')
  if rest.len > 2 and rest[0] == '[' and close > 1:
    result = try: parseInt(rest[1 ..< close]) except ValueError: 0

proc linkAt*(row, col: int): int =
  ## The number of the link shown at line `row` (of readWrapped), column `col`; 0 if there is none (or no address).
  ## Found from the "[n]" after the end of the link; a wrapped link continues on the next lines, which start with
  ## its marks again (and the indent of a list item).
  ## Input:  row: index into readWrapped; col: the column; both may be out of range
  ## Output: the number from 1 on, 0 = none
  if row notin 0 ..< readWrapped.len or readWrapped[row].key.len > 0 or col < 0: return 0
  var lineText = readWrapped[row].text
  var (position, depth) = openLinksAt(lineText, col)
  var line = row
  while depth > 0:   # to the end of the link
    let endMark = lineText.linkEnd(position, depth)
    if endMark >= 0: return lineText.numberAfter(endMark)
    inc line
    # past the text, at a header line or a blank one: the link was cut off
    if line >= readWrapped.len or readWrapped[line].key.len > 0 or readWrapped[line].text.len == 0: break
    lineText = readWrapped[line].text
    position = 0
    while position < lineText.len and (lineText[position] in StyleMarks or lineText[position] == ' '): inc position

proc openLink*(linkNumber: int) =
  ## `<linkNumber>o`: opens link linkNumber of the READ text in the browser.
  ## Input:  linkNumber: from 1 on
  ## Output: the browser opened, statusMessage
  if linkNumber in 1 .. shownLinks.len and shownLinks[linkNumber - 1].len > 0:
    openUrl(shownLinks[linkNumber - 1])
    statusMessage = tr("link $1", [$linkNumber])
  else: statusMessage = tr("no link $1", [$linkNumber])
