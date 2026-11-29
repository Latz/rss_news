## Paints PaperDesk with Direct2D and DirectWrite: sidebar, toolbar, cards, details overlay, help. Only the
## visible cards are touched, so the cost does not depend on how many papers are loaded.
import std/strutils
when defined(windows): import gfx/[com, d2d, dwrite]
else: import gfxqt/[com, d2d, dwrite]   # Wayland: ../../../common/Wayland/src (QPainter)
import types, cells
import model, palette

type
  DeskFonts* = object
    ui, uiBold, small, smallBold, smallRight, title, titleBig, body, bodyBold, badge, mono: Com
    dw: DWrite

  Scene* = object
    ## Everything the painter needs besides the state; filled by the window.
    side*: seq[SideItem]
    items*: seq[PaperItem]      ## the loaded cards, items[0] is card number `base`
    base*: int
    detail*: PaperItem          ## the paper shown in the details overlay
    vaultNote*: string
    hint*: string               ## explains the element under the mouse
    status*: string             ## a message that replaces the hint for a while
    info*: string               ## right side of the status bar
    themeLabel*: string         ## "Darstellung: Automatisch" ...

const
  Face = "Segoe UI"

proc align(format: Com, horizontal: uint32, vertical = 0'u32, wrap = false) =
  ## IDWriteTextFormat: SetTextAlignment = 3 (0 leading, 1 trailing, 2 center), SetParagraphAlignment = 4
  ## (0 top, 2 center), SetWordWrapping = 5 (0 wrap, 1 no wrap).
  when defined(windows):
    type SetU32 = proc (self: Com, value: uint32): int32 {.stdcall.}
    discard cast[SetU32](format.vtbl[3])(format, horizontal)
    discard cast[SetU32](format.vtbl[4])(format, vertical)
    discard cast[SetU32](format.vtbl[5])(format, if wrap: 0 else: 1)
  else:
    setTextAlign(format, horizontal, vertical, wrap)

proc makeFonts*(dwrite: DWrite): DeskFonts =
  result.dw = dwrite
  result.ui = dwrite.textFormat(Face, 13)
  result.uiBold = dwrite.textFormat(Face, 13, WeightSemiBold)
  result.small = dwrite.textFormat(Face, 12)
  result.smallBold = dwrite.textFormat(Face, 12, WeightSemiBold)
  result.title = dwrite.textFormat(Face, 14.5, WeightSemiBold)
  result.titleBig = dwrite.textFormat(Face, 16.5, WeightSemiBold)
  result.body = dwrite.textFormat(Face, 13.5)
  result.bodyBold = dwrite.textFormat(Face, 13.5, WeightSemiBold)
  result.badge = dwrite.textFormat(Face, 15, WeightSemiBold)
  result.mono = dwrite.textFormat("Consolas", 12)
  result.ui.align(0, 2)
  result.uiBold.align(0, 2)
  result.small.align(0, 2)
  result.smallRight = dwrite.textFormat(Face, 12)
  result.smallRight.align(1, 2)
  result.smallBold.align(0, 2)
  result.title.align(0, 0, true)
  result.titleBig.align(0, 0, true)
  result.body.align(0, 0, true)
  result.bodyBold.align(0, 0, true)
  result.badge.align(2, 2)
  result.mono.align(0, 0, true)

func col(hex: uint32, a = 1'f32): ColorF = rgb8(hex, a)

func toRectF(bounds: Box): RectF = rect(bounds.x, bounds.y, bounds.x + bounds.w, bounds.y + bounds.h)

func shrink(rect: Box, amount: float32): Box = (rect.x + amount, rect.y + amount, rect.w - 2 * amount, rect.h - 2 * amount)

proc scoreColor(score: float32): uint32 =
  if score >= 70: pal.greenCol elif score >= 50: pal.amberCol else: pal.textLoCol

proc button(canvas: Canvas, fonts: DeskFonts, bounds: Box, label: string, hot: bool, active = false) =
  canvas.fillRound(bounds.toRectF, 5, col(if active: pal.accentCol elif hot: pal.btnHotCol else: pal.btnCol))
  canvas.drawText(label, fonts.small, rect(bounds.x + 8, bounds.y, bounds.x + bounds.w - 8, bounds.y + bounds.h), col(if active: 0xFFFFFF'u32 else: pal.textHiCol), clip = true)

proc hot(state: DeskState, k: HitKind, idx = 0): bool = state.hover.kind == k and (state.hover.idx == idx or k notin {hkCard, hkCardOpen, hkCardFolder, hkCardDetails, hkSideTopic, hkSideTopicDel, hkSideCat})

proc pdfLabelLong(paper: PaperItem): string =
  if paper.isPdfDownloaded: "PDF öffnen" else: "PDF laden"

# ---- sidebar ----------------------------------------------------------------------------------------------------

proc paintSidebar(canvas: Canvas, fonts: DeskFonts, state: DeskState, scene: Scene, w, h: float32) =
  canvas.fillRect(rect(0, ToolbarH, SidebarW, h - StatusH), col(pal.panelCol))
  canvas.fillRect(rect(SidebarW - 1, ToolbarH, SidebarW, h - StatusH), col(pal.edgeCol))
  canvas.drawText("PaperDesk", fonts.titleBig, rect(Pad + 4, 0, SidebarW, ToolbarH), col(pal.textHiCol))
  for item in scene.side:
    let bounds = item.sideRect
    case item.kind
    of skHeader:
      canvas.drawText(item.label, fonts.smallBold, rect(Pad + 4, bounds.y + 8, SidebarW, bounds.y + bounds.h), col(pal.textLoCol))
    else:
      let active = case item.kind
        of skAll: state.topic == ""
        of skWatched: state.topic == "*"
        of skTopic: state.topic == item.label
        of skCat: state.category == item.label
        else: false
      let hovered = case item.kind
        of skAll: state.hover.kind == hkSideAll
        of skWatched: state.hover.kind == hkSideWatched
        of skTopic: state.hover.kind in {hkSideTopic, hkSideTopicDel} and state.hover.idx == item.idx
        of skNewTopic: state.hover.kind == hkSideNewTopic
        of skCat: state.hover.kind == hkSideCat and state.hover.idx == item.idx
        else: false
      if active: canvas.fillRound(shrink(bounds, 3).toRectF, 5, col(pal.accentDimCol))
      elif hovered: canvas.fillRound(shrink(bounds, 3).toRectF, 5, col(pal.sideHoverCol))
      canvas.drawText(item.label, if active: fonts.uiBold else: fonts.ui, rect(Pad + 8, bounds.y, SidebarW - 56, bounds.y + bounds.h), col(if active: pal.textHiCol elif item.kind == skNewTopic: pal.textLoCol else: pal.textMidCol), clip = true)
      if item.kind == skTopic and hovered:
        let deleteRect = item.sideDelRect
        canvas.drawText("×", fonts.badge, deleteRect.toRectF, col(if state.hover.kind == hkSideTopicDel: pal.redCol else: pal.textMidCol))
      elif item.count > 0:
        let isFresh = item.kind == skTopic
        canvas.drawText($item.count, fonts.small, rect(SidebarW - 60, bounds.y, SidebarW - Pad, bounds.y + bounds.h),
                   col(if isFresh: pal.amberCol else: pal.textLoCol), clip = true)

proc paintThemeRow(canvas: Canvas, fonts: DeskFonts, state: DeskState, scene: Scene, h: float32) =
  let bounds = themeRect(h)
  if state.hover.kind == hkTheme: canvas.fillRound(shrink(bounds, 3).toRectF, 5, col(pal.sideHoverCol))
  canvas.drawText(scene.themeLabel, fonts.small, rect(Pad + 8, bounds.y, SidebarW - Pad, bounds.y + bounds.h), col(pal.textMidCol), clip = true)

# ---- toolbar ----------------------------------------------------------------------------------------------------

proc caretX(canvas: Canvas, fonts: DeskFonts, text: string, x: float32): float32 =
  discard canvas
  if text.len == 0: return x
  var lay = fonts.dw.textLayout(text, fonts.ui, 4000, 30)
  result = x + lay.measure.w - (if text.endsWith(" "): 0 else: 0)
  comRelease(lay)

proc paintToolbar(canvas: Canvas, fonts: DeskFonts, state: DeskState, w: float32) =
  canvas.fillRect(rect(SidebarW, 0, w, ToolbarH), col(pal.bgCol))
  let toolbar = toolbarRects(w)
  canvas.fillRound(toolbar.search.toRectF, 6, col(if state.searchFocus: pal.searchFocusCol else: pal.searchCol))
  if state.searchFocus: canvas.strokeRect(toolbar.search.toRectF, 1.5, col(pal.accentCol))
  let tx = toolbar.search.x + 10
  let box = rect(tx, toolbar.search.y, toolbar.search.x + toolbar.search.w - 32, toolbar.search.y + toolbar.search.h)
  if state.search.len == 0:
    canvas.drawText("Suchen (Strg+F)", fonts.ui, box, col(pal.textLoCol), clip = true)
  else:
    canvas.drawText(state.search, fonts.ui, box, col(pal.textHiCol), clip = true)
  if state.searchFocus:
    let cx = caretX(canvas, fonts, state.search[0 ..< state.caret], tx)
    canvas.fillRect(rect(cx, toolbar.search.y + 7, cx + 1.5, toolbar.search.y + toolbar.search.h - 7), col(pal.textHiCol))
  if state.search.len > 0:
    canvas.drawText("×", fonts.badge, toolbar.clear.toRectF, col(if state.hover.kind == hkSearchClear: pal.redCol else: pal.textMidCol))
  button(canvas, fonts, toolbar.pdf, "Nur mit PDF", state.hot(hkChipPdf), state.onlyPdf)
  button(canvas, fonts, toolbar.score, "Score ≥ 50", state.hot(hkChipScore), state.score50)
  button(canvas, fonts, toolbar.fresh, "Nur Neue", state.hot(hkChipNew), state.onlyNew)
  button(canvas, fonts, toolbar.newest, "Neueste", state.hot(hkSortNewest), not state.sortBest)
  button(canvas, fonts, toolbar.best, "Beste", state.hot(hkSortBest), state.sortBest)
  button(canvas, fonts, toolbar.watch, "★ Beobachten", state.hot(hkWatch))
  button(canvas, fonts, toolbar.feeds, "Feeds", state.hot(hkFeeds))
  button(canvas, fonts, toolbar.help, "?", state.hot(hkHelp))

# ---- cards ------------------------------------------------------------------------------------------------------

proc metaLine(paper: PaperItem): string =
  var parts: seq[string]
  let date = formatDate(paper.publishedAt)
  if date.len > 0: parts.add date
  let id = idLabel(paper)
  if id.len > 0: parts.add id
  let authors = shortAuthors(paper.authors)
  if authors.len > 0: parts.add authors
  if paper.category.len > 0: parts.add firstCategory(paper)
  parts.join("  ·  ")

proc paintCard(canvas: Canvas, fonts: DeskFonts, state: DeskState, paper: PaperItem, row: int, bounds: Box) =
  let selected = state.selected == row
  let hovered = state.hover.idx == row and state.hover.kind in {hkCard, hkCardOpen, hkCardFolder, hkCardDetails}
  if selected: canvas.fillRound(bounds.toRectF, 9, col(pal.accentCol))
  canvas.fillRound((if selected: shrink(bounds, 1.5) else: bounds).toRectF, 8, col(if hovered: pal.cardHoverCol else: pal.cardCol))
  # score badge
  let scoreBox = rect(bounds.x + 12, bounds.y + 12, bounds.x + 56, bounds.y + 56)
  canvas.fillRound(scoreBox, 9, col(scoreColor(paper.relevanceScore), 0.18))
  canvas.drawText($int(paper.relevanceScore + 0.5), fonts.badge, scoreBox, col(scoreColor(paper.relevanceScore)))
  if paper.watchNew:
    canvas.fillRound(rect(bounds.x + 14, bounds.y + 64, bounds.x + 22, bounds.y + 72), 4, col(pal.amberCol))
    canvas.drawText("NEU", fonts.smallBold, rect(bounds.x + 26, bounds.y + 60, bounds.x + 64, bounds.y + 76), col(pal.amberCol))
  let right = bounds.x + bounds.w - 14
  canvas.drawText(paper.title, fonts.title, rect(bounds.x + 68, bounds.y + 8, right, bounds.y + 46), col(pal.textHiCol), clip = true)
  canvas.drawText(metaLine(paper), fonts.small, rect(bounds.x + 68, bounds.y + 46, right, bounds.y + 64), col(pal.textLoCol), clip = true)
  if paper.gistSummary.len > 0:
    let gist = paper.gistSummary[0 ..< min(2, paper.gistSummary.len)].join(" ")
    canvas.drawText(gist, fonts.small, rect(bounds.x + 68, bounds.y + 64, right, bounds.y + 100), col(pal.textMidCol), clip = true)
  let buttons = cardButtons(bounds)
  let k = state.hover.kind
  let hot = state.hover.idx == row
  button(canvas, fonts, buttons.open, pdfLabelLong(paper), hot and k == hkCardOpen, paper.isPdfDownloaded and hot and k == hkCardOpen)
  button(canvas, fonts, buttons.folder, "Ordner", hot and k == hkCardFolder)
  button(canvas, fonts, buttons.details, "Details", hot and k == hkCardDetails)
  if paper.isPdfDownloaded:
    canvas.drawText("im Vault", fonts.small, rect(buttons.details.x + buttons.details.w + 12, buttons.details.y, right, buttons.details.y + buttons.details.h), col(pal.greenCol))

proc paintList(canvas: Canvas, fonts: DeskFonts, state: DeskState, scene: Scene, w, h: float32) =
  let area = listArea(w, h)
  canvas.fillRect(area.toRectF, col(pal.bgCol))
  canvas.pushClip(area.toRectF)
  if state.total == 0:
    canvas.drawText("Keine Papers für diesen Filter", fonts.titleBig, rect(area.x, area.y, area.x + area.w, area.y + 200), col(pal.textLoCol), clip = true)
  let (first, last) = state.visibleRange(w, h)
  for row in first ..< last:
    let k = row - scene.base
    if k < 0 or k >= scene.items.len: continue         # not loaded yet: the window asks for it
    canvas.paintCard(fonts, state, scene.items[k], row, state.cardRect(row, w, h))
  canvas.popClip()
  let thumb = state.thumbRect(w, h)
  if thumb.h > 0 and not state.detailOpen:
    let track = trackRect(w, h)
    canvas.fillRound(track.toRectF, 5, col(pal.trackCol))
    canvas.fillRound(thumb.toRectF, 5, col(if state.dragging or state.hover.kind == hkScrollbar: pal.thumbHotCol else: pal.thumbCol))

# ---- details overlay --------------------------------------------------------------------------------------------

proc paintDetails(canvas: Canvas, fonts: DeskFonts, state: var DeskState, scene: Scene, w, h: float32) =
  let paper = detailsPanel(w, h)
  canvas.fillRect(rect(paper.x - 6, paper.y, paper.x, paper.y + paper.h), col(0x000000'u32, 0.25))
  canvas.fillRect(paper.toRectF, col(pal.panelCol))
  canvas.fillRect(rect(paper.x, paper.y, paper.x + 1, paper.y + paper.h), col(pal.edgeCol))
  let buttons = detailsButtons(paper)
  let d = scene.detail
  button(canvas, fonts, buttons.open, pdfLabelLong(d), state.hot(hkDetailOpen))
  button(canvas, fonts, buttons.folder, "Ordner", state.hot(hkDetailFolder))
  button(canvas, fonts, buttons.source, "Quelle", state.hot(hkDetailSource))
  button(canvas, fonts, buttons.close, "×", state.hot(hkDetailClose))
  let body = detailsBody(paper)
  canvas.pushClip(body.toRectF)
  var y = body.y - state.detailScroll
  template section(text: string, fmt: Com, color: uint32, gap: float32) =
    if text.len > 0:
      var lay = fonts.dw.textLayout(text, fmt, body.w, 100000)
      let measured = lay.measure
      canvas.drawLayout(body.x, y, lay, col(color))
      comRelease(lay)
      y += measured.h + gap
  section(d.title, fonts.titleBig, pal.textHiCol, 6)
  section(metaLine(d), fonts.body, pal.textLoCol, 8)
  if d.authors.len > 0: section(d.authors.join(", "), fonts.body, pal.textMidCol, 10)
  if d.topics.len > 0: section("Themen: " & d.topics.join(", "), fonts.bodyBold, pal.amberCol, 10)
  section(scene.vaultNote, fonts.mono, if d.isPdfDownloaded: pal.greenCol else: pal.textLoCol, 12)
  if d.gistSummary.len > 0:
    section("Kernaussagen", fonts.bodyBold, pal.textHiCol, 2)
    section(d.gistSummary.join("\n"), fonts.body, pal.textMidCol, 12)
  section("Abstract", fonts.bodyBold, pal.textHiCol, 2)
  section(if d.abstractRaw.len > 0: d.abstractRaw else: "(kein Abstract vorhanden)", fonts.body, pal.textMidCol, 12)
  state.detailContentH = y + state.detailScroll - body.y
  canvas.popClip()

# ---- help ---------------------------------------------------------------------------------------------------------

const HelpLines = [
  "Maus",
  "  Klick auf eine Karte wählt sie, Doppelklick öffnet das PDF",
  "  Rechtsklick öffnet ein Menü mit weiteren Aktionen",
  "  Mausrad blättert, der Balken rechts lässt sich ziehen",
  "  Seitenleiste: Thema oder Fachgebiet wählen, erneut klicken hebt auf",
  "  + Neues Thema: Name und Keywords eingeben, Doppelklick auf ein Thema bearbeitet es",
  "  × neben einem Thema beendet das Beobachten (mit Rückfrage)",
  "",
  "Werkzeugleiste",
  "  Chips filtern (nur PDF, Score ab 50, nur neue Treffer)",
  "  Neueste / Beste ändert die Sortierung",
  "  ★ Beobachten öffnet die Keyword-Eingabe (mit der Suche als erstem Keyword)",
  "",
  "Tastatur (nur das Nötigste)",
  "  Strg+F  Suche      Esc  schließen / Suche verlassen",
  "  Pfeile, Bild auf/ab, Pos1/Ende  blättern",
  "",
  "Ein Klick oder eine Taste schließt diese Hilfe."]

proc paintHelp(canvas: Canvas, fonts: DeskFonts, w, h: float32) =
  canvas.fillRect(rect(0, 0, w, h), col(0x000000'u32, 0.6))
  const boxWidth = 640'f32
  let boxHeight = 36 + HelpLines.len.float32 * 22
  let bounds: Box = ((w - boxWidth) / 2, (h - boxHeight) / 2, boxWidth, boxHeight)
  canvas.fillRound(bounds.toRectF, 10, col(pal.panelCol))
  canvas.strokeRect(bounds.toRectF, 1, col(pal.edgeCol))
  canvas.drawText("PaperDesk · Hilfe", fonts.titleBig, rect(bounds.x + 20, bounds.y + 10, bounds.x + bounds.w, bounds.y + 40), col(pal.textHiCol))
  var y = bounds.y + 44
  for line in HelpLines:
    let head = line.len > 0 and line[0] != ' '
    canvas.drawText(line, if head: fonts.smallBold else: fonts.small, rect(bounds.x + 20, y, bounds.x + bounds.w - 20, y + 22), col(if head: pal.accentCol else: pal.textMidCol), clip = true)
    y += 22

# ---- whole window -----------------------------------------------------------------------------------------------

proc paintDesk*(canvas: Canvas, fonts: DeskFonts, state: var DeskState, scene: Scene, w, h: float32) =
  canvas.clear(col(pal.bgCol))
  canvas.paintList(fonts, state, scene, w, h)
  canvas.paintSidebar(fonts, state, scene, w, h)
  canvas.paintThemeRow(fonts, state, scene, h)
  canvas.paintToolbar(fonts, state, w)
  if state.detailOpen: canvas.paintDetails(fonts, state, scene, w, h)
  # status bar
  canvas.fillRect(rect(0, h - StatusH, w, h), col(pal.panelCol))
  let msg = if scene.status.len > 0: scene.status else: scene.hint
  canvas.drawText(msg, fonts.small, rect(Pad, h - StatusH, w * 0.62, h), col(if scene.status.len > 0: pal.textHiCol else: pal.textLoCol), clip = true)
  canvas.drawText(scene.info, fonts.smallRight, rect(w * 0.62, h - StatusH, w - Pad, h), col(pal.textLoCol), clip = true)
  if state.helpOpen: canvas.paintHelp(fonts, w, h)
