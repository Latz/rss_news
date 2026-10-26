## End-to-end fetch pipeline against a local HTTP server: WinHTTP, redirects,
## compression, charsets, conditional requests, error statuses, the worker
## threads of fetchAllAsync, and the feed manager's checkFeed.

import std/[unittest, tables, sets, os, times, monotimes, strutils]
import infodrift/[model, fetcher]
import testserver

let port = startServer()
let base = "http://127.0.0.1:" & $port

proc policy(userAgent = "Flow/1.0", proxy = "", workers = 2): FetchPolicy =
  FetchPolicy(timeoutSec: 5, maxItemsPerFeed: 10, maxAgeSeconds: 0, bypassSchedule: true,
              bypassDisabled: true, notFoundThreshold: 3, baseIntervalSec: 900,
              userAgent: userAgent, proxy: proxy, maxWorkers: workers)

proc fetchAll(urls: seq[string], states = initTable[string, FeedState](),
              p = policy()): Table[string, FeedResult] =
  ## Runs one fetch cycle and waits for it.
  check fetchAllAsync(urls, states, initHashSet[string](), p)
  let until = getMonoTime() + initDuration(seconds = 15)
  while getMonoTime() < until:
    let polled = pollResults()
    if polled.ready:
      for feedResult in polled.results: result[feedResult.url] = feedResult
      return
    sleep(20)
  fail()

suite "fetch: statuses and parsing through WinHTTP":
  test "an RSS feed is fetched, parsed and stamped":
    let url = base & "/ok.rss"
    let fetched = fetchAll(@[url])[url]
    check fetched.ok and not fetched.notModified
    check fetched.items.len == 2
    check fetched.items[0].feedTitle == "Test Channel"
    check fetched.items[0].feedUrl == url
    check fetched.newState.lastStatus == 200
    check fetched.newState.consecutiveErrorCount == 0

  test "an Atom feed works too":
    let url = base & "/atom.xml"
    let fetched = fetchAll(@[url])[url]
    check fetched.ok and fetched.items.len == 1 and fetched.items[0].feedTitle == "Atom Channel"

  test "gzip-compressed bodies are decompressed":
    let url = base & "/gz.rss"
    let fetched = fetchAll(@[url])[url]
    check fetched.ok and fetched.items.len == 2

  test "a latin-1 feed is transcoded to UTF-8":
    let url = base & "/latin1.rss"
    let fetched = fetchAll(@[url])[url]
    check fetched.ok and fetched.items.len == 1
    check fetched.items[0].title == "Sch\xc3\xb6ne Welt"     # "Schöne Welt" in UTF-8
    check fetched.items[0].feedTitle == "Caf\xc3\xa9"

  test "redirects are followed":
    let url = base & "/redirect"
    let fetched = fetchAll(@[url])[url]
    check fetched.ok and fetched.items.len == 2

  test "404 is an error with a 404 count":
    let url = base & "/missing"
    let fetched = fetchAll(@[url])[url]
    check not fetched.ok and fetched.error == "HTTP 404"
    check fetched.newState.lastStatus == 404 and fetched.newState.consecutive404Count == 1

  test "a 404 that repeats up to the threshold disables the feed":
    let url = base & "/missing2"
    var states = initTable[string, FeedState]()
    states[url] = FeedState(consecutive404Count: 2)
    let fetched = fetchAll(@[url], states)[url]
    check fetched.newState.disabled

  test "500 and 429 back off":
    let u500 = base & "/500"
    let u429 = base & "/429"
    let res = fetchAll(@[u500, u429])
    check not res[u500].ok and res[u500].error == "HTTP 500"
    check res[u500].newState.consecutiveErrorCount == 1
    check not res[u429].ok and res[u429].error == "HTTP 429"
    check res[u429].newState.nextEligibleCheck > getTime() + initDuration(seconds = 60)   # honours Retry-After

  test "HTML instead of a feed is reported as a parse error":
    let url = base & "/bad.xml"
    let fetched = fetchAll(@[url])[url]
    check not fetched.ok and fetched.newState.consecutiveErrorCount == 1

  test "a feed without items is fine but empty":
    let url = base & "/empty.rss"
    let fetched = fetchAll(@[url])[url]
    check fetched.ok and fetched.items.len == 0

  test "an unreachable server is an error result, not a crash":
    let url = "http://127.0.0.1:1/never"
    let fetched = fetchAll(@[url])[url]
    check not fetched.ok and fetched.error.len > 0 and fetched.newState.consecutiveErrorCount == 1

suite "fetch: conditional requests and policy":
  test "the ETag is stored, sent back, and a 304 yields notModified":
    let url = base & "/etag.rss"
    let first = fetchAll(@[url])[url]
    check first.ok and first.newState.etag == "\"v1\""
    var states = initTable[string, FeedState]()
    states[url] = first.newState
    let second = fetchAll(@[url], states)[url]
    check second.ok and second.notModified and second.items.len == 0
    check second.newState.consecutiveNoChangeCount == 1

  test "the configured User-Agent is sent":
    discard fetchAll(@[base & "/ok.rss"], p = policy(userAgent = "MyAgent/7.5"))
    check lastUserAgent() == "MyAgent/7.5"
    discard fetchAll(@[base & "/ok.rss"], p = policy(userAgent = ""))
    check lastUserAgent().startsWith("InfoDrift/")        # empty falls back to the default

  test "feeds that are not due are skipped entirely":
    let url = base & "/ok.rss"
    var fetchPolicy = policy()
    fetchPolicy.bypassSchedule = false
    var states = initTable[string, FeedState]()
    states[url] = FeedState(nextEligibleCheck: getTime() + initDuration(hours = 1))
    let before = hits("/ok.rss")
    let res = fetchAll(@[url], states, fetchPolicy)
    check url notin res
    check hits("/ok.rss") == before

  test "several feeds fetch in parallel workers and all report back":
    var urls: seq[string]
    for i in 0 ..< 6: urls.add(base & "/ok.rss?n=" & $i)   # 6 URLs, one host -> one group, results still complete
    let res = fetchAll(urls, p = policy(workers = 4))
    check res.len == 6
    for feedUrl in urls: check res[feedUrl].ok

  test "a second cycle can start once the first one's results were collected":
    discard fetchAll(@[base & "/ok.rss"])
    let fetched = fetchAll(@[base & "/atom.xml"])
    check fetched.len == 1

  test "a cycle started while another is still pending is refused":
    check fetchAllAsync(@[base & "/ok.rss"], initTable[string, FeedState](),
                        initHashSet[string](), policy())
    check not fetchAllAsync(@[base & "/ok.rss"], initTable[string, FeedState](),
                            initHashSet[string](), policy())
    let until = getMonoTime() + initDuration(seconds = 15)
    while getMonoTime() < until and not pollResults().ready: sleep(20)

suite "fetch: checkFeed (feed manager test button)":
  test "OK feed reports OK and its channel title":
    let checked = checkFeed(base & "/ok.rss", 5, "Flow/1.0", "")
    check checked.status == "OK" and checked.title == "Test Channel"

  test "HTTP errors are named":
    check checkFeed(base & "/missing", 5, "x", "").status == "404 Not Found"
    check checkFeed(base & "/500", 5, "x", "").status == "500 Internal Server Error"

  test "a page that is not a feed":
    check checkFeed(base & "/bad.xml", 5, "x", "").status == "Not a valid feed"

  test "a feed without items is OK without a title":
    let checked = checkFeed(base & "/empty.rss", 5, "x", "")
    check checked.status == "OK" and checked.title == ""

  test "connection failures are reported plainly":
    check checkFeed("http://127.0.0.1:1/x", 3, "x", "").status == "Connection failed"

  test "a proxy that does not exist makes the request fail":
    check checkFeed("http://feeds.test.invalid/ok.rss", 3, "x", "127.0.0.1:1").status == "Connection failed"

  test "without a proxy the unresolvable host fails, with the proxy setting it is served":
    let url = "http://feeds.test.invalid/ok.rss"
    check checkFeed(url, 3, "x", "").status == "Connection failed"
    check checkFeed(url, 5, "x", "127.0.0.1:" & $port).status == "OK"        # our server acts as the proxy

  test "a proxy written as a URL is accepted":
    check checkFeed("http://feeds.test.invalid/ok.rss", 5, "x", "http://127.0.0.1:" & $port & "/").status == "OK"

  test "fetchAllAsync uses the policy's proxy":
    let url = "http://feeds.test.invalid/ok.rss"
    let fetched = fetchAll(@[url], p = policy(proxy = "127.0.0.1:" & $port))[url]
    check fetched.ok and fetched.items.len == 2

stopServer()
