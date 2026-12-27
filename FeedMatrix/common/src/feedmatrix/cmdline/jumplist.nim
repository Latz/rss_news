## The sources worked in, for Ctrl-o / Ctrl-i.
##
## Input:  the list (Jumps, changed in place) and the key of the source now worked in.
## Output: the list with that source as its newest entry, at most JumpMax long.

const JumpMax* = 50        ## sources kept for Ctrl-o / Ctrl-i

type
  Jumps* = object      ## the sources worked in, oldest first; `at`: the one Ctrl-o / Ctrl-i stands on
    list*: seq[string]
    at*: int

proc note*(jumps: var Jumps, source: string) =
  ## A source was worked in: it becomes the newest, what lay ahead (after Ctrl-o) is dropped.
  ## Input:  jumps: the list; source: the source's key, "" is ignored
  ## Output: `jumps` with the source as its newest entry, JumpMax entries at most
  if source.len == 0 or (jumps.list.len > 0 and jumps.list[jumps.at] == source): return
  if jumps.list.len > 0: jumps.list.setLen(jumps.at + 1)
  jumps.list.add source
  if jumps.list.len > JumpMax: jumps.list.delete(0)
  jumps.at = jumps.list.high
