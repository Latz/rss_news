## Typesetting engine: turns an Edition into pages of positioned slots.
## Everything is measured with DirectWrite; text flows column to column through `fit`.
import std/[strutils, unicode, times, tables, os]
import model, d2d, hyphen

type
  Fonts* = object
    body*, head*, sans*: string

  StyleSpec = object
    family: string
    size: float32
    weight, style, align: uint32
    lead: float32            # line height as a multiple of size

  StyleSet* = object
    dw*: Com
    scale*: float32
    spec: array[TextStyle, StyleSpec]
    fmt: array[TextStyle, Com]
    mfmt: array[TextStyle, Com]      # same metrics, leading-aligned: line breaks match, justification skipped

const
  BaselineRatio = 0.78'f32   # baseline position inside a uniform line box

# ------------------------------------------------------------------ styles
proc makeFmt(styles: StyleSet, spec: StyleSpec, size: float32): Com =
  result = textFormat(styles.dw, spec.family, size, spec.weight, spec.style)
  if result == nil: return
  setAlign(result, spec.align)
  setLineSpacing(result, size * spec.lead, size * spec.lead * BaselineRatio)

proc newStyleSet*(dwrite: Com, scale: float32, fonts: Fonts): StyleSet =
  result.dw = dwrite
  result.scale = scale
  template sp(textStyle: TextStyle, familyName: string, pointSize: float32, weightValue, stretchValue, alignValue: uint32, leadingValue: float32) =
    result.spec[textStyle] = StyleSpec(family: familyName, size: pointSize * scale, weight: weightValue, style: stretchValue, align: alignValue, lead: leadingValue)
  sp tsMasthead,    fonts.head, 68, FontWeightBold,     FontStyleNormal, 2, 1.15
  sp tsMastSub,     fonts.sans, 12, FontWeightNormal,   FontStyleNormal, 2, 1.3
  sp tsFolio,       fonts.sans, 11, FontWeightNormal,   FontStyleNormal, 0, 1.3
  sp tsSection,     fonts.head, 30, FontWeightBold,     FontStyleNormal, 0, 1.2
  sp tsKicker,      fonts.sans, 11, FontWeightSemiBold, FontStyleNormal, 0, 1.3
  sp tsHeadLead,    fonts.head, 48, FontWeightBold,     FontStyleNormal, 0, 1.08
  sp tsHeadFeature, fonts.head, 42, FontWeightBold,     FontStyleNormal, 0, 1.1
  sp tsHead,        fonts.head, 26, FontWeightBold,     FontStyleNormal, 0, 1.12
  sp tsHeadSmall,   fonts.head, 20, FontWeightBold,     FontStyleNormal, 0, 1.15
  sp tsDeck,        fonts.body, 18, FontWeightNormal,   FontStyleItalic, 0, 1.35
  sp tsByline,      fonts.sans, 11.5, FontWeightNormal, FontStyleNormal, 0, 1.3
  sp tsBody,        fonts.body, 16, FontWeightNormal,   FontStyleNormal, 3, 1.5
  sp tsDropCap,     fonts.head, 80, FontWeightBold,     FontStyleNormal, 0, 1.0
  sp tsBrief,       fonts.body, 14.5, FontWeightNormal, FontStyleNormal, 3, 1.42
  sp tsDoneTitle,   fonts.body, 40, FontWeightNormal,   FontStyleItalic, 2, 1.25
  sp tsDoneSub,     fonts.sans, 15, FontWeightNormal,   FontStyleNormal, 2, 1.5
  sp tsHint,        fonts.sans, 12, FontWeightNormal,   FontStyleNormal, 2, 1.4
  for style in TextStyle:
    result.fmt[style] = makeFmt(result, result.spec[style], result.spec[style].size)
    if result.spec[style].align == 3:
      var styleSpec = result.spec[style]
      styleSpec.align = 0
      result.mfmt[style] = makeFmt(result, styleSpec, styleSpec.size)

proc free*(styles: var StyleSet) =
  for style in TextStyle:
    release styles.fmt[style]
    release styles.mfmt[style]
    styles.fmt[style] = nil
    styles.mfmt[style] = nil

proc baseSize*(styles: StyleSet, style: TextStyle): float32 = styles.spec[style].size

proc lineHeight*(styles: StyleSet, style: TextStyle, size: float32 = 0): float32 =
  (if size > 0: size else: styles.spec[style].size) * styles.spec[style].lead

proc layoutOf*(styles: StyleSet, txt: openArray[uint16], first, count: int, style: TextStyle,
               size, w, h: float32, boldLen = 0, measure = false): Com =
  ## Creates a DirectWrite layout (caller releases). `size` 0 = style default. `measure` selects the
  ## leading-aligned twin of a justified style: identical line breaks, no justification work.
  if count <= 0: return nil
  var fmt = if measure and styles.mfmt[style] != nil: styles.mfmt[style] else: styles.fmt[style]
  var owned = false
  if size > 0 and abs(size - styles.spec[style].size) > 0.01:
    fmt = makeFmt(styles, styles.spec[style], size)
    owned = true
  result = textLayout(styles.dw, unsafeAddr txt[first], count, fmt, w, h)
  if result != nil and boldLen > 0:
    setFontWeight(result, FontWeightBold, 0, min(boldLen, count))
  if owned: release fmt

proc measureH*(styles: StyleSet, txt: seq[uint16], style: TextStyle, size, w: float32, boldLen = 0): float32 =
  if txt.len == 0: return 0

  let layout = layoutOf(styles, txt, 0, txt.len, style, size, w, 100000, boldLen)
  if layout == nil: return 0
  result = metrics(layout).height
  release layout

proc measureW*(styles: StyleSet, txt: seq[uint16], style: TextStyle, size: float32): float32 =
  let layout = layoutOf(styles, txt, 0, txt.len, style, size, 100000, 100000)
  if layout == nil: return 0
  result = metrics(layout).widthWithWs
  release layout

proc fit*(styles: StyleSet, txt: seq[uint16], pos: int, style: TextStyle, w, h: float32,
          size: float32 = 0, boldLen = 0): tuple[n: int, used: float32] =
  ## How many UTF-16 units starting at `pos` fit into a w x h box, and the height they use.
  let rest = txt.len - pos
  if rest <= 0: return (0, 0'f32)
  let lineHeight = styles.lineHeight(style, size)
  let fontSize = if size > 0: size else: styles.spec[style].size
  var cpl = max(12.0'f32, w / (fontSize * 0.40'f32))      # generous average; widened below if it proves too small
  while true:
    let want = min(rest, int((h / lineHeight + 3) * cpl))
    let layout = layoutOf(styles, txt, pos, want, style, size, w, 100000, boldLen, measure = true)
    if layout == nil: return (0, 0'f32)
    let lines = lineMetrics(layout)
    release layout
    var acc = 0'f32
    var cnt = 0
    var n = 0
    for line in lines:
      if acc + line.height > h + 0.5: break
      acc += line.height
      n += int line.length
      inc cnt
    if cnt == lines.len and want < rest:
      cpl *= 1.6'f32                                # window exhausted before the box was full: retry bigger
      continue
    return (n, acc)

# ------------------------------------------------------------------ text helpers
const
  WeekDays = ["Montag", "Dienstag", "Mittwoch", "Donnerstag", "Freitag", "Samstag", "Sonntag"]
  Months = ["Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August",
            "September", "Oktober", "November", "Dezember"]

proc editionDate*(edition: Edition): DateTime =
  try: result = parse(edition.id[0 .. 9], "yyyy-MM-dd")
  except CatchableError: result = now()

proc dateLong*(date: DateTime): string =
  # DateTime.weekday: dMon..dSun
  WeekDays[ord(date.weekday)] & ", " & $date.monthday & ". " & Months[ord(date.month) - 1] & " " & $date.year

proc editionName*(typesetter: EditionType): string =
  case typesetter
  of etMorning: "Morgen-Ausgabe"
  of etEvening: "Abend-Ausgabe"
  of etSpecial: "Sonder-Ausgabe"

proc clampText(text: string, maxChars: int): string =
  if text.len <= maxChars: return text
  var cut = -1
  var i = maxChars
  while i > maxChars * 6 div 10:
    if text[i] == '\n' and i > 0 and text[i-1] == '\n': cut = i; break
    if text[i] == ' ' and text[i-1] in {'.', '!', '?', '"'}: cut = i; break
    dec i
  if cut > 0: return text[0 ..< cut].strip()
  i = maxChars
  while i > 0 and text[i] != ' ': dec i
  text[0 ..< max(i, 1)].strip() & "…"

proc bodyUnits*(article: Article, maxChars: int, indentFirst: bool): seq[uint16] =
  let src = clampText((if article.fullContent.len > 0: article.fullContent else: article.teaser).strip(), maxChars)
  var text = ""
  var k = 0
  for paragraph in src.split("\n\n"):
    let cleaned = paragraph.replace("\n", " ").strip()
    if cleaned.len == 0: continue
    if k > 0: text.add '\n'
    if k > 0 or indentFirst: text.add " "
    text.add cleaned
    inc k
  toUtf16(hyphenate text)

proc bylineText(article: Article): string =
  var parts: seq[string]
  if article.publisher.len > 0: parts.add article.publisher
  if article.author.len > 0 and article.author != article.publisher: parts.add "von " & article.author
  if article.publishedAt > 0:
    parts.add fromUnix(article.publishedAt).local.format("HH:mm") & " Uhr"
  parts.join(" · ")

proc kickerText(article: Article): string =
  unicode.toUpper(if article.category.len > 0: article.category else: article.publisher)

# ------------------------------------------------------------------ typesetter
type
  TS = object
    ss: StyleSet
    W, H, scale: float32
    margin, gutter, colW, bottom, contentTop, colTop: float32
    cols, col: int
    y: float32
    pages: seq[PageLayout]
    ruleTop: seq[float32]       # per page: where vertical column rules start
    images: int

proc colX(typesetter: TS, column: int): float32 = typesetter.margin + float32(column) * (typesetter.colW + typesetter.gutter)
proc fullW(typesetter: TS): float32 = typesetter.W - 2 * typesetter.margin
proc remaining(typesetter: TS): float32 = typesetter.bottom - typesetter.y

proc newPage(typesetter: var TS) =
  typesetter.pages.add PageLayout(pageNumber: typesetter.pages.len + 1)
  typesetter.ruleTop.add typesetter.contentTop
  typesetter.col = 0
  typesetter.colTop = typesetter.contentTop
  typesetter.y = typesetter.colTop

proc advanceCol(typesetter: var TS) =
  inc typesetter.col
  if typesetter.col >= typesetter.cols: typesetter.newPage()
  else: typesetter.y = typesetter.colTop

proc add(typesetter: var TS, text: PageSlot) = typesetter.pages[^1].slots.add text

proc textSlot(typesetter: TS, style: TextStyle, txt: seq[uint16], x, y, w, h: float32, id = "",
              align = -1, size = 0'f32, bold = 0, clip = false): PageSlot =
  PageSlot(kind: skText, style: style, text: txt, rect: [x, y, w, h], articleId: id, columnCount: typesetter.cols,
           align: (if align >= 0: align else: -1), size: size, boldLen: bold, clip: clip)

proc hrule(typesetter: var TS, x, y, w: float32, kind = skHRule) =
  typesetter.add PageSlot(kind: kind, rect: [x, y, w, 0'f32], columnCount: typesetter.cols)

proc emitText(typesetter: var TS, style: TextStyle, text: string, x, w: float32, id: string,
              size = 0'f32, align = -1): float32 =
  ## Places a single block at the cursor and returns its height.
  let utf16 = toUtf16(text)
  let h = typesetter.ss.measureH(utf16, style, size, w)
  if h > 0:
    var slot = typesetter.textSlot(style, utf16, x, typesetter.y, w, h, id, align, size)
    typesetter.add slot
  h

proc imageHeight(typesetter: TS, article: Article, w: float32): float32 =
  discard typesetter
  if article.imageW <= 0 or article.imageH <= 0: return 0
  let ratio = clamp(float32(article.imageH) / float32(article.imageW), 0.45'f32, 0.75'f32)
  w * ratio

proc flowBody(typesetter: var TS, article: Article, txt: seq[uint16], dropCap: bool) =
  let text = typesetter.scale
  let lineHeight = typesetter.ss.lineHeight(tsBody)
  var pos = 0
  if dropCap and txt.len > 1 and isAlpha(Rune(int txt[0])):
    # the paragraph is not indented when it opens with an initial; txt[0] is the letter
    let capSize = (2 * lineHeight + 0.69'f32 * typesetter.ss.baseSize(tsBody)) / 0.69'f32
    let letter = @[txt[0]]
    let capW = typesetter.ss.measureW(letter, tsDropCap, capSize) + 7 * text
    if typesetter.y > typesetter.colTop + 1 and typesetter.remaining < 4 * lineHeight: typesetter.advanceCol()
    let (n, used) = typesetter.ss.fit(txt, 1, tsBody, typesetter.colW - capW, 3 * lineHeight)
    let x = typesetter.colX(typesetter.col)
    let baseY = typesetter.y + 2 * lineHeight + lineHeight * BaselineRatio
    typesetter.add typesetter.textSlot(tsDropCap, letter, x, baseY - capSize * BaselineRatio, capW, capSize, article.id, 0, capSize)
    let take = min(txt.len - 1, n + 400)
    typesetter.add typesetter.textSlot(tsBody, txt[1 ..< 1 + take], x + capW, typesetter.y, typesetter.colW - capW, used, article.id, clip = true)
    pos = 1 + n
    typesetter.y += (if pos >= txt.len: max(used, 3 * lineHeight) else: used)
  while pos < txt.len:
    if typesetter.remaining < 2 * lineHeight and typesetter.y > typesetter.colTop + lineHeight: typesetter.advanceCol(); continue
    let (n, used) = typesetter.ss.fit(txt, pos, tsBody, typesetter.colW, typesetter.remaining)
    if n == 0:
      if typesetter.y <= typesetter.colTop + 1: break      # box too small to ever fit a line; give up on the rest
      typesetter.advanceCol(); continue
    var count = n
    var usedCopy = used
    var lastChunk = false
    if pos + n < txt.len:
      # widow/orphan control: never leave a single line of a paragraph alone at the top of the next
      # column, nor the lone first line of a paragraph at the bottom of this one
      let cpl = typesetter.colW / (typesetter.ss.baseSize(tsBody) * 0.5'f32)
      var nextNl = pos + n
      while nextNl < txt.len and txt[nextNl] != 10'u16: inc nextNl
      if nextNl > pos + n and float32(nextNl - (pos + n)) < cpl * 1.3'f32 and used > 3 * lineHeight:
        let fitted = typesetter.ss.fit(txt, pos, tsBody, typesetter.colW, used - lineHeight + 0.5'f32)
        if fitted.n > 0:
          count = fitted.n
          usedCopy = fitted.used
      var lastNl = -1
      var k = pos + count - 2
      while k > pos and k > pos + count - int(cpl * 1.4'f32):
        if txt[k] == 10'u16:
          lastNl = k
          break
        dec k
      if lastNl > pos + int(cpl * 2) and typesetter.col < typesetter.cols - 1:
        count = lastNl + 1 - pos
        usedCopy = typesetter.ss.fit(txt[0 ..< pos + count], pos, tsBody, typesetter.colW, typesetter.remaining).used
    if pos + n < txt.len and typesetter.col == typesetter.cols - 1:
      # Last column of the page: if only a few lines would spill onto a fresh page, end the
      # excerpt at the last sentence boundary instead of leaving an almost empty page behind.
      let cpl = typesetter.colW / (typesetter.ss.baseSize(tsBody) * 0.5'f32)
      if float32(txt.len - (pos + n)) / cpl <= 6:
        var k = pos + n - 1
        while k > pos + n div 2 and txt[k] notin [uint16('.'), uint16('!'), uint16('?')]: dec k
        if k > pos + n div 2:
          count = k + 1 - pos
          usedCopy = typesetter.ss.fit(txt[0 ..< pos + count], pos, tsBody, typesetter.colW, typesetter.remaining).used
          lastChunk = true
    let take = if lastChunk: count else: min(txt.len - pos, count + 400)
    typesetter.add typesetter.textSlot(tsBody, txt[pos ..< pos + take], typesetter.colX(typesetter.col), typesetter.y, typesetter.colW, usedCopy, article.id, clip = true)
    typesetter.y += usedCopy
    pos += count
    if lastChunk: pos = txt.len
    elif pos < txt.len: typesetter.advanceCol()

proc placeArticle(typesetter: var TS, article: Article, headStyle: TextStyle, dropCap, allowImage: bool, maxChars: int,
                  deck: bool) =
  let text = typesetter.scale
  let w = typesetter.colW
  let lineHeight = typesetter.ss.lineHeight(tsBody)
  let kickerUtf16 = toUtf16(kickerText article)
  let headlineUtf16 = toUtf16(article.title)
  let bylineUtf16 = toUtf16(bylineText article)
  let deckUtf16 = if deck and article.teaser.len > 0 and article.teaser.len < 240 and article.fullContent.len > 0:
             toUtf16(article.teaser) else: @[]
  let need = typesetter.ss.measureH(kickerUtf16, tsKicker, 0, w) + typesetter.ss.measureH(headlineUtf16, headStyle, 0, w) +
             typesetter.ss.measureH(bylineUtf16, tsByline, 0, w) + typesetter.ss.measureH(deckUtf16, tsDeck, 15 * text, w) + 3 * lineHeight + 22 * text
  if typesetter.y > typesetter.colTop + 1:
    if need > typesetter.remaining: typesetter.advanceCol()
  if typesetter.y > typesetter.colTop + 1:
    typesetter.y += 4 * text
    typesetter.hrule(typesetter.colX(typesetter.col), typesetter.y, w)
    typesetter.y += 12 * text
  let x = typesetter.colX(typesetter.col)
  typesetter.y += typesetter.emitText(tsKicker, kickerText article, x, w, article.id) + 3 * text
  typesetter.y += typesetter.emitText(headStyle, article.title, x, w, article.id) + 4 * text
  if deckUtf16.len > 0: typesetter.y += typesetter.emitText(tsDeck, article.teaser, x, w, "", 15 * text) + 4 * text
  typesetter.y += typesetter.emitText(tsByline, bylineText article, x, w, "") + 8 * text
  if allowImage and typesetter.images < 4:
    let imageHeight = typesetter.imageHeight(article, w)
    if imageHeight > 0 and typesetter.remaining > imageHeight + 6 * lineHeight:
      typesetter.add PageSlot(kind: skImage, rect: [x, typesetter.y, w, imageHeight], articleId: article.id, columnCount: typesetter.cols)
      typesetter.y += imageHeight + 10 * text
      inc typesetter.images
  typesetter.flowBody(article, bodyUnits(article, maxChars, not dropCap), dropCap)
  typesetter.y += 14 * text

proc placeSpanning(typesetter: var TS, article: Article, headStyle: TextStyle, withImage: bool, maxHeadFrac: float32) =
  ## Headline block across the full page width (lead story / feature opener).
  let text = typesetter.scale
  let x = typesetter.margin
  let w = typesetter.fullW
  typesetter.y += typesetter.emitText(tsKicker, kickerText article, x, w, article.id) + 4 * text
  # shrink the big headline on narrow windows so it never takes over the page
  let headSize = typesetter.ss.baseSize(headStyle) * clamp(w / (1100 * text), 0.62'f32, 1.0'f32)
  typesetter.y += typesetter.emitText(headStyle, article.title, x, w * maxHeadFrac, article.id, size = headSize) + 6 * text
  if article.teaser.len > 0 and article.fullContent.len > 0:
    typesetter.y += typesetter.emitText(tsDeck, article.teaser, x, w * 0.72'f32, "") + 6 * text
  typesetter.y += typesetter.emitText(tsByline, bylineText article, x, w, "") + 10 * text
  if withImage:
    let ih0 = typesetter.imageHeight(article, w)
    let imageHeight = min(ih0, (typesetter.bottom - typesetter.y) * 0.42'f32)
    if imageHeight > 40 * text:
      typesetter.add PageSlot(kind: skImage, rect: [x, typesetter.y, w, imageHeight], articleId: article.id, columnCount: typesetter.cols)
      typesetter.y += imageHeight + 12 * text
      inc typesetter.images
  typesetter.hrule(x, typesetter.y, w)
  typesetter.y += 12 * text
  typesetter.colTop = typesetter.y
  typesetter.ruleTop[^1] = typesetter.y

proc masthead(typesetter: var TS, edition: Edition, count, minutes: int) =
  let text = typesetter.scale
  let x = typesetter.margin
  let w = typesetter.fullW
  typesetter.y = 26 * text
  typesetter.hrule(x, typesetter.y, w, skDoubleRule)
  typesetter.y += 10 * text
  var mastheadHeight = typesetter.emitText(tsMastSub, unicode.toUpper(editionName edition.editionType), x, w / 2, "", align = 0)
  discard typesetter.emitText(tsMastSub, unicode.toUpper(dateLong editionDate edition), x + w / 2, w / 2, "", align = 1)
  typesetter.y += mastheadHeight + 6 * text
  typesetter.hrule(x, typesetter.y, w)
  typesetter.y += 4 * text
  let fontSize = min(68 * text, w / 8.5'f32)
  typesetter.y += typesetter.emitText(tsMasthead, "Papercut", x, w, "", size = fontSize) + 2 * text
  typesetter.hrule(x, typesetter.y, w)
  typesetter.y += 5 * text
  mastheadHeight = typesetter.emitText(tsMastSub, $count & " Beiträge · ca. " & $minutes & " Minuten Lesezeit · Keine Endlosigkeit",
                  x, w, "", align = 2)
  typesetter.y += mastheadHeight + 5 * text
  typesetter.hrule(x, typesetter.y, w, skDoubleRule)
  typesetter.y += 16 * text
  typesetter.colTop = typesetter.y                # cover columns start below the masthead; other pages use contentTop

proc sectionHeader(typesetter: var TS, title: string) =
  let text = typesetter.scale
  typesetter.y += typesetter.emitText(tsSection, title, typesetter.margin, typesetter.fullW, "") + 4 * text
  typesetter.hrule(typesetter.margin, typesetter.y, typesetter.fullW, skDoubleRule)
  typesetter.y += 14 * text
  typesetter.colTop = typesetter.y
  typesetter.ruleTop[^1] = typesetter.y

proc placeBrief(typesetter: var TS, article: Article) =
  let text = typesetter.scale
  var head = article.title.strip()
  if head.len > 0 and head[^1] notin {'.', '!', '?', ':'}: head.add "."
  let tease = clampText(article.teaser.strip().replace("\n", " "), 300)
  let utf16 = toUtf16(hyphenate(head & " " & tease))
  let boldN = toUtf16(hyphenate head).len
  let h = typesetter.ss.measureH(utf16, tsBrief, 0, typesetter.colW, boldN)
  if typesetter.y > typesetter.colTop + 1 and h + 10 * text > typesetter.remaining: typesetter.advanceCol()
  if typesetter.y > typesetter.colTop + 1:
    typesetter.hrule(typesetter.colX(typesetter.col), typesetter.y - 5 * text, typesetter.colW)
  typesetter.add typesetter.textSlot(tsBrief, utf16, typesetter.colX(typesetter.col), typesetter.y, typesetter.colW, h, article.id, bold = boldN)
  typesetter.y += h + 11 * text

proc placeBriefHere(typesetter: var TS, article: Article): bool =
  ## Like placeBrief but never opens a page; false when the item does not fit.
  let text = typesetter.scale
  var head = article.title.strip()
  if head.len > 0 and head[^1] notin {'.', '!', '?', ':'}: head.add "."
  let tease = clampText(article.teaser.strip().replace("\n", " "), 300)
  let utf16 = toUtf16(hyphenate(head & " " & tease))
  let boldN = toUtf16(hyphenate head).len
  let h = typesetter.ss.measureH(utf16, tsBrief, 0, typesetter.colW, boldN)
  if typesetter.y > typesetter.colTop + 1 and h + 10 * text > typesetter.remaining:
    if typesetter.col >= typesetter.cols - 1: return false
    typesetter.advanceCol()
  if h > typesetter.remaining: return false
  if typesetter.y > typesetter.colTop + 1: typesetter.hrule(typesetter.colX(typesetter.col), typesetter.y - 5 * text, typesetter.colW)
  typesetter.add typesetter.textSlot(tsBrief, utf16, typesetter.colX(typesetter.col), typesetter.y, typesetter.colW, h, article.id, bold = boldN)
  typesetter.y += h + 11 * text
  true

proc columnCount*(logicalW: float32): int =
  if logicalW < 640: 1 elif logicalW < 1180: 2 else: 3

proc typeset*(edition: Edition, styles: StyleSet, W, H: float32): seq[PageLayout] =
  ## Lays an edition out for a window of W x H pixels (ss.scale already folded into the styles).
  var typesetter = TS(ss: styles, W: W, H: H, scale: styles.scale)
  let text = styles.scale
  typesetter.cols = columnCount(W / text)
  typesetter.margin = (if W / text < 700: 24 else: 52) * text
  typesetter.gutter = 30 * text
  typesetter.colW = (W - 2 * typesetter.margin - float32(typesetter.cols - 1) * typesetter.gutter) / float32(typesetter.cols)
  typesetter.bottom = H - 40 * text
  var words = 0
  var arts: seq[Article]
  for id in edition.order:
    if id in edition.articles:
      let article = edition.articles[id]
      arts.add article
      words += (if article.fullContent.len > 0: article.fullContent.len else: article.teaser.len) div 6
  let minutes = max(1, words div 220)

  var lead: seq[Article]
  var secondary: seq[Article]
  var features: seq[Article]
  var briefs: seq[Article]
  for article in arts:
    case article.role
    of roleLeadStory: lead.add article
    of roleSecondary: secondary.add article
    of roleFeature: features.add article
    of roleBrief: briefs.add article

  typesetter.contentTop = 36 * text + 30 * text
  typesetter.newPage()
  typesetter.masthead(edition, arts.len, minutes)
  typesetter.ruleTop[^1] = typesetter.colTop
  if lead.len > 0:
    typesetter.placeSpanning(lead[0], tsHeadLead, true, 0.92)
    typesetter.flowBody(lead[0], bodyUnits(lead[0], 3600, false), true)
    typesetter.y += 14 * text
  for article in secondary:
    typesetter.placeArticle(article, tsHead, false, true, 1900, true)

  if features.len > 0 and briefs.len > 2:
    # spare columns before the feature page: fill them with the first half of the briefs
    let colH = typesetter.bottom - typesetter.colTop
    if float32(typesetter.cols - 1 - typesetter.col) + typesetter.remaining / colH >= 1.0:
      if typesetter.remaining < 0.25'f32 * colH and typesetter.col < typesetter.cols - 1: typesetter.advanceCol()
      if typesetter.y > typesetter.colTop + 1:
        typesetter.y += 4 * text
        typesetter.hrule(typesetter.colX(typesetter.col), typesetter.y, typesetter.colW)
        typesetter.y += 12 * text
      typesetter.y += typesetter.emitText(tsHeadSmall, "Kurz notiert", typesetter.colX(typesetter.col), typesetter.colW, "") + 8 * text
      var placed = 0
      for article in briefs:
        if placed >= max(0, briefs.len - 3) or not typesetter.placeBriefHere(article): break
        inc placed
      briefs = briefs[placed .. ^1]
  for i, article in features:
    if i == 0:
      typesetter.newPage()
      typesetter.placeSpanning(article, tsHeadFeature, true, 0.9)
      typesetter.flowBody(article, bodyUnits(article, 7000, false), true)
      typesetter.y += 14 * text
    else:
      typesetter.placeArticle(article, tsHead, true, true, 7000, true)

  if briefs.len > 0:
    typesetter.newPage()
    typesetter.sectionHeader("Kurzmeldungen")
    for article in briefs: typesetter.placeBrief(article)

  # drop a trailing empty page (cursor moved on but nothing was placed)
  while typesetter.pages.len > 1 and typesetter.pages[^1].slots.len == 0:
    typesetter.pages.setLen typesetter.pages.len - 1
    typesetter.ruleTop.setLen typesetter.ruleTop.len - 1

  # page furniture: folio line, vertical column rules, page numbers
  let total = typesetter.pages.len
  for i in 0 ..< total:
    let page = addr typesetter.pages[i]
    if i > 0:
      let fy = 30 * text
      let left = toUtf16(unicode.toUpper("Papercut · " & editionName(edition.editionType) & " · " & dateLong(editionDate edition)))
      let right = toUtf16("SEITE " & $(i + 1) & " / " & $total)
      page.slots.add PageSlot(kind: skText, style: tsFolio, text: left,
                            rect: [typesetter.margin, fy, typesetter.fullW * 0.7'f32, 16 * text], columnCount: typesetter.cols)
      page.slots.add PageSlot(kind: skText, style: tsFolio, text: right, align: 1,
                            rect: [typesetter.margin + typesetter.fullW * 0.7'f32, fy, typesetter.fullW * 0.3'f32, 16 * text], columnCount: typesetter.cols)
      page.slots.add PageSlot(kind: skHRule, rect: [typesetter.margin, fy + 20 * text, typesetter.fullW, 0'f32], columnCount: typesetter.cols)
    for column in 1 ..< typesetter.cols:
      let ruleX = typesetter.colX(column) - typesetter.gutter / 2
      page.slots.add PageSlot(kind: skVRule, rect: [ruleX, typesetter.ruleTop[i], 0'f32, typesetter.bottom - typesetter.ruleTop[i]],
                            columnCount: typesetter.cols)
  result = typesetter.pages

# ------------------------------------------------------------------ typeset cache (binary)
const LayoutVersion = 4          # bump whenever the typesetting algorithm changes

proc layoutKey*(W, H, scale: float32, fonts: Fonts): string =
  "PCL" & $LayoutVersion & "|" & $int(W) & "x" & $int(H) & "|" & $scale & "|" & fonts.body & "|" & fonts.head & "|" & fonts.sans

proc saveLayout*(path, key: string, pages: seq[PageLayout]) =
  ## Compact binary dump of a finished typeset so the next start can skip DirectWrite measuring entirely.
  var buffer = newStringOfCap(256 * 1024)
  proc put32(buffer: var string, value: int32) =
    var x = value
    buffer.setLen buffer.len + 4
    copyMem(addr buffer[buffer.len - 4], addr x, 4)
  proc putF(buffer: var string, value: float32) =
    var x = value
    buffer.setLen buffer.len + 4
    copyMem(addr buffer[buffer.len - 4], addr x, 4)
  proc putS(buffer: var string, value: string) =
    buffer.put32 int32 value.len
    buffer.add value
  buffer.putS key
  buffer.put32 int32 pages.len
  for page in pages:
    buffer.put32 int32 page.pageNumber
    buffer.put32 int32 page.slots.len
    for slot in page.slots:
      buffer.add char(ord slot.kind)
      buffer.add char(ord slot.style)
      buffer.add char(slot.align + 1)
      buffer.add char(if slot.clip: 1 else: 0)
      buffer.add char(slot.columnCount)
      for value in slot.rect: buffer.putF value
      buffer.putF slot.size
      buffer.put32 int32 slot.boldLen
      buffer.putS slot.articleId
      buffer.put32 int32 slot.text.len
      if slot.text.len > 0:
        buffer.setLen buffer.len + slot.text.len * 2
        copyMem(addr buffer[buffer.len - slot.text.len * 2], unsafeAddr slot.text[0], slot.text.len * 2)
  try:
    writeFile path & ".tmp", buffer
    moveFile path & ".tmp", path
  except CatchableError: discard

proc loadLayout*(path, key: string): seq[PageLayout] =
  ## Empty result = no usable cache (missing, other window size/fonts/version, or corrupt).
  var buffer: string
  try: buffer = readFile path
  except CatchableError: return
  var position = 0
  proc ok(n: int): bool = position + n <= buffer.len
  template get32(): int32 =
    var x: int32
    if not ok(4): return @[]
    copyMem(addr x, unsafeAddr buffer[position], 4)
    position += 4
    x
  template getF(): float32 =
    var x: float32
    if not ok(4): return @[]
    copyMem(addr x, unsafeAddr buffer[position], 4)
    position += 4
    x
  template getS(): string =
    let n = int get32()
    if n < 0 or not ok(n): return @[]
    let value = buffer[position ..< position + n]
    position += n
    value
  if getS() != key: return
  let pageCount = int get32()
  if pageCount <= 0 or pageCount > 1000: return
  for _ in 0 ..< pageCount:
    var page = PageLayout(pageNumber: int get32())
    let slotCount = int get32()
    if slotCount < 0 or slotCount > 100000: return @[]
    for _ in 0 ..< slotCount:
      if not ok(5): return @[]
      var slot = PageSlot(kind: SlotKind(ord buffer[position]), style: TextStyle(ord buffer[position + 1]), align: ord(buffer[position + 2]) - 1,
                        clip: buffer[position + 3] != char(0), columnCount: ord buffer[position + 4])
      position += 5
      for i in 0 .. 3: slot.rect[i] = getF()
      slot.size = getF()
      slot.boldLen = int get32()
      slot.articleId = getS()
      let slotLength = int get32()
      if slotLength < 0 or not ok(slotLength * 2): return @[]
      if slotLength > 0:
        slot.text = newSeq[uint16](slotLength)
        copyMem(addr slot.text[0], unsafeAddr buffer[position], slotLength * 2)
        position += slotLength * 2
      page.slots.add slot
    result.add page
