## Paints PaperDesk with Direct2D and DirectWrite: sidebar, toolbar, cards, details overlay, help. Only the
## visible cards are touched, so the cost does not depend on how many papers are loaded.
import std/strutils
import gfx/[com, d2d, dwrite]
import types, cells
import model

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

const
  Bg = 0x14171C'u32
  Panel = 0x1A1E25'u32
  Card = 0x20252E'u32
  CardHover = 0x262C37'u32
  Edge = 0x2E3541'u32
  Accent = 0x4C8DFF'u32
  AccentDim = 0x24385B'u32
  TextHi = 0xECEFF4'u32
  TextMid = 0xA9B1BE'u32
  TextLo = 0x6C7584'u32
  Green = 0x43C487'u32
  Amber = 0xF0B43C'u32
  Red = 0xE5645F'u32
  Face = "Segoe UI"

proc align(f: Com, horizontal: uint32, vertical = 0'u32, wrap = false) =
  ## IDWriteTextFormat: SetTextAlignment = 3 (0 leading, 1 trailing, 2 center), SetParagraphAlignment = 4
  ## (0 top, 2 center), SetWordWrapping = 5 (0 wrap, 1 no wrap).
  type SetU32 = proc (self: Com, v: uint32): int32 {.stdcall.}
  discard cast[SetU32](f.vtbl[3])(f, horizontal)
  discard cast[SetU32](f.vtbl[4])(f, vertical)
  discard cast[SetU32](f.vtbl[5])(f, if wrap: 0 else: 1)

proc makeFonts*(dw: DWrite): DeskFonts =
  result.dw = dw
  result.ui = dw.textFormat(Face, 13)
  result.uiBold = dw.textFormat(Face, 13, WeightSemiBold)
  result.small = dw.textFormat(Face, 12)
  result.smallBold = dw.textFormat(Face, 12, WeightSemiBold)
  result.title = dw.textFormat(Face, 14.5, WeightSemiBold)
  result.titleBig = dw.textFormat(Face, 16.5, WeightSemiBold)
  result.body = dw.textFormat(Face, 13.5)
  result.bodyBold = dw.textFormat(Face, 13.5, WeightSemiBold)
  result.badge = dw.textFormat(Face, 15, WeightSemiBold)
  result.mono = dw.textFormat("Consolas", 12)
  result.ui.align(0, 2)
  result.uiBold.align(0, 2)
  result.small.align(0, 2)
  result.smallRight = dw.textFormat(Face, 12)
  result.smallRight.align(1, 2)
  result.smallBold.align(0, 2)
  result.title.align(0, 0, true)
  result.titleBig.align(0, 0, true)
  result.body.align(0, 0, true)
  result.bodyBold.align(0, 0, true)
  result.badge.align(2, 2)
  result.mono.align(0, 0, true)

func col(hex: uint32, a = 1'f32): ColorF = rgb8(hex, a)

func toRectF(r: Box): RectF = rect(r.x, r.y, r.x + r.w, r.y + r.h)

func shrink(r: Box, d: float32): Box = (r.x + d, r.y + d, r.w - 2 * d, r.h - 2 * d)

func scoreColor(score: float32): uint32 =
  if score >= 70: Green elif score >= 50: Amber else: TextLo

proc button(c: Canvas, f: DeskFonts, r: Box, label: string, hot: bool, active = false) =
  c.fillRound(r.toRectF, 5, col(if active: Accent elif hot: 0x3A4352'u32 else: 0x2A303B'u32))
  c.drawText(label, f.small, rect(r.x + 8, r.y, r.x + r.w - 8, r.y + r.h), col(if active: 0xFFFFFF'u32 else: TextHi), clip = true)

func hot(s: DeskState, k: HitKind, idx = 0): bool = s.hover.kind == k and (s.hover.idx == idx or k notin {hkCard, hkCardOpen, hkCardFolder, hkCardDetails, hkSideTopic, hkSideTopicDel, hkSideCat})

proc pdfLabelLong(p: PaperItem): string =
  if p.isPdfDownloaded: "PDF öffnen" else: "PDF laden"

# ---- sidebar ----------------------------------------------------------------------------------------------------

proc paintSidebar(c: Canvas, f: DeskFonts, s: DeskState, sc: Scene, w, h: float32) =
  c.fillRect(rect(0, ToolbarH, SidebarW, h - StatusH), col(Panel))
  c.fillRect(rect(SidebarW - 1, ToolbarH, SidebarW, h - StatusH), col(Edge))
  c.drawText("PaperDesk", f.titleBig, rect(Pad + 4, 0, SidebarW, ToolbarH), col(TextHi))
  for it in sc.side:
    let r = it.sideRect
    case it.kind
    of skHeader:
      c.drawText(it.label, f.smallBold, rect(Pad + 4, r.y + 8, SidebarW, r.y + r.h), col(TextLo))
    else:
      let active = case it.kind
        of skAll: s.topic == ""
        of skWatched: s.topic == "*"
        of skTopic: s.topic == it.label
        of skCat: s.category == it.label
        else: false
      let hovered = case it.kind
        of skAll: s.hover.kind == hkSideAll
        of skWatched: s.hover.kind == hkSideWatched
        of skTopic: s.hover.kind in {hkSideTopic, hkSideTopicDel} and s.hover.idx == it.idx
        of skCat: s.hover.kind == hkSideCat and s.hover.idx == it.idx
        else: false
      if active: c.fillRound(shrink(r, 3).toRectF, 5, col(AccentDim))
      elif hovered: c.fillRound(shrink(r, 3).toRectF, 5, col(0x232934'u32))
      c.drawText(it.label, if active: f.uiBold else: f.ui, rect(Pad + 8, r.y, SidebarW - 56, r.y + r.h), col(if active: TextHi else: TextMid), clip = true)
      if it.kind == skTopic and hovered:
        let d = it.sideDelRect
        c.drawText("×", f.badge, d.toRectF, col(if s.hover.kind == hkSideTopicDel: Red else: TextMid))
      elif it.count > 0:
        let isFresh = it.kind == skTopic
        c.drawText($it.count, f.small, rect(SidebarW - 60, r.y, SidebarW - Pad, r.y + r.h),
                   col(if isFresh: Amber else: TextLo), clip = true)

# ---- toolbar ----------------------------------------------------------------------------------------------------

proc caretX(c: Canvas, f: DeskFonts, text: string, x: float32): float32 =
  if text.len == 0: return x
  var lay = f.dw.textLayout(text, f.ui, 4000, 30)
  result = x + lay.measure.w - (if text.endsWith(" "): 0 else: 0)
  comRelease(lay)

proc paintToolbar(c: Canvas, f: DeskFonts, s: DeskState, w: float32) =
  c.fillRect(rect(SidebarW, 0, w, ToolbarH), col(Bg))
  let t = toolbarRects(w)
  c.fillRound(t.search.toRectF, 6, col(if s.searchFocus: 0x1F2A3E'u32 else: 0x1D222A'u32))
  if s.searchFocus: c.strokeRect(t.search.toRectF, 1.5, col(Accent))
  let tx = t.search.x + 10
  let box = rect(tx, t.search.y, t.search.x + t.search.w - 32, t.search.y + t.search.h)
  if s.search.len == 0:
    c.drawText("Suchen (Strg+F)", f.ui, box, col(TextLo), clip = true)
  else:
    c.drawText(s.search, f.ui, box, col(TextHi), clip = true)
  if s.searchFocus:
    let cx = caretX(c, f, s.search[0 ..< s.caret], tx)
    c.fillRect(rect(cx, t.search.y + 7, cx + 1.5, t.search.y + t.search.h - 7), col(TextHi))
  if s.search.len > 0:
    c.drawText("×", f.badge, t.clear.toRectF, col(if s.hover.kind == hkSearchClear: Red else: TextMid))
  button(c, f, t.pdf, "Nur mit PDF", s.hot(hkChipPdf), s.onlyPdf)
  button(c, f, t.score, "Score ≥ 50", s.hot(hkChipScore), s.score50)
  button(c, f, t.fresh, "Nur Neue", s.hot(hkChipNew), s.onlyNew)
  button(c, f, t.newest, "Neueste", s.hot(hkSortNewest), not s.sortBest)
  button(c, f, t.best, "Beste", s.hot(hkSortBest), s.sortBest)
  button(c, f, t.watch, "★ Beobachten", s.hot(hkWatch))
  button(c, f, t.feeds, "Feeds", s.hot(hkFeeds))
  button(c, f, t.help, "?", s.hot(hkHelp))

# ---- cards ------------------------------------------------------------------------------------------------------

proc metaLine(p: PaperItem): string =
  var parts: seq[string]
  let d = formatDate(p.publishedAt)
  if d.len > 0: parts.add d
  let id = idLabel(p)
  if id.len > 0: parts.add id
  let a = shortAuthors(p.authors)
  if a.len > 0: parts.add a
  if p.category.len > 0: parts.add firstCategory(p)
  parts.join("  ·  ")

proc paintCard(c: Canvas, f: DeskFonts, s: DeskState, p: PaperItem, row: int, r: Box) =
  let selected = s.selected == row
  let hovered = s.hover.idx == row and s.hover.kind in {hkCard, hkCardOpen, hkCardFolder, hkCardDetails}
  if selected: c.fillRound(r.toRectF, 9, col(Accent))
  c.fillRound((if selected: shrink(r, 1.5) else: r).toRectF, 8, col(if hovered: CardHover else: Card))
  # score badge
  let sc = rect(r.x + 12, r.y + 12, r.x + 56, r.y + 56)
  c.fillRound(sc, 9, col(scoreColor(p.relevanceScore), 0.18))
  c.drawText($int(p.relevanceScore + 0.5), f.badge, sc, col(scoreColor(p.relevanceScore)))
  if p.watchNew:
    c.fillRound(rect(r.x + 14, r.y + 64, r.x + 22, r.y + 72), 4, col(Amber))
    c.drawText("NEU", f.smallBold, rect(r.x + 26, r.y + 60, r.x + 64, r.y + 76), col(Amber))
  let right = r.x + r.w - 14
  c.drawText(p.title, f.title, rect(r.x + 68, r.y + 8, right, r.y + 46), col(TextHi), clip = true)
  c.drawText(metaLine(p), f.small, rect(r.x + 68, r.y + 46, right, r.y + 64), col(TextLo), clip = true)
  if p.gistSummary.len > 0:
    let gist = p.gistSummary[0 ..< min(2, p.gistSummary.len)].join(" ")
    c.drawText(gist, f.small, rect(r.x + 68, r.y + 64, right, r.y + 100), col(TextMid), clip = true)
  let b = cardButtons(r)
  let k = s.hover.kind
  let on = s.hover.idx == row
  button(c, f, b.open, pdfLabelLong(p), on and k == hkCardOpen, p.isPdfDownloaded and on and k == hkCardOpen)
  button(c, f, b.folder, "Ordner", on and k == hkCardFolder)
  button(c, f, b.details, "Details", on and k == hkCardDetails)
  if p.isPdfDownloaded:
    c.drawText("im Vault", f.small, rect(b.details.x + b.details.w + 12, b.details.y, right, b.details.y + b.details.h), col(Green))

proc paintList(c: Canvas, f: DeskFonts, s: DeskState, sc: Scene, w, h: float32) =
  let a = listArea(w, h)
  c.fillRect(a.toRectF, col(Bg))
  c.pushClip(a.toRectF)
  if s.total == 0:
    c.drawText("Keine Papers für diesen Filter", f.titleBig, rect(a.x, a.y, a.x + a.w, a.y + 200), col(TextLo), clip = true)
  let (first, last) = s.visibleRange(w, h)
  for row in first ..< last:
    let k = row - sc.base
    if k < 0 or k >= sc.items.len: continue         # not loaded yet: the window asks for it
    c.paintCard(f, s, sc.items[k], row, s.cardRect(row, w, h))
  c.popClip()
  let th = s.thumbRect(w, h)
  if th.h > 0 and not s.detailOpen:
    let tr = trackRect(w, h)
    c.fillRound(tr.toRectF, 5, col(0x1A1E25'u32))
    c.fillRound(th.toRectF, 5, col(if s.dragging or s.hover.kind == hkScrollbar: 0x7C8798'u32 else: 0x4A5363'u32))

# ---- details overlay --------------------------------------------------------------------------------------------

proc paintDetails(c: Canvas, f: DeskFonts, s: var DeskState, sc: Scene, w, h: float32) =
  let p = detailsPanel(w, h)
  c.fillRect(rect(p.x - 6, p.y, p.x, p.y + p.h), col(0x000000'u32, 0.25))
  c.fillRect(p.toRectF, col(Panel))
  c.fillRect(rect(p.x, p.y, p.x + 1, p.y + p.h), col(Edge))
  let b = detailsButtons(p)
  let d = sc.detail
  button(c, f, b.open, pdfLabelLong(d), s.hot(hkDetailOpen))
  button(c, f, b.folder, "Ordner", s.hot(hkDetailFolder))
  button(c, f, b.source, "Quelle", s.hot(hkDetailSource))
  button(c, f, b.close, "×", s.hot(hkDetailClose))
  let body = detailsBody(p)
  c.pushClip(body.toRectF)
  var y = body.y - s.detailScroll
  template section(text: string, fmt: Com, color: uint32, gap: float32) =
    if text.len > 0:
      var lay = f.dw.textLayout(text, fmt, body.w, 100000)
      let m = lay.measure
      c.drawLayout(body.x, y, lay, col(color))
      comRelease(lay)
      y += m.h + gap
  section(d.title, f.titleBig, TextHi, 6)
  section(metaLine(d), f.body, TextLo, 8)
  if d.authors.len > 0: section(d.authors.join(", "), f.body, TextMid, 10)
  if d.topics.len > 0: section("Themen: " & d.topics.join(", "), f.bodyBold, Amber, 10)
  section(sc.vaultNote, f.mono, if d.isPdfDownloaded: Green else: TextLo, 12)
  if d.gistSummary.len > 0:
    section("Kernaussagen", f.bodyBold, TextHi, 2)
    section(d.gistSummary.join("\n"), f.body, TextMid, 12)
  section("Abstract", f.bodyBold, TextHi, 2)
  section(if d.abstractRaw.len > 0: d.abstractRaw else: "(kein Abstract vorhanden)", f.body, TextMid, 12)
  s.detailContentH = y + s.detailScroll - body.y
  c.popClip()

# ---- help ---------------------------------------------------------------------------------------------------------

const HelpLines = [
  "Maus",
  "  Klick auf eine Karte wählt sie, Doppelklick öffnet das PDF",
  "  Rechtsklick öffnet ein Menü mit weiteren Aktionen",
  "  Mausrad blättert, der Balken rechts lässt sich ziehen",
  "  Seitenleiste: Thema oder Fachgebiet wählen, erneut klicken hebt auf",
  "  × neben einem Thema beendet das Beobachten (mit Rückfrage)",
  "",
  "Werkzeugleiste",
  "  Chips filtern (nur PDF, Score ab 50, nur neue Treffer)",
  "  Neueste / Beste ändert die Sortierung",
  "  ★ Beobachten macht aus der Suche ein Thema oder ergänzt das gewählte",
  "",
  "Tastatur (nur das Nötigste)",
  "  Strg+F  Suche      Esc  schließen / Suche verlassen",
  "  Pfeile, Bild auf/ab, Pos1/Ende  blättern",
  "",
  "Ein Klick oder eine Taste schließt diese Hilfe."]

proc paintHelp(c: Canvas, f: DeskFonts, w, h: float32) =
  c.fillRect(rect(0, 0, w, h), col(0x000000'u32, 0.6))
  let bw = 640'f32
  let bh = 36 + HelpLines.len.float32 * 22
  let r: Box = ((w - bw) / 2, (h - bh) / 2, bw, bh)
  c.fillRound(r.toRectF, 10, col(Panel))
  c.strokeRect(r.toRectF, 1, col(Edge))
  c.drawText("PaperDesk · Hilfe", f.titleBig, rect(r.x + 20, r.y + 10, r.x + r.w, r.y + 40), col(TextHi))
  var y = r.y + 44
  for l in HelpLines:
    let head = l.len > 0 and l[0] != ' '
    c.drawText(l, if head: f.smallBold else: f.small, rect(r.x + 20, y, r.x + r.w - 20, y + 22), col(if head: Accent else: TextMid), clip = true)
    y += 22

# ---- whole window -----------------------------------------------------------------------------------------------

proc paintDesk*(c: Canvas, f: DeskFonts, s: var DeskState, sc: Scene, w, h: float32) =
  c.clear(col(Bg))
  c.paintList(f, s, sc, w, h)
  c.paintSidebar(f, s, sc, w, h)
  c.paintToolbar(f, s, w)
  if s.detailOpen: c.paintDetails(f, s, sc, w, h)
  # status bar
  c.fillRect(rect(0, h - StatusH, w, h), col(Panel))
  let msg = if sc.status.len > 0: sc.status else: sc.hint
  c.drawText(msg, f.small, rect(Pad, h - StatusH, w * 0.62, h), col(if sc.status.len > 0: TextHi else: TextLo), clip = true)
  c.drawText(sc.info, f.smallRight, rect(w * 0.62, h - StatusH, w - Pad, h), col(TextLo), clip = true)
  if s.helpOpen: c.paintHelp(f, w, h)
