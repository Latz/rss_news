## FeedMatrix's module-level state (SignalGrid style): constants, types, colours, the variables every part shares,
## and the small helpers on them (ages, colours, settings.json and feeds.json).
import std/[times, sets, math, strutils, sequtils, tables]
import store/store, queries/queries, grid, feedsfile/feedsfile
import reader2/settings
import gfx
import cmdline, prefs, theme, win, language
import gettext_i18n
from feedseeker import FoundFeed

useDomain "feedmatrix"

static:   # theme.nim stays free of reader2 (SignalGrid imports it)
  for themeIndex, (name, _) in Palettes: doAssert name == Themes[themeIndex], "theme names differ from reader2's Themes: " & name

const
  AppId* = "feedmatrix"                # feeddaemon app id
  ClockTimer* = 1
  RefreshTimer* = 2
  FileTimer* = 3                  # settles a burst of file events before settings.json / feeds.json are read
  SeekTimer* = 4                  # turns the spinner while :add looks for feeds
  SearchTimer* = 5                # the live search runs when typing pauses
  IconTimer* = 6                  # the next colour frame of the program icon while fetching
  DaemonTimer* = 8                # asks the daemon for its feed info every 2 s while it is fetching (header counter)
  MessageTimer* = 7               # a status line message has been shown MessageSecs: the line is free again
  MessageSecs* = 5.0
  SearchDelayMs* = 150
  ErrorsFoldId* = -1'i64          # `collapsed` entry of the ⚠ ERRORS group (folder ids are > 0)
  FeaturedFoldId* = -2'i64        # `collapsed` entry of the ★ FEATURED group
  FeaturedMinRank* = 0.5         # rankFeeds: a feed needs this much use (rank) to be considered for ★ FEATURED
  FeaturedCounts* = 0 .. 50       # range of :settings featured N (0: no ★ FEATURED group)
  FeaturedCount* = 10            # ... and the best of them by rank per story of the last 30 days are listed
  FileSettleMs* = 300
  AutoRefreshSec* = 15 * 60
  ReloadEverySec* = 3.0
  Prefetch* = 2                   # stories after the selected one whose page is loaded ahead
  ReadingPriority* = -10          # text loader: the selected story first, then the ones after it
  FeedFullChars* = 1200           # a feed text this long is the article itself; shorter ones are teasers
  MaxReadBytes* = 60_000
  DwellSecs* = 5.0                # a headline selected this long counts as read with attention (feed ranking)
  KeyCols* = 6                    # READ: width of the BY / TIME / ... labels
  AddKey* = '\1'                  # buttons without a normal-mode key: :add, :del, Ctrl-z, F11, F5
  DelKey* = '\2'
  UndoKey* = '\3'
  ModeKey* = '\4'
  RefreshKey* = '\5'

type
  NavKind* = enum nkAll, nkStar, nkLater, nkFeatured, nkErrors, nkFolder, nkFeed
  NavRow* = object
    kind*: NavKind
    id*, folderId*: int64
    depth*: int
    label*, url*: string
    unread*: int
    failed*: bool
    inErrors*: bool               # nkFeed: listed under ⚠ ERRORS (the feed also stays in its folder)
    inFeatured*: bool             # nkFeed: listed under ★ FEATURED (the feed also stays in its folder)
    ranked*: bool                 # nkFeed: rankFeeds moved it up (its name in another colour)
    folded*: bool                 # nkFolder: its contents are hidden (`z`)
  Mode* = enum mNormal, mSearch, mCmd
  SortCol* = enum scNone, scAge, scSource, scTitle
  Pane* = enum pSources, pStories, pRead
  Button* = object                # a button of mouse mode as last drawn (hit test)
    x*, y*, w*, h*: float32
    key*: char                    # the normal-mode key it presses, or one of the *Key constants below
    label*: string                # what it does (status line while the mouse is on it)
  RLine* = object                 # one line of the READ pane
    key*, text*: string           # key: a dim label in front ("" = plain line)
    color*: Color
    bold*: bool
    isTitle*: bool                # a line of the story title: clicking it opens the story in the browser
    picture*: string              # a picture starts on this line (its address); blank lines below keep its room
    pictureW*, pictureH*: float32 # its size in the pane
    joins*: bool                  # wrapped on from the line above (copied with a space, not a line break)

var                              # set by applyTheme
  activePalette*: Palette
  colorBackground*, colorPanel*, colorBar*, colorRow*, colorLine*, colorText*, colorBright*, colorDim*, colorDimmer*, colorAccent*, colorStripe*, colorHover*, colorSelected*, colorSelectedDim*: Color
  colorHot*, colorGood*, colorBad*, colorWarn*, colorStar*: Color

proc applyTheme*(name: string): bool =
  ## Sets the colours of theme `name`; false (nothing changed) for an unknown name. "auto" follows the desktop
  ## (light / dark and accent colour: win.systemTheme).
  let (ok, themePalette) = palette(if name == AutoTheme: systemTheme() else: name)
  if not ok: return false
  activePalette = themePalette
  colorBackground = col(themePalette.bg); colorPanel = col(themePalette.panel); colorBar = col(themePalette.bar); colorRow = col(themePalette.row); colorLine = col(themePalette.line)
  colorText = col(themePalette.text); colorBright = col(themePalette.bright); colorDim = col(themePalette.dim); colorDimmer = col(themePalette.dimmer); colorAccent = col(themePalette.accent)
  colorStripe = col(themePalette.stripe); colorHover = col(themePalette.hover); colorSelected = col(themePalette.sel); colorSelectedDim = col(themePalette.selDim)
  colorHot = col(themePalette.hot); colorGood = col(themePalette.good); colorBad = col(themePalette.bad); colorWarn = col(themePalette.warn); colorStar = col(themePalette.star)
  true

discard applyTheme(Themes[0])

var
  database*: PDb
  workDir*, stateFile*: string
  prefsPath*, feedsPath*: string  # settings.json and feeds.json in workDir
  prefsSeen*, feedsSeen* = ""        # their text as last written or read here: a file event with this text is our own
  feedsFileWins* = false             # feeds.json was edited while FeedMatrix was closed: the daemon gets its list, not the other way
  feedList*: seq[FeedInfo]
  feedTitles*: seq[string]       ## the titles of feedList, for the suggestions of the command line (no copy per frame)
  folderList*: seq[FolderInfo]
  folderNames*: seq[string]      ## the names of folderList, for the :add suggestion
  nav*: seq[NavRow]
  selectedNavIndex*, firstVisibleNavIndex*, selectedStoryIndex*, firstVisibleStoryIndex* = 0
  view*: seq[StoryRow]
  viewKey* = ""                   # source, search and filter `view` was built for (rebuildView keeps read rows while it stays)
  starred*, later* = 0
  collapsed*: HashSet[int64]      # folder ids closed in SOURCES (`z`, `Z`), kept in settings.json
  muted*: seq[string]             # :mute words (kept in settings.json): their headlines are hidden and marked read
  pickerMenu*: seq[proc ()]       # the picker is a feed's right-click menu: what each entry does (empty = no menu)
  pickerMenuX*, pickerMenuY*: float32   # where the right click was: the menu opens beside it
  pickerGo* = false               # the picker lists feeds to go to (:stale), not feeds to add
  focus* = pStories
  mode* = mNormal
  query*, commandText*, statusMessage* = ""
  showHelp* = false
  helpAbout* = false             # the help box shows :about instead of the keys
  unreadOnly* = true             # `u`: hide read headlines
  hideEmpty* = true              # `e`: hide feeds without unread headlines and folders without unread feeds
  showRead* = true
  sortCol* = scNone
  sortRev* = false
  pending*: Pending
  heatMap*: Heat
  storiesPerHour*: array[grid.Hours, int]
  lastMinute* = -1'i64
  # READ pane
  readFor* = 0'i64                # story shown, 0 = none
  readRow*: StoryRow
  body*: StoryBody
  leadPicture* = ""                # the feed's own picture of the story shown ("" = none)
  full* = ""                       # page text from the text loader / cache
  loadedPageLinks*: seq[string]          # the address of each link mark in `full` ("" = none)
  shownLinks*: seq[string]               # the address of each link shown in READ, [n] = shownLinks[n-1] ("" = none)
  loading* = false
  readWrapped*: seq[RLine]
  readKey* = ""                    # what readWrapped were built for
  readFirstVisibleLine* = 0
  markFrom*, markTo*: tuple[row, col: int]   # text marked with the mouse in READ: from gap to gap (row of readWrapped), either order
  lineMark* = false                # `V`: marking whole lines with the keyboard, from markAnchor to markCursor (rows of readWrapped)
  markAnchor*, markCursor* = 0
  storyMarkId* = 0'i64             # `V` in STORIES: the story the marked range starts at (to the selected one), 0 = no range
  cmdHistory*, searchHistory*: seq[string]   # entered `:` lines and searches, this session
  historyAt* = -1                  # the history entry shown in the line, -1 = not browsing
  historyDraft* = ""               # what was typed before browsing
  jumps*: Jumps                    # Ctrl-o / Ctrl-i
  requested*: HashSet[int64]      # story ids queued for the text loader
  picked* = false                 # the user moved to a story: shown in READ, it counts as read (not the automatic first one)
  # fetching
  refreshing* = false
  iconTurnUntil* = 0.0            # epochTime: the icon's colours turn until then (new stories from the daemon), or while refreshing
  seekSite* = ""                  # the site :add is looking for feeds on (status line)
  refreshInfo* = ""                # progress of the own fetching, in the top strip (the status line stays for messages)
  lastRefresh* = 0.0
  reloadPending* = false          # new stories arrived while fetching, the lists are reloaded at most every ReloadEverySec
  lastReload* = 0.0
  daemon*: DaemonSettings
  daemonRowid* = 0'i64
  feedStatus* = ""
  daemonMark* = ""                # feeds with a later last_fetch were fetched since the last look (daemon time "2026-11-21T17:09:58Z", UTC); starts at the program's start
  daemonFetched* = 0              # feeds the daemon fetched in the current burst
  daemonNew* = 0                  # stories it handed over in the current burst
  daemonShownUntil* = 0.0         # epochTime: the header counter shows until then; it grows while the daemon works
  # look
  defaultView* = rvAuto          # READ's view of the feeds without their own (Settings, :view default, settings.json)
  wrapHeadlines* = false         # a headline continues on a second line (list rows are two lines high)
  languageName* = AutoLanguage    # :settings language (settings.json "language"); changed with model.setLanguage
  density* = 1                   # row spacing in every pane: index into Densities (:layout, Settings, settings.json "layout")
  feedBars* = false              # 24-hour bars next to each feed in SOURCES
  rankFeeds* = false             # feeds used often move up in their folder (settings.json / Settings)
  showErrors* = true             # the ⚠ ERRORS group is listed (:settings errors on|off, settings.json)
  featuredCount* = FeaturedCount # feeds listed under ★ FEATURED (:settings featured N, settings.json)
  markAboveRead* = false         # a click on a headline marks the headlines above it read (settings.json / Settings)
  rankSnap*: Table[int64, float]  # feed rank as of start / last switch: the order stays put while clicking around
  featuredSnap*: Table[int64, float]  # ★ FEATURED members of that snapshot: feed -> rank / stories of the last 30 days
  selMouse* = false              # the selected headline was picked with the mouse (a click counts, not the reading time)
  selSince* = 0.0                # epoch time the selected headline was selected (reading time)
  navCols* = 32                  # feed list width in characters (drag the border or Settings)
  readPct* = 55                  # READ pane, percent of the room right of the feed list
  fetchWorkers* = 16             # parallel fetch threads of the own fetcher (settings.json only)
  blindSearch* = "standard"      # :add, blind search depth (settings.json only)
  themeName* = Themes[0]         # colour theme (:theme, Settings, settings.json)
  lastSource* = "all"            # SOURCES row to select at start, written at exit
  shownSource* = ""              # sourceKey of the source listed now
  dragging* = 0                  # 1: dragging the border of the feed list, 2: the border of READ, 3: the STORIES scrollbar, 6: marking text in READ
  fontName* = DefaultFont
  fontPt* = DefaultPt
  dpiScale* = 1'f32
  # layout of the last frame (mouse)
  layoutWidth*, layoutNavWidth*, layoutStoriesX*, layoutStoriesWidth*, layoutReadX*, layoutTopY*, layoutListY*: float32
  layoutListRows*, layoutNavRows*, layoutReadRows* = 0
  layoutListHeight*: float32               # height of the story rows area
  layoutBottomY*: float32                  # where the panes end (bottom button bar / status line; 0 = not drawn yet)
  listFree*, navFree*: bool       # scrolled with the wheel: the list stays where it is until the selection moves
  layoutTitleChars* = 0                # headline width in characters (decides one or two lines when wrapping)
  hoverRow* = -1
  hoverLink* = 0                 # the READ link under the mouse (its address shows in the status line), 0 = none
  hoverText* = ""                # what the status line says about the button, feed, cut headline or picture under the mouse
  hoverAt* = 0.0                 # epochTime the mouse came onto it: the newer of hover and message is shown
  statusSeen* = ""               # statusMessage as the status line last saw it ...
  statusAt* = 0.0                # ... and since when (it shows MessageSecs, then the line is free again)
  mouseMode* = false             # button bars above and below the panes (F11, :mouse, settings.json)
  imagesAll* = false             # every feed shows pictures; the setting per feed stays for when this goes off
  buttons*: seq[Button]           # the buttons of the last frame
  hoverButton* = -1
  deleting*: NavRow               # :del waits for `y`: the feed or folder to delete (kind nkAll = nothing asked)
  picker*: seq[FoundFeed]         # :add found several feeds on a site: the choice (empty = closed)
  pickerSel* = 0
  pickerX*, pickerY*, pickerWidth*: float32   # the picker's first row and width as last drawn (for clicks)
  pickerTop*, pickerRows* = 0                 # the first shown entry and how many are shown
  pickerSite* = ""
  pickerFill* = ""                # Tab found several names: the command line before the name ("" = the :add picker)
  seekFolder* = ""                # :add's folder name, applied once the search is done
  seekInto* = 0'i64               # the folder selected when :add was typed

# ---------------------------------------------------------------- helpers
proc nowUnix*(): int64 = getTime().toUnix

proc ageStr*(seconds: int64): string =
  if seconds < 60: tr("now")   # translators: age of a headline in a narrow column, at most 4 characters
  elif seconds < 3600: $(seconds div 60) & "m"
  elif seconds < 86400: $(seconds div 3600) & "h"
  elif seconds < 86400 * 14: $(seconds div 86400) & "d"
  elif seconds div 86400 div 7 <= 52: $(seconds div 86400 div 7) & "w"
  else:
    let halves = seconds * 2 div (86400 * 365) # years in steps of 0.5
    $(halves div 2) & (if halves mod 2 == 1: ".5y" else: "y")

proc ageHeat*(age: int64): Color =
  const stopAges = [0'i64, 900, 3600, 21600, 86400, 259200]
  let colorStops = [(stopAges[0], activePalette.heat[0]), (stopAges[1], activePalette.heat[1]), (stopAges[2], activePalette.heat[2]), (stopAges[3], activePalette.heat[3]), (stopAges[4], activePalette.heat[4]), (stopAges[5], activePalette.heat[5])]
  if age >= colorStops[^1][0]: return col(colorStops[^1][1])
  for stopIndex in 1 ..< colorStops.len:
    if age < colorStops[stopIndex][0]:
      let blend = float32(age - colorStops[stopIndex - 1][0]) / float32(colorStops[stopIndex][0] - colorStops[stopIndex - 1][0])
      return lerp(col(colorStops[stopIndex - 1][1]), col(colorStops[stopIndex][1]), blend)
  col(colorStops[^1][1])

proc feedColor*(name: string): Color =
  ## A stable colour per feed name (SignalGrid's hsl(hash, 0.55, 0.68); lightness 0.40 on a light theme).
  var hash = 14695981039346656037'u64
  for character in name: hash = (hash xor character.uint64) * 1099511628211'u64
  let hue = float32(hash mod 360)
  let lightness = if activePalette.dark: 0.68'f32 else: 0.40'f32
  proc channel(offset: float32): float32 =
    let hueStep = (offset + hue / 30) mod 12
    lightness - 0.55 * min(lightness, 1 - lightness) * max(-1'f32, min(min(hueStep - 3, 9 - hueStep), 1'f32))
  Color(r: channel(0), g: channel(8), b: channel(4), a: 1)

proc viewOf*(feedId: int64): ReadView =
  ## The view READ uses for the feed's stories: its own, else the default.
  result = defaultView
  for feed in feedList:
    if feed.id == feedId and feed.view != rvDefault: return feed.view

proc wantsPage*(feedText: string, view: ReadView): bool =
  ## The article page is loaded for the story. Auto decides here (later perhaps a model).
  case view
  of rvFeed: false
  of rvText, rvStory: true
  of rvAuto, rvDefault: feedText.len < FeedFullChars or '\n' notin feedText   # a long feed text without paragraphs: the page has them

const SortNames: array[SortCol, string] = ["", "age", "source", "title"]   # settings.json "sort"

proc savePrefs*() =
  try: prefsSeen = writePrefs(prefsPath, Prefs(language: languageName, font: fontName, fontPt: fontPt, readView: $defaultView, wrapHeadlines: wrapHeadlines, density: density, feedBars: feedBars, rankFeeds: rankFeeds, featuredCount: featuredCount, showErrors: showErrors, markAboveRead: markAboveRead, mouseMode: mouseMode, imagesAll: imagesAll, navCols: navCols, readPct: readPct, fetchWorkers: fetchWorkers, blindSearch: blindSearch, theme: themeName,
                                           sort: (if sortRev: "-" else: "") & SortNames[sortCol], lastSource: lastSource, collapsed: toSeq(collapsed), muted: muted, daemon: daemon))
  except CatchableError as e: statusMessage = tr("settings not saved: $1", [e.msg])

proc loadPrefs*() =
  let (loaded, text) = readPrefs(prefsPath)
  prefsSeen = text
  languageName = loaded.language
  applyLanguage(languageName)
  fontName = loaded.font
  fontPt = loaded.fontPt
  defaultView = parseEnum[ReadView](loaded.readView, rvAuto)
  wrapHeadlines = loaded.wrapHeadlines
  density = loaded.density
  feedBars = loaded.feedBars
  rankFeeds = loaded.rankFeeds
  featuredCount = loaded.featuredCount
  showErrors = loaded.showErrors
  markAboveRead = loaded.markAboveRead
  mouseMode = loaded.mouseMode
  imagesAll = loaded.imagesAll
  navCols = loaded.navCols
  readPct = loaded.readPct
  fetchWorkers = loaded.fetchWorkers
  blindSearch = loaded.blindSearch
  themeName = loaded.theme
  discard applyTheme(themeName)
  lastSource = loaded.lastSource
  collapsed = toHashSet(loaded.collapsed)
  muted = loaded.muted
  sortRev = loaded.sort.startsWith("-")
  sortCol = scNone
  for column in SortCol:
    if SortNames[column] == loaded.sort.strip(chars = {'-'}, trailing = false): sortCol = column
  if sortCol == scNone: sortRev = false
  daemon = loaded.daemon

proc writeFeedsFile*() =
  ## The subscriptions after a change made here. The watcher sees the write and finds the text it knows.
  try:
    let text = database.feedsToJson()
    if text != feedsSeen:
      writeFileAtomic(feedsPath, text)
      feedsSeen = text
  except CatchableError as e: statusMessage = tr("feeds.json not saved: $1", [e.msg])

proc setTheme*(name: string): bool {.discardable.} =
  ## Switches to theme `name` at runtime (colours, title bar, repaint); false for an unknown name.
  if not applyTheme(name): return false
  themeName = name
  readKey = ""                       # the READ lines carry their colours
  titleBar(activePalette.dark, activePalette.bg)
  invalidate()
  true

proc readMargin*(): float32 =
  ## Where the READ text starts right of the pane's border: one character, two in the light layout (more white space).
  if density == 0: cw * 2 else: cw

proc applyFont*() =
  let px = float32(fontPt) * dpiScale
  gfxFont(fontName, px)
  # every pane counts in rh; light: normal + 15 %; normal = the font's line + 3 px; dense: no padding and no line gap of the font; insane: even below the line
  let target = case density
               of 0: ceil(rh * 1.15)
               of 2: ceil(px * 1.05) + 1
               of 3: ceil(px * 0.95)
               else: rh
  if target != rh and (density == 0 or target < rh):
    tOff += (target - rh) / 2
    rh = target
