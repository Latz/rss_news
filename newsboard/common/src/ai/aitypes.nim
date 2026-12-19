## Limits and value types shared by the AI request builder (aiprompt), the response parser (airesponse) and the HTTP call
## (aiservice).

import ../model

const
  MaxSnippetChars* = 200
  MaxTitleChars*   = 200
  MaxAiTries*      = 2      # failed attempts per article before it stays raw for good
  KnownIdBase*     = 1000   # ids of already-rated context articles start above this
  MaxKnown*        = 12     # at most this many related, recently rated stories are sent as clustering context
  SummaryMinScore* = 6      # the one-line summary is only requested from this score on (rows show titles only)
  KnownMaxAgeSecs* = 24 * 3600
  MaxKnownTitleChars* = 80
  MaxHeadlineChars* = 140
  MaxReasoningChars* = 200
  MaxGroupTitles*  = 200    # newest rated story leads compared by the grouping request

type
  AiItem* = object
    id*: int                # position within the batch, echoed back by the model
    source*, age*, title*, snippet*: string

  AiRating* = object
    id*: int
    category*: string
    score*: int             # clamped to 1..10
    summary*: string
    storyRef*: int          # id of the lead article of the same story (own id / 0 = alone)
    headline*, reasoning*: string
    contentType*: string    # one of ContentTypes
    timeless*: bool         # exclusive interview / deep analysis: its value does not expire with the day

  AiOutcome* = object
    ok*: bool
    error*: string
    ratings*: seq[AiRating]
    grouping*: bool         # answer of the grouping request: `groups` instead of `ratings`
    groups*: seq[seq[int]]  # batch ids that report the same event
    usage*: TokenUsage
