## reader's module-level state (SignalGrid style): constants, types, colours, the variables every part shares,
## and the small helpers on them (ages, colours, settings.json and feeds.json).
import std/[times, sets, math, strutils]
import store, queries, grid, feedsfile
import ../../../../reader2/Windows/src/reader2/settings
import ../../../../SignalGrid/Windows/src/gfx
import cmdline, prefs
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
  Mode* = enum mNormal, mSearch, mCmd
  SortCol* = enum scNone, scAge, scSource, scTitle
  Pane* = enum pSources, pStories, pRead
  RLine* = object                 # one line of the READ pane
    key*, text*: string           # key: a dim label in front ("" = plain line)
    color*: Color
    bold*: bool

let
  cBg* = col(0x0d0e11)
  cPanel* = col(0x101216)
  cBar* = col(0x0a0b0d)
  cRow* = col(0x14171c)
  cLine* = col(0x1f232b)
  cText* = col(0xc9d1d9)
  cBright* = col(0xf0f6fc)
  cDim* = col(0x6e7681)
  cDimmer* = col(0x3d434c)
  cAccent* = col(0x58a6ff)
  cStripe* = col(0x14171c)
  cHover* = col(0x1d2735)
  cSel* = col(0x254a78)
  cSelDim* = col(0x2a3441)
  cHot* = col(0xff7b3a)
  cGood* = col(0x3fb950)
  cBad* = col(0xf85149)
  cWarn* = col(0xd29922)
  cStar* = col(0xf2cc60)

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
  navCols* = 32                  # feed list width in characters (drag the border or Settings)
  readPct* = 55                  # READ pane, percent of the room right of the feed list
  fetchWorkers* = 16             # parallel fetch threads of the own fetcher (settings.json only)
  blindSearch* = "standard"      # :add, blind search depth (settings.json only)
  lastSource* = "all"            # SOURCES row to select at start, written at exit
  dragging* = 0                  # 1: dragging the border of the feed list, 2: the border of READ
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
  const stops = [(0'i64, 0xff5722'u32), (900'i64, 0xff9800'u32), (3600'i64, 0xffca28'u32),
                 (21600'i64, 0x9ccc65'u32), (86400'i64, 0x26a69a'u32), (259200'i64, 0x546e7a'u32)]
  if age >= stops[^1][0]: return col(stops[^1][1])
  for i in 1 ..< stops.len:
    if age < stops[i][0]:
      let t = float32(age - stops[i - 1][0]) / float32(stops[i][0] - stops[i - 1][0])
      return lerp(col(stops[i - 1][1]), col(stops[i][1]), t)
  col(stops[^1][1])

proc feedColor*(name: string): Color =
  ## A stable pastel colour per feed name (SignalGrid's hsl(hash, 0.55, 0.68)).
  var hash = 14695981039346656037'u64
  for c in name: hash = (hash xor c.uint64) * 1099511628211'u64
  let h = float32(hash mod 360)
  proc f(n: float32): float32 =
    let k = (n + h / 30) mod 12
    0.68 - 0.55 * min(0.68, 0.32) * max(-1'f32, min(min(k - 3, 9 - k), 1'f32))
  Color(r: f(0), g: f(8), b: f(4), a: 1)

proc wantsPage*(feedText: string): bool = pageText and feedText.len < FeedFullChars

const SortNames: array[SortCol, string] = ["", "age", "source", "title"]   # settings.json "sort"

proc savePrefs*() =
  try: prefsSeen = writePrefs(prefsPath, Prefs(font: fontName, fontPt: fontPt, pageText: pageText, wrapHeadlines: wrapHeadlines, feedBars: feedBars, navCols: navCols, readPct: readPct, fetchWorkers: fetchWorkers, blindSearch: blindSearch,
                                           sort: (if sortRev: "-" else: "") & SortNames[sortCol], lastSource: lastSource, daemon: daemon))
  except CatchableError as e: msg = "settings not saved: " & e.msg

proc loadPrefs*() =
  let (p, text) = readPrefs(prefsPath, workDir)
  prefsSeen = text
  fontName = p.font
  fontPt = p.fontPt
  pageText = p.pageText
  wrapHeadlines = p.wrapHeadlines
  feedBars = p.feedBars
  navCols = p.navCols
  readPct = p.readPct
  fetchWorkers = p.fetchWorkers
  blindSearch = p.blindSearch
  lastSource = p.lastSource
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

proc applyFont*() = gfxFont(fontName, float32(fontPt) * dpiScale)
