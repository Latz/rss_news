## The READ column: the selected story with its full text and pictures.
import std/[times, unicode, tables, strutils, uri]
import winim/lean
import glassui/[glassdialog, imguilite]
import feedcore/htmlsanitize
import queries/queries, fulltext
import imageloader, settings, uistate, uimodel

proc drawPicture(r: Reader, url: string, w: float32, drawn: var seq[Texture]) =
  ## One picture of the story at the column width (at most its own size); the same picture under another address
  ## (another size) only once.
  if url notin r.textures: return
  let t = r.textures[url]
  for other in drawn:
    if samePicture(t, other): return
  drawn.add t
  let shownW = min(w - 40, t.width.float32)
  text(" "); t.image(shownW, shownW * t.height.float32 / t.width.float32)

proc face(column: ColumnFont): pointer =
  ## A column's font (tab Darstellung); nil = Segoe UI, the normal font with its fall-backs (CJK, icons).
  if column.font == ReadingFonts[0][0]: nil else: font(fontFile(column.font))

template inColumn*(r: Reader, column: Column, body: untyped) =
  ## Draws `body` in the font and size of one column of the main window; its distances scale with the size.
  let columnFont = r.look.fonts[column]
  k = columnFont.size.float32 / NormalFont.size.float32
  pushFont(face(columnFont), columnFont.size.float32)
  body
  popFont()
  k = 1

proc bodyText(r: Reader, content: string, wrap: float32) =
  ## The article text, also in the line spacing of the tab Darstellung.
  let reading = r.look.fonts[colReading]
  textFlow(content, wrap, face(reading), reading.size.float32, r.look.lineSpacing.float32 / 100)

proc headlineBlock(r: Reader, content: string, w: float32, back: bool) =
  let s = r.shown[r.sel]
  let words = strutils.splitWhitespace(content).len
  var host = ""
  try: host = parseUri(r.body.url).hostname except CatchableError: discard
  cursor(12, if back: px(44) else: 8'f32); headline(r.body.title, w - 40)
  if itemLink(): openInBrowser(r.body.url)   # the headline opens the article page, like `o`
  var meta = s.feedTitle
  if r.body.author.len > 0: meta.add "  ·  " & r.body.author
  meta.add "  ·  " & fromUnix(s.published).local.format("yyyy-MM-dd HH:mm") & "  ·  " & $max(words div 220, 1) & " min"
  if host.len > 0: meta.add "  ·  " & host
  help(meta, w - 40)

proc leadPictures(r: Reader, shown: string, w: float32, drawn: var seq[Texture]) =
  ## Pictures without a place in the text (above the text block, or the feed text is shown) come first.
  if not r.look.showImages: return
  for url in r.images:
    if ImageMarker & url notin shown: r.drawPicture(url, w, drawn)
  if r.images.len == 0 and r.feedPicture.len > 0 and r.textState == tsDone:   # the article has none: the feed's
    r.drawPicture(r.feedPicture, w, drawn)

proc stillLoading(r: Reader): bool =
  ## The text waits (at most WaitSec) for the full text and the pictures, so nothing moves once it is shown.
  result = (r.textState == tsLoading or r.picturesPending()) and epochTime() - r.selectedAt < WaitSec
  if result:
    discard SetTimer(r.dialog.hwnd, WaitTimer, 250, redrawTick)   # ends the wait on time even when nothing arrives
    text(" "); textColored("loading ...", HeatRgb)
  else:
    discard KillTimer(r.dialog.hwnd, WaitTimer)

proc textNote(r: Reader, pageText: bool) =
  case r.textState
  of tsLoading: textColored("loading full text ...", HeatRgb)
  of tsDone:
    if pageText and r.full.len == 0 and r.body.url.len > 0: textMuted("no full text found, feed text below (o opens the page)")
  of tsNone: discard

proc articleText(r: Reader, shown: string, w: float32, drawn: var seq[Texture]) =
  ## The text, with each picture where the article has it.
  var rest = shown
  while true:
    let at = rest.find(ImageMarker)
    if at < 0: break
    var stop = rest.find('\n', at)
    if stop < 0: stop = rest.len
    let before = rest[0 ..< at].strip()
    if before.len > 0: r.bodyText(before, w - 40)
    if r.look.showImages: r.drawPicture(rest[at + ImageMarker.len ..< stop], w, drawn)
    rest = rest[stop .. ^1]
  r.bodyText(rest.strip(), w - 40)

proc story(r: Reader, w: float32, back: bool) =
  let pageText = r.wantsPageText(r.body.text)
  # the longer of feed and page text (some feeds carry more than the page extraction finds); the feed's alone when
  # its text is complete or page text is switched off
  let content = if pageText and preferPage(r.body.text, r.full): r.full else: r.body.text
  r.headlineBlock(content, w, back)
  let shown = plainText(cutUtf8(content, MaxReadBytes))   # reader2 shows no inline styles
  var drawn: seq[Texture]
  r.leadPictures(shown, w, drawn)
  if r.stillLoading(): return
  r.textNote(pageText)
  text(" ")
  r.articleText(shown, w, drawn)
  text(" ")

proc drawRead*(r: Reader, x, w, h: float32, back = false) =
  ## `back`: layout Titelliste, the story stands in place of the list; a button (and Backspace) returns to it.
  if beginList("##read", x, ColumnsY, w, h):
    if r.toTop: scrollTo(0); r.toTop = false
    if r.pageScroll != 0: scrollBy(r.pageScroll); r.pageScroll = 0
    if back:
      cursor(12, 8)
      if button("< Back to the list", px(170), px(26)): r.reading = false
    if r.sel < 0:
      cursor(12, 10); textMuted("Select a story (j/k).")
    else:
      r.story(w, back)
  endCard()
