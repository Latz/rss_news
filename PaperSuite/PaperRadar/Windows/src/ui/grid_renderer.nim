## Paints the paper grid (Bloomberg-terminal look: black, amber, one fixed-pitch row per paper) with Direct2D and
## DirectWrite. Only the visible rows are touched, so the cost does not depend on how many papers are loaded.
when defined(windows): import gfx/[com, d2d, dwrite]
else: import gfxqt/[com, d2d, dwrite]   # Wayland: ../../../common/Wayland/src (QPainter)
import std/strutils
import types
import palette
export palette
import gridmodel, helptext

type
  GridFonts* = object
    left*, right*, center*, bold*, head*, status*: Com
    prose, proseBold, label: Com       # inspector: proportional, wrapping, top-aligned
    dw: DWrite

const
  Face* = "Consolas"
  FontSize* = 12.5'f32

proc align*(format: Com, horizontal: uint32, vertical = 2'u32, wrap = false) =
  ## IDWriteTextFormat: SetTextAlignment = 3 (0 leading, 1 trailing, 2 center), SetParagraphAlignment = 4,
  ## SetWordWrapping = 5 (1 = no wrap).
  when defined(windows):
    type SetU32 = proc (self: Com, value: uint32): int32 {.stdcall.}
    discard cast[SetU32](format.vtbl[3])(format, horizontal)
    discard cast[SetU32](format.vtbl[4])(format, vertical)    # 2 = centered in the row, 0 = top
    discard cast[SetU32](format.vtbl[5])(format, if wrap: 0 else: 1)
  else:
    setTextAlign(format, horizontal, vertical, wrap)

proc makeFonts*(dwrite: DWrite): GridFonts =
  result.left = dwrite.textFormat(Face, FontSize)
  result.right = dwrite.textFormat(Face, FontSize)
  result.center = dwrite.textFormat(Face, FontSize)
  result.bold = dwrite.textFormat(Face, FontSize, WeightSemiBold)
  result.head = dwrite.textFormat(Face, 11, WeightSemiBold)
  result.status = dwrite.textFormat(Face, 11)
  result.left.align(0)
  result.right.align(1)
  result.center.align(2)
  result.bold.align(0)
  result.head.align(0)
  result.status.align(0)
  result.prose = dwrite.textFormat("Segoe UI", 13)
  result.proseBold = dwrite.textFormat("Segoe UI", 15, WeightSemiBold)
  result.label = dwrite.textFormat("Consolas", 11, WeightSemiBold)
  result.prose.align(0, 0, true)
  result.proseBold.align(0, 0, true)
  result.label.align(0, 0, false)
  result.dw = dwrite

proc scoreColor(score: float32): uint32 =
  if score >= 70: pal.greenCol elif score >= 50: pal.amberCol else: pal.textLoCol

proc cell(canvas: Canvas, text: string, format: Com, span: Span, y: float32, col: uint32) =
  if text.len > 0:
    canvas.drawText(text, format, rect(span.l, y, span.r - 6, y + RowH), rgb8(col), clip = true)

proc paintRow(canvas: Canvas, fonts: GridFonts, cols: Columns, paper: PaperItem, y: float32, selected, alt: bool, width: float32) =
  if selected:
    canvas.fillRect(rect(0, y, width, y + RowH), rgb8(pal.rowSelCol))
    canvas.fillRect(rect(0, y, 3, y + RowH), rgb8(pal.amberCol))
  elif alt:
    canvas.fillRect(rect(0, y, width, y + RowH), rgb8(pal.rowAltCol))
  # score: bar behind the number
  let badgeColor = scoreColor(paper.relevanceScore)
  let barW = (cols.score.r - cols.score.l - 8) * clamp(paper.relevanceScore, 0, 100) / 100
  if barW > 0: canvas.fillRect(rect(cols.score.l, y + 3, cols.score.l + barW, y + RowH - 3), rgb8(badgeColor, 0.22))
  canvas.drawText($int(paper.relevanceScore + 0.5), fonts.right, rect(cols.score.l, y, cols.score.r - 8, y + RowH), rgb8(badgeColor))
  canvas.cell(formatDate(paper.publishedAt), fonts.left, cols.date, y, pal.textMidCol)
  canvas.cell(firstCategory(paper), fonts.left, cols.category, y, pal.amberCol)
  canvas.cell(idLabel(paper), fonts.left, cols.id, y, pal.textLoCol)
  if paper.watchNew:                                  # unseen match of a watched topic: amber dot in the gap before the title
    canvas.fillRound(rect(cols.title.l - 7, y + 7, cols.title.l - 2, y + 12), 2.5, rgb8(pal.amberCol))
  canvas.cell(paper.title, if paper.relevanceScore >= 70: fonts.bold else: fonts.left, cols.title, y, pal.textHiCol)
  canvas.cell(shortAuthors(paper.authors), fonts.left, cols.authors, y, pal.textMidCol)
  let pdf = pdfLabel(paper)
  if pdf.len > 0:
    canvas.drawText(pdf, fonts.center, rect(cols.pdf.l, y, cols.pdf.r, y + RowH), rgb8(if paper.isPdfDownloaded: pal.greenCol else: pal.textLoCol))

type
  InspectorView* = object
    ## What the viewport hands to the renderer for the slide-up drawer (and gets measurements back in).
    detail*: PaperItem        ## the selected paper with abstract and gist; id 0 = not loaded
    slide*: float32           ## 0 = closed .. 1 = fully open (animated by the viewport)
    scrollY*: float32         ## body text scroll in DIPs
    contentH*: float32        ## out: height of the body text
    bodyH*: float32           ## out: height of the visible body area
    vaultNote*: string        ## "in vault: <path>" / "PDF available (not downloaded)" / "no PDF link"

const
  GistLabels = ["PROBLEM", "METHOD", "RESULT"]
  InsPad = 14'f32
  GistLabelW = 86'f32

func ease(progress: float32): float32 =
  let inverse = 1 - clamp(progress, 0, 1)
  1 - inverse * inverse * inverse

func inspectorTop*(h: float32, slide: float32): float32 =
  ## Top edge of the drawer: it slides up from the status bar.
  h - StatusH - inspectorHeight(h) * ease(slide)

proc paintInspector(canvas: Canvas, fonts: GridFonts, state: PaperGridState, ins: var InspectorView) =
  let w = canvas.widthDip
  let h = canvas.heightDip
  let bottom = h - StatusH
  let top = inspectorTop(h, ins.slide)
  let paper = ins.detail
  canvas.fillRect(rect(0, top, w, bottom), rgb8(pal.insPanelCol))
  canvas.fillRect(rect(0, top, w, top + 2), rgb8(pal.amberCol))
  let x = InsPad
  let width = w - 2 * InsPad
  var y = top + 10
  # title, authors, facts
  canvas.drawText(paper.title, fonts.proseBold, rect(x, y, x + width, y + 42), rgb8(pal.textHiCol), clip = true)
  y += 44
  var who = ""
  for i, author in paper.authors:
    if i > 0: who.add ", "
    who.add author
  canvas.drawText(if who.len > 0: who else: "(no authors in the feed entry)", fonts.status, rect(x, y, x + width, y + 18),
             rgb8(pal.textMidCol), clip = true)
  y += 19
  var facts = formatDate(paper.publishedAt)
  let topicsText = if paper.topics.len > 0: "watching: " & paper.topics.join(", ") else: ""
  for part in [paper.category, idLabel(paper), "score " & $int(paper.relevanceScore + 0.5), topicsText, ins.vaultNote]:
    if part.len > 0: facts.add "  ·  " & part
  canvas.drawText(facts, fonts.status, rect(x, y, x + width, y + 18), rgb8(if paper.isPdfDownloaded: pal.greenCol else: pal.textLoCol), clip = true)
  y += 22
  canvas.fillRect(rect(x, y, x + width, y + 1), rgb8(pal.lineCol))
  y += 8
  # body: gist sentences or the full abstract, scrollable
  let bodyTop = y
  let bodyBottom = bottom - 24
  ins.bodyH = max(0, bodyBottom - bodyTop)
  canvas.pushClip(rect(x, bodyTop, x + width, bodyBottom))
  var cy = bodyTop - ins.scrollY
  if state.abstractFull:
    if paper.abstractRaw.len == 0:
      canvas.drawText("No abstract in the feed entry.", fonts.prose, rect(x, cy, x + width, cy + 20), rgb8(pal.textLoCol))
      cy += 24
    else:
      var lay = fonts.dw.textLayout(paper.abstractRaw, fonts.prose, width, 100000)
      canvas.drawLayout(x, cy, lay, rgb8(pal.textHiCol))
      cy += lay.measure.h + 4
      comRelease(lay)
  else:
    if paper.gistSummary.len == 0:
      canvas.drawText("No abstract in the feed entry.", fonts.prose, rect(x, cy, x + width, cy + 20), rgb8(pal.textLoCol))
      cy += 24
    for i, sentence in paper.gistSummary:
      let label = if paper.gistSummary.len == 3: GistLabels[i] else: "·"
      canvas.drawText(label, fonts.label, rect(x, cy + 2, x + GistLabelW, cy + 20), rgb8(pal.amberCol))
      var lay = fonts.dw.textLayout(sentence, fonts.prose, width - GistLabelW, 100000)
      canvas.drawLayout(x + GistLabelW, cy, lay, rgb8(pal.textHiCol))
      cy += max(20'f32, lay.measure.h) + 8
      comRelease(lay)
  ins.contentH = cy - (bodyTop - ins.scrollY)
  canvas.popClip()
  let hint = (if state.abstractFull: "a gist" else: "a full abstract") & "   Enter open PDF   v show in folder   Esc close"
  canvas.drawText(hint, fonts.label, rect(x, bottom - 22, x + width, bottom - 2), rgb8(pal.textLoCol), clip = true)

proc paintHelp(canvas: Canvas, fonts: GridFonts) =
  ## The key help: a panel over the whole window above the status bar, two columns when the window is wide.
  let w = canvas.widthDip
  let h = canvas.heightDip
  let bottom = h - StatusH
  canvas.fillRect(rect(0, 0, w, bottom), rgb8(pal.bgCol))
  const pad = 24'f32
  canvas.drawText("PaperRadar: Hilfe", fonts.proseBold, rect(pad, 14, w - pad, 42), rgb8(pal.amberCol))
  canvas.drawText("Eine beliebige Taste oder ein Mausklick schließt die Hilfe.", fonts.status, rect(pad, 42, w - pad, 62),
             rgb8(pal.textLoCol))
  canvas.fillRect(rect(pad, 66, w - pad, 67), rgb8(pal.lineCol))
  let twoCols = w >= 1100
  let colW = if twoCols: (w - 3 * pad) / 2 else: w - 2 * pad
  const keyW = 118'f32
  proc column(lines: openArray[HelpLine], x0, y0: float32): float32 =
    var y = y0
    for line in lines:
      case line.kind
      of hkHeading:
        y += 10
        canvas.drawText(line.text, fonts.label, rect(x0, y, x0 + colW, y + 20), rgb8(pal.amberCol))
        y += 22
      of hkKey:
        var lay = fonts.dw.textLayout(line.text, fonts.prose, colW - keyW, 1000)
        let lineHeight = max(22'f32, lay.measure.h + 3)
        canvas.drawText(line.key, fonts.bold, rect(x0, y, x0 + keyW - 6, y + 22), rgb8(pal.greenCol), clip = true)
        canvas.drawLayout(x0 + keyW, y, lay, rgb8(pal.textHiCol))
        comRelease(lay)
        y += lineHeight
      of hkNote:
        var lay = fonts.dw.textLayout(line.text, fonts.prose, colW, 1000)
        canvas.drawLayout(x0, y, lay, rgb8(pal.textMidCol))
        y += lay.measure.h + 5
        comRelease(lay)
    y
  canvas.pushClip(rect(0, 68, w, bottom))
  let yEnd = column(HelpLeft, pad, 68)
  if twoCols: discard column(HelpRight, 2 * pad + colW, 68)
  else: discard column(HelpRight, pad, yEnd + 6)
  canvas.popClip()

proc paintGrid*(canvas: Canvas, fonts: GridFonts, state: PaperGridState, items: seq[PaperItem], base: int, status, info: string,
                ins: var InspectorView) =
  ## One frame. `items` holds the rows [base, base + items.len) of the `s.totalItems` filtered papers.
  let w = canvas.widthDip
  let h = canvas.heightDip
  let cols = columns(w)
  canvas.clear(rgb8(pal.bgCol))
  # header
  canvas.fillRect(rect(0, 0, w, HeaderH), rgb8(pal.headBgCol))
  canvas.fillRect(rect(0, HeaderH - 1, w, HeaderH), rgb8(pal.lineCol))
  const hy = 0'f32
  canvas.drawText("SCORE", fonts.right, rect(cols.score.l, hy, cols.score.r - 8, HeaderH), rgb8(pal.amberCol))
  for (name, sp) in [("DATE", cols.date), ("CAT", cols.category), ("ID", cols.id), ("TITLE", cols.title),
                     ("AUTHORS", cols.authors)]:
    canvas.drawText(name, fonts.head, rect(sp.l, hy, sp.r, HeaderH), rgb8(pal.amberCol))
  canvas.drawText("PDF", fonts.center, rect(cols.pdf.l, hy, cols.pdf.r, HeaderH), rgb8(pal.amberCol))
  # rows (virtualized: only what is on screen; rows outside the loaded window stay blank until it is reloaded)
  let vis = visibleRows(state.gridHeight(h))     # rows the inspector does not cover
  for row in 0 ..< vis:
    let idx = state.scrollOffset + row
    if idx >= state.totalItems: break
    let k = idx - base
    if k < 0 or k >= items.len: continue
    canvas.paintRow(fonts, cols, items[k], HeaderH + row.float32 * RowH, idx == state.selectedRow, (idx and 1) == 1, w)
  if state.totalItems == 0:
    let filtered = state.searchQuery.len > 0 or state.activeFilterCategory.len > 0
    canvas.drawText(if filtered: "No paper matches the filter (Esc clears it)" else: "No papers yet: the first fetch is running or waiting for new articles",
               fonts.left, rect(Pad, HeaderH + 8, w, HeaderH + 8 + RowH), rgb8(pal.textLoCol))
  # scroll bar
  if state.totalItems > vis:
    let trackT = HeaderH
    let trackH = vis.float32 * RowH
    let thumbH = max(16'f32, trackH * vis.float32 / state.totalItems.float32)
    let thumbT = trackT + (trackH - thumbH) * state.scrollOffset.float32 / max(1, state.totalItems - vis).float32
    canvas.fillRect(rect(w - 4, thumbT, w, thumbT + thumbH), rgb8(pal.amberCol, 0.45))
  if ins.slide > 0: canvas.paintInspector(fonts, state, ins)
  if state.helpOpen: canvas.paintHelp(fonts)
  # status bar: search line or hints on the left, source info, position
  let sy = h - StatusH
  canvas.fillRect(rect(0, sy, w, h), rgb8(pal.headBgCol))
  canvas.fillRect(rect(0, sy, w, sy + 1), rgb8(pal.lineCol))
  let pos = (if state.selectedRow >= 0: $(state.selectedRow + 1) else: "0") & "/" & $state.totalItems
  let left = rect(Pad, sy, max(Pad + 60, w - 560), h)
  if state.helpOpen:
    canvas.drawText("Hilfe: eine beliebige Taste oder ein Klick schließt sie", fonts.status, left, rgb8(pal.amberCol), clip = true)
  elif state.searching:
    canvas.drawText("/" & state.searchQuery & "_    Enter: keep filter   Esc: discard   Ctrl+S: watch as topic", fonts.status, left,
               rgb8(pal.amberCol), clip = true)
  else:
    let hints = if state.searchQuery.len > 0 and state.activeTopic.len == 0:
                  "s: watch this search as a topic   Esc: clear filter   j/k move   Enter open PDF   ? help"
                else: "j/k move   Enter open PDF   a abstract   / search   w topics   f feeds   t theme   ? help   q quit"
    canvas.drawText(if status.len > 0: status else: hints, fonts.status, left, rgb8(pal.textMidCol), clip = true)
  canvas.drawText(info, fonts.right, rect(max(left.right, w - 560), sy, w - 130, h), rgb8(pal.textLoCol), clip = true)
  canvas.drawText(pos, fonts.right, rect(w - 120, sy, w - Pad, h), rgb8(pal.amberCol))
