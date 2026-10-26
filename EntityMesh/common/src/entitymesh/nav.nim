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

proc len*(stack: NavStack): int = stack.items.len
proc top*(stack: NavStack): NavState = stack.items[^1]

proc push*(stack: var NavStack, state: NavState) =
  ## The same entity twice in a row is not recorded again; the oldest entry falls off after MaxHistory.
  if stack.items.len > 0 and stack.items[^1].id == state.id: return
  stack.items.add state
  if stack.items.len > MaxHistory: stack.items.delete(0)

proc pop*(stack: var NavStack): (bool, NavState) =
  if stack.items.len == 0: return (false, NavState())
  result = (true, stack.items.pop())

proc truncate*(stack: var NavStack, n: int) =
  ## Keeps the first n entries.
  if n < stack.items.len: stack.items.setLen(max(n, 0))

proc crumbs*(stack: NavStack): seq[(int64, int)] =
  ## (entity id, position in the stack) of every entry that had something selected, oldest first.
  for i, state in stack.items:
    if state.id >= 0: result.add (state.id, i)

proc clear*(stack: var NavStack) = stack.items.setLen(0)
