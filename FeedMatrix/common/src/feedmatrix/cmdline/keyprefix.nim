## Vim-style key prefixes: counts (`5j`) and the two-key `gg`.
##
## Input:  the typed characters one by one, and what was pending before (Pending, changed in place).
## Output: an Action: the key to act on with its count, or '\0' while more keys are awaited.

type
  Pending* = object      ## what was typed before the key that acts
    count*: int          ## numeric prefix, 0 = none
    gTyped*: bool             ## a first `g` is waiting for the second
  Action* = object
    key*: char           ## '\0' = nothing to do yet; 'g' = `gg`
    count*: int          ## the typed count, 0 = none

proc press*(pending: var Pending, typed: char): Action =
  ## Feeds one typed character; returns the key to act on once it is complete.
  ## Input:  pending: what was typed before; typed: the new character
  ## Output: the key to act on and its count, key '\0' = wait for more; `pending` updated
  if typed in {'1' .. '9'} or (typed == '0' and pending.count > 0):
    pending.count = min(pending.count * 10 + (ord(typed) - ord('0')), 1_000_000)
    return
  let typedCount = pending.count
  pending.count = 0
  if typed == 'g':
    if pending.gTyped:
      pending.gTyped = false
      return Action(key: 'g', count: typedCount)
    pending.gTyped = true
    pending.count = typedCount          # `5gg` keeps its count over the first g
    return
  pending.gTyped = false
  Action(key: typed, count: typedCount)
