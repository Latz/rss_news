## Shared data types passed between the feed fetcher and the ticker widget.

import std/times

type
  Headline* = object
    title*: string
    link*: string
    summary*: string
    feedTitle*: string
    published*: string
    publishedTime*: Time # parsed from published; only used to sort/cap a
                         # feed's own items newest-first (see fetcher.nim),
                         # not for old/new age comparisons -- those use
                         # firstSeenTime below instead.
    isNew*: bool # set by the ticker widget, not the fetcher -- true if this
                 # item wasn't present in a previous refresh's headlines
    firstSeenTime*: Time # set by the ticker widget the first time this
                         # headline (by headlineKey) was ever shown, and
                         # persisted across restarts (see seen.json) --
                         # what "old" actually measures from, deliberately
                         # not the feed's own publishedTime: a story can be
                         # old news the day it's published, or still show
                         # up in a feed days after first appearing there.

  FeedResult* = object
    url*: string
    ok*: bool
    error*: string
    items*: seq[Headline]
