## Engine benchmark + smoke test against a real matrix.db (read-only).
## nim c -r -d:danger --opt:speed bench.nim [matrix.db]
import std/[times, monotimes, strutils, os]
import sqlite
import newsgist/[gist, scorer, repo]

proc microsPer(iters: int, body: proc()): float =
  let t0 = getMonoTime()
  for _ in 0 ..< iters: body()
  (getMonoTime() - t0).inNanoseconds.float / iters.float / 1000.0

# synthetic ~5000-word article
var big = ""
for i in 0 ..< 280:
  big.add "Die Bundesregierung hat am Montag das Klimapaket Nummer " & $i &
    " beschlossen, wie die Redaktion erfuhr, und Experten halten die Windkraft für wichtig. "
  if i mod 7 == 6: big.add "\n\n"
var a: Analysis
echo "words ~", big.splitWhitespace.len
echo "analyze: ", microsPer(200, proc() = a = analyze(big)).formatFloat(ffDecimal, 1), " us"
var sink = 0
for r in [1.0, 0.5, 0.3, 0.1]:
  echo "render R=", r, ": ", microsPer(2000, proc() = sink += render(a, r).len).formatFloat(ffDecimal, 1), " us"
echo "select(0.5): ", microsPer(20000, proc() = sink += a.select(0.5).len).formatFloat(ffDecimal, 1), " us"

let path = if paramCount() > 0: paramStr(1) else: matrixPath()
try:
  let rows = listArticles(path, 5)
  echo "matrix: ", path, " -> ", rows.len, " rows"
  for r in rows:
    let an = analyze(r.content)
    echo "- ", r.title[0 ..< min(70, r.title.len)], " [", r.domain, "] sentences=", an.sents.len
    echo "    100%: ", render(an, 1.0)[0 ..< min(100, render(an, 1.0).len)]
    echo "     10%: ", render(an, 0.1)
except SqliteError as e:
  echo "matrix not readable: ", e.msg
