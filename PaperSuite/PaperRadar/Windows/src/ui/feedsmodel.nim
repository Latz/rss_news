## The feed manager's view model (pure, unit-tested): the list of feeds, the selection and the keys of the manager
## window. Same keys as the main grid where they mean the same (j/k, g/G, Esc, q); the rest is `space` (on/off),
## `d d` (delete), `a` (add by address).
import std/strutils
import feedcore/feedrules

const
  RowH* = 20'f32
  HeaderH* = 24'f32
  StatusH* = 22'f32
  Pad* = 8'f32
  ConfirmMs* = 5000

  VkReturn* = 0x0D
  VkEscape* = 0x1B
  VkPrior* = 0x21
  VkNext* = 0x22
  VkEnd* = 0x23
  VkHome* = 0x24
  VkUp* = 0x26
  VkDown* = 0x28

type
  FeedsAction* = enum
    faNone, faRedraw
    faChanged     ## the list changed (on/off, delete, added): the program applies it
    faAdd         ## Enter in the address line: the window checks `state.input`, then calls `addFeedRow`
    faClose

  FeedsState* = object
    rows*: seq[FeedRow]
    selected*: int
    scroll*: int
    adding*: bool              ## typing an address
    input*: string
    pendingDelete*: string     ## address of the feed whose delete awaits the second `d`
    pendingAt*: int64          ## tick of the first `d`
    status*: string

func newFeedsState*(rows: seq[FeedRow]): FeedsState =
  FeedsState(rows: rows, selected: (if rows.len > 0: 0 else: -1))

func visibleRows*(heightDip: float32): int =
  max(1, int((heightDip - HeaderH - StatusH) / RowH))

func ensureVisible(s: var FeedsState, heightDip: float32) =
  let vis = visibleRows(heightDip)
  if s.selected < s.scroll: s.scroll = s.selected
  elif s.selected >= s.scroll + vis: s.scroll = s.selected - vis + 1
  s.scroll = clamp(s.scroll, 0, max(0, s.rows.len - vis))

func select*(s: var FeedsState, row: int, heightDip: float32) =
  if s.rows.len == 0:
    s.selected = -1
    return
  s.selected = clamp(row, 0, s.rows.high)
  s.ensureVisible(heightDip)

func rowAt*(s: FeedsState, y, heightDip: float32): int =
  ## Index of the feed drawn at `y`, -1 if none.
  if y < HeaderH or y >= heightDip - StatusH: return -1
  let i = s.scroll + int((y - HeaderH) / RowH)
  if i < s.rows.len: i else: -1

func addable*(s: FeedsState, url: string): bool =
  ## Form and duplicate check without the network: a valid http(s) address that is not in the list yet.
  let before = cleanFeedRows(s.rows).len
  var candidate = s.rows
  candidate.add FeedRow(url: url, enabled: true)
  cleanFeedRows(candidate).len > before

func addFeedRow*(s: var FeedsState, url, title: string, heightDip: float32) =
  ## Adds a checked feed at the end (named after its own title when it has one) and selects it.
  var candidate = s.rows
  candidate.add FeedRow(url: url, name: title.splitWhitespace.join(" "), enabled: true)
  s.rows = cleanFeedRows(candidate)
  s.adding = false
  s.input = ""
  s.select(s.rows.high, heightDip)

func toggle*(s: var FeedsState) =
  if s.selected in 0 .. s.rows.high: s.rows[s.selected].enabled = not s.rows[s.selected].enabled

func typeText*(s: var FeedsState, text: string) = s.input.add text

func toggled(s: var FeedsState): FeedsAction =
  if s.selected < 0: return faNone
  s.toggle()
  s.status = (if s.rows[s.selected].enabled: "switched on: " else: "switched off: ") & s.rows[s.selected].name
  faChanged

func onChar*(s: var FeedsState, c: char, nowMs: int64, heightDip: float32): FeedsAction =
  if s.adding:
    case c
    of '\b':
      if s.input.len > 0: s.input.setLen(s.input.len - 1)
      return faRedraw
    of ' ' .. '~':
      s.input.add c
      return faRedraw
    else: return faNone                  # Enter and Esc arrive through onKey
  case c
  of 'j': s.select(s.selected + 1, heightDip); faRedraw
  of 'k': s.select(s.selected - 1, heightDip); faRedraw
  of 'g': s.select(0, heightDip); faRedraw
  of 'G': s.select(s.rows.high, heightDip); faRedraw
  of ' ': s.toggled()
  of 'a':
    s.adding = true
    s.input = ""
    s.status = ""
    faRedraw
  of 'd':
    if s.selected < 0: return faNone
    let row = s.rows[s.selected]
    if s.pendingDelete == row.url and nowMs - s.pendingAt < ConfirmMs:
      s.rows.delete(s.selected)
      s.pendingDelete = ""
      s.select(min(s.selected, s.rows.high), heightDip)
      s.status = "deleted: " & row.name & " (its papers stay)"
      faChanged
    else:
      s.pendingDelete = row.url
      s.pendingAt = nowMs
      s.status = "press d again within 5 s to delete '" & row.name & "'"
      faRedraw
  of 'q': faClose
  else: faNone

func onKey*(s: var FeedsState, vk: int, heightDip: float32): FeedsAction =
  let page = visibleRows(heightDip)
  if s.adding:
    case vk
    of VkEscape:
      s.adding = false
      s.input = ""
      return faRedraw
    of VkReturn:
      if s.input.strip.len == 0:
        s.adding = false
        return faRedraw
      return faAdd
    else: return faNone
  case vk
  of VkDown: s.select(s.selected + 1, heightDip); faRedraw
  of VkUp: s.select(s.selected - 1, heightDip); faRedraw
  of VkNext: s.select(s.selected + page, heightDip); faRedraw
  of VkPrior: s.select(s.selected - page, heightDip); faRedraw
  of VkHome: s.select(0, heightDip); faRedraw
  of VkEnd: s.select(s.rows.high, heightDip); faRedraw
  of VkReturn: s.toggled()
  of VkEscape: faClose
  else: faNone
