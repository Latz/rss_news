## Glue between the shared feed loader (feedcore) and this app: re-exports the
## loader API the app needs and names the default User-Agent. The conversion
## FeedItem -> Headline lives in midashigawa_common/model.


from feedcore/types as core import nil
from feedcore/fetcher as fc import nil
from feedcore/fetchschedule as sched import nil

export fc.FetchPolicy, fc.NotifyProc, fc.fetchAllAsync, fc.pollResults, fc.checkFeed,
       sched.withoutConditionalForUncached, core.FeedItem

const DefaultUserAgent* = "Midashigawa/1.0"
