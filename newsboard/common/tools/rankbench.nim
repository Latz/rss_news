## Measures the ranking without the AI against a frozen AI reference. Not part of the tests.
## Replays the board at many points in time (every StepMinutes; the newest MaxStoredArticles like the app) and compares what
## selectView shows for unrated stories with what it shows once the same stories carry the AI's ratings:
##   hero    the same hero story
##   shown   share of the AI's hero + rows that the no-AI view shows too
##   gold    mean AI score of the shown stories, no-AI / AI view (1.0 = as important as with the AI)
##   rho     Spearman rank correlation of the stories' effective scores (no-AI vs AI), all candidates
##   newest  the same "gold" for plain newest-first (the floor to beat)
## Build from newsboard/Windows:
##   nim c -d:release --app:console <TestPaths> -o:rankbench.exe ../common/tools/rankbench.nim
##   rankbench <articles.json> <gold.json> [clicks.json]   (gold.json: headlineKey -> {"score", "type"})
## Results per day, so a change tuned on some days can be checked on another.
## The inputs come from tools/rankprep.nim (feeds.db -> articles as the app took them in) and tools/rankgold.nim
## (the AI reference). RANKBENCH_CSV=<file> also writes the candidates' features for analysis.
import std/[json, os, times, tables, sets, algorithm, math, strformat, sequtils, strutils]
import config, model, store, dedup, localrank
import ui/layout

const
  StepMinutes = 30
  WarmupHours = 6    # the first points in time have too few stories to choose from
  Rows = 8
  HeroMaxAgeSecs = 24 * 3600

proc ranks(values: seq[float]): seq[float] =
  ## Average ranks (ties share the mean rank), for Spearman.
  var order = toSeq(0 ..< values.len)
  order.sort(proc(a, b: int): int = cmp(values[a], values[b]))
  result = newSeq[float](values.len)
  var i = 0
  while i < order.len:
    var j = i
    while j + 1 < order.len and values[order[j + 1]] == values[order[i]]: inc j
    for k in i .. j: result[order[k]] = (i + j).float / 2 + 1
    i = j + 1

proc spearman(xs, ys: seq[float]): float =
  if xs.len < 3: return NaN
  let rx = ranks(xs)
  let ry = ranks(ys)
  let mx = rx.sum / rx.len.float
  let my = ry.sum / ry.len.float
  var sxy, sxx, syy = 0.0
  for i in 0 ..< rx.len:
    sxy += (rx[i] - mx) * (ry[i] - my); sxx += (rx[i] - mx) ^ 2; syy += (ry[i] - my) ^ 2
  if sxx == 0 or syy == 0: NaN else: sxy / sqrt(sxx * syy)

proc shownKeys(board: seq[Headline], view: View): seq[string] =
  if view.hero < 0: return
  result.add headlineKey(board[view.hero])
  for row in view.rows: result.add headlineKey(board[row])

type Stats = object
  points, heroHits: int
  shown, goldRatio, newestRatio, rho: float
  rhoCount: int

let articles = loadArticles(paramStr(1))
let gold = parseFile(paramStr(2))
let clicks = if paramCount() >= 3: loadClicks(paramStr(3)) else: @[]
var goldScore = initTable[string, int]()
for key, entry in gold: goldScore[key] = entry["score"].getInt()

var stamps: seq[int64]
for article in articles: stamps.add article.displayTime().toUnix()
let first = stamps.min + WarmupHours * 3600
let last = stamps.max
let byTime = newestFirst(articles)

proc meanGold(keys: seq[string]): float =
  var count = 0
  for key in keys:
    if key in goldScore: result += goldScore[key].float; inc count
  if count > 0: result / count.float else: NaN

proc plainKey(trendKey: string): string =
  if trendKey.len > 2 and trendKey[0 .. 1] == "u:": trendKey[2 .. ^1] else: trendKey

var pretrained: RatingModel   # RANKBENCH_TRAIN_BEFORE=<unix>: the AI ran before that moment, not after
if existsEnv("RANKBENCH_TRAIN_BEFORE"):
  let split = parseBiggestInt(getEnv("RANKBENCH_TRAIN_BEFORE"))
  var history: seq[Headline]
  for article in articles:
    let key = headlineKey(article)
    if article.displayTime().toUnix() < split and key in goldScore and not article.aiDone:
      var rated = article
      rated.aiDone = true; rated.score = goldScore[key]; rated.contentType = gold[key]{"type"}.getStr()
      history.add rated
  pretrained = trainRatingModel(history)
  if existsEnv("RANKBENCH_WORDS_ONLY"): pretrained.sourceOffset.clear()   # what title words alone carry
  let trainFrom = parseBiggestInt(getEnv("RANKBENCH_TRAIN_FROM", "0"))
  if trainFrom > 0:
    history.keepItIf(it.displayTime().toUnix() >= trainFrom)
    pretrained = trainRatingModel(history)
  echo &"pretrained on {pretrained.samples} rated stories: {pretrained.wordOffset.len} words, {pretrained.sourceOffset.len} sources"

var days = initOrderedTable[string, Stats]()
let dump: File = if existsEnv("RANKBENCH_CSV"): open(getEnv("RANKBENCH_CSV"), fmWrite) else: nil   # feature dump for analysis
if dump != nil: dump.writeLine("at,mentions,burst,age,titlelen,summarylen,source,gold,aieff,plainshown,aishown")
var at = first
while at <= last:
  let now = fromUnix(at)
  var board: seq[Headline]   # what the app holds at this moment: the newest MaxStoredArticles
  for article in byTime:
    if article.displayTime().toUnix() <= at:
      board.add article
      if board.len >= MaxStoredArticles: break
  countMentions(board)
  var rated = board
  for headline in rated.mitems:
    let key = headlineKey(headline)
    if key in goldScore and not headline.aiDone:   # locally judged junk keeps its verdict, as in the app
      let entry = gold[key]
      headline.aiDone = true; headline.score = entry["score"].getInt(); headline.contentType = entry{"type"}.getStr()
  var pastClicks: seq[ClickEntry]
  for click in clicks:
    if click.time <= at: pastClicks.add click
  let interest = buildInterest(pastClicks, @[], now)
  let plain = selectView(board, AllTab, HeroMaxAgeSecs, Rows, now = now, interest = interest,
                         ratingModel = (if pretrained.samples > 0: pretrained else: trainRatingModel(board)))
  let withAi = selectView(rated, AllTab, HeroMaxAgeSecs, Rows, now = now, interest = interest)
  at += StepMinutes * 60
  if plain.hero < 0 or withAi.hero < 0: continue
  let day = now.local.format("yyyy-MM-dd")
  var stats = days.getOrDefault(day)
  inc stats.points
  if plain.heroKey == withAi.heroKey: inc stats.heroHits
  let plainShown = shownKeys(board, plain)
  let aiShown = shownKeys(rated, withAi)
  let plainSet = plainShown.toHashSet
  var common = 0
  for key in aiShown:
    if key in plainSet: inc common
  stats.shown += common / aiShown.len
  let aiGold = meanGold(aiShown)
  stats.goldRatio += meanGold(plainShown) / aiGold
  var newest: seq[string]   # leads only, newest first, as many as the AI view shows
  for headline in board:
    if newest.len >= aiShown.len: break
    if headline.clusterOf.len == 0 and headline.contentType != "sponsored": newest.add headlineKey(headline)
  stats.newestRatio += meanGold(newest) / aiGold
  var aiScore = initTable[string, float]()
  for entry in withAi.leadScores: aiScore[plainKey(entry.key)] = entry.score.float
  var xs, ys: seq[float]
  for entry in plain.leadScores:
    let key = plainKey(entry.key)
    if key in aiScore: xs.add entry.score.float; ys.add aiScore[key]
  let rho = spearman(xs, ys)
  if not rho.isNaN: stats.rho += rho; inc stats.rhoCount
  days[day] = stats
  if dump != nil:   # one line per candidate story: what is known without the AI, and the AI's view of it
    let aiSet = aiShown.toHashSet
    for headline in board:
      let key = headlineKey(headline)
      if headline.clusterOf.len > 0 or key notin aiScore: continue
      dump.writeLine(&"{at},{headline.mentions},{headline.burst},{at - headline.displayTime().toUnix()}," &
                     &"{headline.title.len},{headline.summary.len},\"{headline.feedTitle}\",{goldScore.getOrDefault(key)}," &
                     &"{aiScore[key]},{int(key in plainSet)},{int(key in aiSet)}")

echo &"stories {articles.len}  rated {goldScore.len}  clicks {clicks.len}"
echo "day          points  hero   shown  gold   newest  rho"
var total: Stats
proc line(name: string, stats: Stats) =
  let n = max(stats.points, 1).float
  echo &"{name:<12} {stats.points:>6}  {stats.heroHits.float / n:.3f}  {stats.shown / n:.3f}  {stats.goldRatio / n:.3f}  " &
       &"{stats.newestRatio / n:.3f}   {stats.rho / max(stats.rhoCount, 1).float:.3f}"
for day, stats in days:
  line(day, stats)
  total.points += stats.points; total.heroHits += stats.heroHits; total.shown += stats.shown
  total.goldRatio += stats.goldRatio; total.newestRatio += stats.newestRatio; total.rho += stats.rho; total.rhoCount += stats.rhoCount
line("all", total)
