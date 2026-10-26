## Tests that close coverage gaps: status branches of the fetch pipeline, the
## notify callback, checkFeed, the umbrella module, XML repair corner cases,
## UTF-16 surrogates and the page-image fallbacks.

import unittest2
import std/[tables, sets, os, times, monotimes, strutils, unicode, atomics]
import feedcore
import testserver

let port = startServer()
let base = "http://127.0.0.1:" & $port

proc policy(): FetchPolicy =
  FetchPolicy(timeoutSec: 5, maxItemsPerFeed: 10, maxAgeSeconds: 0, bypassSchedule: true,
              bypassDisabled: true, notFoundThreshold: 2, baseIntervalSec: 900,
              userAgent: "Cov/1.0", proxy: "", maxWorkers: 2)

proc collect(notify: NotifyProc = nil, context = 0, urls: seq[string]): Table[string, FeedResult] =
  check fetchAllAsync(urls, initTable[string, FeedState](), initHashSet[string](), policy(), notify, context)
  let until = getMonoTime() + initDuration(seconds = 15)
  while getMonoTime() < until:
    let polled = pollResults()
    if polled.ready:
      for feedResult in polled.results: result[feedResult.url] = feedResult
      return
    sleep(20)
  fail()

proc rss(items: string): string =
  "<?xml version=\"1.0\"?><rss version=\"2.0\" xmlns:content=\"http://purl.org/rss/1.0/modules/content/\">" &
  "<channel><title>T</title><link>http://x/</link><description>d</description>" & items & "</channel></rss>"

suite "fetch: remaining status branches":
  test "an unexpected status (418) is an error at the base interval":
    let url = base & "/418"
    let fetched = collect(urls = @[url])[url]
    check not fetched.ok
    check fetched.error == "HTTP 418"
    check fetched.newState.consecutiveErrorCount == 1
    check fetched.newState.nextEligibleCheck - fetched.newState.lastCheckedAt == initDuration(seconds = 900)

  test "410 counts like 404 and disables the feed at the threshold":
    let url = base & "/410"
    let fetched = collect(urls = @[url])[url]
    check fetched.error == "HTTP 410"
    check fetched.newState.consecutive404Count == 1
    check not fetched.newState.disabled
    var states = initTable[string, FeedState]()
    states[url] = fetched.newState
    check fetchAllAsync(@[url], states, initHashSet[string](), policy())
    let until = getMonoTime() + initDuration(seconds = 15)
    while getMonoTime() < until:
      let again = pollResults()
      if again.ready:
        check again.results[0].newState.consecutive404Count == 2
        check again.results[0].newState.disabled
        break
      sleep(20)

  test "a Retry-After date far in the future is capped at the error maximum":
    let url = base & "/retrydate"
    let fetched = collect(urls = @[url])[url]
    check not fetched.ok
    check fetched.newState.nextEligibleCheck - fetched.newState.lastCheckedAt == initDuration(seconds = MaxErrorBackoffSec)

  test "a JSON Feed is fetched, parsed and stamped like an RSS feed":
    let url = base & "/feed.json"
    let fetched = collect(urls = @[url])[url]
    check fetched.ok
    check fetched.items.len == 1
    check fetched.items[0].title == "Schön"
    check fetched.items[0].feedTitle == "JSON Channel"
    check fetched.items[0].feedUrl == url
    check checkFeed(url, 5, "Cov/1.0", "").title == "JSON Channel"

  test "a Retry-After in seconds is honoured when above the interval":
    let url = base & "/429"
    let fetched = collect(urls = @[url])[url]
    check not fetched.ok
    # 120 s < the 900 s interval, so the interval is the floor
    check fetched.newState.nextEligibleCheck - fetched.newState.lastCheckedAt == initDuration(seconds = 900)

var notifiedWith: Atomic[int]

proc onNotify(context: int) {.nimcall, gcsafe.} =
  notifiedWith.store(context)

suite "fetch: notification and one-off check":
  test "notify is called with its context once results are waiting":
    notifiedWith.store(0)
    let url = base & "/ok.rss"
    discard collect(onNotify, 4242, @[url])
    check notifiedWith.load() == 4242

  test "a second fetch is refused until the first one's results were collected":
    let url = base & "/ok.rss"
    check fetchAllAsync(@[url], initTable[string, FeedState](), initHashSet[string](), policy())
    check not fetchAllAsync(@[url], initTable[string, FeedState](), initHashSet[string](), policy())
    let until = getMonoTime() + initDuration(seconds = 15)
    while getMonoTime() < until:
      if pollResults().ready: break
      sleep(20)

  test "a due-less cycle still answers with an empty result":
    var states = initTable[string, FeedState]()
    let url = base & "/ok.rss"
    states[url] = defaultFeedState()
    states[url].nextEligibleCheck = getTime() + initDuration(hours = 5)
    var fetchPolicy = policy()
    fetchPolicy.bypassSchedule = false
    check fetchAllAsync(@[url], states, initHashSet[string](), fetchPolicy)
    let until = getMonoTime() + initDuration(seconds = 15)
    var answered = false
    while getMonoTime() < until:
      let polled = pollResults()
      if polled.ready:
        check polled.results.len == 0
        answered = true
        break
      sleep(20)
    check answered

  test "checkFeed reports OK with the channel title":
    let checked = checkFeed(base & "/ok.rss", 5, "Cov/1.0", "")
    check checked.status == "OK"
    check checked.title == "Test Channel"

  test "checkFeed names an HTTP status, a non-feed and a refused connection":
    check checkFeed(base & "/nothing-here", 5, "Cov/1.0", "").status.startsWith("404")
    check checkFeed(base & "/bad.xml", 5, "Cov/1.0", "").status == "Not a valid feed"
    check checkFeed("http://127.0.0.1:1/x", 2, "Cov/1.0", "").status == "Connection failed"

suite "umbrella module and app data paths":
  test "appDataFile lives in the per-app directory under the config dir":
    check appDataDir("feedcoretest") == getConfigDir() / "feedcoretest"
    check appDataFile("feedcoretest", "seen.json") == getConfigDir() / "feedcoretest" / "seen.json"

suite "XML repair (preRepairXml)":
  test "numeric references and the five XML entities are kept":
    check preRepairXml("&#65; &#x41; &#X41; &amp; &lt; &gt; &quot; &apos;") == "&#65; &#x41; &#X41; &amp; &lt; &gt; &quot; &apos;"

  test "a bare ampersand, an unknown or malformed reference is escaped":
    check preRepairXml("AT&T") == "AT&amp;T"
    check preRepairXml("&#xZZ; &#; &#x; &foo; &") == "&amp;#xZZ; &amp;#; &amp;#x; &amp;foo; &amp;"
    check preRepairXml("a & b &") == "a &amp; b &amp;"

  test "a leading UTF-8 BOM is dropped":
    check preRepairXml("\xEF\xBB\xBF<a/>") == "<a/>"

  test "an unterminated CDATA section is copied through":
    check preRepairXml("<![CDATA[a & b") == "<![CDATA[a & b"

  test "ampersands inside CDATA stay, the ones between sections are escaped":
    check preRepairXml("x & <![CDATA[a & b]]> & <![CDATA[&]]>&amp;") ==
          "x &amp; <![CDATA[a & b]]> &amp; <![CDATA[&]]>&amp;"

  test "a JSON Feed behind a UTF-8 BOM and whitespace is recognised":
    let parsed = parseFeedBody("\xEF\xBB\xBF \n{\"version\": \"https://jsonfeed.org/version/1.1\", \"title\": \"T\"," &
                               " \"items\": [{\"id\": \"1\", \"title\": \"A\"}]}", 10, 0)
    check parsed.ok
    check parsed.items.len == 1

  test "named zones and fractional seconds parse as before":
    check parsePublished("2024-01-01T12:00:00.123Z").toUnix() == 1704110400
    check parsePublished("2024-01-01T12:00:00.5+01:00").toUnix() == 1704106800
    check parsePublished("Mon, 01 Jan 2024 08:00:00 EDT").toUnix() == 1704110400
    check parsePublished("Mon, 01 Jan 2024 12:00:00 +0000").toUnix() == 1704110400
    check parsePublished("not a date").toUnix() == 0

  test "parseFeedBody names each failure kind":
    check parseFeedBody("<a><b>", 10, 0).error.startsWith("invalid XML")
    check parseFeedBody("<rss><channel><title>t</title></channel></rss>", 10, 0).error.startsWith("malformed RSS")
    check parseFeedBody("<feed><title>t</title></feed>", 10, 0).error.startsWith("malformed Atom")
    check parseFeedBody("<opml/>", 10, 0).error.startsWith("unrecognized feed format")

suite "full content cut":
  test "an over-long body is cut on a UTF-8 boundary":
    let text = "a" & "ä".repeat(1000)   # byte 1200 falls inside a two-byte character
    let parsed = parseFeed(rss("<item><title>x</title><link>http://x/c</link><content:encoded>" & text &
                          "</content:encoded></item>"))
    check parsed.ok
    check parsed.items[0].body.len <= MaxBodyBytes
    check parsed.items[0].body.len > MaxBodyBytes - 4
    check validateUtf8(parsed.items[0].body) == -1

suite "charset: UTF-16":
  test "a surrogate pair becomes one 4-byte character":
    check transcodeToUtf8("\x3D\xD8\x00\xDE", "utf-16le") == "😀"
    check transcodeToUtf8("\xD8\x3D\xDE\x00", "utf-16be") == "😀"

  test "a lone or broken surrogate, or an odd byte count, passes the bytes through":
    check transcodeToUtf8("\x3D\xD8\x41\x00", "utf-16le") == "\x3D\xD8\x41\x00"   # high surrogate, no low one
    check transcodeToUtf8("\x00\xDE", "utf-16le") == "\x00\xDE"                   # low surrogate first
    check transcodeToUtf8("\x41\x00\x42", "utf-16le") == "\x41\x00\x42"           # odd length

suite "sanitiser corners":
  test "an unterminated tag after letters is kept as text":
    check sanitizeToPlainText("x <b no end") == "x <b no end"

  test "a doctype or processing instruction is dropped as markup":
    check sanitizeToPlainText("<!DOCTYPE html>hello<?php x ?>") == "hello"

suite "page image fallbacks":
  const page = "http://site.example/a/b.html"

  test "link rel=image_src is used when no meta image exists":
    check findPageImage("""<head><link rel="image_src" href="http://cdn.x/l.jpg"></head>""", page) == "http://cdn.x/l.jpg"

  test "a relative image URL is resolved against the page":
    check findPageImage("""<head><meta property="og:image" content="/img/c.jpg"></head>""", page) ==
          "http://site.example/img/c.jpg"

  test "nothing usable yields an empty string":
    check findPageImage("<head><title>t</title></head>", page) == ""
    check findPageImage("""<head><meta property="og:image" content="javascript:x"></head>""", page) == ""
    check findPageImage("<head><meta property=\"og:image\" content=\"x", page) == ""   # unterminated tag
    check findPageImage("<head><link rel=\"image_src\" href=\"x", page) == ""
    check findPageImage("<head><link rel=\"stylesheet\" href=\"s.css\"></head>", page) == ""
