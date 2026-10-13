## Fetches every feed of an OPML file with feedcore and writes the ones that
## fail to a Markdown report.
##
##   nim c -r -d:release -d:ssl tools/testopml.nim \
##       [feeds.opml] [failed.md] [timeoutSec]
##
## (see tools/nim.cfg for the path settings). Failures are split into feeds that
## answered but could not be parsed and feeds that could not be fetched at all.

import std/[os, tables, sets, strutils, times, monotimes, xmlparser, xmltree, streams, algorithm]
import feedcore

type Feed = object
  title, url: string

proc loadOpml(path: string): seq[Feed] =
  let root = parseXML(newStringStream(preRepairXml(readFile(path))))
  var seen = initHashSet[string]()
  for outline in root.findAll("outline"):
    let url = outline.attr("xmlUrl").strip()
    if url.len == 0 or url in seen: continue
    seen.incl url
    let title = if outline.attr("title").len > 0: outline.attr("title") else: outline.attr("text")
    result.add Feed(title: title, url: url)

proc mdCell(text: string): string =
  text.replace("|", "\\|").replace("\n", " ").strip()

proc main() =
  let opml = if paramCount() >= 1: paramStr(1) else: "feeds.opml"
  let report = if paramCount() >= 2: paramStr(2) else: "failed.md"
  let timeoutSec = if paramCount() >= 3: parseInt(paramStr(3)) else: 20

  let feeds = loadOpml(opml)
  var titles = initTable[string, string]()
  var urls: seq[string]
  for feed in feeds:
    titles[feed.url] = feed.title
    urls.add feed.url
  echo "Testing ", urls.len, " feeds from ", opml, " (timeout ", timeoutSec, " s) ..."

  let policy = FetchPolicy(timeoutSec: timeoutSec, maxItemsPerFeed: 0, maxAgeSeconds: 0,
                           bypassSchedule: true, bypassDisabled: true, notFoundThreshold: 1,
                           baseIntervalSec: 900, userAgent: DefaultUserAgent, proxy: "", maxWorkers: 16)
  let started = getMonoTime()
  doAssert fetchAllAsync(urls, initTable[string, FeedState](), initHashSet[string](), policy)
  var results: seq[FeedResult]
  while true:
    let polled = pollResults()
    if polled.ready:
      results = polled.results
      break
    sleep(200)
  let seconds = (getMonoTime() - started).inSeconds

  var unparsable, unreachable: seq[(string, string, string)]  # title, url, reason
  var okCount, emptyCount = 0
  for r in results:
    if r.ok:
      inc okCount
      if r.items.len == 0: inc emptyCount
    elif r.error.startsWith("HTTP ") or r.error.contains("could not be opened") or r.error.len == 0 or
         r.newState.lastStatus == 0:
      unreachable.add((titles.getOrDefault(r.url, r.url), r.url, r.error))
    else:
      unparsable.add((titles.getOrDefault(r.url, r.url), r.url, r.error))
  proc byTitle(a, b: (string, string, string)): int = cmp(a[0].toLowerAscii(), b[0].toLowerAscii())
  unparsable.sort(byTitle)
  unreachable.sort(byTitle)

  var md = "# Failed feeds\n\n"
  md.add "Source: `" & opml & "`, tested " & now().format("yyyy-MM-dd HH:mm") & " with feedcore (" &
         $seconds & " s).\n\n"
  md.add "| Feeds | OK | Unparsable | Unreachable / HTTP error |\n|---|---|---|---|\n"
  md.add "| " & $results.len & " | " & $okCount & " (" & $emptyCount & " without items) | " &
         $unparsable.len & " | " & $unreachable.len & " |\n\n"
  proc section(title, blurb: string, rows: seq[(string, string, string)]): string =
    result = "## " & title & " (" & $rows.len & ")\n\n" & blurb & "\n\n"
    if rows.len == 0: return result & "_none_\n\n"
    result.add "| Feed | URL | Reason |\n|---|---|---|\n"
    for (name, url, reason) in rows:
      result.add "| " & mdCell(name) & " | " & mdCell(url) & " | " & mdCell(reason) & " |\n"
    result.add "\n"
  md.add section("Not parsable",
                 "The server answered with HTTP 200, but the body is not a usable RSS/Atom feed.", unparsable)
  md.add section("Not reachable",
                 "No usable answer: HTTP error status, DNS/connect/TLS failure or timeout.", unreachable)
  writeFile(report, md)
  echo "OK ", okCount, ", unparsable ", unparsable.len, ", unreachable ", unreachable.len,
       " -> ", report

main()
