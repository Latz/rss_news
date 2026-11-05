## End-to-end fetch pipeline against a local HTTP server: WinHTTP, redirects,
## compression, charsets, conditional requests, error statuses, the worker
## threads of fetchAllAsync, and the feed manager's checkFeed.

import unittest2
import std/[tables, sets, os, times, monotimes, strutils]
import feedcore/[types, fetcher]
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
    let r = pollResults()
    if r.ready:
      for fr in r.results: result[fr.url] = fr
      return
    sleep(20)
  fail()

suite "fetch: statuses and parsing through WinHTTP":
  test "an RSS feed is fetched, parsed and stamped":
    let url = base & "/ok.rss"
    let r = fetchAll(@[url])[url]
    check r.ok and not r.notModified
    check r.items.len == 2
    check r.items[0].feedTitle == "Test Channel"
    check r.items[0].feedUrl == url
    check r.newState.lastStatus == 200
    check r.newState.consecutiveErrorCount == 0

  test "an Atom feed works too":
    let url = base & "/atom.xml"
    let r = fetchAll(@[url])[url]
    check r.ok and r.items.len == 1 and r.items[0].feedTitle == "Atom Channel"

  test "gzip-compressed bodies are decompressed":
    let url = base & "/gz.rss"
    let r = fetchAll(@[url])[url]
    check r.ok and r.items.len == 2

  test "a latin-1 feed is transcoded to UTF-8":
    let url = base & "/latin1.rss"
    let r = fetchAll(@[url])[url]
    check r.ok and r.items.len == 1
    check r.items[0].title == "Sch\xc3\xb6ne Welt"     # "Schöne Welt" in UTF-8
    check r.items[0].feedTitle == "Caf\xc3\xa9"

  test "redirects are followed":
    let url = base & "/redirect"
    let r = fetchAll(@[url])[url]
    check r.ok and r.items.len == 2

  test "404 is an error with a 404 count":
    let url = base & "/missing"
    let r = fetchAll(@[url])[url]
    check not r.ok and r.error == "HTTP 404"
    check r.newState.lastStatus == 404 and r.newState.consecutive404Count == 1

  test "a 404 that repeats up to the threshold disables the feed":
    let url = base & "/missing2"
    var st = initTable[string, FeedState]()
    st[url] = FeedState(consecutive404Count: 2)
    let r = fetchAll(@[url], st)[url]
    check r.newState.disabled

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
    let r = fetchAll(@[url])[url]
    check not r.ok and r.newState.consecutiveErrorCount == 1

  test "a feed without items is fine but empty":
    let url = base & "/empty.rss"
    let r = fetchAll(@[url])[url]
    check r.ok and r.items.len == 0

  test "an unreachable server is an error result, not a crash":
    let url = "http://127.0.0.1:1/never"
    let r = fetchAll(@[url])[url]
    check not r.ok and r.error.len > 0 and r.newState.consecutiveErrorCount == 1

suite "fetch: conditional requests and policy":
  test "the ETag is stored, sent back, and a 304 yields notModified":
    let url = base & "/etag.rss"
    let first = fetchAll(@[url])[url]
    check first.ok and first.newState.etag == "\"v1\""
    var st = initTable[string, FeedState]()
    st[url] = first.newState
    let second = fetchAll(@[url], st)[url]
    check second.ok and second.notModified and second.items.len == 0
    check second.newState.consecutiveNoChangeCount == 1

  test "the configured User-Agent is sent":
    discard fetchAll(@[base & "/ok.rss"], p = policy(userAgent = "MyAgent/7.5"))
    check lastUserAgent() == "MyAgent/7.5"
    discard fetchAll(@[base & "/ok.rss"], p = policy(userAgent = ""))
    check lastUserAgent().startsWith(DefaultUserAgent)        # empty falls back to the default

  test "feeds that are not due are skipped entirely":
    let url = base & "/ok.rss"
    var p = policy()
    p.bypassSchedule = false
    var st = initTable[string, FeedState]()
    st[url] = FeedState(nextEligibleCheck: getTime() + initDuration(minutes = 10))
    let before = hits("/ok.rss")
    let res = fetchAll(@[url], st, p)
    check url notin res
    check hits("/ok.rss") == before

  test "several feeds fetch in parallel workers and all report back":
    var urls: seq[string]
    for i in 0 ..< 6: urls.add(base & "/ok.rss?n=" & $i)   # 6 URLs, one host -> one group, results still complete
    let res = fetchAll(urls, p = policy(workers = 4))
    check res.len == 6
    for u in urls: check res[u].ok

  test "a second cycle can start once the first one's results were collected":
    discard fetchAll(@[base & "/ok.rss"])
    let r = fetchAll(@[base & "/atom.xml"])
    check r.len == 1

  test "a cycle started while another is still pending is refused":
    check fetchAllAsync(@[base & "/ok.rss"], initTable[string, FeedState](),
                        initHashSet[string](), policy())
    check not fetchAllAsync(@[base & "/ok.rss"], initTable[string, FeedState](),
                            initHashSet[string](), policy())
    let until = getMonoTime() + initDuration(seconds = 15)
    while getMonoTime() < until and not pollResults().ready: sleep(20)

suite "fetch: checkFeed (feed manager test button)":
  test "OK feed reports OK and its channel title":
    let r = checkFeed(base & "/ok.rss", 5, "Flow/1.0", "")
    check r.status == "OK" and r.title == "Test Channel"

  test "HTTP errors are named":
    check checkFeed(base & "/missing", 5, "x", "").status == "404 Not Found"
    check checkFeed(base & "/500", 5, "x", "").status == "500 Internal Server Error"

  test "a page that is not a feed":
    check checkFeed(base & "/bad.xml", 5, "x", "").status == "Not a valid feed"

  test "a feed without items is OK without a title":
    let r = checkFeed(base & "/empty.rss", 5, "x", "")
    check r.status == "OK" and r.title == ""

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
    let r = fetchAll(@[url], p = policy(proxy = "127.0.0.1:" & $port))[url]
    check r.ok and r.items.len == 2


suite "fetch: server-requested poll interval and response size":
  proc waitSec(r: FeedResult): int = int((r.newState.nextEligibleCheck - r.newState.lastCheckedAt).inSeconds)

  test "an RSS <ttl> lengthens the interval":
    let r = fetchAll(@[base & "/ttl.rss"])[base & "/ttl.rss"]
    check r.ok and r.newState.serverHintSec == MaxServerHintSec
    check waitSec(r) == MaxServerHintSec

  test "Cache-Control max-age lengthens the interval and survives a 304":
    let url = base & "/cc.rss"
    let first = fetchAll(@[url])[url]
    check first.newState.serverHintSec == MaxServerHintSec and waitSec(first) == MaxServerHintSec
    var states = initTable[string, FeedState]()
    states[url] = first.newState
    let second = fetchAll(@[url], states)[url]
    check second.notModified and second.newState.serverHintSec == MaxServerHintSec
    check waitSec(second) >= MaxServerHintSec

  test "no-cache ignores max-age; a feed without hints keeps the base interval":
    let nc = fetchAll(@[base & "/nocache.rss"])[base & "/nocache.rss"]
    check nc.newState.serverHintSec == 0 and waitSec(nc) == 900

  test "a response over the size cap is an error, not buffered":
    let url = base & "/huge.rss"
    let r = fetchAll(@[url])[url]
    check not r.ok
    check "too large" in r.error
    check r.newState.consecutiveErrorCount == 1

suite "fetchschedule: serverIntervalHint / feedTtlMinutes":
  test "header and ttl parsing":
    let now = getTime()
    var h = initTable[string, string]()
    check serverIntervalHint(h, 0, now) == 0
    check serverIntervalHint(h, 10, now) == 600
    h["cache-control"] = "max-age=600"
    check serverIntervalHint(h, 5, now) == 600
    h["cache-control"] = "max-age=999999"
    check serverIntervalHint(h, 0, now) == MaxServerHintSec
    h["cache-control"] = "max-age=abc"
    check serverIntervalHint(h, 0, now) == 0
    h.del("cache-control")
    h["expires"] = (now + initDuration(minutes = 10)).utc.format("ddd, dd MMM yyyy HH:mm:ss 'GMT'")
    check serverIntervalHint(h, 0, now) in 590 .. 600
    h["expires"] = "0"
    check serverIntervalHint(h, 0, now) == 0
  test "feedTtlMinutes only reads the channel's ttl":
    check feedTtlMinutes("<rss><channel><title>t</title><ttl> 90 </ttl><item/></channel></rss>") == 90
    check feedTtlMinutes("<rss><channel><item><ttl>5</ttl></item></channel></rss>") == 0
    check feedTtlMinutes("<rss><channel><ttl>x</ttl></channel></rss>") == 0
    check feedTtlMinutes("<rss><channel><ttl>-3</ttl></channel></rss>") == 0
    check feedTtlMinutes("") == 0

suite "fetch: permanent redirects and jitter":
  test "a 301 is remembered and asked for directly next time":
    let url = base & "/moved"
    let first = fetchAll(@[url])[url]
    check first.ok and first.items.len == 2
    check first.items[0].feedUrl == url
    check first.newState.redirectUrl == base & "/ok.rss"
    var states = initTable[string, FeedState]()
    states[url] = first.newState
    let before = hits("/moved")
    let second = fetchAll(@[url], states)[url]
    check second.ok
    check hits("/moved") == before          # the old URL was not asked again
    check second.newState.redirectUrl == base & "/ok.rss"

  test "a temporary redirect (302) is not remembered, nor is a chain that turns temporary first":
    let temp = fetchAll(@[base & "/redirect"])[base & "/redirect"]
    check temp.ok and temp.newState.redirectUrl == ""
    let url = base & "/moved-twice"
    let chain = fetchAll(@[url])[url]
    check chain.ok and chain.newState.redirectUrl == base & "/redirect"

  test "withJitter stays within the percentage and is reproducible":
    let now = getTime()
    let next = now + initDuration(seconds = 1000)
    check withJitter(next, now, 0, 1) == next
    for seed in 1'i64 .. 50:
      let moved = withJitter(next, now, 10, seed)
      check (moved - now).inSeconds in 900 .. 1100
      check moved == withJitter(next, now, 10, seed)
    var spread = initHashSet[int64]()
    for seed in 1'i64 .. 50: spread.incl (withJitter(next, now, 10, seed) - now).inSeconds
    check spread.len > 10

  test "the fetcher applies policy.jitterPercent to the next check":
    let url = base & "/ok.rss"
    var p = policy()
    p.jitterPercent = 10
    var waits = initHashSet[int]()
    for i in 1 .. 6:
      let r = fetchAll(@[url], p = p)[url]
      let wait = int((r.newState.nextEligibleCheck - r.newState.lastCheckedAt).inSeconds)
      check wait in 810 .. 990
      waits.incl wait
      sleep(1100)                           # the seed includes the cycle's second
    check waits.len > 1

suite "fetch: body hash":
  test "an identical 200 body is answered like a 304 without parsing":
    let url = base & "/ok.rss"          # no ETag: every poll is a full 200
    let first = fetchAll(@[url])[url]
    check first.ok and not first.notModified and first.items.len == 2
    check first.newState.bodyHash != 0
    var st = initTable[string, FeedState]()
    st[url] = first.newState
    let second = fetchAll(@[url], st)[url]
    check second.ok and second.notModified and second.items.len == 0
    check second.newState.consecutiveNoChangeCount == 1
    check second.newState.bodyHash == first.newState.bodyHash
    check second.newState.lastStatus == 200
    check second.newState.lastSuccessAt >= first.newState.lastSuccessAt
  test "a different body, or a changed item cap, is parsed again":
    let url = base & "/ok.rss"
    let first = fetchAll(@[url])[url]
    var st = initTable[string, FeedState]()
    st[url] = first.newState
    var other = st
    other[url].bodyHash = first.newState.bodyHash xor 1
    check not fetchAll(@[url], other)[url].notModified
    var capped = policy()
    capped.maxItemsPerFeed = 1
    let again = fetchAll(@[url], st, capped)[url]
    check not again.notModified and again.items.len == 1
  test "a feed that failed to parse keeps no hash":
    let url = base & "/bad.xml"
    let r = fetchAll(@[url])[url]
    check not r.ok and r.newState.bodyHash == 0

stopServer()
