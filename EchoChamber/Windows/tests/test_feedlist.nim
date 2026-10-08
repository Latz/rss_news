import std/unittest
import ../src/echochamber/[feedlist, config]

proc f(url, name: string, on = true): FeedCfg = FeedCfg(url: url, name: name, enabled: on)

suite "feed list rules":
  test "cleanFeeds trims, drops non-http, dedupes, names from host":
    let r = cleanFeeds(@[f("  https://www.example.com/rss  ", " Ex "), f("ftp://x.org/feed", "ftp"), f("not a url", "x"),
                         f("https://WWW.example.com/RSS/", "dup"), f("http://feeds.site.de/a.xml", "", false), f("https://", "nohost")])
    check r.len == 2
    check r[0].url == "https://www.example.com/rss" and r[0].name == "Ex"
    check r[1].name == "site.de" and not r[1].enabled
  test "a duplicate differs only by case or trailing slash":
    check cleanFeeds(@[f("https://a.org/x", "a"), f("https://A.org/x/", "b")]).len == 1
    check cleanFeeds(@[f("https://a.org/x", "a"), f("https://a.org/y", "b")]).len == 2
  test "check messages":
    check feedCheckMessage("OK") == ""
    check feedCheckMessage("404 Not Found") == "Not found (404)."
    check feedCheckMessage("503 Service Unavailable") == "The server answers with 503."
    check feedCheckMessage("Not a valid feed").len > 0
    check feedCheckMessage("Connection failed").len > 0
    check feedCheckMessage("boom") == "Error: boom"
