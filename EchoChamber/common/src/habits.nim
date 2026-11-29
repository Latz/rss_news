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

proc offeredStats(stats: var HabitStats, all: seq[Dot]) =
  ## what was on offer
  for dot in all:
    stats.meanAllX += dot.x; stats.meanAllY += dot.y
    inc stats.allHist[bin(dot.x)]
  if all.len > 0:
    stats.meanAllX /= float32(all.len); stats.meanAllY /= float32(all.len)

proc readStats(stats: var HabitStats, reads: seq[ReadRec], readIds: var HashSet[string],
               readByDomain: var CountTable[string]) =
  ## what was read
  for read in reads:
    readIds.incl read.id
    stats.meanReadX += read.x; stats.meanReadY += read.y
    inc stats.readHist[bin(read.x)]
    readByDomain.inc read.domain
  if reads.len > 0:
    stats.meanReadX /= float32(reads.len); stats.meanReadY /= float32(reads.len)
    for read in reads: stats.spreadX += (read.x - stats.meanReadX) * (read.x - stats.meanReadX)
    stats.spreadX = sqrt(stats.spreadX / float32(reads.len))

proc publisherMix(stats: var HabitStats, readCount: int, readByDomain, availByDomain: CountTable[string]) =
  var ranked: seq[(int, string)]
  for dom, c in readByDomain: ranked.add (c, dom)
  ranked.sort(proc (left, right: (int, string)): int =
    result = cmp(right[0], left[0])
    if result == 0: result = cmp(left[1], right[1]))
  for k in 0 ..< min(6, ranked.len):
    stats.publishers.add HabitPublisher(domain: ranked[k][1], reads: ranked[k][0], avail: availByDomain.getOrDefault(ranked[k][1]))
  var entropy = 0.0
  for c in readByDomain.values:
    let share = float(c) / float(readCount)
    entropy -= share * ln(share)
  let offered = max(2, availByDomain.len)
  stats.diversity = if readCount == 0: 1.0 else: float32(min(1.0, entropy / ln(float(offered))))

proc storyStats(stats: var HabitStats, clusters: seq[ClusterInfo], readIds: HashSet[string],
                toneOfRead: Table[string, float32]) =
  ## did the reader look at more than one tone of a story they followed?
  for c in clusters:
    var lo = 2'f32
    var hi = -2'f32
    var cnt = 0
    for member in c.memberIds:
      if member in readIds:
        inc cnt
        lo = min(lo, toneOfRead[member]); hi = max(hi, toneOfRead[member])
    if cnt == 0: continue
    inc stats.storiesRead
    if cnt >= 2 and hi - lo >= CompareGap: inc stats.storiesCompared

proc bubbleScore(stats: HabitStats): int =
  let skew = min(1.0'f32, abs(stats.meanReadX - stats.meanAllX) / SkewFull)
  let cross = if stats.storiesRead == 0: 1.0'f32 else: 1.0'f32 - float32(stats.storiesCompared) / float32(stats.storiesRead)
  int(round(100 * (0.40 * skew + 0.35 * (1 - stats.diversity) + 0.25 * cross)))

proc suggestFor(stats: var HabitStats, dot: Dot, why: string, suggested, usedDomains: var HashSet[string]) =
  stats.suggestions.add Suggestion(id: dot.id, title: dot.title, domain: dot.domain, url: dot.url, reason: why, x: dot.x, y: dot.y)
  suggested.incl dot.id; usedDomains.incl dot.domain

proc otherToneSuggestions(stats: var HabitStats, clusters: seq[ClusterInfo], readIds: HashSet[string],
                          toneOfRead: Table[string, float32], byId: Table[string, Dot],
                          suggested, usedDomains: var HashSet[string]) =
  ## the other side of stories already followed
  for c in clusters:
    if stats.suggestions.len >= 2: break
    var mean = 0'f32
    var cnt = 0
    for member in c.memberIds:
      if member in readIds: mean += toneOfRead[member]; inc cnt
    if cnt == 0: continue
    mean /= float32(cnt)
    var best = Dot()
    var bestGap = 0.15'f32
    for member in c.memberIds:
      if member in readIds or not byId.hasKey(member): continue
      let gap = abs(byId[member].x - mean)
      if gap > bestGap: best = byId[member]; bestGap = gap
    if best.id.len > 0 and best.id notin suggested:
      stats.suggestFor(best, "Same story, other tone: " & c.name, suggested, usedDomains)

proc oppositeToneSuggestions(stats: var HabitStats, all: seq[Dot], readIds: HashSet[string],
                             suggested, usedDomains: var HashSet[string]) =
  ## fact-based articles on the other side of the reader's mean tone
  let dir = if stats.meanReadX - stats.meanAllX > 0.01: 1'f32
            elif stats.meanReadX - stats.meanAllX < -0.01: -1'f32
            elif stats.meanReadX >= 0: 1'f32 else: -1'f32
  var cand: seq[(float32, int)]
  for i, dot in all:
    if dot.read or dot.id in suggested or dot.id in readIds or dot.y < 0.4: continue
    let opposite = if dir > 0: stats.meanAllX - dot.x else: dot.x - stats.meanAllX
    if opposite < OppositeMargin: continue
    cand.add (opposite * (0.5'f32 + dot.y), i)
  cand.sort(proc (left, right: (float32, int)): int =
    result = cmp(right[0], left[0])
    if result == 0: result = cmp(all[left[1]].id, all[right[1]].id))
  for (_, i) in cand:
    if stats.suggestions.len >= 3: break
    if all[i].domain in usedDomains: continue
    stats.suggestFor(all[i], "Fact-based, opposite tone to your reading", suggested, usedDomains)

proc computeHabits*(reads: seq[ReadRec], all: seq[Dot], clusters: seq[ClusterInfo], windowDays: int): HabitStats =
  result.windowDays = windowDays
  result.readCount = reads.len
  result.score = -1
  result.offeredStats(all)
  var readIds = initHashSet[string]()
  var readByDomain = initCountTable[string]()
  var availByDomain = initCountTable[string]()
  for dot in all: availByDomain.inc dot.domain
  result.readStats(reads, readIds, readByDomain)
  result.publisherMix(reads.len, readByDomain, availByDomain)
  var byId = initTable[string, Dot]()
  for dot in all: byId[dot.id] = dot
  var toneOfRead = initTable[string, float32]()
  for read in reads: toneOfRead[read.id] = read.x
  result.storyStats(clusters, readIds, toneOfRead)
  if reads.len >= MinReads: result.score = result.bubbleScore
  if reads.len == 0: return
  var suggested = initHashSet[string]()
  var usedDomains = initHashSet[string]()
  result.otherToneSuggestions(clusters, readIds, toneOfRead, byId, suggested, usedDomains)
  result.oppositeToneSuggestions(all, readIds, suggested, usedDomains)
