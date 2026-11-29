## Things worth a look in a snapshot, without drawing: links between big entities that are new (`novelLinks`) and
## entities that are probably one and the same (`mergeHints`). Pure functions, kept apart from app.nim and the worker
## so that they can be tested.
import std/[algorithm, sets, strutils, tables, unicode]
import ./[model, listview, gazetteer]

const
  NovelTop* = 300              ## a "big" entity is among the strongest this many of the snapshot
  MergeScan = 3000             ## duplicates are looked for among the strongest this many

proc pairKey*(first, second: int64): int64 = (min(first, second) shl 32) or max(first, second)

proc novelLinks*(nodes: openArray[NodeInfo], edges: openArray[EdgeInfo], since: int64, top = NovelTop,
                 limit = 15): seq[int32] =
  ## Edges between two of the `top` strongest nodes (the snapshot is sorted by rank) whose oldest article is younger
  ## than `since`: they were never named together before. Bylines do not count. Strongest pair first (by the weaker
  ## of the two). Returns edge indices.
  var found: seq[(float32, int32)]
  for ei, edge in edges:
    if int(edge.a) >= top or int(edge.b) >= top or edge.first < since or edge.kind == rkWrote: continue
    if int(edge.a) >= nodes.len or int(edge.b) >= nodes.len: continue
    if nodes[edge.a].kind == etAuthor or nodes[edge.b].kind == etAuthor: continue
    found.add (min(nodes[edge.a].strength, nodes[edge.b].strength), int32(ei))
  found.sort(proc (x, y: (float32, int32)): int =
    let order = cmp(y[0], x[0])
    if order != 0: order else: cmp(x[1], y[1]))
  for k in 0 ..< min(limit, found.len): result.add found[k][1]

proc normKey*(name: string): string =
  ## A spelling-tolerant key: folded (listview.foldName), German / English transliterations made equal (w/v, z/s, k/c,
  ## j/y, ph/f: "Wladimir" = "Vladimir", "Selenskyj" = "Zelenskyy"), hyphens and dots dropped, doubled letters single.
  let folded = foldName(name)
  var i = 0
  while i < folded.len:
    var order = folded[i]
    if order == 'p' and i + 1 < folded.len and folded[i + 1] == 'h':
      order = 'f'
      inc i
    case order
    of '-', '.', '\'': order = '\0'
    of 'w': order = 'v'
    of 'z': order = 's'
    of 'k': order = 'c'
    of 'j': order = 'y'
    else: discard
    if order != '\0' and (result.len == 0 or result[^1] != order): result.add order
    inc i

proc sharedNeighbours(i, j: int, adjStart, adjOther: openArray[int32]): int =
  var mine = initHashSet[int32]()
  for q in adjStart[i] ..< adjStart[i + 1]: mine.incl adjOther[q]
  for q in adjStart[j] ..< adjStart[j + 1]:
    if adjOther[q] in mine: inc result

type MergeCtx = object
  nodes: seq[NodeInfo]
  adjStart, adjOther: seq[int32]
  dismissed: HashSet[int64]
  dropped: HashSet[int]
  found: seq[tuple[keep, drop: int, reason: string]]

proc offer(ctx: var MergeCtx, keep, drop: int, reason: string) =
  if drop in ctx.dropped or keep in ctx.dropped or keep == drop: return
  if pairKey(ctx.nodes[keep].id, ctx.nodes[drop].id) in ctx.dismissed: return
  ctx.dropped.incl drop
  ctx.found.add (keep, drop, reason)

proc shared(ctx: MergeCtx, i, j: int): int = sharedNeighbours(i, j, ctx.adjStart, ctx.adjOther)

proc spellingHints(ctx: var MergeCtx, byKey: Table[string, seq[int]]) =
  ## the same name, spelt differently
  for k, group in byKey:
    if group.len < 2: continue
    var keep = group[0]
    for i in group:
      if ctx.nodes[i].mentions > ctx.nodes[keep].mentions: keep = i
    for i in group:
      if i != keep and ctx.shared(keep, i) >= 1: ctx.offer(keep, i, "spelling")

proc surnameHints(ctx: var MergeCtx, n: int, keys: seq[string], byKey, bySurname: Table[string, seq[int]]) =
  ## a lone surname (or its genitive) and its person; a genitive and its base form
  for i in 0 ..< n:
    if ctx.nodes[i].kind notin {etPerson, etOrg} or ' ' in ctx.nodes[i].name or keys[i].len < 3: continue
    var forms = @[(keys[i], false)]
    if keys[i].endsWith("s") and keys[i].len > 4: forms.add (keys[i][0 .. ^2], true)
    var best, second = 0
    var bestJ = -1
    for (k, genitive) in forms:
      for j in bySurname.getOrDefault(k):
        let sharedCount = ctx.shared(i, j)
        if sharedCount > best:
          second = best
          best = sharedCount
          bestJ = j
        elif sharedCount > second: second = sharedCount
      if genitive:
        for j in byKey.getOrDefault(k):
          if j != i and ' ' notin ctx.nodes[j].name and ctx.shared(i, j) >= 1:
            ctx.offer(j, i, "genitive")
    if bestJ >= 0 and best >= 2 and best > 2 * second: ctx.offer(bestJ, i, "surname")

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
  var ctx = MergeCtx(nodes: nodes, adjStart: adjStart, adjOther: adjOther, dismissed: dismissed)
  var keys = newSeq[string](n)
  var byKey = initTable[string, seq[int]]()
  var bySurname = initTable[string, seq[int]]()          # last word of a person's name -> the persons
  for i in 0 ..< n:
    if nodes[i].kind == etAuthor: continue
    keys[i] = normKey(nodes[i].name)
    if keys[i].len < 3: continue
    byKey.mgetOrPut(keys[i], @[]).add i
    let space = nodes[i].name.rfind(' ')
    let first = unicode.toLower(nodes[i].name.split(' ')[0])
    if nodes[i].kind == etPerson and space > 0 and first in firstNames:   # "Champions League" is no person
      bySurname.mgetOrPut(normKey(nodes[i].name[space + 1 .. ^1]), @[]).add i
  ctx.spellingHints(byKey)
  ctx.surnameHints(n, keys, byKey, bySurname)
  ctx.found.sort(proc (x, y: (int, int, string)): int =
    let order = cmp(nodes[y[1]].mentions, nodes[x[1]].mentions)
    if order != 0: order else: cmp(nodes[x[1]].id, nodes[y[1]].id))
  for folded in ctx.found:
    if result.len >= limit: break
    result.add MergeHint(keep: nodes[folded.keep].id, drop: nodes[folded.drop].id, keepName: nodes[folded.keep].name,
                         dropName: nodes[folded.drop].name, reason: folded.reason)
