import unittest2
import ../src/[feedlist, config]

proc f(url, name: string, on = true): FeedCfg = FeedCfg(url: url, name: name, enabled: on)

suite "feed list rules":
  test "cleanFeeds trims, drops non-http, dedupes, names from host":
    let cleaned = cleanFeeds(@[f("  https://www.example.com/rss  ", " Ex "), f("ftp://x.org/feed", "ftp"), f("not a url", "x"),
                         f("https://WWW.example.com/RSS/", "dup"), f("http://feeds.site.de/a.xml", "", false), f("https://", "nohost")])
    check cleaned.len == 2
    check cleaned[0].url == "https://www.example.com/rss" and cleaned[0].name == "Ex"
    check cleaned[1].name == "site.de" and not cleaned[1].enabled
  test "a duplicate differs only by case or trailing slash":
    check cleanFeeds(@[f("https://a.org/x", "a"), f("https://A.org/x/", "b")]).len == 1
    check cleanFeeds(@[f("https://a.org/x", "a"), f("https://a.org/y", "b")]).len == 2
  test "utm_source is dropped":
    check cleanFeeds(@[f("https://a.org/x?utm_source=z", "a")])[0].url == "https://a.org/x"
    check cleanFeeds(@[f("https://a.org/x", "a"), f("https://a.org/x?utm_source=z", "b")]).len == 1
  test "check messages":
    check feedCheckMessage("OK") == ""
    check feedCheckMessage("404 Not Found") == "Not found (404)."
    check feedCheckMessage("503 Service Unavailable") == "The server answers with 503."
    check feedCheckMessage("Not a valid feed").len > 0
    check feedCheckMessage("Connection failed").len > 0
    check feedCheckMessage("boom") == "Error: boom"
