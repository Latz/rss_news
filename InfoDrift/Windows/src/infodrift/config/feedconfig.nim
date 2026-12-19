## A single feed's configuration and the helpers that work on a feed list:
## lookups by URL, display-name resolution, and change detection between two
## feed lists (used to decide whether a refetch or just a redisplay is due).

import std/strutils
import ../model

type
  FeedConfig* = object
    ## One entry of the user's feed list (persisted in config.json).
    url*: string         # feed address; also the key for per-feed state and results
    customName*: string  # shown as the headline prefix instead of the feed's own title; "" = use that
    title*: string       # the feed's own channel title, learned from a fetch/test ("" = not known yet)
    enabled*: bool       # disabled feeds are neither fetched nor shown
    lastStatus*: string  # "Untested", "OK", "404 Not Found", ... (see the feed manager)
    excludeTitles*: seq[string] # headlines containing any of these (case-insensitive) are hidden, this feed only
    highlightTitles*: seq[string] # headlines containing any of these (case-insensitive) are highlighted, this feed only
    refreshIntervalMinutes*: int # 0 = use Config.refreshIntervalMinutes; otherwise this feed's own polling cadence
    minItemsPerFeed*: int # 0 = use Config.minItemsPerFeed; otherwise this feed's own minimum of always-kept headlines

proc newFeed*(url: string, customName = ""): FeedConfig =
  ## A new, enabled feed that hasn't been tested yet.
  FeedConfig(url: url, customName: customName, enabled: true, lastStatus: "Untested")

proc enabledUrls*(feeds: seq[FeedConfig]): seq[string] =
  ## URLs of the feeds that are fetched and shown, in list (= ticker) order.
  for feed in feeds:
    if feed.enabled: result.add(feed.url)

proc allUrls*(feeds: seq[FeedConfig]): seq[string] =
  ## URLs of all feeds, enabled or not.
  for feed in feeds: result.add(feed.url)

proc displayName*(feed: FeedConfig): string =
  ## What the feed list shows: the custom name, else the feed's own channel
  ## title, else the URL.
  if feed.customName.len > 0: feed.customName
  elif feed.title.len > 0: feed.title
  else: feed.url

proc isFeedUrl*(url: string): bool =
  ## What the feed dialogs accept: an http(s) URL with something after the scheme.
  let lower = url.strip().toLowerAscii()
  (lower.startsWith("http://") and lower.len > 7) or (lower.startsWith("https://") and lower.len > 8)

proc stripUtmSource(url: string): string =
  ## shortcut: copy of feedcore/feedrules.stripUtmSource (InfoDrift has no feedcore path), merge when it gets one.
  let hashAt = url.find('#')
  let fragment = if hashAt >= 0: url[hashAt .. ^1] else: ""
  let beforeFragment = if hashAt >= 0: url[0 ..< hashAt] else: url
  let queryAt = beforeFragment.find('?')
  if queryAt < 0: return url
  var kept: seq[string]
  for param in beforeFragment[queryAt + 1 .. ^1].split('&'):
    let lower = param.toLowerAscii()
    if param.len > 0 and not (lower.startsWith("utm_source=") or lower == "utm_source"): kept.add param
  result = beforeFragment[0 ..< queryAt]
  if kept.len > 0: result.add "?" & kept.join("&")
  result.add fragment

proc normalizeFeedUrl*(url: string): string =
  ## A bare pasted domain ("example.com/feed") is as valid a paste as a full
  ## URL, so if there's no scheme at all, assume https:// rather than reject it.
  let trimmed = stripUtmSource(url.strip())
  if trimmed.len > 0 and not trimmed.toLowerAscii().startsWith("http://") and
     not trimmed.toLowerAscii().startsWith("https://"):
    "https://" & trimmed
  else:
    trimmed

proc customNameFor*(feeds: seq[FeedConfig], url: string): string =
  ## The user's custom name for `url`, or "" (also for unknown URLs).
  for feed in feeds:
    if feed.url == url: return feed.customName

proc withFeedNames*(feeds: seq[FeedConfig], results: seq[FeedResult]): seq[FeedResult] =
  ## A feed's custom name replaces its own title as the headline prefix.
  result = results
  for feedResult in result.mitems:
    let name = customNameFor(feeds, feedResult.url)
    if name.len > 0:
      for headline in feedResult.items.mitems: headline.feedTitle = name

proc excludeTitlesFor*(feeds: seq[FeedConfig], url: string): seq[string] =
  ## The feed's own exclude keywords (empty for unknown URLs).
  for feed in feeds:
    if feed.url == url: return feed.excludeTitles

proc highlightTitlesFor*(feeds: seq[FeedConfig], url: string): seq[string] =
  ## The feed's own highlight keywords (empty for unknown URLs).
  for feed in feeds:
    if feed.url == url: return feed.highlightTitles

proc effectiveRefreshMinutes*(feed: FeedConfig, globalMinutes: int): int =
  ## A feed's own polling cadence, falling back to the app-wide default when
  ## it hasn't set one (refreshIntervalMinutes == 0).
  if feed.refreshIntervalMinutes > 0: feed.refreshIntervalMinutes else: globalMinutes

proc effectiveMinItems*(feed: FeedConfig, globalMin: int): int =
  ## How many of the newest headlines are exempt from age removal: the feed's
  ## own value, falling back to the app-wide default when it hasn't set one.
  if feed.minItemsPerFeed > 0: feed.minItemsPerFeed else: globalMin

proc learnFeedMeta*(feeds: var seq[FeedConfig], fetched, merged: seq[FeedResult]): bool =
  ## Records each feed's status ("OK" or the error text) from this cycle's
  ## fetch results and its own channel title from the merged (fetched or
  ## cached) items. True when anything changed and the config needs saving.
  # 1) status column: "OK" or the error text of this cycle's attempt
  for fetchResult in fetched:
    let status = if fetchResult.ok: "OK" else: fetchResult.error
    for feed in feeds.mitems:
      if feed.url == fetchResult.url and feed.lastStatus != status:
        feed.lastStatus = status
        result = true
  # 2) the feed's own channel title, taken from its first item's prefix
  for feedResult in merged:
    if feedResult.items.len > 0 and feedResult.items[0].feedTitle.len > 0:
      for feed in feeds.mitems:
        if feed.url == feedResult.url and feed.title != feedResult.items[0].feedTitle:
          feed.title = feedResult.items[0].feedTitle
          result = true

proc fetchSetChanged*(before, after: seq[FeedConfig]): bool =
  ## Whether the list of *enabled* feed URLs differs (order matters: it is the
  ## ticker order) -- names and statuses don't need a refetch.
  enabledUrls(before) != enabledUrls(after)

proc feedNamesChanged*(before, after: seq[FeedConfig]): bool =
  ## Whether a display-only setting changed that needs a redisplay but not a
  ## refetch: custom name, exclude keywords, or highlight keywords.
  # compare per feed of the new list `b` against the old list `a`, looked up by URL
  for feed in after:
    if customNameFor(before, feed.url) != feed.customName: return true
    if excludeTitlesFor(before, feed.url) != feed.excludeTitles: return true
    if highlightTitlesFor(before, feed.url) != feed.highlightTitles: return true
    for old in before:
      if old.url == feed.url and old.minItemsPerFeed != feed.minItemsPerFeed: return true

proc feedSummary*(feeds: seq[FeedConfig]): string =
  ## "5 feeds configured (4 active)"
  let count = feeds.len
  $count & (if count == 1: " feed" else: " feeds") & " configured (" & $enabledUrls(feeds).len & " active)"
