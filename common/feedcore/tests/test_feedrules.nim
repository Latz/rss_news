import std/strutils
import unittest2
import feedcore/feedrules

suite "cleanFeedRows":
  test "trims, drops non-http(s) and duplicates, names from the host":
    let rows = @[FeedRow(url: "  https://www.example.com/rss/  ", enabled: true),
                 FeedRow(url: "https://WWW.example.com/rss", name: "dup", enabled: true),
                 FeedRow(url: "ftp://example.com/x", enabled: true),
                 FeedRow(url: "https://", enabled: true),
                 FeedRow(url: "http://feeds.site.org/a", name: " Site ", category: "News", enabled: false)]
    let c = cleanFeedRows(rows)
    check c.len == 2
    check c[0].url == "https://www.example.com/rss/" and c[0].name == "example.com" and c[0].enabled
    check c[1].name == "Site" and c[1].category == "News" and not c[1].enabled

suite "stripUtmSource":
  test "drops only utm_source":
    check stripUtmSource("https://a.org/f?utm_source=x") == "https://a.org/f"
    check stripUtmSource("https://a.org/f?a=1&utm_source=x") == "https://a.org/f?a=1"
    check stripUtmSource("https://a.org/f?utm_source=x&a=1#h") == "https://a.org/f?a=1#h"
    check stripUtmSource("https://a.org/f?utm_medium=x") == "https://a.org/f?utm_medium=x"
    check stripUtmSource("https://a.org/f") == "https://a.org/f"
  test "cleanFeedRows treats the utm variant as a duplicate":
    check cleanFeedRows(@[FeedRow(url: "https://a.org/f"), FeedRow(url: "https://a.org/f?utm_source=x")]).len == 1

suite "per-feed options":
  test "cleanFeedRows carries refreshMinutes and weight through":
    let c = cleanFeedRows(@[FeedRow(url: "http://a.org/x", enabled: true, refreshMinutes: 30, weight: -2)])
    check c[0].refreshMinutes == 30 and c[0].weight == -2

suite "feedCheckMessage":
  test "statuses":
    check feedCheckMessage("OK") == ""
    check feedCheckMessage("404 Not Found") == "Not found (404)."
    check feedCheckMessage("503 Service Unavailable") == "The server answers with 503."
    check feedCheckMessage("Connection failed").startsWith("No connection")
    check feedCheckMessage("Not a valid feed").startsWith("No valid")
    check feedCheckMessage("") == "The feed could not be checked."
    check feedCheckMessage("boom") == "Error: boom"
  test "translated texts":
    var t = defaultFeedTexts()
    t.serverAnswers = "Server: {0}"
    check feedCheckMessage("500 x", t) == "Server: 500"
