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

func ensureVisible(state: var FeedsState, heightDip: float32) =
  let vis = visibleRows(heightDip)
  if state.selected < state.scroll: state.scroll = state.selected
  elif state.selected >= state.scroll + vis: state.scroll = state.selected - vis + 1
  state.scroll = clamp(state.scroll, 0, max(0, state.rows.len - vis))

func select*(state: var FeedsState, row: int, heightDip: float32) =
  if state.rows.len == 0:
    state.selected = -1
    return
  state.selected = clamp(row, 0, state.rows.high)
  state.ensureVisible(heightDip)

func rowAt*(state: FeedsState, y, heightDip: float32): int =
  ## Index of the feed drawn at `y`, -1 if none.
  if y < HeaderH or y >= heightDip - StatusH: return -1
  let i = state.scroll + int((y - HeaderH) / RowH)
  if i < state.rows.len: i else: -1

func addable*(state: FeedsState, url: string): bool =
  ## Form and duplicate check without the network: a valid http(s) address that is not in the list yet.
  let before = cleanFeedRows(state.rows).len
  var candidate = state.rows
  candidate.add FeedRow(url: url, enabled: true)
  cleanFeedRows(candidate).len > before

func addFeedRow*(state: var FeedsState, url, title: string, heightDip: float32) =
  ## Adds a checked feed at the end (named after its own title when it has one) and selects it.
  var candidate = state.rows
  candidate.add FeedRow(url: url, name: title.splitWhitespace.join(" "), enabled: true)
  state.rows = cleanFeedRows(candidate)
  state.adding = false
  state.input = ""
  state.select(state.rows.high, heightDip)

func toggle*(state: var FeedsState) =
  if state.selected in 0 .. state.rows.high: state.rows[state.selected].enabled = not state.rows[state.selected].enabled

func typeText*(state: var FeedsState, text: string) = state.input.add text

func toggled(state: var FeedsState): FeedsAction =
  if state.selected < 0: return faNone
  state.toggle()
  state.status = (if state.rows[state.selected].enabled: "switched on: " else: "switched off: ") & state.rows[state.selected].name
  faChanged

func onChar*(state: var FeedsState, character: char, nowMs: int64, heightDip: float32): FeedsAction =
  if state.adding:
    case character
    of '\b':
      if state.input.len > 0: state.input.setLen(state.input.len - 1)
      return faRedraw
    of ' ' .. '~':
      state.input.add character
      return faRedraw
    else: return faNone                  # Enter and Esc arrive through onKey
  case character
  of 'j': state.select(state.selected + 1, heightDip); faRedraw
  of 'k': state.select(state.selected - 1, heightDip); faRedraw
  of 'g': state.select(0, heightDip); faRedraw
  of 'G': state.select(state.rows.high, heightDip); faRedraw
  of ' ': state.toggled()
  of 'a':
    state.adding = true
    state.input = ""
    state.status = ""
    faRedraw
  of 'd':
    if state.selected < 0: return faNone
    let row = state.rows[state.selected]
    if state.pendingDelete == row.url and nowMs - state.pendingAt < ConfirmMs:
      state.rows.delete(state.selected)
      state.pendingDelete = ""
      state.select(min(state.selected, state.rows.high), heightDip)
      state.status = "deleted: " & row.name & " (its papers stay)"
      faChanged
    else:
      state.pendingDelete = row.url
      state.pendingAt = nowMs
      state.status = "press d again within 5 s to delete '" & row.name & "'"
      faRedraw
  of 'q': faClose
  else: faNone

func onKey*(state: var FeedsState, virtualKey: int, heightDip: float32): FeedsAction =
  let page = visibleRows(heightDip)
  if state.adding:
    case virtualKey
    of VkEscape:
      state.adding = false
      state.input = ""
      return faRedraw
    of VkReturn:
      if state.input.strip.len == 0:
        state.adding = false
        return faRedraw
      return faAdd
    else: return faNone
  case virtualKey
  of VkDown: state.select(state.selected + 1, heightDip); faRedraw
  of VkUp: state.select(state.selected - 1, heightDip); faRedraw
  of VkNext: state.select(state.selected + page, heightDip); faRedraw
  of VkPrior: state.select(state.selected - page, heightDip); faRedraw
  of VkHome: state.select(0, heightDip); faRedraw
  of VkEnd: state.select(state.rows.high, heightDip); faRedraw
  of VkReturn: state.toggled()
  of VkEscape: faClose
  else: faNone
