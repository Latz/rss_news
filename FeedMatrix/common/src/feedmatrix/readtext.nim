## The READ pane's content: the selected story, its full text from the text loader, the wrapped lines.
import std/[strutils, times, sets, math, tables]
from std/unicode import runeLen, runes, toUTF8, toRunes, `$`
from feedcore/htmlsanitize import cutUtf8
from std/uri import parseUri
import queries, fulltext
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
      let lineEnd = content.find('\n', position)   # a picture's address / code: as it is
      let stop = if lineEnd < 0: content.len else: lineEnd
      result.add content[position ..< stop]
      position = stop
      continue
    paragraphStart = character == '\n'
    if character == LinkOn:
      open.add shownLinks.len
      shownLinks.add(if markAddresses and marks < loadedPageLinks.len: loadedPageLinks[marks] else: "")
      inc marks
    elif character == LinkOff and open.len > 0:
      let linkIndex = open.pop
      result.add character
      if shownLinks[linkIndex].len > 0: result.add "[" & $(linkIndex + 1) & "]"
      inc position
      continue
    elif open.len == 0 and (content.continuesWith("http://", position) or content.continuesWith("https://", position)) and
         (position == 0 or content[position - 1] in Whitespace + StyleMarks + {'(', '<', '"', '\''}):
      var stop = position
      while stop < content.len and content[stop] notin Whitespace + StyleMarks + {'<', '>', '"'}: inc stop
      while stop > position and content[stop - 1] in {'.', ',', ';', ':', '!', '?', ')', ']', '}', '\''}: dec stop
      shownLinks.add content[position ..< stop]
      result.add LinkOn & content[position ..< stop] & LinkOff & "[" & $shownLinks.len & "]"
      position = stop
      continue
    result.add character
    inc position

proc linkAt*(row, col: int): int =
  ## The number of the link shown at line `row` (of readWrapped), column `col`; 0 if there is none (or no address).
  ## Found from the "[n]" after the end of the link; a wrapped link continues on the next lines, which start with
  ## its marks again (and the indent of a list item).
  if row notin 0 ..< readWrapped.len or readWrapped[row].key.len > 0 or col < 0: return 0
  var lineText = readWrapped[row].text
  var depth, shown, position = 0
  while position < lineText.len:   # to the clicked cell
    let character = lineText[position]
    if character == LinkOn: inc depth
    elif character == LinkOff: depth = max(0, depth - 1)
    elif character notin StyleMarks and (ord(character) and 0xC0) != 0x80:
      if shown == col: break
      inc shown
    inc position
  if position >= lineText.len or depth == 0: return 0
  var line = row
  while true:   # to the end of the link
    while position < lineText.len:
      if lineText[position] == LinkOn: inc depth
      elif lineText[position] == LinkOff:
        dec depth
        if depth <= 0:
          let rest = lineText[position + 1 .. ^1]
          let close = rest.find(']')
          if rest.len > 2 and rest[0] == '[' and close > 1:
            try: return parseInt(rest[1 ..< close])
            except ValueError: discard
          return 0
      inc position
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

proc visibleLen(text: string): int =
  result = text.runeLen
  for character in text:
    if character in StyleMarks: dec result

proc wrapStyled*(text: string, cols: int): seq[string] =
  ## wrap() for a paragraph with style marks: the marks take no column, and every line starts with the marks of the
  ## styles still open at its start (each line is drawn on its own).
  if not text.contains(StyleMarks): return wrap(text, cols)
  var depth: StyleDepth   # at the end of what was added so far
  var line = ""
  var width = 0
  template flush() =
    result.add line
    line = ""
    for style in 0 ..< depth.len:
      for _ in 1 .. depth[style]: line.add char(ord(BoldOn) + 2 * style)
    width = 0
  for word in text.splitWhitespace():
    let wordWidth = visibleLen(word)
    if wordWidth == 0: line.add word                       # marks between spaces: they stick to the text around them
    elif wordWidth > cols:                                  # longer than a line: cut it where the line is full
      if width > 0: flush()
      for rune in word.runes:
        let piece = rune.toUTF8
        line.add piece
        if piece.len == 1 and piece[0] in StyleMarks: depth.applyMark(piece[0])
        else:
          inc width
          if width == cols: flush()
      continue
    elif width == 0:
      line.add word
      width = wordWidth
    elif width + 1 + wordWidth <= cols:
      line.add ' '
      line.add word
      width += 1 + wordWidth
    else:
      flush()
      line.add word
      width = wordWidth
    for character in word:
      if character in StyleMarks: depth.applyMark(character)
  if width > 0 or result.len == 0: result.add line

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

proc buildReadLines*(cols: int) =
  readWrapped.setLen 0
  markTo = markFrom   # the rows move: the mark goes
  lineMark = false
  proc push(key, value: string, lineColor: Color, bold = false) = readWrapped.add RLine(key: key, text: value, color: lineColor, bold: bold)
  let readView = viewOf(readRow.feedId)
  let showPictures = case readView
                     of rvStory: true
                     of rvText: false
                     else: picturesOn(readRow.feedId)
  for line in wrap(body.title, cols):
    push("", line, colorBright, true)
    readWrapped[^1].isTitle = true
  push("", "", colorText)
  let age = max(0'i64, nowUnix() - readRow.published)
  # translators: BY (author), TIME and READ (reading time) are labels in a narrow column, at most 5 characters each
  if body.author.len > 0: push(tr("BY"), body.author, colorText)
  let ago = if age < 60: tr("just now") else: tr("$1 ago", [ageStr(age)])   # ageStr says "now" below a minute
  push(tr("TIME"), fromUnix(readRow.published).local.format("yyyy-MM-dd HH:mm") & "  (" & ago & ")", ageHeat(age))
  let content = cutUtf8(readContent(), MaxReadBytes)
  let words = plainText(content).splitWhitespace().len
  push(trx("READ", "reading time"), trn("$1 min  ·  $2 word", "$1 min  ·  $2 words", words, max(words div 220, 1), words), colorDim)
  if loading: push("", tr("loading full text ..."), colorHot)
  elif wantsPage(body.text, readView) and full.len == 0 and body.url.len > 0:
    push("", tr("no full text found, feed text below (o opens the page)"), colorDimmer)
  push("", "", colorText)
  if showPictures and leadPicture.len > 0 and not textHasPicture(content, leadPicture): pushPicture(leadPicture, cols)
  var lastItem = false
  for paragraph in numberLinks(content).split('\n'):
    let paragraphText = paragraph.strip(leading = false)
    if paragraphText.strip().len == 0: continue
    if paragraphText.startsWith(ImageMarker):
      if showPictures: pushPicture(paragraphText[ImageMarker.len .. ^1].strip(), cols)
      lastItem = false
      continue
    if paragraphText[0] == PreMark:   # code: its lines as they are, indented, cut at the pane's edge instead of wrapped
      for line in paragraphText.split(PreMark)[1 .. ^1]: push("", ("  " & line).fit(cols), colorWarn)
      push("", "", colorText)
      lastItem = false
      continue
    if paragraphText[0] == HeadingMark:
      for line in wrapStyled(paragraphText[1 .. ^1], cols): push("", line, colorBright, true)
      push("", "", colorText)
      lastItem = false
      continue
    let hang = listHang(paragraphText)
    if hang > 0 and lastItem: readWrapped.setLen(readWrapped.len - 1)   # the items of a list without blank lines between
    let color = if paragraphText == Rule: colorDimmer else: colorText
    var first = true
    for line in wrapStyled(paragraphText, max(10, cols - hang)):   # continuation lines indented under the item's text
      push("", (if first: line else: spaces(hang) & line), color)
      readWrapped[^1].joins = not first
      first = false
    push("", "", colorText)
    lastItem = hang > 0
