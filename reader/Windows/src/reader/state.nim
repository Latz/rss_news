## reader's module-level state (SignalGrid style): constants, types, colours, the variables every part shares,
## and the small helpers on them (ages, colours, settings.json and feeds.json).
import std/[times, sets, math, strutils, sequtils, tables]
import store, queries, grid, feedsfile
import ../../../../reader2/Windows/src/reader2/settings
import ../../../../SignalGrid/Windows/src/gfx
import cmdline, prefs, theme, win
from feedseeker import FoundFeed

const
  AppId* = "reader"                # feeddaemon app id
  ClockTimer* = 1
  RefreshTimer* = 2
  FileTimer* = 3                  # settles a burst of file events before settings.json / feeds.json are read
  SeekTimer* = 4                  # turns the spinner while :add looks for feeds
  FileSettleMs* = 300
  AutoRefreshSec* = 15 * 60
  ReloadEverySec* = 3.0
  Prefetch* = 2                   # stories after the selected one whose page is loaded ahead
  ReadingPriority* = -10          # text loader: the selected story first, then the ones after it
  FeedFullChars* = 1200           # a feed text this long is the article itself; shorter ones are teasers
  MaxReadBytes* = 60_000
  DwellSecs* = 5.0                # a headline selected this long counts as read with attention (feed ranking)
  KeyCols* = 6                    # READ: width of the BY / TIME / ... labels

type
  NavKind* = enum nkAll, nkStar, nkFolder, nkFeed
  NavRow* = object
    kind*: NavKind
    id*, folderId*: int64
    depth*: int
    label*, url*: string
    unread*: int
    failed*: bool
    folded*: bool                 # nkFolder: its contents are hidden (`z`)
  Mode* = enum mNormal, mSearch, mCmd
  SortCol* = enum scNone, scAge, scSource, scTitle
  Pane* = enum pSources, pStories, pRead
  RLine* = object                 # one line of the READ pane
    key*, text*: string           # key: a dim label in front ("" = plain line)
    color*: Color
    bold*: bool

var                              # set by applyTheme
  pal*: Palette
  cBg*, cPanel*, cBar*, cRow*, cLine*, cText*, cBright*, cDim*, cDimmer*, cAccent*, cStripe*, cHover*, cSel*, cSelDim*: Color
  cHot*, cGood*, cBad*, cWarn*, cStar*: Color

proc applyTheme*(name: string): bool =
  ## Sets the colours of theme `name`; false (nothing changed) for an unknown name.
  let (ok, p) = palette(name)
  if not ok: return false
  pal = p
  cBg = col(p.bg); cPanel = col(p.panel); cBar = col(p.bar); cRow = col(p.row); cLine = col(p.line)
  cText = col(p.text); cBright = col(p.bright); cDim = col(p.dim); cDimmer = col(p.dimmer); cAccent = col(p.accent)
  cStripe = col(p.stripe); cHover = col(p.hover); cSel = col(p.sel); cSelDim = col(p.selDim)
  cHot = col(p.hot); cGood = col(p.good); cBad = col(p.bad); cWarn = col(p.warn); cStar = col(p.star)
  true

discard applyTheme(Themes[0])

var
  db*: PDb
  workDir*, stateFile*: string
  prefsPath*, feedsPath*: string  # settings.json and feeds.json in workDir
  prefsSeen*, feedsSeen* = ""        # their text as last written or read here: a file event with this text is our own
  feedList*: seq[FeedInfo]
  folderList*: seq[FolderInfo]
  nav*: seq[NavRow]
  navSel*, navTop*, selPos*, topPos* = 0
  view*: seq[StoryRow]
  viewKey* = ""                   # source, search and filter `view` was built for (rebuildView keeps read rows while it stays)
  starred* = 0
  collapsed*: HashSet[int64]      # folder ids closed in SOURCES (`z`, `Z`), kept in settings.json
  focus* = pStories
  mode* = mNormal
  query*, cmdBuf*, msg* = ""
  showHelp* = false
  unreadOnly* = true             # `u`: hide read headlines
  hideEmpty* = true              # `e`: hide feeds without unread headlines and folders without unread feeds
  showRead* = true
  sortCol* = scNone
  sortRev* = false
  pending*: Pending
  heatMap*: Heat
  gspark*: array[grid.Hours, int]
  lastMinute* = -1'i64
  # READ pane
  readFor* = 0'i64                # story shown, 0 = none
  readRow*: StoryRow
  body*: StoryBody
  full* = ""                       # page text from the text loader / cache
  fullLinks*: seq[string]          # the address of each link mark in `full` ("" = none)
  loading* = false
  readWrapped*: seq[RLine]
  readKey* = ""                    # what readWrapped were built for
  readTop* = 0
  requested*: HashSet[int64]      # story ids queued for the text loader
  picked* = false                 # the user moved to a story: shown in READ, it counts as read (not the automatic first one)
  # fetching
  refreshing* = false
  seekSite* = ""                  # the site :add is looking for feeds on (status line)
  refreshInfo* = ""                # progress of the own fetching, in the top strip (the status line stays for messages)
  lastRefresh* = 0.0
  reloadPending* = false          # new stories arrived while fetching, the lists are reloaded at most every ReloadEverySec
  lastReload* = 0.0
  daemon*: DaemonSettings
  daemonRowid* = 0'i64
  feedStatus* = ""
  # look
  pageText* = true
  wrapHeadlines* = false         # a headline continues on a second line (list rows are two lines high)
  feedBars* = false              # 24-hour bars next to each feed in SOURCES
  rankFeeds* = false             # feeds used often move up in their folder (settings.json / Settings)
  rankSnap*: Table[int64, float]  # feed rank as of start / last switch: the order stays put while clicking around
  selMouse* = false              # the selected headline was picked with the mouse (a click counts, not the reading time)
  selSince* = 0.0                # epoch time the selected headline was selected (reading time)
  navCols* = 32                  # feed list width in characters (drag the border or Settings)
  readPct* = 55                  # READ pane, percent of the room right of the feed list
  fetchWorkers* = 16             # parallel fetch threads of the own fetcher (settings.json only)
  blindSearch* = "standard"      # :add, blind search depth (settings.json only)
  themeName* = Themes[0]         # colour theme (:theme, Settings, settings.json)
  lastSource* = "all"            # SOURCES row to select at start, written at exit
  dragging* = 0                  # 1: dragging the border of the feed list, 2: the border of READ, 3: the STORIES scrollbar
  fontName* = DefaultFont
  fontPt* = DefaultPt
  dpiScale* = 1'f32
  # layout of the last frame (mouse)
  lyW*, lyNavW*, lyCenX*, lyCenW*, lyReadX*, lyY0*, lyListY*: float32
  lyListRows*, lyNavRows*, lyReadRows* = 0
  lyListH*: float32               # height of the story rows area
  listFree*, navFree*: bool       # scrolled with the wheel: the list stays where it is until the selection moves
  lyTitleRoom* = 0                # headline width in characters (decides one or two lines when wrapping)
  hoverRow* = -1
  deleting*: NavRow               # :del waits for `y`: the feed or folder to delete (kind nkAll = nothing asked)
  picker*: seq[FoundFeed]         # :add found several feeds on a site: the choice (empty = closed)
  pickerSel* = 0
  pickerSite* = ""
  seekFolder* = ""                # :add's folder name, applied once the search is done
  seekInto* = 0'i64               # the folder selected when :add was typed

# ---------------------------------------------------------------- helpers
proc nowUnix*(): int64 = getTime().toUnix

proc ageStr*(seconds: int64): string =
  if seconds < 60: "now"
  elif seconds < 3600: $(seconds div 60) & "m"
  elif seconds < 86400: $(seconds div 3600) & "h"
  elif seconds < 86400 * 14: $(seconds div 86400) & "d"
  elif seconds div 86400 div 7 <= 52: $(seconds div 86400 div 7) & "w"
  else:
    let halves = seconds * 2 div (86400 * 365) # years in steps of 0.5
    $(halves div 2) & (if halves mod 2 == 1: ".5y" else: "y")

proc ageHeat*(age: int64): Color =
  const at = [0'i64, 900, 3600, 21600, 86400, 259200]
  let stops = [(at[0], pal.heat[0]), (at[1], pal.heat[1]), (at[2], pal.heat[2]), (at[3], pal.heat[3]), (at[4], pal.heat[4]), (at[5], pal.heat[5])]
  if age >= stops[^1][0]: return col(stops[^1][1])
  for i in 1 ..< stops.len:
    if age < stops[i][0]:
      let t = float32(age - stops[i - 1][0]) / float32(stops[i][0] - stops[i - 1][0])
      return lerp(col(stops[i - 1][1]), col(stops[i][1]), t)
  col(stops[^1][1])

proc feedColor*(name: string): Color =
  ## A stable colour per feed name (SignalGrid's hsl(hash, 0.55, 0.68); lightness 0.40 on a light theme).
  var hash = 14695981039346656037'u64
  for c in name: hash = (hash xor c.uint64) * 1099511628211'u64
  let h = float32(hash mod 360)
  let l = if pal.dark: 0.68'f32 else: 0.40'f32
  proc f(n: float32): float32 =
    let k = (n + h / 30) mod 12
    l - 0.55 * min(l, 1 - l) * max(-1'f32, min(min(k - 3, 9 - k), 1'f32))
  Color(r: f(0), g: f(8), b: f(4), a: 1)

proc wantsPage*(feedText: string): bool = pageText and (feedText.len < FeedFullChars or '\n' notin feedText)   # a long feed text without paragraphs: the page has them

const SortNames: array[SortCol, string] = ["", "age", "source", "title"]   # settings.json "sort"

proc savePrefs*() =
  try: prefsSeen = writePrefs(prefsPath, Prefs(font: fontName, fontPt: fontPt, pageText: pageText, wrapHeadlines: wrapHeadlines, feedBars: feedBars, rankFeeds: rankFeeds, navCols: navCols, readPct: readPct, fetchWorkers: fetchWorkers, blindSearch: blindSearch, theme: themeName,
                                           sort: (if sortRev: "-" else: "") & SortNames[sortCol], lastSource: lastSource, collapsed: toSeq(collapsed), daemon: daemon))
  except CatchableError as e: msg = "settings not saved: " & e.msg

proc loadPrefs*() =
  let (p, text) = readPrefs(prefsPath, workDir)
  prefsSeen = text
  fontName = p.font
  fontPt = p.fontPt
  pageText = p.pageText
  wrapHeadlines = p.wrapHeadlines
  feedBars = p.feedBars
  rankFeeds = p.rankFeeds
  navCols = p.navCols
  readPct = p.readPct
  fetchWorkers = p.fetchWorkers
  blindSearch = p.blindSearch
  themeName = p.theme
  discard applyTheme(themeName)
  lastSource = p.lastSource
  collapsed = toHashSet(p.collapsed)
  sortRev = p.sort.startsWith("-")
  sortCol = scNone
  for c in SortCol:
    if SortNames[c] == p.sort.strip(chars = {'-'}, trailing = false): sortCol = c
  if sortCol == scNone: sortRev = false
  daemon = p.daemon

proc writeFeedsFile*() =
  ## The subscriptions after a change made here. The watcher sees the write and finds the text it knows.
  try:
    let text = db.feedsToJson()
    if text != feedsSeen:
      writeFileAtomic(feedsPath, text)
      feedsSeen = text
  except CatchableError as e: msg = "feeds.json not saved: " & e.msg

proc setTheme*(name: string): bool {.discardable.} =
  ## Switches to theme `name` at runtime (colours, title bar, repaint); false for an unknown name.
  if not applyTheme(name): return false
  themeName = name
  readKey = ""                       # the READ lines carry their colours
  titleBar(pal.dark, pal.bg)
  invalidate()
  true

proc applyFont*() = gfxFont(fontName, float32(fontPt) * dpiScale)
