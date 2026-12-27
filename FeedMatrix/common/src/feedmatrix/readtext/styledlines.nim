## Text with style marks (bold, italic, underline, strike, code, link): wrapping, drawing, copying the marked part.
##
## Input:  a paragraph and a width in columns, a line with its place and colour, the marked rows and columns of the shared state.
## Output: the wrapped lines, each with the marks open at its start; the line drawn; the marked text without style marks.
import std/[strutils, times, sets, tables]
from std/unicode import runeLen, runes, toUTF8, toRunes, `$`
import fulltext
import gfx
from ../../../../../SignalGrid/common/src/types import fit, wrap
import ../state/state

proc listHang*(paragraph: string): int =
  ## The width of a paragraph's list or quote mark ("  1. ", "• ", "> "), 0 for ordinary text: its wrapped lines go under
  ## the text after the mark.
  ## Input:  paragraph: its text
  ## Output: characters
  var indent = 0
  while indent < paragraph.len and paragraph[indent] == ' ': inc indent
  if paragraph.continuesWith(QuoteMark, indent): return indent + QuoteMark.len
  if paragraph.continuesWith(Bullet, indent): return indent + 2   # "•" is one column, three bytes
  var digitEnd = indent
  while digitEnd < paragraph.len and paragraph[digitEnd] in Digits: inc digitEnd
  if digitEnd > indent and digitEnd - indent <= 3 and paragraph.continuesWith(". ", digitEnd): return digitEnd + 2

type StyleDepth = array[6, int]   # open bold, italic, underline, strike, code and link marks

proc markIndex(mark: char): tuple[style: int, on: bool] =
  ## What a style mark stands for.
  ## Input:  mark: one of StyleMarks
  ## Output: style: index into StyleDepth; on: it opens the style
  ((ord(mark) - ord(BoldOn)) div 2, (ord(mark) - ord(BoldOn)) mod 2 == 0)

proc applyMark(depth: var StyleDepth, mark: char) =
  ## Counts a style mark.
  ## Input:  depth: the open styles; mark: one of StyleMarks
  ## Output: `depth` after the mark
  let (style, on) = markIndex(mark)
  depth[style] = if on: depth[style] + 1 else: max(0, depth[style] - 1)

proc applyMarks(depth: var StyleDepth, text: string) =
  ## Counts all style marks of a text.
  ## Input:  depth: the open styles; text: the text
  ## Output: `depth` after the text
  for character in text:
    if character in StyleMarks: depth.applyMark(character)

proc visibleLen(text: string): int =
  ## The width of a text without its style marks.
  ## Input:  text: the text
  ## Output: characters
  result = text.runeLen
  for character in text:
    if character in StyleMarks: dec result

type StyledWrap = object
  lines: seq[string]   # the finished ones
  line: string
  width: int           # of `line`, its marks not counted
  depth: StyleDepth    # at the end of what was added so far

proc endLine(wrapped: var StyledWrap) =
  ## The next line starts with the marks of the styles still open.
  ## Input:  wrapped: the lines so far
  ## Output: `wrapped` with a new, empty line
  wrapped.lines.add wrapped.line
  wrapped.line = ""
  for style in 0 ..< wrapped.depth.len:
    for _ in 1 .. wrapped.depth[style]: wrapped.line.add char(ord(BoldOn) + 2 * style)
  wrapped.width = 0

proc addCutWord(wrapped: var StyledWrap, word: string, cols: int) =
  ## A word longer than a line: cut where the line is full.
  ## Input:  wrapped: the lines so far; word: the word with its marks; cols: characters that fit
  ## Output: `wrapped` with the word
  if wrapped.width > 0: wrapped.endLine()
  for rune in word.runes:
    let piece = rune.toUTF8
    wrapped.line.add piece
    if piece.len == 1 and piece[0] in StyleMarks:
      wrapped.depth.applyMark(piece[0])
      continue
    inc wrapped.width
    if wrapped.width == cols: wrapped.endLine()

proc addWord(wrapped: var StyledWrap, word: string, wordWidth, cols: int) =
  ## Adds a word that fits in a line, on a new line if there is no room.
  ## Input:  wrapped: the lines so far; word: the word with its marks; wordWidth: its width, 0 = only marks; cols: characters
  ##         that fit
  ## Output: `wrapped` with the word
  if wordWidth > 0:   # else marks between spaces: they stick to the text around them
    if wrapped.width > 0 and wrapped.width + 1 + wordWidth > cols: wrapped.endLine()
    if wrapped.width > 0:
      wrapped.line.add ' '
      inc wrapped.width
    wrapped.width += wordWidth
  wrapped.line.add word
  wrapped.depth.applyMarks(word)

proc wrapStyled*(text: string, cols: int): seq[string] =
  ## wrap() for a paragraph with style marks: the marks take no column, and every line starts with the marks of the
  ## styles still open at its start (each line is drawn on its own).
  ## Input:  text: the paragraph; cols: characters that fit
  ## Output: the lines, at least one for a text with marks
  if not text.contains(StyleMarks): return wrap(text, cols)
  var wrapped: StyledWrap
  for word in text.splitWhitespace():
    let wordWidth = visibleLen(word)
    if wordWidth > cols: wrapped.addCutWord(word, cols)
    else: wrapped.addWord(word, wordWidth, cols)
  result = move wrapped.lines
  if wrapped.width > 0 or result.len == 0: result.add wrapped.line

proc lineCells*(line: RLine): string =
  ## A READ line as its cells show it: without style marks, a label padded to KeyCols.
  ## Input:  line: the line
  ## Output: the text, one character per cell
  if line.key.len > 0: line.key.alignLeft(KeyCols) & line.text else: plainText(line.text)

proc setLineMark*() =
  ## `V`: the mark runs from the start of the first to the end of the last line between markAnchor and markCursor.
  ## Input:  none (markAnchor, markCursor)
  ## Output: markFrom, markTo
  let (first, last) = (min(markAnchor, markCursor), max(markAnchor, markCursor))
  markFrom = (first, 0)
  markTo = (last, lineCells(readWrapped[last]).runeLen)

proc markedText*(): string =
  ## The text marked in READ; the wrapped lines of a paragraph joined again with a space.
  ## Input:  none (markFrom, markTo, readWrapped)
  ## Output: the text, "" = nothing marked
  let (first, last) = (min(markFrom, markTo), max(markFrom, markTo))
  if first == last: return ""
  for row in max(0, first.row) .. min(readWrapped.high, last.row):
    let cells = lineCells(readWrapped[row]).toRunes
    var piece = $cells[min(cells.len, (if row == first.row: first.col else: 0)) ..< min(cells.len, (if row == last.row: last.col else: cells.len))]
    if row > first.row:
      if readWrapped[row].joins:
        result.add ' '
        piece = piece.strip(trailing = false)   # the list indent
      else: result.add '\n'
    result.add piece

proc styledText*(x, y: float32, line: string, color: Color, bold = false) =
  ## text() for a line with style marks: bold, italic, underlined, struck, code and link runs (monospace: a run starts
  ## at its column).
  ## Input:  x, y: its place; line: the text; color: of ordinary text; bold: the whole line is bold
  ## Output: the line drawn
  if not line.contains(StyleMarks):
    text(x, y, line, color, bold)
    return
  var depth: StyleDepth
  var col = 0
  var run = ""
  template flushRun() =
    ## Draws the characters collected in `run` in the styles open now.
    ## Input:  none (run, depth, col)
    ## Output: the run drawn, `col` moved on, `run` empty
    if run.len > 0:
      let runWidth = run.runeLen
      let runColor = if depth[4] > 0: colorWarn elif depth[5] > 0: colorAccent else: color
      text(x + cw * float32(col), y, run, runColor, bold or depth[0] > 0, depth[1] > 0)
      if depth[2] > 0: hline(x + cw * float32(col), y + rh - 4, cw * float32(runWidth), runColor)
      if depth[3] > 0: hline(x + cw * float32(col), y + rh / 2, cw * float32(runWidth), runColor)
      col += runWidth
      run = ""
  for character in line:
    if character in StyleMarks:
      flushRun()
      depth.applyMark(character)
    else: run.add character
  flushRun()
