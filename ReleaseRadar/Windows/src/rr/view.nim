## The drawer's view model: which releases are shown, selection, scrolling, geometry in DIPs, hit testing and the
## keyboard. Pure (no Win32, no Direct2D), so it is unit-tested; `drawer.nim` only paints what this describes.
import classify, store

const
  DrawerW* = 480'f32
  DrawerH* = 680'f32
  Pad* = 12'f32
  HeaderH* = 56'f32
  FilterH* = 36'f32
  FooterH* = 30'f32
  CardH* = 120'f32
  CardGap* = 8'f32
  ChipH* = 24'f32
  ButtonH* = 34'f32

type
  Mode* = enum vmList, vmDetail

  ActionKind* = enum
    akNone, akRedraw, akClose, akOpen, akDiff, akMarkSeen, akMarkAll, akToggleHistory

  Action* = object
    kind*: ActionKind
    id*: int64                    ## the release concerned (akOpen / akDiff / akMarkSeen)

  HitKind* = enum hkNone, hkCard, hkChip, hkMarkAll, hkHistory, hkOpen, hkDiff, hkSeen, hkBack

  Hit* = object
    kind*: HitKind
    index*: int                   ## hkCard: index into `shown`; hkChip: ord(Tag)

  Box* = tuple[l, t, r, b: float32]

  View* = object
    all*: seq[Release]
    shown*: seq[int]              ## indices into `all` that pass the filter
    filter*: TagSet               ## empty = every release
    showHistory*: bool            ## also list releases that were looked at
    sel*: int                     ## index into `shown`, -1 = none
    scroll*: float32              ## list scroll offset
    detailScroll*: float32
    mode*: Mode
    hover*: int                   ## card under the mouse, -1 = none

func contains*(box: Box, x, y: float32): bool = x >= box.l and x < box.r and y >= box.t and y < box.b

func newView*(): View = View(sel: -1, hover: -1)

func selected*(view: View): int =
  ## Index into `all` of the selected release, -1 if none.
  if view.sel in 0 ..< view.shown.len: view.shown[view.sel] else: -1

func selectedId*(view: View): int64 =
  let i = view.selected
  if i >= 0: view.all[i].id else: 0

func listTop*(): float32 = HeaderH + FilterH
func listBottom*(): float32 = DrawerH - FooterH
func viewportH*(): float32 = listBottom() - listTop()

func contentH*(view: View): float32 =
  if view.shown.len == 0: 0 else: CardGap + view.shown.len.float32 * (CardH + CardGap)

func maxScroll*(view: View): float32 = max(0, view.contentH - viewportH())

func cardRect*(view: View, i: int): Box =
  let top = listTop() + CardGap + i.float32 * (CardH + CardGap) - view.scroll
  (Pad, top, DrawerW - Pad, top + CardH)

func chipRect*(tag: Tag): Box =
  const w = (DrawerW - 2 * Pad - 3 * 8) / 4
  let left = Pad + ord(tag).float32 * (w + 8)
  (left, HeaderH + (FilterH - ChipH) / 2, left + w, HeaderH + (FilterH - ChipH) / 2 + ChipH)

func markAllRect*(): Box = (DrawerW - Pad - 110, 16, DrawerW - Pad, 40)
func historyRect*(): Box = (DrawerW - Pad - 110 - 8 - 90, 16, DrawerW - Pad - 110 - 8, 40)
func backRect*(): Box = (Pad, 16, Pad + 70, 40)

func detailButtons*(): array[3, Box] =
  ## Open / Diff / Mark seen, laid out along the bottom of the detail view.
  const w = (DrawerW - 2 * Pad - 2 * 8) / 3
  let buttonTop = listBottom() - ButtonH - 6
  for i in 0 .. 2:
    let left = Pad + i.float32 * (w + 8)
    result[i] = (left, buttonTop, left + w, buttonTop + ButtonH)

func detailViewport*(): Box = (Pad, listTop(), DrawerW - Pad, listBottom() - ButtonH - 14)

func ensureVisible*(view: var View) =
  ## Scrolls the list so the selected card is fully inside the viewport.
  if view.sel < 0: return
  let top = CardGap + view.sel.float32 * (CardH + CardGap)
  if top - CardGap < view.scroll: view.scroll = top - CardGap
  elif top + CardH + CardGap > view.scroll + viewportH(): view.scroll = top + CardH + CardGap - viewportH()
  view.scroll = clamp(view.scroll, 0, view.maxScroll)

func refilter*(view: var View) =
  ## Recomputes `shown` after the data or the filter changed; keeps the selection on the same release when possible.
  let keep = view.selectedId
  view.shown.setLen(0)
  for i, release in view.all:
    if (view.filter.card == 0 or (view.filter * release.tags).card > 0): view.shown.add i
  view.sel = -1
  if keep != 0:
    for k, i in view.shown:
      if view.all[i].id == keep: view.sel = k
  if view.sel < 0 and view.shown.len > 0: view.sel = 0
  if view.shown.len == 0: view.mode = vmList
  view.scroll = clamp(view.scroll, 0, view.maxScroll)
  view.ensureVisible()

func setReleases*(view: var View, rels: seq[Release]) =
  view.all = rels
  view.refilter()

func toggleFilter*(view: var View, tag: Tag) =
  if tag in view.filter: view.filter.excl tag else: view.filter.incl tag
  view.refilter()

func countWith*(view: View, tag: Tag): int =
  for release in view.all:
    if tag in release.tags: inc result

func move*(view: var View, delta: int) =
  if view.shown.len == 0: return
  view.sel = clamp((if view.sel < 0: 0 else: view.sel + delta), 0, view.shown.high)
  view.detailScroll = 0
  view.ensureVisible()

func removeSelected*(view: var View) =
  ## After the selected release was marked seen: it leaves the list (unless history is shown).
  let i = view.selected
  if i < 0: return
  if view.showHistory:
    view.all[i].seen = true
  else:
    let k = view.sel
    view.all.delete(i)
    view.shown.setLen(0)               # indices into `all` are stale now
    view.sel = -1
    view.refilter()
    view.sel = if view.shown.len == 0: -1 else: min(k, view.shown.high)
    if view.shown.len == 0: view.mode = vmList
    view.ensureVisible()

func scrollBy*(view: var View, dy: float32) =
  if view.mode == vmList:
    view.scroll = clamp(view.scroll + dy, 0, view.maxScroll)
  else:
    view.detailScroll = max(0, view.detailScroll + dy)     # upper bound is known only to the painter (text height)

func hit*(view: View, x, y: float32): Hit =
  if view.mode == vmDetail:
    if backRect().contains(x, y): return Hit(kind: hkBack)
    let buttons = detailButtons()
    for i, k in [hkOpen, hkDiff, hkSeen]:
      if buttons[i].contains(x, y): return Hit(kind: k)
    return
  if markAllRect().contains(x, y): return Hit(kind: hkMarkAll)
  if historyRect().contains(x, y): return Hit(kind: hkHistory)
  for tag in Tag:
    if chipRect(tag).contains(x, y): return Hit(kind: hkChip, index: ord(tag))
  if y >= listTop() and y < listBottom():
    for k in 0 ..< view.shown.len:
      if view.cardRect(k).contains(x, y): return Hit(kind: hkCard, index: k)

func click*(view: var View, h: Hit): Action =
  ## A mouse click on `h`. A click on a card selects it and opens the detail view.
  case h.kind
  of hkNone: Action()
  of hkCard:
    view.sel = h.index
    view.mode = vmDetail
    view.detailScroll = 0
    Action(kind: akRedraw)
  of hkChip:
    view.toggleFilter(Tag(h.index))
    Action(kind: akRedraw)
  of hkMarkAll: Action(kind: akMarkAll)
  of hkHistory: Action(kind: akToggleHistory)
  of hkBack:
    view.mode = vmList
    Action(kind: akRedraw)
  of hkOpen: Action(kind: akOpen, id: view.selectedId)
  of hkDiff: Action(kind: akDiff, id: view.selectedId)
  of hkSeen: Action(kind: akMarkSeen, id: view.selectedId)

const
  VkBack = 0x08
  VkTab = 0x09
  VkReturn = 0x0D
  VkEscape = 0x1B
  VkSpace = 0x20
  VkPrior = 0x21
  VkNext = 0x22
  VkEnd = 0x23
  VkHome = 0x24
  VkLeft = 0x25
  VkUp = 0x26
  VkRight = 0x27
  VkDown = 0x28
  VkDelete = 0x2E

func key*(view: var View, virtualKey: int): Action =
  ## Keyboard: arrows/PgUp/PgDn/Home/End move, Enter opens the release page, D the diff, Space/Delete marks seen,
  ## A marks all seen, H toggles the history, 1-4 toggle the SECURITY/BREAKING/FEATURE/BUGFIX filters,
  ## Right/Tab shows the detail view, Left/Backspace goes back, Esc goes back or closes.
  let redraw = Action(kind: akRedraw)
  case virtualKey
  of VkEscape:
    if view.mode == vmDetail:
      view.mode = vmList
      return redraw
    return Action(kind: akClose)
  of VkUp: view.move(-1); return redraw
  of VkDown: view.move(1); return redraw
  of VkPrior: view.move(-4); return redraw
  of VkNext: view.move(4); return redraw
  of VkHome: view.sel = -1; view.move(0); return redraw
  of VkEnd: view.move(view.shown.len); return redraw
  of VkRight, VkTab:
    if view.selected >= 0:
      view.mode = vmDetail
      view.detailScroll = 0
      return redraw
  of VkLeft, VkBack:
    if view.mode == vmDetail:
      view.mode = vmList
      return redraw
  of VkReturn:
    if view.selected >= 0: return Action(kind: akOpen, id: view.selectedId)
  of VkSpace, VkDelete:
    if view.selected >= 0: return Action(kind: akMarkSeen, id: view.selectedId)
  of ord('D'):
    if view.selected >= 0: return Action(kind: akDiff, id: view.selectedId)
  of ord('A'): return Action(kind: akMarkAll)
  of ord('H'): return Action(kind: akToggleHistory)
  of ord('1') .. ord('4'):
    view.toggleFilter(Tag(virtualKey - ord('1')))
    return redraw
  else: discard

func preview*(body: string, maxChars: int): string =
  ## One-line teaser of a changelog: whitespace flattened, cut at a word boundary with an ellipsis.
  var flat = newStringOfCap(min(body.len, maxChars + 16))
  var space = false
  for character in body:
    if character in {' ', '\n', '\r', '\t'}:
      space = flat.len > 0
    else:
      if space:
        flat.add ' '
        space = false
      flat.add character
    if flat.len > maxChars + 12: break
  if flat.len <= maxChars: return flat
  var cut = maxChars
  while cut > maxChars div 2 and flat[cut] != ' ': dec cut
  # never cut inside a UTF-8 sequence
  while cut > 0 and (flat[cut].ord and 0xC0) == 0x80: dec cut
  flat[0 ..< cut] & "…"

func ageText*(published, now: int64): string =
  let age = max(0'i64, now - published)
  if age < 60: "now"
  elif age < 3600: $(age div 60) & " min ago"
  elif age < 86400: $(age div 3600) & " h ago"
  elif age < 86400 * 30: $(age div 86400) & " d ago"
  elif age < 86400 * 365: $(age div (86400 * 30)) & " mo ago"
  else: $(age div (86400 * 365)) & " y ago"
