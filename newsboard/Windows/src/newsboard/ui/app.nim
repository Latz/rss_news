## The Newsboard window: frameless Win32 popup composited with Direct2D /
## DirectWrite (gpu.nim, copied from MidashiGawa). Nothing animates, so there is
## no render thread: a frame is drawn on WM_PAINT only (hover, tab change,
## new data, resize all just invalidate the window).
##
## Layout (see layout.nim for the pure parts):
##   tab bar   - category tabs ("Alle", "Energie", ...), drag area, close button
##   hero      - the most important article: source badge, time, title, summary
##   rows      - 5..7 compact lines: source badge, title, time
##   status    - article count / last refresh and AI state (AI off -> raw data)

import std/[times, unicode, strutils, math, tables, sets]
import winim/lean
import winim/shell
import winsys
import ../model, ../config, ../dedup, ../trend, ../i18n, ../eventlog
import ../fetcher/imagefetch
import ../localrank
import ./gpu, ./layout, ./glass, ./palette

const
  WM_AIDONE*    = WM_APP + 2
  WM_EMBEDDONE* = WM_APP + 3
  WM_IMAGEDONE* = WM_APP + 4
  WM_TOPICSDONE* = WM_APP + 5
  WM_FEEDLINK*  = WM_APP + 6   # feedlink thread: the feed source has news (mode, status, articles in the DB)
  HeroImageWidth = 160'i32      # hero picture box (pixels); the picture is cover-cropped into it
  HeroImageHeight = 120'i32
  HeroImageGap = 14'f32
  HeroImageMinCardWidth = 460'f32   # narrower hero cards show no picture
  TimerTick     = 1
  TimerTip      = 2
  TimerSkeleton = 3
  TimerHold     = 4
  HoldMs        = 500      # a press held this long (without moving) turns into a window drag
  HoldSlop      = 4        # pixels the pointer may wander during that time
  SkeletonMs    = 50       # shimmer frame interval while the first feeds load
  TipDelayMs    = 450      # hover time before a row's tooltip appears
  TooltipMaxWidth = 380'f32
  TooltipPad    = 12'f32
  MaxTooltipPills = 5
  TipImageWidth = 112'i32       # the feed picture in a row's tooltip (cover-cropped)
  TipImageHeight = 76'i32
  MaxTipImages = 12
  ScoreDotSize = 7'f32        # the hero's score bar: ten dots, filled = score
  ScoreDotGap = 4'f32
  ScoreDotsWidth = 10 * ScoreDotSize + 9 * ScoreDotGap
  StrongScore = 8             # from this score on the dots and the top bar use the highlight colour
  TickMs        = 60_000
  MinW = 420'i32
  MinH = 360'i32
  ResizeBorder = 6'i32
  IdRefresh = 1001
  IdTop     = 1002
  IdFeeds   = 1003
  IdSettings = 1004
  IdQuit    = 1005
  IdGear    = 1006
  IdSave    = 1007
  IdDismiss = 1008
  ClassName = "NewsboardWindow"

type
  TipImageGpu = object
    ## GPU side of one tooltip picture (bitmap + brush); the pixels stay in App.tipImages.
    bitmap, brush: ComP

  App* = object
    hwnd*: HWND
    gpu: Gpu
    width, height: int32
    palette: Palette
    opacityPct: int          # the reader's window opacity (settings.windowOpacity), applied over the theme's palette
    themeGen, gpuThemeGen: int
    # fonts (DirectWrite text formats)
    tabFont, titleFont, bodyFont, smallFont, rowFont, badgeFont, statusFont: ComP
    # data
    board: seq[Headline]
    tabs: seq[string]
    activeTab*: string
    subRows: int
    heroMaxAgeSecs: int
    heroHoldSeconds: int     # sticky hero: minimum time a hero stays (0 = off)
    heroBreakScore: int      # effective score that overrides the hold
    heroAgePenalty: float    # hero choice: rank points lost per hour beyond FreshHours
    heroLocks: Table[string, HeroLock]   # per tab: the pinned hero
    minScore: int
    view: View
    regions: Regions
    tabRects: seq[Box]
    # status line
    lastUpdate*: Time
    feedState*: string    # where the articles come from: "Feed daemon active · ..." / "Built-in fetching (...)"
    aiState*: string      # e.g. "KI aktiv", "KI aus - Rohdaten"
    loaded*: bool
    # input
    hoverTab, hoverRow, hoverSource: int   # -1 = none
    hoverHero, hoverClose, hoverGear, hoverPill, tracking: bool
    dragMoved: bool           # the window really moved during the drag (a long press without movement still counts as a click)
    pressing, dragging: bool  # left button down (waiting for the long press) / long press turned into a window drag
    pressScreen: POINT        # screen position of the press
    dragOrigin: POINT         # window top-left at the start of the drag
    tipVisible: bool          # the hovered row's (or arrow's) tooltip is showing
    hoverTrend: int           # -1 = pointer not on a rising arrow, 0 = the hero's, 1 + n = row n's
    heroTrendRect: Box        # where the hero's rising arrow was last drawn (zero-sized: none)
    rowTrendRects: seq[Box]   # the same for the rows, parallel to view.rows
    # hero: expandable source list (rectangles of the last drawn frame, like tabRects)
    expandedHeroKey: string   # heroKey whose sources are unfolded ("" = none)
    heroPill: Box             # the "N Quellen" pill, zero-sized when the hero has a single source
    sourceRects: seq[Box]
    sourceTargets: seq[int]   # board index per sourceRects entry
    trend*: ScoreHistory      # persisted by newsboard.nim (trend.json)
    # hero picture: url it belongs to, decoded pixels (CPU copy, survives a lost GPU), GPU objects
    heroImageUrl: string
    heroImage: DecodedImage
    heroBitmap, heroBrush: ComP
    failedImages: HashSet[string]
    tipImages: Table[string, DecodedImage]   # decoded feed pictures of recently hovered rows (url -> pixels)
    tipGpu: Table[string, TipImageGpu]
    pagesWithoutImage: HashSet[string]   # article links whose page gave no image (this session)
    dismissed: HashSet[string]   # headlineKeys the reader hid (signals.json)
    preferredCategories: seq[string]   # the reader's preferred categories (score bonus)
    avoidedCategories: seq[string]     # the categories to see less of (score penalty)
    excludedTerms: seq[string]         # categories / title words that hide a story completely
    interest: InterestProfile          # local prioritisation of unrated stories (localrank.nim)
    ratingModel: RatingModel
    alwaysOnTop*: bool
    # callbacks wired by newsboard.nim
    onRefresh*, onToggleTop*, onOpenFeeds*, onOpenSettings*, onGear*, onQuit*, onGeom*, onTick*: proc ()
    onFetchDone*, onAiDone*, onEmbedDone*, onTopicsDone*, onFeedLink*: proc ()
    onPageImage*: proc (link, imageUrl: string)   # an article page named a lead image: remember it
    onSignal*: proc (headline: Headline, kind: SignalKind)   # context-menu feedback on an article
    onArticleClick*: proc (headline: Headline)   # called before the article opens in the browser

var gApp*: App

# ---------------------------------------------------------------- helpers

proc toU16Z(text: string): seq[uint16] =
  let wide = newWideCString(text)
  result = newSeq[uint16](wide.len + 1)
  for pos in 0 ..< wide.len: result[pos] = cast[uint16](wide[pos])

type TextKey = tuple[format: int, text: string, width: float32, height: float32]
  ## A text-measuring question; `format` is the IDWriteTextFormat's address, so the cache is
  ## cleared whenever the fonts are rebuilt (see `freeFonts`).

var
  gMeasureCache: Table[TextKey, float32]   ## width / wrapped height of a text
  gFitCache: Table[TextKey, string]        ## ellipsize / fitText results
const TextCacheLimit = 4096

proc clearTextCache() =
  gMeasureCache.clear(); gFitCache.clear()

proc measureRaw(textFormat: ComP, text: string): float32 =
  var layout = createLayout(textFormat, toU16Z(text), 100000, 1000)
  if layout == nil: return 0
  result = metrics(layout).widthIncludingTrailingWhitespace
  release(layout)

proc measure(textFormat: ComP, text: string): float32 =
  ## Width of `text` on one line. Memoized: building a DirectWrite layout is the costly part of a paint.
  let key: TextKey = (cast[int](textFormat), text, 0'f32, 0'f32)
  gMeasureCache.withValue(key, hit): return hit[]
  if gMeasureCache.len >= TextCacheLimit: gMeasureCache.clear()
  result = measureRaw(textFormat, text)
  gMeasureCache[key] = result

proc ellipsizeRaw(textFormat: ComP, text: string, maxWidth: float32): string =
  if maxWidth <= 0: return ""
  if measureRaw(textFormat, text) <= maxWidth: return text
  let runes = text.toRunes()
  var fitting = 0   # binary search for the longest rune prefix that still fits
  var upperBound = runes.len
  while fitting < upperBound:
    let middle = (fitting + upperBound + 1) div 2
    if measureRaw(textFormat, $runes[0 ..< middle] & "…") <= maxWidth: fitting = middle else: upperBound = middle - 1
  if fitting == 0: "…" else: $runes[0 ..< fitting] & "…"

proc ellipsize(textFormat: ComP, text: string, maxWidth: float32): string =
  ## Longest prefix (on rune boundaries) that fits maxWidth with a trailing "…". Memoized: the binary
  ## search builds a layout per probe, and the same row titles are re-ellipsized on every repaint.
  let key: TextKey = (cast[int](textFormat), text, maxWidth, -1'f32)
  gFitCache.withValue(key, hit): return hit[]
  if gFitCache.len >= TextCacheLimit: gFitCache.clear()
  result = ellipsizeRaw(textFormat, text, maxWidth)
  gFitCache[key] = result

proc drawText(deviceContext: ComP, textFormat: ComP, text: string, bounds: Box, brush: ComP) =
  if text.len == 0 or bounds.w <= 0 or bounds.h <= 0: return
  var layout = createLayout(textFormat, toU16Z(text), bounds.w, bounds.h)
  if layout == nil: return
  pushClip(deviceContext, bounds.x, bounds.y, bounds.x + bounds.w, bounds.y + bounds.h)
  drawLayout(deviceContext, bounds.x, bounds.y, layout, brush)
  popClip(deviceContext)
  release(layout)

proc textHeightRaw(textFormat: ComP, text: string, width: float32): float32 =
  var layout = createLayout(textFormat, toU16Z(text), width, 10000)
  if layout == nil: return 0
  result = metrics(layout).height
  release(layout)

proc textHeightOf(textFormat: ComP, text: string, width: float32): float32 =
  ## Height of `text` wrapped to `width` (0 if it cannot be laid out). Memoized like `measure`.
  let key: TextKey = (cast[int](textFormat), text, width, 0'f32)
  gMeasureCache.withValue(key, hit): return hit[]
  if gMeasureCache.len >= TextCacheLimit: gMeasureCache.clear()
  result = textHeightRaw(textFormat, text, width)
  gMeasureCache[key] = result

proc fitTextRaw(textFormat: ComP, text: string, width, maxHeight: float32): string =
  ## Longest rune prefix of `text` (with a trailing "…" when cut) whose wrapped layout fits maxHeight,
  ## so a long text never ends in a half-visible line.
  if maxHeight <= 0 or width <= 0: return ""
  template heightOf(candidate: string): float32 = textHeightRaw(textFormat, candidate, width)
  if heightOf(text) <= maxHeight: return text
  let runes = text.toRunes()
  var fitting = 0
  var upperBound = runes.len
  while fitting < upperBound:
    let middle = (fitting + upperBound + 1) div 2
    if heightOf($runes[0 ..< middle] & "…") <= maxHeight: fitting = middle else: upperBound = middle - 1
  if fitting == 0: "" else: $runes[0 ..< fitting] & "…"

proc fitText(textFormat: ComP, text: string, width, maxHeight: float32): string =
  ## Memoized `fitTextRaw` (same reasoning as `ellipsize`).
  let key: TextKey = (cast[int](textFormat), text, width, maxHeight)
  gFitCache.withValue(key, hit): return hit[]
  if gFitCache.len >= TextCacheLimit: gFitCache.clear()
  result = fitTextRaw(textFormat, text, width, maxHeight)
  gFitCache[key] = result

proc breakingLabel(): string = tr("Breaking")

proc tabLabel(tab: string): string =
  ## What a tab shows: the first tab's id and the fallback name are translated, the AI's category names stay.
  if tab == AllTab: allTabLabel() else: displayCategory(tab)

const
  TrendArrow = "▲"
  CardRadius = 16'f32
  WindowRadius = 18'f32

proc pillWidthOf(font: ComP, text: string): float32 = measure(font, text) + 16

proc drawPill(deviceContext: ComP, app: var App, text: string, x, y: float32, font: ComP,
              fill, textColor: Brush): float32 =
  ## Small rounded label (18 px high). Returns its width.
  let pillWidth = pillWidthOf(font, text)
  fillRoundedRect(deviceContext, x, y, x + pillWidth, y + 18, 9, app.gpu.brushes[fill])
  drawText(deviceContext, font, text, Box(x: x + 8, y: y, w: pillWidth - 8, h: 18), app.gpu.brushes[textColor])
  pillWidth

proc drawBadge(deviceContext: ComP, app: var App, text: string, x, y: float32, maxWidth: float32): float32 =
  ## Source badge: accent pill with light text. Returns the badge's width.
  let label = ellipsize(app.badgeFont, text, maxWidth - 14)
  let badgeWidth = measure(app.badgeFont, label) + 14
  fillRoundedRect(deviceContext, x, y, x + badgeWidth, y + 18, 9, app.gpu.brushes[brAccent])
  drawText(deviceContext, app.badgeFont, label, Box(x: x + 7, y: y, w: badgeWidth - 7, h: 18), app.gpu.brushes[brNew])
  badgeWidth

# ---------------------------------------------------------------- state / layout

proc releaseHeroImageGpu(app: var App) =
  release(app.heroBrush)
  release(app.heroBitmap)
  for gpuImage in app.tipGpu.mvalues:
    release(gpuImage.brush)
    release(gpuImage.bitmap)
  app.tipGpu.clear()

proc tipImageUrlOf(app: App): string =
  ## The feed picture of the hovered row's article ("" if none).
  if app.hoverRow >= 0 and app.hoverRow < app.view.rows.len: app.board[app.view.rows[app.hoverRow]].imageUrl else: ""

proc heroImageUrlOf(app: App): string =
  ## The hero's picture: its own, else the first one of the story's other publishers.
  if app.view.hero < 0: return ""
  if app.board[app.view.hero].imageUrl.len > 0: return app.board[app.view.hero].imageUrl
  for sourceIndex in app.view.info.getOrDefault(app.view.hero).sourceIdx:
    if app.board[sourceIndex].imageUrl.len > 0: return app.board[sourceIndex].imageUrl

proc syncHeroImage(app: var App) =
  ## Keeps the picture state in step with the hero: drops the old picture when the hero changed and
  ## starts the download of the new one (one at a time; WM_IMAGEDONE continues from there).
  let url = heroImageUrlOf(app)
  if url != app.heroImageUrl:
    releaseHeroImageGpu(app)
    app.heroImage = DecodedImage()
    app.heroImageUrl = url
  if app.hwnd == 0 or imageBusy(): return
  if url.len == 0:   # the feed names no picture: look at the article's own page (once per link)
    if app.view.hero >= 0:
      let link = app.board[app.view.hero].link
      if (link.startsWith("http://") or link.startsWith("https://")) and link notin app.pagesWithoutImage:
        discard requestPageImage(link, app.hwnd, WM_IMAGEDONE)
    return
  if app.heroImage.width > 0 or url in app.failedImages: return
  discard requestImage(url, app.hwnd, WM_IMAGEDONE)

proc syncTipImage(app: var App) =
  ## Fetches the hovered row's feed picture for its tooltip (the one image worker is shared with the hero).
  let url = tipImageUrlOf(app)
  if url.len == 0 or url in app.tipImages or url in app.failedImages or app.hwnd == 0 or imageBusy(): return
  discard requestImage(url, app.hwnd, WM_IMAGEDONE)

proc recompute(app: var App) =
  let lock = app.heroLocks.getOrDefault(app.activeTab)
  app.view = selectView(app.board, app.activeTab, app.heroMaxAgeSecs, app.subRows, minScore = app.minScore,
                        lock = lock, holdSeconds = app.heroHoldSeconds, breakScore = app.heroBreakScore,
                        heroAgePenalty = app.heroAgePenalty,
                        dismissed = app.dismissed, preferred = app.preferredCategories, avoided = app.avoidedCategories,
                        excluded = app.excludedTerms,
                        interest = app.interest, ratingModel = app.ratingModel)
  recordScores(app.trend, app.view.leadScores)
  if app.expandedHeroKey != app.view.heroKey: app.expandedHeroKey = ""
  if app.view.heroKey.len == 0: app.heroLocks.del(app.activeTab)
  elif app.view.heroKey != lock.key:   # a new hero: its hold time starts now
    app.heroLocks[app.activeTab] = HeroLock(key: app.view.heroKey, since: getTime())
  app.regions = computeRegions(app.width.float32, app.height.float32, app.subRows)
  syncHeroImage(app)

proc requestRender*() =
  if gApp.hwnd != 0: discard InvalidateRect(gApp.hwnd, nil, FALSE)

proc pumpFrame*() =
  ## Draws one frame right now. The start-up code calls it between its blocking load steps so the
  ## placeholder animation keeps moving although the message loop is not running yet.
  if gApp.hwnd != 0:
    discard InvalidateRect(gApp.hwnd, nil, FALSE)
    discard UpdateWindow(gApp.hwnd)

proc setBoard*(board: seq[Headline]) =
  gApp.board = board
  gApp.loaded = true
  if gApp.hwnd != 0: discard KillTimer(gApp.hwnd, TimerSkeleton)
  recompute(gApp)
  requestRender()

proc setCategories*(categories: seq[string]) =
  gApp.tabs = tabNames(categories)
  if gApp.activeTab notin gApp.tabs: gApp.activeTab = AllTab
  recompute(gApp)
  requestRender()

proc setViewOptions*(subRows, heroMaxAgeHours, minScore: int, heroHoldHours: int = 0, heroBreakScore: int = 10,
                     preferredCategories: seq[string] = @[], avoidedCategories: seq[string] = @[],
                     excludedTerms: seq[string] = @[], heroAgePenaltyPct: int = 25) =
  gApp.preferredCategories = preferredCategories
  gApp.avoidedCategories = avoidedCategories
  gApp.excludedTerms = excludedTerms
  gApp.subRows = subRows
  gApp.minScore = minScore
  gApp.heroMaxAgeSecs = heroMaxAgeHours * 3600
  gApp.heroHoldSeconds = heroHoldHours * 3600
  gApp.heroBreakScore = heroBreakScore
  gApp.heroAgePenalty = heroAgePenaltyPct.float / 100.0
  recompute(gApp)
  requestRender()

proc setLocalRanking*(interest: InterestProfile, ratingModel: RatingModel) =
  gApp.interest = interest
  gApp.ratingModel = ratingModel
  recompute(gApp)
  requestRender()

proc setDismissed*(keys: HashSet[string]) =
  gApp.dismissed = keys
  recompute(gApp)
  requestRender()

proc setStatus*(aiState: string) =
  logEvent(aiState)
  gApp.aiState = aiState
  requestRender()

proc setFeedState*(text: string) =
  gApp.feedState = text
  requestRender()

proc setAlwaysOnTop*(enabled: bool) =
  gApp.alwaysOnTop = enabled
  if gApp.hwnd != 0:
    setWindowTopmost(gApp.hwnd, enabled)

proc windowRect*(): tuple[x, y, w, h: int] =
  var windowBounds: RECT
  if gApp.hwnd == 0 or GetWindowRect(gApp.hwnd, addr windowBounds) == 0: return (0, 0, 0, 0)
  (windowBounds.left.int, windowBounds.top.int, (windowBounds.right - windowBounds.left).int,
   (windowBounds.bottom - windowBounds.top).int)

# ---------------------------------------------------------------- fonts

proc freeFonts(app: var App) =
  clearTextCache()   # keys hold the old formats' addresses
  for font in [addr app.tabFont, addr app.titleFont, addr app.bodyFont, addr app.smallFont, addr app.rowFont, addr app.badgeFont, addr app.statusFont]:
    release(font[])
  releaseHeroImageGpu(app)   # GPU objects die with the device; the decoded pixels stay

proc buildFonts(app: var App) =
  freeFonts(app)
  const fontFamily = "Segoe UI"
  app.tabFont    = createFormat(fontFamily, false, 14, false)
  app.titleFont  = createFormat(fontFamily, true, 21, false, wrap = true)
  app.bodyFont   = createFormat(fontFamily, false, 14.5, false, wrap = true)
  app.smallFont  = createFormat(fontFamily, false, 12, false)
  app.rowFont    = createFormat(fontFamily, false, 14.5, false)
  app.badgeFont  = createFormat(fontFamily, true, 11, false)
  app.statusFont = createFormat(fontFamily, false, 11.5, false)

# ---------------------------------------------------------------- drawing

proc drawScoreDots(deviceContext: ComP, app: var App, score: int, x, y: float32) =
  ## Ten dots, `score` of them filled (9 of 10 = ●●●●●●●●●○): the importance at a glance.
  let filled = if score >= StrongScore: app.gpu.brushes[brHighlight] else: app.gpu.brushes[brAccent]
  let centerY = y + 9
  for dot in 0 ..< 10:
    let centerX = x + dot.float32 * (ScoreDotSize + ScoreDotGap) + ScoreDotSize / 2
    if dot < score:
      fillEllipse(deviceContext, centerX, centerY, ScoreDotSize / 2, ScoreDotSize / 2, filled)
    else:
      strokeEllipse(deviceContext, centerX, centerY, ScoreDotSize / 2 - 0.5, ScoreDotSize / 2 - 0.5, app.gpu.brushes[brOld], 1)

proc shimmerBar(deviceContext: ComP, app: var App, x, y, w, h: float32) =
  ## One placeholder bar. A light wave runs diagonally across the window: the brightness comes from
  ## stacking the skeleton brush 1..4 times (only fixed-alpha brushes exist).
  let phase = (uint64(GetTickCount64()) mod 1_000_000'u64).float / 420.0 - (x + y).float / 170.0
  let level = int((0.5 + 0.5 * sin(phase)) * 3.99)
  for _ in 0 .. level:
    fillRoundedRect(deviceContext, x, y, x + w, y + h, min(h / 2, 8'f32), app.gpu.brushes[brSkeleton])

proc drawSkeleton(deviceContext: ComP, app: var App) =
  ## Shown until the first articles arrive: the hero card and the rows as shimmering outlines, so the
  ## layout is already in place when the data lands.
  let card = app.regions.hero
  for layer in 0 .. 2:
    let grow = layer.float32 * 2.5
    fillRoundedRect(deviceContext, card.x - grow, card.y + 3 - grow, card.x + card.w + grow, card.y + card.h + 5 + grow, CardRadius + grow,
                    app.gpu.brushes[brShadow])
  fillRoundedRect(deviceContext, card.x, card.y, card.x + card.w, card.y + card.h, CardRadius, app.gpu.brushes[brGlass])
  strokeRoundedRect(deviceContext, card.x + 0.5, card.y + 0.5, card.x + card.w - 0.5, card.y + card.h - 0.5, CardRadius,
                    app.gpu.brushes[brGlassBorder])
  fillRect(deviceContext, card.x + CardRadius, card.y + 1, card.x + card.w - CardRadius, card.y + 2, app.gpu.brushes[brSpecular])
  let innerX = card.x + 16
  let innerWidth = card.w - 32
  shimmerBar(deviceContext, app, innerX, card.y + 14, 96, 18)   # feed badge
  var textWidth = innerWidth
  if innerWidth + 32 >= HeroImageMinCardWidth:
    textWidth = innerWidth - HeroImageWidth.float32 - HeroImageGap
    shimmerBar(deviceContext, app, innerX + innerWidth - HeroImageWidth.float32, card.y + 42, HeroImageWidth.float32, HeroImageHeight.float32)
  # branding instead of the headline bars: name, and a pulsing dot with the loading hint
  drawText(deviceContext, app.titleFont, "Newsboard", Box(x: innerX, y: card.y + 42, w: textWidth, h: 34), app.gpu.brushes[brNormal])
  let pulse = 0.5 + 0.5 * sin((uint64(GetTickCount64()) mod 1_000_000'u64).float / 260.0)
  for _ in 0 .. int(pulse * 2.99):
    fillEllipse(deviceContext, innerX + 5, card.y + 93, 5, 5, app.gpu.brushes[brAccentSoft])
  fillEllipse(deviceContext, innerX + 5, card.y + 93, 2.5, 2.5, app.gpu.brushes[brAccent])
  drawText(deviceContext, app.tabFont, tr("Loading feeds…"), Box(x: innerX + 18, y: card.y + 82, w: textWidth - 18, h: 22), app.gpu.brushes[brOld])
  for line, fraction in [1.0'f32, 0.92, 0.55]:                              # teaser text
    shimmerBar(deviceContext, app, innerX, card.y + 108 + line.float32 * 18, textWidth * fraction, 10)
  const rowFractions = [0.82'f32, 0.66, 0.9, 0.58, 0.74, 0.86, 0.62, 0.78]
  for rowPos, row in app.regions.rows:
    let titleMax = card.w - 4 - 14 - 78 - 8
    shimmerBar(deviceContext, app, row.x + 14, row.y + row.h / 2 - 6, titleMax * rowFractions[rowPos mod rowFractions.len], 12)
    shimmerBar(deviceContext, app, card.x + card.w - 4 - 56, row.y + row.h / 2 - 5, 56, 10)   # time stamp

proc drawHero(deviceContext: ComP, app: var App) =
  let card = app.regions.hero
  app.heroTrendRect = Box()
  if app.view.hero < 0:
    if not app.loaded:
      drawSkeleton(deviceContext, app)
    else:
      drawText(deviceContext, app.tabFont, tr("No stories in this category."), Box(x: card.x, y: card.y, w: card.w, h: 40),
               app.gpu.brushes[brOld])
    return
  let article = app.board[app.view.hero]
  let storyInfo = app.view.info.getOrDefault(app.view.hero)
  # soft shadow (three growing, faint layers), then the glass card
  for layer in 0 .. 2:
    let grow = layer.float32 * 2.5
    fillRoundedRect(deviceContext, card.x - grow, card.y + 3 - grow, card.x + card.w + grow, card.y + card.h + 5 + grow, CardRadius + grow,
                    app.gpu.brushes[brShadow])
  fillRoundedRect(deviceContext, card.x, card.y, card.x + card.w, card.y + card.h, CardRadius,
                  if app.hoverHero: app.gpu.brushes[brGlassHover] else: app.gpu.brushes[brGlass])
  strokeRoundedRect(deviceContext, card.x + 0.5, card.y + 0.5, card.x + card.w - 0.5, card.y + card.h - 0.5, CardRadius,
                    app.gpu.brushes[brGlassBorder])
  fillRect(deviceContext, card.x + CardRadius, card.y + 1, card.x + card.w - CardRadius, card.y + 2, app.gpu.brushes[brSpecular])
  if article.aiDone:   # 2 px bar along the top edge: as wide as the score (score 9 = 90 % of the edge)
    let barWidth = (card.w - 2 * CardRadius) * clamp(storyInfo.effScore, 0, 10).float32 / 10
    fillRoundedRect(deviceContext, card.x + CardRadius, card.y + 1, card.x + CardRadius + barWidth, card.y + 3, 1,
                    if storyInfo.effScore >= StrongScore: app.gpu.brushes[brHighlight] else: app.gpu.brushes[brAccent])
  let innerX = card.x + 16
  let innerWidth = card.w - 32
  var cursorY = card.y + 14
  let badgeW = drawBadge(deviceContext, app, article.feedTitle, innerX, cursorY, innerWidth * 0.5)
  var metaText = relativeTime(article.displayTime(), getTime())
  if article.category.len > 0: metaText = displayCategory(article.category) & (if metaText.len > 0: "  ·  " & metaText else: "")
  # right side of the header: the score dots, the breaking pill left of them, then the trend arrow
  var rightEdge = innerX + innerWidth
  if article.aiDone:
    drawScoreDots(deviceContext, app, storyInfo.effScore, rightEdge - ScoreDotsWidth, cursorY)
    rightEdge -= ScoreDotsWidth + 10
    if isBreaking(article, storyInfo):
      let breakingWidth = pillWidthOf(app.badgeFont, breakingLabel())
      discard drawPill(deviceContext, app, breakingLabel(), rightEdge - breakingWidth, cursorY, app.badgeFont, brHighlight, brNew)
      rightEdge -= breakingWidth + 8
  if isRising(app.trend, trendKey(article), storyInfo.effScore):   # rated or not: each has its own history
    app.heroTrendRect = Box(x: rightEdge - 16, y: cursorY, w: 16, h: 18)
    drawText(deviceContext, app.smallFont, TrendArrow, app.heroTrendRect, app.gpu.brushes[brHighlight])
    rightEdge -= 20
  drawText(deviceContext, app.smallFont, metaText, Box(x: innerX + badgeW + 10, y: cursorY, w: rightEdge - (innerX + badgeW + 10) - 8, h: 18),
           app.gpu.brushes[brOld])
  cursorY += 28
  let showImage = app.heroImage.width > 0 and innerWidth + 32 >= HeroImageMinCardWidth
  if showImage and app.heroBrush == nil:   # (re)create the GPU objects from the decoded pixels
    if not createImageBrush(deviceContext, app.heroImage, addr app.heroBitmap, addr app.heroBrush):
      app.failedImages.incl(app.heroImageUrl)
      app.heroImage = DecodedImage()
  var textWidth = innerWidth
  if showImage and app.heroBrush != nil:
    let imageX = innerX + innerWidth - HeroImageWidth.float32
    # the bitmap covers the box: centre it, the overflow is cropped by the rounded-rect fill
    setBrushOffset(app.heroBrush, imageX - (app.heroImage.width - HeroImageWidth).float32 / 2,
                   cursorY - (app.heroImage.height - HeroImageHeight).float32 / 2)
    fillRoundedRect(deviceContext, imageX, cursorY, imageX + HeroImageWidth.float32, cursorY + HeroImageHeight.float32, 10, app.heroBrush)
    strokeRoundedRect(deviceContext, imageX + 0.5, cursorY + 0.5, imageX + HeroImageWidth.float32 - 0.5,
                      cursorY + HeroImageHeight.float32 - 0.5, 10, app.gpu.brushes[brGlassBorder])
    textWidth = innerWidth - HeroImageWidth.float32 - HeroImageGap
  let title = clipTitle(if article.heroTitle.len > 0: article.heroTitle else: article.title, 150)
  var titleHeight = 58'f32
  var titleLayout = createLayout(app.titleFont, toU16Z(title), textWidth, 1000)
  if titleLayout != nil:
    titleHeight = min(metrics(titleLayout).height, 58'f32)
    release(titleLayout)
  drawText(deviceContext, app.titleFont, title, Box(x: innerX, y: cursorY, w: textWidth, h: 58), app.gpu.brushes[brNormal])
  cursorY += titleHeight + 8
  app.heroPill = Box()
  app.sourceRects.setLen(0)
  app.sourceTargets.setLen(0)
  let sourceCount = storyInfo.pubs.len   # independent publishers, the lead's included
  let expanded = sourceCount > 1 and app.expandedHeroKey == app.view.heroKey
  if sourceCount > 1:
    let label = trf("{0} sources", sourceCount) & (if expanded: " ▴" else: " ▾")
    let pillWidth = pillWidthOf(app.smallFont, label)
    fillRoundedRect(deviceContext, innerX, cursorY, innerX + pillWidth, cursorY + 20, 10,
                    if app.hoverPill: app.gpu.brushes[brAccent] else: app.gpu.brushes[brAccentSoft])
    drawText(deviceContext, app.smallFont, label, Box(x: innerX + 8, y: cursorY, w: pillWidth - 8, h: 20),
             if app.hoverPill: app.gpu.brushes[brNew] else: app.gpu.brushes[brNormal])
    app.heroPill = Box(x: innerX, y: cursorY, w: pillWidth, h: 20)
    cursorY += 26
  if expanded:   # one line per other publisher: "Source · title", click opens that article
    const SourceLineHeight = 20'f32
    let capacity = max(0, int((card.y + card.h - 8 - cursorY) / SourceLineHeight))
    var shownCount = storyInfo.sourceIdx.len
    if shownCount > capacity: shownCount = max(0, capacity - 1)   # keep a line for "+n weitere"
    for sourcePos in 0 ..< shownCount:
      let memberIndex = storyInfo.sourceIdx[sourcePos]
      let member = app.board[memberIndex]
      let sourceName = if member.feedTitle.len > 0: member.feedTitle else: publisherOf(member)
      let sourceRect = Box(x: innerX, y: cursorY, w: textWidth, h: SourceLineHeight)
      if sourcePos == app.hoverSource:
        fillRoundedRect(deviceContext, sourceRect.x - 4, sourceRect.y, sourceRect.x + sourceRect.w + 4, sourceRect.y + sourceRect.h, 8,
                        app.gpu.brushes[brGlassHover])
      drawText(deviceContext, app.smallFont, ellipsize(app.smallFont, sourceName & "  ·  " & member.title, textWidth), sourceRect,
               app.gpu.brushes[brNormal])
      app.sourceRects.add(sourceRect)
      app.sourceTargets.add(memberIndex)
      cursorY += SourceLineHeight
    if shownCount < storyInfo.sourceIdx.len and capacity > 0:
      drawText(deviceContext, app.smallFont, trf("+ {0} more", (storyInfo.sourceIdx.len - shownCount)),
               Box(x: innerX, y: cursorY, w: textWidth, h: SourceLineHeight), app.gpu.brushes[brOld])
  else:
    let articleText = clipTitle(heroText(article), HeroTextMaxChars)
    let reasonHeight = if article.reasoning.len > 0: 24'f32 else: 0'f32
    let textHeight = card.y + card.h - cursorY - 8 - reasonHeight
    drawText(deviceContext, app.bodyFont, fitText(app.bodyFont, articleText, textWidth, textHeight),
             Box(x: innerX, y: cursorY, w: textWidth, h: textHeight), app.gpu.brushes[brOld])
    if article.reasoning.len > 0:   # optional: why the AI chose this score
      drawText(deviceContext, app.smallFont, trf("Why: {0}", article.reasoning), Box(x: innerX, y: card.y + card.h - 28, w: textWidth, h: 20),
               app.gpu.brushes[brOld])

proc drawRows(deviceContext: ComP, app: var App) =
  let now = getTime()
  app.rowTrendRects.setLen(0)
  for rowPos, boardIndex in app.view.rows:
    let row = app.regions.rows[rowPos]
    app.rowTrendRects.add(Box())
    let article = app.board[boardIndex]
    if rowPos == app.hoverRow:
      fillRoundedRect(deviceContext, row.x, row.y + 2, row.x + row.w, row.y + row.h - 2, 12, app.gpu.brushes[brGlassHover])
      strokeRoundedRect(deviceContext, row.x + 0.5, row.y + 2.5, row.x + row.w - 0.5, row.y + row.h - 2.5, 12,
                        app.gpu.brushes[brGlassBorder])
    let timeWidth = 78'f32
    let rightEdge = app.regions.hero.x + app.regions.hero.w - 4   # the hero card's right edge
    let textX = row.x + 14   # sources and the short text live in the row's tooltip
    let storyInfo = app.view.info.getOrDefault(boardIndex)
    let breaking = isBreaking(article, storyInfo)
    let rising = isRising(app.trend, trendKey(article), storyInfo.effScore)
    if breaking:   # accent bar at the left edge
      fillRoundedRect(deviceContext, row.x + 1, row.y + 8, row.x + 4, row.y + row.h - 8, 1.5, app.gpu.brushes[brHighlight])
    let titleWidth = rightEdge - timeWidth - 8 - textX - (if rising: 18'f32 else: 0'f32)
    if rising:
      app.rowTrendRects[rowPos] = Box(x: rightEdge - timeWidth - 18, y: row.y, w: 16, h: row.h)
      drawText(deviceContext, app.smallFont, TrendArrow, app.rowTrendRects[rowPos], app.gpu.brushes[brHighlight])
    let titleBrush = if breaking: app.gpu.brushes[brHighlight] else: app.gpu.brushes[brNormal]
    let shownTitle = if article.heroTitle.len > 0: article.heroTitle else: article.title
    drawText(deviceContext, app.rowFont, ellipsize(app.rowFont, shownTitle, titleWidth), Box(x: textX, y: row.y, w: titleWidth, h: row.h), titleBrush)
    let timeText = relativeTime(article.displayTime(), now)
    let timeTextWidth = min(measure(app.smallFont, timeText) + 2, timeWidth)   # right-aligned: the text ends at rightEdge
    drawText(deviceContext, app.smallFont, timeText, Box(x: rightEdge - timeTextWidth, y: row.y, w: timeTextWidth + 2, h: row.h),
             app.gpu.brushes[brOld])

proc drawTooltip(deviceContext: ComP, app: var App) =
  ## The hovered row's tooltip: source pills (the row's source, then the story's other publishers)
  ## and the short text, in a glass panel below the row (above it near the bottom of the window).
  if not app.tipVisible or app.hoverTrend >= 0 or app.hoverRow < 0 or app.hoverRow >= app.view.rows.len: return
  let boardIndex = app.view.rows[app.hoverRow]
  let article = app.board[boardIndex]
  let row = app.regions.rows[app.hoverRow]
  var sources = tooltipSources(article, app.view.info.getOrDefault(boardIndex))
  if sources.len > MaxTooltipPills:
    sources = sources[0 ..< MaxTooltipPills - 1] & @["+" & $(sources.len - MaxTooltipPills + 1)]
  let text = clipTitle(tooltipText(article), 320)
  if sources.len == 0 and text.len == 0: return
  let panelWidth = min(TooltipMaxWidth, app.width.float32 - 2 * Pad)
  let innerWidth = panelWidth - 2 * TooltipPad
  const PillHeight = 18'f32
  const PillGap = 6'f32
  # pills left to right, wrapping into further lines
  var pills: seq[tuple[x, y: float32, name: string]]
  var cursorX = 0'f32
  var cursorY = 0'f32
  for name in sources:
    let pillWidth = measure(app.badgeFont, ellipsize(app.badgeFont, name, 136)) + 14   # as drawBadge sizes it
    if cursorX > 0 and cursorX + pillWidth > innerWidth:
      cursorX = 0; cursorY += PillHeight + PillGap
    pills.add((x: cursorX, y: cursorY, name: name))
    cursorX += pillWidth + PillGap
  let pillsHeight = if pills.len > 0: cursorY + PillHeight else: 0'f32
  # the feed picture of the article, once it is downloaded and decoded: left of the text
  let imageUrl = article.imageUrl
  let tipImage = app.tipImages.getOrDefault(imageUrl)
  if tipImage.width > 0 and not app.tipGpu.hasKey(imageUrl):
    var gpuImage: TipImageGpu
    if createImageBrush(deviceContext, tipImage, addr gpuImage.bitmap, addr gpuImage.brush):
      app.tipGpu[imageUrl] = gpuImage
    else:
      app.failedImages.incl(imageUrl)
      app.tipImages.del(imageUrl)
  let showImage = app.tipGpu.hasKey(imageUrl)
  let textWidth = if showImage: innerWidth - TipImageWidth.float32 - 12 else: innerWidth
  let shownText = fitText(app.bodyFont, text, textWidth, 84)   # about 4 lines
  let textHeight = if shownText.len > 0: textHeightOf(app.bodyFont, shownText, textWidth) else: 0'f32
  let bodyHeight = max(textHeight, if showImage: TipImageHeight.float32 else: 0'f32)
  let panelHeight = 2 * TooltipPad + pillsHeight + (if pillsHeight > 0 and bodyHeight > 0: 8'f32 else: 0'f32) + bodyHeight
  let panelX = clamp(row.x + 24, Pad, max(Pad, app.width.float32 - Pad - panelWidth))
  let panelY = max(row.y - panelHeight - 2, TabBarH + 2)   # always above the headline
  for fill in [brPanel, brGlass]:   # a nearly opaque panel: readable over the rows below, whatever the window opacity
    fillRoundedRect(deviceContext, panelX, panelY, panelX + panelWidth, panelY + panelHeight, 12, app.gpu.brushes[fill])
  strokeRoundedRect(deviceContext, panelX + 0.5, panelY + 0.5, panelX + panelWidth - 0.5, panelY + panelHeight - 0.5, 12,
                    app.gpu.brushes[brGlassBorder])
  for pill in pills:
    discard drawBadge(deviceContext, app, pill.name, panelX + TooltipPad + pill.x, panelY + TooltipPad + pill.y, 150)
  let bodyY = panelY + TooltipPad + pillsHeight + (if pillsHeight > 0: 8'f32 else: 0'f32)
  var textX = panelX + TooltipPad
  if showImage:
    let gpuImage = app.tipGpu[imageUrl]
    let imageX = panelX + TooltipPad
    setBrushOffset(gpuImage.brush, imageX - (tipImage.width - TipImageWidth).float32 / 2,
                   bodyY - (tipImage.height - TipImageHeight).float32 / 2)
    fillRoundedRect(deviceContext, imageX, bodyY, imageX + TipImageWidth.float32, bodyY + TipImageHeight.float32, 8, gpuImage.brush)
    strokeRoundedRect(deviceContext, imageX + 0.5, bodyY + 0.5, imageX + TipImageWidth.float32 - 0.5,
                      bodyY + TipImageHeight.float32 - 0.5, 8, app.gpu.brushes[brGlassBorder])
    textX += TipImageWidth.float32 + 12
  if shownText.len > 0:
    drawText(deviceContext, app.bodyFont, shownText, Box(x: textX, y: bodyY, w: textWidth, h: textHeight + 2),
             app.gpu.brushes[brNormal])

proc drawTrendTooltip(deviceContext: ComP, app: var App) =
  ## Explains the rising arrow under the pointer: how far the story's score climbed and since when.
  if not app.tipVisible or app.hoverTrend < 0: return
  var key = ""
  var score = 0
  var anchor = Box()
  if app.hoverTrend == 0:
    if app.view.hero < 0: return
    key = trendKey(app.board[app.view.hero])
    score = app.view.info.getOrDefault(app.view.hero).effScore
    anchor = app.heroTrendRect
  else:
    let rowPos = app.hoverTrend - 1
    if rowPos >= app.view.rows.len or rowPos >= app.rowTrendRects.len: return
    let boardIndex = app.view.rows[rowPos]
    key = trendKey(app.board[boardIndex])
    score = app.view.info.getOrDefault(boardIndex).effScore
    anchor = app.rowTrendRects[rowPos]
  let text = trendExplanation(app.trend, key, score)
  if text.len == 0 or anchor.w <= 0: return
  let panelWidth = min(260'f32, app.width.float32 - 2 * Pad)
  let innerWidth = panelWidth - 2 * TooltipPad
  let textHeight = textHeightOf(app.bodyFont, text, innerWidth)
  let panelHeight = 2 * TooltipPad + textHeight
  let panelX = clamp(anchor.x + anchor.w / 2 - panelWidth / 2, Pad, max(Pad, app.width.float32 - Pad - panelWidth))
  let above = anchor.y - panelHeight - 4
  let panelY = if above >= TabBarH + 2: above else: anchor.y + anchor.h + 4   # below it when there is no room above
  for fill in [brPanel, brGlass]:
    fillRoundedRect(deviceContext, panelX, panelY, panelX + panelWidth, panelY + panelHeight, 12, app.gpu.brushes[fill])
  strokeRoundedRect(deviceContext, panelX + 0.5, panelY + 0.5, panelX + panelWidth - 0.5, panelY + panelHeight - 0.5, 12,
                    app.gpu.brushes[brGlassBorder])
  drawText(deviceContext, app.bodyFont, text, Box(x: panelX + TooltipPad, y: panelY + TooltipPad, w: innerWidth, h: textHeight + 2),
           app.gpu.brushes[brNormal])

proc drawTabs(deviceContext: ComP, app: var App) =
  let bar = app.regions.tabBar
  app.tabRects.setLen(0)
  var tabX = Pad
  if not app.loaded:   # placeholder pills until the real categories are known
    for width in [58'f32, 84, 72, 96, 66]:
      if tabX + width > app.regions.gearBtn.x - Pad: break
      shimmerBar(deviceContext, app, tabX, 9, width, bar.h - 18)
      tabX += width + 8
  else:
    for tabPos, name in app.tabs:
      let shownName = tabLabel(name)
      let tabWidth = measure(app.tabFont, shownName) + 18
      if tabX + tabWidth > app.regions.gearBtn.x - Pad: break   # no room left: never reach into the gear icon
      let tabRect = Box(x: tabX, y: 0, w: tabWidth, h: bar.h)
      app.tabRects.add(tabRect)
      let active = name == app.activeTab
      if active:
        fillRoundedRect(deviceContext, tabRect.x, 7, tabRect.x + tabRect.w, bar.h - 7, (bar.h - 14) / 2, app.gpu.brushes[brAccentSoft])
      elif tabPos == app.hoverTab:
        fillRoundedRect(deviceContext, tabRect.x, 7, tabRect.x + tabRect.w, bar.h - 7, (bar.h - 14) / 2, app.gpu.brushes[brGlass])
      drawText(deviceContext, app.tabFont, shownName, Box(x: tabRect.x + 9, y: 0, w: tabWidth - 9, h: bar.h),
               if active or tabPos == app.hoverTab: app.gpu.brushes[brNormal] else: app.gpu.brushes[brOld])
      tabX += tabWidth + 2
  # settings icon: three horizontal sliders (line + knob). Same muted brush as the close "x" at rest; the whole
  # button cell is the hit area, the hover shows a soft rounded highlight and the full-contrast brush.
  let gear = app.regions.gearBtn
  let gearX = gear.x + gear.w / 2
  let gearY = gear.h / 2
  if app.hoverGear:
    fillRoundedRect(deviceContext, gearX - 14, gearY - 15, gearX + 14, gearY + 15, 8, app.gpu.brushes[brGlass])
  let gearBrush = if app.hoverGear: app.gpu.brushes[brNormal] else: app.gpu.brushes[brIconDim]
  const knobOffsets = [-3'f32, 3, -1]   # knob position per slider, relative to the icon centre
  for slider in 0 ..< 3:
    let lineY = gearY + (slider - 1).float32 * 5.5
    fillRect(deviceContext, gearX - 7, lineY - 0.5, gearX + 7, lineY + 0.5, gearBrush)
    fillEllipse(deviceContext, gearX + knobOffsets[slider], lineY, 1.8, 1.8, gearBrush)
  # close button
  let closeButton = app.regions.closeBtn
  let closeX = closeButton.x + closeButton.w / 2
  let closeY = closeButton.h / 2
  if app.hoverClose: fillEllipse(deviceContext, closeX, closeY, 15, 15, app.gpu.brushes[brGlassHover])
  let closeBrush = if app.hoverClose: app.gpu.brushes[brNormal] else: app.gpu.brushes[brOld]
  # a drawn "x" would need lines; two thin squares are enough at this size
  for offset in -5 .. 5:
    fillRect(deviceContext, closeX + offset.float32 - 0.5, closeY + offset.float32 - 0.5, closeX + offset.float32 + 0.5, closeY + offset.float32 + 0.5,
             closeBrush)
    fillRect(deviceContext, closeX + offset.float32 - 0.5, closeY - offset.float32 - 0.5, closeX + offset.float32 + 0.5, closeY - offset.float32 + 0.5,
             closeBrush)

proc drawStatus(deviceContext: ComP, app: var App) =
  let statusBar = app.regions.status
  var leftText = if app.loaded: trn("{0} story", "{0} stories", app.board.len) else: tr("Loading feeds…")
  if app.view.hidden > 0: leftText.add("  ·  " & trf("{0} hidden", app.view.hidden))
  if app.view.excluded > 0: leftText.add("  ·  " & trf("{0} excluded", app.view.excluded))
  if app.lastUpdate.toUnix() > 0: leftText.add("  ·  " & trf("updated {0}", app.lastUpdate.local().format("HH:mm")))
  let lineH = statusBar.h - 18'f32   # the first line keeps its former height, the feed source gets the rest
  drawText(deviceContext, app.statusFont, leftText, Box(x: Pad, y: statusBar.y, w: statusBar.w * 0.55, h: lineH), app.gpu.brushes[brOld])
  drawText(deviceContext, app.statusFont, app.aiState, Box(x: statusBar.w * 0.55, y: statusBar.y, w: statusBar.w * 0.45 - Pad, h: lineH),
           app.gpu.brushes[brOld])
  drawText(deviceContext, app.statusFont, app.feedState, Box(x: Pad, y: statusBar.y + lineH - 4, w: statusBar.w - 2 * Pad, h: 22),
           app.gpu.brushes[brOld])

proc drawFrame(app: var App) =
  let deviceContext = app.gpu.deviceContext
  clear(deviceContext, rgbColor(app.palette.bg, app.palette.tintAlpha))   # translucent: blurred desktop shows through
  drawTabs(deviceContext, app)
  drawHero(deviceContext, app)
  drawRows(deviceContext, app)
  drawStatus(deviceContext, app)
  drawTooltip(deviceContext, app)
  drawTrendTooltip(deviceContext, app)
  # rounded rim + a faint top highlight; the corners outside the radius stay transparent
  let windowWidth = app.width.float32
  let windowHeight = app.height.float32
  strokeRoundedRect(deviceContext, 0.5, 0.5, windowWidth - 0.5, windowHeight - 0.5, WindowRadius, app.gpu.brushes[brGlassBorder])
  fillRect(deviceContext, WindowRadius, 1, windowWidth - WindowRadius, 2, app.gpu.brushes[brSpecular])

proc paint(app: var App) =
  if app.hwnd == 0 or app.width <= 0 or app.height <= 0: return
  if app.gpu.deviceContext == nil:
    if not initGpu(app.gpu, app.hwnd, app.width, app.height, brushColors(app.palette)):
      return
    app.gpuThemeGen = app.themeGen
    buildFonts(app)
  if not resizeGpu(app.gpu, app.width, app.height):
    releaseGpu(app.gpu); freeFonts(app); requestRender(); return
  if app.gpuThemeGen != app.themeGen:
    if setBrushColors(app.gpu, brushColors(app.palette)): app.gpuThemeGen = app.themeGen
  app.gpu.beginFrame()
  drawFrame(app)
  let drawResult = app.gpu.endDrawFrame()   # HRESULT
  if drawResult < 0:
    # device lost / target must be rebuilt: drop everything, next paint re-inits
    releaseGpu(app.gpu); freeFonts(app); requestRender(); return
  discard app.gpu.presentFrame()

# ---------------------------------------------------------------- input

proc openUrl(url: string) =
  if url.len > 0:
    discard ShellExecuteW(HWND(0), newWideCString("open"), newWideCString(url), nil, nil, SW_SHOWNORMAL)

proc openArticle(article: Headline) =
  activateArticle(article, openUrl, gApp.onArticleClick)

proc xOf(lParam: LPARAM): float32 = int16(lParam and 0xFFFF).float32
proc yOf(lParam: LPARAM): float32 = int16((lParam shr 16) and 0xFFFF).float32

proc hitTest(app: App, x, y: float32): tuple[tab, row, source: int, hero, close, gear, pill: bool, trend: int] =
  result = (-1, -1, -1, false, false, false, false, -1)
  if app.regions.gearBtn.contains(x, y): result.gear = true; return
  if app.regions.closeBtn.contains(x, y): result.close = true; return
  if y < TabBarH:
    for tabPos, tabRect in app.tabRects:
      if tabRect.contains(x, y): result.tab = tabPos; return
    return
  if app.view.hero >= 0 and app.regions.hero.contains(x, y):
    result.hero = true
    if app.heroTrendRect.contains(x, y): result.trend = 0
    if app.heroPill.contains(x, y): result.pill = true
    else:
      for sourcePos, sourceRect in app.sourceRects:
        if sourceRect.contains(x, y): result.source = sourcePos; break
    return
  let row = rowAt(app.regions, x, y)
  if row >= 0 and row < app.view.rows.len:
    result.row = row
    if row < app.rowTrendRects.len and app.rowTrendRects[row].contains(x, y): result.trend = row + 1

proc updateHover(app: var App, x, y: float32) =
  let hit = hitTest(app, x, y)
  if hit.row != app.hoverRow or hit.trend != app.hoverTrend:   # another row or arrow: its tooltip starts over
    app.tipVisible = false
    if app.hwnd != 0:
      discard KillTimer(app.hwnd, TimerTip)
      if hit.row >= 0 or hit.trend >= 0: discard SetTimer(app.hwnd, TimerTip, UINT(TipDelayMs), nil)
  if hit.tab != app.hoverTab or hit.row != app.hoverRow or hit.hero != app.hoverHero or hit.close != app.hoverClose or
     hit.gear != app.hoverGear or hit.pill != app.hoverPill or hit.source != app.hoverSource or hit.trend != app.hoverTrend:
    app.hoverTab = hit.tab; app.hoverRow = hit.row; app.hoverHero = hit.hero; app.hoverClose = hit.close
    app.hoverGear = hit.gear; app.hoverPill = hit.pill; app.hoverSource = hit.source; app.hoverTrend = hit.trend
    syncTipImage(app)   # a hovered row's picture starts downloading during the tooltip delay
    requestRender()

proc showMenu(app: var App, x, y: int32, target: int = -1) =
  ## `target` = board index of the article under the cursor (-1 = none): adds the feedback entries.
  let menu = CreatePopupMenu()
  if target >= 0:
    discard AppendMenuW(menu, MF_STRING, IdSave, tr("Save – more like this"))
    discard AppendMenuW(menu, MF_STRING, IdDismiss, tr("Hide – less like this"))
    discard AppendMenuW(menu, MF_SEPARATOR, 0, nil)
  discard AppendMenuW(menu, MF_STRING, IdRefresh, tr("Refresh now"))
  discard AppendMenuW(menu, UINT(MF_STRING or (if app.alwaysOnTop: MF_CHECKED else: 0)), IdTop, tr("Always on top"))
  discard AppendMenuW(menu, MF_SEPARATOR, 0, nil)
  discard AppendMenuW(menu, MF_STRING, IdGear, tr("Settings…"))
  discard AppendMenuW(menu, MF_STRING, IdFeeds, tr("Open feeds.json"))
  discard AppendMenuW(menu, MF_STRING, IdSettings, tr("Open settings.json"))
  discard AppendMenuW(menu, MF_SEPARATOR, 0, nil)
  discard AppendMenuW(menu, MF_STRING, IdQuit, tr("Quit"))
  discard SetForegroundWindow(app.hwnd)
  let chosenCommand = TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON, x, y, 0, app.hwnd, nil)
  discard DestroyMenu(menu)
  template call(callback: proc ()) =
    if not callback.isNil: callback()
  case chosenCommand.int
  of IdRefresh: call(app.onRefresh)
  of IdTop: call(app.onToggleTop)
  of IdGear: call(app.onGear)
  of IdSave, IdDismiss:
    if target >= 0 and target < app.board.len and not app.onSignal.isNil:
      app.onSignal(app.board[target], if chosenCommand.int == IdSave: skSave else: skDismiss)
  of IdFeeds: call(app.onOpenFeeds)
  of IdSettings: call(app.onOpenSettings)
  of IdQuit: call(app.onQuit)
  else: discard

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_CREATE:
    gApp.hwnd = hwnd
    var clientRect: RECT
    discard GetClientRect(hwnd, addr clientRect)
    gApp.width = clientRect.right; gApp.height = clientRect.bottom
    discard SetTimer(hwnd, TimerTick, UINT(TickMs), nil)
    if not gApp.loaded: discard SetTimer(hwnd, TimerSkeleton, UINT(SkeletonMs), nil)
    discard enableBlurBehind(hwnd)   # frosted glass (Windows 10/11); without it the tint is just translucent
    result = 0
  of WM_SIZE:
    gApp.width = LOWORD(lParam).int32; gApp.height = HIWORD(lParam).int32
    setRoundedRegion(hwnd, gApp.width, gApp.height, WindowRadius.int32)
    recompute(gApp)
    requestRender()
    result = 0
  of WM_GETMINMAXINFO:
    let minMaxInfo = cast[ptr MINMAXINFO](lParam)
    minMaxInfo.ptMinTrackSize = POINT(x: MinW, y: MinH)
    result = 0
  of WM_PAINT:
    discard ValidateRect(hwnd, nil)
    paint(gApp)
    result = 0
  of WM_ERASEBKGND:
    result = 1
  of WM_NCHITTEST:
    var clientPoint = POINT(x: LONG(GET_X_LPARAM(lParam)), y: LONG(GET_Y_LPARAM(lParam)))
    discard ScreenToClient(hwnd, addr clientPoint)
    let x = clientPoint.x; let y = clientPoint.y
    let left = x < ResizeBorder; let right = x >= gApp.width - ResizeBorder
    let top = y < ResizeBorder; let bottom = y >= gApp.height - ResizeBorder
    if top and left: result = HTTOPLEFT
    elif top and right: result = HTTOPRIGHT
    elif bottom and left: result = HTBOTTOMLEFT
    elif bottom and right: result = HTBOTTOMRIGHT
    elif left: result = HTLEFT
    elif right: result = HTRIGHT
    elif top: result = HTTOP
    elif bottom: result = HTBOTTOM
    else:
      let hit = hitTest(gApp, x.float32, y.float32)
      # empty tab-bar space and the status bar drag the window
      if (y.float32 < TabBarH and hit.tab < 0 and not hit.close and not hit.gear) or y.float32 >= gApp.regions.status.y:
        result = HTCAPTION
      else:
        result = HTCLIENT
  of WM_LBUTTONDOWN:
    gApp.pressing = true; gApp.dragging = false; gApp.dragMoved = false
    discard GetCursorPos(addr gApp.pressScreen)
    discard SetCapture(hwnd)
    discard SetTimer(hwnd, TimerHold, UINT(HoldMs), nil)
    result = 0
  of WM_CAPTURECHANGED:
    discard KillTimer(hwnd, TimerHold)
    gApp.pressing = false
    if gApp.dragging:
      gApp.dragging = false
      if not gApp.onGeom.isNil: gApp.onGeom()
    result = 0
  of WM_MOUSEMOVE:
    if gApp.pressing:
      var cursor: POINT
      discard GetCursorPos(addr cursor)
      let dx = cursor.x - gApp.pressScreen.x; let dy = cursor.y - gApp.pressScreen.y
      if gApp.dragging:
        if abs(dx) > HoldSlop or abs(dy) > HoldSlop: gApp.dragMoved = true
        discard SetWindowPos(hwnd, HWND(0), gApp.dragOrigin.x + dx, gApp.dragOrigin.y + dy, 0, 0,
                             SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE)
        return 0
      elif abs(dx) > HoldSlop or abs(dy) > HoldSlop:
        discard KillTimer(hwnd, TimerHold)   # moved too soon: an ordinary click or a scroll gesture, not a long press
    if not gApp.tracking:
      trackMouseLeave(hwnd)
      gApp.tracking = true
    updateHover(gApp, xOf(lParam), yOf(lParam))
    result = 0
  of WM_MOUSELEAVE:
    gApp.tracking = false
    updateHover(gApp, -1, -1)
    result = 0
  of WM_SETCURSOR:
    if LOWORD(lParam).int == HTCLIENT:
      if gApp.dragging:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEALL))
        return 1
      let isHot = gApp.hoverTab >= 0 or gApp.hoverRow >= 0 or gApp.hoverHero or gApp.hoverClose or gApp.hoverGear or gApp.hoverPill or gApp.hoverSource >= 0
      discard SetCursor(LoadCursorW(HINSTANCE(0), if isHot: IDC_HAND else: IDC_ARROW))
      result = 1
    else:
      result = DefWindowProcW(hwnd, msg, wParam, lParam)
  of WM_LBUTTONUP:
    gApp.tipVisible = false
    let wasDragging = gApp.dragging and gApp.dragMoved
    discard KillTimer(hwnd, TimerHold)
    if gApp.pressing: discard ReleaseCapture()   # WM_CAPTURECHANGED ends the drag and reports the new geometry
    if wasDragging: return 0                     # a long press that moved the window is no click
    let hit = hitTest(gApp, xOf(lParam), yOf(lParam))
    if hit.gear:
      if not gApp.onGear.isNil: gApp.onGear()
    elif hit.close:
      if not gApp.onQuit.isNil: gApp.onQuit()
    elif hit.tab >= 0 and hit.tab < gApp.tabs.len:
      gApp.activeTab = gApp.tabs[hit.tab]
      recompute(gApp)
      requestRender()
    elif hit.pill:   # fold the hero's other sources in or out
      gApp.expandedHeroKey = if gApp.expandedHeroKey == gApp.view.heroKey: "" else: gApp.view.heroKey
      requestRender()
    elif hit.source >= 0 and hit.source < gApp.sourceTargets.len:
      openArticle(gApp.board[gApp.sourceTargets[hit.source]])
    elif hit.hero and gApp.view.hero >= 0:
      openArticle(gApp.board[gApp.view.hero])
    elif hit.row >= 0:
      openArticle(gApp.board[gApp.view.rows[hit.row]])
    result = 0
  of WM_CONTEXTMENU:
    gApp.tipVisible = false
    var x = GET_X_LPARAM(lParam)
    var y = GET_Y_LPARAM(lParam)
    if x == -1 and y == -1:
      let bounds = windowRect(); x = bounds.x; y = bounds.y
    var target = -1
    if not (x == -1 and y == -1):   # opened by mouse: which article is under the cursor?
      var clientPoint = POINT(x: LONG(x), y: LONG(y))
      discard ScreenToClient(hwnd, addr clientPoint)
      let hit = hitTest(gApp, clientPoint.x.float32, clientPoint.y.float32)
      if hit.hero and gApp.view.hero >= 0: target = gApp.view.hero
      elif hit.row >= 0 and hit.row < gApp.view.rows.len: target = gApp.view.rows[hit.row]
    showMenu(gApp, x.int32, y.int32, target)
    result = 0
  of WM_EXITSIZEMOVE:
    if not gApp.onGeom.isNil: gApp.onGeom()
    result = 0
  of WM_TIMER:
    if wParam.int == TimerTick:
      if not gApp.onTick.isNil: gApp.onTick()
      requestRender() # relative timestamps age
    elif wParam.int == TimerSkeleton:
      if gApp.loaded: discard KillTimer(hwnd, TimerSkeleton)
      else: requestRender()
    elif wParam.int == TimerHold:   # the button stayed down: switch to moving the window
      discard KillTimer(hwnd, TimerHold)
      if gApp.pressing:
        var bounds: RECT
        discard GetWindowRect(hwnd, addr bounds)
        gApp.dragOrigin = POINT(x: bounds.left, y: bounds.top)
        gApp.dragging = true
        gApp.tipVisible = false
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEALL))
        requestRender()
    elif wParam.int == TimerTip:   # hovered long enough: show the row's tooltip
      discard KillTimer(hwnd, TimerTip)
      if gApp.hoverRow >= 0 or gApp.hoverTrend >= 0:
        gApp.tipVisible = true
        requestRender()
    result = 0
  of WM_SETTINGCHANGE:
    refreshSystemLanguage()   # "auto" follows the Windows display language
    let newPalette = resolvePalette().withOpacity(gApp.opacityPct)
    if newPalette != gApp.palette:
      gApp.palette = newPalette
      inc gApp.themeGen
      requestRender()
    result = DefWindowProcW(hwnd, msg, wParam, lParam)
  of WmFetchDone:
    if not gApp.onFetchDone.isNil: gApp.onFetchDone()
    result = 0
  of WM_FEEDLINK:
    if not gApp.onFeedLink.isNil: gApp.onFeedLink()
    result = 0
  of WM_IMAGEDONE:
    let (ready, outcome) = pollImage()
    if ready:
      if outcome.pageUrl.len > 0:   # answer of a page lookup
        if outcome.pageImageUrl.len > 0 and not gApp.onPageImage.isNil:
          gApp.onPageImage(outcome.pageUrl, outcome.pageImageUrl)   # sets the url on the board; the picture follows
        else:
          gApp.pagesWithoutImage.incl(outcome.pageUrl)
      elif outcome.path.len == 0:
        gApp.failedImages.incl(outcome.url)
      elif outcome.url == gApp.heroImageUrl:   # (the hero may have changed while it downloaded)
        gApp.heroImage = decodeImageFile(outcome.path, HeroImageWidth, HeroImageHeight)
        if gApp.heroImage.width == 0: gApp.failedImages.incl(outcome.url)
      if outcome.pageUrl.len == 0 and outcome.path.len > 0 and outcome.url == tipImageUrlOf(gApp) and
         outcome.url notin gApp.tipImages:   # the hovered row's picture for its tooltip
        if gApp.tipImages.len >= MaxTipImages:
          gApp.tipImages.clear()
          releaseHeroImageGpu(gApp)
        let decoded = decodeImageFile(outcome.path, TipImageWidth, TipImageHeight)
        if decoded.width > 0: gApp.tipImages[outcome.url] = decoded
        else: gApp.failedImages.incl(outcome.url)
      syncHeroImage(gApp)   # next picture, if the hero moved on
      syncTipImage(gApp)
      requestRender()
    result = 0
  of WM_EMBEDDONE:
    if not gApp.onEmbedDone.isNil: gApp.onEmbedDone()
    result = 0
  of WM_TOPICSDONE:
    if not gApp.onTopicsDone.isNil: gApp.onTopicsDone()
    result = 0
  of WM_AIDONE:
    if not gApp.onAiDone.isNil: gApp.onAiDone()
    result = 0
  of WM_CLOSE:
    if not gApp.onQuit.isNil: gApp.onQuit() else: discard DestroyWindow(hwnd)
    result = 0
  of WM_DESTROY:
    discard KillTimer(hwnd, TimerTick)
    releaseGpu(gApp.gpu)
    freeFonts(gApp)
    PostQuitMessage(0)
    result = 0
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc setWindowOpacity*(percent: int) =
  ## Live change of the main window's opacity (the settings window's slider): the brushes are rebuilt through
  ## the theme generation, the surface itself is cleared with the palette's alpha in `drawFrame`.
  gApp.opacityPct = clamp(percent, MinWindowOpacity, 100)
  gApp.palette = gApp.palette.withOpacity(gApp.opacityPct)
  inc gApp.themeGen
  requestRender()

proc setThemeMode*(mode: ThemeMode) =
  ## Live change of the colour scheme (dark / light / follow Windows) of the main window; dialogs opened
  ## afterwards pick it up through `resolvePalette`.
  gThemeMode = mode
  gApp.palette = resolvePalette().withOpacity(gApp.opacityPct)
  inc gApp.themeGen
  requestRender()

proc createMainWindow*(x, y, width, height: int32, onTop: bool, opacityPct: int = DefaultWindowOpacity): HWND =
  gApp.opacityPct = clamp(opacityPct, MinWindowOpacity, 100)
  gApp.palette = resolvePalette().withOpacity(gApp.opacityPct)
  gApp.hoverTab = -1; gApp.hoverRow = -1; gApp.hoverSource = -1; gApp.hoverTrend = -1
  gApp.activeTab = AllTab
  gApp.tabs = @[AllTab]
  gApp.subRows = 6
  gApp.heroMaxAgeSecs = 24 * 3600
  gApp.heroAgePenalty = HeroAgePenaltyPerHour
  gApp.alwaysOnTop = onTop
  gApp.width = width; gApp.height = height

  discard registerWindowClass(ClassName, wndProc, UINT(CS_HREDRAW or CS_VREDRAW), icon = true)

  var extendedStyle = DWORD(WS_EX_NOREDIRECTIONBITMAP or WS_EX_APPWINDOW)
  if onTop: extendedStyle = extendedStyle or DWORD(WS_EX_TOPMOST)
  result = CreateWindowExW(extendedStyle, ClassName, "Newsboard",
                           DWORD(WS_POPUP or WS_VISIBLE or WS_MINIMIZEBOX or WS_SYSMENU),
                           x, y, width, height, 0, 0, GetModuleHandleW(nil), nil)
