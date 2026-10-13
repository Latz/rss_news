## Reading-habit analysis: how one-sided is what the reader actually opens, compared with what was on offer?
##   bubble index = 100 * (0.40 * tone skew + 0.35 * (1 - publisher diversity) + 0.25 * (1 - stories compared))
## 0 = open, 100 = narrow. Needs MinReads reads in the window, otherwise score = -1.
import std/[math, tables, sets, algorithm]
import ./model

const
  MinReads* = 5
  SkewFull = 0.4'f32         ## a mean-tone gap this large counts as maximal skew
  CompareGap = 0.25'f32      ## tone gap between two read articles of a story that counts as "compared"
  OppositeMargin = 0.1'f32

proc bin(x: float32): int = clamp(int((x + 1) * 5), 0, 9)

proc computeHabits*(reads: seq[ReadRec], all: seq[Dot], clusters: seq[ClusterInfo], windowDays: int): HabitStats =
  result.windowDays = windowDays
  result.readCount = reads.len
  result.score = -1

  # what was on offer
  for d in all:
    result.meanAllX += d.x; result.meanAllY += d.y
    inc result.allHist[bin(d.x)]
  if all.len > 0:
    result.meanAllX /= float32(all.len); result.meanAllY /= float32(all.len)

  # what was read
  var readIds = initHashSet[string]()
  var readByDomain = initCountTable[string]()
  var availByDomain = initCountTable[string]()
  for d in all: availByDomain.inc d.domain
  for r in reads:
    readIds.incl r.id
    result.meanReadX += r.x; result.meanReadY += r.y
    inc result.readHist[bin(r.x)]
    readByDomain.inc r.domain
  if reads.len > 0:
    result.meanReadX /= float32(reads.len); result.meanReadY /= float32(reads.len)
    for r in reads: result.spreadX += (r.x - result.meanReadX) * (r.x - result.meanReadX)
    result.spreadX = sqrt(result.spreadX / float32(reads.len))

  # publisher mix
  var ranked: seq[(int, string)]
  for dom, c in readByDomain: ranked.add (c, dom)
  ranked.sort(proc (a, b: (int, string)): int =
    result = cmp(b[0], a[0])
    if result == 0: result = cmp(a[1], b[1]))
  for k in 0 ..< min(6, ranked.len):
    result.publishers.add HabitPublisher(domain: ranked[k][1], reads: ranked[k][0], avail: availByDomain.getOrDefault(ranked[k][1]))
  var entropy = 0.0
  for c in readByDomain.values:
    let p = float(c) / float(reads.len)
    entropy -= p * ln(p)
  let offered = max(2, availByDomain.len)
  result.diversity = if reads.len == 0: 1.0 else: float32(min(1.0, entropy / ln(float(offered))))

  # stories: did the reader look at more than one tone of a story they followed?
  var byId = initTable[string, Dot]()
  for d in all: byId[d.id] = d
  var toneOfRead = initTable[string, float32]()
  for r in reads: toneOfRead[r.id] = r.x
  for c in clusters:
    var lo = 2'f32
    var hi = -2'f32
    var cnt = 0
    for m in c.memberIds:
      if m in readIds:
        inc cnt
        lo = min(lo, toneOfRead[m]); hi = max(hi, toneOfRead[m])
    if cnt == 0: continue
    inc result.storiesRead
    if cnt >= 2 and hi - lo >= CompareGap: inc result.storiesCompared

  # bubble index
  if reads.len >= MinReads:
    let skew = min(1.0'f32, abs(result.meanReadX - result.meanAllX) / SkewFull)
    let cross = if result.storiesRead == 0: 1.0'f32 else: 1.0'f32 - float32(result.storiesCompared) / float32(result.storiesRead)
    result.score = int(round(100 * (0.40 * skew + 0.35 * (1 - result.diversity) + 0.25 * cross)))

  # suggestions: the other side of stories already followed, then fact-based opposite-tone articles
  if reads.len == 0: return
  var suggested = initHashSet[string]()
  var usedDomains = initHashSet[string]()
  template suggest(d: Dot, why: string) =
    result.suggestions.add Suggestion(id: d.id, title: d.title, domain: d.domain, url: d.url, reason: why, x: d.x, y: d.y)
    suggested.incl d.id; usedDomains.incl d.domain

  for c in clusters:
    if result.suggestions.len >= 2: break
    var mean = 0'f32
    var cnt = 0
    for m in c.memberIds:
      if m in readIds: mean += toneOfRead[m]; inc cnt
    if cnt == 0: continue
    mean /= float32(cnt)
    var best = Dot()
    var bestGap = 0.15'f32
    for m in c.memberIds:
      if m in readIds or not byId.hasKey(m): continue
      let gap = abs(byId[m].x - mean)
      if gap > bestGap: best = byId[m]; bestGap = gap
    if best.id.len > 0 and best.id notin suggested:
      suggest(best, "Same story, other tone: " & c.name)

  let dir = if result.meanReadX - result.meanAllX > 0.01: 1'f32
            elif result.meanReadX - result.meanAllX < -0.01: -1'f32
            elif result.meanReadX >= 0: 1'f32 else: -1'f32
  var cand: seq[(float32, int)]
  for i, d in all:
    if d.read or d.id in suggested or d.id in readIds or d.y < 0.4: continue
    let opposite = if dir > 0: result.meanAllX - d.x else: d.x - result.meanAllX
    if opposite < OppositeMargin: continue
    cand.add (opposite * (0.5'f32 + d.y), i)
  cand.sort(proc (a, b: (float32, int)): int =
    result = cmp(b[0], a[0])
    if result == 0: result = cmp(all[a[1]].id, all[b[1]].id))
  for (_, i) in cand:
    if result.suggestions.len >= 3: break
    if all[i].domain in usedDomains: continue
    suggest(all[i], "Fact-based, opposite tone to your reading")
