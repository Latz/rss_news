## Pure view logic (no Win32): which article is the hero, which fill the
## compact rows, the window regions, hit-testing and relative timestamps.

import std/[times, algorithm, unicode, tables, sets, math, sequtils, strutils]
import ../model, ../config, ../dedup, ../localrank, ../i18n
from ../ai/aiprompt import clip

type
  Box* = object
    x*, y*, w*, h*: float32

  ClusterInfo* = object
    ## Everything the UI needs about a story: the lead article plus the other
    ## articles of the same story that were folded into it.
    members*: int         # articles in the story, lead included
    others*: seq[string]  # distinct source names besides the lead's own
    sourceIdx*: seq[int]  # board index of one article per other publisher (parallel to `others`), newest first
    pubs*: seq[string]    # independent publishers in the story, lead's first
    effScore*: int        # AI score, +1 per extra source (max +2), +/- time adjustment, within 1..10
    latest*: Time         # newest member's time -- what the story is sorted by

  HeroLock* = object
    ## The story currently pinned as hero of a tab and since when (see selectView).
    key*: string          # headlineKey of the lead article, "" = nothing pinned
    since*: Time

  View* = object
    hero*: int            # board index, -1 if the tab has no articles
    heroKey*: string      # headlineKey of the hero ("" if none), for the caller's HeroLock
    rows*: seq[int]       # board indices, newest first
    info*: Table[int, ClusterInfo]  # for the hero and the rows (keyed by board index)
    hidden*: int          # rated stories below the minimum score, not shown
    excluded*: int        # stories hit by the reader's exclusion list, not shown
    leadScores*: seq[tuple[key: string, score: int]]  # trendKey + effective score of every shown story (for trend.recordScores)

  Regions* = object
    tabBar*, hero*, status*: Box
    rows*: seq[Box]
    closeBtn*, trayBtn*, gearBtn*: Box

const
  Pad* = 16'f32
  TabBarH* = 44'f32
  StatusH* = 44'f32   # two lines: board / AI state, and where the articles come from
  BreakingScore* = 10  # effective score from which a story gets the breaking accent (= 100/100)
  HeroH* = 184'f32
  MaxPerSource* = 2   # rows per feed before other feeds get a turn
  DiversityPenalty* = 1.0   # score points a row loses per article of its topic already shown
  AgePenaltyPerDay* = 1.0   # score points a story loses per day of age when picking rows
  FreshHours*       = 6     # stories younger than this get FreshBonus
  StaleHours*       = 24    # stories older than this lose StalePenalty (unless timeless)
  FreshBonus*       = 1     # = +10..15 on a 100-point scale
  StalePenalty*     = 2     # = -20 on a 100-point scale
  RoundupCap*       = 5     # link dumps / weekly reviews / podcasts never score above this (= 50/100)
  PreferredBonus*   = 1     # breaking news, first reports and technical analyses are preferred
  PreferredCategoryBonus* = 1   # stories in one of the reader's preferred categories
  AvoidedCategoryPenalty* = 1   # ... and the opposite: categories the reader wants to see less of
  UnratedScore*     = 4.0   # stand-in score of a story the AI has not rated (yet / at all)
  HeuristicMaxScore* = 7    # fallback scores stay below a confident AI top rating
  MentionWeight     = 1.0   # fallback score: + ln(publishers covering the story)
  TitleWeight       = 2.0   # fallback score: points per 60 title characters beyond TypicalTitleChars
  TypicalTitleChars* = 72   # mean title length of the measured feeds: no bonus, no penalty
  MaxTitleCharsCounted* = 120   # longer titles get no further bonus
  AgeWeightPerHour  = 0.1   # fallback score: points lost per hour of age
  HeroAgePenaltyPerHour* = 0.25   # hero choice only: rank points a story loses per hour beyond FreshHours

proc contains*(box: Box, pointX, pointY: float32): bool =
  pointX >= box.x and pointX < box.x + box.w and pointY >= box.y and pointY < box.y + box.h

const AuthorTabPrefix* = "author:"   # tab id of an author page: the prefix plus the name (never a category name)

proc authorTab*(name: string): string = AuthorTabPrefix & name

proc isAuthorTab*(tab: string): bool = tab.len > AuthorTabPrefix.len and tab[0 ..< AuthorTabPrefix.len] == AuthorTabPrefix

proc tabAuthor*(tab: string): string =
  ## The name of an author page's tab, "" for any other tab.
  if tab.isAuthorTab: tab[AuthorTabPrefix.len .. ^1] else: ""

proc inTab(headline: Headline, tab: string): bool =
  if tab.isAuthorTab: headline.hasAuthor(tab.tabAuthor)
  else: tab == AllTab or sameCategory(headline.category, tab)

const HeroTextMaxChars* = 500   # most characters of article text the hero shows

const Abbreviations = ["z", "b", "d", "h", "u", "a", "dr", "prof", "nr", "bzw", "ca", "usw", "vs", "st", "hr", "fr", "mr", "mrs", "no"]

proc localSummary*(headline: Headline, maxChars = 140): string =
  ## One-line stand-in for the AI summary: the first sentence of a teaser that is longer than `maxChars`
  ## (cut on a word boundary when still too long). "" when the teaser is empty or short enough to show as it is.
  let text = strutils.splitWhitespace(if headline.summary.len > 0: headline.summary else: headline.body).join(" ")
  if text.len <= maxChars: return ""
  var firstEnd = text.len
  for pos in 0 ..< text.len - 1:
    if text[pos] notin {'.', '!', '?'} or text[pos + 1] != ' ': continue
    var wordStart = pos
    while wordStart > 0 and (text[wordStart - 1].isAlphaAscii or text[wordStart - 1] > ''): dec wordStart
    if text[pos] == '.' and text[wordStart ..< pos].toLowerAscii in Abbreviations: continue   # "z. B.", "Dr. Müller"
    firstEnd = pos + 1
    break
  clip(text[0 ..< firstEnd], maxChars)

proc heroText*(headline: Headline): string =
  ## Text under the hero headline: the feed's full content when it adds something beyond the
  ## teaser, else the AI's one-liner, else the teaser.
  if headline.body.len > headline.summary.len: headline.body
  elif headline.aiSummary.len > 0: headline.aiSummary
  else: (let local = localSummary(headline, HeroTextMaxChars); if local.len > 0: local else: headline.summary)

proc tooltipSources*(headline: Headline, info: ClusterInfo): seq[string] =
  ## Source names for the row tooltip: the row's own source first, then the other publishers of the story.
  let own = if headline.feedTitle.len > 0: headline.feedTitle else: publisherOf(headline)
  if own.len > 0: result.add(own)
  for name in info.others:
    if name.len > 0 and name notin result: result.add(name)

proc tooltipText*(headline: Headline): string =
  ## Short text for the row tooltip: the AI's one-liner, else the feed teaser, else the full content.
  if headline.aiSummary.len > 0: headline.aiSummary
  elif headline.summary.len > 0: (let local = localSummary(headline); if local.len > 0: local else: headline.summary)
  else: headline.body

const
  LongTopSeconds* = 2 * 3600   # on top of an editorial feed this long counts even a little further down
  EditorialBonus* = 1
  BurstMinPublishers* = 3      # publishers within dedup.BurstWindowSeconds for the burst bonus
  BurstMaxAgeSeconds* = 3 * 3600
  BurstBonus* = 1

proc editorialBonus*(headline: Headline, now: Time): int =
  ## +1 when the editors put the story near the top of their feed: in the first EditorialTopSlots places,
  ## or for at least LongTopSeconds within the first EditorialKeepSlots. 0 for chronological feeds.
  if headline.feedPos in 1 .. EditorialTopSlots: return EditorialBonus
  if headline.feedPos in 1 .. EditorialKeepSlots and headline.topSince > 0 and
     now.toUnix() - headline.topSince >= LongTopSeconds: return EditorialBonus
  0

proc burstBonus*(headline: Headline, ageSeconds: int64): int =
  ## +1 for a fresh story that BurstMinPublishers publishers bring within two hours: breaking character.
  if headline.burst >= BurstMinPublishers and ageSeconds <= BurstMaxAgeSeconds: BurstBonus else: 0

proc trendKey*(headline: Headline): string =
  ## Key of the story's score history: unrated stories get their own ("u:"), so the jump from the local
  ## estimate to the AI's rating never counts as rising.
  (if headline.aiDone: "" else: "u:") & headlineKey(headline)

proc heuristicRaw*(mentions: int, ageSeconds: int64, base: float = UnratedScore,
                   titleChars: int = TypicalTitleChars): float =
  ## Local stand-in for the AI score (API down, rate-limited, no key), unrounded and unbounded: `base`
  ## (UnratedScore, or what localrank.predictBase learned), raised by more publishers covering the story (log)
  ## and by a longer, more informative title, lowered as it ages.
  ## Weights fitted against AI ratings of 3 days of the reader's feeds (tools/rankbench.nim): within every
  ## source a longer title meant a higher AI score; short ones are glosses, features and teasers.
  let hours = max(ageSeconds, 0).float / 3600
  base + MentionWeight * ln(max(mentions, 1).float) +
    TitleWeight * (min(titleChars, MaxTitleCharsCounted) - TypicalTitleChars).float / 60 - AgeWeightPerHour * hours

proc heuristicScore*(mentions: int, ageSeconds: int64, base: float = UnratedScore,
                     titleChars: int = TypicalTitleChars): int =
  ## heuristicRaw as the shown score, 1..HeuristicMaxScore.
  clamp(int(round(heuristicRaw(mentions, ageSeconds, base, titleChars))), 1, HeuristicMaxScore)

proc isBreaking*(headline: Headline, info: ClusterInfo): bool =
  ## Rated story with an effective score of at least BreakingScore; an unrated one (no AI) counts at the heuristic maximum.
  if headline.aiDone: info.effScore >= BreakingScore
  else: headline.score == 0 and info.effScore >= HeuristicMaxScore

proc timeAdjust*(ageSecs: int64, timeless: bool): int =
  ## Score adjustment for the age of a story: fresh news is lifted, day-old news
  ## sinks, except for timeless pieces (exclusive interviews, deep analyses).
  if ageSecs < FreshHours * 3600: FreshBonus
  elif ageSecs > StaleHours * 3600 and not timeless: -StalePenalty
  else: 0

proc foldClusters(board: seq[Headline], byKey: Table[string, int]): Table[int, ClusterInfo] =
  ## per board index: the story it leads (members, newest time, the other publishers); folded articles add to their lead
  result = initTable[int, ClusterInfo]()
  for boardIndex, headline in board:
    result[boardIndex] = ClusterInfo(members: 1, latest: headline.displayTime(), pubs: @[publisherOf(headline)])
  for boardIndex, headline in board:
    let lead = leadIndex(board, byKey, boardIndex)
    if lead == boardIndex: continue
    var leadInfo = result[lead]
    inc leadInfo.members
    let publisher = publisherOf(headline)
    if publisher notin leadInfo.pubs:   # "independent" = a different publisher, not just a different feed
      leadInfo.pubs.add(publisher)
      leadInfo.others.add(if headline.feedTitle.len > 0: headline.feedTitle else: publisher)
      leadInfo.sourceIdx.add(boardIndex)
    if headline.displayTime() > leadInfo.latest: leadInfo.latest = headline.displayTime()
    result[lead] = leadInfo

proc scoreStories(board: seq[Headline], clusterInfo: var Table[int, ClusterInfo], now: Time,
                  preferred, avoided: seq[string], interest: InterestProfile, ratingModel: RatingModel,
                  feedBias: Table[string, int]) =
  ## the effective score of every story: the AI rating with bonuses, else the old rating, else the local fallback
  for boardIndex, headline in board:
    var storyInfo = clusterInfo[boardIndex]
    if headline.aiDone:
      var score = headline.score + min(storyInfo.others.len, 2) + timeAdjust((now - storyInfo.latest).inSeconds, headline.timeless)
      if headline.contentType in ["breaking", "analysis"]: score += PreferredBonus
      if preferred.anyIt(sameCategory(it, headline.category)): score += PreferredCategoryBonus
      if avoided.anyIt(sameCategory(it, headline.category)): score -= AvoidedCategoryPenalty
      score = clamp(score, 1, 10)
      if headline.contentType == "roundup": score = min(score, RoundupCap)
      storyInfo.effScore = score
    elif headline.score > 0:   # being re-rated: the previous rating stays visible
      storyInfo.effScore = headline.score
    else:   # unrated: local fallback from publishers, title and age
      var raw = heuristicRaw(max(storyInfo.pubs.len, headline.mentions), (now - storyInfo.latest).inSeconds,
                             predictBase(ratingModel, headline), headline.title.runeLen) +
                float(interestBonus(interest, headline) + editorialBonus(headline, now) +
                      burstBonus(headline, (now - storyInfo.latest).inSeconds))   # learned base + the reader's own interests
      # the reader's category wishes count without the AI too (the category is then the feed's own)
      if preferred.anyIt(sameCategory(it, headline.category)): raw += PreferredCategoryBonus.float
      if avoided.anyIt(sameCategory(it, headline.category)): raw -= AvoidedCategoryPenalty.float
      raw += feedBias.getOrDefault(headline.feedUrl).float   # the reader's weight for this feed
      storyInfo.effScore = clamp(int(round(raw)), 1, HeuristicMaxScore)
    if headline.aiDone or headline.score > 0:
      let bias = feedBias.getOrDefault(headline.feedUrl)   # the reader's weight for this feed
      if bias != 0: storyInfo.effScore = clamp(storyInfo.effScore + bias, 1, 10)
    clusterInfo[boardIndex] = storyInfo

proc collectCandidates(board: seq[Headline], byKey: Table[string, int], clusterInfo: Table[int, ClusterInfo],
                       tab: string, minScore: int, dismissed: HashSet[string], excluded: seq[string],
                       view: var View): seq[int] =
  ## board indices of the story leads shown in this tab, newest first; counts the hidden and excluded ones in `view`
  let authorPage = tab.isAuthorTab
  for boardIndex, headline in board:
    if (leadIndex(board, byKey, boardIndex) != boardIndex and not authorPage) or not inTab(headline, tab): continue
    if dismissed.len > 0 and headlineKey(headline) in dismissed: continue   # hidden by the reader
    if excluded.len > 0 and isExcluded(headline, excluded):   # the reader's exclusion list (category or title word)
      inc view.excluded
      continue
    if headline.contentType == "sponsored":   # advertising never shows, whatever the minimum score
      inc view.hidden
      continue
    if minScore > 0 and headline.aiDone and clusterInfo[boardIndex].effScore < minScore and not authorPage:
      inc view.hidden
      continue
    result.add(boardIndex)
  result.sort(proc(first, second: int): int = cmp(clusterInfo[second].latest.toUnix(), clusterInfo[first].latest.toUnix()))

proc pickHero(board: seq[Headline], clusterInfo: Table[int, ClusterInfo], candidates: seq[int], now: Time,
              heroMaxAgeSecs: int, lock: HeroLock, holdSeconds, breakScore: int, heroAgePenalty: float): int =
  let cutoff = now - initDuration(seconds = heroMaxAgeSecs)
  var best = -1
  var bestRank = 0.0
  for candidate in candidates: # newest-first, so ties on rank keep the newer story
    if clusterInfo[candidate].latest < cutoff: continue
    var heroRank = clusterInfo[candidate].effScore.float
    if not board[candidate].timeless:   # a story that is hours old yields to a fresh one of similar score
      let ageHours = (now - clusterInfo[candidate].latest).inSeconds.float / 3600.0
      heroRank -= heroAgePenalty * max(0.0, ageHours - FreshHours.float)
    if best < 0 or heroRank > bestRank: best = candidate; bestRank = heroRank
  result = if best >= 0: best else: candidates[0]
  if holdSeconds > 0 and lock.key.len > 0 and (now - lock.since).inSeconds < holdSeconds:
    for candidate in candidates:
      if headlineKey(board[candidate]) != lock.key: continue
      let lockedStillFresh = clusterInfo[candidate].latest >= cutoff
      let breaksThrough = clusterInfo[result].effScore >= breakScore and
                          clusterInfo[result].effScore > clusterInfo[candidate].effScore
      if lockedStillFresh and not breaksThrough: result = candidate
      break

proc pickRows(board: seq[Headline], clusterInfo: Table[int, ClusterInfo], candidates: seq[int], now: Time,
              hero, subRows, perCategory: int): seq[int] =
  # Rows: greedy pick by  score - age penalty - topic-repeat penalty. A topic
  # (category) already on screen -- the hero counts -- costs DiversityPenalty
  # points, so between stories of *similar* score the one from a new topic wins,
  # while a clearly more important story still beats variety. One chatty feed
  # is additionally capped at MaxPerSource rows in a first pass (leftovers fill
  # free slots afterwards). perCategory > 0 is a hard cap on the stories of one category on screen (hero
  # included). Ties go to the newer story (candidates is newest-first).
  var perSource = initCountTable[string]()
  var perTopic = initCountTable[string]()
  perSource.inc(board[hero].feedUrl)
  perTopic.inc(board[hero].category)
  var taken = initHashSet[int]()
  taken.incl(hero)
  # A story already on screen (hero or row) hides further stories that are copies or rewordings of it,
  # so one event never shows twice in a tab even when clustering did not fold them together.
  var shownPrints: seq[ref Fingerprint]
  var shownStems: seq[ref HashSet[string]]
  var shownKickers: seq[ref HashSet[string]]
  # The shown list only grows: a candidate is compared with each shown story once (every row pick scans all
  # candidates again), and one that repeats a shown story keeps doing so.
  var comparedUpTo = initTable[int, int]()   # board index -> shown stories already compared without a match
  var repeating = initHashSet[int]()
  proc repeatsShown(boardIndex: int): bool =
    if boardIndex in repeating: return true
    let firstNew = comparedUpTo.getOrDefault(boardIndex)
    if firstNew == shownPrints.len: return false
    let print = fingerprintOf(board[boardIndex])
    let stems = titleStemsOf(board[boardIndex].title)
    let kicker = kickerStemsOf(board[boardIndex].title)
    for shown in firstNew ..< shownPrints.len:
      if nearDuplicate(print[], shownPrints[shown][]) or sameEvent(stems[], shownStems[shown][], kicker[], shownKickers[shown][]):
        repeating.incl(boardIndex)
        return true
    comparedUpTo[boardIndex] = shownPrints.len
  proc markShown(boardIndex: int) =
    shownPrints.add(fingerprintOf(board[boardIndex]))
    shownStems.add(titleStemsOf(board[boardIndex].title))
    shownKickers.add(kickerStemsOf(board[boardIndex].title))
  markShown(hero)
  proc rank(boardIndex: int): float =
    let score = clusterInfo[boardIndex].effScore.float
    let ageDays = max(0.0, (now - clusterInfo[boardIndex].latest).inSeconds.float / 86400.0)
    score - AgePenaltyPerDay * ageDays - DiversityPenalty * perTopic.getOrDefault(board[boardIndex].category).float
  for capped in [true, false]:
    while result.len < subRows:
      var pick = -1
      var pickRank = 0.0
      for candidate in candidates:
        if candidate in taken or repeatsShown(candidate): continue
        if perCategory > 0 and perTopic.getOrDefault(board[candidate].category) >= perCategory: continue
        if capped and perSource.getOrDefault(board[candidate].feedUrl) >= MaxPerSource: continue
        let candidateRank = rank(candidate)
        if pick < 0 or candidateRank > pickRank: pick = candidate; pickRank = candidateRank
      if pick < 0: break
      taken.incl(pick)
      markShown(pick)
      perSource.inc(board[pick].feedUrl)
      perTopic.inc(board[pick].category)
      result.add(pick)
  result.sort(proc(first, second: int): int = cmp(clusterInfo[second].latest.toUnix(), clusterInfo[first].latest.toUnix()))

proc selectView*(board: seq[Headline], tab: string, heroMaxAgeSecs, subRows: int,
                 now: Time = getTime(), minScore: int = 0,
                 lock: HeroLock = HeroLock(), holdSeconds: int = 0, breakScore: int = 10,
                 heroAgePenalty: float = HeroAgePenaltyPerHour,
                 dismissed: HashSet[string] = initHashSet[string](),
                 preferred: seq[string] = @[], avoided: seq[string] = @[], excluded: seq[string] = @[],
                 interest: InterestProfile = InterestProfile(),
                 ratingModel: RatingModel = RatingModel(),
                 feedBias: Table[string, int] = initTable[string, int](), perCategory: int = 0): View =
  ## Folds articles of the same story (Headline.clusterOf) into their lead, then:
  ## hero = most important story (effective AI score minus an age penalty after FreshHours, then recency) among those
  ## younger than heroMaxAgeSecs, else simply the newest; rows = the next newest.
  ## Rated stories below `minScore` are hidden (counted in `hidden`); unrated
  ## ones always show. Without AI scores this degrades to plain "newest first".
  ## Stories whose lead key is in `dismissed` (reader feedback) are left out entirely.
  ## Sticky hero: while `lock` (the previous hero) is younger than `holdSeconds` and still
  ## eligible, it stays hero unless another story reaches `breakScore` and outscores it.
  ## An author page (authorTab) shows every article of that author: folded ones too, whatever the minimum score.
  result.hero = -1
  let byKey = keyIndex(board)
  var clusterInfo = foldClusters(board, byKey)
  scoreStories(board, clusterInfo, now, preferred, avoided, interest, ratingModel, feedBias)
  let candidates = collectCandidates(board, byKey, clusterInfo, tab, minScore, dismissed, excluded, result)
  for candidate in candidates:
    result.leadScores.add((key: trendKey(board[candidate]), score: clusterInfo[candidate].effScore))
  if candidates.len == 0: return
  result.hero = pickHero(board, clusterInfo, candidates, now, heroMaxAgeSecs, lock, holdSeconds, breakScore, heroAgePenalty)
  result.heroKey = headlineKey(board[result.hero])
  result.rows = pickRows(board, clusterInfo, candidates, now, result.hero, subRows, perCategory)
  result.info = initTable[int, ClusterInfo]()
  result.info[result.hero] = clusterInfo[result.hero]
  for rowBoardIndex in result.rows: result.info[rowBoardIndex] = clusterInfo[rowBoardIndex]

const
  RowMaxH* = 32'f32   # tallest a row gets; a window with room beyond that shows more rows instead
  RowMinH* = 24'f32   # shortest a row gets; a window with less room shows fewer rows instead
  RowMaxCount* = 30   # shortcut: cap on rows in a very tall window, raise if screens outgrow it

proc rowCount*(height: float32, subRows: int): int =
  ## Rows that fit below the hero: `subRows` normally, more when the window is tall enough for full-height rows,
  ## fewer when even minimum-height rows do not fit.
  let top = TabBarH + 8 + HeroH + 10
  let availableHeight = height - StatusH - 6 - top
  let fullHeightRows = int(availableHeight / RowMaxH)
  if fullHeightRows >= subRows: min(RowMaxCount, fullHeightRows)
  else: min(subRows, max(0, int(availableHeight / RowMinH)))

proc computeRegions*(width, height: float32, subRows: int): Regions =
  let subRows = rowCount(height, subRows)
  result.tabBar = Box(x: 0, y: 0, w: width, h: TabBarH)
  result.closeBtn = Box(x: width - TabBarH, y: 0, w: TabBarH, h: TabBarH)
  result.trayBtn = Box(x: width - TabBarH - 32, y: 0, w: 32, h: TabBarH)   # minimize to the tray, right next to the close button
  result.gearBtn = Box(x: width - TabBarH - 64, y: 0, w: 32, h: TabBarH)
  result.status = Box(x: 0, y: height - StatusH, w: width, h: StatusH)
  result.hero = Box(x: Pad, y: TabBarH + 8, w: width - 2 * Pad, h: HeroH)
  let top = result.hero.y + HeroH + 10
  let availableHeight = result.status.y - 6 - top
  let rowH = max(RowMinH, min(RowMaxH, availableHeight / max(subRows, 1).float32))
  for row in 0 ..< subRows:
    result.rows.add(Box(x: Pad, y: top + row.float32 * rowH, w: width - 2 * Pad, h: rowH))

proc rowAt*(regions: Regions, pointX, pointY: float32): int =
  ## Index into `rows` under the point, or -1.
  for row, box in regions.rows:
    if box.contains(pointX, pointY): return row
  -1

proc activateArticle*(article: Headline, open: proc (url: string), onClick: proc (headline: Headline)) =
  ## A click on a headline: open its link first, then report the click. `article` is a copy taken
  ## before anything runs -- `onClick` re-ranks the board, so board indices are stale afterwards.
  ## A headline without a link opens nothing (the click is still reported).
  if article.link.len > 0 and not open.isNil: open(article.link)
  if not onClick.isNil: onClick(article)

proc relativeTime*(articleTime, now: Time): string =
  ## Short relative stamp: "gerade eben", "vor 5 Min", "vor 3 Std", "gestern", "12.03." (English: "just now",
  ## "5 min ago", "3 h ago", "yesterday", "Mar 12").
  if articleTime.toUnix() <= 0: return ""
  let ageSeconds = (now - articleTime).inSeconds
  if ageSeconds < 0: return articleTime.local().format("HH:mm")
  if ageSeconds < 60: tr("just now")
  elif ageSeconds < 3600: trf("{0} min ago", (ageSeconds div 60))
  elif ageSeconds < 86400: trf("{0} h ago", (ageSeconds div 3600))
  elif ageSeconds < 2 * 86400: tr("yesterday")
  else: articleTime.local().format(tr("MMM d"))

proc tabNames*(categories: seq[string], activeTab: string = ""): seq[string] =
  ## "Alle", an open author page (right after it, so it never falls off a full tab bar), then the categories.
  result = @[AllTab]
  if activeTab.isAuthorTab: result.add(activeTab)
  result.add(categories)

proc clipTitle*(title: string, maxRunes: int): string =
  ## Cuts to `maxRunes` characters (on a rune boundary) with a trailing "…".
  let runes = title.strip().toRunes()
  if runes.len <= maxRunes: $runes else: $runes[0 ..< maxRunes] & "…"
