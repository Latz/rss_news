## Headless benchmark / self-test: nim c -d:release -r src/bench.nim [articles]
import std/[monotimes, times, random, strutils, os]
import model, cluster, rss

proc synth(n: int): seq[Article] =
  var rng = initRand(42)
  let nTopics = max(10, n div 25)
  var topicWords = newSeq[seq[string]](nTopics)
  var topicStart = newSeq[int64](nTopics)
  for topic in 0 ..< nTopics:
    for k in 0 ..< 9: topicWords[topic].add "w" & $rng.rand(6000)
    topicStart[topic] = 1_700_000_000'i64 + int64(rng.rand(120 * 86400))
  for i in 0 ..< n:
    let topic = rng.rand(nTopics - 1)
    var title = ""
    for k in 0 ..< 4: title.add topicWords[topic][rng.rand(8)] & " "
    for k in 0 ..< 3: title.add "w" & $rng.rand(6000) & " "
    result.add Article(ts: topicStart[topic] + int64(rng.rand(20 * 86400)), title: title,
                       link: "http://x/" & $i, snippet: "", parent: -1)

let n = if paramCount() > 0: parseInt(paramStr(1)) else: 10000
var arts = synth(n)
let t0 = getMonoTime()
let stories = cluster(arts)
let ms = (getMonoTime() - t0).inMilliseconds
var multi = 0
var biggest = 0
for s in stories:
  if s.arts.len >= 2: inc multi
  biggest = max(biggest, s.arts.len)
echo "articles=", n, " stories=", stories.len, " multi=", multi, " biggest=", biggest, " cluster_ms=", ms
echo "mem_MB=", getOccupiedMem() div (1024 * 1024)

# parser self-test
const xml = """<rss><channel><title>T</title><link>http://t</link><item><title>A &amp; B</title><link>http://a</link>
<pubDate>Tue, 03 Jun 2025 10:00:00 GMT</pubDate><description><![CDATA[<p>Hello <b>world</b></p>]]></description></item></channel></rss>"""
let items = parseFeed(xml)
doAssert items.len == 1 and items[0].title == "A & B" and items[0].summary == "Hello world"
doAssert items[0].ts == 1748944800'i64, $items[0].ts
doAssert parseDate("2025-06-03T12:00:00+02:00") == 1748944800'i64
echo "parser ok"
