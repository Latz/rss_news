import std/unittest
import infodrift/config
import infodrift/dialogs/feedlistlogic

suite "feed manager rules":
  test "an edit needs an http(s) URL; a bare domain gets https://":
    let feeds = @[newFeed("https://a.example/rss")]
    check checkEdit(feeds, FeedEditValues(url: "http://")) != ""
    check checkEdit(feeds, FeedEditValues(url: "")) != ""
    check checkEdit(feeds, FeedEditValues(url: "b.example/feed")) == ""

  test "a duplicate URL is refused, except for the feed being edited":
    let feeds = @[newFeed("https://a.example/rss"), newFeed("https://b.example/rss")]
    check checkEdit(feeds, FeedEditValues(url: "https://b.example/rss")) != ""
    check checkEdit(feeds, FeedEditValues(url: "https://a.example/rss"), ignoreIndex = 0) == ""
    check checkEdit(feeds, FeedEditValues(url: "https://b.example/rss"), ignoreIndex = 0) != ""

  test "a new feed takes name, keywords and overrides":
    let feed = newFeedFrom(FeedEditValues(url: "x.example/rss", name: " Name ", exclude: "a, b",
                                          highlight: "c", refreshOverride: 5, minItems: 2))
    check feed.url == "https://x.example/rss" and feed.customName == "Name" and feed.enabled
    check feed.excludeTitles == @["a", "b"] and feed.highlightTitles == @["c"]
    check feed.refreshIntervalMinutes == 5 and feed.minItemsPerFeed == 2

  test "editing keeps the status, a changed URL resets title and status":
    var feed = newFeed("https://a.example/rss")
    feed.title = "Learned"; feed.lastStatus = "OK"
    var values = valuesOf(feed)
    values.name = "Mine"
    applyEdit(feed, values)
    check feed.customName == "Mine" and feed.title == "Learned" and feed.lastStatus == "OK"
    values.url = "https://other.example/rss"
    applyEdit(feed, values)
    check feed.url == "https://other.example/rss" and feed.title == "" and feed.lastStatus == "Untested"

  test "moving swaps with the neighbour and stops at the ends":
    var feeds = @[newFeed("https://a.example"), newFeed("https://b.example"), newFeed("https://c.example")]
    check moveFeed(feeds, 0, 1) == 1
    check allUrls(feeds) == @["https://b.example", "https://a.example", "https://c.example"]
    check moveFeed(feeds, 0, -1) == 0
    check moveFeed(feeds, 2, 1) == 2
    check allUrls(feeds) == @["https://b.example", "https://a.example", "https://c.example"]

  test "an import adds only new URLs and says how many":
    var feeds = @[newFeed("https://a.example")]
    let (added, skipped) = mergeImported(feeds, @[newFeed("https://a.example"), newFeed("https://b.example")])
    check added == 1 and skipped == 1 and feeds.len == 2
    check importSummary(1, 1) == "1 feed imported (1 already present)."
    check importSummary(3, 0) == "3 feeds imported."
