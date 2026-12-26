## The READ pane's content: the selected story, its full text from the text loader, the wrapped lines.
import std/[strutils, times, sets, math, tables]
from std/unicode import runeLen, runes, toUTF8, toRunes, `$`
from feedcore/htmlsanitize import cutUtf8
from std/uri import parseUri
import queries/queries, fulltext
import reader2/textloader
import gfx
from ../../../../SignalGrid/common/src/types import fit, wrap
import win
import state, model, pictures
import gettext_i18n

useDomain "feedmatrix"

proc cachedPage(id: int64): tuple[found: bool, text: string, links: seq[string]] =
  ## The cached page text. Found = false for a text cached before link addresses were stored (it has link marks but no
  ## addresses): it is fetched again, else its links cannot be opened.
  let cached = database.cachedText(id)
  let links = database.cachedLinks(id)
  (cached.found and not (LinkOn in cached.text and links.len == 0), cached.text, links)

proc queuePage*(storyIndex, priority: int) =
  ## Loads a story's page in the background, so its text is ready when it is shown.
  if storyIndex notin 0 ..< view.len: return
  let id = view[storyIndex].id
  if id in requested:
    queueText(hwnd, id, "", priority, onlyRaise = true)   # now selected / ahead: overtakes queued pages
    return
  if cachedPage(id).found: return
  let storyContent = database.storyBody(id)
  if storyContent.url.len == 0 or not wantsPage(storyContent.text, viewOf(view[storyIndex].feedId)): return
  if storyIndex != selectedStoryIndex and storyContent.text.len >= FeedFullChars: return   # long feed text: its page (for the paragraphs) only once selected
  requested.incl id
  queueText(hwnd, id, storyContent.url, priority)

proc syncRead*() =
  ## The READ pane follows the selected story; shown in READ counts as read.
  ## While SOURCES has the focus it stays empty: a story shows once the user is in the headlines (key or click).
  if selectedStoryIndex >= view.len or focus == pSources:
    readFor = 0
    return
  if view[selectedStoryIndex].id == readFor: return
  readRow = view[selectedStoryIndex]
  readFor = readRow.id
  readFirstVisibleLine = 0
  readKey = ""
  body = database.storyBody(readFor)
  let cached = cachedPage(readFor)
  full = cached.text
  loadedPageLinks = cached.links
  loading = not cached.found and body.url.len > 0 and wantsPage(body.text, viewOf(readRow.feedId))
  for offset in 0 .. Prefetch: queuePage(selectedStoryIndex + offset, ReadingPriority + offset)
  beginPictures()
  leadPicture = database.storyImageUrl(readFor)
  for offset in 0 .. Prefetch:   # lead pictures of this story and the next ones; those in the text follow with it
    let storyIndex = selectedStoryIndex + offset
    if storyIndex < view.len and picturesOn(view[storyIndex].feedId):
      requestPicture(if offset == 0: leadPicture else: database.storyImageUrl(view[storyIndex].id), ReadingPriority - 1 + offset)
  if showRead and picked: markRead(selectedStoryIndex, true)
  picked = false

proc collectTexts*() =
  for done in pollText():
    if done.head: continue
    if done.error.len == 0: database.storeText(done.id, done.text, done.images, done.links)
    else: requested.excl done.id   # errors are not cached: the next selection tries again
    if done.id == readFor:
      full = done.text
      loadedPageLinks = done.links
      loading = false
      if done.error.len > 0: statusMessage = tr("full text: $1", [done.error])

proc pageShown(): bool =
  let readView = viewOf(readRow.feedId)
  case readView
  of rvFeed: false
  of rvText, rvStory: full.len > 0
  else: wantsPage(body.text, readView) and preferPage(body.text, full)

proc readContent*(): string =
  ## Feed: the feed text. Text / Story: the page text (the feed's while there is none). Auto: the longer of both,
  ## the feed's alone when it is complete.
  if pageShown(): full else: body.text

proc isBareLink(content: string, position: int): bool =
  ## An http(s) address starts here, at the start of a word.
  (content.continuesWith("http://", position) or content.continuesWith("https://", position)) and
    (position == 0 or content[position - 1] in Whitespace + StyleMarks + {'(', '<', '"', '\''})

proc bareLinkEnd(content: string, start: int): int =
  ## Where the address ends; the punctuation after it does not belong to it.
  result = start
  while result < content.len and content[result] notin Whitespace + StyleMarks + {'<', '>', '"'}: inc result
  while result > start and content[result - 1] in {'.', ',', ';', ':', '!', '?', ')', ']', '}', '\''}: dec result

proc lineEndAt(content: string, position: int): int =
  let lineEnd = content.find('\n', position)
  if lineEnd < 0: content.len else: lineEnd

proc pageLink(index: int): string =
  if index < loadedPageLinks.len: loadedPageLinks[index] else: ""

proc linkNumber(index: int): string =
  ## What follows the link in the text, nothing while its address is not known.
  if shownLinks[index].len > 0: "[" & $(index + 1) & "]" else: ""

proc numberLinks(content: string): string =
  ## `content` with "[n]" after each link whose address is known: `7o` opens link 7 (shownLinks). A bare
  ## http(s) address in the text becomes a link too. Link marks have addresses only in the page text.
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
  for position in start ..< lineText.len:
    if lineText[position] == LinkOn: inc depth
    elif lineText[position] == LinkOff:
      dec depth
      if depth <= 0: return position
  -1

proc numberAfter(lineText: string, position: int): int =
  ## The n of a "[n]" right after `position`, 0 if there is none.
  let rest = lineText[position + 1 .. ^1]
  let close = rest.find(']')
  if rest.len > 2 and rest[0] == '[' and close > 1:
    result = try: parseInt(rest[1 ..< close]) except ValueError: 0

proc linkAt*(row, col: int): int =
  ## The number of the link shown at line `row` (of readWrapped), column `col`; 0 if there is none (or no address).
  ## Found from the "[n]" after the end of the link; a wrapped link continues on the next lines, which start with
  ## its marks again (and the indent of a list item).
  if row notin 0 ..< readWrapped.len or readWrapped[row].key.len > 0 or col < 0: return 0
  var lineText = readWrapped[row].text
  var (position, depth) = openLinksAt(lineText, col)
  if depth == 0: return 0
  var line = row
  while true:   # to the end of the link
    let endMark = lineText.linkEnd(position, depth)
    if endMark >= 0: return lineText.numberAfter(endMark)
    inc line
    if line >= readWrapped.len or readWrapped[line].key.len > 0: return 0
    lineText = readWrapped[line].text
    if lineText.len == 0: return 0   # a blank line: the link was cut off
    position = 0
    while position < lineText.len and (lineText[position] in StyleMarks or lineText[position] == ' '): inc position

proc openLink*(linkNumber: int) =
  ## `<linkNumber>o`: opens link linkNumber of the READ text in the browser.
  if linkNumber in 1 .. shownLinks.len and shownLinks[linkNumber - 1].len > 0:
    openUrl(shownLinks[linkNumber - 1])
    statusMessage = tr("link $1", [$linkNumber])
  else: statusMessage = tr("no link $1", [$linkNumber])

proc listHang*(paragraph: string): int =
  ## The width of a paragraph's list or quote mark ("  1. ", "• ", "> "), 0 for ordinary text: its wrapped lines go under
  ## the text after the mark.
  var indent = 0
  while indent < paragraph.len and paragraph[indent] == ' ': inc indent
  if paragraph.continuesWith(QuoteMark, indent): return indent + QuoteMark.len
  if paragraph.continuesWith(Bullet, indent): return indent + 2   # "•" is one column, three bytes
  var digitEnd = indent
  while digitEnd < paragraph.len and paragraph[digitEnd] in Digits: inc digitEnd
  if digitEnd > indent and digitEnd - indent <= 3 and paragraph.continuesWith(". ", digitEnd): return digitEnd + 2

type StyleDepth = array[6, int]   # open bold, italic, underline, strike, code and link marks

proc markIndex(mark: char): tuple[style: int, on: bool] = ((ord(mark) - ord(BoldOn)) div 2, (ord(mark) - ord(BoldOn)) mod 2 == 0)

proc applyMark(depth: var StyleDepth, mark: char) =
  let (style, on) = markIndex(mark)
  depth[style] = if on: depth[style] + 1 else: max(0, depth[style] - 1)

proc applyMarks(depth: var StyleDepth, text: string) =
  for character in text:
    if character in StyleMarks: depth.applyMark(character)

proc visibleLen(text: string): int =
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
  wrapped.lines.add wrapped.line
  wrapped.line = ""
  for style in 0 ..< wrapped.depth.len:
    for _ in 1 .. wrapped.depth[style]: wrapped.line.add char(ord(BoldOn) + 2 * style)
  wrapped.width = 0

proc addCutWord(wrapped: var StyledWrap, word: string, cols: int) =
  ## A word longer than a line: cut where the line is full.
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
  if line.key.len > 0: line.key.alignLeft(KeyCols) & line.text else: plainText(line.text)

proc setLineMark*() =
  ## `V`: the mark runs from the start of the first to the end of the last line between markAnchor and markCursor.
  let (first, last) = (min(markAnchor, markCursor), max(markAnchor, markCursor))
  markFrom = (first, 0)
  markTo = (last, lineCells(readWrapped[last]).runeLen)

proc markedText*(): string =
  ## The text marked in READ; the wrapped lines of a paragraph joined again with a space.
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
  if not line.contains(StyleMarks):
    text(x, y, line, color, bold)
    return
  var depth: StyleDepth
  var col = 0
  var run = ""
  template flushRun() =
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

proc pictureKey*(url: string): string =
  ## A picture's address without query, extension and the last "-part" of its file name: the size or crop variants
  ## of one picture ("…-4ef.jpg" / "…-47a.jpg", "…-1024x683.jpg") get the same key.
  # shortcut: "photo-1.jpg" and "photo-2.jpg" count as one picture too; only used to drop a lead picture the text repeats
  let wix = wixMedia(url)
  if wix.len > 0: return wix
  let path = url.split({'?', '#'})[0]
  let slash = path.rfind('/')
  let dot = path.rfind('.')
  let stemEnd = if dot > slash: dot else: path.len
  let dash = path.rfind('-', last = stemEnd - 1)
  path[0 ..< (if dash > slash: dash else: stemEnd)]

proc slugKey(url: string): string =
  ## Host and descriptive file-name stem, "" for short stems ("photo"): one picture under two paths, e.g. hna.de
  ## "/assets/images/45/25/45025824-name-3X89.jpg" in the feed and "/asset/name-o18j.webp" on the page.
  let key = pictureKey(url)
  var stem = key[key.rfind('/') + 1 .. ^1]
  let dash = stem.find('-')
  if dash > 0 and stem[0 ..< dash].allCharsInSet(Digits): stem = stem[dash + 1 .. ^1]
  if stem.len >= 24: parseUri(url).hostname & "/" & stem else: ""

proc textHasPicture(content, url: string): bool =
  let key = pictureKey(url)
  let slug = slugKey(url)
  for line in content.split('\n'):
    if line.startsWith(ImageMarker):
      let other = line[ImageMarker.len .. ^1].strip()
      if pictureKey(other) == key or (slug.len > 0 and slugKey(other) == slug): return true

proc pushPicture(url: string, cols: int) =
  ## A picture as wide as the pane allows (never enlarged), at most 2/3 of its height, then a blank line; one line
  ## "loading picture" while it is on its way, nothing when it failed.
  if url in failedPictures: return
  if url notin decoded:
    requestPicture(url, ReadingPriority)
    readWrapped.add RLine(text: tr("loading picture ..."), color: colorDimmer)
    readWrapped.add RLine(color: colorText)
    return
  let (width, height) = (decoded[url].width.float32, decoded[url].height.float32)
  var scale = min(1'f32, cw * float32(cols) / width)
  let tallest = max(rh * 4, float32(layoutReadRows) * rh * 2 / 3)
  if height * scale > tallest: scale = tallest / height
  readWrapped.add RLine(picture: url, pictureW: width * scale, pictureH: height * scale, color: colorText)
  for _ in 1 ..< int(ceil(height * scale / rh)): readWrapped.add RLine(color: colorText)   # the picture's room
  readWrapped.add RLine(color: colorText)

proc pushLine(key, value: string, lineColor: Color, bold = false) =
  readWrapped.add RLine(key: key, text: value, color: lineColor, bold: bold)

proc pushHead(content: string, readView: ReadView, cols: int) =
  ## Title, author, time and reading time, what is missing of the text; then a blank line.
  for line in wrap(body.title, cols):
    pushLine("", line, colorBright, true)
    readWrapped[^1].isTitle = true
  pushLine("", "", colorText)
  let age = max(0'i64, nowUnix() - readRow.published)
  # translators: BY (author), TIME and READ (reading time) are labels in a narrow column, at most 5 characters each
  if body.author.len > 0: pushLine(tr("BY"), body.author, colorText)
  let ago = if age < 60: tr("just now") else: tr("$1 ago", [ageStr(age)])   # ageStr says "now" below a minute
  pushLine(tr("TIME"), fromUnix(readRow.published).local.format("yyyy-MM-dd HH:mm") & "  (" & ago & ")", ageHeat(age))
  let words = plainText(content).splitWhitespace().len
  pushLine(trx("READ", "reading time"), trn("$1 min  ·  $2 word", "$1 min  ·  $2 words", words, max(words div 220, 1), words), colorDim)
  if loading: pushLine("", tr("loading full text ..."), colorHot)
  elif wantsPage(body.text, readView) and full.len == 0 and body.url.len > 0:
    pushLine("", tr("no full text found, feed text below (o opens the page)"), colorDimmer)
  pushLine("", "", colorText)

proc pushWrapped(paragraphText: string, cols, hang: int) =
  let color = if paragraphText == Rule: colorDimmer else: colorText
  var first = true
  for line in wrapStyled(paragraphText, max(10, cols - hang)):   # continuation lines indented under the item's text
    pushLine("", (if first: line else: spaces(hang) & line), color)
    readWrapped[^1].joins = not first
    first = false

proc pushParagraph(paragraphText: string, cols: int, showPictures, afterItem: bool): bool =
  ## One paragraph and the blank line after it; returns whether it is a list item, `afterItem`: the one before was.
  if paragraphText.startsWith(ImageMarker):
    if showPictures: pushPicture(paragraphText[ImageMarker.len .. ^1].strip(), cols)
    return false
  if paragraphText[0] == PreMark:   # code: its lines as they are, indented, cut at the pane's edge instead of wrapped
    for line in paragraphText.split(PreMark)[1 .. ^1]: pushLine("", ("  " & line).fit(cols), colorWarn)
    pushLine("", "", colorText)
    return false
  if paragraphText[0] == HeadingMark:
    for line in wrapStyled(paragraphText[1 .. ^1], cols): pushLine("", line, colorBright, true)
    pushLine("", "", colorText)
    return false
  let hang = listHang(paragraphText)
  if hang > 0 and afterItem: readWrapped.setLen(readWrapped.len - 1)   # the items of a list without blank lines between
  pushWrapped(paragraphText, cols, hang)
  pushLine("", "", colorText)
  hang > 0

proc buildReadLines*(cols: int) =
  readWrapped.setLen 0
  markTo = markFrom   # the rows move: the mark goes
  lineMark = false
  let readView = viewOf(readRow.feedId)
  let showPictures = case readView
                     of rvStory: true
                     of rvText: false
                     else: picturesOn(readRow.feedId)
  let content = cutUtf8(readContent(), MaxReadBytes)
  pushHead(content, readView, cols)
  if showPictures and leadPicture.len > 0 and not textHasPicture(content, leadPicture): pushPicture(leadPicture, cols)
  var lastItem = false
  for paragraph in numberLinks(content).split('\n'):
    let paragraphText = paragraph.strip(leading = false)
    if paragraphText.strip().len == 0: continue
    lastItem = pushParagraph(paragraphText, cols, showPictures, lastItem)
