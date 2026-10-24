## PaperDesk's view model: layout in DIPs, hit testing, the sidebar list, search box editing and scrolling.
## Pure (no Win32, no Direct2D): `render.nim` paints what this describes, `window.nim` feeds it mouse and keys.
import std/strutils
import windowing

const
  SidebarW* = 220'f32
  ToolbarH* = 52'f32
  StatusH* = 26'f32
  CardH* = 132'f32
  CardGap* = 8'f32
  Pitch* = CardH + CardGap
  DetailsW* = 480'f32
  Pad* = 12'f32
  ScrollW* = 12'f32
  SideRowH* = 26'f32
  SideHeadH* = 34'f32
  ThemeRowH* = 28'f32
  WindowSize* = 300             ## cards held in memory
  WindowMargin* = 40            ## cards of reserve before another window is loaded
  WheelPx* = 90'f32             ## one wheel notch

type
  Box* = tuple[x, y, w, h: float32]

  HitKind* = enum
    hkNone, hkSideAll, hkSideWatched, hkSideTopic, hkSideTopicDel, hkSideNewTopic, hkSideCat,
    hkSearch, hkSearchClear, hkChipPdf, hkChipScore, hkChipNew, hkSortNewest, hkSortBest, hkWatch, hkFeeds, hkHelp, hkTheme,
    hkCard, hkCardOpen, hkCardFolder, hkCardDetails, hkScrollbar,
    hkDetailOpen, hkDetailFolder, hkDetailSource, hkDetailClose, hkDetailBody, hkOverlay

  Hit* = object
    kind*: HitKind
    idx*: int                   ## topic / category index in the sidebar data, or the card row

  SideKind* = enum skHeader, skAll, skWatched, skTopic, skNewTopic, skCat

  SideItem* = object
    kind*: SideKind
    label*: string
    count*: int                 ## papers (categories) or new hits (topics)
    idx*: int                   ## index into the topic / category list
    y*: float32

  DeskState* = object
    total*: int                 ## papers matching the filters
    scrollY*: float32
    selected*: int              ## row, -1 = none
    topic*, category*: string   ## "" = none, topic "*" = any watched
    onlyPdf*, score50*, onlyNew*, sortBest*: bool
    search*: string
    caret*: int                 ## byte offset into `search`, always on a rune boundary
    searchFocus*: bool
    detailOpen*: bool
    detailId*: int64
    detailScroll*, detailContentH*: float32   ## content height is measured by the renderer
    helpOpen*: bool
    dragging*: bool             ## the scrollbar thumb is being dragged
    dragGrab*: float32          ## where inside the thumb the mouse took hold
    hover*: Hit

  ToolbarRects* = object
    search*, clear*, pdf*, score*, fresh*, newest*, best*, watch*, feeds*, help*: Box

func newDeskState*(): DeskState = DeskState(selected: -1)

func rectOf*(x, y, w, h: float32): Box = (x, y, w, h)

func inside*(r: Box, px, py: float32): bool =
  px >= r.x and px < r.x + r.w and py >= r.y and py < r.y + r.h

# ---- areas ----------------------------------------------------------------------------------------------------

func listArea*(w, h: float32): Box = (SidebarW, ToolbarH, w - SidebarW, h - ToolbarH - StatusH)

func contentHeight*(total: int): float32 =
  if total <= 0: 0'f32 else: total.float32 * Pitch + CardGap

func maxScroll*(s: DeskState, w, h: float32): float32 =
  max(0'f32, contentHeight(s.total) - listArea(w, h).h)

func clampScroll*(s: var DeskState, w, h: float32) = s.scrollY = clamp(s.scrollY, 0'f32, s.maxScroll(w, h))

func scrollBy*(s: var DeskState, dy: float32, w, h: float32) =
  s.scrollY += dy
  s.clampScroll(w, h)

func visibleRange*(s: DeskState, w, h: float32): tuple[first, last: int] =
  ## Cards [first, last) that touch the list area.
  if s.total <= 0: return (0, 0)
  let a = listArea(w, h)
  result.first = clamp(int((s.scrollY - CardGap) / Pitch), 0, s.total - 1)
  result.last = clamp(int((s.scrollY + a.h) / Pitch) + 1, result.first, s.total)

func cardRect*(s: DeskState, row: int, w, h: float32): Box =
  let a = listArea(w, h)
  (a.x + Pad, a.y + CardGap + row.float32 * Pitch - s.scrollY, a.w - 2 * Pad - ScrollW, CardH)

func ensureVisible*(s: var DeskState, row: int, w, h: float32) =
  if row < 0: return
  let a = listArea(w, h)
  let top = CardGap + row.float32 * Pitch
  if top < s.scrollY: s.scrollY = top - CardGap
  elif top + CardH > s.scrollY + a.h: s.scrollY = top + CardH + CardGap - a.h
  s.clampScroll(w, h)

func moveSelection*(s: var DeskState, delta: int, w, h: float32) =
  if s.total == 0: return
  s.selected = clamp((if s.selected < 0: 0 else: s.selected + delta), 0, s.total - 1)
  s.ensureVisible(s.selected, w, h)

# ---- scrollbar --------------------------------------------------------------------------------------------------

func trackRect*(w, h: float32): Box =
  let a = listArea(w, h)
  (a.x + a.w - ScrollW - 2, a.y + 2, ScrollW, a.h - 4)

func thumbRect*(s: DeskState, w, h: float32): Box =
  ## Empty (zero height) when everything fits.
  let t = trackRect(w, h)
  let m = s.maxScroll(w, h)
  if m <= 0: return (t.x, t.y, t.w, 0)
  let ch = contentHeight(s.total)
  let th = max(32'f32, t.h * listArea(w, h).h / ch)
  (t.x, t.y + (t.h - th) * s.scrollY / m, t.w, th)

func scrollFromThumb*(s: var DeskState, mouseY: float32, w, h: float32) =
  ## Dragging: the thumb's grab point follows the mouse.
  let t = trackRect(w, h)
  let th = s.thumbRect(w, h).h
  if t.h - th <= 0: return
  let f = clamp((mouseY - s.dragGrab - t.y) / (t.h - th), 0'f32, 1'f32)
  s.scrollY = f * s.maxScroll(w, h)

# ---- toolbar ----------------------------------------------------------------------------------------------------

func toolbarRects*(w: float32): ToolbarRects =
  let y = 10'f32
  let hh = 32'f32
  var x = SidebarW + Pad
  template chip(wd: float32): Box =
    let r: Box = (x, y, wd, hh)
    x += wd + 8
    r
  let fixedW = 120'f32 + 106 + 84 + 8 + 84 + 84 + 120 + 80 + 34 + 8 * 8
  let searchW = clamp(w - SidebarW - 2 * Pad - fixedW, 140'f32, 340'f32)
  result.search = chip(searchW)
  result.clear = (result.search.x + result.search.w - 28, y + 4, 24, hh - 8)
  result.pdf = chip(120)
  result.score = chip(106)
  result.fresh = chip(84)
  x += 8
  result.newest = chip(84)
  result.best = chip(84)
  result.watch = chip(120)
  result.feeds = chip(80)
  result.help = chip(34)

# ---- sidebar ----------------------------------------------------------------------------------------------------

func buildSidebar*(topics: seq[tuple[name: string, fresh: int]], cats: seq[tuple[category: string, count: int]],
                   h: float32): seq[SideItem] =
  ## THEMEN: all, watched, one row per topic, "+ Neues Thema". FACH: as many categories as fit above the status bar.
  var y = ToolbarH
  result.add SideItem(kind: skHeader, label: "THEMEN", y: y)
  y += SideHeadH
  result.add SideItem(kind: skAll, label: "Alle", y: y)
  y += SideRowH
  result.add SideItem(kind: skWatched, label: "★ Beobachtet", y: y)
  y += SideRowH
  for i, t in topics:
    result.add SideItem(kind: skTopic, label: t.name, count: t.fresh, idx: i, y: y)
    y += SideRowH
  result.add SideItem(kind: skNewTopic, label: "+ Neues Thema", y: y)
  y += SideRowH
  y += 8
  result.add SideItem(kind: skHeader, label: "FACH", y: y)
  y += SideHeadH
  for i, c in cats:
    if y + SideRowH > h - StatusH - ThemeRowH - 6: break
    result.add SideItem(kind: skCat, label: c.category, count: c.count, idx: i, y: y)
    y += SideRowH

func sideRect*(it: SideItem): Box =
  (0'f32, it.y, SidebarW, (if it.kind == skHeader: SideHeadH else: SideRowH))

func themeRect*(h: float32): Box = (0'f32, h - StatusH - ThemeRowH - 4, SidebarW, ThemeRowH)
  ## The row at the bottom of the sidebar that switches auto / light / dark.

func sideDelRect*(it: SideItem): Box = (SidebarW - 30, it.y + 2, 22, SideRowH - 4)

# ---- cards and details ------------------------------------------------------------------------------------------

func cardButtons*(card: Box): tuple[open, folder, details: Box] =
  let y = card.y + CardH - 30
  (open: (card.x + 68, y, 104'f32, 24'f32), folder: (card.x + 68 + 112, y, 76'f32, 24'f32),
   details: (card.x + 68 + 196, y, 84'f32, 24'f32))

func detailsPanel*(w, h: float32): Box = (w - DetailsW, ToolbarH, DetailsW, h - ToolbarH - StatusH)

func detailsButtons*(p: Box): tuple[open, folder, source, close: Box] =
  (open: (p.x + Pad, p.y + Pad, 104'f32, 28'f32), folder: (p.x + Pad + 112, p.y + Pad, 76'f32, 28'f32),
   source: (p.x + Pad + 196, p.y + Pad, 76'f32, 28'f32), close: (p.x + p.w - Pad - 28, p.y + Pad, 28'f32, 28'f32))

func detailsBody*(p: Box): Box = (p.x + Pad, p.y + 2 * Pad + 28, p.w - 2 * Pad, p.h - 3 * Pad - 28)

func maxDetailScroll*(s: DeskState, w, h: float32): float32 =
  max(0'f32, s.detailContentH - detailsBody(detailsPanel(w, h)).h)

# ---- hit testing ------------------------------------------------------------------------------------------------

func hitTest*(s: DeskState, px, py, w, h: float32, side: seq[SideItem]): Hit =
  template got(k: HitKind, i = 0) = return Hit(kind: k, idx: i)
  if s.helpOpen: got hkOverlay
  if s.detailOpen:
    let p = detailsPanel(w, h)
    if p.inside(px, py):
      let b = detailsButtons(p)
      if b.close.inside(px, py): got hkDetailClose
      if b.open.inside(px, py): got hkDetailOpen
      if b.folder.inside(px, py): got hkDetailFolder
      if b.source.inside(px, py): got hkDetailSource
      got hkDetailBody
  if py < ToolbarH and px >= SidebarW:
    let t = toolbarRects(w)
    if s.search.len > 0 and t.clear.inside(px, py): got hkSearchClear
    if t.search.inside(px, py): got hkSearch
    if t.pdf.inside(px, py): got hkChipPdf
    if t.score.inside(px, py): got hkChipScore
    if t.fresh.inside(px, py): got hkChipNew
    if t.newest.inside(px, py): got hkSortNewest
    if t.best.inside(px, py): got hkSortBest
    if t.watch.inside(px, py): got hkWatch
    if t.feeds.inside(px, py): got hkFeeds
    if t.help.inside(px, py): got hkHelp
    return
  if px < SidebarW:
    if themeRect(h).inside(px, py): got hkTheme
    for it in side:
      if it.kind == skHeader or not it.sideRect.inside(px, py): continue
      case it.kind
      of skAll: got hkSideAll
      of skWatched: got hkSideWatched
      of skTopic:
        if it.sideDelRect.inside(px, py): got hkSideTopicDel, it.idx
        got hkSideTopic, it.idx
      of skNewTopic: got hkSideNewTopic
      of skCat: got hkSideCat, it.idx
      else: discard
    return
  let a = listArea(w, h)
  if not a.inside(px, py): return
  if not s.detailOpen and s.thumbRect(w, h).h > 0 and trackRect(w, h).inside(px, py): got hkScrollbar
  let (first, last) = s.visibleRange(w, h)
  for row in first ..< last:
    let c = s.cardRect(row, w, h)
    if c.inside(px, py) and py < a.y + a.h:
      let b = cardButtons(c)
      if b.open.inside(px, py): got hkCardOpen, row
      if b.folder.inside(px, py): got hkCardFolder, row
      if b.details.inside(px, py): got hkCardDetails, row
      got hkCard, row

func hintFor*(k: HitKind): string =
  case k
  of hkNone: ""
  of hkSideAll: "Alle Papers anzeigen"
  of hkSideWatched: "Nur Papers, die zu einem beobachteten Thema passen"
  of hkSideTopic: "Papers dieses beobachteten Themas anzeigen; Doppelklick bearbeitet die Keywords"
  of hkSideNewTopic: "Ein neues Thema anlegen und seine Keywords eingeben"
  of hkSideTopicDel: "Thema nicht mehr beobachten (mit Rückfrage)"
  of hkSideCat: "Nach Fachgebiet filtern (erneut klicken hebt den Filter auf)"
  of hkSearch: "Suchen in Titel, Autoren, DOI und arXiv-Nummer (Strg+F)"
  of hkSearchClear: "Suche leeren"
  of hkChipPdf: "Nur Papers anzeigen, deren PDF schon geladen ist"
  of hkChipScore: "Nur Papers mit Relevanz ab 50"
  of hkChipNew: "Nur neue Treffer beobachteter Themen"
  of hkSortNewest: "Neueste zuerst"
  of hkSortBest: "Beste (höchste Relevanz) zuerst"
  of hkWatch: "Keywords eingeben und beobachten (übernimmt die Suche; bei gewähltem Thema: dieses bearbeiten)"
  of hkFeeds: "Feeds verwalten: hinzufügen, an- oder ausschalten, löschen"
  of hkHelp: "Hilfe anzeigen"
  of hkTheme: "Darstellung wechseln: automatisch (wie Windows), hell, dunkel"
  of hkCard: "Klick wählt, Doppelklick öffnet das PDF, Rechtsklick zeigt weitere Aktionen"
  of hkCardOpen: "PDF öffnen (wird bei Bedarf zuerst geladen)"
  of hkCardFolder: "Den Ordner des PDFs im Explorer zeigen"
  of hkCardDetails: "Abstract, Autoren und Themen anzeigen"
  of hkScrollbar: "Ziehen zum Blättern"
  of hkDetailOpen: "PDF öffnen"
  of hkDetailFolder: "Ordner im Explorer zeigen"
  of hkDetailSource: "Die Quelle im Browser öffnen"
  of hkDetailClose: "Details schließen (Esc)"
  of hkDetailBody: "Mausrad blättert im Abstract"
  of hkOverlay: "Klick schließt die Hilfe"

func isClickable*(k: HitKind): bool = k notin {hkNone, hkDetailBody, hkOverlay, hkSearch}

# ---- search box ---------------------------------------------------------------------------------------------------

func prevBoundary(t: string, i: int): int =
  result = i - 1
  while result > 0 and (t[result].ord and 0xC0) == 0x80: dec result
  result = max(result, 0)

func nextBoundary(t: string, i: int): int =
  result = i + 1
  while result < t.len and (t[result].ord and 0xC0) == 0x80: inc result
  result = min(result, t.len)

func insertText*(s: var DeskState, text: string) =
  s.search.insert(text, s.caret)
  s.caret += text.len

func backspace*(s: var DeskState): bool =
  ## true if the text changed.
  if s.caret == 0: return false
  let p = prevBoundary(s.search, s.caret)
  s.search.delete(p ..< s.caret)
  s.caret = p
  true

func deleteForward*(s: var DeskState): bool =
  if s.caret >= s.search.len: return false
  s.search.delete(s.caret ..< nextBoundary(s.search, s.caret))
  true

func caretLeft*(s: var DeskState) = s.caret = prevBoundary(s.search, s.caret)
func caretRight*(s: var DeskState) = s.caret = nextBoundary(s.search, s.caret)

func clearSearch*(s: var DeskState): bool =
  result = s.search.len > 0
  s.search = ""
  s.caret = 0

# ---- sorting out which window of cards to hold -------------------------------------------------------------------

func wanted*(s: DeskState, w, h: float32): tuple[first, last: int] =
  ## The cards that must be loaded: visible ones plus the selected one.
  result = s.visibleRange(w, h)
  if s.selected >= 0 and s.total > 0:
    result.first = min(result.first, s.selected)
    result.last = max(result.last, s.selected + 1)

func loadBase*(s: DeskState, w, h: float32): int =
  let (f, l) = s.visibleRange(w, h)
  windowStart(f, l - f, WindowSize, s.total)
