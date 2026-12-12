## A single feed's configuration and the helpers that work on a feed list:
## lookups by URL, display-name resolution, and change detection between two
## feed lists (used to decide whether a refetch or just a redisplay is due).

import std/strutils
from feedcore/feedrules import stripUtmSource
import ../model
import ../i18n

type
  FeedConfig* = object
    url*: string
    customName*: string  # shown as the headline prefix instead of the feed's own title; "" = use that
    title*: string       # the feed's own channel title, learned from a fetch/test ("" = not known yet)
    enabled*: bool       # disabled feeds are neither fetched nor shown
    lastStatus*: string  # "Untested", "OK", "404 Not Found", ... (see the feed manager)
    excludeTitles*: seq[string] # headlines containing any of these (case-insensitive) are hidden, this feed only
    highlightTitles*: seq[string] # headlines containing any of these (case-insensitive) are highlighted, this feed only
    refreshIntervalMinutes*: int # 0 = use Config.refreshIntervalMinutes; otherwise this feed's own polling cadence
    minItemsPerFeed*: int # 0 = use Config.minItemsPerFeed; otherwise this feed's own minimum of always-kept headlines

proc newFeed*(url: string, customName = ""): FeedConfig =
  FeedConfig(url: url, customName: customName, enabled: true, lastStatus: "Untested")

proc displayStatus*(status: string): string =
  ## `lastStatus` is stored (and compared) in English; the Status column shows it in the current language.
  ## Texts that are no known status (error messages of the fetch) stay as they are.
  case status
  of "Untested": tr("Untested")
  of "Testing...": tr("Testing...")
  of "OK": tr("OK")
  of "disabled": tr("disabled")
  of "waiting": tr("waiting")
  else:
    if status.startsWith("HTTP ") and status.endsWith(" errors)") and '(' in status:
      let open = status.rfind('(')
      let count = status[open + 1 ..< status.len - " errors)".len]
      trf("{0} ({1} errors)", status[0 ..< open].strip(), count)
    else: status

proc enabledUrls*(feeds: seq[FeedConfig]): seq[string] =
  for feed in feeds:
    if feed.enabled: result.add(feed.url)

proc allUrls*(feeds: seq[FeedConfig]): seq[string] =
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
  for feed in feeds:
    if feed.url == url: return feed.excludeTitles

proc highlightTitlesFor*(feeds: seq[FeedConfig], url: string): seq[string] =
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
  for fetchResult in fetched:
    let status = if fetchResult.ok: "OK" else: fetchResult.error
    for feed in feeds.mitems:
      if feed.url == fetchResult.url and feed.lastStatus != status:
        feed.lastStatus = status
        result = true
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
  for feed in after:
    if customNameFor(before, feed.url) != feed.customName: return true
    if excludeTitlesFor(before, feed.url) != feed.excludeTitles: return true
    if highlightTitlesFor(before, feed.url) != feed.highlightTitles: return true
    for old in before:
      if old.url == feed.url and old.minItemsPerFeed != feed.minItemsPerFeed: return true

proc feedSummary*(feeds: seq[FeedConfig]): string =
  ## "5 feeds configured (4 active)"
  let count = feeds.len
  trn("{0} feed configured ({1} active)", "{0} feeds configured ({1} active)", count, enabledUrls(feeds).len)
