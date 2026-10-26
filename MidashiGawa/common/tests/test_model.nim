import std/[times]
import unittest2
import midashigawa_common/model

suite "model":
  test "Headline default values":
    let h = Headline()
    check h.title == ""
    check h.link == ""
    check h.summary == ""
    check h.feedTitle == ""
    check h.published == ""
    check h.isNew == false
    check h.publishedTime == fromUnix(0)
    check h.firstSeenTime == fromUnix(0)

  test "Headline holds all fields as constructed":
    let now = getTime()
    let h = Headline(
      title: "Title",
      link: "https://example.com/a",
      summary: "Summary text",
      feedTitle: "Feed",
      published: "2024-01-02T03:04:05Z",
      publishedTime: now,
      isNew: true,
      firstSeenTime: now,
    )
    check h.title == "Title"
    check h.link == "https://example.com/a"
    check h.summary == "Summary text"
    check h.feedTitle == "Feed"
    check h.published == "2024-01-02T03:04:05Z"
    check h.publishedTime == now
    check h.isNew == true
    check h.firstSeenTime == now

  test "FeedResult default values":
    let feedResult = FeedResult()
    check feedResult.url == ""
    check feedResult.ok == false
    check feedResult.error == ""
    check feedResult.items.len == 0

  test "FeedResult carries multiple items":
    let feedResult = FeedResult(
      url: "https://example.com/feed.xml",
      ok: true,
      items: @[Headline(title: "One"), Headline(title: "Two")],
    )
    check feedResult.ok
    check feedResult.items.len == 2
    check feedResult.items[0].title == "One"
    check feedResult.items[1].title == "Two"
