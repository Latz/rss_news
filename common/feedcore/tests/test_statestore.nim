import unittest2
import std/[os, times, tables, strformat]
import feedcore/[types, statestore, atomicwrite, fetchschedule]

var counter = 0
proc tempPath(name: string): string =
  inc counter
  getTempDir() / &"feedcore_test_{name}_{counter}.json"

template withTempFile(path: untyped, name: string, body: untyped) =
  let path = tempPath(name)
  try:
    body
  finally:
    if fileExists(path): removeFile(path)

suite "types.defaultFeedState":
  test "a brand-new feed is always due":
    let st = defaultFeedState()
    check st.nextEligibleCheck == fromUnix(0)
    check st.disabled == false
    check st.etag == "" and st.lastModified == ""

suite "statestore.loadFeedStates / saveFeedStates":
  test "missing file returns an empty table":
    let path = tempPath("nofeedstate")
    let states = loadFeedStates(path)
    check states.len == 0

  test "malformed JSON returns an empty table":
    withTempFile(path, "badfeedstate"):
      writeFile(path, "not json at all")
      let states = loadFeedStates(path)
      check states.len == 0

  test "round trip preserves every field":
    withTempFile(path, "feedstateroundtrip"):
      var states = initTable[string, FeedState]()
      states["https://a.example/rss"] = FeedState(
        etag: "\"abc123\"",
        lastModified: "Wed, 01 Jan 2025 00:00:00 GMT",
        lastCheckedAt: fromUnix(1000),
        lastSuccessAt: fromUnix(900),
        consecutiveNoChangeCount: 3,
        consecutiveErrorCount: 1,
        consecutive404Count: 2,
        nextEligibleCheck: fromUnix(2000),
        disabled: false,
        lastStatus: 200,
      )
      saveFeedStates(states, path)
      let loaded = loadFeedStates(path)
      check loaded.len == 1
      check loaded["https://a.example/rss"] == states["https://a.example/rss"]

  test "a disabled feed round-trips its disabled flag":
    withTempFile(path, "feedstatedisabled"):
      var states = initTable[string, FeedState]()
      states["https://dead.example/rss"] = FeedState(disabled: true, consecutive404Count: 9)
      saveFeedStates(states, path)
      let loaded = loadFeedStates(path)
      check loaded["https://dead.example/rss"].disabled == true
      check loaded["https://dead.example/rss"].consecutive404Count == 9

  test "a partial/older-version record loads what it can, rest stays default":
    withTempFile(path, "feedstatepartial"):
      writeFile(path, """{"https://a.example/rss": {"etag": "\"v1\""}}""")
      let loaded = loadFeedStates(path)
      check loaded["https://a.example/rss"].etag == "\"v1\""
      check loaded["https://a.example/rss"].disabled == false

suite "statestore.pruneFeedStates":
  test "drops entries for URLs no longer in the feed list":
    var states = initTable[string, FeedState]()
    states["https://keep.example/rss"] = FeedState()
    states["https://gone.example/rss"] = FeedState()
    let pruned = pruneFeedStates(states, @["https://keep.example/rss"])
    check pruned.len == 1
    check pruned.hasKey("https://keep.example/rss")
    check not pruned.hasKey("https://gone.example/rss")

  test "keeps everything when all URLs are still valid":
    var states = initTable[string, FeedState]()
    states["https://a.example/rss"] = FeedState()
    states["https://b.example/rss"] = FeedState()
    let pruned = pruneFeedStates(states, @["https://a.example/rss", "https://b.example/rss"])
    check pruned.len == 2

suite "statestore: files written by Newsboard (short key names)":
  test "short keys are still read":
    withTempFile(path, "shortkeys"):
      writeFile(path, """{"http://a": {"etag": "e", "noChange": 3, "errors": 2, "notFound": 1, "status": 503,
                          "checked": 100, "success": 90, "next": 200, "disabled": true}}""")
      let loaded = loadFeedStates(path)
      check loaded["http://a"] == FeedState(etag: "e", consecutiveNoChangeCount: 3, consecutiveErrorCount: 2,
        consecutive404Count: 1, lastStatus: 503, lastCheckedAt: fromUnix(100), lastSuccessAt: fromUnix(90),
        nextEligibleCheck: fromUnix(200), disabled: true)

suite "atomicwrite":
  test "writes and replaces a file, leaving no temp file behind":
    withTempFile(path, "atomic"):
      writeFileAtomic(path, "one")
      writeFileAtomic(path, "two")
      check readFile(path) == "two"
      check not fileExists(path & ".tmp")

suite "statestore: server hints and learned redirects":
  test "serverHintSec and redirectUrl survive a save/load":
    withTempFile(path, "hints"):
      var states = initTable[string, FeedState]()
      var st = defaultFeedState()
      st.serverHintSec = 3600
      st.redirectUrl = "https://new.example/feed"
      states["https://old.example/feed"] = st
      saveFeedStates(states, path)
      let loaded = loadFeedStates(path)["https://old.example/feed"]
      check loaded.serverHintSec == 3600
      check loaded.redirectUrl == "https://new.example/feed"

suite "statestore body hash":
  test "the body hash survives a save and load; a damaged one is dropped":
    let path = getTempDir() / "feedcore_bodyhash_test.json"
    defer: removeFile(path)
    var states = initTable[string, FeedState]()
    states["a"] = defaultFeedState()
    states["a"].bodyHash = 0xFEDCBA9876543210'u64
    states["b"] = defaultFeedState()
    saveFeedStates(states, path)
    let loaded = loadFeedStates(path)
    check loaded["a"].bodyHash == 0xFEDCBA9876543210'u64
    check loaded["b"].bodyHash == 0
    writeFile(path, """{"a": {"bodyHash": "zz"}, "b": {"bodyHash": 5}, "c": {"bodyHash": "11112222333344445"}}""")
    let damaged = loadFeedStates(path)
    check damaged["a"].bodyHash == 0 and damaged["b"].bodyHash == 0 and damaged["c"].bodyHash == 0
  test "withoutConditionalForUncached clears the hash too":
    var states = initTable[string, FeedState]()
    states["a"] = FeedState(etag: "x", bodyHash: 7)
    let cleared = withoutConditionalForUncached(states, @["a"], initTable[string, seq[FeedItem]]())
    check cleared["a"].bodyHash == 0 and cleared["a"].etag == ""
