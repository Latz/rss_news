## Shared state for the ticker window: TickerState, constants, and globals
## that every tickerwindow/* submodule builds on.

import std/[times, tables, locks, os]
import winim/lean
import winsys
import ../model
import ../tickerlayout
import ../theme
import ./gpu

proc logError*(msg: string) =
  ## Appends a timestamped line to %APPDATA%/midashigawa/diag.log (used for
  ## GPU failures the user would otherwise never see).
  try:
    let path = getConfigDir() / "midashigawa" / "diag.log"
    createDir(path.parentDir)
    let logFile = open(path, fmAppend)
    logFile.writeLine($now() & "  " & msg)
    logFile.close()
  except CatchableError:
    discard

const
  TICKER_CLASS*    = "MidashigawaWnd"
  TOOLTIP_CLASS*   = "MidashigawaTip"
  DragThresholdPx* = 4
  ResizeBorderPx*  = 12  # wide enough to actually grab without hunting pixel-precisely
  HorizPadPx*      = 12
  VertPadPx*       = 10
  BorderWidthPx*   = 2
  TooltipW*        = 400
  TooltipH*        = 225
  TooltipMinH*     = 50
  TooltipOffsetX*  = 16
  TooltipOffsetY*  = 20
  TIMER_REFRESH*   = 3
  TIMER_HOLD*      = 4    # press-and-hold: switch to the move cursor before any movement
  TIMER_NOTICE*    = 5    # hides the short feed-source notice (a tooltip) again
  WmFeedLink*      = 0x8006   # WM_APP + 6: the feedlink thread has events (a literal, so it is a `case` label)
  HoldMs*          = 300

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
  hwnd*:           HWND
  tipHwnd*:        HWND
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
  headlines*:      seq[Headline]
  segments*:       seq[Segment]
  totalWidth*:     int
  scrollXf*:       float
  pxPerSec*:       float
  dragging*:       bool
  dragStartX*:     int32
  dragStartY*:     int32
  hovering*:       bool
  hoverPaused*:    bool
  hoveredKey*:     string
  seenTimes*:      OrderedTable[string, Time]
  suppressed*:     seq[SuppressedHeadline]
  hasLoadedOnce*:  bool
  everDisplayed*:  bool  # true once setHeadlines has run this session -- distinct from
                         # hasLoadedOnce, which can already be true from yesterday's cache
  enabledFeedCount*: int  # 0 = show "no feeds configured" instead of "Loading..."
  oldAfterSeconds*:int
  removeAfterSecs*:int
  useAddedDate*:   bool
  showAddedTime*:  bool
  showPublishedTime*: bool
  alwaysOnTop*:    bool
  textNoFeeds*, textLoading*, textNoHeadlines*: string   # placeholder texts, set by the main thread (i18n is main-thread only)
  feedSource*:     string          # where the headlines come from ("Feed daemon active · ..."), shown in every tooltip
  winW*:           int32
  winH*:           int32
  separatorW*:     int            # gap reserved between headlines for the separator dot
  dotRadius*:      int
  dotCy*:          float32        # separator dot centre y: middle of the lowercase letters
  fontFamily*:     string
  fontPointSize*:  int
  onHamburger*:    proc(x, y: int32) {.closure.}
  onSettingChange*: proc() {.closure.}   # WM_SETTINGCHANGE, e.g. Windows light/dark switch
  onGeomChanged*:  proc() {.closure.}
  onFetchDone*:    proc() {.closure.}
  onFeedLink*:     proc() {.closure.}
  onRefreshTimer*: proc() {.closure.}
  onRefresh*:      proc() {.closure.}
  onQuit*:         proc() {.closure.}
  onSettings*:     proc() {.closure.}
  onToggleTop*:    proc() {.closure.}

var gState*        {.global.}: TickerState
var gSegLock*      {.global.}: Lock       # guards gState.segments / totalWidth swap
var gRenderThread* {.global.}: Thread[HWND]
var gRenderRunning*{.global.}: bool
var gRenderPaused* {.global.}: bool       # session locked: nothing is visible, stop rendering
var gRenderEvent*  {.global.}: HANDLE     # auto-reset; wakes an idle render thread


proc requestRender*() =
  ## Wakes the render thread while it idles (nothing scrolling) so a state
  ## change is presented immediately instead of on its next 1 s tick.
  if gRenderEvent != 0: discard SetEvent(gRenderEvent)
