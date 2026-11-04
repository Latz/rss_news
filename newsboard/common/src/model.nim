## Shared data types: articles (Headline; the feed loader's FeedItem is converted in fetcher.nim).

import std/[times, strutils]
from std/unicode import toLower, runeLen, lastRune, isAlpha
from feedcore/types import FeedState, defaultFeedState, MaxBodyBytes

export FeedState, defaultFeedState, MaxBodyBytes # loader types live in feedcore

const
  FallbackCategory* = "Sonstiges"   # the AI's category when nothing fits; never gets a tab
  MaxTabs* = 8                       # category tabs next to "Alle": preferred ones first, the AI fills the rest
  MaxCategoryChars* = 24
  EditorialTopSlots* = 3        # the first places of an editorially sorted feed
  EditorialKeepSlots* = 6       # still "near the top" for the long-on-top signal
  ContentTypes* = ["breaking", "analysis", "roundup", "sponsored", "standard"]
    ## AI classification of an article: breaking = real breaking news / first report,
    ## analysis = technical or in-depth analysis, roundup = link dump / weekly review /
    ## podcast episode without news of its own, sponsored = advertising, standard = rest.

type
  Headline* = object
    title*: string
    link*: string
    summary*: string        # plain-text teaser from the feed (RSS description / Atom summary)
    imageUrl*: string       # lead image of the article from the feed (enclosure / media:* / first <img>), "" if none
    body*: string           # plain text of the feed's full content (content:encoded / Atom content), "" if none
    feedTitle*: string      # source name shown in the badge (overridden by feeds.json "name")
    author*: string         # the feed's byline (dc:creator / author / itunes:author) as delivered, "" if none
    published*: string
    publishedTime*: Time    # parsed from `published` (epoch 0 if unparseable)
    guid*: string
    feedUrl*: string        # stamped by fetchschedule.stampFeedUrl
    category*: string       # feeds.json category, replaced by the AI's category if it returns one
    firstSeenTime*: Time    # when this app first saw the article (fallback sort key)
    aiDone*: bool           # true once the AI has rated this article
    aiTries*: int           # failed AI attempts so far (capped, see aiservice.MaxAiTries)
    score*: int             # importance 1..10 (AI) or 0 = unrated
    aiSummary*: string      # one-line summary from the AI ("" -> fall back to `summary`)
    heroTitle*: string      # neutral headline written by the AI ("" -> show `title`)
    reasoning*: string      # the AI's one-sentence reason for the score (only if enabled)
    emb*: seq[int16]        # quantised embedding (x10000) of title + teaser; @[] = not embedded
    contentType*: string    # one of ContentTypes ("" = unclassified = standard)
    timeless*: bool         # AI: exclusive interview / deep analysis -- exempt from the age penalty
    clusterOf*: string      # headlineKey of the lead article of this story ("" = own lead)
    mentions*: int          # transient (not persisted): publishers covering the same story, see dedup.countMentions
    burst*: int             # transient: publishers covering it within 2 h around this article (countMentions)
    feedPos*: int           # 1-based place in an editorially sorted feed (latest fetch), 0 = unknown / chronological feed
    topSince*: int64        # unix time since when it stays in the first EditorialKeepSlots places, 0 = not there

proc sameCategory*(first, second: string): bool =
  ## Category names compare case-insensitively ("umwelt" is "Umwelt").
  first.len > 0 and first.toLowerAscii() == second.toLowerAscii()

const CategoryFillers = ["in", "im", "am", "an", "auf", "aus", "bei", "für", "mit", "nach", "von", "vom", "zu", "zum", "zur",
                         "und", "oder", "der", "die", "das", "des", "dem", "den", "&", "-", "–", "of", "and", "the", "for", "at", "on", "to"]

proc clipCategory*(name: string): string =
  ## At most MaxCategoryChars bytes, cut after the last whole word that fits and without a dangling filler word, so a
  ## long feed category meets its short form: "Polizei und Feuerwehr in Bayern" -> "Polizei und Feuerwehr".
  if name.len <= MaxCategoryChars: return name
  var kept: seq[string]
  var length = 0
  for word in name.splitWhitespace():
    let added = (if kept.len > 0: 1 else: 0) + word.len
    if length + added > MaxCategoryChars: break
    kept.add word
    length += added
  while kept.len > 1 and kept[^1].toLowerAscii() in CategoryFillers: kept.setLen(kept.len - 1)
  if kept.len > 0: return kept.join(" ")
  var cut = MaxCategoryChars   # one word longer than the limit: cut it, but never inside a UTF-8 sequence
  while cut > 0 and (name[cut].ord and 0xC0) == 0x80: dec cut
  name[0 ..< cut]

const
  MaxExcludedTerms* = 30
  MaxTermChars* = 40
  MinTermChars* = 3  # shorter exclusion terms only match a category name, never a word in a title

proc isExcluded*(headline: Headline, terms: seq[string]): bool =
  ## The reader's exclusion list: a term hits the story when it is the AI's category (case-insensitive)
  ## or a word in the title. Title matches start at a word boundary and may continue ("Sport" hits
  ## "Sportler" and "Fussball-EM", not "Transport").
  if terms.len == 0: return false
  let title = headline.title.toLower()
  for term in terms:
    if sameCategory(term, headline.category): return true
    let needle = term.toLower()
    if needle.runeLen < MinTermChars: continue
    var start = title.find(needle)
    while start >= 0:
      var boundary = start == 0
      if not boundary:
        let before = lastRune(title, start - 1)[0]
        boundary = not (before.isAlpha or (before.int < 128 and char(before.int) in Digits))
      if boundary: return true
      start = title.find(needle, start + 1)

const MaxAuthorChars* = 60   # longer "names" are sentences or tag lists, not a byline

proc authorNames*(author: string): seq[string] =
  ## The people in a feed's byline: "jane@example.org (Jane Doe)" -> Jane Doe, "Von A und B" -> A, B.
  ## Bare e-mail addresses are dropped; names repeat at most once (case-insensitive).
  var text = author.strip()
  let open = text.find('(')
  if open > 0 and text.endsWith(")") and '@' in text[0 ..< open]: text = text[open + 1 .. ^2]
  for prefix in ["By ", "by ", "Von ", "von "]:
    if text.startsWith(prefix): text = text[prefix.len .. ^1]
  for separator in [" and ", " und ", " & ", " / ", ";", "|"]:
    text = text.replace(separator, ",")
  var lowered: seq[string]
  for part in text.split(','):
    let name = part.strip(chars = Whitespace + {'-', ':'})   # "DIE ZEIT: News -"
    if name.len == 0 or '@' in name or name.runeLen > MaxAuthorChars: continue
    if name.toLower() in lowered: continue
    lowered.add(name.toLower())
    result.add(name)

proc hasAuthor*(headline: Headline, name: string): bool =
  ## `name` is one of the people in the article's byline (case-insensitive).
  let wanted = name.toLower()
  for candidate in authorNames(headline.author):
    if candidate.toLower() == wanted: return true

proc displayTime*(h: Headline): Time =
  ## The time an article is sorted/shown by: its publish time, else when we first saw it.
  if h.publishedTime.toUnix() > 0: h.publishedTime else: h.firstSeenTime

type
  SignalKind* = enum
    ## Explicit reader feedback on an article (context menu).
    skSave,      ## "Merken": more like this
    skDismiss    ## "Ausblenden": less like this, and the story disappears

  TopicHints* = object
    ## The reader's learned topics, distilled by the AI from saved / opened / dismissed articles
    ## (ai/topics.nim) and sent along with every rating request. Persisted in topics.json.
    boost*, suppress*: seq[string]
    updatedAt*: int64    # unix time of the last distillation (0 = never)
    pending*: int        # new signals since then

  ClickStats* = object
    ## How often the reader clicked articles of each category / source
    ## (time-weighted: a click loses half its weight every ClickHalfLifeDays). Sent to the AI instead of titles.
    total*: int         # raw number of clicks in the log
    categories*, sources*: seq[tuple[name: string, n: float]]   # time-weighted click count, highest first

type
  TokenUsage* = object
    ## What one API call cost, as reported by the API's `usage` block.
    promptTokens*, cachedTokens*, completionTokens*: int
