## The Newsboard window's contents, independent of the platform: the state (data, hover, tooltips, pictures),
## the layout of a frame and its drawing, the reaction to clicks and the context-menu entries.
##
## Nothing here knows Win32 or GTK. A platform provides
##   * a window that calls `onSize`, `updateHover`, `clickAt`, ... and `drawFrame` with its canvas, and
##   * a canvas type `C` with these primitives (all coordinates in pixels, colours are `Brush` roles):
##       fillRect(c, left, top, right, bottom, brush)
##       fillRoundedRect(c, left, top, right, bottom, radius, brush)
##       strokeRoundedRect(c, left, top, right, bottom, radius, brush)       1 px line
##       fillEllipse(c, centerX, centerY, radiusX, radiusY, brush)
##       strokeEllipse(c, centerX, centerY, radiusX, radiusY, brush, width)
##       drawTextRaw(c, font, text, box, brush)                              clipped to `box`, wraps at its width
##       measureRaw(c, font, text): float32                                  width of one line
##       textHeightRaw(c, font, text, width): float32                        height when wrapped to `width`
##       clearSurface(c, rgb, alpha)
##       drawImage(c, key, image, x, y, width, height, radius, border): bool  cover-cropped, rounded; false = failed
##   The text measuring is memoized here (call `clearTextCache()` whenever the fonts are rebuilt).
## Layout geometry (regions, rows, pure ranking) is in layout.nim.

import std/[times, monotimes, unicode, strutils, math, tables, sets]
import ../model, ../config, ../dedup, ../trend, ../i18n, ../eventlog, ../localrank, ../platform
import ../fetcher/imagefetch
import ./layout, ./themecolors, ./boardtypes
export layout, themecolors, boardtypes

const
  HeroImageWidth* = 160'i32      # hero picture box (pixels); the picture is cover-cropped into it
  HeroImageHeight* = 120'i32
  HeroImageGap = 14'f32
  HeroImageMinCardWidth = 460'f32   # narrower hero cards show no picture
  TipDelayMs* = 450      # hover time before a row's tooltip appears
  TooltipMaxWidth = 380'f32
  TooltipPad = 12'f32
  MaxTooltipPills = 5
  TipImageWidth* = 112'i32       # the feed picture in a row's tooltip (cover-cropped)
  TipImageHeight* = 76'i32
  MaxTipImages = 12
  ScoreDotSize = 7'f32        # the hero's score bar: ten dots, filled = score
  ScoreDotGap = 4'f32
  ScoreDotsWidth = 10 * ScoreDotSize + 9 * ScoreDotGap
  StrongScore = 8             # from this score on the dots and the top bar use the highlight colour
  TrendArrow = "▲"
  CardRadius = 16'f32
  WindowRadius* = 18'f32
  MinWindowWidth* = 420'i32
  MinWindowHeight* = 360'i32
  ResizeBorder* = 6'i32
  SkeletonMs* = 50       # shimmer frame interval while the first feeds load
  TickMs* = 60_000       # relative timestamps age

type
  Hit* = tuple[tab, row, source: int, hero, close, gear, pill: bool, trend: int]

  MenuCommand* = enum
    mcSave, mcDismiss, mcRefresh, mcToggleTop, mcSettings, mcOpenFeeds, mcOpenSettings, mcQuit

  MenuEntry* = object
    separator*: bool
    command*: MenuCommand
    label*: string
    checked*: bool

  BoardState* = object
    ready*: bool             ## the platform window exists (pictures may be requested)
    wakeTarget*: int         ## what the image worker passes to `wakeUi`
    imageMsg*: uint32        ## the message the image worker posts
    width*, height*: int32
    palette*: Palette
    opacityPct*: int         ## the reader's window opacity (settings.windowOpacity), applied over the theme's palette
    themeGen*: int           ## grows whenever the palette changes: the backend rebuilds its brushes
    # data
    board*: seq[Headline]
    tabs*: seq[string]
    activeTab*: string
    subRows*: int
    heroMaxAgeSecs*: int
    heroHoldSeconds*: int    # sticky hero: minimum time a hero stays (0 = off)
    heroBreakScore*: int     # effective score that overrides the hold
    heroAgePenalty*: float   # hero choice: rank points lost per hour beyond FreshHours
    heroLocks*: Table[string, HeroLock]   # per tab: the pinned hero
    minScore*: int
    view*: View
    regions*: Regions
    tabRects*: seq[Box]
    # status line
    lastUpdate*: Time
    feedState*: string    # where the articles come from: "Feed daemon active · ..." / "Built-in fetching (...)"
    aiState*: string      # e.g. "KI aktiv", "KI aus - Rohdaten"
    loaded*: bool
    # input
    hoverTab*, hoverRow*, hoverSource*: int   # -1 = none
    hoverHero*, hoverClose*, hoverGear*, hoverPill*: bool
    tipVisible*: bool         # the hovered row's (or arrow's) tooltip is showing
    hoverTrend*: int          # -1 = pointer not on a rising arrow, 0 = the hero's, 1 + n = row n's
    heroTrendRect: Box        # where the hero's rising arrow was last drawn (zero-sized: none)
    rowTrendRects: seq[Box]   # the same for the rows, parallel to view.rows
    # hero: expandable source list (rectangles of the last drawn frame, like tabRects)
    expandedHeroKey: string   # heroKey whose sources are unfolded ("" = none)
    heroPill: Box             # the "N Quellen" pill, zero-sized when the hero has a single source
    sourceRects: seq[Box]
    sourceTargets: seq[int]   # board index per sourceRects entry
    trend*: ScoreHistory      # persisted by newsboard.nim (trend.json)
    # pictures: the decoded pixels live here, the backend keeps its own copy per url
    heroImageUrl: string
    heroImage: DecodedImage
    failedImages: HashSet[string]
    tipImages: Table[string, DecodedImage]   # decoded feed pictures of recently hovered rows (url -> pixels)
    pagesWithoutImage: HashSet[string]   # article links whose page gave no image (this session)
    dismissed: HashSet[string]   # headlineKeys the reader hid (signals.json)
    preferredCategories: seq[string]   # the reader's preferred categories (score bonus)
    avoidedCategories: seq[string]     # the categories to see less of (score penalty)
    excludedTerms: seq[string]         # categories / title words that hide a story completely
    interest: InterestProfile          # local prioritisation of unrated stories (localrank.nim)
    ratingModel: RatingModel
    alwaysOnTop*: bool
    noAlwaysOnTop*: bool      ## the platform cannot keep a window on top (Wayland): the menu entry is left out
    # hooks of the platform window
    invalidate*: proc ()                      ## schedule a repaint
    setTipTimer*: proc (start: bool)          ## (re)start / cancel the tooltip delay timer
    stopSkeleton*: proc ()                    ## the first data arrived: stop the shimmer timer
    openUrl*: proc (url: string)
    decodeImage*: proc (path: string, boxWidth, boxHeight: int32): DecodedImage
    # callbacks wired by newsboard.nim
    onRefresh*, onToggleTop*, onOpenFeeds*, onOpenSettings*, onGear*, onQuit*, onGeom*, onTick*: proc ()
    onFetchDone*, onAiDone*, onEmbedDone*, onTopicsDone*, onFeedLink*: proc ()
    onPageImage*: proc (link, imageUrl: string)   # an article page named a lead image: remember it
    onSignal*: proc (headline: Headline, kind: SignalKind)   # context-menu feedback on an article
    onArticleClick*: proc (headline: Headline)   # called before the article opens in the browser

var gBoard*: BoardState

proc nowTicks(): int64 = getMonoTime().ticks div 1_000_000   # milliseconds, for the animations

# ---------------------------------------------------------------- text measuring (memoized)

type TextKey = tuple[font: int, text: string, width: float32, height: float32]

var
  gMeasureCache: Table[TextKey, float32]   ## width / wrapped height of a text
  gFitCache: Table[TextKey, string]        ## ellipsize / fitText results
const TextCacheLimit = 4096

proc clearTextCache*() =
  ## Call whenever the fonts are rebuilt: the cached sizes belong to the old ones.
  gMeasureCache.clear(); gFitCache.clear()

proc measure*[C](c: var C, font: FontRole, text: string): float32 =
  ## Width of `text` on one line. Memoized: building a text layout is the costly part of a paint.
  mixin measureRaw
  let key: TextKey = (ord font, text, 0'f32, 0'f32)
  gMeasureCache.withValue(key, hit): return hit[]
  if gMeasureCache.len >= TextCacheLimit: gMeasureCache.clear()
  result = measureRaw(c, font, text)
  gMeasureCache[key] = result

proc textHeightOf*[C](c: var C, font: FontRole, text: string, width: float32): float32 =
  ## Height of `text` wrapped to `width` (0 if it cannot be laid out). Memoized like `measure`.
  mixin textHeightRaw
  let key: TextKey = (ord font, text, width, 0'f32)
  gMeasureCache.withValue(key, hit): return hit[]
  if gMeasureCache.len >= TextCacheLimit: gMeasureCache.clear()
  result = textHeightRaw(c, font, text, width)
  gMeasureCache[key] = result

proc ellipsize*[C](c: var C, font: FontRole, text: string, maxWidth: float32): string =
  ## Longest prefix (on rune boundaries) that fits maxWidth with a trailing "…". Memoized: the binary
  ## search builds a layout per probe, and the same row titles are re-ellipsized on every repaint.
  mixin measureRaw
  let key: TextKey = (ord font, text, maxWidth, -1'f32)
  gFitCache.withValue(key, hit): return hit[]
  if gFitCache.len >= TextCacheLimit: gFitCache.clear()
  if maxWidth <= 0: result = ""
  elif measureRaw(c, font, text) <= maxWidth: result = text
  else:
    let runes = text.toRunes()
    var fitting = 0   # binary search for the longest rune prefix that still fits
    var upperBound = runes.len
    while fitting < upperBound:
      let middle = (fitting + upperBound + 1) div 2
      if measureRaw(c, font, $runes[0 ..< middle] & "…") <= maxWidth: fitting = middle else: upperBound = middle - 1
    result = if fitting == 0: "…" else: $runes[0 ..< fitting] & "…"
  gFitCache[key] = result

proc fitText*[C](c: var C, font: FontRole, text: string, width, maxHeight: float32): string =
  ## Longest rune prefix of `text` (with a trailing "…" when cut) whose wrapped layout fits maxHeight,
  ## so a long text never ends in a half-visible line. Memoized like `ellipsize`.
  mixin textHeightRaw
  let key: TextKey = (ord font, text, width, maxHeight)
  gFitCache.withValue(key, hit): return hit[]
  if gFitCache.len >= TextCacheLimit: gFitCache.clear()
  if maxHeight <= 0 or width <= 0: result = ""
  elif textHeightRaw(c, font, text, width) <= maxHeight: result = text
  else:
    let runes = text.toRunes()
    var fitting = 0
    var upperBound = runes.len
    while fitting < upperBound:
      let middle = (fitting + upperBound + 1) div 2
      if textHeightRaw(c, font, $runes[0 ..< middle] & "…", width) <= maxHeight: fitting = middle else: upperBound = middle - 1
    result = if fitting == 0: "" else: $runes[0 ..< fitting] & "…"
  gFitCache[key] = result

proc drawText*[C](c: var C, font: FontRole, text: string, bounds: Box, brush: Brush) =
  mixin drawTextRaw
  if text.len == 0 or bounds.w <= 0 or bounds.h <= 0: return
  drawTextRaw(c, font, text, bounds, brush)

proc breakingLabel(): string = tr("Breaking")

proc tabLabel(tab: string): string =
  ## What a tab shows: the first tab's id and the fallback name are translated, the AI's category names stay.
  if tab == AllTab: allTabLabel() else: displayCategory(tab)

proc pillWidthOf[C](c: var C, font: FontRole, text: string): float32 = measure(c, font, text) + 16

proc drawPill[C](c: var C, text: string, x, y: float32, font: FontRole, fill, textColor: Brush): float32 =
  ## Small rounded label (18 px high). Returns its width.
  mixin fillRoundedRect
  let pillWidth = pillWidthOf(c, font, text)
  fillRoundedRect(c, x, y, x + pillWidth, y + 18, 9, fill)
  drawText(c, font, text, Box(x: x + 8, y: y, w: pillWidth - 8, h: 18), textColor)
  pillWidth

proc drawBadge[C](c: var C, text: string, x, y: float32, maxWidth: float32): float32 =
  ## Source badge: accent pill with light text. Returns the badge's width.
  mixin fillRoundedRect
  let label = ellipsize(c, frBadge, text, maxWidth - 14)
  let badgeWidth = measure(c, frBadge, label) + 14
  fillRoundedRect(c, x, y, x + badgeWidth, y + 18, 9, brAccent)
  drawText(c, frBadge, label, Box(x: x + 7, y: y, w: badgeWidth - 7, h: 18), brNew)
  badgeWidth

# ---------------------------------------------------------------- state / layout

proc requestRender*() =
  if gBoard.invalidate != nil: gBoard.invalidate()

proc tipImageUrlOf(s: BoardState): string =
  ## The feed picture of the hovered row's article ("" if none).
  if s.hoverRow >= 0 and s.hoverRow < s.view.rows.len: s.board[s.view.rows[s.hoverRow]].imageUrl else: ""

proc heroImageUrlOf(s: BoardState): string =
  ## The hero's picture: its own, else the first one of the story's other publishers.
  if s.view.hero < 0: return ""
  if s.board[s.view.hero].imageUrl.len > 0: return s.board[s.view.hero].imageUrl
  for sourceIndex in s.view.info.getOrDefault(s.view.hero).sourceIdx:
    if s.board[sourceIndex].imageUrl.len > 0: return s.board[sourceIndex].imageUrl

proc syncHeroImage(s: var BoardState) =
  ## Keeps the picture state in step with the hero: drops the old picture when the hero changed and
  ## starts the download of the new one (one at a time; the image message continues from there).
  let url = heroImageUrlOf(s)
  if url != s.heroImageUrl:
    s.heroImage = DecodedImage()
    s.heroImageUrl = url
  if not s.ready or imageBusy(): return
  if url.len == 0:   # the feed names no picture: look at the article's own page (once per link)
    if s.view.hero >= 0:
      let link = s.board[s.view.hero].link
      if (link.startsWith("http://") or link.startsWith("https://")) and link notin s.pagesWithoutImage:
        discard requestPageImage(link, s.wakeTarget, s.imageMsg)
    return
  if s.heroImage.width > 0 or url in s.failedImages: return
  discard requestImage(url, s.wakeTarget, s.imageMsg)

proc syncTipImage(s: var BoardState) =
  ## Fetches the hovered row's feed picture for its tooltip (the one image worker is shared with the hero).
  let url = tipImageUrlOf(s)
  if url.len == 0 or url in s.tipImages or url in s.failedImages or not s.ready or imageBusy(): return
  discard requestImage(url, s.wakeTarget, s.imageMsg)

proc recompute*(s: var BoardState) =
  let lock = s.heroLocks.getOrDefault(s.activeTab)
  s.view = selectView(s.board, s.activeTab, s.heroMaxAgeSecs, s.subRows, minScore = s.minScore,
                      lock = lock, holdSeconds = s.heroHoldSeconds, breakScore = s.heroBreakScore,
                      heroAgePenalty = s.heroAgePenalty,
                      dismissed = s.dismissed, preferred = s.preferredCategories, avoided = s.avoidedCategories,
                      excluded = s.excludedTerms,
                      interest = s.interest, ratingModel = s.ratingModel)
  recordScores(s.trend, s.view.leadScores)
  if s.expandedHeroKey != s.view.heroKey: s.expandedHeroKey = ""
  if s.view.heroKey.len == 0: s.heroLocks.del(s.activeTab)
  elif s.view.heroKey != lock.key:   # a new hero: its hold time starts now
    s.heroLocks[s.activeTab] = HeroLock(key: s.view.heroKey, since: getTime())
  s.regions = computeRegions(s.width.float32, s.height.float32, s.subRows)
  syncHeroImage(s)

proc onSize*(s: var BoardState, width, height: int32) =
  s.width = width; s.height = height
  recompute(s)
  requestRender()

proc setBoard*(board: seq[Headline]) =
  gBoard.board = board
  gBoard.loaded = true
  if gBoard.stopSkeleton != nil: gBoard.stopSkeleton()
  recompute(gBoard)
  requestRender()

proc setCategories*(categories: seq[string]) =
  gBoard.tabs = tabNames(categories)
  if gBoard.activeTab notin gBoard.tabs: gBoard.activeTab = AllTab
  recompute(gBoard)
  requestRender()

proc setViewOptions*(subRows, heroMaxAgeHours, minScore: int, heroHoldHours: int = 0, heroBreakScore: int = 10,
                     preferredCategories: seq[string] = @[], avoidedCategories: seq[string] = @[],
                     excludedTerms: seq[string] = @[], heroAgePenaltyPct: int = 25) =
  gBoard.preferredCategories = preferredCategories
  gBoard.avoidedCategories = avoidedCategories
  gBoard.excludedTerms = excludedTerms
  gBoard.subRows = subRows
  gBoard.minScore = minScore
  gBoard.heroMaxAgeSecs = heroMaxAgeHours * 3600
  gBoard.heroHoldSeconds = heroHoldHours * 3600
  gBoard.heroBreakScore = heroBreakScore
  gBoard.heroAgePenalty = heroAgePenaltyPct.float / 100.0
  recompute(gBoard)
  requestRender()

proc setLocalRanking*(interest: InterestProfile, ratingModel: RatingModel) =
  gBoard.interest = interest
  gBoard.ratingModel = ratingModel
  recompute(gBoard)
  requestRender()

proc setDismissed*(keys: HashSet[string]) =
  gBoard.dismissed = keys
  recompute(gBoard)
  requestRender()

proc setStatus*(aiState: string) =
  logEvent(aiState)
  gBoard.aiState = aiState
  requestRender()

proc setFeedState*(text: string) =
  gBoard.feedState = text
  requestRender()

proc setWindowOpacity*(percent: int) =
  ## Live change of the main window's opacity (the settings window's slider): the brushes are rebuilt through
  ## the theme generation, the surface itself is cleared with the palette's alpha in `drawFrame`.
  gBoard.opacityPct = clamp(percent, MinWindowOpacity, 100)
  gBoard.palette = gBoard.palette.withOpacity(gBoard.opacityPct)
  inc gBoard.themeGen
  requestRender()

proc setThemeMode*(mode: ThemeMode) =
  ## Live change of the colour scheme (dark / light / follow the system) of the main window; dialogs opened
  ## afterwards pick it up through `resolvePalette`.
  gThemeMode = mode
  gBoard.palette = resolvePalette().withOpacity(gBoard.opacityPct)
  inc gBoard.themeGen
  requestRender()

proc refreshPalette*(s: var BoardState) =
  ## The system theme may have changed ("auto" follows it).
  let newPalette = resolvePalette().withOpacity(s.opacityPct)
  if newPalette != s.palette:
    s.palette = newPalette
    inc s.themeGen
    requestRender()

proc initBoard*(s: var BoardState, width, height: int32, onTop: bool, opacityPct: int) =
  ## Start values before the platform creates its window.
  s.opacityPct = clamp(opacityPct, MinWindowOpacity, 100)
  s.palette = resolvePalette().withOpacity(s.opacityPct)
  s.hoverTab = -1; s.hoverRow = -1; s.hoverSource = -1; s.hoverTrend = -1
  s.activeTab = AllTab
  s.tabs = @[AllTab]
  s.subRows = 6
  s.heroMaxAgeSecs = 24 * 3600
  s.heroAgePenalty = HeroAgePenaltyPerHour
  s.alwaysOnTop = onTop
  s.width = width; s.height = height

# ---------------------------------------------------------------- drawing

proc drawScoreDots[C](c: var C, score: int, x, y: float32) =
  ## Ten dots, `score` of them filled (9 of 10 = ●●●●●●●●●○): the importance at a glance.
  mixin fillEllipse, strokeEllipse
  let filled = if score >= StrongScore: brHighlight else: brAccent
  let centerY = y + 9
  for dot in 0 ..< 10:
    let centerX = x + dot.float32 * (ScoreDotSize + ScoreDotGap) + ScoreDotSize / 2
    if dot < score:
      fillEllipse(c, centerX, centerY, ScoreDotSize / 2, ScoreDotSize / 2, filled)
    else:
      strokeEllipse(c, centerX, centerY, ScoreDotSize / 2 - 0.5, ScoreDotSize / 2 - 0.5, brOld, 1)

proc shimmerBar[C](c: var C, x, y, w, h: float32) =
  ## One placeholder bar. A light wave runs diagonally across the window: the brightness comes from
  ## stacking the skeleton brush 1..4 times (only fixed-alpha brushes exist).
  mixin fillRoundedRect
  let phase = (uint64(nowTicks()) mod 1_000_000'u64).float / 420.0 - (x + y).float / 170.0
  let level = int((0.5 + 0.5 * sin(phase)) * 3.99)
  for _ in 0 .. level:
    fillRoundedRect(c, x, y, x + w, y + h, min(h / 2, 8'f32), brSkeleton)

proc drawCard[C](c: var C, card: Box, hover: bool) =
  ## Soft shadow (three growing, faint layers), then the glass card.
  mixin fillRoundedRect, strokeRoundedRect, fillRect
  for layer in 0 .. 2:
    let grow = layer.float32 * 2.5
    fillRoundedRect(c, card.x - grow, card.y + 3 - grow, card.x + card.w + grow, card.y + card.h + 5 + grow, CardRadius + grow, brShadow)
  fillRoundedRect(c, card.x, card.y, card.x + card.w, card.y + card.h, CardRadius, if hover: brGlassHover else: brGlass)
  strokeRoundedRect(c, card.x + 0.5, card.y + 0.5, card.x + card.w - 0.5, card.y + card.h - 0.5, CardRadius, brGlassBorder)
  fillRect(c, card.x + CardRadius, card.y + 1, card.x + card.w - CardRadius, card.y + 2, brSpecular)

proc drawSkeleton[C](c: var C, s: var BoardState) =
  ## Shown until the first articles arrive: the hero card and the rows as shimmering outlines, so the
  ## layout is already in place when the data lands.
  mixin fillEllipse
  let card = s.regions.hero
  drawCard(c, card, false)
  let innerX = card.x + 16
  let innerWidth = card.w - 32
  shimmerBar(c, innerX, card.y + 14, 96, 18)   # feed badge
  var textWidth = innerWidth
  if innerWidth + 32 >= HeroImageMinCardWidth:
    textWidth = innerWidth - HeroImageWidth.float32 - HeroImageGap
    shimmerBar(c, innerX + innerWidth - HeroImageWidth.float32, card.y + 42, HeroImageWidth.float32, HeroImageHeight.float32)
  # branding instead of the headline bars: name, and a pulsing dot with the loading hint
  drawText(c, frTitle, "Newsboard", Box(x: innerX, y: card.y + 42, w: textWidth, h: 34), brNormal)
  let pulse = 0.5 + 0.5 * sin((uint64(nowTicks()) mod 1_000_000'u64).float / 260.0)
  for _ in 0 .. int(pulse * 2.99):
    fillEllipse(c, innerX + 5, card.y + 93, 5, 5, brAccentSoft)
  fillEllipse(c, innerX + 5, card.y + 93, 2.5, 2.5, brAccent)
  drawText(c, frTab, tr("Loading feeds…"), Box(x: innerX + 18, y: card.y + 82, w: textWidth - 18, h: 22), brOld)
  for line, fraction in [1.0'f32, 0.92, 0.55]:                              # teaser text
    shimmerBar(c, innerX, card.y + 108 + line.float32 * 18, textWidth * fraction, 10)
  const rowFractions = [0.82'f32, 0.66, 0.9, 0.58, 0.74, 0.86, 0.62, 0.78]
  for rowPos, row in s.regions.rows:
    let titleMax = card.w - 4 - 14 - 78 - 8
    shimmerBar(c, row.x + 14, row.y + row.h / 2 - 6, titleMax * rowFractions[rowPos mod rowFractions.len], 12)
    shimmerBar(c, card.x + card.w - 4 - 56, row.y + row.h / 2 - 5, 56, 10)   # time stamp

proc drawHero[C](c: var C, s: var BoardState) =
  mixin fillRoundedRect, strokeRoundedRect, drawImage
  let card = s.regions.hero
  s.heroTrendRect = Box()
  if s.view.hero < 0:
    if not s.loaded:
      drawSkeleton(c, s)
    else:
      drawText(c, frTab, tr("No stories in this category."), Box(x: card.x, y: card.y, w: card.w, h: 40), brOld)
    return
  let article = s.board[s.view.hero]
  let storyInfo = s.view.info.getOrDefault(s.view.hero)
  drawCard(c, card, s.hoverHero)
  if article.aiDone:   # 2 px bar along the top edge: as wide as the score (score 9 = 90 % of the edge)
    let barWidth = (card.w - 2 * CardRadius) * clamp(storyInfo.effScore, 0, 10).float32 / 10
    fillRoundedRect(c, card.x + CardRadius, card.y + 1, card.x + CardRadius + barWidth, card.y + 3, 1,
                    if storyInfo.effScore >= StrongScore: brHighlight else: brAccent)
  let innerX = card.x + 16
  let innerWidth = card.w - 32
  var cursorY = card.y + 14
  let badgeW = drawBadge(c, article.feedTitle, innerX, cursorY, innerWidth * 0.5)
  var metaText = relativeTime(article.displayTime(), getTime())
  if article.category.len > 0: metaText = displayCategory(article.category) & (if metaText.len > 0: "  ·  " & metaText else: "")
  # right side of the header: the score dots, the breaking pill left of them, then the trend arrow
  var rightEdge = innerX + innerWidth
  if article.aiDone:
    drawScoreDots(c, storyInfo.effScore, rightEdge - ScoreDotsWidth, cursorY)
    rightEdge -= ScoreDotsWidth + 10
    if isBreaking(article, storyInfo):
      let breakingWidth = pillWidthOf(c, frBadge, breakingLabel())
      discard drawPill(c, breakingLabel(), rightEdge - breakingWidth, cursorY, frBadge, brHighlight, brNew)
      rightEdge -= breakingWidth + 8
  if isRising(s.trend, trendKey(article), storyInfo.effScore):   # rated or not: each has its own history
    s.heroTrendRect = Box(x: rightEdge - 16, y: cursorY, w: 16, h: 18)
    drawText(c, frSmall, TrendArrow, s.heroTrendRect, brHighlight)
    rightEdge -= 20
  drawText(c, frSmall, metaText, Box(x: innerX + badgeW + 10, y: cursorY, w: rightEdge - (innerX + badgeW + 10) - 8, h: 18), brOld)
  cursorY += 28
  var showImage = s.heroImage.width > 0 and innerWidth + 32 >= HeroImageMinCardWidth
  var textWidth = innerWidth
  if showImage:
    let imageX = innerX + innerWidth - HeroImageWidth.float32
    # the bitmap covers the box: the backend centres it, the overflow is cropped by the rounded corners
    if drawImage(c, s.heroImageUrl, s.heroImage, imageX, cursorY, HeroImageWidth.float32, HeroImageHeight.float32, 10, brGlassBorder):
      textWidth = innerWidth - HeroImageWidth.float32 - HeroImageGap
    else:
      s.failedImages.incl(s.heroImageUrl)
      s.heroImage = DecodedImage()
  let title = clipTitle(if article.heroTitle.len > 0: article.heroTitle else: article.title, 150)
  let titleHeight = block:
    let measured = textHeightOf(c, frTitle, title, textWidth)
    if measured > 0: min(measured, 58'f32) else: 58'f32
  drawText(c, frTitle, title, Box(x: innerX, y: cursorY, w: textWidth, h: 58), brNormal)
  cursorY += titleHeight + 8
  s.heroPill = Box()
  s.sourceRects.setLen(0)
  s.sourceTargets.setLen(0)
  let sourceCount = storyInfo.pubs.len   # independent publishers, the lead's included
  let expanded = sourceCount > 1 and s.expandedHeroKey == s.view.heroKey
  if sourceCount > 1:
    let label = trf("{0} sources", sourceCount) & (if expanded: " ▴" else: " ▾")
    let pillWidth = pillWidthOf(c, frSmall, label)
    fillRoundedRect(c, innerX, cursorY, innerX + pillWidth, cursorY + 20, 10, if s.hoverPill: brAccent else: brAccentSoft)
    drawText(c, frSmall, label, Box(x: innerX + 8, y: cursorY, w: pillWidth - 8, h: 20), if s.hoverPill: brNew else: brNormal)
    s.heroPill = Box(x: innerX, y: cursorY, w: pillWidth, h: 20)
    cursorY += 26
  if expanded:   # one line per other publisher: "Source · title", click opens that article
    const SourceLineHeight = 20'f32
    let capacity = max(0, int((card.y + card.h - 8 - cursorY) / SourceLineHeight))
    var shownCount = storyInfo.sourceIdx.len
    if shownCount > capacity: shownCount = max(0, capacity - 1)   # keep a line for "+n weitere"
    for sourcePos in 0 ..< shownCount:
      let memberIndex = storyInfo.sourceIdx[sourcePos]
      let member = s.board[memberIndex]
      let sourceName = if member.feedTitle.len > 0: member.feedTitle else: publisherOf(member)
      let sourceRect = Box(x: innerX, y: cursorY, w: textWidth, h: SourceLineHeight)
      if sourcePos == s.hoverSource:
        fillRoundedRect(c, sourceRect.x - 4, sourceRect.y, sourceRect.x + sourceRect.w + 4, sourceRect.y + sourceRect.h, 8, brGlassHover)
      drawText(c, frSmall, ellipsize(c, frSmall, sourceName & "  ·  " & member.title, textWidth), sourceRect, brNormal)
      s.sourceRects.add(sourceRect)
      s.sourceTargets.add(memberIndex)
      cursorY += SourceLineHeight
    if shownCount < storyInfo.sourceIdx.len and capacity > 0:
      drawText(c, frSmall, trf("+ {0} more", (storyInfo.sourceIdx.len - shownCount)),
               Box(x: innerX, y: cursorY, w: textWidth, h: SourceLineHeight), brOld)
  else:
    let articleText = clipTitle(heroText(article), HeroTextMaxChars)
    let reasonHeight = if article.reasoning.len > 0: 24'f32 else: 0'f32
    let textHeight = card.y + card.h - cursorY - 8 - reasonHeight
    drawText(c, frBody, fitText(c, frBody, articleText, textWidth, textHeight),
             Box(x: innerX, y: cursorY, w: textWidth, h: textHeight), brOld)
    if article.reasoning.len > 0:   # optional: why the AI chose this score
      drawText(c, frSmall, trf("Why: {0}", article.reasoning), Box(x: innerX, y: card.y + card.h - 28, w: textWidth, h: 20), brOld)

proc drawRows[C](c: var C, s: var BoardState) =
  mixin fillRoundedRect, strokeRoundedRect
  let now = getTime()
  s.rowTrendRects.setLen(0)
  for rowPos, boardIndex in s.view.rows:
    let row = s.regions.rows[rowPos]
    s.rowTrendRects.add(Box())
    let article = s.board[boardIndex]
    if rowPos == s.hoverRow:
      fillRoundedRect(c, row.x, row.y + 2, row.x + row.w, row.y + row.h - 2, 12, brGlassHover)
      strokeRoundedRect(c, row.x + 0.5, row.y + 2.5, row.x + row.w - 0.5, row.y + row.h - 2.5, 12, brGlassBorder)
    let timeWidth = 78'f32
    let rightEdge = s.regions.hero.x + s.regions.hero.w - 4   # the hero card's right edge
    let textX = row.x + 14   # sources and the short text live in the row's tooltip
    let storyInfo = s.view.info.getOrDefault(boardIndex)
    let breaking = isBreaking(article, storyInfo)
    let rising = isRising(s.trend, trendKey(article), storyInfo.effScore)
    if breaking:   # accent bar at the left edge
      fillRoundedRect(c, row.x + 1, row.y + 8, row.x + 4, row.y + row.h - 8, 1.5, brHighlight)
    let titleWidth = rightEdge - timeWidth - 8 - textX - (if rising: 18'f32 else: 0'f32)
    if rising:
      s.rowTrendRects[rowPos] = Box(x: rightEdge - timeWidth - 18, y: row.y, w: 16, h: row.h)
      drawText(c, frSmall, TrendArrow, s.rowTrendRects[rowPos], brHighlight)
    let shownTitle = if article.heroTitle.len > 0: article.heroTitle else: article.title
    drawText(c, frRow, ellipsize(c, frRow, shownTitle, titleWidth), Box(x: textX, y: row.y, w: titleWidth, h: row.h),
             if breaking: brHighlight else: brNormal)
    let timeText = relativeTime(article.displayTime(), now)
    let timeTextWidth = min(measure(c, frSmall, timeText) + 2, timeWidth)   # right-aligned: the text ends at rightEdge
    drawText(c, frSmall, timeText, Box(x: rightEdge - timeTextWidth, y: row.y, w: timeTextWidth + 2, h: row.h), brOld)

proc drawPanel[C](c: var C, x, y, w, h: float32) =
  ## A nearly opaque panel: readable over the rows below, whatever the window opacity.
  mixin fillRoundedRect, strokeRoundedRect
  for fill in [brPanel, brGlass]:
    fillRoundedRect(c, x, y, x + w, y + h, 12, fill)
  strokeRoundedRect(c, x + 0.5, y + 0.5, x + w - 0.5, y + h - 0.5, 12, brGlassBorder)

proc drawTooltip[C](c: var C, s: var BoardState) =
  ## The hovered row's tooltip: source pills (the row's source, then the story's other publishers)
  ## and the short text, in a glass panel below the row (above it near the bottom of the window).
  mixin fillRoundedRect, strokeRoundedRect, drawImage
  if not s.tipVisible or s.hoverTrend >= 0 or s.hoverRow < 0 or s.hoverRow >= s.view.rows.len: return
  let boardIndex = s.view.rows[s.hoverRow]
  let article = s.board[boardIndex]
  let row = s.regions.rows[s.hoverRow]
  var sources = tooltipSources(article, s.view.info.getOrDefault(boardIndex))
  if sources.len > MaxTooltipPills:
    sources = sources[0 ..< MaxTooltipPills - 1] & @["+" & $(sources.len - MaxTooltipPills + 1)]
  let text = clipTitle(tooltipText(article), 320)
  if sources.len == 0 and text.len == 0: return
  let panelWidth = min(TooltipMaxWidth, s.width.float32 - 2 * Pad)
  let innerWidth = panelWidth - 2 * TooltipPad
  const PillHeight = 18'f32
  const PillGap = 6'f32
  # pills left to right, wrapping into further lines
  var pills: seq[tuple[x, y: float32, name: string]]
  var cursorX = 0'f32
  var cursorY = 0'f32
  for name in sources:
    let pillWidth = measure(c, frBadge, ellipsize(c, frBadge, name, 136)) + 14   # as drawBadge sizes it
    if cursorX > 0 and cursorX + pillWidth > innerWidth:
      cursorX = 0; cursorY += PillHeight + PillGap
    pills.add((x: cursorX, y: cursorY, name: name))
    cursorX += pillWidth + PillGap
  let pillsHeight = if pills.len > 0: cursorY + PillHeight else: 0'f32
  # the feed picture of the article, once it is downloaded and decoded: left of the text
  let imageUrl = article.imageUrl
  let tipImage = s.tipImages.getOrDefault(imageUrl)
  let showImage = tipImage.width > 0
  let textWidth = if showImage: innerWidth - TipImageWidth.float32 - 12 else: innerWidth
  let shownText = fitText(c, frBody, text, textWidth, 84)   # about 4 lines
  let textHeight = if shownText.len > 0: textHeightOf(c, frBody, shownText, textWidth) else: 0'f32
  let bodyHeight = max(textHeight, if showImage: TipImageHeight.float32 else: 0'f32)
  let panelHeight = 2 * TooltipPad + pillsHeight + (if pillsHeight > 0 and bodyHeight > 0: 8'f32 else: 0'f32) + bodyHeight
  let panelX = clamp(row.x + 24, Pad, max(Pad, s.width.float32 - Pad - panelWidth))
  let panelY = max(row.y - panelHeight - 2, TabBarH + 2)   # always above the headline
  drawPanel(c, panelX, panelY, panelWidth, panelHeight)
  for pill in pills:
    discard drawBadge(c, pill.name, panelX + TooltipPad + pill.x, panelY + TooltipPad + pill.y, 150)
  let bodyY = panelY + TooltipPad + pillsHeight + (if pillsHeight > 0: 8'f32 else: 0'f32)
  var textX = panelX + TooltipPad
  if showImage:
    let imageX = panelX + TooltipPad
    if drawImage(c, imageUrl, tipImage, imageX, bodyY, TipImageWidth.float32, TipImageHeight.float32, 8, brGlassBorder):
      textX += TipImageWidth.float32 + 12
    else:
      s.failedImages.incl(imageUrl)
      s.tipImages.del(imageUrl)
  if shownText.len > 0:
    drawText(c, frBody, shownText, Box(x: textX, y: bodyY, w: textWidth, h: textHeight + 2), brNormal)

proc drawTrendTooltip[C](c: var C, s: var BoardState) =
  ## Explains the rising arrow under the pointer: how far the story's score climbed and since when.
  if not s.tipVisible or s.hoverTrend < 0: return
  var key = ""
  var score = 0
  var anchor = Box()
  if s.hoverTrend == 0:
    if s.view.hero < 0: return
    key = trendKey(s.board[s.view.hero])
    score = s.view.info.getOrDefault(s.view.hero).effScore
    anchor = s.heroTrendRect
  else:
    let rowPos = s.hoverTrend - 1
    if rowPos >= s.view.rows.len or rowPos >= s.rowTrendRects.len: return
    let boardIndex = s.view.rows[rowPos]
    key = trendKey(s.board[boardIndex])
    score = s.view.info.getOrDefault(boardIndex).effScore
    anchor = s.rowTrendRects[rowPos]
  let text = trendExplanation(s.trend, key, score)
  if text.len == 0 or anchor.w <= 0: return
  let panelWidth = min(260'f32, s.width.float32 - 2 * Pad)
  let innerWidth = panelWidth - 2 * TooltipPad
  let textHeight = textHeightOf(c, frBody, text, innerWidth)
  let panelHeight = 2 * TooltipPad + textHeight
  let panelX = clamp(anchor.x + anchor.w / 2 - panelWidth / 2, Pad, max(Pad, s.width.float32 - Pad - panelWidth))
  let above = anchor.y - panelHeight - 4
  let panelY = if above >= TabBarH + 2: above else: anchor.y + anchor.h + 4   # below it when there is no room above
  drawPanel(c, panelX, panelY, panelWidth, panelHeight)
  drawText(c, frBody, text, Box(x: panelX + TooltipPad, y: panelY + TooltipPad, w: innerWidth, h: textHeight + 2), brNormal)

proc drawTabs[C](c: var C, s: var BoardState) =
  mixin fillRoundedRect, fillRect, fillEllipse
  let bar = s.regions.tabBar
  s.tabRects.setLen(0)
  var tabX = Pad
  if not s.loaded:   # placeholder pills until the real categories are known
    for width in [58'f32, 84, 72, 96, 66]:
      if tabX + width > s.regions.gearBtn.x - Pad: break
      shimmerBar(c, tabX, 9, width, bar.h - 18)
      tabX += width + 8
  else:
    for tabPos, name in s.tabs:
      let shownName = tabLabel(name)
      let tabWidth = measure(c, frTab, shownName) + 18
      if tabX + tabWidth > s.regions.gearBtn.x - Pad: break   # no room left: never reach into the gear icon
      let tabRect = Box(x: tabX, y: 0, w: tabWidth, h: bar.h)
      s.tabRects.add(tabRect)
      let active = name == s.activeTab
      if active:
        fillRoundedRect(c, tabRect.x, 7, tabRect.x + tabRect.w, bar.h - 7, (bar.h - 14) / 2, brAccentSoft)
      elif tabPos == s.hoverTab:
        fillRoundedRect(c, tabRect.x, 7, tabRect.x + tabRect.w, bar.h - 7, (bar.h - 14) / 2, brGlass)
      drawText(c, frTab, shownName, Box(x: tabRect.x + 9, y: 0, w: tabWidth - 9, h: bar.h),
               if active or tabPos == s.hoverTab: brNormal else: brOld)
      tabX += tabWidth + 2
  # settings icon: three horizontal sliders (line + knob). Same muted brush as the close "x" at rest; the whole
  # button cell is the hit area, the hover shows a soft rounded highlight and the full-contrast brush.
  let gear = s.regions.gearBtn
  let gearX = gear.x + gear.w / 2
  let gearY = gear.h / 2
  if s.hoverGear:
    fillRoundedRect(c, gearX - 14, gearY - 15, gearX + 14, gearY + 15, 8, brGlass)
  let gearBrush = if s.hoverGear: brNormal else: brIconDim
  const knobOffsets = [-3'f32, 3, -1]   # knob position per slider, relative to the icon centre
  for slider in 0 ..< 3:
    let lineY = gearY + (slider - 1).float32 * 5.5
    fillRect(c, gearX - 7, lineY - 0.5, gearX + 7, lineY + 0.5, gearBrush)
    fillEllipse(c, gearX + knobOffsets[slider], lineY, 1.8, 1.8, gearBrush)
  # close button
  let closeButton = s.regions.closeBtn
  let closeX = closeButton.x + closeButton.w / 2
  let closeY = closeButton.h / 2
  if s.hoverClose: fillEllipse(c, closeX, closeY, 15, 15, brGlassHover)
  let closeBrush = if s.hoverClose: brNormal else: brOld
  # a drawn "x" would need lines; two thin squares are enough at this size
  for offset in -5 .. 5:
    fillRect(c, closeX + offset.float32 - 0.5, closeY + offset.float32 - 0.5, closeX + offset.float32 + 0.5, closeY + offset.float32 + 0.5,
             closeBrush)
    fillRect(c, closeX + offset.float32 - 0.5, closeY - offset.float32 - 0.5, closeX + offset.float32 + 0.5, closeY - offset.float32 + 0.5,
             closeBrush)

proc drawStatus[C](c: var C, s: var BoardState) =
  let statusBar = s.regions.status
  var leftText = if s.loaded: trn("{0} story", "{0} stories", s.board.len) else: tr("Loading feeds…")
  if s.view.hidden > 0: leftText.add("  ·  " & trf("{0} hidden", s.view.hidden))
  if s.view.excluded > 0: leftText.add("  ·  " & trf("{0} excluded", s.view.excluded))
  if s.lastUpdate.toUnix() > 0: leftText.add("  ·  " & trf("updated {0}", s.lastUpdate.local().format("HH:mm")))
  let lineH = statusBar.h - 18'f32   # the first line keeps its former height, the feed source gets the rest
  drawText(c, frStatus, leftText, Box(x: Pad, y: statusBar.y, w: statusBar.w * 0.55, h: lineH), brOld)
  drawText(c, frStatus, s.aiState, Box(x: statusBar.w * 0.55, y: statusBar.y, w: statusBar.w * 0.45 - Pad, h: lineH), brOld)
  drawText(c, frStatus, s.feedState, Box(x: Pad, y: statusBar.y + lineH - 4, w: statusBar.w - 2 * Pad, h: 22), brOld)

proc drawFrame*[C](c: var C, s: var BoardState) =
  ## One complete frame. The surface is cleared translucent so the desktop (blurred, where the platform can) shows through.
  mixin clearSurface, strokeRoundedRect, fillRect
  clearSurface(c, s.palette.bg, s.palette.tintAlpha)
  drawTabs(c, s)
  drawHero(c, s)
  drawRows(c, s)
  drawStatus(c, s)
  drawTooltip(c, s)
  drawTrendTooltip(c, s)
  # rounded rim + a faint top highlight; the corners outside the radius stay transparent
  let windowWidth = s.width.float32
  let windowHeight = s.height.float32
  strokeRoundedRect(c, 0.5, 0.5, windowWidth - 0.5, windowHeight - 0.5, WindowRadius, brGlassBorder)
  fillRect(c, WindowRadius, 1, windowWidth - WindowRadius, 2, brSpecular)

# ---------------------------------------------------------------- input

proc hitTest*(s: BoardState, x, y: float32): Hit =
  result = (-1, -1, -1, false, false, false, false, -1)
  if s.regions.gearBtn.contains(x, y): result.gear = true; return
  if s.regions.closeBtn.contains(x, y): result.close = true; return
  if y < TabBarH:
    for tabPos, tabRect in s.tabRects:
      if tabRect.contains(x, y): result.tab = tabPos; return
    return
  if s.view.hero >= 0 and s.regions.hero.contains(x, y):
    result.hero = true
    if s.heroTrendRect.contains(x, y): result.trend = 0
    if s.heroPill.contains(x, y): result.pill = true
    else:
      for sourcePos, sourceRect in s.sourceRects:
        if sourceRect.contains(x, y): result.source = sourcePos; break
    return
  let row = rowAt(s.regions, x, y)
  if row >= 0 and row < s.view.rows.len:
    result.row = row
    if row < s.rowTrendRects.len and s.rowTrendRects[row].contains(x, y): result.trend = row + 1

proc isDragZone*(s: BoardState, x, y: float32): bool =
  ## Empty tab-bar space and the status bar move the window.
  let hit = hitTest(s, x, y)
  (y < TabBarH and hit.tab < 0 and not hit.close and not hit.gear) or y >= s.regions.status.y

proc isHot*(s: BoardState): bool =
  ## The pointer is on something clickable (hand cursor).
  s.hoverTab >= 0 or s.hoverRow >= 0 or s.hoverHero or s.hoverClose or s.hoverGear or s.hoverPill or s.hoverSource >= 0

proc updateHover*(s: var BoardState, x, y: float32) =
  let hit = hitTest(s, x, y)
  if hit.row != s.hoverRow or hit.trend != s.hoverTrend:   # another row or arrow: its tooltip starts over
    s.tipVisible = false
    if s.setTipTimer != nil:
      s.setTipTimer(false)
      if hit.row >= 0 or hit.trend >= 0: s.setTipTimer(true)
  if hit.tab != s.hoverTab or hit.row != s.hoverRow or hit.hero != s.hoverHero or hit.close != s.hoverClose or
     hit.gear != s.hoverGear or hit.pill != s.hoverPill or hit.source != s.hoverSource or hit.trend != s.hoverTrend:
    s.hoverTab = hit.tab; s.hoverRow = hit.row; s.hoverHero = hit.hero; s.hoverClose = hit.close
    s.hoverGear = hit.gear; s.hoverPill = hit.pill; s.hoverSource = hit.source; s.hoverTrend = hit.trend
    syncTipImage(s)   # a hovered row's picture starts downloading during the tooltip delay
    requestRender()

proc showTip*(s: var BoardState) =
  ## The tooltip delay timer fired: show the row's (or arrow's) tooltip if the pointer is still on it.
  if s.hoverRow >= 0 or s.hoverTrend >= 0:
    s.tipVisible = true
    requestRender()

proc openArticle(s: BoardState, article: Headline) =
  if s.openUrl != nil: activateArticle(article, s.openUrl, s.onArticleClick)

proc clickAt*(s: var BoardState, x, y: float32) =
  ## A completed left click (button released without dragging the window).
  s.tipVisible = false
  let hit = hitTest(s, x, y)
  if hit.gear:
    if s.onGear != nil: s.onGear()
  elif hit.close:
    if s.onQuit != nil: s.onQuit()
  elif hit.tab >= 0 and hit.tab < s.tabs.len:
    s.activeTab = s.tabs[hit.tab]
    recompute(s)
    requestRender()
  elif hit.pill:   # fold the hero's other sources in or out
    s.expandedHeroKey = if s.expandedHeroKey == s.view.heroKey: "" else: s.view.heroKey
    requestRender()
  elif hit.source >= 0 and hit.source < s.sourceTargets.len:
    openArticle(s, s.board[s.sourceTargets[hit.source]])
  elif hit.hero and s.view.hero >= 0:
    openArticle(s, s.board[s.view.hero])
  elif hit.row >= 0:
    openArticle(s, s.board[s.view.rows[hit.row]])

proc articleAt*(s: BoardState, x, y: float32): int =
  ## Board index of the article under the point (hero or row), -1 if none.
  let hit = hitTest(s, x, y)
  if hit.hero and s.view.hero >= 0: s.view.hero
  elif hit.row >= 0 and hit.row < s.view.rows.len: s.view.rows[hit.row]
  else: -1

proc menuEntries*(s: BoardState, target: int): seq[MenuEntry] =
  ## The context menu. `target` = board index of the article under the cursor (-1 = none): adds the feedback entries.
  if target >= 0:
    result.add MenuEntry(command: mcSave, label: tr("Save – more like this"))
    result.add MenuEntry(command: mcDismiss, label: tr("Hide – less like this"))
    result.add MenuEntry(separator: true)
  result.add MenuEntry(command: mcRefresh, label: tr("Refresh now"))
  if not s.noAlwaysOnTop:
    result.add MenuEntry(command: mcToggleTop, label: tr("Always on top"), checked: s.alwaysOnTop)
  result.add MenuEntry(separator: true)
  result.add MenuEntry(command: mcSettings, label: tr("Settings…"))
  result.add MenuEntry(command: mcOpenFeeds, label: tr("Open feeds.json"))
  result.add MenuEntry(command: mcOpenSettings, label: tr("Open settings.json"))
  result.add MenuEntry(separator: true)
  result.add MenuEntry(command: mcQuit, label: tr("Quit"))

proc runMenuCommand*(s: var BoardState, command: MenuCommand, target: int) =
  template call(callback: proc ()) =
    if not callback.isNil: callback()
  case command
  of mcRefresh: call(s.onRefresh)
  of mcToggleTop: call(s.onToggleTop)
  of mcSettings: call(s.onGear)
  of mcSave, mcDismiss:
    if target >= 0 and target < s.board.len and not s.onSignal.isNil:
      s.onSignal(s.board[target], if command == mcSave: skSave else: skDismiss)
  of mcOpenFeeds: call(s.onOpenFeeds)
  of mcOpenSettings: call(s.onOpenSettings)
  of mcQuit: call(s.onQuit)

proc handleImageDone*(s: var BoardState) =
  ## The image worker has a result: store the decoded picture (hero or the hovered row's) or note the failure.
  let (ready, outcome) = pollImage()
  if not ready: return
  if outcome.pageUrl.len > 0:   # answer of a page lookup
    if outcome.pageImageUrl.len > 0 and not s.onPageImage.isNil:
      s.onPageImage(outcome.pageUrl, outcome.pageImageUrl)   # sets the url on the board; the picture follows
    else:
      s.pagesWithoutImage.incl(outcome.pageUrl)
  elif outcome.path.len == 0:
    s.failedImages.incl(outcome.url)
  elif outcome.url == s.heroImageUrl and s.decodeImage != nil:   # (the hero may have changed while it downloaded)
    s.heroImage = s.decodeImage(outcome.path, HeroImageWidth, HeroImageHeight)
    if s.heroImage.width == 0: s.failedImages.incl(outcome.url)
  if outcome.pageUrl.len == 0 and outcome.path.len > 0 and outcome.url == tipImageUrlOf(s) and
     outcome.url notin s.tipImages and s.decodeImage != nil:   # the hovered row's picture for its tooltip
    if s.tipImages.len >= MaxTipImages:
      s.tipImages.clear()
    let decoded = s.decodeImage(outcome.path, TipImageWidth, TipImageHeight)
    if decoded.width > 0: s.tipImages[outcome.url] = decoded
    else: s.failedImages.incl(outcome.url)
  syncHeroImage(s)   # next picture, if the hero moved on
  syncTipImage(s)
  requestRender()

proc handleUiEvent*(s: var BoardState, event: UiEvent): bool =
  ## Worker results that only need the matching callback of newsboard.nim. False = not one of these events.
  template call(callback: proc ()) =
    if not callback.isNil: callback()
  result = true
  case event
  of ueNone: result = false
  of ueFetchDone: call(s.onFetchDone)
  of ueAiDone: call(s.onAiDone)
  of ueEmbedDone: call(s.onEmbedDone)
  of ueImageDone: handleImageDone(s)
  of ueTopicsDone: call(s.onTopicsDone)
  of ueFeedLink: call(s.onFeedLink)
