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
proc makeFmt(ss: StyleSet, sp: StyleSpec, size: float32): Com =
  result = textFormat(ss.dw, sp.family, size, sp.weight, sp.style)
  if result == nil: return
  setAlign(result, sp.align)
  setLineSpacing(result, size * sp.lead, size * sp.lead * BaselineRatio)

proc newStyleSet*(dw: Com, scale: float32, f: Fonts): StyleSet =
  result.dw = dw
  result.scale = scale
  template sp(ts: TextStyle, fam: string, sz: float32, wt, st, al: uint32, ld: float32) =
    result.spec[ts] = StyleSpec(family: fam, size: sz * scale, weight: wt, style: st, align: al, lead: ld)
  sp tsMasthead,    f.head, 68, FontWeightBold,     FontStyleNormal, 2, 1.15
  sp tsMastSub,     f.sans, 12, FontWeightNormal,   FontStyleNormal, 2, 1.3
  sp tsFolio,       f.sans, 11, FontWeightNormal,   FontStyleNormal, 0, 1.3
  sp tsSection,     f.head, 30, FontWeightBold,     FontStyleNormal, 0, 1.2
  sp tsKicker,      f.sans, 11, FontWeightSemiBold, FontStyleNormal, 0, 1.3
  sp tsHeadLead,    f.head, 48, FontWeightBold,     FontStyleNormal, 0, 1.08
  sp tsHeadFeature, f.head, 42, FontWeightBold,     FontStyleNormal, 0, 1.1
  sp tsHead,        f.head, 26, FontWeightBold,     FontStyleNormal, 0, 1.12
  sp tsHeadSmall,   f.head, 20, FontWeightBold,     FontStyleNormal, 0, 1.15
  sp tsDeck,        f.body, 18, FontWeightNormal,   FontStyleItalic, 0, 1.35
  sp tsByline,      f.sans, 11.5, FontWeightNormal, FontStyleNormal, 0, 1.3
  sp tsBody,        f.body, 16, FontWeightNormal,   FontStyleNormal, 3, 1.5
  sp tsDropCap,     f.head, 80, FontWeightBold,     FontStyleNormal, 0, 1.0
  sp tsBrief,       f.body, 14.5, FontWeightNormal, FontStyleNormal, 3, 1.42
  sp tsDoneTitle,   f.body, 40, FontWeightNormal,   FontStyleItalic, 2, 1.25
  sp tsDoneSub,     f.sans, 15, FontWeightNormal,   FontStyleNormal, 2, 1.5
  sp tsHint,        f.sans, 12, FontWeightNormal,   FontStyleNormal, 2, 1.4
  for ts in TextStyle:
    result.fmt[ts] = makeFmt(result, result.spec[ts], result.spec[ts].size)
    if result.spec[ts].align == 3:
      var ms = result.spec[ts]
      ms.align = 0
      result.mfmt[ts] = makeFmt(result, ms, ms.size)

proc free*(ss: var StyleSet) =
  for ts in TextStyle:
    release ss.fmt[ts]
    release ss.mfmt[ts]
    ss.fmt[ts] = nil
    ss.mfmt[ts] = nil

proc baseSize*(ss: StyleSet, ts: TextStyle): float32 = ss.spec[ts].size

proc lineHeight*(ss: StyleSet, ts: TextStyle, size: float32 = 0): float32 =
  (if size > 0: size else: ss.spec[ts].size) * ss.spec[ts].lead

proc layoutOf*(ss: StyleSet, txt: openArray[uint16], first, count: int, ts: TextStyle,
               size, w, h: float32, boldLen = 0, measure = false): Com =
  ## Creates a DirectWrite layout (caller releases). `size` 0 = style default. `measure` selects the
  ## leading-aligned twin of a justified style: identical line breaks, no justification work.
  if count <= 0: return nil
  var fmt = if measure and ss.mfmt[ts] != nil: ss.mfmt[ts] else: ss.fmt[ts]
  var owned = false
  if size > 0 and abs(size - ss.spec[ts].size) > 0.01:
    fmt = makeFmt(ss, ss.spec[ts], size)
    owned = true
  result = textLayout(ss.dw, unsafeAddr txt[first], count, fmt, w, h)
  if result != nil and boldLen > 0:
    setFontWeight(result, FontWeightBold, 0, min(boldLen, count))
  if owned: release fmt

proc measureH*(ss: StyleSet, txt: seq[uint16], ts: TextStyle, size, w: float32, boldLen = 0): float32 =
  if txt.len == 0: return 0

  let l = layoutOf(ss, txt, 0, txt.len, ts, size, w, 100000, boldLen)
  if l == nil: return 0
  result = metrics(l).height
  release l

proc measureW*(ss: StyleSet, txt: seq[uint16], ts: TextStyle, size: float32): float32 =
  let l = layoutOf(ss, txt, 0, txt.len, ts, size, 100000, 100000)
  if l == nil: return 0
  result = metrics(l).widthWithWs
  release l

proc fit*(ss: StyleSet, txt: seq[uint16], pos: int, ts: TextStyle, w, h: float32,
          size: float32 = 0, boldLen = 0): tuple[n: int, used: float32] =
  ## How many UTF-16 units starting at `pos` fit into a w x h box, and the height they use.
  let rest = txt.len - pos
  if rest <= 0: return (0, 0'f32)
  let lh = ss.lineHeight(ts, size)
  let sz = if size > 0: size else: ss.spec[ts].size
  var cpl = max(12.0'f32, w / (sz * 0.40'f32))      # generous average; widened below if it proves too small
  while true:
    let want = min(rest, int((h / lh + 3) * cpl))
    let l = layoutOf(ss, txt, pos, want, ts, size, w, 100000, boldLen, measure = true)
    if l == nil: return (0, 0'f32)
    let lines = lineMetrics(l)
    release l
    var acc = 0'f32
    var cnt = 0
    var n = 0
    for ln in lines:
      if acc + ln.height > h + 0.5: break
      acc += ln.height
      n += int ln.length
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

proc editionDate*(ed: Edition): DateTime =
  try: result = parse(ed.id[0 .. 9], "yyyy-MM-dd")
  except CatchableError: result = now()

proc dateLong*(d: DateTime): string =
  # DateTime.weekday: dMon..dSun
  WeekDays[ord(d.weekday)] & ", " & $d.monthday & ". " & Months[ord(d.month) - 1] & " " & $d.year

proc editionName*(t: EditionType): string =
  case t
  of etMorning: "Morgen-Ausgabe"
  of etEvening: "Abend-Ausgabe"
  of etSpecial: "Sonder-Ausgabe"

proc clampText(s: string, maxChars: int): string =
  if s.len <= maxChars: return s
  var cut = -1
  var i = maxChars
  while i > maxChars * 6 div 10:
    if s[i] == '\n' and i > 0 and s[i-1] == '\n': cut = i; break
    if s[i] == ' ' and s[i-1] in {'.', '!', '?', '"'}: cut = i; break
    dec i
  if cut > 0: return s[0 ..< cut].strip()
  i = maxChars
  while i > 0 and s[i] != ' ': dec i
  s[0 ..< max(i, 1)].strip() & "…"

proc bodyUnits*(a: Article, maxChars: int, indentFirst: bool): seq[uint16] =
  let src = clampText((if a.fullContent.len > 0: a.fullContent else: a.teaser).strip(), maxChars)
  var s = ""
  var k = 0
  for p in src.split("\n\n"):
    let q = p.replace("\n", " ").strip()
    if q.len == 0: continue
    if k > 0: s.add '\n'
    if k > 0 or indentFirst: s.add " "
    s.add q
    inc k
  toUtf16(hyphenate s)

proc bylineText(a: Article): string =
  var parts: seq[string]
  if a.publisher.len > 0: parts.add a.publisher
  if a.author.len > 0 and a.author != a.publisher: parts.add "von " & a.author
  if a.publishedAt > 0:
    parts.add fromUnix(a.publishedAt).local.format("HH:mm") & " Uhr"
  parts.join(" · ")

proc kickerText(a: Article): string =
  unicode.toUpper(if a.category.len > 0: a.category else: a.publisher)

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

proc colX(t: TS, c: int): float32 = t.margin + float32(c) * (t.colW + t.gutter)
proc fullW(t: TS): float32 = t.W - 2 * t.margin
proc remaining(t: TS): float32 = t.bottom - t.y

proc newPage(t: var TS) =
  t.pages.add PageLayout(pageNumber: t.pages.len + 1)
  t.ruleTop.add t.contentTop
  t.col = 0
  t.colTop = t.contentTop
  t.y = t.colTop

proc advanceCol(t: var TS) =
  inc t.col
  if t.col >= t.cols: t.newPage()
  else: t.y = t.colTop

proc add(t: var TS, s: PageSlot) = t.pages[^1].slots.add s

proc textSlot(t: TS, ts: TextStyle, txt: seq[uint16], x, y, w, h: float32, id = "",
              align = -1, size = 0'f32, bold = 0, clip = false): PageSlot =
  PageSlot(kind: skText, style: ts, text: txt, rect: [x, y, w, h], articleId: id, columnCount: t.cols,
           align: (if align >= 0: align else: -1), size: size, boldLen: bold, clip: clip)

proc hrule(t: var TS, x, y, w: float32, kind = skHRule) =
  t.add PageSlot(kind: kind, rect: [x, y, w, 0'f32], columnCount: t.cols)

proc emitText(t: var TS, ts: TextStyle, s: string, x, w: float32, id: string,
              size = 0'f32, align = -1): float32 =
  ## Places a single block at the cursor and returns its height.
  let u = toUtf16(s)
  let h = t.ss.measureH(u, ts, size, w)
  if h > 0:
    var sl = t.textSlot(ts, u, x, t.y, w, h, id, align, size)
    t.add sl
  h

proc imageHeight(t: TS, a: Article, w: float32): float32 =
  if a.imageW <= 0 or a.imageH <= 0: return 0
  let ratio = clamp(float32(a.imageH) / float32(a.imageW), 0.45'f32, 0.75'f32)
  w * ratio

proc flowBody(t: var TS, a: Article, txt: seq[uint16], dropCap: bool) =
  let s = t.scale
  let lh = t.ss.lineHeight(tsBody)
  var pos = 0
  if dropCap and txt.len > 1 and isAlpha(Rune(int txt[0])):
    # the paragraph is not indented when it opens with an initial; txt[0] is the letter
    let capSize = (2 * lh + 0.69'f32 * t.ss.baseSize(tsBody)) / 0.69'f32
    let letter = @[txt[0]]
    let capW = t.ss.measureW(letter, tsDropCap, capSize) + 7 * s
    if t.y > t.colTop + 1 and t.remaining < 4 * lh: t.advanceCol()
    let (n, used) = t.ss.fit(txt, 1, tsBody, t.colW - capW, 3 * lh)
    let x = t.colX(t.col)
    let baseY = t.y + 2 * lh + lh * BaselineRatio
    t.add t.textSlot(tsDropCap, letter, x, baseY - capSize * BaselineRatio, capW, capSize, a.id, 0, capSize)
    let take = min(txt.len - 1, n + 400)
    t.add t.textSlot(tsBody, txt[1 ..< 1 + take], x + capW, t.y, t.colW - capW, used, a.id, clip = true)
    pos = 1 + n
    t.y += (if pos >= txt.len: max(used, 3 * lh) else: used)
  while pos < txt.len:
    if t.remaining < 2 * lh and t.y > t.colTop + lh: t.advanceCol(); continue
    let (n, used) = t.ss.fit(txt, pos, tsBody, t.colW, t.remaining)
    if n == 0:
      if t.y <= t.colTop + 1: break      # box too small to ever fit a line; give up on the rest
      t.advanceCol(); continue
    var nn = n
    var uu = used
    var lastChunk = false
    if pos + n < txt.len:
      # widow/orphan control: never leave a single line of a paragraph alone at the top of the next
      # column, nor the lone first line of a paragraph at the bottom of this one
      let cpl = t.colW / (t.ss.baseSize(tsBody) * 0.5'f32)
      var nextNl = pos + n
      while nextNl < txt.len and txt[nextNl] != 10'u16: inc nextNl
      if nextNl > pos + n and float32(nextNl - (pos + n)) < cpl * 1.3'f32 and used > 3 * lh:
        let r2 = t.ss.fit(txt, pos, tsBody, t.colW, used - lh + 0.5'f32)
        if r2.n > 0:
          nn = r2.n
          uu = r2.used
      var lastNl = -1
      var k = pos + nn - 2
      while k > pos and k > pos + nn - int(cpl * 1.4'f32):
        if txt[k] == 10'u16:
          lastNl = k
          break
        dec k
      if lastNl > pos + int(cpl * 2) and t.col < t.cols - 1:
        nn = lastNl + 1 - pos
        uu = t.ss.fit(txt[0 ..< pos + nn], pos, tsBody, t.colW, t.remaining).used
    if pos + n < txt.len and t.col == t.cols - 1:
      # Last column of the page: if only a few lines would spill onto a fresh page, end the
      # excerpt at the last sentence boundary instead of leaving an almost empty page behind.
      let cpl = t.colW / (t.ss.baseSize(tsBody) * 0.5'f32)
      if float32(txt.len - (pos + n)) / cpl <= 6:
        var k = pos + n - 1
        while k > pos + n div 2 and txt[k] notin [uint16('.'), uint16('!'), uint16('?')]: dec k
        if k > pos + n div 2:
          nn = k + 1 - pos
          uu = t.ss.fit(txt[0 ..< pos + nn], pos, tsBody, t.colW, t.remaining).used
          lastChunk = true
    let take = if lastChunk: nn else: min(txt.len - pos, nn + 400)
    t.add t.textSlot(tsBody, txt[pos ..< pos + take], t.colX(t.col), t.y, t.colW, uu, a.id, clip = true)
    t.y += uu
    pos += nn
    if lastChunk: pos = txt.len
    elif pos < txt.len: t.advanceCol()

proc placeArticle(t: var TS, a: Article, headStyle: TextStyle, dropCap, allowImage: bool, maxChars: int,
                  deck: bool) =
  let s = t.scale
  let w = t.colW
  let lh = t.ss.lineHeight(tsBody)
  let kU = toUtf16(kickerText a)
  let hU = toUtf16(a.title)
  let bU = toUtf16(bylineText a)
  let dU = if deck and a.teaser.len > 0 and a.teaser.len < 240 and a.fullContent.len > 0:
             toUtf16(a.teaser) else: @[]
  let need = t.ss.measureH(kU, tsKicker, 0, w) + t.ss.measureH(hU, headStyle, 0, w) +
             t.ss.measureH(bU, tsByline, 0, w) + t.ss.measureH(dU, tsDeck, 15 * s, w) + 3 * lh + 22 * s
  if t.y > t.colTop + 1:
    if need > t.remaining: t.advanceCol()
  if t.y > t.colTop + 1:
    t.y += 4 * s
    t.hrule(t.colX(t.col), t.y, w)
    t.y += 12 * s
  let x = t.colX(t.col)
  t.y += t.emitText(tsKicker, kickerText a, x, w, a.id) + 3 * s
  t.y += t.emitText(headStyle, a.title, x, w, a.id) + 4 * s
  if dU.len > 0: t.y += t.emitText(tsDeck, a.teaser, x, w, "", 15 * s) + 4 * s
  t.y += t.emitText(tsByline, bylineText a, x, w, "") + 8 * s
  if allowImage and t.images < 4:
    let ih = t.imageHeight(a, w)
    if ih > 0 and t.remaining > ih + 6 * lh:
      t.add PageSlot(kind: skImage, rect: [x, t.y, w, ih], articleId: a.id, columnCount: t.cols)
      t.y += ih + 10 * s
      inc t.images
  t.flowBody(a, bodyUnits(a, maxChars, not dropCap), dropCap)
  t.y += 14 * s

proc placeSpanning(t: var TS, a: Article, headStyle: TextStyle, withImage: bool, maxHeadFrac: float32) =
  ## Headline block across the full page width (lead story / feature opener).
  let s = t.scale
  let x = t.margin
  let w = t.fullW
  t.y += t.emitText(tsKicker, kickerText a, x, w, a.id) + 4 * s
  # shrink the big headline on narrow windows so it never takes over the page
  let hs = t.ss.baseSize(headStyle) * clamp(w / (1100 * s), 0.62'f32, 1.0'f32)
  t.y += t.emitText(headStyle, a.title, x, w * maxHeadFrac, a.id, size = hs) + 6 * s
  if a.teaser.len > 0 and a.fullContent.len > 0:
    t.y += t.emitText(tsDeck, a.teaser, x, w * 0.72'f32, "") + 6 * s
  t.y += t.emitText(tsByline, bylineText a, x, w, "") + 10 * s
  if withImage:
    let ih0 = t.imageHeight(a, w)
    let ih = min(ih0, (t.bottom - t.y) * 0.42'f32)
    if ih > 40 * s:
      t.add PageSlot(kind: skImage, rect: [x, t.y, w, ih], articleId: a.id, columnCount: t.cols)
      t.y += ih + 12 * s
      inc t.images
  t.hrule(x, t.y, w)
  t.y += 12 * s
  t.colTop = t.y
  t.ruleTop[^1] = t.y

proc masthead(t: var TS, ed: Edition, count, minutes: int) =
  let s = t.scale
  let x = t.margin
  let w = t.fullW
  t.y = 26 * s
  t.hrule(x, t.y, w, skDoubleRule)
  t.y += 10 * s
  var hh = t.emitText(tsMastSub, unicode.toUpper(editionName ed.editionType), x, w / 2, "", align = 0)
  discard t.emitText(tsMastSub, unicode.toUpper(dateLong editionDate ed), x + w / 2, w / 2, "", align = 1)
  t.y += hh + 6 * s
  t.hrule(x, t.y, w)
  t.y += 4 * s
  let sz = min(68 * s, w / 8.5'f32)
  t.y += t.emitText(tsMasthead, "Papercut", x, w, "", size = sz) + 2 * s
  t.hrule(x, t.y, w)
  t.y += 5 * s
  hh = t.emitText(tsMastSub, $count & " Beiträge · ca. " & $minutes & " Minuten Lesezeit · Keine Endlosigkeit",
                  x, w, "", align = 2)
  t.y += hh + 5 * s
  t.hrule(x, t.y, w, skDoubleRule)
  t.y += 16 * s
  t.colTop = t.y                # cover columns start below the masthead; other pages use contentTop

proc sectionHeader(t: var TS, title: string) =
  let s = t.scale
  t.y += t.emitText(tsSection, title, t.margin, t.fullW, "") + 4 * s
  t.hrule(t.margin, t.y, t.fullW, skDoubleRule)
  t.y += 14 * s
  t.colTop = t.y
  t.ruleTop[^1] = t.y

proc placeBrief(t: var TS, a: Article) =
  let s = t.scale
  var head = a.title.strip()
  if head.len > 0 and head[^1] notin {'.', '!', '?', ':'}: head.add "."
  let tease = clampText(a.teaser.strip().replace("\n", " "), 300)
  let u = toUtf16(hyphenate(head & " " & tease))
  let boldN = toUtf16(hyphenate head).len
  let h = t.ss.measureH(u, tsBrief, 0, t.colW, boldN)
  if t.y > t.colTop + 1 and h + 10 * s > t.remaining: t.advanceCol()
  if t.y > t.colTop + 1:
    t.hrule(t.colX(t.col), t.y - 5 * s, t.colW)
  t.add t.textSlot(tsBrief, u, t.colX(t.col), t.y, t.colW, h, a.id, bold = boldN)
  t.y += h + 11 * s

proc placeBriefHere(t: var TS, a: Article): bool =
  ## Like placeBrief but never opens a page; false when the item does not fit.
  let s = t.scale
  var head = a.title.strip()
  if head.len > 0 and head[^1] notin {'.', '!', '?', ':'}: head.add "."
  let tease = clampText(a.teaser.strip().replace("\n", " "), 300)
  let u = toUtf16(hyphenate(head & " " & tease))
  let boldN = toUtf16(hyphenate head).len
  let h = t.ss.measureH(u, tsBrief, 0, t.colW, boldN)
  if t.y > t.colTop + 1 and h + 10 * s > t.remaining:
    if t.col >= t.cols - 1: return false
    t.advanceCol()
  if h > t.remaining: return false
  if t.y > t.colTop + 1: t.hrule(t.colX(t.col), t.y - 5 * s, t.colW)
  t.add t.textSlot(tsBrief, u, t.colX(t.col), t.y, t.colW, h, a.id, bold = boldN)
  t.y += h + 11 * s
  true

proc columnCount*(logicalW: float32): int =
  if logicalW < 640: 1 elif logicalW < 1180: 2 else: 3

proc typeset*(ed: Edition, ss: StyleSet, W, H: float32): seq[PageLayout] =
  ## Lays an edition out for a window of W x H pixels (ss.scale already folded into the styles).
  var t = TS(ss: ss, W: W, H: H, scale: ss.scale)
  let s = ss.scale
  t.cols = columnCount(W / s)
  t.margin = (if W / s < 700: 24 else: 52) * s
  t.gutter = 30 * s
  t.colW = (W - 2 * t.margin - float32(t.cols - 1) * t.gutter) / float32(t.cols)
  t.bottom = H - 40 * s
  var words = 0
  var arts: seq[Article]
  for id in ed.order:
    if id in ed.articles:
      let a = ed.articles[id]
      arts.add a
      words += (if a.fullContent.len > 0: a.fullContent.len else: a.teaser.len) div 6
  let minutes = max(1, words div 220)

  var lead: seq[Article]
  var secondary: seq[Article]
  var features: seq[Article]
  var briefs: seq[Article]
  for a in arts:
    case a.role
    of roleLeadStory: lead.add a
    of roleSecondary: secondary.add a
    of roleFeature: features.add a
    of roleBrief: briefs.add a

  t.contentTop = 36 * s + 30 * s
  t.newPage()
  t.masthead(ed, arts.len, minutes)
  t.ruleTop[^1] = t.colTop
  if lead.len > 0:
    t.placeSpanning(lead[0], tsHeadLead, true, 0.92)
    t.flowBody(lead[0], bodyUnits(lead[0], 3600, false), true)
    t.y += 14 * s
  for a in secondary:
    t.placeArticle(a, tsHead, false, true, 1900, true)

  if features.len > 0 and briefs.len > 2:
    # spare columns before the feature page: fill them with the first half of the briefs
    let colH = t.bottom - t.colTop
    if float32(t.cols - 1 - t.col) + t.remaining / colH >= 1.0:
      if t.remaining < 0.25'f32 * colH and t.col < t.cols - 1: t.advanceCol()
      if t.y > t.colTop + 1:
        t.y += 4 * s
        t.hrule(t.colX(t.col), t.y, t.colW)
        t.y += 12 * s
      t.y += t.emitText(tsHeadSmall, "Kurz notiert", t.colX(t.col), t.colW, "") + 8 * s
      var placed = 0
      for a in briefs:
        if placed >= max(0, briefs.len - 3) or not t.placeBriefHere(a): break
        inc placed
      briefs = briefs[placed .. ^1]
  for i, a in features:
    if i == 0:
      t.newPage()
      t.placeSpanning(a, tsHeadFeature, true, 0.9)
      t.flowBody(a, bodyUnits(a, 7000, false), true)
      t.y += 14 * s
    else:
      t.placeArticle(a, tsHead, true, true, 7000, true)

  if briefs.len > 0:
    t.newPage()
    t.sectionHeader("Kurzmeldungen")
    for a in briefs: t.placeBrief(a)

  # drop a trailing empty page (cursor moved on but nothing was placed)
  while t.pages.len > 1 and t.pages[^1].slots.len == 0:
    t.pages.setLen t.pages.len - 1
    t.ruleTop.setLen t.ruleTop.len - 1

  # page furniture: folio line, vertical column rules, page numbers
  let total = t.pages.len
  for i in 0 ..< total:
    let pg = addr t.pages[i]
    if i > 0:
      let fy = 30 * s
      let left = toUtf16(unicode.toUpper("Papercut · " & editionName(ed.editionType) & " · " & dateLong(editionDate ed)))
      let right = toUtf16("SEITE " & $(i + 1) & " / " & $total)
      pg.slots.add PageSlot(kind: skText, style: tsFolio, text: left,
                            rect: [t.margin, fy, t.fullW * 0.7'f32, 16 * s], columnCount: t.cols)
      pg.slots.add PageSlot(kind: skText, style: tsFolio, text: right, align: 1,
                            rect: [t.margin + t.fullW * 0.7'f32, fy, t.fullW * 0.3'f32, 16 * s], columnCount: t.cols)
      pg.slots.add PageSlot(kind: skHRule, rect: [t.margin, fy + 20 * s, t.fullW, 0'f32], columnCount: t.cols)
    for c in 1 ..< t.cols:
      let rx = t.colX(c) - t.gutter / 2
      pg.slots.add PageSlot(kind: skVRule, rect: [rx, t.ruleTop[i], 0'f32, t.bottom - t.ruleTop[i]],
                            columnCount: t.cols)
  result = t.pages

# ------------------------------------------------------------------ typeset cache (binary)
const LayoutVersion = 4          # bump whenever the typesetting algorithm changes

proc layoutKey*(W, H, scale: float32, f: Fonts): string =
  "PCL" & $LayoutVersion & "|" & $int(W) & "x" & $int(H) & "|" & $scale & "|" & f.body & "|" & f.head & "|" & f.sans

proc saveLayout*(path, key: string, pages: seq[PageLayout]) =
  ## Compact binary dump of a finished typeset so the next start can skip DirectWrite measuring entirely.
  var b = newStringOfCap(256 * 1024)
  proc put32(b: var string, v: int32) =
    var x = v
    b.setLen b.len + 4
    copyMem(addr b[b.len - 4], addr x, 4)
  proc putF(b: var string, v: float32) =
    var x = v
    b.setLen b.len + 4
    copyMem(addr b[b.len - 4], addr x, 4)
  proc putS(b: var string, v: string) =
    b.put32 int32 v.len
    b.add v
  b.putS key
  b.put32 int32 pages.len
  for pg in pages:
    b.put32 int32 pg.pageNumber
    b.put32 int32 pg.slots.len
    for sl in pg.slots:
      b.add char(ord sl.kind)
      b.add char(ord sl.style)
      b.add char(sl.align + 1)
      b.add char(if sl.clip: 1 else: 0)
      b.add char(sl.columnCount)
      for v in sl.rect: b.putF v
      b.putF sl.size
      b.put32 int32 sl.boldLen
      b.putS sl.articleId
      b.put32 int32 sl.text.len
      if sl.text.len > 0:
        b.setLen b.len + sl.text.len * 2
        copyMem(addr b[b.len - sl.text.len * 2], unsafeAddr sl.text[0], sl.text.len * 2)
  try:
    writeFile path & ".tmp", b
    moveFile path & ".tmp", path
  except CatchableError: discard

proc loadLayout*(path, key: string): seq[PageLayout] =
  ## Empty result = no usable cache (missing, other window size/fonts/version, or corrupt).
  var b: string
  try: b = readFile path
  except CatchableError: return
  var p = 0
  proc ok(n: int): bool = p + n <= b.len
  template get32(): int32 =
    var x: int32
    if not ok(4): return @[]
    copyMem(addr x, unsafeAddr b[p], 4)
    p += 4
    x
  template getF(): float32 =
    var x: float32
    if not ok(4): return @[]
    copyMem(addr x, unsafeAddr b[p], 4)
    p += 4
    x
  template getS(): string =
    let n = int get32()
    if n < 0 or not ok(n): return @[]
    let v = b[p ..< p + n]
    p += n
    v
  if getS() != key: return
  let np = int get32()
  if np <= 0 or np > 1000: return
  for _ in 0 ..< np:
    var pg = PageLayout(pageNumber: int get32())
    let ns = int get32()
    if ns < 0 or ns > 100000: return @[]
    for _ in 0 ..< ns:
      if not ok(5): return @[]
      var sl = PageSlot(kind: SlotKind(ord b[p]), style: TextStyle(ord b[p + 1]), align: ord(b[p + 2]) - 1,
                        clip: b[p + 3] != char(0), columnCount: ord b[p + 4])
      p += 5
      for i in 0 .. 3: sl.rect[i] = getF()
      sl.size = getF()
      sl.boldLen = int get32()
      sl.articleId = getS()
      let tl = int get32()
      if tl < 0 or not ok(tl * 2): return @[]
      if tl > 0:
        sl.text = newSeq[uint16](tl)
        copyMem(addr sl.text[0], unsafeAddr b[p], tl * 2)
        p += tl * 2
      pg.slots.add sl
    result.add pg
