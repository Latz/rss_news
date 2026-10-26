## StoryArc's own fetching (feedcore fetcher behind ownfetch.nim) against feedcore's test server.
## Run: nim c -r tests/test_fetch.nim   (from StoryArc/Windows)
import std/[os, strutils, tables]
import testserver
import model, ownfetch

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

let root = getTempDir() / "storyarc_fetch_test_" & $getCurrentProcessId()
removeDir(root)
createDir(root)
putEnv("STORYARC_DIR", root)      # appDir(): feedstate.json lives here

let port = startServer(defaultRoutes())
let good = "http://127.0.0.1:" & $port & "/etag.rss"
let missing = "http://127.0.0.1:" & $port & "/nothing-here.rss"
let urls = @[missing, good]       # the working feed is index 1: `feed` must follow the position in the list

proc cycle(): CycleResult =
  startFetch(0, urls)
  check fetchRunning, "a cycle is running after startFetch"
  for _ in 0 ..< 300:
    result = collect(urls)
    if result.ready: return
    sleep(50)
  check false, "the cycle finishes"

block:
  let cycleResult = cycle()
  check cycleResult.ready and not fetchRunning, "first cycle done"
  check cycleResult.articles.len == 2, "both items of the feed arrive, got " & $cycleResult.articles.len
  for article in cycleResult.articles:
    check article.feed == 1 and article.parent == -1 and article.link.startsWith("http://x.example/") and article.ts > 0,
          "article fields: feed index, no parent, link, time"
  check cycleResult.failed == 1 and cycleResult.firstError.contains("nothing-here"), "the missing feed is reported: " & cycleResult.firstError
  check hits("/etag.rss") == 1, "one request for the feed"
  check fileExists(root / "feedstate.json"), "per-feed state is saved"

block:
  let cycleResult = cycle()
  check cycleResult.ready, "second cycle done"
  check cycleResult.articles.len == 0, "unchanged feed answers 304: no articles, got " & $cycleResult.articles.len
  check cycleResult.failed == 1, "the missing feed still fails"
  check hits("/etag.rss") == 2, "conditional request was made"

stopServer()
try: removeDir(root)
except OSError: discard
if failures == 0: echo "test_fetch: all ok" else: quit(1)
