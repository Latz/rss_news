## Glue between the shared feed loader (feedcore: fetching, parsing, scheduling) and NewsRadar's Article:
## the conversion adds what only this app knows -- category, importance and the location (explicit GeoRSS,
## else the rule-based geo parser).
import std/[strutils, times]
import feedcore/types as core
import geo, util

const TeaserMaxBytes = 320

proc cutTeaser(text: string): string =
  result = text
  if result.len > TeaserMaxBytes:
    var cut = TeaserMaxBytes
    while cut > 0 and (result[cut].ord and 0xC0) == 0x80: dec cut   # keep UTF-8 intact
    result = result[0 ..< cut] & "…"

proc toArticle*(item: core.FeedItem, feed: Feed, now: int64): Article =
  ## `feed` is the configured feed (feeds.txt): its name is the publisher, its home point the fallback location.
  let title = item.title
  let teaser = cutTeaser(if item.summary.len > 0: item.summary else: item.body)
  var published = item.publishedTime.toUnix
  if published <= 0 or published > now + 86400: published = now   # undated or from the future: just now
  var guid = item.guid
  if guid.len == 0: guid = item.link
  if guid.len == 0: guid = title
  result = Article(id: feed.name & ":" & toHex(fnv1a(guid)), title: title, teaser: teaser, url: item.link,
                   publisher: feed.name, publishedAt: published)
  let cls = classify(title, teaser, feed.defaultCategory)
  result.category = cls.cat
  result.importanceScore = cls.importance
  if item.hasGeo:
    result.location = ArticleLocation(point: GeoPoint(lat: item.geoLat, lon: item.geoLon),
                                      locationName: "GeoRSS", confidence: 1.0, isExplicitGeoRSS: true)
  else:
    result.location = locate(feed, title, teaser, item.categories.join(" "))

proc toArticles*(items: seq[core.FeedItem], feed: Feed, now: int64): seq[Article] =
  for item in items:
    if item.title.len > 0: result.add toArticle(item, feed, now)
