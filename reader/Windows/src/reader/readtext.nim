## The READ pane's content: the selected story, its full text from the text loader, the wrapped lines.
import std/[strutils, times, sets]
from std/unicode import runeLen, runes, toUTF8
from feedcore/htmlsanitize import cutUtf8
import queries, fulltext
import ../../../../reader2/Windows/src/reader2/textloader
import ../../../../SignalGrid/Windows/src/gfx
from ../../../../SignalGrid/common/src/types import fit, wrap
import win
import state, model

proc queuePage*(i, priority: int) =
  ## Loads a story's page in the background, so its text is ready when it is shown.
  if i notin 0 ..< view.len: return
  let id = view[i].id
  if id in requested:
    queueText(hwnd, id, "", priority, onlyRaise = true)   # now selected / ahead: overtakes queued pages
    return
  if db.cachedText(id).found: return
  let b = db.storyBody(id)
  if b.url.len == 0 or not wantsPage(b.text): return
  if i != selPos and b.text.len >= FeedFullChars: return   # long feed text: its page (for the paragraphs) only once selected
  requested.incl id
  queueText(hwnd, id, b.url, priority)

proc syncRead*() =
  ## The READ pane follows the selected story; shown in READ counts as read.
  if selPos >= view.len:
    readFor = 0
    return
  if view[selPos].id == readFor: return
  readRow = view[selPos]
  readFor = readRow.id
  readTop = 0
  readKey = ""
  body = db.storyBody(readFor)
  let cached = db.cachedText(readFor)
  full = cached.text
  fullLinks = db.cachedLinks(readFor)
  loading = not cached.found and body.url.len > 0 and wantsPage(body.text)
  for k in 0 .. Prefetch: queuePage(selPos + k, ReadingPriority + k)
  if showRead and picked: markRead(selPos, true)
  picked = false

proc collectTexts*() =
  for done in pollText():
    if done.head: continue
    if done.error.len == 0: db.storeText(done.id, done.text, done.images, done.links)
    else: requested.excl done.id   # errors are not cached: the next selection tries again
    if done.id == readFor:
      full = done.text
      fullLinks = done.links
      loading = false
      if done.error.len > 0: msg = "full text: " & done.error

proc pageShown(): bool = wantsPage(body.text) and preferPage(body.text, full)

proc readContent*(): string =
  ## The longer of feed and page text; the feed's alone when it is complete or page text is off.
  if pageShown(): full else: body.text

proc numberLinks(content: string): string =
  ## `content` with "[n]" after each link whose address is known: `7o` opens link 7. Only for the page text, the
  ## feed text has no link addresses.
  if not pageShown() or fullLinks.len == 0: return content
  var open: seq[int]   # the links being read, innermost last
  var count = 0
  for c in content:
    result.add c
    if c == LinkOn:
      open.add count
      inc count
    elif c == LinkOff and open.len > 0:
      let i = open.pop
      if i < fullLinks.len and fullLinks[i].len > 0: result.add "[" & $(i + 1) & "]"

proc linkAt*(row, col: int): int =
  ## The number of the link shown at line `row` (of readWrapped), column `col`; 0 if there is none (or no address).
  ## Found from the "[n]" after the end of the link; a wrapped link continues on the next lines, which start with
  ## its marks again (and the indent of a list item).
  if row notin 0 ..< readWrapped.len or readWrapped[row].key.len > 0 or col < 0: return 0
  var s = readWrapped[row].text
  var depth, shown, j = 0
  while j < s.len:   # to the clicked cell
    let c = s[j]
    if c == LinkOn: inc depth
    elif c == LinkOff: depth = max(0, depth - 1)
    elif c notin StyleMarks and (ord(c) and 0xC0) != 0x80:
      if shown == col: break
      inc shown
    inc j
  if j >= s.len or depth == 0: return 0
  var line = row
  while true:   # to the end of the link
    while j < s.len:
      if s[j] == LinkOn: inc depth
      elif s[j] == LinkOff:
        dec depth
        if depth <= 0:
          let rest = s[j + 1 .. ^1]
          let close = rest.find(']')
          if rest.len > 2 and rest[0] == '[' and close > 1:
            try: return parseInt(rest[1 ..< close])
            except ValueError: discard
          return 0
      inc j
    inc line
    if line >= readWrapped.len or readWrapped[line].key.len > 0: return 0
    s = readWrapped[line].text
    if s.len == 0: return 0   # a blank line: the link was cut off
    j = 0
    while j < s.len and (s[j] in StyleMarks or s[j] == ' '): inc j

proc openLink*(n: int) =
  ## `<n>o`: opens link n of the shown page text in the browser.
  if pageShown() and n in 1 .. fullLinks.len and fullLinks[n - 1].len > 0:
    openUrl(fullLinks[n - 1])
    msg = "link " & $n
  else: msg = "no link " & $n

proc listHang*(p: string): int =
  ## The width of a paragraph's list or quote mark ("  1. ", "• ", "> "), 0 for ordinary text: its wrapped lines go under
  ## the text after the mark.
  var i = 0
  while i < p.len and p[i] == ' ': inc i
  if p.continuesWith(QuoteMark, i): return i + QuoteMark.len
  if p.continuesWith(Bullet, i): return i + 2   # "•" is one column, three bytes
  var d = i
  while d < p.len and p[d] in Digits: inc d
  if d > i and d - i <= 3 and p.continuesWith(". ", d): return d + 2

type StyleDepth = array[6, int]   # open bold, italic, underline, strike, code and link marks

proc markIndex(c: char): tuple[style: int, on: bool] = ((ord(c) - ord(BoldOn)) div 2, (ord(c) - ord(BoldOn)) mod 2 == 0)

proc applyMark(depth: var StyleDepth, c: char) =
  let (style, on) = markIndex(c)
  depth[style] = if on: depth[style] + 1 else: max(0, depth[style] - 1)

proc visibleLen(s: string): int =
  result = s.runeLen
  for c in s:
    if c in StyleMarks: dec result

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
    let w = visibleLen(word)
    if w == 0: line.add word                       # marks between spaces: they stick to the text around them
    elif w > cols:                                  # longer than a line: cut it where the line is full
      if width > 0: flush()
      for r in word.runes:
        let piece = r.toUTF8
        line.add piece
        if piece.len == 1 and piece[0] in StyleMarks: depth.applyMark(piece[0])
        else:
          inc width
          if width == cols: flush()
      continue
    elif width == 0:
      line.add word
      width = w
    elif width + 1 + w <= cols:
      line.add ' '
      line.add word
      width += 1 + w
    else:
      flush()
      line.add word
      width = w
    for c in word:
      if c in StyleMarks: depth.applyMark(c)
  if width > 0 or result.len == 0: result.add line

proc styledText*(x, y: float32, s: string, color: Color, bold = false) =
  ## text() for a line with style marks: bold, italic, underlined, struck, code and link runs (monospace: a run starts
  ## at its column).
  if not s.contains(StyleMarks):
    text(x, y, s, color, bold)
    return
  var depth: StyleDepth
  var col = 0
  var run = ""
  template flushRun() =
    if run.len > 0:
      let n = run.runeLen
      let runColor = if depth[4] > 0: cWarn elif depth[5] > 0: cAccent else: color
      text(x + cw * float32(col), y, run, runColor, bold or depth[0] > 0, depth[1] > 0)
      if depth[2] > 0: hline(x + cw * float32(col), y + rh - 4, cw * float32(n), runColor)
      if depth[3] > 0: hline(x + cw * float32(col), y + rh / 2, cw * float32(n), runColor)
      col += n
      run = ""
  for c in s:
    if c in StyleMarks:
      flushRun()
      depth.applyMark(c)
    else: run.add c
  flushRun()

proc buildReadLines*(cols: int) =
  readWrapped.setLen 0
  proc push(key, value: string, c: Color, bold = false) = readWrapped.add RLine(key: key, text: value, color: c, bold: bold)
  for line in wrap(body.title, cols): push("", line, cBright, true)
  push("", "", cText)
  let age = max(0'i64, nowUnix() - readRow.published)
  if body.author.len > 0: push("BY", body.author, cText)
  let ago = if age < 60: "just now" else: ageStr(age) & " ago"   # ageStr says "now" below a minute
  push("TIME", fromUnix(readRow.published).local.format("yyyy-MM-dd HH:mm") & "  (" & ago & ")", ageHeat(age))
  let content = cutUtf8(readContent(), MaxReadBytes)
  let words = plainText(content).splitWhitespace().len
  push("READ", $max(words div 220, 1) & " min  ·  " & $words & " words", cDim)
  if loading: push("", "loading full text ...", cHot)
  elif wantsPage(body.text) and full.len == 0 and body.url.len > 0:
    push("", "no full text found, feed text below (o opens the page)", cDimmer)
  push("", "", cText)
  var lastItem = false
  for paragraph in numberLinks(content).split('\n'):
    let p = paragraph.strip(leading = false)
    if p.strip().len == 0 or p.startsWith(ImageMarker): continue   # pictures are not shown
    if p[0] == PreMark:   # code: its lines as they are, indented, cut at the pane's edge instead of wrapped
      for line in p.split(PreMark)[1 .. ^1]: push("", ("  " & line).fit(cols), cWarn)
      push("", "", cText)
      lastItem = false
      continue
    if p[0] == HeadingMark:
      for line in wrapStyled(p[1 .. ^1], cols): push("", line, cBright, true)
      push("", "", cText)
      lastItem = false
      continue
    let hang = listHang(p)
    if hang > 0 and lastItem: readWrapped.setLen(readWrapped.len - 1)   # the items of a list without blank lines between
    let color = if p == Rule: cDimmer else: cText
    var first = true
    for line in wrapStyled(p, max(10, cols - hang)):   # continuation lines indented under the item's text
      push("", (if first: line else: spaces(hang) & line), color)
      first = false
    push("", "", cText)
    lastItem = hang > 0
