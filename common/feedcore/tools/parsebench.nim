## Parse-side benchmark of feedcore over a corpus of real feed bodies.
##
##   nim c -d:release tools/parsebench.nim
##   tools/parsebench fetch <corpusDir> [feeds.opml] [timeoutSec]   # download the bodies once
##   tools/parsebench bench <corpusDir> [iterations]                 # time the stages per feed
##   tools/parsebench par   <corpusDir> [maxThreads]                 # parse the corpus on 1..n threads, wall time and speedup
##   tools/parsebench dump  <corpusDir> <out.txt>                    # every parsed item, for diffing two builds
##
## (see tools/nim.cfg for the path settings). The corpus holds one <n>.body per
## feed (decompressed, not transcoded) and index.tsv (n, url, content-type).

import std/[os, strutils, times, monotimes, xmlparser, xmltree, streams, algorithm, sets, tables, atomics]
import feedcore
import feedcore/fastxml

type Entry = object
  url, contentType, body: string

# -- fetch ------------------------------------------------------------------

const FetchThreads = 16

type FetchJob = object
  urls: seq[(int, string)]
  dir: string
  timeoutSec: int

proc fetchJob(job: FetchJob) {.thread.} =
  var session: HttpSession = nil
  try: session = openSession(DefaultUserAgent, "")
  except CatchableError: return
  defer: closeSession(session)
  for (n, url) in job.urls:
    try:
      let resp = httpGet(session, url, job.timeoutSec * 1000)
      if resp.statusCode == 200 and resp.body.len > 0:
        writeFile(job.dir / ($n & ".body"), resp.body)
        writeFile(job.dir / ($n & ".meta"), url & "\t" & resp.headers.getOrDefault("content-type", ""))
    except CatchableError:
      discard

proc fetchCorpus(dir, opml: string, timeoutSec: int) =
  createDir(dir)
  let root = parseXML(newStringStream(preRepairXml(readFile(opml))))
  var seen = initHashSet[string]()
  var urls: seq[string]
  for outline in root.findAll("outline"):
    let url = outline.attr("xmlUrl").strip()
    if url.len > 0 and not seen.containsOrIncl(url): urls.add url
  echo "fetching ", urls.len, " feeds into ", dir
  var jobs: array[FetchThreads, FetchJob]
  for i in 0 ..< FetchThreads: jobs[i] = FetchJob(dir: dir, timeoutSec: timeoutSec)
  for n, url in urls: jobs[n mod FetchThreads].urls.add((n, url))
  var threads: array[FetchThreads, Thread[FetchJob]]
  for i in 0 ..< FetchThreads: createThread(threads[i], fetchJob, jobs[i])
  joinThreads(threads)
  var index = ""
  for n in 0 ..< urls.len:
    let meta = dir / ($n & ".meta")
    if fileExists(meta):
      index.add $n & "\t" & readFile(meta) & "\n"
      removeFile(meta)
  writeFile(dir / "index.tsv", index)
  echo "saved ", index.countLines - 1, " bodies"

proc loadCorpus(dir: string): seq[Entry] =
  for line in readFile(dir / "index.tsv").splitLines():
    let parts = line.split('\t')
    if parts.len < 3: continue
    result.add Entry(url: parts[1], contentType: parts[2], body: readFile(dir / (parts[0] & ".body")))

# -- bench ------------------------------------------------------------------

const Stages = ["transcode", "notAFeed", "preRepair", "parseXML", "items", "dates", "order+cap", "total parseFeed"]

proc bench(dir: string, iterations: int) =
  let corpus = loadCorpus(dir)
  var totals: array[Stages.len, float]
  var perFeed: seq[(float, string, int, int)]  # total ms per iteration, url, bytes, items
  var bytes, items, fallbacks = 0
  for entry in corpus:
    var feedNs: array[Stages.len, int64]
    var count = 0
    for _ in 0 ..< iterations:
      var t = getMonoTime()
      template lap(stage: int) =
        let now = getMonoTime()
        feedNs[stage] += (now - t).inNanoseconds
        t = now
      let prefix = entry.body[0 ..< min(1024, entry.body.len)]
      let utf8 = transcodeToUtf8(entry.body, detectCharset(entry.contentType, prefix))
      lap(0)
      let reason = notAFeedReason(utf8)
      lap(1)
      if reason.len == 0 and not utf8.strip(trailing = false).startsWith("{"):
        let repaired = if xmlNeedsRepair(utf8): preRepairXml(utf8) else: ""
        template xml: string = (if repaired.len > 0: repaired else: utf8)
        lap(2)
        var root: XmlNode
        try:
          root = parseXmlFast(xml)
          if root == nil:
            inc fallbacks
            root = parseXML(newStringStream(xml))
        except CatchableError: root = nil
        lap(3)
        if root != nil:
          var parsed: seq[FeedItem]
          try:
            let channel = root.child("channel")
            if channel != nil: parsed = parseRssHeadlines(channel, (if root.tag == "rdf:RDF": root else: nil))
            elif root.tag == "feed": parsed = parseAtomHeadlines(root)
          except CatchableError: discard
          lap(4)
          for it in parsed.mitems: it.publishedTime = parsePublished(it.published)
          lap(5)
          discard isEditorialOrder(parsed)
          discard newestFirst(parsed, 0, 0)
          lap(6)
          count = parsed.len
      t = getMonoTime()
      discard parseFeed(entry.body, entry.contentType)
      lap(7)
    var feedTotal = 0.0
    for s in 0 ..< Stages.len:
      let ms = feedNs[s].float / 1e6 / iterations.float
      totals[s] += ms
    feedTotal = feedNs[7].float / 1e6 / iterations.float
    perFeed.add((feedTotal, entry.url, entry.body.len, count))
    bytes += entry.body.len
    items += count
  echo "feeds ", corpus.len, ", ", formatFloat(bytes.float / 1e6, ffDecimal, 1), " MB, ", items, " items, ",
       iterations, " iterations (", fallbacks div iterations, " feeds on the stdlib parser); ms per pass over the corpus:"
  for s, name in Stages:
    echo "  ", alignLeft(name, 16), align(formatFloat(totals[s], ffDecimal, 1), 9)
  perFeed.sort(proc(a, b: (float, string, int, int)): int = cmp(b[0], a[0]))
  echo "slowest feeds (parseFeed ms, KB, items):"
  for i in 0 ..< min(10, perFeed.len):
    let (ms, url, size, n) = perFeed[i]
    echo "  ", align(formatFloat(ms, ffDecimal, 2), 8), align($(size div 1024), 7), align($n, 6), "  ", url

# -- parallel parse ----------------------------------------------------------

type ParJob = object
  entries: ptr seq[Entry]
  next: ptr Atomic[int]
  items: ptr Atomic[int]

proc parWorker(job: ParJob) {.thread.} =
  ## Takes the next unparsed feed until none is left (like fetcher's workers, which parse what they fetch).
  var count = 0
  while true:
    let index = job.next[].fetchAdd(1)
    if index >= job.entries[].len: break
    let entry = job.entries[][index]
    count += parseFeed(entry.body, entry.contentType, feedUrl = entry.url).items.len
  discard job.items[].fetchAdd(count)

proc parBench(dir: string, maxThreads: int) =
  var corpus = loadCorpus(dir)
  echo "feeds ", corpus.len, "; wall ms for one pass over the corpus (best of 3) by thread count"
  var single = 0.0
  for threads in 1 .. maxThreads:
    var best = float.high
    var items = 0
    for round in 1 .. 3:
      var next, total: Atomic[int]
      next.store(0)
      total.store(0)
      let job = ParJob(entries: addr corpus, next: addr next, items: addr total)
      let t = getMonoTime()
      var workers = newSeq[Thread[ParJob]](threads)
      for i in 0 ..< threads: createThread(workers[i], parWorker, job)
      joinThreads(workers)
      best = min(best, (getMonoTime() - t).inNanoseconds.float / 1e6)
      items = total.load()
    if threads == 1: single = best
    echo "  ", threads, " thread(s): ", align(formatFloat(best, ffDecimal, 0), 6), " ms  x", formatFloat(single / best, ffDecimal, 2), "  (", items, " items)"

# -- dump -------------------------------------------------------------------

proc dump(dir, outPath: string) =
  var text = ""
  for entry in loadCorpus(dir):
    let parsed = parseFeed(entry.body, entry.contentType, feedUrl = entry.url, keepHtml = true)
    text.add "== " & entry.url & " ok=" & $parsed.ok & " " & parsed.error & "\n"
    for it in parsed.items:
      text.add "title=" & it.title & "\nlink=" & it.link & "\nsummary=" & it.summary & "\nbody=" & it.body &
               "\nimage=" & it.imageUrl & "\nfeed=" & it.feedTitle & "\npublished=" & it.published &
               "\ntime=" & $it.publishedTime.toUnix & "\nguid=" & it.guid & "\npos=" & $it.feedPos &
               "\ngeo=" & $it.hasGeo & " " & $it.geoLat & " " & $it.geoLon & "\ncats=" & it.categories.join("|") &
               "\nauthor=" & it.author & "\nhtml=" & $it.html.len & ":" & it.html & "\nkey=" & itemKey(it) & "\n"
  writeFile(outPath, text)
  echo "wrote ", outPath

proc main() =
  if paramCount() < 2: quit "usage: parsebench fetch|bench|par|dump <corpusDir> ..."
  let dir = paramStr(2)
  case paramStr(1)
  of "fetch": fetchCorpus(dir, (if paramCount() >= 3: paramStr(3) else: "feeds.opml"),
                          (if paramCount() >= 4: parseInt(paramStr(4)) else: 20))
  of "bench": bench(dir, if paramCount() >= 3: parseInt(paramStr(3)) else: 10)
  of "par": parBench(dir, if paramCount() >= 3: parseInt(paramStr(3)) else: 4)
  of "dump": dump(dir, paramStr(3))
  else: quit "unknown mode " & paramStr(1)

main()
