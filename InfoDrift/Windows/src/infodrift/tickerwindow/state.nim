## Shared state for the ticker window: TickerState, constants, and globals
## that every tickerwindow/* submodule builds on.

import std/[times, tables, locks, os]
import winim/lean
import ../model
import ../tickerlayout
import ../timefmt
import ../theme
import ./gpu

proc logError*(msg: string) =
  ## Appends a timestamped line to %APPDATA%/infodrift/diag.log (used for
  ## GPU failures the user would otherwise never see).
  try:
    let path = getConfigDir() / "infodrift" / "diag.log"
    createDir(path.parentDir)
    let logFile = open(path, fmAppend)
    logFile.writeLine(formatLocalDateTime(getTime()) & "  " & msg)
    logFile.close()
  except CatchableError:
    discard

const
  TICKER_CLASS*    = "InfoDriftWnd"   # window class of the ticker
  TOOLTIP_CLASS*   = "InfoDriftTip"   # window class of the hover tooltip
  DragThresholdPx* = 4    # mouse must move this far while pressed before it counts as a drag (not a click)
  ResizeBorderPx*  = 12  # wide enough to actually grab without hunting pixel-precisely
  HorizPadPx*      = 12   # left/right padding inside the ticker window
  VertPadPx*       = 10   # extra height added to the text line height (window height)
  BorderWidthPx*   = 2    # width of the window border line
  TooltipW*        = 400  # fixed tooltip width
  TooltipH*        = 225  # maximum tooltip height
  TooltipMinH*     = 50   # minimum tooltip height
  TooltipOffsetX*  = 16   # gap between cursor and tooltip, horizontally
  TooltipOffsetY*  = 20   # gap between ticker window and tooltip, vertically
  TIMER_REFRESH*   = 3    # periodic feed refresh
  TIMER_HOLD*      = 4    # press-and-hold: switch to the move cursor before any movement
  HoldMs*          = 300  # how long the button must be held to start a move
  PulseMs*         = 900  # how long a saved headline flashes
  WM_FETCHDONE*    = WM_APP + 1  # posted by fetcher.nim once a refresh cycle's results are ready

# x/y client coordinates of a mouse message's lParam
template GET_X*(lParam: LPARAM): int32 = int32(cast[int16](lParam and 0xFFFF))   # signed: monitors left of the primary have negative x
template GET_Y*(lParam: LPARAM): int32 = int32(cast[int16]((lParam shr 16) and 0xFFFF))

type SuppressedHeadline* = object
  ## A headline that was fetched but excluded from the ticker because it's
  ## older than the "remove old items" cutoff (see setHeadlines) -- kept
  ## around only so the debug window can explain why it's missing.
  feedUrl*: string
  title*:   string
  ageSecs*: int64

type TickerState* = object
  ## Everything the ticker window needs; the single instance is `gState`. Most fields
  ## are UI-thread-owned; those the render thread reads are swapped under gSegLock.
  hwnd*:           HWND           # the ticker window
  tipHwnd*:        HWND           # the tooltip window
  tipH*:           int32          # last computed tooltip height, reused by moveTooltip
  hFont*:          HFONT          # GDI font – tooltip only
  dwFmt*:          ComP           # IDWriteTextFormat: regular, bold, centred ("Loading" placeholder)
  dwFmtBold*:      ComP
  dwFmtCenter*:    ComP
  segGen*:         int            # bumped whenever the segment texts/positions change (layout cache key)
  fontGen*:        int            # bumped whenever the formats/height change; invalidates the layout cache
  palette*:        Palette        # ticker colours, see theme.nim
  themeGen*:       int            # bumped when the palette changes (render thread re-creates brushes)
  maxFps*:         int            # 0 = display refresh rate
  pauseOnHover*:   bool
  pauseOnFullscreen*: bool
  opacity*:        uint8          # 0-255 window alpha (maps from cfg.windowOpacity)
  wndX*:           int32          # cached screen position (updated on WM_MOVE)
  wndY*:           int32
  headlines*:      seq[Headline]  # items currently shown, in display order
  segments*:       seq[Segment]   # their measured layout (see segments.nim)
  totalWidth*:     int            # width of one full pass of all segments
  scrollXf*:       float          # current scroll offset in px (fractional for smooth motion)
  pxPerSec*:       float          # scroll speed
  dragging*:       bool           # window is being moved by mouse drag
  dragStartX*:     int32          # cursor position where the press began
  dragStartY*:     int32
  hovering*:       bool           # cursor is over the window
  hoverPaused*:    bool           # scrolling is paused because of hover
  hoveredKey*:     string         # dedup key of the headline under the cursor, "" = none
  pulseKey*:       string         # headline just saved to Read Later; flashes in the accent colour
  pulseUntilMs*:   int64          # GetTickCount64 value at which the flash ends
  alertHoldMs*:    int64          # keyword alert: how long a highlighted headline is held; 0 = off
  alertGlow*:      bool           # keyword alert: draw the edge-glow
  holdKey*:        string         # key of the headline currently at the reading position
  holdUntilMs*:    int64          # GetTickCount64 value until which scrolling is held
  glowStartMs*:    int64          # GetTickCount64 value at which the glow started
  glowTotalMs*:    int64          # glow duration; 0 = no glow running
  seenTimes*:      OrderedTable[string, Time]   # headline key -> first-seen time (persisted as seen.json)
  suppressed*:     seq[SuppressedHeadline]      # hidden as too old; shown in the debug window
  hasLoadedOnce*:  bool           # headlines were set before (or loaded from the seen cache); later new items get isNew
  everDisplayed*:  bool  # true once setHeadlines has run this session -- distinct from
                         # hasLoadedOnce, which can already be true from yesterday's cache
  enabledFeedCount*: int  # 0 = show "no feeds configured" instead of "Loading..."
  oldAfterSeconds*:int            # age after which a headline is drawn dimmed (0 = never)
  removeAfterSecs*:int            # age after which a headline is hidden (0 = never)
  useAddedDate*:   bool           # age is measured from first-seen time, not the publish date
  showAddedTime*:  bool           # append "(time)" to titles, see segments.nim
  showPublishedTime*: bool        # ... using the publish time instead of the first-seen time
  alwaysOnTop*:    bool
  winW*:           int32          # window size in px
  winH*:           int32
  separatorW*:     int            # gap reserved between headlines for the separator dot
  dotRadius*:      int
  dotCy*:          float32        # separator dot centre y: middle of the lowercase letters
  fontFamily*:     string
  fontPointSize*:  int
  # callbacks set by the app; the window code raises events without knowing what they do
  onHamburger*:    proc(x, y: int32) {.closure.}   # hamburger button clicked (screen x, y)
  onSettingChange*: proc() {.closure.}   # WM_SETTINGCHANGE, e.g. Windows light/dark switch
  onGeomChanged*:  proc() {.closure.}   # window moved or resized (to persist position/size)
  onFetchDone*:    proc() {.closure.}   # WM_FETCHDONE arrived
  onRefreshTimer*: proc() {.closure.}   # TIMER_REFRESH fired
  onRefresh*:      proc() {.closure.}   # "Refresh Now" chosen
  onQuit*:         proc() {.closure.}
  onSettings*:     proc() {.closure.}   # "Settings..." chosen
  onToggleTop*:    proc() {.closure.}   # "Always on Top" chosen

var gState*        {.global.}: TickerState   # the one ticker window's state
var gSegLock*      {.global.}: Lock       # guards gState.segments / totalWidth swap
var gRenderThread* {.global.}: Thread[HWND]   # draws the strip (see render.nim)
var gRenderRunning*{.global.}: bool           # cleared to stop the render thread
var gRenderPaused* {.global.}: bool       # session locked: nothing is visible, stop rendering
var gRenderEvent*  {.global.}: HANDLE     # auto-reset; wakes an idle render thread


proc requestRender*() =
  ## Wakes the render thread while it idles (nothing scrolling) so a state
  ## change is presented immediately instead of on its next 1 s tick.
  if gRenderEvent != 0: discard SetEvent(gRenderEvent)
