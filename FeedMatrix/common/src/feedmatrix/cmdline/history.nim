## The entered `:` lines and searches, for the arrow keys.
##
## Input:  the history (oldest first), a line to add; or the typed draft, the current position and a direction.
## Output: the history with the line as its newest (each once, at most HistoryMax); the position of the next fitting entry.
import std/strutils

const HistoryMax* = 50     ## entered `:` lines / searches kept

proc historyAdd*(history: var seq[string], line: string) =
  ## Keeps an entered line.
  ## The newest last, each once.
  ## Input:  history: the kept lines, oldest first; line: the new one (blank ones are ignored)
  ## Output: `history` with the line at its end, HistoryMax lines at most
  if line.strip().len == 0: return
  let old = history.find(line)
  if old >= 0: history.delete(old)
  history.add line
  if history.len > HistoryMax: history.delete(0)

proc historyStep*(history: openArray[string], draft: string, at, dir: int): int =
  ## The next entry from `at` (history.len = the draft) that starts with what was typed: dir -1 older, 1 newer.
  ## Input:  history: the kept lines, oldest first; draft: what was typed; at: the entry shown now; dir: -1 or 1
  ## Output: index of the entry; `at` when there is no older one, history.len (the draft) when there is no newer one
  result = at + dir
  while result >= 0 and result < history.len:
    if history[result].startsWith(draft): return
    result += dir
  result = if dir < 0: at else: history.len
