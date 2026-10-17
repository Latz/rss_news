## Paints the paper grid (Bloomberg-terminal look: black, amber, one fixed-pitch row per paper) with Direct2D and
## DirectWrite. Only the visible rows are touched, so the cost does not depend on how many papers are loaded.
import gfx/[com, d2d, dwrite]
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

proc align*(f: Com, horizontal: uint32, vertical = 2'u32, wrap = false) =
  ## IDWriteTextFormat: SetTextAlignment = 3 (0 leading, 1 trailing, 2 center), SetParagraphAlignment = 4,
  ## SetWordWrapping = 5 (1 = no wrap).
  type SetU32 = proc (self: Com, v: uint32): int32 {.stdcall.}
  discard cast[SetU32](f.vtbl[3])(f, horizontal)
  discard cast[SetU32](f.vtbl[4])(f, vertical)    # 2 = centered in the row, 0 = top
  discard cast[SetU32](f.vtbl[5])(f, if wrap: 0 else: 1)

proc makeFonts*(dw: DWrite): GridFonts =
  result.left = dw.textFormat(Face, FontSize)
  result.right = dw.textFormat(Face, FontSize)
  result.center = dw.textFormat(Face, FontSize)
  result.bold = dw.textFormat(Face, FontSize, WeightSemiBold)
  result.head = dw.textFormat(Face, 11, WeightSemiBold)
  result.status = dw.textFormat(Face, 11)
  result.left.align(0)
  result.right.align(1)
  result.center.align(2)
  result.bold.align(0)
  result.head.align(0)
  result.status.align(0)
  result.prose = dw.textFormat("Segoe UI", 13)
  result.proseBold = dw.textFormat("Segoe UI", 15, WeightSemiBold)
  result.label = dw.textFormat("Consolas", 11, WeightSemiBold)
  result.prose.align(0, 0, true)
  result.proseBold.align(0, 0, true)
  result.label.align(0, 0, false)
  result.dw = dw

proc scoreColor(score: float32): uint32 =
  if score >= 70: pal.greenCol elif score >= 50: pal.amberCol else: pal.textLoCol

proc cell(c: Canvas, text: string, f: Com, sp: Span, y: float32, col: uint32) =
  if text.len > 0:
    c.drawText(text, f, rect(sp.l, y, sp.r - 6, y + RowH), rgb8(col), clip = true)

proc paintRow(c: Canvas, f: GridFonts, cols: Columns, p: PaperItem, y: float32, selected, alt: bool, width: float32) =
  if selected:
    c.fillRect(rect(0, y, width, y + RowH), rgb8(pal.rowSelCol))
    c.fillRect(rect(0, y, 3, y + RowH), rgb8(pal.amberCol))
  elif alt:
    c.fillRect(rect(0, y, width, y + RowH), rgb8(pal.rowAltCol))
  # score: bar behind the number
  let sc = scoreColor(p.relevanceScore)
  let barW = (cols.score.r - cols.score.l - 8) * clamp(p.relevanceScore, 0, 100) / 100
  if barW > 0: c.fillRect(rect(cols.score.l, y + 3, cols.score.l + barW, y + RowH - 3), rgb8(sc, 0.22))
  c.drawText($int(p.relevanceScore + 0.5), f.right, rect(cols.score.l, y, cols.score.r - 8, y + RowH), rgb8(sc))
  c.cell(formatDate(p.publishedAt), f.left, cols.date, y, pal.textMidCol)
  c.cell(firstCategory(p), f.left, cols.category, y, pal.amberCol)
  c.cell(idLabel(p), f.left, cols.id, y, pal.textLoCol)
  if p.watchNew:                                  # unseen match of a watched topic: amber dot in the gap before the title
    c.fillRound(rect(cols.title.l - 7, y + 7, cols.title.l - 2, y + 12), 2.5, rgb8(pal.amberCol))
  c.cell(p.title, if p.relevanceScore >= 70: f.bold else: f.left, cols.title, y, pal.textHiCol)
  c.cell(shortAuthors(p.authors), f.left, cols.authors, y, pal.textMidCol)
  let pdf = pdfLabel(p)
  if pdf.len > 0:
    c.drawText(pdf, f.center, rect(cols.pdf.l, y, cols.pdf.r, y + RowH), rgb8(if p.isPdfDownloaded: pal.greenCol else: pal.textLoCol))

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

func ease(t: float32): float32 =
  let u = 1 - clamp(t, 0, 1)
  1 - u * u * u

func inspectorTop*(h: float32, slide: float32): float32 =
  ## Top edge of the drawer: it slides up from the status bar.
  h - StatusH - inspectorHeight(h) * ease(slide)

proc paintInspector(c: Canvas, f: GridFonts, s: PaperGridState, ins: var InspectorView) =
  let w = c.widthDip
  let h = c.heightDip
  let bottom = h - StatusH
  let top = inspectorTop(h, ins.slide)
  let p = ins.detail
  c.fillRect(rect(0, top, w, bottom), rgb8(pal.insPanelCol))
  c.fillRect(rect(0, top, w, top + 2), rgb8(pal.amberCol))
  let x = InsPad
  let width = w - 2 * InsPad
  var y = top + 10
  # title, authors, facts
  c.drawText(p.title, f.proseBold, rect(x, y, x + width, y + 42), rgb8(pal.textHiCol), clip = true)
  y += 44
  var who = ""
  for i, a in p.authors:
    if i > 0: who.add ", "
    who.add a
  c.drawText(if who.len > 0: who else: "(no authors in the feed entry)", f.status, rect(x, y, x + width, y + 18),
             rgb8(pal.textMidCol), clip = true)
  y += 19
  var facts = formatDate(p.publishedAt)
  let topicsText = if p.topics.len > 0: "watching: " & p.topics.join(", ") else: ""
  for part in [p.category, idLabel(p), "score " & $int(p.relevanceScore + 0.5), topicsText, ins.vaultNote]:
    if part.len > 0: facts.add "  ·  " & part
  c.drawText(facts, f.status, rect(x, y, x + width, y + 18), rgb8(if p.isPdfDownloaded: pal.greenCol else: pal.textLoCol), clip = true)
  y += 22
  c.fillRect(rect(x, y, x + width, y + 1), rgb8(pal.lineCol))
  y += 8
  # body: gist sentences or the full abstract, scrollable
  let bodyTop = y
  let bodyBottom = bottom - 24
  ins.bodyH = max(0, bodyBottom - bodyTop)
  c.pushClip(rect(x, bodyTop, x + width, bodyBottom))
  var cy = bodyTop - ins.scrollY
  if s.abstractFull:
    if p.abstractRaw.len == 0:
      c.drawText("No abstract in the feed entry.", f.prose, rect(x, cy, x + width, cy + 20), rgb8(pal.textLoCol))
      cy += 24
    else:
      var lay = f.dw.textLayout(p.abstractRaw, f.prose, width, 100000)
      c.drawLayout(x, cy, lay, rgb8(pal.textHiCol))
      cy += lay.measure.h + 4
      comRelease(lay)
  else:
    if p.gistSummary.len == 0:
      c.drawText("No abstract in the feed entry.", f.prose, rect(x, cy, x + width, cy + 20), rgb8(pal.textLoCol))
      cy += 24
    for i, sentence in p.gistSummary:
      let label = if p.gistSummary.len == 3: GistLabels[i] else: "·"
      c.drawText(label, f.label, rect(x, cy + 2, x + GistLabelW, cy + 20), rgb8(pal.amberCol))
      var lay = f.dw.textLayout(sentence, f.prose, width - GistLabelW, 100000)
      c.drawLayout(x + GistLabelW, cy, lay, rgb8(pal.textHiCol))
      cy += max(20'f32, lay.measure.h) + 8
      comRelease(lay)
  ins.contentH = cy - (bodyTop - ins.scrollY)
  c.popClip()
  let hint = (if s.abstractFull: "a gist" else: "a full abstract") & "   Enter open PDF   v show in folder   Esc close"
  c.drawText(hint, f.label, rect(x, bottom - 22, x + width, bottom - 2), rgb8(pal.textLoCol), clip = true)

proc paintHelp(c: Canvas, f: GridFonts) =
  ## The key help: a panel over the whole window above the status bar, two columns when the window is wide.
  let w = c.widthDip
  let h = c.heightDip
  let bottom = h - StatusH
  c.fillRect(rect(0, 0, w, bottom), rgb8(pal.bgCol))
  const pad = 24'f32
  c.drawText("PaperRadar: Hilfe", f.proseBold, rect(pad, 14, w - pad, 42), rgb8(pal.amberCol))
  c.drawText("Eine beliebige Taste oder ein Mausklick schließt die Hilfe.", f.status, rect(pad, 42, w - pad, 62),
             rgb8(pal.textLoCol))
  c.fillRect(rect(pad, 66, w - pad, 67), rgb8(pal.lineCol))
  let twoCols = w >= 1100
  let colW = if twoCols: (w - 3 * pad) / 2 else: w - 2 * pad
  const keyW = 118'f32
  proc column(lines: openArray[HelpLine], x0, y0: float32): float32 =
    var y = y0
    for l in lines:
      case l.kind
      of hkHeading:
        y += 10
        c.drawText(l.text, f.label, rect(x0, y, x0 + colW, y + 20), rgb8(pal.amberCol))
        y += 22
      of hkKey:
        var lay = f.dw.textLayout(l.text, f.prose, colW - keyW, 1000)
        let lh = max(22'f32, lay.measure.h + 3)
        c.drawText(l.key, f.bold, rect(x0, y, x0 + keyW - 6, y + 22), rgb8(pal.greenCol), clip = true)
        c.drawLayout(x0 + keyW, y, lay, rgb8(pal.textHiCol))
        comRelease(lay)
        y += lh
      of hkNote:
        var lay = f.dw.textLayout(l.text, f.prose, colW, 1000)
        c.drawLayout(x0, y, lay, rgb8(pal.textMidCol))
        y += lay.measure.h + 5
        comRelease(lay)
    y
  c.pushClip(rect(0, 68, w, bottom))
  let yEnd = column(HelpLeft, pad, 68)
  if twoCols: discard column(HelpRight, 2 * pad + colW, 68)
  else: discard column(HelpRight, pad, yEnd + 6)
  c.popClip()

proc paintGrid*(c: Canvas, f: GridFonts, s: PaperGridState, items: seq[PaperItem], base: int, status, info: string,
                ins: var InspectorView) =
  ## One frame. `items` holds the rows [base, base + items.len) of the `s.totalItems` filtered papers.
  let w = c.widthDip
  let h = c.heightDip
  let cols = columns(w)
  c.clear(rgb8(pal.bgCol))
  # header
  c.fillRect(rect(0, 0, w, HeaderH), rgb8(pal.headBgCol))
  c.fillRect(rect(0, HeaderH - 1, w, HeaderH), rgb8(pal.lineCol))
  let hy = 0'f32
  c.drawText("SCORE", f.right, rect(cols.score.l, hy, cols.score.r - 8, HeaderH), rgb8(pal.amberCol))
  for (name, sp) in [("DATE", cols.date), ("CAT", cols.category), ("ID", cols.id), ("TITLE", cols.title),
                     ("AUTHORS", cols.authors)]:
    c.drawText(name, f.head, rect(sp.l, hy, sp.r, HeaderH), rgb8(pal.amberCol))
  c.drawText("PDF", f.center, rect(cols.pdf.l, hy, cols.pdf.r, HeaderH), rgb8(pal.amberCol))
  # rows (virtualized: only what is on screen; rows outside the loaded window stay blank until it is reloaded)
  let vis = visibleRows(s.gridHeight(h))     # rows the inspector does not cover
  for r in 0 ..< vis:
    let idx = s.scrollOffset + r
    if idx >= s.totalItems: break
    let k = idx - base
    if k < 0 or k >= items.len: continue
    c.paintRow(f, cols, items[k], HeaderH + r.float32 * RowH, idx == s.selectedRow, (idx and 1) == 1, w)
  if s.totalItems == 0:
    let filtered = s.searchQuery.len > 0 or s.activeFilterCategory.len > 0
    c.drawText(if filtered: "No paper matches the filter (Esc clears it)" else: "No papers yet: the first fetch is running or waiting for new articles",
               f.left, rect(Pad, HeaderH + 8, w, HeaderH + 8 + RowH), rgb8(pal.textLoCol))
  # scroll bar
  if s.totalItems > vis:
    let trackT = HeaderH
    let trackH = vis.float32 * RowH
    let thumbH = max(16'f32, trackH * vis.float32 / s.totalItems.float32)
    let thumbT = trackT + (trackH - thumbH) * s.scrollOffset.float32 / max(1, s.totalItems - vis).float32
    c.fillRect(rect(w - 4, thumbT, w, thumbT + thumbH), rgb8(pal.amberCol, 0.45))
  if ins.slide > 0: c.paintInspector(f, s, ins)
  if s.helpOpen: c.paintHelp(f)
  # status bar: search line or hints on the left, source info, position
  let sy = h - StatusH
  c.fillRect(rect(0, sy, w, h), rgb8(pal.headBgCol))
  c.fillRect(rect(0, sy, w, sy + 1), rgb8(pal.lineCol))
  let pos = (if s.selectedRow >= 0: $(s.selectedRow + 1) else: "0") & "/" & $s.totalItems
  let left = rect(Pad, sy, max(Pad + 60, w - 560), h)
  if s.helpOpen:
    c.drawText("Hilfe: eine beliebige Taste oder ein Klick schließt sie", f.status, left, rgb8(pal.amberCol), clip = true)
  elif s.searching:
    c.drawText("/" & s.searchQuery & "_    Enter: keep filter   Esc: discard   Ctrl+S: watch as topic", f.status, left,
               rgb8(pal.amberCol), clip = true)
  else:
    let hints = if s.searchQuery.len > 0 and s.activeTopic.len == 0:
                  "s: watch this search as a topic   Esc: clear filter   j/k move   Enter open PDF   ? help"
                else: "j/k move   Enter open PDF   a abstract   / search   w topics   f feeds   t theme   ? help   q quit"
    c.drawText(if status.len > 0: status else: hints, f.status, left, rgb8(pal.textMidCol), clip = true)
  c.drawText(info, f.right, rect(max(left.right, w - 560), sy, w - 130, h), rgb8(pal.textLoCol), clip = true)
  c.drawText(pos, f.right, rect(w - 120, sy, w - Pad, h), rgb8(pal.amberCol))
