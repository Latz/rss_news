## The rules behind the feed manager, free of any window: adding, editing and reordering feeds, merging an OPML
## import. Tested in tests/test_feedlist.nim.

import std/strutils
import ../config

type FeedEditValues* = object
  ## What the Add/Edit feed dialog edits. `exclude`/`highlight` are raw keyword texts (see parseKeywords).
  url*, name*, exclude*, highlight*: string
  refreshOverride*: int   # minutes, 0 = use the global interval
  minItems*: int          # always kept headlines, 0 = use the global value

proc hasUrl*(feeds: seq[FeedConfig], url: string, ignoreIndex = -1): bool =
  ## True if another entry (not `ignoreIndex`) already has this URL.
  for idx, feed in feeds:
    if idx != ignoreIndex and feed.url == url: return true

proc checkEdit*(feeds: seq[FeedConfig], values: FeedEditValues, ignoreIndex = -1): string =
  ## "" if the values may be added/saved, else the reason. A bare domain is fine (https:// is prepended).
  let url = normalizeFeedUrl(values.url)
  if not isFeedUrl(url): "Please enter an http:// or https:// feed URL."
  elif hasUrl(feeds, url, ignoreIndex): "This feed is already in the list."
  else: ""

proc valuesOf*(feed: FeedConfig): FeedEditValues =
  FeedEditValues(url: feed.url, name: feed.customName, exclude: joinKeywords(feed.excludeTitles),
                 highlight: joinKeywords(feed.highlightTitles), refreshOverride: feed.refreshIntervalMinutes,
                 minItems: feed.minItemsPerFeed)

proc applyEdit*(feed: var FeedConfig, values: FeedEditValues) =
  ## Writes edited values into a feed. A changed URL is a different feed, so its learned title and status reset.
  let url = normalizeFeedUrl(values.url)
  if url != feed.url:
    feed.url = url
    feed.title = ""
    feed.lastStatus = "Untested"
  feed.customName = values.name.strip()
  feed.excludeTitles = parseKeywords(values.exclude)
  feed.highlightTitles = parseKeywords(values.highlight)
  feed.refreshIntervalMinutes = max(0, values.refreshOverride)
  feed.minItemsPerFeed = max(0, values.minItems)

proc newFeedFrom*(values: FeedEditValues): FeedConfig =
  result = newFeed(normalizeFeedUrl(values.url), values.name.strip())
  result.excludeTitles = parseKeywords(values.exclude)
  result.highlightTitles = parseKeywords(values.highlight)
  result.refreshIntervalMinutes = max(0, values.refreshOverride)
  result.minItemsPerFeed = max(0, values.minItems)

proc moveFeed*(feeds: var seq[FeedConfig], index, delta: int): int =
  ## Swaps the feed with its neighbour `delta` away; returns the feed's new index (unchanged at the ends).
  let target = index + delta
  if index < 0 or index >= feeds.len or target < 0 or target >= feeds.len: return index
  swap(feeds[index], feeds[target])
  target

proc mergeImported*(feeds: var seq[FeedConfig], imported: seq[FeedConfig]): tuple[added, skipped: int] =
  ## Appends the imported feeds whose URL is not in the list yet.
  for feed in imported:
    if hasUrl(feeds, feed.url): inc result.skipped
    else:
      feeds.add(feed)
      inc result.added

proc importSummary*(added, skipped: int): string =
  result = $added & (if added == 1: " feed" else: " feeds") & " imported"
  if skipped > 0: result.add(" (" & $skipped & " already present)")
  result.add(".")
