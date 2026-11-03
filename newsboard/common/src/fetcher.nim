## Glue between the shared feed loader (feedcore) and the board: feedcore
## produces FeedItems, the board stores Headlines. Fetching, parsing,
## scheduling and merging all live in feedcore -- this module only converts at
## the boundary.

import ./[model, config]
import feedcore/types
from feedcore/fetcher import FetchPolicy, NotifyProc, fetchAllAsync, pollResults, checkFeed
from feedcore/fetchschedule import withoutConditionalForUncached, mergeFetchResults

export FetchPolicy, NotifyProc, fetchAllAsync, pollResults, checkFeed,
       withoutConditionalForUncached, mergeFetchResults, FeedItem, FeedResult

export DefaultUserAgent

proc toHeadline*(item: FeedItem): Headline =
  Headline(title: item.title, link: item.link, summary: item.summary, imageUrl: item.imageUrl,
           body: item.body, feedTitle: item.feedTitle, author: item.author, published: item.published,
           publishedTime: item.publishedTime, guid: item.guid, feedUrl: item.feedUrl, feedPos: item.feedPos,
           category: feedCategory(item.categories))
