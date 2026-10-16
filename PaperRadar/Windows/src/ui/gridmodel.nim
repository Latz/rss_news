## The paper grid's view model: geometry in DIPs, virtualized rows, vim-style keys and the cell formatting.
## Pure (no Win32, no Direct2D), so it is unit-tested; `grid_renderer.nim` only paints what this describes.
import std/strutils
import ../dates
import ../types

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
    gaClose            ## q

  Span* = tuple[l, r: float32]

  Columns* = object
    score*, date*, category*, id*, title*, authors*, pdf*: Span

func newGridState*(total = 0): PaperGridState =
  PaperGridState(totalItems: total, selectedRow: if total > 0: 0 else: -1)

func visibleRows*(heightDip: float32): int =
  ## Rows between the header and the status bar (a partly visible row does not count).
  max(1, int((heightDip - HeaderH - StatusH) / RowH))

func maxOffset*(s: PaperGridState, heightDip: float32): int =
  max(0, s.totalItems - visibleRows(heightDip))

func ensureVisible*(s: var PaperGridState, heightDip: float32) =
  let vis = visibleRows(heightDip)
  if s.selectedRow >= 0:
    if s.selectedRow < s.scrollOffset: s.scrollOffset = s.selectedRow
    elif s.selectedRow >= s.scrollOffset + vis: s.scrollOffset = s.selectedRow - vis + 1
  s.scrollOffset = clamp(s.scrollOffset, 0, s.maxOffset(heightDip))

func selectRow*(s: var PaperGridState, row: int, heightDip: float32) =
  s.selectedRow = if s.totalItems == 0: -1 else: clamp(row, 0, s.totalItems - 1)
  s.ensureVisible(heightDip)

func moveBy*(s: var PaperGridState, delta: int, heightDip: float32) =
  s.selectRow((if s.selectedRow < 0: 0 else: s.selectedRow + delta), heightDip)

func scrollBy*(s: var PaperGridState, rows: int, heightDip: float32) =
  ## Wheel: moves the window over the rows; the selection stays where it is.
  s.scrollOffset = clamp(s.scrollOffset + rows, 0, s.maxOffset(heightDip))

func rowAt*(s: PaperGridState, y: float32, heightDip: float32): int =
  ## Index of the paper row under `y`, -1 over the header, the status bar or empty space.
  if y < HeaderH or y >= HeaderH + visibleRows(heightDip).float32 * RowH: return -1
  let r = s.scrollOffset + int((y - HeaderH) / RowH)
  if r < s.totalItems: r else: -1

const MaxQueryBytes = 100

func inspectorHeight*(heightDip: float32): float32 =
  ## Height of the slide-up inspector: a bit over a third of the window, within 180 .. 340 DIPs.
  clamp(heightDip * 0.38'f32, 180, 340)

func gridHeight*(s: PaperGridState, heightDip: float32): float32 =
  ## The height the grid rows may use: the window minus the inspector while it is open.
  if s.inspectorOpen: max(HeaderH + StatusH + RowH, heightDip - inspectorHeight(heightDip)) else: heightDip

func typeText*(s: var PaperGridState, text: string): GridAction =
  ## Search box: appends typed text (a UTF-8 string, so umlauts and Greek letters work).
  if s.searchQuery.len + text.len > MaxQueryBytes: return gaNone
  s.searchQuery.add text
  gaQueryChanged

func backspace(s: var PaperGridState): GridAction =
  if s.searchQuery.len == 0: return gaNone
  var n = s.searchQuery.len - 1
  while n > 0 and (s.searchQuery[n].ord and 0xC0) == 0x80: dec n     # back over UTF-8 continuation bytes
  s.searchQuery.setLen(n)
  gaQueryChanged

func onChar*(s: var PaperGridState, c: char, heightDip: float32): GridAction =
  let page = visibleRows(heightDip)
  if s.helpOpen:                         # the help consumes the key that closes it
    s.helpOpen = false
    return gaRedraw
  if s.searching:
    return case c
      of '\b': s.backspace()
      of ' ' .. '~': s.typeText($c)
      else: gaNone                       # Enter and Esc arrive through onKey
  case c
  of 'j': s.moveBy(1, heightDip); gaRedraw
  of 'k': s.moveBy(-1, heightDip); gaRedraw
  of 'g': s.selectRow(0, heightDip); gaRedraw
  of 'G': s.selectRow(s.totalItems - 1, heightDip); gaRedraw
  of '\x04': s.moveBy(page div 2, heightDip); gaRedraw     # Ctrl+D
  of '\x15': s.moveBy(-(page div 2), heightDip); gaRedraw  # Ctrl+U
  of 'a':
    if s.selectedRow < 0: gaNone
    elif not s.inspectorOpen:             # first press opens the drawer on the gist, the next ones toggle
      s.inspectorOpen = true
      s.abstractFull = false
      s.ensureVisible(heightDip - inspectorHeight(heightDip))
      gaToggleAbstract
    else:
      s.abstractFull = not s.abstractFull
      gaToggleAbstract
  of 'v': gaReveal
  of 'c': gaCycleCategory
  of 'w': gaCycleTopic
  of 's': gaSaveTopic
  of 'x': gaRemoveTopic
  of 'm': gaMarkSeen
  of '/':
    s.searching = true
    gaRedraw
  of 'q': gaClose
  of '?':
    s.helpOpen = true
    gaRedraw
  else: gaNone

func onKey*(s: var PaperGridState, vk: int, heightDip: float32): GridAction =
  let page = visibleRows(heightDip)
  if s.helpOpen:                         # the help consumes the key that closes it
    s.helpOpen = false
    return gaRedraw
  case vk
  of VkDown: s.moveBy(1, heightDip); gaRedraw
  of VkUp: s.moveBy(-1, heightDip); gaRedraw
  of VkNext: s.moveBy(page, heightDip); gaRedraw
  of VkPrior: s.moveBy(-page, heightDip); gaRedraw
  of VkHome: s.selectRow(0, heightDip); gaRedraw
  of VkEnd: s.selectRow(s.totalItems - 1, heightDip); gaRedraw
  of VkReturn:
    if s.searching:                      # keeps the filter, leaves the box
      s.searching = false
      gaRedraw
    else: gaOpenPdf
  of VkEscape:
    # clears one thing at a time: typing, the inspector, then the filters
    if s.searching:
      s.searching = false
      s.searchQuery = ""
      gaQueryChanged
    elif s.inspectorOpen:
      s.inspectorOpen = false
      gaRedraw
    elif s.searchQuery.len > 0 or s.activeFilterCategory.len > 0 or s.activeTopic.len > 0:
      s.searchQuery = ""
      s.activeFilterCategory = ""
      s.activeTopic = ""
      gaQueryChanged
    else: gaNone
  else: gaNone

func windowCovers*(base, len, total, first, last, margin: int): bool =
  ## Does the loaded window [base, base+len) of `total` rows hold the rows [first, last) with `margin` rows to
  ## spare on each side? (A side that touches the start or end of the list needs no spare rows.)
  let left = base == 0 or first - margin >= base
  let right = base + len >= total or last + margin <= base + len
  left and right

func windowStart*(first, visible, size, total: int): int =
  ## Where a window of `size` rows starts so that the visible rows [first, first+visible) sit in its middle.
  clamp(first - (size - visible) div 2, 0, max(0, total - size))

func columns*(widthDip: float32): Columns =
  ## Fixed-width columns around a flexible title; the authors column gives way on narrow windows.
  let authorsW = clamp(widthDip * 0.16'f32, 120, 260)
  var x = Pad
  template take(w: float32): Span =
    let sp: Span = (x, x + w)
    x += w
    sp
  result.score = take(52)
  result.date = take(80)
  result.category = take(70)
  result.id = take(128)
  let tail = authorsW + 40 + Pad
  result.title = (x, max(x + 80, widthDip - tail))
  x = result.title.r
  result.authors = take(authorsW)
  result.pdf = take(40)

func formatDate*(unix: int64): string =
  ## "2026-10-14" (UTC); "" for an unknown date.
  if unix <= 0: return ""
  let d = civilFromUnix(unix)
  $d.year & "-" & intToStr(d.month, 2) & "-" & intToStr(d.day, 2)

func idLabel*(p: PaperItem): string =
  if p.arxivId.len > 0: "arXiv:" & p.arxivId
  elif p.doi.len > 0: p.doi
  else: ""

func surname(name: string): string =
  var n = name.strip
  let paren = n.find('(')                      # "Jane Smith (MIT)": the affiliation is not part of the name
  if paren > 0: n = n[0 ..< paren].strip
  let comma = n.find(',')
  if comma > 0: return n[0 ..< comma]          # "Smith, Jane"
  let sp = n.rfind(' ')
  if sp >= 0: n[sp + 1 .. ^1] else: n

func shortAuthors*(authors: seq[string]): string =
  ## "Smith", "Smith, Lee", "Smith, Lee +3": surnames of the first two authors and the number left out.
  if authors.len == 0: return ""
  result = surname(authors[0])
  if authors.len >= 2: result.add ", " & surname(authors[1])
  if authors.len > 2: result.add " +" & $(authors.len - 2)

func pdfLabel*(p: PaperItem): string =
  if p.isPdfDownloaded: "PDF" elif p.pdfUrl.len > 0: "pdf" else: ""

func firstCategory*(p: PaperItem): string =
  let sp = p.category.find(' ')
  if sp < 0: p.category else: p.category[0 ..< sp]
