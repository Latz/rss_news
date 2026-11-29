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

func inside*(rect: Box, px, py: float32): bool =
  px >= rect.x and px < rect.x + rect.w and py >= rect.y and py < rect.y + rect.h

# ---- areas ----------------------------------------------------------------------------------------------------

func listArea*(w, h: float32): Box = (SidebarW, ToolbarH, w - SidebarW, h - ToolbarH - StatusH)

func contentHeight*(total: int): float32 =
  if total <= 0: 0'f32 else: total.float32 * Pitch + CardGap

func maxScroll*(state: DeskState, w, h: float32): float32 =
  max(0'f32, contentHeight(state.total) - listArea(w, h).h)

func clampScroll*(state: var DeskState, w, h: float32) = state.scrollY = clamp(state.scrollY, 0'f32, state.maxScroll(w, h))

func scrollBy*(state: var DeskState, dy: float32, w, h: float32) =
  state.scrollY += dy
  state.clampScroll(w, h)

func visibleRange*(state: DeskState, w, h: float32): tuple[first, last: int] =
  ## Cards [first, last) that touch the list area.
  if state.total <= 0: return (0, 0)
  let area = listArea(w, h)
  result.first = clamp(int((state.scrollY - CardGap) / Pitch), 0, state.total - 1)
  result.last = clamp(int((state.scrollY + area.h) / Pitch) + 1, result.first, state.total)

func cardRect*(state: DeskState, row: int, w, h: float32): Box =
  let area = listArea(w, h)
  (area.x + Pad, area.y + CardGap + row.float32 * Pitch - state.scrollY, area.w - 2 * Pad - ScrollW, CardH)

func ensureVisible*(state: var DeskState, row: int, w, h: float32) =
  if row < 0: return
  let area = listArea(w, h)
  let top = CardGap + row.float32 * Pitch
  if top < state.scrollY: state.scrollY = top - CardGap
  elif top + CardH > state.scrollY + area.h: state.scrollY = top + CardH + CardGap - area.h
  state.clampScroll(w, h)

func moveSelection*(state: var DeskState, delta: int, w, h: float32) =
  if state.total == 0: return
  state.selected = clamp((if state.selected < 0: 0 else: state.selected + delta), 0, state.total - 1)
  state.ensureVisible(state.selected, w, h)

# ---- scrollbar --------------------------------------------------------------------------------------------------

func trackRect*(w, h: float32): Box =
  let area = listArea(w, h)
  (area.x + area.w - ScrollW - 2, area.y + 2, ScrollW, area.h - 4)

func thumbRect*(state: DeskState, w, h: float32): Box =
  ## Empty (zero height) when everything fits.
  let track = trackRect(w, h)
  let scrollLimit = state.maxScroll(w, h)
  if scrollLimit <= 0: return (track.x, track.y, track.w, 0)
  let ch = contentHeight(state.total)
  let thumbHeight = max(32'f32, track.h * listArea(w, h).h / ch)
  (track.x, track.y + (track.h - thumbHeight) * state.scrollY / scrollLimit, track.w, thumbHeight)

func scrollFromThumb*(state: var DeskState, mouseY: float32, w, h: float32) =
  ## Dragging: the thumb's grab point follows the mouse.
  let track = trackRect(w, h)
  let thumb = state.thumbRect(w, h).h
  if track.h - thumb <= 0: return
  let fraction = clamp((mouseY - state.dragGrab - track.y) / (track.h - thumb), 0'f32, 1'f32)
  state.scrollY = fraction * state.maxScroll(w, h)

# ---- toolbar ----------------------------------------------------------------------------------------------------

func toolbarRects*(w: float32): ToolbarRects =
  const y = 10'f32
  const hh = 32'f32
  var x = SidebarW + Pad
  template chip(width: float32): Box =
    let rect: Box = (x, y, width, hh)
    x += width + 8
    rect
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
  for i, topic in topics:
    result.add SideItem(kind: skTopic, label: topic.name, count: topic.fresh, idx: i, y: y)
    y += SideRowH
  result.add SideItem(kind: skNewTopic, label: "+ Neues Thema", y: y)
  y += SideRowH
  y += 8
  result.add SideItem(kind: skHeader, label: "FACH", y: y)
  y += SideHeadH
  for i, categoryName in cats:
    if y + SideRowH > h - StatusH - ThemeRowH - 6: break
    result.add SideItem(kind: skCat, label: categoryName.category, count: categoryName.count, idx: i, y: y)
    y += SideRowH

func sideRect*(item: SideItem): Box =
  (0'f32, item.y, SidebarW, (if item.kind == skHeader: SideHeadH else: SideRowH))

func themeRect*(h: float32): Box = (0'f32, h - StatusH - ThemeRowH - 4, SidebarW, ThemeRowH)
  ## The row at the bottom of the sidebar that switches auto / light / dark.

func sideDelRect*(item: SideItem): Box = (SidebarW - 30, item.y + 2, 22, SideRowH - 4)

# ---- cards and details ------------------------------------------------------------------------------------------

func cardButtons*(card: Box): tuple[open, folder, details: Box] =
  let y = card.y + CardH - 30
  (open: (card.x + 68, y, 104'f32, 24'f32), folder: (card.x + 68 + 112, y, 76'f32, 24'f32),
   details: (card.x + 68 + 196, y, 84'f32, 24'f32))

func detailsPanel*(w, h: float32): Box = (w - DetailsW, ToolbarH, DetailsW, h - ToolbarH - StatusH)

func detailsButtons*(panel: Box): tuple[open, folder, source, close: Box] =
  (open: (panel.x + Pad, panel.y + Pad, 104'f32, 28'f32), folder: (panel.x + Pad + 112, panel.y + Pad, 76'f32, 28'f32),
   source: (panel.x + Pad + 196, panel.y + Pad, 76'f32, 28'f32), close: (panel.x + panel.w - Pad - 28, panel.y + Pad, 28'f32, 28'f32))

func detailsBody*(panel: Box): Box = (panel.x + Pad, panel.y + 2 * Pad + 28, panel.w - 2 * Pad, panel.h - 3 * Pad - 28)

func maxDetailScroll*(state: DeskState, w, h: float32): float32 =
  max(0'f32, state.detailContentH - detailsBody(detailsPanel(w, h)).h)

# ---- hit testing ------------------------------------------------------------------------------------------------

func hitTest*(state: DeskState, px, py, w, h: float32, side: seq[SideItem]): Hit =
  template got(k: HitKind, i = 0) = return Hit(kind: k, idx: i)
  if state.helpOpen: got hkOverlay
  if state.detailOpen:
    let panel = detailsPanel(w, h)
    if panel.inside(px, py):
      let buttons = detailsButtons(panel)
      if buttons.close.inside(px, py): got hkDetailClose
      if buttons.open.inside(px, py): got hkDetailOpen
      if buttons.folder.inside(px, py): got hkDetailFolder
      if buttons.source.inside(px, py): got hkDetailSource
      got hkDetailBody
  if py < ToolbarH and px >= SidebarW:
    let toolbar = toolbarRects(w)
    if state.search.len > 0 and toolbar.clear.inside(px, py): got hkSearchClear
    if toolbar.search.inside(px, py): got hkSearch
    if toolbar.pdf.inside(px, py): got hkChipPdf
    if toolbar.score.inside(px, py): got hkChipScore
    if toolbar.fresh.inside(px, py): got hkChipNew
    if toolbar.newest.inside(px, py): got hkSortNewest
    if toolbar.best.inside(px, py): got hkSortBest
    if toolbar.watch.inside(px, py): got hkWatch
    if toolbar.feeds.inside(px, py): got hkFeeds
    if toolbar.help.inside(px, py): got hkHelp
    return
  if px < SidebarW:
    if themeRect(h).inside(px, py): got hkTheme
    for item in side:
      if item.kind == skHeader or not item.sideRect.inside(px, py): continue
      case item.kind
      of skAll: got hkSideAll
      of skWatched: got hkSideWatched
      of skTopic:
        if item.sideDelRect.inside(px, py): got hkSideTopicDel, item.idx
        got hkSideTopic, item.idx
      of skNewTopic: got hkSideNewTopic
      of skCat: got hkSideCat, item.idx
      else: discard
    return
  let area = listArea(w, h)
  if not area.inside(px, py): return
  if not state.detailOpen and state.thumbRect(w, h).h > 0 and trackRect(w, h).inside(px, py): got hkScrollbar
  let (first, last) = state.visibleRange(w, h)
  for row in first ..< last:
    let card = state.cardRect(row, w, h)
    if card.inside(px, py) and py < area.y + area.h:
      let buttons = cardButtons(card)
      if buttons.open.inside(px, py): got hkCardOpen, row
      if buttons.folder.inside(px, py): got hkCardFolder, row
      if buttons.details.inside(px, py): got hkCardDetails, row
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

func insertText*(state: var DeskState, text: string) =
  state.search.insert(text, state.caret)
  state.caret += text.len

func backspace*(state: var DeskState): bool =
  ## true if the text changed.
  if state.caret == 0: return false
  let panel = prevBoundary(state.search, state.caret)
  state.search.delete(panel ..< state.caret)
  state.caret = panel
  true

func deleteForward*(state: var DeskState): bool =
  if state.caret >= state.search.len: return false
  state.search.delete(state.caret ..< nextBoundary(state.search, state.caret))
  true

func caretLeft*(state: var DeskState) = state.caret = prevBoundary(state.search, state.caret)
func caretRight*(state: var DeskState) = state.caret = nextBoundary(state.search, state.caret)

func clearSearch*(state: var DeskState): bool =
  result = state.search.len > 0
  state.search = ""
  state.caret = 0

# ---- sorting out which window of cards to hold -------------------------------------------------------------------

func wanted*(state: DeskState, w, h: float32): tuple[first, last: int] =
  ## The cards that must be loaded: visible ones plus the selected one.
  result = state.visibleRange(w, h)
  if state.selected >= 0 and state.total > 0:
    result.first = min(result.first, state.selected)
    result.last = max(result.last, state.selected + 1)

func loadBase*(state: DeskState, w, h: float32): int =
  let (first, last) = state.visibleRange(w, h)
  windowStart(first, last - first, WindowSize, state.total)
