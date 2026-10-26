## The paper grid's view model: geometry in DIPs, virtualized rows, vim-style keys and the cell formatting.
## Pure (no Win32, no Direct2D), so it is unit-tested; `grid_renderer.nim` only paints what this describes.
import cells, windowing, types
export cells, windowing

const
  RowH* = 20'f32
  HeaderH* = 24'f32
  StatusH* = 22'f32
  Pad* = 8'f32
  WheelRows* = 3

  VkReturn* = 0x0D
  VkEscape* = 0x1B
  VkPrior* = 0x21      ## Page Up
  VkNext* = 0x22       ## Page Down
  VkEnd* = 0x23
  VkHome* = 0x24
  VkUp* = 0x26
  VkDown* = 0x28

type
  GridAction* = enum
    gaNone, gaRedraw
    gaOpenPdf          ## Enter: the cached PDF in the default viewer
    gaReveal           ## v: the vault folder of the selected paper in Explorer
    gaToggleAbstract   ## a: inspector shows the gist or the full abstract
    gaQueryChanged     ## the search text changed: reload the rows
    gaCycleCategory    ## c: next category filter
    gaCycleTopic       ## w: next watched-topic filter
    gaSaveTopic        ## s: save the search as a watched topic (or add it as a term to the active topic)
    gaRemoveTopic      ## x: stop watching the active topic (the program asks for a second press)
    gaMarkSeen         ## m: everything in the view counts as looked at
    gaFeeds            ## f: the feed list dialog
    gaTheme            ## t: light / dark / auto
    gaClose            ## q

  Span* = tuple[l, r: float32]

  Columns* = object
    score*, date*, category*, id*, title*, authors*, pdf*: Span

func newGridState*(total = 0): PaperGridState =
  PaperGridState(totalItems: total, selectedRow: if total > 0: 0 else: -1)

func visibleRows*(heightDip: float32): int =
  ## Rows between the header and the status bar (a partly visible row does not count).
  max(1, int((heightDip - HeaderH - StatusH) / RowH))

func maxOffset*(state: PaperGridState, heightDip: float32): int =
  max(0, state.totalItems - visibleRows(heightDip))

func ensureVisible*(state: var PaperGridState, heightDip: float32) =
  let vis = visibleRows(heightDip)
  if state.selectedRow >= 0:
    if state.selectedRow < state.scrollOffset: state.scrollOffset = state.selectedRow
    elif state.selectedRow >= state.scrollOffset + vis: state.scrollOffset = state.selectedRow - vis + 1
  state.scrollOffset = clamp(state.scrollOffset, 0, state.maxOffset(heightDip))

func selectRow*(state: var PaperGridState, row: int, heightDip: float32) =
  state.selectedRow = if state.totalItems == 0: -1 else: clamp(row, 0, state.totalItems - 1)
  state.ensureVisible(heightDip)

func moveBy*(state: var PaperGridState, delta: int, heightDip: float32) =
  state.selectRow((if state.selectedRow < 0: 0 else: state.selectedRow + delta), heightDip)

func scrollBy*(state: var PaperGridState, rows: int, heightDip: float32) =
  ## Wheel: moves the window over the rows; the selection stays where it is.
  state.scrollOffset = clamp(state.scrollOffset + rows, 0, state.maxOffset(heightDip))

func rowAt*(state: PaperGridState, y: float32, heightDip: float32): int =
  ## Index of the paper row under `y`, -1 over the header, the status bar or empty space.
  if y < HeaderH or y >= HeaderH + visibleRows(heightDip).float32 * RowH: return -1
  let row = state.scrollOffset + int((y - HeaderH) / RowH)
  if row < state.totalItems: row else: -1

const MaxQueryBytes = 100

func inspectorHeight*(heightDip: float32): float32 =
  ## Height of the slide-up inspector: a bit over a third of the window, within 180 .. 340 DIPs.
  clamp(heightDip * 0.38'f32, 180, 340)

func gridHeight*(state: PaperGridState, heightDip: float32): float32 =
  ## The height the grid rows may use: the window minus the inspector while it is open.
  if state.inspectorOpen: max(HeaderH + StatusH + RowH, heightDip - inspectorHeight(heightDip)) else: heightDip

func typeText*(state: var PaperGridState, text: string): GridAction =
  ## Search box: appends typed text (a UTF-8 string, so umlauts and Greek letters work).
  if state.searchQuery.len + text.len > MaxQueryBytes: return gaNone
  state.searchQuery.add text
  gaQueryChanged

func backspace(state: var PaperGridState): GridAction =
  if state.searchQuery.len == 0: return gaNone
  var n = state.searchQuery.len - 1
  while n > 0 and (state.searchQuery[n].ord and 0xC0) == 0x80: dec n     # back over UTF-8 continuation bytes
  state.searchQuery.setLen(n)
  gaQueryChanged

func onChar*(state: var PaperGridState, character: char, heightDip: float32): GridAction =
  let page = visibleRows(heightDip)
  if state.helpOpen:                         # the help consumes the key that closes it
    state.helpOpen = false
    return gaRedraw
  if state.searching:
    return case character
      of '\b': state.backspace()
      of '\x13':                         # Ctrl+S: keep the filter and watch it as a topic, without Enter first
        state.searching = false
        gaSaveTopic
      of ' ' .. '~': state.typeText($character)
      else: gaNone                       # Enter and Esc arrive through onKey
  case character
  of 'j': state.moveBy(1, heightDip); gaRedraw
  of 'k': state.moveBy(-1, heightDip); gaRedraw
  of 'g': state.selectRow(0, heightDip); gaRedraw
  of 'G': state.selectRow(state.totalItems - 1, heightDip); gaRedraw
  of '\x04': state.moveBy(page div 2, heightDip); gaRedraw     # Ctrl+D
  of '\x15': state.moveBy(-(page div 2), heightDip); gaRedraw  # Ctrl+U
  of 'a':
    if state.selectedRow < 0: gaNone
    elif not state.inspectorOpen:             # first press opens the drawer on the gist, the next ones toggle
      state.inspectorOpen = true
      state.abstractFull = false
      state.ensureVisible(heightDip - inspectorHeight(heightDip))
      gaToggleAbstract
    else:
      state.abstractFull = not state.abstractFull
      gaToggleAbstract
  of 'v': gaReveal
  of 'c': gaCycleCategory
  of 'w': gaCycleTopic
  of 's': gaSaveTopic
  of 'x': gaRemoveTopic
  of 'm': gaMarkSeen
  of 'f': gaFeeds
  of 't': gaTheme
  of '/':
    state.searching = true
    gaRedraw
  of 'q': gaClose
  of '?':
    state.helpOpen = true
    gaRedraw
  else: gaNone

func onKey*(state: var PaperGridState, virtualKey: int, heightDip: float32): GridAction =
  let page = visibleRows(heightDip)
  if state.helpOpen:                         # the help consumes the key that closes it
    state.helpOpen = false
    return gaRedraw
  case virtualKey
  of VkDown: state.moveBy(1, heightDip); gaRedraw
  of VkUp: state.moveBy(-1, heightDip); gaRedraw
  of VkNext: state.moveBy(page, heightDip); gaRedraw
  of VkPrior: state.moveBy(-page, heightDip); gaRedraw
  of VkHome: state.selectRow(0, heightDip); gaRedraw
  of VkEnd: state.selectRow(state.totalItems - 1, heightDip); gaRedraw
  of VkReturn:
    if state.searching:                      # keeps the filter, leaves the box
      state.searching = false
      gaRedraw
    else: gaOpenPdf
  of VkEscape:
    # clears one thing at a time: typing, the inspector, then the filters
    if state.searching:
      state.searching = false
      state.searchQuery = ""
      gaQueryChanged
    elif state.inspectorOpen:
      state.inspectorOpen = false
      gaRedraw
    elif state.searchQuery.len > 0 or state.activeFilterCategory.len > 0 or state.activeTopic.len > 0:
      state.searchQuery = ""
      state.activeFilterCategory = ""
      state.activeTopic = ""
      gaQueryChanged
    else: gaNone
  else: gaNone

func columns*(widthDip: float32): Columns =
  ## Fixed-width columns around a flexible title; the authors column gives way on narrow windows.
  let authorsW = clamp(widthDip * 0.16'f32, 120, 260)
  var x = Pad
  template take(w: float32): Span =
    let span: Span = (x, x + w)
    x += w
    span
  result.score = take(52)
  result.date = take(80)
  result.category = take(70)
  result.id = take(128)
  let tail = authorsW + 40 + Pad
  result.title = (x, max(x + 80, widthDip - tail))
  x = result.title.r
  result.authors = take(authorsW)
  result.pdf = take(40)
