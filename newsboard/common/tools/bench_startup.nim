## Times the start-up steps of the controller on a copy of the data folder (APPDATA pointed at it):
## what the UI thread does when the daemon's feeds.db brings many new articles. Not part of the tests.
##   nim c -d:release --opt:size --app:console <TestPaths> -o:bench_startup.exe ../common/tools/bench_startup.nim
##   APPDATA=<copy> bench_startup [--fresh]     (--fresh: an empty seen table, so every row counts as new)
## Only reads the data folder; the save steps write to the temp folder.

import std/[times, tables, os, strutils, sequtils]
import model, config, store, dedup, daemonfeed, trend, categories, localrank, junk
import ui/layout
import ui/boardview

var last = epochTime()
proc lap(label: string) =
  let now = epochTime()
  echo label.alignLeft(34), align($int((now - last) * 1000), 6), " ms"
  last = epochTime()

let fresh = "--fresh" in commandLineParams()
echo "data: ", dataDir(), (if fresh: "  (empty seen)" else: "")
lap("start")
let settings = loadSettings()
let feedsCfg = loadFeeds()
var board = newestFirst(loadArticles())
lap("loadArticles")
var seen = loadSeen()
lap("loadSeen")
let clicks = loadClicks()
let signals = loadSignals()
gBoard.trend = loadTrend()
lap("other loads")
if fresh: seen.clear()
for headline in board: seen[headlineKey(headline)] = max(seen.getOrDefault(headlineKey(headline)), headline.firstSeenTime.toUnix())
gBoard.width = 640; gBoard.height = 480
setViewOptions(settings.subRows, settings.heroMaxAgeHours, settings.ai.minScore, settings.heroHoldHours,
               settings.heroBreakScore, settings.ai.preferredCategories, settings.ai.avoidedCategories,
               settings.ai.excludedTerms, settings.heroAgePenaltyPct)
lap("setViewOptions (1 recompute)")
countMentions(board)   # runApp's refreshUi on the loaded board
setBoard(board)
lap("startup refreshUi (mentions + recompute)")

# worker part
let (rows, lastRowid) = readDaemonArticles(0, daemonDbPath())
lap("[worker] readDaemonArticles " & $rows.len)
var pending = newestFirst(rows)
if pending.len > MaxStoredArticles * 2: pending.setLen(MaxStoredArticles * 2)
lap("[worker] newestFirst + cap")
discard lastRowid

# UI thread: merge slices
var sliceNo = 0
var added = 0
var index = initMergeIndex(board)
lap("initMergeIndex")
while pending.len > 0:
  let count = min(100, pending.len)
  added += mergeNew(board, index, pending[0 ..< count], seen, feedsCfg, minTeaserChars = settings.minTeaserChars).len
  pending.delete(0 ..< count)
  inc sliceNo
  lap("mergeNew slice " & $sliceNo & " (board " & $board.len & ")")
echo "  new articles: ", added

# finishFetched
board = newestFirst(board)
if board.len > MaxStoredArticles: board.setLen(MaxStoredArticles)
lap("newestFirst + cap")
let grouped = clusterSimilarTitles(board)
lap("clusterSimilarTitles (" & $grouped & ")")
let scratch = getTempDir() / "newsboard-bench"
createDir(scratch)
saveSeen(seen, scratch / "seen.json")
lap("saveSeen")
saveArticles(board, scratch / "articles.json")
lap("saveArticles")
saveTrend(gBoard.trend, scratch / "trend.json")
lap("saveTrend")
let tabs = updateTabs(normalizeCategories(settings.ai.preferredCategories), loadTabs(),
                      board.filterIt(not isExcluded(it, settings.ai.excludedTerms)))
lap("updateTabs")
recomputeHeld = true
setCategories(tabs)
lap("setCategories (held)")
let interest = buildInterest(clicks, signals)
let ratingModel = trainRatingModel(board)
lap("buildInterest + trainRatingModel")
setLocalRanking(interest, ratingModel)
lap("setLocalRanking (held)")
countMentions(board)
lap("countMentions")
recomputeHeld = false
setBoard(board)
lap("setBoard (recompute)")

# building blocks, once over the board
echo "-- building blocks over ", board.len, " articles"
for headline in board: discard fingerprint(headline)
lap("fingerprint")
for headline in board: discard titleStems(headline.title)
lap("titleStems")
for headline in board: discard normalizedWords(headline.title)
lap("normalizedWords(title)")
for headline in board: discard publisherOf(headline)
lap("publisherOf")
for headline in board: discard headlineKey(headline)
lap("headlineKey")
for headline in board: discard isExcluded(headline, settings.ai.excludedTerms)
lap("isExcluded")
for headline in board: discard judge(headline)
lap("judge")
for headline in board: discard stripPaywallBoilerplate(stripPlaceholder(headline.summary))
lap("stripPaywallBoilerplate")
discard keyIndex(board)
lap("keyIndex")
let view = selectView(board, AllTab, gBoard.heroMaxAgeSecs, gBoard.subRows, interest = interest, ratingModel = ratingModel,
                      excluded = settings.ai.excludedTerms)
lap("selectView")
recordScores(gBoard.trend, view.leadScores)
lap("recordScores")

echo "-- again, memo warm"
discard initMergeIndex(board)
lap("initMergeIndex")
for headline in board.mitems: headline.clusterOf = ""
lap("(reset clusterOf)")
discard clusterSimilarTitles(board)
lap("clusterSimilarTitles")
countMentions(board)
lap("countMentions")
recompute(gBoard)
lap("recompute")
