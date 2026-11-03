## For tools/rankbench.nim, not part of the tests: replays feeds.db rows of a time window through the app's intake (mergeNew per fetch cycle,
## board capped at MaxStoredArticles like controller) and writes every article that entered, with the
## cluster link and junk verdict it got. Usage: rankprep <feeds.db> <feeds.json> <fromUnix> <toUnix> <out.json>
import std/[os, times, tables, strutils, algorithm, json]
import feedsdb
import config, model, store, daemonfeed

let windowStart = parseBiggestInt(paramStr(3))
let windowEnd = parseBiggestInt(paramStr(4))
let feeds = loadFeeds(paramStr(2))
var rows: seq[DbArticle]
var after = 0'i64
while true:
  let page = readArticles(paramStr(1), after, 5000)
  if page.len == 0: break
  for row in page:
    if row.publishedAt >= windowStart and row.publishedAt < windowEnd: rows.add row
  after = page[^1].rowid
rows.sort(proc(a, b: DbArticle): int = cmp(a.fetchedAt, b.fetchedAt))
var board: seq[Headline]
var index = initMergeIndex(board)
var seen = initTable[string, int64]()
var entered: seq[Headline]
var i = 0
while i < rows.len:
  var j = i
  var cycle: seq[Headline]
  while j < rows.len and rows[j].fetchedAt == rows[i].fetchedAt:
    cycle.add rows[j].toHeadline(); inc j
  let added = mergeNew(board, index, cycle, seen, feeds, fromUnix(rows[i].fetchedAt))
  for boardIndex in added: entered.add board[boardIndex]
  board = newestFirst(board)
  if board.len > MaxStoredArticles:
    board.setLen(MaxStoredArticles)
  index = initMergeIndex(board)
  i = j
var all = newJArray()   # saveArticles would keep only the newest MaxStoredArticles
for headline in entered: all.add toJson(headline)
writeFile(paramStr(5), $all)
echo rows.len, " rows, ", entered.len, " entered"
