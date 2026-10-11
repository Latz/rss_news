## Seeds a DB with N synthetic articles and times FTS5 queries.
##   nim c -r --app:console tests/seedbench.nim <db-path> [N]
import std/[os, strutils, monotimes, times, tables]
import ../src/store/[db, sqlite3], ../src/model/types, ../src/net/feedparse

var seed = 12345'u32
proc rnd(n: int): int =
  seed = seed * 1664525'u32 + 1013904223'u32
  int((seed shr 8) mod uint32(n))

let vocab = block:
  var v: seq[string]
  for i in 0 ..< 600:
    var w = ""
    for _ in 0 ..< 3 + rnd(7): w.add char(ord('a') + rnd(26))
    v.add w
  v

proc sentence(n: int): string =
  for i in 0 ..< n:
    if i > 0: result.add ' '
    result.add vocab[rnd(vocab.len)]

let path = paramStr(1)
let n = if paramCount() >= 2: parseInt(paramStr(2)) else: 20000
for ext in ["", "-wal", "-shm"]: removeFile(path & ext)
let d = openDb(path)
let feeds = [("https://a.example/f1", "alpha.rss", "tech-blogs"), ("https://b.example/f2", "beta.atom", "tech-blogs"),
  ("https://c.example/f3", "gamma.xml", "security"), ("https://d.example/f4", "delta.atom", "releases")]
for f in feeds: d.addFeed(f[0], f[1], "rss", f[2])
let t0 = getMonoTime()
var made = 0
while made < n:
  let f = feeds[made mod feeds.len]
  var items: seq[ParsedItem]
  for _ in 0 ..< min(500, n - made):
    inc made
    var body = "## " & sentence(5) & "\n\n"
    for _ in 0 ..< 6: body &= sentence(40) & "\n\n"
    items.add ParsedItem(guid: "g" & $made, title: sentence(7), link: "https://x.example/" & $made,
      author: sentence(2), content: body, teaser: sentence(20), published: 1700000000'i64 + made * 600)
  discard d.storeItems(Feed(url: f[0], fileName: f[1], kind: "rss"), items)
echo "seeded ", n, " articles in ", inMilliseconds(getMonoTime() - t0), " ms"
echo "closing"; stdout.flushFile; d.close(); echo "closed"; stdout.flushFile

# FTS timing through the raw API
var h: Sqlite
echo "opening"; stdout.flushFile
check(h, sqlite3_open_v2(path.cstring, addr h, SQLITE_OPEN_READWRITE, nil))
echo "opened"; stdout.flushFile
for q in [vocab[10], vocab[200] & " " & vocab[300], vocab[50] & "*", "\"" & vocab[7] & " " & vocab[8] & "\""]:
  echo "preparing"; stdout.flushFile
  let s = h.prepare("SELECT count(*) FROM (SELECT rid FROM art_fts WHERE art_fts MATCH ? LIMIT 1000)")
  s.bindText(1, q)
  echo "query ", q; stdout.flushFile
  let t = getMonoTime()
  discard sqlite3_step(s)
  echo "FTS '", q, "' -> ", s.colInt(0), " hits in ", (inMicroseconds(getMonoTime() - t) / 1000).formatFloat(ffDecimal, 2), " ms"
  discard sqlite3_finalize(s)
echo "db size: ", getFileSize(path) div 1024, " KiB"
