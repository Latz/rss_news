## daemonfeed (articles of the feeddaemon -> headlines, feed list sync) and the files feeds.txt / state.
import std/[os, strutils]
import unittest2
import feedbackend, feedsdb
import ../src/[types, daemonfeed, config]

const Now = 1_800_000_000'i64

proc row(url, title, feedUrl: string, feedTitle = "", pub = Now - 60): DbArticle =
  DbArticle(url: url, title: title, feedUrl: feedUrl, feedTitle: feedTitle, publishedAt: pub,
            summary: "Erster Satz hier ist lang genug. Zweiter Satz.")

suite "daemon articles":
  test "the name in feeds.txt wins over the feed's own title":
    let feeds = @[FeedSource(name: "Tagesschau", url: "https://t.example/rss")]
    let h = toHeadlines(@[row("https://t.example/1", "Eilmeldung: Test", "https://t.example/rss",
                              "tagesschau.de - die erste Adresse")], Now, feeds)
    check h.len == 1
    check h[0].publisher == "Tagesschau"
    check h[0].publishers == @["Tagesschau"]
    check h[0].priority == plBreaking
    check h[0].id == "https://t.example/1"
  test "without a known feed: the feed's title, else its URL":
    let h = toHeadlines(@[row("https://x.example/1", "Titel eins", "https://x.example/rss", "X News"),
                          row("https://x.example/2", "Titel zwei", "https://x.example/rss")], Now)
    check h[0].publisher == "X News"
    check h[1].publisher == "https://x.example/rss"
  test "rows without title or url are dropped":
    check toHeadlines(@[row("", "Titel", "f"), row("https://x.example/1", "", "f")], Now).len == 0
  test "no or future dates become 'now'":
    let h = toHeadlines(@[row("https://x.example/1", "Eins", "f", pub = 0),
                          row("https://x.example/2", "Zwei", "f", pub = Now + 7200),
                          row("https://x.example/3", "Drei", "f", pub = Now - 500)], Now)
    check h[0].pubTime == Now
    check h[1].pubTime == Now
    check h[2].pubTime == Now - 500
  test "html in titles and summaries is cleaned":
    let h = toHeadlines(@[DbArticle(url: "https://x.example/1", title: "<b>Gro&amp;ss</b>", feedUrl: "f",
                                    summary: "<p>Ein Satz.</p>")], Now)
    check h[0].title == "Gro&ss"
    check h[0].summary == "Ein Satz."

suite "feed list sync":
  test "enabled feeds the daemon holds are added":
    var list = @[FeedSource(name: "A", url: "https://a.example/rss")]
    let grew = adoptDaemonFeeds(list, @[FeedEntry(url: "https://a.example/rss", name: "A", enabled: true),
                                        FeedEntry(url: "https://b.example/rss", name: "B", enabled: true),
                                        FeedEntry(url: "https://c.example/rss", name: "", enabled: true)])
    check grew
    check list.len == 3
    check list[1].name == "B"
    check list[2].name == "https://c.example/rss"
  test "disabled and known feeds change nothing":
    var list = @[FeedSource(name: "A", url: "https://a.example/rss")]
    check not adoptDaemonFeeds(list, @[FeedEntry(url: "https://a.example/rss", name: "Other", enabled: true),
                                       FeedEntry(url: "https://d.example/rss", name: "D", enabled: false)])
    check list.len == 1
    check list[0].name == "A"
  test "toEntries":
    let entries = toEntries(@[FeedSource(name: "A", url: "https://a.example/rss")])
    check entries.len == 1
    check entries[0].enabled
    check entries[0].url == "https://a.example/rss"

when defined(linux):
  # the files live in $XDG_CONFIG_HOME/glancenews on Linux; on Windows next to the exe (not written by a test)
  suite "files":
    let dir = getTempDir() / "glancenews-test-" & $getCurrentProcessId()
    putEnv("XDG_CONFIG_HOME", dir)
    test "feeds.txt: created with defaults on first load":
      let feeds = loadFeeds()
      check feeds.len >= 3
      check fileExists(appDir() / "feeds.txt")
    test "feeds.txt: save and load round trip":
      let feeds = @[FeedSource(name: "A", url: "https://a.example/rss"), FeedSource(name: "B", url: "https://b.example/x")]
      saveFeeds(feeds, false)
      check loadFeeds() == feeds
      check not feedDaemonNever()
    test "feedDaemon=never is kept":
      saveFeeds(@[FeedSource(name: "A", url: "https://a.example/rss")], true)
      check feedDaemonNever()
      check loadFeeds().len == 1
    test "state: round trip and defaults":
      check loadState() == SavedState(pinned: true)    # nothing saved yet: pinned, no position
      saveState(SavedState(x: 120, y: -40, pinned: false, valid: true))
      check loadState() == SavedState(x: 120, y: -40, pinned: false, valid: true)
    test "state: garbage falls back to the defaults":
      writeFile(appDir() / "glancenews.state", "not a state")
      check loadState() == SavedState(pinned: true)
    removeDir(dir)
