import std/[os, times, tables, sets, strformat]
import unittest2
import midashigawa/config
import midashigawa/model

# All tests that touch disk use unique paths under the OS temp dir, cleaned
# up immediately after use, so they never touch the user's real config.json
# / seen.json (which default to getConfigDir()/midashigawa/*.json).

var counter = 0
proc tempPath(name: string): string =
  inc counter
  getTempDir() / &"dtticker_test_{name}_{counter}.json"

template withTempFile(path: untyped, name: string, body: untyped) =
  let path = tempPath(name)
  try:
    body
  finally:
    if fileExists(path): removeFile(path)

suite "config.defaultConfig":
  test "has sane out-of-the-box values":
    let config = defaultConfig()
    check config.feeds.len == 1
    check config.refreshIntervalMinutes == 15
    check config.feedDisableAfterNotFoundCount == 8
    check config.scrollSpeedPxPerSec == 80
    check config.feedTimeoutSec == 10
    check config.maxItemsPerFeed == 10
    check config.oldAfterDays == 0
    check config.oldAfterHours == 0
    check config.removeOldItems == false
    check config.ageBasis == "added"
    check config.fontPointSize == 10
    check config.tickerWidth == 480
    check config.windowOpacity == 0.9
    check config.timestampMode == tmAdded
    check config.themeKind == tkSystem
    check config.userAgent == "Midashigawa/1.0"
    check config.parallelRequests == 4
    check config.pauseOnHover
    check config.alwaysOnTop == true
    check config.screenName == ""

suite "config.configuredMaxAgeSeconds":
  test "combines days and hours into seconds":
    check configuredMaxAgeSeconds(0, 0) == 0
    check configuredMaxAgeSeconds(1, 0) == 86400
    check configuredMaxAgeSeconds(0, 1) == 3600
    check configuredMaxAgeSeconds(2, 3) == 2 * 86400 + 3 * 3600

suite "config.removeAfterSeconds / dimOldAfterSeconds":
  test "remove mode returns the threshold as removeAfterSeconds, zero for dim":
    check removeAfterSeconds(true, 3600) == 3600
    check dimOldAfterSeconds(true, 3600) == 0

  test "dim mode returns the threshold as dimOldAfterSeconds, zero for remove":
    check removeAfterSeconds(false, 3600) == 0
    check dimOldAfterSeconds(false, 3600) == 3600

  test "zero threshold stays zero either way":
    check removeAfterSeconds(true, 0) == 0
    check dimOldAfterSeconds(false, 0) == 0

suite "config.ageSettingsChanged":
  test "identical configs report no change":
    let before = defaultConfig()
    let after = defaultConfig()
    check ageSettingsChanged(before, after) == false

  test "ageBasis difference is detected":
    var before = defaultConfig()
    var after = defaultConfig()
    after.ageBasis = "published"
    check ageSettingsChanged(before, after) == true

  test "removeOldItems difference is detected":
    var before = defaultConfig()
    var after = defaultConfig()
    after.removeOldItems = true
    check ageSettingsChanged(before, after) == true

  test "oldAfterDays difference is detected":
    var before = defaultConfig()
    var after = defaultConfig()
    after.oldAfterDays = 5
    check ageSettingsChanged(before, after) == true

  test "oldAfterHours difference is detected":
    var before = defaultConfig()
    var after = defaultConfig()
    after.oldAfterHours = 5
    check ageSettingsChanged(before, after) == true

  test "unrelated field differences are ignored":
    var before = defaultConfig()
    var after = defaultConfig()
    after.fontPointSize = 99
    after.tickerWidth = 999
    after.feeds = @[newFeed("https://example.com/other.xml")]
    check ageSettingsChanged(before, after) == false

suite "config.loadConfig":
  test "missing file falls back to defaults":
    let path = tempPath("missing")
    check not fileExists(path)
    let loaded = loadConfig(path)
    check loaded == defaultConfig()

  test "malformed JSON falls back to defaults":
    withTempFile(path, "malformed"):
      writeFile(path, "{not valid json")
      let loaded = loadConfig(path)
      check loaded == defaultConfig()

  test "empty object falls back to all defaults":
    withTempFile(path, "empty"):
      writeFile(path, "{}")
      let loaded = loadConfig(path)
      check loaded == defaultConfig()

  test "partial config merges with defaults for missing fields":
    withTempFile(path, "partial"):
      writeFile(path, """{"fontPointSize": 14, "tickerWidth": 600}""")
      let loaded = loadConfig(path)
      check loaded.fontPointSize == 14
      check loaded.tickerWidth == 600
      # everything else should still be default
      check loaded.refreshIntervalMinutes == defaultConfig().refreshIntervalMinutes
      check loaded.feeds == defaultConfig().feeds

  test "wrong JSON type for a field is ignored, default kept":
    withTempFile(path, "wrongtype"):
      writeFile(path, """{"refreshIntervalMinutes": "fifteen"}""")
      let loaded = loadConfig(path)
      check loaded.refreshIntervalMinutes == defaultConfig().refreshIntervalMinutes

  test "invalid ageBasis value is ignored, default kept":
    withTempFile(path, "badagebasis"):
      writeFile(path, """{"ageBasis": "yesterday"}""")
      let loaded = loadConfig(path)
      check loaded.ageBasis == "added"

  test "valid ageBasis value is honored":
    withTempFile(path, "goodagebasis"):
      writeFile(path, """{"ageBasis": "published"}""")
      let loaded = loadConfig(path)
      check loaded.ageBasis == "published"

  test "blank feed URLs are dropped":
    withTempFile(path, "blankfeed"):
      writeFile(path, """{"feeds": ["https://a.example/x.xml", "   ", ""]}""")
      let loaded = loadConfig(path)
      check allUrls(loaded.feeds) == @["https://a.example/x.xml"]

  test "non-string feed entries don't crash the loader":
    withTempFile(path, "badfeedtype"):
      writeFile(path, """{"feeds": [1, true, "https://a.example/x.xml"]}""")
      let loaded = loadConfig(path)
      check allUrls(loaded.feeds) == @["https://a.example/x.xml"]

  test "full round trip via saveConfig preserves every field":
    withTempFile(path, "roundtrip"):
      var config = defaultConfig()
      config.feeds = @[newFeed("https://a.example/x.xml", "A"), newFeed("https://b.example/y.xml")]
      config.feeds[1].enabled = false
      config.feeds[1].lastStatus = "404 Not Found"
      config.refreshIntervalMinutes = 30
      config.feedDisableAfterNotFoundCount = 12
      config.scrollSpeedPxPerSec = 120
      config.feedTimeoutSec = 20
      config.maxItemsPerFeed = 25
      config.oldAfterDays = 2
      config.oldAfterHours = 6
      config.removeOldItems = true
      config.ageBasis = "published"
      config.fontFamily = "Consolas"
      config.fontPointSize = 12
      config.tickerWidth = 700
      config.windowOpacity = 0.75
      config.timestampMode = tmNone
      config.alwaysOnTop = false
      config.windowX = 123
      config.windowY = 456
      config.screenName = "\\\\.\\DISPLAY2"
      config.globalFilters = @["rumor", "clickbait"]
      config.feeds[0].excludeTitles = @["transfer"]
      config.highlightKeywords = @["urgent", "exclusive"]
      config.feeds[0].highlightTitles = @["breaking"]
      config.feeds[0].refreshIntervalMinutes = 5
      saveConfig(config, path)
      let loaded = loadConfig(path)
      check loaded == config

  test "filters are absent for an old config without the keys":
    withTempFile(path, "oldnofilters"):
      writeFile(path, """{"feeds": ["https://a.example/x.xml"]}""")
      let loaded = loadConfig(path)
      check loaded.globalFilters == newSeq[string]()
      check loaded.feeds[0].excludeTitles == newSeq[string]()
      check loaded.highlightKeywords == newSeq[string]()
      check loaded.feeds[0].highlightTitles == newSeq[string]()
      check loaded.feeds[0].refreshIntervalMinutes == 0

suite "config.defaultFeedState":
  test "a brand-new feed is always due":
    let feedState = defaultFeedState()
    check feedState.nextEligibleCheck == fromUnix(0)
    check feedState.disabled == false
    check feedState.etag == ""
    check feedState.lastModified == ""

suite "config: advanced options":
  test "new fields round-trip through save/load":
    withTempFile(path, "adv"):
      var config = defaultConfig()
      config.themeKind = tkCyberpunk
      config.customBg = 0x102030
      config.customText = 0xA0B0C0
      config.customAccent = 0x00FF7F
      config.customHighlight = 0xABCDEF
      config.wholeWordKeywords = true
      config.userAgent = "Test/2.0"
      config.proxyServer = "proxy.example:8080"
      config.parallelRequests = 7
      config.maxFps = 30
      config.pauseOnHover = false
      config.pauseOnFullscreen = true
      config.autostart = true
      saveConfig(config, path)
      let loaded = loadConfig(path)
      check loaded.themeKind == tkCyberpunk
      check loaded.customBg == 0x102030
      check loaded.customText == 0xA0B0C0
      check loaded.customAccent == 0x00FF7F
      check loaded.customHighlight == 0xABCDEF
      check loaded.wholeWordKeywords == true
      check loaded.userAgent == "Test/2.0"
      check loaded.proxyServer == "proxy.example:8080"
      check loaded.parallelRequests == 7
      check loaded.maxFps == 30
      check loaded.pauseOnHover == false
      check loaded.pauseOnFullscreen == true
      check loaded.autostart == true

  test "an old config without the new keys gets the defaults":
    withTempFile(path, "old"):
      writeFile(path, """{"feeds": ["https://a.example/rss"], "scrollSpeedPxPerSec": 50}""")
      let loaded = loadConfig(path)
      check loaded.scrollSpeedPxPerSec == 50
      check loaded.themeKind == tkSystem
      check loaded.parallelRequests == 4
      check loaded.pauseOnHover == true

  test "parallelRequests is clamped, an unknown themeKind is ignored":
    withTempFile(path, "clamp"):
      writeFile(path, """{"parallelRequests": 99, "themeKind": "neon"}""")
      let loaded = loadConfig(path)
      check loaded.parallelRequests == 16
      check loaded.themeKind == tkSystem

  test "isConfigFile accepts only a JSON object with a feeds array":
    withTempFile(path, "isc"):
      writeFile(path, """{"feeds": []}""")
      check isConfigFile(path)
      writeFile(path, """{"other": 1}""")
      check not isConfigFile(path)
      writeFile(path, "not json")
      check not isConfigFile(path)
    check not isConfigFile(tempPath("missing"))

suite "config: feed list":
  test "a plain URL list from an older config becomes enabled, untested feeds":
    withTempFile(path, "oldfeeds"):
      writeFile(path, """{"feeds": ["https://a.example/x.xml", "https://b.example/y.xml"]}""")
      let loaded = loadConfig(path)
      check loaded.feeds.len == 2
      check loaded.feeds[0] == newFeed("https://a.example/x.xml")
      check loaded.feeds[1].enabled and loaded.feeds[1].lastStatus == "Untested" and loaded.feeds[1].customName == ""

  test "feed objects keep name, enabled flag and status; missing fields get defaults":
    withTempFile(path, "objfeeds"):
      writeFile(path, """{"feeds": [{"url": "https://a.example/x.xml", "customName": "Alpha",
        "enabled": false, "lastStatus": "OK"}, {"url": "https://b.example/y.xml"}, {"customName": "no url"}]}""")
      let loaded = loadConfig(path)
      check loaded.feeds.len == 2
      check loaded.feeds[0].customName == "Alpha" and not loaded.feeds[0].enabled and loaded.feeds[0].lastStatus == "OK"
      check loaded.feeds[1] == newFeed("https://b.example/y.xml")

  test "enabledUrls / allUrls keep the list order":
    var feeds = @[newFeed("https://a"), newFeed("https://b"), newFeed("https://c")]
    feeds[1].enabled = false
    check enabledUrls(feeds) == @["https://a", "https://c"]
    check allUrls(feeds) == @["https://a", "https://b", "https://c"]

  test "feedSummary counts configured and active feeds":
    var feeds = @[newFeed("https://a"), newFeed("https://b")]
    check feedSummary(feeds) == "2 feeds configured (2 active)"
    feeds[0].enabled = false
    check feedSummary(feeds) == "2 feeds configured (1 active)"
    check feedSummary(@[newFeed("https://a")]) == "1 feed configured (1 active)"
    check feedSummary(@[]) == "0 feeds configured (0 active)"

  test "only enabled-list or order changes need a refetch; names do not":
    let before = @[newFeed("https://a"), newFeed("https://b")]
    var renamed = before
    renamed[0].customName = "A"
    renamed[1].lastStatus = "OK"
    check not fetchSetChanged(before, renamed)
    check feedNamesChanged(before, renamed)
    var off = before
    off[1].enabled = false
    check fetchSetChanged(before, off)
    check fetchSetChanged(before, @[before[1], before[0]])
    check not feedNamesChanged(before, before)

  test "customNameFor finds a feed's name by URL":
    let feeds = @[newFeed("https://a", "Alpha"), newFeed("https://b")]
    check customNameFor(feeds, "https://a") == "Alpha"
    check customNameFor(feeds, "https://b") == ""
    check customNameFor(feeds, "https://zzz") == ""

  test "displayName: custom name, else channel title, else URL":
    var feed = newFeed("https://a.example/x.xml")
    check displayName(feed) == "https://a.example/x.xml"
    feed.title = "Alpha News"
    check displayName(feed) == "Alpha News"
    feed.customName = "Mine"
    check displayName(feed) == "Mine"

  test "the channel title round-trips":
    withTempFile(path, "title"):
      var config = defaultConfig()
      config.feeds = @[newFeed("https://a.example/x.xml")]
      config.feeds[0].title = "Alpha News"
      saveConfig(config, path)
      check loadConfig(path).feeds[0].title == "Alpha News"

suite "config: sanitizing and atomic writes":
  test "out-of-range values from a file are clamped":
    withTempFile(path, "insane"):
      writeFile(path, """{"refreshIntervalMinutes": 0, "feedTimeoutSec": -5, "scrollSpeedPxPerSec": 0,
        "maxItemsPerFeed": 0, "oldAfterDays": -3, "fontPointSize": 0, "tickerWidth": 5,
        "windowOpacity": 7.5, "maxFps": 3, "feedDisableAfterNotFoundCount": 0}""")
      let loaded = loadConfig(path)
      check loaded.refreshIntervalMinutes == 1
      check loaded.feedTimeoutSec == 1
      check loaded.scrollSpeedPxPerSec == 1
      check loaded.maxItemsPerFeed == 1
      check loaded.oldAfterDays == 0
      check loaded.fontPointSize == 6
      check loaded.tickerWidth == 100
      check loaded.windowOpacity == 1.0
      check loaded.maxFps == 10
      check loaded.feedDisableAfterNotFoundCount == 1

  test "sensible values are left alone":
    var config = defaultConfig()
    let before = config
    sanitize(config)
    check config == before

  test "maxFps 0 (display rate) stays 0":
    var config = defaultConfig()
    config.maxFps = 0
    sanitize(config)
    check config.maxFps == 0

  test "saveConfig replaces the file and leaves no temporary behind":
    withTempFile(path, "atomic"):
      var config = defaultConfig()
      config.scrollSpeedPxPerSec = 11
      saveConfig(config, path)
      config.scrollSpeedPxPerSec = 22
      saveConfig(config, path)
      check loadConfig(path).scrollSpeedPxPerSec == 22
      check not fileExists(path & ".tmp")

suite "config: feed helpers":
  test "isFeedUrl accepts http(s) URLs only":
    check isFeedUrl("http://a.example/rss")
    check isFeedUrl("  HTTPS://a.example/rss  ")
    check not isFeedUrl("ftp://a.example/rss")
    check not isFeedUrl("a.example/rss")
    check not isFeedUrl("http://")
    check not isFeedUrl("")

  test "normalizeFeedUrl prefixes a bare domain with https, leaves a scheme alone":
    check normalizeFeedUrl("example.com/rss") == "https://example.com/rss"
    check normalizeFeedUrl("  example.com/rss  ") == "https://example.com/rss"
    check normalizeFeedUrl("http://a.example/rss") == "http://a.example/rss"
    check normalizeFeedUrl("HTTPS://a.example/rss") == "HTTPS://a.example/rss"
    check normalizeFeedUrl("https://a.example/rss?utm_source=x") == "https://a.example/rss"
    check normalizeFeedUrl("https://a.example/rss?a=1&utm_source=x") == "https://a.example/rss?a=1"
    check normalizeFeedUrl("") == ""
    check normalizeFeedUrl("   ") == ""

  test "effectiveRefreshMinutes falls back to the global default when unset":
    var feed = newFeed("https://a")
    check effectiveRefreshMinutes(feed, 30) == 30
    feed.refreshIntervalMinutes = 5
    check effectiveRefreshMinutes(feed, 30) == 5

  test "effectiveMinItems falls back to the global default when unset":
    var feed = newFeed("https://a")
    check effectiveMinItems(feed, 3) == 3
    feed.minItemsPerFeed = 1
    check effectiveMinItems(feed, 3) == 1

  test "minItemsPerFeed defaults to 3 and round-trips global and per feed":
    check defaultConfig().minItemsPerFeed == 3
    let path = getTempDir() / "midashigawa_minitems_test.json"
    defer: removeFile(path)
    var config = defaultConfig()
    config.minItemsPerFeed = 5
    config.feeds[0].minItemsPerFeed = 2
    saveConfig(config, path)
    let loaded = loadConfig(path)
    check loaded.minItemsPerFeed == 5
    check loaded.feeds[0].minItemsPerFeed == 2

  test "withFeedNames replaces the prefix only for feeds with a custom name":
    let feeds = @[newFeed("https://a", "Alpha"), newFeed("https://b")]
    let results = @[
      FeedResult(url: "https://a", ok: true, items: @[Headline(title: "x", feedTitle: "Orig A")]),
      FeedResult(url: "https://b", ok: true, items: @[Headline(title: "y", feedTitle: "Orig B")])]
    let named = withFeedNames(feeds, results)
    check named[0].items[0].feedTitle == "Alpha"
    check named[1].items[0].feedTitle == "Orig B"
    check results[0].items[0].feedTitle == "Orig A"   # input untouched

  test "learnFeedMeta records status and channel title, and reports changes":
    var feeds = @[newFeed("https://a"), newFeed("https://b")]
    let fetched = @[FeedResult(url: "https://a", ok: true),
                    FeedResult(url: "https://b", ok: false, error: "HTTP 404")]
    let merged = @[FeedResult(url: "https://a", ok: true, items: @[Headline(feedTitle: "Alpha News")]),
                   FeedResult(url: "https://b", ok: false)]
    check learnFeedMeta(feeds, fetched, merged)
    check feeds[0].lastStatus == "OK" and feeds[0].title == "Alpha News"
    check feeds[1].lastStatus == "HTTP 404" and feeds[1].title == ""
    check not learnFeedMeta(feeds, fetched, merged)     # nothing new the second time

  test "learnFeedMeta ignores results for unknown feeds":
    var feeds = @[newFeed("https://a")]
    check not learnFeedMeta(feeds, @[FeedResult(url: "https://zzz", ok: true)],
                            @[FeedResult(url: "https://zzz", items: @[Headline(feedTitle: "T")])])

suite "config.parseKeywords / joinKeywords":
  test "splits on commas and newlines, trims, drops empties":
    check parseKeywords("a, b,c") == @["a", "b", "c"]
    check parseKeywords("a\nb\n\nc") == @["a", "b", "c"]
    check parseKeywords(" a , , b \n c") == @["a", "b", "c"]
    check parseKeywords("") == newSeq[string]()
    check parseKeywords("   ,  ,\n") == newSeq[string]()

  test "joinKeywords round-trips through parseKeywords":
    let k = @["a", "b", "c"]
    check parseKeywords(joinKeywords(k)) == k
    check joinKeywords(k) == "a, b, c"

suite "config.matchesKeyword":
  test "case-insensitive substring match":
    check matchesKeyword("Breaking News", @["breaking"])
    check matchesKeyword("breaking news", @["BREAKING"])
    check not matchesKeyword("headline", @["breaking"])

  test "empty pattern list or empty title never matches":
    check not matchesKeyword("headline", @[])
    check not matchesKeyword("", @["x"])

  test "empty pattern entries are ignored":
    check not matchesKeyword("headline", @[""])

  test "wholeWord: a substring inside a longer word does not match":
    check not matchesKeyword("cartoon news", @["art"], wholeWord = true)
    check matchesKeyword("cartoon news", @["art"], wholeWord = false)

  test "wholeWord: the word itself still matches, at start/middle/end and with punctuation":
    check matchesKeyword("art show", @["art"], wholeWord = true)
    check matchesKeyword("a great art show", @["art"], wholeWord = true)
    check matchesKeyword("modern art", @["art"], wholeWord = true)
    check matchesKeyword("art, redefined", @["art"], wholeWord = true)
    check matchesKeyword("ART is back", @["art"], wholeWord = true)

  test "wholeWord: a multi-word pattern still needs word boundaries on both ends":
    check matchesKeyword("breaking news today", @["breaking news"], wholeWord = true)
    check not matchesKeyword("groundbreaking newsworthy", @["breaking news"], wholeWord = true)

suite "config.filterExcluded":
  test "a global pattern removes matches from every feed":
    let feeds = @[newFeed("https://a"), newFeed("https://b")]
    let results = @[
      FeedResult(url: "https://a", ok: true, items: @[Headline(title: "Breaking: x"), Headline(title: "calm")]),
      FeedResult(url: "https://b", ok: true, items: @[Headline(title: "Also Breaking")])]
    let filtered = filterExcluded(feeds, @["breaking"], results)
    check filtered[0].items.len == 1 and filtered[0].items[0].title == "calm"
    check filtered[1].items.len == 0

  test "a feed-specific pattern only affects that feed":
    var feeds = @[newFeed("https://a"), newFeed("https://b")]
    feeds[0].excludeTitles = @["transfer"]
    let results = @[
      FeedResult(url: "https://a", ok: true, items: @[Headline(title: "Transfer news")]),
      FeedResult(url: "https://b", ok: true, items: @[Headline(title: "Transfer news")])]
    let filtered = filterExcluded(feeds, @[], results)
    check filtered[0].items.len == 0
    check filtered[1].items.len == 1

  test "global and feed-specific patterns union":
    var feeds = @[newFeed("https://a")]
    feeds[0].excludeTitles = @["transfer"]
    let results = @[FeedResult(url: "https://a", ok: true,
      items: @[Headline(title: "Transfer news"), Headline(title: "Breaking"), Headline(title: "calm")])]
    let filtered = filterExcluded(feeds, @["breaking"], results)
    check filtered[0].items.len == 1 and filtered[0].items[0].title == "calm"

  test "no patterns leaves items untouched":
    let feeds = @[newFeed("https://a")]
    let results = @[FeedResult(url: "https://a", ok: true, items: @[Headline(title: "x")])]
    check filterExcluded(feeds, @[], results) == results

  test "wholeWord is threaded through: a substring-only match survives":
    let feeds = @[newFeed("https://a")]
    let results = @[FeedResult(url: "https://a", ok: true,
      items: @[Headline(title: "cartoon news"), Headline(title: "modern art")])]
    let filtered = filterExcluded(feeds, @["art"], results, wholeWord = true)
    check filtered[0].items.len == 1 and filtered[0].items[0].title == "cartoon news"

suite "config.markHighlights":
  test "a global keyword marks matches in every feed, leaves others alone":
    let feeds = @[newFeed("https://a"), newFeed("https://b")]
    let results = @[
      FeedResult(url: "https://a", ok: true, items: @[Headline(title: "Breaking: x"), Headline(title: "calm")]),
      FeedResult(url: "https://b", ok: true, items: @[Headline(title: "Also Breaking")])]
    let marked = markHighlights(feeds, @["breaking"], results)
    check marked[0].items[0].isHighlighted and not marked[0].items[1].isHighlighted
    check marked[1].items[0].isHighlighted
    check marked[0].items.len == 2 and marked[1].items.len == 1   # nothing dropped

  test "a feed-specific keyword only marks that feed":
    var feeds = @[newFeed("https://a"), newFeed("https://b")]
    feeds[0].highlightTitles = @["transfer"]
    let results = @[
      FeedResult(url: "https://a", ok: true, items: @[Headline(title: "Transfer news")]),
      FeedResult(url: "https://b", ok: true, items: @[Headline(title: "Transfer news")])]
    let marked = markHighlights(feeds, @[], results)
    check marked[0].items[0].isHighlighted
    check not marked[1].items[0].isHighlighted

  test "global and feed-specific keywords union":
    var feeds = @[newFeed("https://a")]
    feeds[0].highlightTitles = @["transfer"]
    let results = @[FeedResult(url: "https://a", ok: true,
      items: @[Headline(title: "Transfer news"), Headline(title: "Breaking"), Headline(title: "calm")])]
    let marked = markHighlights(feeds, @["breaking"], results)
    check marked[0].items[0].isHighlighted and marked[0].items[1].isHighlighted
    check not marked[0].items[2].isHighlighted

  test "no keywords leaves items untouched":
    let feeds = @[newFeed("https://a")]
    let results = @[FeedResult(url: "https://a", ok: true, items: @[Headline(title: "x")])]
    check markHighlights(feeds, @[], results) == results

suite "config: enum settings load and save":
  test "every theme kind, timestamp mode and old action survives a round trip":
    for kind in ThemeKind:
      for mode in TimestampMode:
        withTempFile(path, "enums"):
          var config = defaultConfig()
          config.themeKind = kind
          config.timestampMode = mode
          saveConfig(config, path)
          let loaded = loadConfig(path)
          check loaded.themeKind == kind
          check loaded.timestampMode == mode

  test "unknown timestampMode is ignored, legacy bool keys still migrate":
    withTempFile(path, "ts"):
      writeFile(path, """{"timestampMode": "sometimes"}""")
      check loadConfig(path).timestampMode == defaultConfig().timestampMode
      writeFile(path, """{"showAddedTime": false}""")
      check loadConfig(path).timestampMode == tmNone
      writeFile(path, """{"showPublishedTime": true}""")
      check loadConfig(path).timestampMode == tmPublish

