## Shared state for the ticker window: TickerState, constants, and globals
## that every tickerwindow/* submodule builds on.

import std/[times, tables, locks, os, monotimes]
import winim/lean
import winim/inc/gdiplus
import ../model
import ../tickerlayout

proc diagLog*(msg: string) =
  ## TEMPORARY diagnostic: appends a timestamped line to %APPDATA%/midashigawa/diag.log.
  ## Used to catch what triggers an unexplained shutdown -- remove once root-caused.
  try:
    let path = getConfigDir() / "midashigawa" / "diag.log"
    createDir(path.parentDir)
    let f = open(path, fmAppend)
    f.writeLine($now() & "  " & msg)
    f.close()
  except CatchableError:
    discard

const
  TICKER_CLASS*    = "MidashigawaWnd"
  TOOLTIP_CLASS*   = "MidashigawaTip"
  DragThresholdPx* = 4
  ResizeBorderPx*  = 6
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
  HoldMs*          = 300
  WM_FETCHDONE*    = WM_APP + 1  # posted by fetcher.nim once a refresh cycle's results are ready
  WM_STRIPSTALE*   = WM_APP + 2  # posted by the render thread: the strip no longer matches

template GET_X*(lp: LPARAM): int32 = int32(int16(lp and 0xFFFF))
template GET_Y*(lp: LPARAM): int32 = int32(int16((lp shr 16) and 0xFFFF))

proc argb*(r, g, b: int): ARGB =
  cast[ARGB](0xFF000000'u32 or (r.uint32 shl 16) or (g.uint32 shl 8) or b.uint32)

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
  gpFont*:         ptr GpFont
  gpBoldFont*:     ptr GpFont
  gpFontFamily*:   ptr GpFontFamily
  gpFmt*:          ptr GpStringFormat  # NoWrap, left, vcenter
  gpFmtCenter*:    ptr GpStringFormat  # NoWrap, centered -- "Loading" placeholder
  dibDC*:          HDC            # persistent memory DC for UpdateLayeredWindow
  dibBmp*:         HBITMAP
  dibOld*:         HGDIOBJ
  dibG*:           ptr GpGraphics # persistent GDI+ graphics over dibDC
  dibW*:           int32
  dibH*:           int32
  dibBits*:        pointer        # dibBmp's pixels, top-down BGRX
  brNew*:          ptr GpBrush    # pre-allocated brushes — avoids per-frame alloc churn
  brOld*:          ptr GpBrush
  brNormal*:       ptr GpBrush
  brBg*:           ptr GpBrush
  brAccent*:       ptr GpBrush
  brHamBg*:        ptr GpBrush
  brHamIcon*:      ptr GpBrush
  brLoad*:         ptr GpBrush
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
  oldAfterSeconds*:int
  removeAfterSecs*:int
  useAddedDate*:   bool
  showAddedTime*:  bool
  showPublishedTime*: bool
  alwaysOnTop*:    bool
  winW*:           int32
  winH*:           int32
  separatorW*:     int            # gap reserved between headlines for the separator dot
  dotRadius*:      int
  fontFamily*:     string
  fontPointSize*:  int
  onHamburger*:    proc(x, y: int32) {.closure.}
  onGeomChanged*:  proc() {.closure.}
  onFetchDone*:    proc() {.closure.}
  onRefreshTimer*: proc() {.closure.}
  onRefresh*:      proc() {.closure.}
  onQuit*:         proc() {.closure.}
  onSavePos*:      proc() {.closure.}
  onSettings*:     proc() {.closure.}
  onToggleTop*:    proc() {.closure.}

var gState*        {.global.}: TickerState
var gdipToken*     {.global.}: ULONG_PTR
var gSegLock*      {.global.}: Lock       # guards gState.segments / totalWidth swap
var gRenderThread* {.global.}: Thread[HWND]
var gRenderRunning*{.global.}: bool
var gPosEstablished*{.global.}: bool      # first UpdateLayeredWindow has set position
var gRenderEvent*  {.global.}: HANDLE     # auto-reset; wakes an idle render thread

const
  StripTileW* = 4096          # GDI surface width used while rasterizing the strip
  BgColor*    = 0xFF141414'u32 # argb(20, 20, 20), shared by brBg and the direct pixel fill

# The strip is rasterized on the UI thread and swapped in under gSegLock
# together with the segments it shows; the render thread only reads it.
var gStrip*            {.global.}: seq[uint32] # gStripW x gStripH top-down BGRX pixels
var gStripW*           {.global.}: int
var gStripH*           {.global.}: int
var gStripOldCount*    {.global.}: int        # dimmed segments baked into the strip
var gStripStalePosted* {.global.}: bool       # WM_STRIPSTALE sent, rebuild not swapped in yet
var gStripChecked*     {.global.}: MonoTime   # render thread: last dimmed-count check

proc requestRender*() =
  ## Wakes the render thread while it idles (nothing scrolling) so a state
  ## change is presented immediately instead of on its next 1 s tick.
  if gRenderEvent != 0: discard SetEvent(gRenderEvent)
