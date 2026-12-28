## State of the main window: sizes and limits, the `Reader` all panes draw from, and small helpers.
import std/[times, unicode, sets, tables]
import winim/lean
from winsys import openInShell
import glassui/[glassdialog, imguilite]
import store/store, queries/queries, grid
import settings
from feedbackend import nil

const
  Width* = 1400'i32         # default window size; the user resizes it
  Height* = 860'i32
  MinWidth* = 900'i32
  MinHeight* = 500'i32
  ClockTimer* = 2
  RefreshTimer* = 3
  WaitTimer* = 4            # repaints while the reading pane waits for the text and pictures
  WaitSec* = 2.0            # how long the text of a selected story is held back for its full text and pictures
  StripY* = 50'f32
  ColumnsY* = 78'f32
  SourcesW* = 240'f32       # default widths; the user drags the column borders
  StoriesW* = 560'f32
  MinColumn* = 140'f32
  Gap* = 6'f32
  Row* = 22'f32             # one line per story / feed
  AutoRefreshSec* = 15 * 60
  MaxReadBytes* = 60_000
  Prefetch* = 2             # stories after the selected one whose text is loaded ahead
  KeptTextureBytes* = 256_000_000   # decoded reading-size pictures kept before those of other stories are freed
  UploadsPerFrame* = 6      # decoded pictures turned into textures per frame; the rest follow in the next frames
  KeptThumbs* = 120
  ReadingPriority* = -10    # image queue: the selected story's pictures first, then the stories after it, then thumbnails
  FeedFullChars* = 1200     # a feed text this long is the article itself; shorter ones are teasers (page text wanted)
  CardH* = 104'f32          # magazine: one card per story
  ThumbW* = 132'f32
  ThumbH* = 88'f32
  HeatRgb* = 0xFF8C42          # SignalGrid's heat orange
  TrayGlyph* = "\xEE\xA4\xA1"       # segmdl2 U+E921 ChromeMinimize: close to tray
  MaximizeGlyph* = "\xEE\xA4\xA2"   # U+E922 ChromeMaximize
  RestoreGlyph* = "\xEE\xA4\xA3"    # U+E923 ChromeRestore
  KeyHelp* = "j/k story  J/K feed  space/b page  o open  m read  s star  u unread  r refresh  / search  g grid  , settings  Esc quit"

var k* = 1'f32   # text scale of the column being drawn: its size / 17 (tab Darstellung); distances grow with it

proc px*(v: float32): float32 = v * k
proc rowH*(): float32 = Row * k

type
  TreeRow* = object
    isFolder*: bool
    id*: int64
    folderId*: int64             # where the context menu adds: the folder itself, or the feed's folder
    depth*: int
    label*: string
    unread*: int
    failed*: bool
  TextState* = enum tsNone, tsLoading, tsDone
  Reader* = ref object
    db*: PDb
    stateFile*: string
    dialog*: GlassDialog
    feeds*: seq[FeedInfo]
    tree*: seq[TreeRow]
    feedId*, folderId*: int64     # both 0 = all feeds
    cellHour*: int64             # > 0: STORIES shows the grid cell (feedId, this unix hour)
    shown*: seq[StoryRow]
    unreadOnly*: bool
    sel*: int                    # index into shown, -1 = none
    body*: StoryBody
    full*: string
    textState*: TextState
    requested*: HashSet[int64]   # story ids queued for the text loader
    collapsed*: HashSet[int64]   # folders closed by a double click (kept in layout.txt)
    look*: LookSettings          # tab Darstellung: pictures, layout, reading font / size / line spacing
    reading*: bool               # layout Titelliste: the selected story is open in place of the list
    images*: seq[string]         # picture addresses of the selected story
    textures*: Table[string, Texture]
    noImage*: HashSet[string]    # failed or too small: not loaded again
    imageRequested*: HashSet[string]
    fullWanted*: HashSet[string]   # pictures asked for at reading size (not only as a thumbnail)
    thumbs*: Table[string, Texture]
    thumbWanted*: HashSet[string]
    thumbsDrawn*: HashSet[string]  # thumbnails on screen in the last frame (kept when thumbs are freed)
    cardPictures*: Table[int64, string]   # magazine: story id -> its thumbnail ("" = none)
    cardUnknown*: HashSet[int64]          # ... no feed picture, page not loaded yet (asked again when that changes)
    headRequested*: HashSet[int64]        # magazine cards whose page start (share image) was asked for
    timingSince*: float                   # READER2_TIMING: epochTime of the first magazine frame after a (re)load,
                                         # -1 = list reloaded (clock starts with the next frame), 0 = measured
    feedPicture*: string                  # the selected story's own feed picture: lead image when the article has none
    teasers*: Table[int64, string]
    selectedAt*: float           # epochTime of the selection (the reading pane waits up to WaitSec)
    search*: string              # fixed-capacity edit buffer
    focusSearch*, scrollSel*, toTop*: bool
    pageScroll*: float32
    gridView*: bool
    heat*: Heat
    status*: string
    refreshing*: bool
    lastRefresh*: float
    daemonInfo*: seq[feedbackend.FeedInfo]   # the daemon's per-feed state (check intervals for the settings window)
    daemonRowid*: int64          # highest feeds.db rowid already stored (daemon mode)
    daemon*: DaemonSettings      # settings.txt: which way fetches
    sourcesW*, storiesW*: float32
    winW*, winH*: int32           # window size from layout.txt, for the start
    maximized*: bool             # filling the monitor's work area (title-bar button); restoreRect = the window before
    savedLayout*: string         # layoutState as last written to layout.txt
    restoreRect*: RECT
    menuFolder*: int64           # SOURCES right click this frame: the folder to add to (0 = top level), -1 = none
    menuAt*: int64               # the folder of the open context menu

proc cut*(text: string, runes: int): string =
  if text.runeLen <= runes: text else: text.runeSubStr(0, max(runes - 1, 0)) & "…"

proc age*(t: int64): string =
  let s = max(getTime().toUnix() - t, 0)
  if s < 3600: $(s div 60) & "m" elif s < 86400: $(s div 3600) & "h" else: $(s div 86400) & "d"

proc ageColor*(t: int64): int =
  let s = getTime().toUnix() - t
  if s < 3600: HeatRgb elif s < 6 * 3600: 0xE8C547 elif s < 86400: 0x9FB4C7 else: 0x7A828C

proc redrawTick*(hwnd: HWND, msg: UINT, id: UINT_PTR, time: DWORD) {.stdcall.} =
  discard msg; discard time
  discard InvalidateRect(hwnd, nil, FALSE)

proc openInBrowser*(url: string) =
  if url.len > 0: openInShell(url)
