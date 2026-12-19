## The state record of the Newsboard window (data, hover, tooltips, pictures), the sizes shared by drawing and input and
## the single `gBoard`. The behaviour lives in boardview.nim (state changes, input) and boarddraw.nim (a frame).

import std/[times, monotimes, tables, sets]
import ../model, ../trend, ../localrank
import ./layout, ./themecolors, ./boardtypes

export layout, themecolors, boardtypes

const
  HeroImageWidth* = 160'i32      # hero picture box (pixels); the picture is cover-cropped into it
  HeroImageHeight* = 120'i32
  HeroImageGap* = 14'f32
  HeroImageMinCardWidth* = 460'f32   # narrower hero cards show no picture
  TipDelayMs* = 450      # hover time before a row's tooltip appears
  TooltipMaxWidth* = 380'f32
  TooltipPad* = 12'f32
  MaxTooltipPills* = 5
  MaxMenuAuthors* = 3            # byline names offered in the context menu (mcAuthor1 .. mcAuthor3)
  TipImageWidth* = 112'i32       # the feed picture in a row's tooltip (cover-cropped)
  TipImageHeight* = 76'i32
  MaxTipImages* = 12
  ScoreDotSize* = 7'f32        # the hero's score bar: ten dots, filled = score
  ScoreDotGap* = 4'f32
  ScoreDotsWidth* = 10 * ScoreDotSize + 9 * ScoreDotGap
  StrongScore* = 8             # from this score on the dots and the top bar use the highlight colour
  TrendArrow* = "▲"
  CardRadius* = 16'f32
  WindowRadius* = 18'f32
  MinWindowWidth* = 420'i32
  MinWindowHeight* = 360'i32
  ResizeBorder* = 6'i32
  SkeletonMs* = 50       # shimmer frame interval while the first feeds load
  TickMs* = 60_000       # relative timestamps age
  TabFadeMs* = 320       # the headlines fade in this long after a tab switch
  TabFadeFrameMs* = 16   # frame interval of that fade
  TabFadeStartAlpha* = 0'f32   # the new content starts invisible: the old one is still fully there (crossfade)
  RowSlideMs* = 320      # rows glide to their new slot (and a new one fades in) this long after new articles arrived

type
  Hit* = tuple[tab, row, source: int, hero, close, gear, pill, tray: bool, trend, author: int]

  MenuCommand* = enum
    mcSave, mcDismiss,
    mcAuthor1, mcAuthor2, mcAuthor3,   ## open the page of the 1st / 2nd / 3rd person in the article's byline
    mcRefresh, mcToggleTop, mcSettings, mcOpenFeeds, mcOpenSettings, mcQuit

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
    fadeStart*: int64        ## nowTicks() of the last tab switch (0 = no fade): the new hero and rows fade in from there ...
    fadeOldValid*: bool      ## ... while the previous tab's content (the three fields below) fades out
    fadeOld*: View
    fadeOldImage*: DecodedImage
    fadeOldImageUrl*: string
    rowAnimStart*: int64     ## nowTicks() when new articles moved the rows (0 = no slide)
    rowKeys*: seq[string]    ## trendKey of each shown row, to find where a story was before the next recompute
    rowFrom*: seq[int]      ## parallel to view.rows: the row position the story came from (-1 = new)
    subRows*: int
    perCategory*: int        # most stories of one category on screen (0 = no limit)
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
    hoverHero*, hoverClose*, hoverGear*, hoverPill*, hoverTray*: bool
    tipVisible*: bool         # the hovered row's (or arrow's) tooltip is showing
    hoverTrend*: int          # -1 = pointer not on a rising arrow, 0 = the hero's, 1 + n = row n's
    heroTrendRect*: Box        # where the hero's rising arrow was last drawn (zero-sized: none)
    rowTrendRects*: seq[Box]   # the same for the rows, parallel to view.rows
    # hero: expandable source list (rectangles of the last drawn frame, like tabRects)
    expandedHeroKey*: string   # heroKey whose sources are unfolded ("" = none)
    heroPill*: Box             # the "N Quellen" pill, zero-sized when the hero has a single source
    sourceRects*: seq[Box]
    sourceTargets*: seq[int]   # board index per sourceRects entry
    authorRects*: seq[Box]     # the hero's byline names (last drawn frame); a click opens that author's page
    authorTargets*: seq[string]   # name per authorRects entry
    hoverAuthor*: int          # -1 = none, else the authorRects entry under the pointer
    trend*: ScoreHistory      # persisted by newsboard.nim (trend.json)
    # pictures: the decoded pixels live here, the backend keeps its own copy per url
    heroImageUrl*: string
    heroImage*: DecodedImage
    failedImages*: HashSet[string]
    tipImages*: Table[string, DecodedImage]   # decoded feed pictures of recently hovered rows (url -> pixels)
    pagesWithoutImage*: HashSet[string]   # article links whose page gave no image (this session)
    dismissed*: HashSet[string]   # headlineKeys the reader hid (signals.json)
    preferredCategories*: seq[string]   # the reader's preferred categories (score bonus)
    avoidedCategories*: seq[string]     # the categories to see less of (score penalty)
    excludedTerms*: seq[string]         # categories / title words that hide a story completely
    interest*: InterestProfile          # local prioritisation of unrated stories (localrank.nim)
    ratingModel*: RatingModel
    feedBias*: Table[string, int]       # feed URL -> score bonus (FeedDef.weight)
    alwaysOnTop*: bool
    noAlwaysOnTop*: bool      ## the platform cannot keep a window on top (Wayland): the menu entry is left out
    # hooks of the platform window
    invalidate*: proc ()                      ## schedule a repaint
    setTipTimer*: proc (start: bool)          ## (re)start / cancel the tooltip delay timer
    stopSkeleton*: proc ()                    ## the first data arrived: stop the shimmer timer
    startFade*: proc ()                       ## a tab switch began a fade: (re)start the frame timer until `fadeAlpha` is 1
    startRowAnim*: proc ()                    ## new articles moved the rows: (re)start the frame timer until `rowAnimProgress` is 1
    openUrl*: proc (url: string)
    decodeImage*: proc (path: string, boxWidth, boxHeight: int32): DecodedImage
    # callbacks wired by newsboard.nim
    onRefresh*, onToggleTop*, onOpenFeeds*, onOpenSettings*, onGear*, onTray*, onQuit*, onGeom*, onTick*: proc ()
    onFetchDone*, onAiDone*, onEmbedDone*, onTopicsDone*, onFeedLink*, onDaemonRead*, onMergeStep*: proc ()
    onOpacity*: proc (percent: int)               # Ctrl + mouse wheel changed the window opacity: remember it
    onPageImage*: proc (link, imageUrl: string)   # an article page named a lead image: remember it
    onSignal*: proc (headline: Headline, kind: SignalKind)   # context-menu feedback on an article
    onArticleClick*: proc (headline: Headline)   # called before the article opens in the browser

var gBoard*: BoardState

proc nowTicks*(): int64 = getMonoTime().ticks div 1_000_000   # milliseconds, for the animations

proc smoothstep(progress: float32): float32 = progress * progress * (3 - 2 * progress)   # soft start and end

proc fadeAlpha*(state: BoardState, now: int64 = nowTicks()): float32 =
  ## Opacity of hero and rows after a tab switch: eases (smoothstep) from TabFadeStartAlpha to 1 within TabFadeMs.
  if state.fadeStart == 0 or now - state.fadeStart >= TabFadeMs: return 1
  let progress = max(0'f32, (now - state.fadeStart).float32 / TabFadeMs.float32)
  TabFadeStartAlpha + (1 - TabFadeStartAlpha) * smoothstep(progress)

proc rowAnimProgress*(state: BoardState, now: int64 = nowTicks()): float32 =
  ## 0 -> 1 (eased) while the rows slide after new articles arrived; 1 when idle.
  if state.rowAnimStart == 0 or now - state.rowAnimStart >= RowSlideMs: return 1
  smoothstep(max(0'f32, (now - state.rowAnimStart).float32 / RowSlideMs.float32))
