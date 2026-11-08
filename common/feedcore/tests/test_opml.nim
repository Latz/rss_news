import unittest2
import feedcore/[opml, feedrules]

suite "opml rows":
  test "export and import keep url, name and category":
    let rows = @[FeedRow(url: "https://a.example/rss?x=1&y=2", name: "A & \"B\" <c>", enabled: true),
                 FeedRow(url: "https://b.example/feed", name: "B", category: "Tech/News", enabled: false),
                 FeedRow(url: "https://c.example/feed", name: "", category: "Tech/News", enabled: true)]
    let back = opmlFeedRows(toOpml(rows))
    check back.len == 3
    check back[0].url == rows[0].url and back[0].name == rows[0].name and back[0].category == ""
    check back[1].category == "Tech/News" and back[1].enabled   # import enables every feed
    check back[2].name == "https://c.example/feed"              # no name: the address is written as text

  test "nested folders become a category path, non-http feeds are left out":
    let raw = """<opml><body><outline text="Tech"><outline text="News">
      <outline text="N" xmlUrl="https://n.example/rss"/></outline></outline>
      <outline text="F" xmlUrl="file:///etc/passwd"/></body></opml>"""
    let rows = opmlFeedRows(raw)
    check rows.len == 1 and rows[0].category == "Tech/News" and rows[0].name == "N"
