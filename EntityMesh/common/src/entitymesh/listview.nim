## The entity list of the default view without any drawing: search key, filtered and ranked rows, keyboard stepping.
## Kept apart from app.nim so that it can be tested.

import std/[algorithm, strutils, unicode]
import ./model

const RiseListed* = 1.5'f32          ## loRise lists the entities at least this much above their usual level

type
  ListOrder* = enum loRank, loRise   ## by the snapshot's ranking / by how much an entity is rising (NodeInfo.rise)

  ListRows* = object
    rows*: seq[int32]          ## node indexes in list order
    maxMentions*: int32        ## the most mentions among the shown nodes (bar scale)
    hidden*: bool              ## nothing found, but a match is kept out by a filter

proc foldName*(s: string): string =
  ## Search key: lower case, umlauts and accents without their marks ("Müller" is found by "muller" and "mueller").
  ## One pass (it runs for every entity of a snapshot): an "e" right after a, o or u is dropped, so "ue" and "ü" agree.
  result = newStringOfCap(s.len)
  template put(c: char) =
    if c == 'e' and result.len > 0 and result[^1] in {'a', 'o', 'u'}: discard
    else: result.add c
  var i = 0
  while i < s.len:
    let c = s[i]
    if ord(c) < 0x80:
      put(if c in {'A' .. 'Z'}: char(ord(c) + 32) else: c)
      inc i
      continue
    var r: Rune
    fastRuneAt(s, i, r, true)
    case int(unicode.toLower(r))
    of 0xE4: put('a')                          # ä
    of 0xF6: put('o')                          # ö
    of 0xFC: put('u')                          # ü
    of 0xDF: put('s'); put('s')                # ß
    of 0xE9, 0xE8: put('e')                    # é è
    of 0xE1: put('a')                          # á
    of 0xF3: put('o')                          # ó
    of 0xE7: put('c')                          # ç
    else: result.add unicode.toLower(r).toUTF8

proc buildRows*(info: openArray[NodeInfo], nameLow: openArray[string], shown: openArray[bool], q: string,
                order = loRank): ListRows =
  ## `q` is already folded. Without a query every shown node, in the order of `info` (loRise: only the ones rising by
  ## RiseListed or more, the steepest first); with one, the names that start with it first, then the ones that contain it.
  result.maxMentions = 1
  let n = min(info.len, min(shown.len, nameLow.len))
  for i in 0 ..< n:
    if shown[i]: result.maxMentions = max(result.maxMentions, info[i].mentions)
  if q.len == 0:
    if order == loRank:
      for i in 0 ..< n:
        if shown[i]: result.rows.add int32(i)
    else:
      var rising: seq[(float32, int32)]
      for i in 0 ..< n:
        if shown[i] and info[i].rise >= RiseListed: rising.add (info[i].rise, int32(i))
      rising.sort(proc (a, b: (float32, int32)): int = cmp(b[0], a[0]))   # stable: ties keep the ranking
      for r in rising: result.rows.add r[1]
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
