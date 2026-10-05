## Data types passed between the feed loader (feedcore) and the ticker widget,
## the same in both MidashiGawa programs.

import std/[times, tables]
import feedcore/types as core
from feedcore/fetchschedule as sched import nil

export core.FeedState, core.defaultFeedState # per-feed HTTP state lives in feedcore

type
  Headline* = object
    title*: string
    link*: string
    summary*: string
    feedTitle*: string
    published*: string
    publishedTime*: Time # parsed from published; only used to sort/cap a
                         # feed's own items newest-first, not for old/new age
                         # comparisons -- those use firstSeenTime below.
    isNew*: bool # set by the ticker widget, not the fetcher -- true if this
                 # item wasn't present in a previous refresh's headlines
    isHighlighted*: bool # set by markHighlights -- the title matches a global or
                         # feed-specific highlight keyword; a draw-time color choice
    firstSeenTime*: Time # set by the ticker widget the first time this headline
                         # (by headlineKey) was ever shown, persisted across
                         # restarts (seen.json) -- what "old" measures from,
                         # deliberately not the feed's own publishedTime.
    guid*: string # <guid> (RSS) / <id> (Atom), verbatim, "" if the feed has none
    feedUrl*: string # the configured feed URL this item came from; namespaces
                     # guid/content-hash dedup keys across feeds

  FeedResult* = object
    url*: string
    ok*: bool
    error*: string
    items*: seq[Headline]
    notModified*: bool # true only for a 304 short-circuit: ok=true and items=@[]
                       # means "feed unchanged", NOT "feed is empty"
    newState*: core.FeedState # this feed's state after this attempt

proc toHeadline*(item: core.FeedItem): Headline =
  Headline(title: item.title, link: item.link, summary: item.summary,
           feedTitle: item.feedTitle, published: item.published,
           publishedTime: item.publishedTime, guid: item.guid, feedUrl: item.feedUrl)

proc toResults*(results: seq[core.FeedResult]): seq[FeedResult] =
  for fetched in results:
    var converted = FeedResult(url: fetched.url, ok: fetched.ok, error: fetched.error,
                               notModified: fetched.notModified, newState: fetched.newState)
    for item in fetched.items: converted.items.add(item.toHeadline())
    result.add(converted)

proc mergeResults*(allUrls: seq[string], fresh: seq[core.FeedResult],
                   lastGoodItems: var Table[string, seq[core.FeedItem]]): seq[FeedResult] =
  ## feedcore's mergeFetchResults (one result per URL; failed, skipped and 304
  ## feeds get their last good items), converted to Headlines.
  toResults(sched.mergeFetchResults(allUrls, fresh, lastGoodItems))
