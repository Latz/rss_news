## Things worth a look in a snapshot, without drawing: links between big entities that are new (`novelLinks`) and
## entities that are probably one and the same (`mergeHints`). Pure functions, kept apart from app.nim and the worker
## so that they can be tested.
import std/[algorithm, sets, strutils, tables, unicode]
import ./[model, listview, gazetteer]

const
  NovelTop* = 300              ## a "big" entity is among the strongest this many of the snapshot
  MergeScan = 3000             ## duplicates are looked for among the strongest this many

proc pairKey*(a, b: int64): int64 = (min(a, b) shl 32) or max(a, b)

proc novelLinks*(nodes: openArray[NodeInfo], edges: openArray[EdgeInfo], since: int64, top = NovelTop,
                 limit = 15): seq[int32] =
  ## Edges between two of the `top` strongest nodes (the snapshot is sorted by rank) whose oldest article is younger
  ## than `since`: they were never named together before. Bylines do not count. Strongest pair first (by the weaker
  ## of the two). Returns edge indices.
  var found: seq[(float32, int32)]
  for ei, e in edges:
    if int(e.a) >= top or int(e.b) >= top or e.first < since or e.kind == rkWrote: continue
    if int(e.a) >= nodes.len or int(e.b) >= nodes.len: continue
    if nodes[e.a].kind == etAuthor or nodes[e.b].kind == etAuthor: continue
    found.add (min(nodes[e.a].strength, nodes[e.b].strength), int32(ei))
  found.sort(proc (x, y: (float32, int32)): int =
    let c = cmp(y[0], x[0])
    if c != 0: c else: cmp(x[1], y[1]))
  for k in 0 ..< min(limit, found.len): result.add found[k][1]

proc normKey*(name: string): string =
  ## A spelling-tolerant key: folded (listview.foldName), German / English transliterations made equal (w/v, z/s, k/c,
  ## j/y, ph/f: "Wladimir" = "Vladimir", "Selenskyj" = "Zelenskyy"), hyphens and dots dropped, doubled letters single.
  let f = foldName(name)
  var i = 0
  while i < f.len:
    var c = f[i]
    if c == 'p' and i + 1 < f.len and f[i + 1] == 'h':
      c = 'f'
      inc i
    case c
    of '-', '.', '\'': c = '\0'
    of 'w': c = 'v'
    of 'z': c = 's'
    of 'k': c = 'c'
    of 'j': c = 'y'
    else: discard
    if c != '\0' and (result.len == 0 or result[^1] != c): result.add c
    inc i

proc sharedNeighbours(i, j: int, adjStart, adjOther: openArray[int32]): int =
  var mine = initHashSet[int32]()
  for q in adjStart[i] ..< adjStart[i + 1]: mine.incl adjOther[q]
  for q in adjStart[j] ..< adjStart[j + 1]:
    if adjOther[q] in mine: inc result

proc mergeHints*(nodes: seq[NodeInfo], adjStart, adjOther: seq[int32], dismissed: HashSet[int64],
                 limit = 20): seq[MergeHint] =
  ## Pairs that are probably one entity, the one to keep first:
  ## * the same name but for the spelling ("Wladimir Putin" / "Vladimir Putin"), sharing at least one neighbour;
  ##   the one with more mentions stays;
  ## * a lone surname and the one person it belongs to ("Trump" -> "Donald Trump", also the genitive "Trumps"): the
  ##   person (a name that starts with a known first name) with the most shared neighbours, at least 2 and more than
  ##   twice the runner-up's;
  ## * a genitive (or plural) and its base form ("Merkels" -> "Merkel"), sharing at least one neighbour.
  ## Pairs in `dismissed` (pairKey) are left out, every entity is dropped at most once.
  let n = min(nodes.len, MergeScan)
  if adjStart.len < n + 1: return
  var keys = newSeq[string](n)
  var byKey = initTable[string, seq[int]]()
  var bySurname = initTable[string, seq[int]]()          # last word of a person's name -> the persons
  for i in 0 ..< n:
    if nodes[i].kind == etAuthor: continue
    keys[i] = normKey(nodes[i].name)
    if keys[i].len < 3: continue
    byKey.mgetOrPut(keys[i], @[]).add i
    let sp = nodes[i].name.rfind(' ')
    let first = unicode.toLower(nodes[i].name.split(' ')[0])
    if nodes[i].kind == etPerson and sp > 0 and first in firstNames:   # "Champions League" is no person
      bySurname.mgetOrPut(normKey(nodes[i].name[sp + 1 .. ^1]), @[]).add i
  var dropped = initHashSet[int]()
  var found: seq[tuple[keep, drop: int, reason: string]]
  proc offer(keep, drop: int, reason: string) =
    if drop in dropped or keep in dropped or keep == drop: return
    if pairKey(nodes[keep].id, nodes[drop].id) in dismissed: return
    dropped.incl drop
    found.add (keep, drop, reason)
  # the same name, spelt differently
  for k, group in byKey:
    if group.len < 2: continue
    var keep = group[0]
    for i in group:
      if nodes[i].mentions > nodes[keep].mentions: keep = i
    for i in group:
      if i != keep and sharedNeighbours(keep, i, adjStart, adjOther) >= 1: offer(keep, i, "spelling")
  # a lone surname (or its genitive) and its person; a genitive and its base form
  for i in 0 ..< n:
    if nodes[i].kind notin {etPerson, etOrg} or ' ' in nodes[i].name or keys[i].len < 3: continue
    var forms = @[(keys[i], false)]
    if keys[i].endsWith("s") and keys[i].len > 4: forms.add (keys[i][0 .. ^2], true)
    var best, second = 0
    var bestJ = -1
    for (k, genitive) in forms:
      for j in bySurname.getOrDefault(k):
        let s = sharedNeighbours(i, j, adjStart, adjOther)
        if s > best:
          second = best
          best = s
          bestJ = j
        elif s > second: second = s
      if genitive:
        for j in byKey.getOrDefault(k):
          if j != i and ' ' notin nodes[j].name and sharedNeighbours(i, j, adjStart, adjOther) >= 1:
            offer(j, i, "genitive")
    if bestJ >= 0 and best >= 2 and best > 2 * second: offer(bestJ, i, "surname")
  found.sort(proc (x, y: (int, int, string)): int =
    let c = cmp(nodes[y[1]].mentions, nodes[x[1]].mentions)
    if c != 0: c else: cmp(nodes[x[1]].id, nodes[y[1]].id))
  for f in found:
    if result.len >= limit: break
    result.add MergeHint(keep: nodes[f.keep].id, drop: nodes[f.drop].id, keepName: nodes[f.keep].name,
                         dropName: nodes[f.drop].name, reason: f.reason)
