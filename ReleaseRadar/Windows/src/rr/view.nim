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

func contains*(r: Box, x, y: float32): bool = x >= r.l and x < r.r and y >= r.t and y < r.b

func newView*(): View = View(sel: -1, hover: -1)

func selected*(v: View): int =
  ## Index into `all` of the selected release, -1 if none.
  if v.sel in 0 ..< v.shown.len: v.shown[v.sel] else: -1

func selectedId*(v: View): int64 =
  let i = v.selected
  if i >= 0: v.all[i].id else: 0

func listTop*(): float32 = HeaderH + FilterH
func listBottom*(): float32 = DrawerH - FooterH
func viewportH*(): float32 = listBottom() - listTop()

func contentH*(v: View): float32 =
  if v.shown.len == 0: 0 else: CardGap + v.shown.len.float32 * (CardH + CardGap)

func maxScroll*(v: View): float32 = max(0, v.contentH - viewportH())

func cardRect*(v: View, i: int): Box =
  let t = listTop() + CardGap + i.float32 * (CardH + CardGap) - v.scroll
  (Pad, t, DrawerW - Pad, t + CardH)

func chipRect*(t: Tag): Box =
  const w = (DrawerW - 2 * Pad - 3 * 8) / 4
  let l = Pad + ord(t).float32 * (w + 8)
  (l, HeaderH + (FilterH - ChipH) / 2, l + w, HeaderH + (FilterH - ChipH) / 2 + ChipH)

func markAllRect*(): Box = (DrawerW - Pad - 110, 16, DrawerW - Pad, 40)
func historyRect*(): Box = (DrawerW - Pad - 110 - 8 - 90, 16, DrawerW - Pad - 110 - 8, 40)
func backRect*(): Box = (Pad, 16, Pad + 70, 40)

func detailButtons*(): array[3, Box] =
  ## Open / Diff / Mark seen, laid out along the bottom of the detail view.
  const w = (DrawerW - 2 * Pad - 2 * 8) / 3
  let t = listBottom() - ButtonH - 6
  for i in 0 .. 2:
    let l = Pad + i.float32 * (w + 8)
    result[i] = (l, t, l + w, t + ButtonH)

func detailViewport*(): Box = (Pad, listTop(), DrawerW - Pad, listBottom() - ButtonH - 14)

func ensureVisible*(v: var View) =
  ## Scrolls the list so the selected card is fully inside the viewport.
  if v.sel < 0: return
  let top = CardGap + v.sel.float32 * (CardH + CardGap)
  if top - CardGap < v.scroll: v.scroll = top - CardGap
  elif top + CardH + CardGap > v.scroll + viewportH(): v.scroll = top + CardH + CardGap - viewportH()
  v.scroll = clamp(v.scroll, 0, v.maxScroll)

func refilter*(v: var View) =
  ## Recomputes `shown` after the data or the filter changed; keeps the selection on the same release when possible.
  let keep = v.selectedId
  v.shown.setLen(0)
  for i, r in v.all:
    if (v.filter.card == 0 or (v.filter * r.tags).card > 0): v.shown.add i
  v.sel = -1
  if keep != 0:
    for k, i in v.shown:
      if v.all[i].id == keep: v.sel = k
  if v.sel < 0 and v.shown.len > 0: v.sel = 0
  if v.shown.len == 0: v.mode = vmList
  v.scroll = clamp(v.scroll, 0, v.maxScroll)
  v.ensureVisible()

func setReleases*(v: var View, rels: seq[Release]) =
  v.all = rels
  v.refilter()

func toggleFilter*(v: var View, t: Tag) =
  if t in v.filter: v.filter.excl t else: v.filter.incl t
  v.refilter()

func countWith*(v: View, t: Tag): int =
  for r in v.all:
    if t in r.tags: inc result

func move*(v: var View, delta: int) =
  if v.shown.len == 0: return
  v.sel = clamp((if v.sel < 0: 0 else: v.sel + delta), 0, v.shown.high)
  v.detailScroll = 0
  v.ensureVisible()

func removeSelected*(v: var View) =
  ## After the selected release was marked seen: it leaves the list (unless history is shown).
  let i = v.selected
  if i < 0: return
  if v.showHistory:
    v.all[i].seen = true
  else:
    let k = v.sel
    v.all.delete(i)
    v.shown.setLen(0)               # indices into `all` are stale now
    v.sel = -1
    v.refilter()
    v.sel = if v.shown.len == 0: -1 else: min(k, v.shown.high)
    if v.shown.len == 0: v.mode = vmList
    v.ensureVisible()

func scrollBy*(v: var View, dy: float32) =
  if v.mode == vmList:
    v.scroll = clamp(v.scroll + dy, 0, v.maxScroll)
  else:
    v.detailScroll = max(0, v.detailScroll + dy)     # upper bound is known only to the painter (text height)

func hit*(v: View, x, y: float32): Hit =
  if v.mode == vmDetail:
    if backRect().contains(x, y): return Hit(kind: hkBack)
    let b = detailButtons()
    for i, k in [hkOpen, hkDiff, hkSeen]:
      if b[i].contains(x, y): return Hit(kind: k)
    return
  if markAllRect().contains(x, y): return Hit(kind: hkMarkAll)
  if historyRect().contains(x, y): return Hit(kind: hkHistory)
  for t in Tag:
    if chipRect(t).contains(x, y): return Hit(kind: hkChip, index: ord(t))
  if y >= listTop() and y < listBottom():
    for k in 0 ..< v.shown.len:
      if v.cardRect(k).contains(x, y): return Hit(kind: hkCard, index: k)

func click*(v: var View, h: Hit): Action =
  ## A mouse click on `h`. A click on a card selects it and opens the detail view.
  case h.kind
  of hkNone: Action()
  of hkCard:
    v.sel = h.index
    v.mode = vmDetail
    v.detailScroll = 0
    Action(kind: akRedraw)
  of hkChip:
    v.toggleFilter(Tag(h.index))
    Action(kind: akRedraw)
  of hkMarkAll: Action(kind: akMarkAll)
  of hkHistory: Action(kind: akToggleHistory)
  of hkBack:
    v.mode = vmList
    Action(kind: akRedraw)
  of hkOpen: Action(kind: akOpen, id: v.selectedId)
  of hkDiff: Action(kind: akDiff, id: v.selectedId)
  of hkSeen: Action(kind: akMarkSeen, id: v.selectedId)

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

func key*(v: var View, vk: int): Action =
  ## Keyboard: arrows/PgUp/PgDn/Home/End move, Enter opens the release page, D the diff, Space/Delete marks seen,
  ## A marks all seen, H toggles the history, 1-4 toggle the SECURITY/BREAKING/FEATURE/BUGFIX filters,
  ## Right/Tab shows the detail view, Left/Backspace goes back, Esc goes back or closes.
  let redraw = Action(kind: akRedraw)
  case vk
  of VkEscape:
    if v.mode == vmDetail:
      v.mode = vmList
      return redraw
    return Action(kind: akClose)
  of VkUp: v.move(-1); return redraw
  of VkDown: v.move(1); return redraw
  of VkPrior: v.move(-4); return redraw
  of VkNext: v.move(4); return redraw
  of VkHome: v.sel = -1; v.move(0); return redraw
  of VkEnd: v.move(v.shown.len); return redraw
  of VkRight, VkTab:
    if v.selected >= 0:
      v.mode = vmDetail
      v.detailScroll = 0
      return redraw
  of VkLeft, VkBack:
    if v.mode == vmDetail:
      v.mode = vmList
      return redraw
  of VkReturn:
    if v.selected >= 0: return Action(kind: akOpen, id: v.selectedId)
  of VkSpace, VkDelete:
    if v.selected >= 0: return Action(kind: akMarkSeen, id: v.selectedId)
  of ord('D'):
    if v.selected >= 0: return Action(kind: akDiff, id: v.selectedId)
  of ord('A'): return Action(kind: akMarkAll)
  of ord('H'): return Action(kind: akToggleHistory)
  of ord('1') .. ord('4'):
    v.toggleFilter(Tag(vk - ord('1')))
    return redraw
  else: discard

func preview*(body: string, maxChars: int): string =
  ## One-line teaser of a changelog: whitespace flattened, cut at a word boundary with an ellipsis.
  var flat = newStringOfCap(min(body.len, maxChars + 16))
  var space = false
  for c in body:
    if c in {' ', '\n', '\r', '\t'}:
      space = flat.len > 0
    else:
      if space:
        flat.add ' '
        space = false
      flat.add c
    if flat.len > maxChars + 12: break
  if flat.len <= maxChars: return flat
  var cut = maxChars
  while cut > maxChars div 2 and flat[cut] != ' ': dec cut
  # never cut inside a UTF-8 sequence
  while cut > 0 and (flat[cut].ord and 0xC0) == 0x80: dec cut
  flat[0 ..< cut] & "…"

func ageText*(published, now: int64): string =
  let d = max(0'i64, now - published)
  if d < 60: "now"
  elif d < 3600: $(d div 60) & " min ago"
  elif d < 86400: $(d div 3600) & " h ago"
  elif d < 86400 * 30: $(d div 86400) & " d ago"
  elif d < 86400 * 365: $(d div (86400 * 30)) & " mo ago"
  else: $(d div (86400 * 365)) & " y ago"
