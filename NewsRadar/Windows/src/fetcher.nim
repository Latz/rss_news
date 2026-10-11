## The shared feed loader's API as NewsRadar uses it (fetching, parsing, scheduling and merging live in feedcore),
## plus the app's User-Agent.
from feedcore/types import FeedItem, FeedResult, FeedState
from feedcore/fetcher import FetchPolicy, NotifyProc, fetchAllAsync, pollResults
from feedcore/fetchschedule import withoutConditionalForUncached, mergeFetchResults
from feedcore/statestore import loadFeedStates, saveFeedStates, pruneFeedStates

export FeedItem, FeedResult, FeedState, FetchPolicy, NotifyProc, fetchAllAsync, pollResults,
       withoutConditionalForUncached, mergeFetchResults, loadFeedStates, saveFeedStates, pruneFeedStates

const DefaultUserAgent* = "NewsRadar/0.1 (+Windows; RSS reader)"
