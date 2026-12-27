## Builds the lines of READ: head, paragraphs, lists, code and pictures.
##
## Input:  the width in columns; story, text, view and lead picture from the shared state, sizes of the decoded pictures.
## Output: readWrapped in the shared state (the text mark is dropped); missing pictures asked for.
##         pictureKey: what the variants of one picture's address have in common.
import std/[strutils, times, sets, math, tables]
from feedcore/htmlsanitize import cutUtf8
from std/uri import parseUri
import queries/queries, fulltext
import gfx
from ../../../../../SignalGrid/common/src/types import fit, wrap
import ../state/state
import pictures
import storytext, textlinks, styledlines
import gettext_i18n

useDomain "feedmatrix"

proc pictureKey*(url: string): string =
  ## A picture's address without query, extension and the last "-part" of its file name: the size or crop variants
  ## of one picture ("…-4ef.jpg" / "…-47a.jpg", "…-1024x683.jpg") get the same key.
  ## Input:  url: the picture's address
  ## Output: the key, only for comparing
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
  ## Input:  url: the picture's address
  ## Output: the key, only for comparing; "" = none
  let key = pictureKey(url)
  var stem = key[key.rfind('/') + 1 .. ^1]
  let dash = stem.find('-')
  if dash > 0 and stem[0 ..< dash].allCharsInSet(Digits): stem = stem[dash + 1 .. ^1]
  if stem.len >= 24: parseUri(url).hostname & "/" & stem else: ""

proc textHasPicture(content, url: string): bool =
  ## The text shows this picture already.
  ## Input:  content: the text with its picture lines; url: the picture's address
  ## Output: true: a picture line has the same key
  let key = pictureKey(url)
  let slug = slugKey(url)
  for line in content.split('\n'):
    if line.startsWith(ImageMarker):
      let other = line[ImageMarker.len .. ^1].strip()
      if pictureKey(other) == key or (slug.len > 0 and slugKey(other) == slug): return true

proc pushPicture(url: string, cols: int) =
  ## A picture as wide as the pane allows (never enlarged), at most 2/3 of its height, then a blank line; one line
  ## "loading picture" while it is on its way, nothing when it failed.
  ## Input:  url: the picture's address; cols: characters that fit in a line
  ## Output: the lines appended to readWrapped; the picture requested if it is missing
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
  ## Appends one line to READ.
  ## Input:  key: the label, "" = none; value: the text; lineColor, bold: how it is drawn
  ## Output: readWrapped
  readWrapped.add RLine(key: key, text: value, color: lineColor, bold: bold)

proc pushHead(content: string, readView: ReadView, cols: int) =
  ## Title, author, time and reading time, what is missing of the text; then a blank line.
  ## Input:  content: the story's text, for counting its words; readView: the view used; cols: characters that fit in a line
  ## Output: the lines appended to readWrapped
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
  ## Appends a paragraph, wrapped.
  ## Input:  paragraphText: its text with style marks; cols: characters that fit; hang: width of its list or quote mark
  ## Output: the lines appended to readWrapped
  let color = if paragraphText == Rule: colorDimmer else: colorText
  var first = true
  for line in wrapStyled(paragraphText, max(10, cols - hang)):   # continuation lines indented under the item's text
    pushLine("", (if first: line else: spaces(hang) & line), color)
    readWrapped[^1].joins = not first
    first = false

proc pushParagraph(paragraphText: string, cols: int, showPictures, afterItem: bool): bool =
  ## One paragraph and the blank line after it; returns whether it is a list item, `afterItem`: the one before was.
  ## Input:  paragraphText: its text with style marks, not empty; cols: characters that fit; showPictures: false = leave
  ##         pictures out; afterItem: as above
  ## Output: true: it is a list item; the lines appended to readWrapped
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
  ## Builds the lines of READ for the story shown: head, lead picture, text.
  ## Input:  cols: characters that fit in a line
  ## Output: readWrapped, shownLinks; the text mark ended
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
