## The entity list of the default view without any drawing: search key, filtered and ranked rows, keyboard stepping.
## Kept apart from app.nim so that it can be tested.

import std/[strutils, unicode]
import ./model

type
  ListRows* = object
    rows*: seq[int32]          ## node indexes in list order
    maxMentions*: int32        ## the most mentions among the shown nodes (bar scale)
    hidden*: bool              ## nothing found, but a match is kept out by a filter

proc foldName*(s: string): string =
  ## Search key: lower case, umlauts and accents without their marks ("Müller" is found by "muller" and "mueller").
  result = unicode.toLower(s)
  for (a, b) in [("ä", "a"), ("ö", "o"), ("ü", "u"), ("ß", "ss"), ("é", "e"), ("è", "e"), ("á", "a"), ("ó", "o"), ("ç", "c")]:
    result = result.replace(a, b)
  result = result.replace("ae", "a").replace("oe", "o").replace("ue", "u")

proc buildRows*(info: openArray[NodeInfo], nameLow: openArray[string], shown: openArray[bool], q: string): ListRows =
  ## `q` is already folded. Without a query every shown node, in the order of `info`; with one, the names that start
  ## with it first, then the ones that contain it.
  result.maxMentions = 1
  let n = min(info.len, min(shown.len, nameLow.len))
  for i in 0 ..< n:
    if shown[i]: result.maxMentions = max(result.maxMentions, info[i].mentions)
  if q.len == 0:
    for i in 0 ..< n:
      if shown[i]: result.rows.add int32(i)
    return
  for i in 0 ..< n:
    if shown[i] and nameLow[i].startsWith(q): result.rows.add int32(i)
  for i in 0 ..< n:
    if shown[i] and not nameLow[i].startsWith(q) and nameLow[i].contains(q): result.rows.add int32(i)
  if result.rows.len == 0:
    for i in 0 ..< n:
      if not shown[i] and nameLow[i].contains(q):
        result.hidden = true
        break

proc stepRow*(rows: openArray[int32], selected, step: int): int =
  ## The node reached from `selected` by `step` rows (clamped to the list); without a selection in the list the first
  ## row for a step down, the last for a step up. -1 for an empty list.
  if rows.len == 0: return -1
  var cur = -1
  for k in 0 ..< rows.len:
    if int(rows[k]) == selected: cur = k; break
  let k = if cur < 0: (if step > 0: 0 else: rows.high) else: max(0, min(rows.high, cur + step))
  int(rows[k])
