## Browser-like history of what was selected and how the view looked then. Pure logic, no UI: the window pushes the
## state it is leaving when the user selects something else and pops it for "back".

const MaxHistory* = 30

type
  NavState* = object
    id*: int64                       ## the selected entity, -1 = overview (nothing selected)
    zoom*, panX*, panY*: float32     ## the view (target values while it is still gliding)
    autoFit*, follow*: bool          ## fit-all mode / "keep the selection's neighbourhood in frame"

  NavStack* = object
    items: seq[NavState]

proc len*(s: NavStack): int = s.items.len
proc top*(s: NavStack): NavState = s.items[^1]

proc push*(s: var NavStack, e: NavState) =
  ## The same entity twice in a row is not recorded again; the oldest entry falls off after MaxHistory.
  if s.items.len > 0 and s.items[^1].id == e.id: return
  s.items.add e
  if s.items.len > MaxHistory: s.items.delete(0)

proc pop*(s: var NavStack): (bool, NavState) =
  if s.items.len == 0: return (false, NavState())
  result = (true, s.items.pop())

proc truncate*(s: var NavStack, n: int) =
  ## Keeps the first n entries.
  if n < s.items.len: s.items.setLen(max(n, 0))

proc crumbs*(s: NavStack): seq[(int64, int)] =
  ## (entity id, position in the stack) of every entry that had something selected, oldest first.
  for i, e in s.items:
    if e.id >= 0: result.add (e.id, i)

proc clear*(s: var NavStack) = s.items.setLen(0)
