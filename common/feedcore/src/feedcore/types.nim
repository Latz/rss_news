## Data types shared by every feedcore module and its consumers. `FeedItem` is
## what the parser produces (feed-derived fields only); apps keep their own
## richer article type (UI flags, AI scores, ...) and convert at the fetch
## boundary.

import std/[times, strutils]

const MaxServerHintSec* = 6 * 3600 ## cap of FeedState.serverHintSec: a server cannot park a feed for longer
const MaxBodyBytes* = 1200 ## cap of FeedItem.body (plain text, cut on a UTF-8 boundary)
const MaxHtmlBytes* = 400_000 ## cap of FeedItem.html

proc httpLinkOnly*(link: string): string =
  ## `link` if it is an http(s) URL, else "": feed data is untrusted and apps hand links to ShellExecute / xdg-open,
  ## which would start a program for file:, ms-msdt: and the like.
  let lowered = link.toLowerAscii()
  if lowered.startsWith("http://") or lowered.startsWith("https://"): link else: ""

type
  FeedItem* = object
    title*: string
    link*: string
    summary*: string      # plain-text teaser (RSS description / Atom summary)
    body*: string         # plain text of the full content (content:encoded / Atom content), "" if none
    imageUrl*: string     # lead image (enclosure / media:* / first <img>), "" if none
    thumbUrl*: string     # a smaller variant of the lead image for thumbnails (see feedparse.thumbUrlOf), "" = use imageUrl
    feedTitle*: string
    published*: string    # verbatim date string
    publishedTime*: Time  # parsed from `published`; epoch 0 if unparseable
    guid*: string         # <guid> (RSS) / <id> (Atom), "" if the feed has none
    feedUrl*: string      # stamped after parsing (fetchschedule.stampFeedUrl)
    feedPos*: int         # 1-based document position in an editorially ordered feed, 0 = chronological
    hasGeo*: bool         # the item carries explicit coordinates (georss:point / geo:lat+geo:long)
    geoLat*, geoLon*: float  # valid only when hasGeo (always inside -90..90 / -180..180)
    categories*: seq[string]  # <category> text (RSS) / term (Atom), plain text, empty ones dropped
    author*: string       # dc:creator / author (RSS), author/name (Atom), plain text, "" if none
    html*: string         # raw markup of the full content (content:encoded / Atom content, else description/summary); only filled when the caller asks for it (parseFeed keepHtml = true)

  FeedState* = object
    ## Per-feed HTTP-caching/backoff state; apps persist it keyed by feed URL.
    etag*: string          # raw ETag as last received, never synthesized
    lastModified*: string  # raw Last-Modified as last received, never synthesized
    lastCheckedAt*: Time   # every attempt, including skipped/304/errored ones
    lastSuccessAt*: Time   # fresh 200 with a body that parsed
    consecutiveNoChangeCount*: int # 304s / 200s without new items -- drives quiet-feed backoff
    consecutiveErrorCount*: int    # transport failures / 5xx / 429 / parse failures
    consecutive404Count*: int      # 404/410 in a row; crossing the threshold sets `disabled`
    nextEligibleCheck*: Time
    disabled*: bool
    lastStatus*: int       # last HTTP status, 0 = no response
    redirectUrl*: string   # target of a permanent redirect (301/308) learned from this feed URL: requested instead of it, "" = none
    serverHintSec*: int    # minimum poll interval the server asked for (RSS <ttl>, Cache-Control max-age, Expires), 0 = none
    bodyHash*: uint64      # hash of the last 200 body that parsed (see bodyHashOf): an identical body is answered like a 304, 0 = none

  FeedResult* = object
    url*: string
    ok*: bool
    error*: string
    items*: seq[FeedItem]
    notModified*: bool     # 304: ok with no items means "unchanged", NOT "empty"
    newState*: FeedState   # the feed's state after this attempt

proc defaultFeedState*(): FeedState =
  ## A never-checked feed is due immediately.
  FeedState(nextEligibleCheck: fromUnix(0))
