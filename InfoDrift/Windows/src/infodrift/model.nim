## Shared data types passed between the feed fetcher and the ticker widget.

import std/times

type
  Headline* = object
    ## One news item as shown in the ticker.
    title*: string       # plain-text headline (HTML already stripped)
    link*: string        # article URL opened on click
    summary*: string     # plain-text description shown in the hover tooltip
    feedTitle*: string   # title of the feed it came from (bold prefix)
    published*: string   # publish date exactly as the feed gave it
    publishedTime*: Time # parsed from published; only used to sort/cap a
                         # feed's own items newest-first (see fetcher.nim),
                         # not for old/new age comparisons -- those use
                         # firstSeenTime below instead.
    isNew*: bool # set by the ticker widget, not the fetcher -- true if this
                 # item wasn't present in a previous refresh's headlines
    isHighlighted*: bool # set by markHighlights (config.nim) -- true if the
                         # title matches a global or feed-specific highlight
                         # keyword; purely a draw-time color choice
    firstSeenTime*: Time # set by the ticker widget the first time this
                         # headline (by headlineKey) was ever shown, and
                         # persisted across restarts (see seen.json) --
                         # what "old" actually measures from, deliberately
                         # not the feed's own publishedTime: a story can be
                         # old news the day it's published, or still show
                         # up in a feed days after first appearing there.
    guid*: string # <guid> (RSS) / <id> (Atom), verbatim, "" if the feed
                  # doesn't provide one -- see feedparse.nim. Used by
                  # tickerlayout.headlineKey as the preferred dedup identity.
    feedUrl*: string # the configured feed URL this item came from; stamped
                     # by fetcher.nim after parsing (feedparse.nim itself has
                     # no notion of "which feed"). Namespaces guid/content-hash
                     # dedup keys so identical guids in unrelated feeds don't
                     # collide.

  FeedState* = object
    ## Per-feed HTTP-caching/backoff state, persisted across restarts in
    ## feedstate.json (see config.nim's loadFeedStates/saveFeedStates) and
    ## keyed there by feed URL.
    etag*: string          # raw ETag as last received; "" if the host never
                           # sent one -- never synthesized locally.
    lastModified*: string  # raw Last-Modified as last received; "" if never
                           # sent -- never synthesized locally.
    lastCheckedAt*: Time   # updated on every attempt, including a skipped,
                           # 304, or errored one.
    lastSuccessAt*: Time   # updated only on a fresh 200 with a body that
                           # parsed successfully.
    consecutiveNoChangeCount*: int # consecutive 304s, or 200s that parsed
                                   # but yielded no item newer than what was
                                   # already seen -- drives the adaptive
                                   # "scale down polling for a quiet feed"
                                   # backoff. Reset to 0 the moment a poll
                                   # does yield a new item.
    consecutiveErrorCount*: int    # consecutive transport failures / 5xx /
                                   # 429s / parse failures -- drives
                                   # exponential error backoff. Never causes
                                   # disablement (only 404/410 does).
    consecutive404Count*: int      # consecutive 404/410 responses -- once
                                   # this crosses Config.feedDisableAfterNotFoundCount,
                                   # `disabled` is set.
    nextEligibleCheck*: Time # absolute time; the feed is skipped by a
                             # scheduled (non-bypassing) refresh cycle until
                             # now >= this.
    disabled*: bool # set once consecutive404Count crosses the configured
                    # threshold; a feed in this state is only ever retried by
                    # a bypassDisabled fetch (the manual "Refresh" menu
                    # action) -- there's no other UI to surface/clear this.
    lastStatus*: int # last observed HTTP status code; 0 for a transport-level
                     # failure that never got a response.

  FeedResult* = object
    ## Outcome of one fetch attempt for one feed.
    url*: string           # the configured feed URL
    ok*: bool              # false on transport/HTTP/parse failure (see `error`)
    error*: string         # human-readable failure reason; "" when ok
    items*: seq[Headline]  # parsed items (empty for a 304 or a failure)
    notModified*: bool # true only for a 304 short-circuit: ok=true and
                       # items=@[] here means "feed unchanged since last
                       # check", NOT "feed is empty" -- callers must not
                       # treat the two the same (see fetcher.mergeFetchResults).
    newState*: FeedState # this feed's FeedState after this attempt; the
                         # caller merges it into its persisted state table.

proc defaultFeedState*(): FeedState =
  ## A brand-new/never-checked feed is always due immediately.
  FeedState(nextEligibleCheck: fromUnix(0))
