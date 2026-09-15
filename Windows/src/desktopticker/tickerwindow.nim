## Win32 + GDI+ ticker window. Frameless, layered, always-on-top.
## GDI+ lets GdipDrawString accept float X coordinates, so scrollXf feeds in
## directly — no integer truncation, no ratcheting.

import std/[monotimes, times, tables, locks, os]
import winim
import ./model
import ./tickerlayout

proc diagLog*(msg: string) =
  ## TEMPORARY diagnostic: appends a timestamped line to %APPDATA%/desktopticker/diag.log.
  ## Used to catch what triggers an unexplained shutdown -- remove once root-caused.
  try:
    let path = getConfigDir() / "desktopticker" / "diag.log"
    createDir(path.parentDir)
    let f = open(path, fmAppend)
    f.writeLine($now() & "  " & msg)
    f.close()
  except CatchableError:
    discard

proc timeBeginPeriod(p: UINT): MMRESULT {.stdcall, dynlib: "winmm.dll", importc.}
proc timeEndPeriod  (p: UINT): MMRESULT {.stdcall, dynlib: "winmm.dll", importc.}
proc DwmFlush(): HRESULT {.stdcall, dynlib: "dwmapi.dll", importc.}

const
  TICKER_CLASS    = "DesktopTickerWnd"
  TOOLTIP_CLASS   = "DesktopTickerTip"
  DragThresholdPx = 4
  ResizeBorderPx  = 6
  HorizPadPx      = 12
  VertPadPx       = 10
  BorderWidthPx   = 2
  TooltipW        = 400
  TooltipH        = 225
  TooltipMinH     = 50
  TooltipOffsetX  = 16
  TooltipOffsetY  = 20
  WND_ALPHA_DEFAULT = 190'u8
  TIMER_SCROLL    = 1
  TIMER_POLL      = 2
  TIMER_REFRESH   = 3

template GET_X(lp: LPARAM): int32 = int32(int16(lp and 0xFFFF))
template GET_Y(lp: LPARAM): int32 = int32(int16((lp shr 16) and 0xFFFF))

proc argb(r, g, b: int): ARGB =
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
  hFont*:          HFONT          # GDI font – tooltip only
  gpFont*:         ptr GpFont
  gpBoldFont*:     ptr GpFont
  gpFontFamily*:   ptr GpFontFamily
  gpFmt*:          ptr GpStringFormat  # NoWrap, left, vcenter
  dibDC*:          HDC            # persistent memory DC for UpdateLayeredWindow
  dibBmp*:         HBITMAP
  dibOld*:         HGDIOBJ
  dibG*:           ptr GpGraphics # persistent GDI+ graphics over dibDC
  dibW*:           int32
  dibH*:           int32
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
  lastTick*:       MonoTime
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
  alwaysOnTop*:    bool
  winW*:           int32
  winH*:           int32
  separatorW*:     int
  dotRadius*:      int
  fontFamily*:     string
  fontPointSize*:  int
  onHamburger*:    proc(x, y: int32) {.closure.}
  onGeomChanged*:  proc() {.closure.}
  onPollTimer*:    proc() {.closure.}
  onRefreshTimer*: proc() {.closure.}
  onRefresh*:      proc() {.closure.}
  onQuit*:         proc() {.closure.}
  onSavePos*:      proc() {.closure.}
  onSettings*:     proc() {.closure.}
  onToggleTop*:    proc() {.closure.}

var gState*        {.global.}: TickerState
var gdipToken      {.global.}: ULONG_PTR
var gSegLock       {.global.}: Lock       # guards gState.segments / totalWidth swap
var gRenderThread  {.global.}: Thread[HWND]
var gRenderRunning {.global.}: bool
var gPosEstablished{.global.}: bool       # first UpdateLayeredWindow has set position

# ── GDI+ helpers ──────────────────────────────────────────────────────────────

proc freeGpFonts(s: var TickerState) =
  if s.gpFont     != nil: discard GdipDeleteFont(s.gpFont);           s.gpFont = nil
  if s.gpBoldFont != nil: discard GdipDeleteFont(s.gpBoldFont);       s.gpBoldFont = nil
  if s.gpFontFamily != nil: discard GdipDeleteFontFamily(s.gpFontFamily); s.gpFontFamily = nil

proc gpMeasureW(s: var TickerState, font: ptr GpFont, text: string): float32 =
  if text.len == 0: return 0
  let hdc = GetDC(HWND(0))
  var g: ptr GpGraphics
  discard GdipCreateFromHDC(hdc, addr g)
  let ws  = +$text; let wsp: LPWSTR = ws
  var lay = GpRectF(X: 0, Y: 0, Width: 100000, Height: 10000)
  var box: GpRectF
  discard GdipMeasureString(g, wsp, -1, font,
                             addr lay, s.gpFmt, addr box, nil, nil)
  discard GdipDeleteGraphics(g)
  discard ReleaseDC(HWND(0), hdc)
  box.Width

# ── GDI font for tooltip ──────────────────────────────────────────────────────

proc buildGdiFont(family: string, pointSize: int): HFONT =
  let hdc = GetDC(HWND(0))
  let dpi = GetDeviceCaps(hdc, LOGPIXELSY)
  discard ReleaseDC(HWND(0), hdc)
  let h    = -MulDiv(pointSize.int32, dpi, 72)
  let wfam = newWideCString(if family.len > 0: family else: "Segoe UI")
  CreateFontW(h, 0, 0, 0, FW_NORMAL, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
    CLEARTYPE_QUALITY, DEFAULT_PITCH or FF_DONTCARE, wfam)

# ── segment rebuild ───────────────────────────────────────────────────────────

proc rebuildSegments*(s: var TickerState) =
  if s.gpFont == nil: return
  var segs: seq[Segment] = @[]
  var x    = 0
  var prev = ""
  var first = true
  for h in s.headlines:
    let showPfx = h.feedTitle.len > 0 and (first or h.feedTitle != prev)
    let pfxText = if showPfx: h.feedTitle & ": " else: ""
    prev  = h.feedTitle
    first = false
    let dispTitle = if s.showAddedTime: h.title & " (" & formatAddedTime(h.firstSeenTime) & ")"
                    else: h.title
    let pfxWf = gpMeasureW(s, s.gpBoldFont, pfxText)
    let titWf = gpMeasureW(s, s.gpFont, dispTitle)
    let pfxW  = pfxWf.int
    let titW  = titWf.int
    segs.add(Segment(headline:     h,
                     prefixText:   pfxText,
                     displayTitle: dispTitle,
                     startX:       x,
                     prefixEndX:   x + pfxW,
                     endX:         x + pfxW + titW,
                     prefixWidth:  pfxWf,
                     titleWidth:   titWf))
    x += pfxW + titW + s.separatorW
  s.segments   = segs
  s.totalWidth = x

# ── font / layout application ─────────────────────────────────────────────────

proc applyFont*(s: var TickerState) =
  freeGpFonts(s)
  if s.hFont != HFONT(0): discard DeleteObject(cast[HGDIOBJ](s.hFont))
  if s.gpFmt != nil:
    discard GdipDeleteStringFormat(s.gpFmt)
    s.gpFmt = nil

  let famName = if s.fontFamily.len > 0: s.fontFamily else: "Segoe UI"
  let wsFam = +$famName; let wfp: LPWSTR = wsFam
  discard GdipCreateFontFamilyFromName(wfp, nil, addr s.gpFontFamily)
  discard GdipCreateFont(s.gpFontFamily, REAL(s.fontPointSize),
                          fontStyleRegular, unitPoint, addr s.gpFont)
  discard GdipCreateFont(s.gpFontFamily, REAL(s.fontPointSize),
                          fontStyleBold,    unitPoint, addr s.gpBoldFont)

  discard GdipCreateStringFormat(0, 0, addr s.gpFmt)
  discard GdipSetStringFormatFlags(s.gpFmt,
    INT(stringFormatFlagsNoWrap or stringFormatFlagsNoClip))
  discard GdipSetStringFormatLineAlign(s.gpFmt, stringAlignmentCenter)
  discard GdipSetStringFormatAlign(s.gpFmt, stringAlignmentNear)

  s.hFont = buildGdiFont(famName, s.fontPointSize)

  # Line height → window height
  let hdc2 = GetDC(HWND(0))
  var g2: ptr GpGraphics
  discard GdipCreateFromHDC(hdc2, addr g2)
  var lineH: REAL
  discard GdipGetFontHeight(s.gpFont, g2, addr lineH)
  discard GdipDeleteGraphics(g2)
  discard ReleaseDC(HWND(0), hdc2)

  s.winH      = int32(lineH) + VertPadPx
  s.dotRadius = 2
  s.separatorW = s.dotRadius * 2 + 6   # 3px each side

  if s.hwnd != HWND(0):
    discard SetWindowPos(s.hwnd, HWND(0), 0, 0, s.winW, s.winH,
                          SWP_NOMOVE or SWP_NOZORDER or SWP_NOACTIVATE)
    rebuildSegments(s)

# ── GDI+ drawing ──────────────────────────────────────────────────────────────

proc solidBrush(color: ARGB): ptr GpBrush =
  var b: ptr GpSolidFill
  discard GdipCreateSolidFill(color, addr b)
  cast[ptr GpBrush](b)

proc freeBrushes(s: var TickerState) =
  template del(b: untyped) =
    if b != nil: discard GdipDeleteBrush(b); b = nil
  del s.brNew; del s.brOld; del s.brNormal; del s.brBg
  del s.brAccent; del s.brHamBg; del s.brHamIcon; del s.brLoad

proc buildBrushes(s: var TickerState) =
  freeBrushes(s)
  s.brNew     = solidBrush(argb(60,  60,  230))
  s.brOld     = solidBrush(argb(130, 130, 130))
  s.brNormal  = solidBrush(argb(240, 240, 240))
  s.brBg      = solidBrush(argb(20,  20,  20))
  s.brAccent  = solidBrush(argb(64,  156, 255))
  s.brHamBg   = solidBrush(argb(30,  30,  30))
  s.brHamIcon = solidBrush(argb(220, 220, 220))
  s.brLoad    = solidBrush(argb(200, 200, 200))

proc freeDib(s: var TickerState) =
  if s.dibDC == HDC(0): return
  if s.dibG != nil: discard GdipDeleteGraphics(s.dibG); s.dibG = nil
  discard SelectObject(s.dibDC, s.dibOld)
  discard DeleteObject(cast[HGDIOBJ](s.dibBmp))
  discard DeleteDC(s.dibDC)
  s.dibDC = HDC(0); s.dibBmp = HBITMAP(0); s.dibW = 0; s.dibH = 0

proc ensureDib(s: var TickerState) =
  if s.dibDC != HDC(0) and s.dibW == s.winW and s.dibH == s.winH: return
  freeDib(s)
  let screenDC = GetDC(HWND(0))
  s.dibDC = CreateCompatibleDC(screenDC)
  var bmi: BITMAPINFO
  zeroMem(addr bmi, sizeof(bmi))
  bmi.bmiHeader.biSize        = DWORD(sizeof(BITMAPINFOHEADER))
  bmi.bmiHeader.biWidth       = s.winW
  bmi.bmiHeader.biHeight      = -s.winH
  bmi.bmiHeader.biPlanes      = 1
  bmi.bmiHeader.biBitCount    = 32
  bmi.bmiHeader.biCompression = BI_RGB
  var bits: pointer
  s.dibBmp = CreateDIBSection(screenDC, addr bmi, DIB_RGB_COLORS,
                               addr bits, HANDLE(0), DWORD(0))
  s.dibOld = SelectObject(s.dibDC, s.dibBmp)
  discard ReleaseDC(HWND(0), screenDC)
  discard GdipCreateFromHDC(s.dibDC, addr s.dibG)
  discard GdipSetTextRenderingHint(s.dibG, textRenderingHintAntiAliasGridFit)
  discard GdipSetSmoothingMode(s.dibG, smoothingModeAntiAlias)
  s.dibW = s.winW; s.dibH = s.winH

proc drawTicker(g: ptr GpGraphics, s: var TickerState) =
  if s.gpFont == nil or s.gpFmt == nil: return
  let W = s.winW.float32; let H = s.winH.float32

  discard GdipFillRectangle(g, s.brBg, 0, 0, W, H)

  if s.dragging:
    let bw = REAL(BorderWidthPx)
    discard GdipFillRectangle(g, s.brAccent, 0, 0, W, bw)
    discard GdipFillRectangle(g, s.brAccent, 0, H-bw, W, bw)
    discard GdipFillRectangle(g, s.brAccent, 0, 0, bw, H)
    discard GdipFillRectangle(g, s.brAccent, W-bw, 0, bw, H)

  if s.segments.len == 0:
    var cFmt: ptr GpStringFormat
    discard GdipCreateStringFormat(0, 0, addr cFmt)
    discard GdipSetStringFormatFlags(cFmt, INT(stringFormatFlagsNoWrap))
    discard GdipSetStringFormatLineAlign(cFmt, stringAlignmentCenter)
    discard GdipSetStringFormatAlign(cFmt, stringAlignmentCenter)
    var r = GpRectF(X: REAL(HorizPadPx), Y: 0, Width: W - REAL(HorizPadPx*2), Height: H)
    let ws = +$"Loading headlines..."; let wl: LPWSTR = ws
    discard GdipDrawString(g, wl, -1, s.gpFont, addr r, cFmt, s.brLoad)
    discard GdipDeleteStringFormat(cFmt)
    return

  let dimEnabled = s.oldAfterSeconds > 0
  let oldCutoff  = getTime() - initDuration(seconds = s.oldAfterSeconds)

  discard GdipSetClipRect(g, REAL(HorizPadPx), 0,
                           W - REAL(HorizPadPx*2), H, combineModeReplace)

  for copy in 0..1:
    let baseXf = REAL(HorizPadPx) + REAL(s.scrollXf) + REAL(copy * s.totalWidth)
    if baseXf > W or baseXf + REAL(s.totalWidth) < 0: continue
    let loX    = -baseXf - REAL(s.separatorW)
    let hiX    = W - baseXf
    let startI = firstVisibleIndex(s.segments, int(loX))

    for idx in startI ..< s.segments.len:
      let seg    = s.segments[idx]
      let drawXf = baseXf + REAL(seg.startX)
      if drawXf > hiX: break

      let ageTime = if s.useAddedDate: seg.headline.firstSeenTime
                    else:              seg.headline.publishedTime
      let isOld = dimEnabled and not seg.headline.isNew and ageTime < oldCutoff
      let isHov = s.hoveredKey.len > 0 and headlineKey(seg.headline) == s.hoveredKey
      let br    = if seg.headline.isNew: s.brNew
                  elif isOld:            s.brOld
                  else:                  s.brNormal

      if seg.prefixText.len > 0:
        var rp = GpRectF(X: drawXf, Y: 0, Width: 100000, Height: H)
        let wpfx = +$seg.prefixText; let wpp: LPWSTR = wpfx
        discard GdipDrawString(g, wpp, -1, s.gpBoldFont, addr rp, s.gpFmt, br)
        if isHov:
          discard GdipFillRectangle(g, br, drawXf, H-2, REAL(seg.prefixWidth), 1)

      let titleXf = baseXf + REAL(seg.prefixEndX)
      var rt = GpRectF(X: titleXf, Y: 0, Width: 100000, Height: H)
      let wtit = +$seg.displayTitle; let wtp: LPWSTR = wtit
      discard GdipDrawString(g, wtp, -1, s.gpFont, addr rt, s.gpFmt, br)
      if isHov:
        discard GdipFillRectangle(g, br, titleXf, H-2, REAL(seg.titleWidth), 1)

      let dotCx = baseXf + REAL(seg.endX) - 1 + REAL(s.separatorW) / 2
      let dotCy = H / 2
      let dr    = REAL(s.dotRadius)
      discard GdipFillEllipse(g, br, dotCx-dr, dotCy-dr, dr*2, dr*2)

  discard GdipResetClip(g)

  if s.hovering:
    discard GdipFillRectangle(g, s.brHamBg, 0, 0, H, H)
    let lw  = H * 0.5
    let gap = H * 0.22
    let cx  = H / 2
    let cy  = H / 2
    for off in [REAL(-gap), REAL(0), REAL(gap)]:
      discard GdipFillRectangle(g, s.brHamIcon, cx - lw/2, cy + off - 1, lw, 2)

proc renderFrame(hwnd: HWND) =
  ensureDib(gState)
  acquire(gSegLock)
  drawTicker(gState.dibG, gState)
  release(gSegLock)
  let screenDC = GetDC(HWND(0))
  var ptSrc = POINT(x: 0, y: 0)
  var sz    = SIZE(cx: gState.winW, cy: gState.winH)
  var bf    = BLENDFUNCTION(BlendOp: 0, BlendFlags: 0,
                             SourceConstantAlpha: gState.opacity, AlphaFormat: 0)
  if not gPosEstablished:
    # First call must supply pptDst so the layered surface has an initial
    # position; subsequent calls leave it nil so the render thread never
    # fights with the OS over where the window is (which breaks hover tracking).
    var rc: RECT
    discard GetWindowRect(hwnd, addr rc)
    var ptDst = POINT(x: rc.left, y: rc.top)
    discard UpdateLayeredWindow(hwnd, screenDC, addr ptDst, addr sz,
                                 gState.dibDC, addr ptSrc, COLORREF(0), addr bf, ULW_ALPHA)
    gPosEstablished = true
  else:
    discard UpdateLayeredWindow(hwnd, screenDC, nil, addr sz,
                                 gState.dibDC, addr ptSrc, COLORREF(0), addr bf, ULW_ALPHA)
  discard ReleaseDC(HWND(0), screenDC)

# Dedicated render thread — advances scroll position and presents via
# UpdateLayeredWindow, then blocks on DwmFlush() until the next monitor
# vblank. This decouples rendering from the message pump entirely so no
# WM_MOUSEMOVE or WM_TIMER latency can cause jitter.
proc renderLoop(hwnd: HWND) {.thread.} =
  {.cast(gcsafe).}:
    while gRenderRunning:
      let now     = getMonoTime()
      let elapsed = (now - gState.lastTick).inNanoseconds.float / 1_000_000_000.0
      gState.lastTick = now
      if not gState.dragging and not gState.hoverPaused and gState.totalWidth > 0:
        gState.scrollXf -= gState.pxPerSec * elapsed
        if gState.scrollXf <= -gState.totalWidth.float:
          gState.scrollXf += gState.totalWidth.float
      renderFrame(hwnd)
      discard DwmFlush()

# ── tooltip window ────────────────────────────────────────────────────────────

var tipSummary {.global.}: string

proc tipWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM,
                lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_PAINT:
    var ps: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr ps)
    var rc: RECT
    GetClientRect(hwnd, addr rc)
    let bgBr = CreateSolidBrush(RGB(20, 20, 30))
    FillRect(hdc, addr rc, bgBr)
    discard DeleteObject(cast[HGDIOBJ](bgBr))
    let bdBr = CreateSolidBrush(RGB(64, 156, 255))
    var top = RECT(left:0, top:0, right:rc.right, bottom:1)
    var bot = RECT(left:0, top:rc.bottom-1, right:rc.right, bottom:rc.bottom)
    var lft = RECT(left:0, top:0, right:1, bottom:rc.bottom)
    var rgt = RECT(left:rc.right-1, top:0, right:rc.right, bottom:rc.bottom)
    FillRect(hdc, addr top, bdBr); FillRect(hdc, addr bot, bdBr)
    FillRect(hdc, addr lft, bdBr); FillRect(hdc, addr rgt, bdBr)
    discard DeleteObject(cast[HGDIOBJ](bdBr))
    discard SetBkMode(hdc, TRANSPARENT)
    discard SetTextColor(hdc, RGB(240, 240, 240))
    discard SelectObject(hdc, cast[HGDIOBJ](gState.hFont))
    var txtRc = RECT(left:6, top:6, right:rc.right-6, bottom:rc.bottom-6)
    if tipSummary.len > 0:
      discard DrawTextW(hdc, newWideCString(tipSummary), -1, addr txtRc,
                         DT_LEFT or DT_TOP or DT_WORDBREAK)
    EndPaint(hwnd, addr ps)
    result = 0
  of WM_NCHITTEST:
    result = HTTRANSPARENT
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc showTooltip*(s: var TickerState, summary: string, x, y: int32) =
  if s.tipHwnd == HWND(0): return
  tipSummary = summary
  let hdc = GetDC(s.tipHwnd)
  let old = SelectObject(hdc, cast[HGDIOBJ](s.hFont))
  var mr = RECT(left:0, top:0, right: TooltipW - 12, bottom: 10000)
  let ws = newWideCString(summary)
  discard DrawTextW(hdc, ws, -1, addr mr,
                    DT_LEFT or DT_TOP or DT_WORDBREAK or DT_CALCRECT)
  discard SelectObject(hdc, old)
  discard ReleaseDC(s.tipHwnd, hdc)
  let h = clamp(mr.bottom + 12, TooltipMinH, TooltipH)
  discard SetWindowPos(s.tipHwnd, HWND_TOPMOST, x + TooltipOffsetX, y + TooltipOffsetY,
                        TooltipW.int32, h.int32, SWP_NOACTIVATE or SWP_SHOWWINDOW)
  discard InvalidateRect(s.tipHwnd, nil, TRUE)

proc hideTooltip*(s: var TickerState) =
  if s.tipHwnd != HWND(0):
    discard ShowWindow(s.tipHwnd, SW_HIDE)

# ── main window procedure ─────────────────────────────────────────────────────

proc tickerWndProc*(hwnd: HWND, msg: UINT, wParam: WPARAM,
                    lParam: LPARAM): LRESULT {.stdcall.} =
  case msg

  of WM_CREATE:
    gState.hwnd = hwnd
    var rc: RECT; discard GetWindowRect(hwnd, addr rc)
    gState.wndX = rc.left; gState.wndY = rc.top
    discard SetTimer(hwnd, TIMER_POLL, 50, nil)
    result = 0

  of WM_MOVE:
    gState.wndX = GET_X(lParam)
    gState.wndY = GET_Y(lParam)
    result = 0

  of WM_TIMER:
    case wParam.int
    of TIMER_POLL:
      if not gState.onPollTimer.isNil: gState.onPollTimer()
    of TIMER_REFRESH:
      if not gState.onRefreshTimer.isNil: gState.onRefreshTimer()
    else: discard
    result = 0

  of WM_PAINT:
    discard ValidateRect(hwnd, nil)  # render thread owns all drawing
    result = 0

  of WM_LBUTTONDOWN:
    let x = GET_X(lParam)
    let y = GET_Y(lParam)
    gState.dragStartX = x
    gState.dragStartY = y
    gState.dragging   = false
    if x < ResizeBorderPx:
      ReleaseCapture()
      discard SendMessageW(hwnd, WM_NCLBUTTONDOWN, WPARAM(HTLEFT), 0)
    elif x >= gState.winW - ResizeBorderPx:
      ReleaseCapture()
      discard SendMessageW(hwnd, WM_NCLBUTTONDOWN, WPARAM(HTRIGHT), 0)
    result = 0

  of WM_MOUSEMOVE:
    let x = GET_X(lParam)
    let y = GET_Y(lParam)
    if (wParam.int and MK_LBUTTON.int) != 0:
      if not gState.dragging:
        let dx = x - gState.dragStartX
        let dy = y - gState.dragStartY
        if abs(dx) > DragThresholdPx or abs(dy) > DragThresholdPx:
          gState.dragging = true
          ReleaseCapture()
          discard SendMessageW(hwnd, WM_NCLBUTTONDOWN, WPARAM(HTCAPTION), 0)
          gState.dragging    = false
          gState.hoverPaused = false
          gState.hoveredKey  = ""
          gState.dragStartX  = x
          gState.dragStartY  = y
          hideTooltip(gState)
    else:
      var tme: TTRACKMOUSEEVENT
      tme.cbSize    = DWORD(sizeof(TTRACKMOUSEEVENT))
      tme.dwFlags   = TME_LEAVE
      tme.hwndTrack = hwnd
      discard TrackMouseEvent(addr tme)

      var newKey = ""
      if x >= gState.winH and x < gState.winW - HorizPadPx:
        let seg = segmentAt(gState.segments, gState.totalWidth,
                             gState.scrollXf.int, x.int - HorizPadPx)
        if seg.headline.title.len > 0:
          newKey = headlineKey(seg.headline)
          var pt = POINT(x: x, y: y)
          ClientToScreen(hwnd, addr pt)
          showTooltip(gState, seg.headline.summary, pt.x, pt.y)
        else:
          hideTooltip(gState)
      else:
        hideTooltip(gState)

      if newKey != gState.hoveredKey:
        gState.hoveredKey  = newKey
        gState.hoverPaused = newKey.len > 0

      if x < ResizeBorderPx or x >= gState.winW - ResizeBorderPx:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEWE))
      elif newKey.len > 0:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_HAND))
      else:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_ARROW))

    if not gState.hovering:
      gState.hovering = true
    result = 0

  of WM_MOUSELEAVE:
    gState.hovering    = false
    gState.hoveredKey  = ""
    gState.hoverPaused = false
    hideTooltip(gState)
    result = 0

  of WM_LBUTTONUP:
    if not gState.dragging:
      let x   = GET_X(lParam)
      let hbW = gState.winH
      if gState.hovering and x < hbW:
        if not gState.onHamburger.isNil:
          var pt = POINT(x: x, y: GET_Y(lParam))
          ClientToScreen(hwnd, addr pt)
          gState.onHamburger(pt.x, pt.y)
      elif x >= HorizPadPx and x < gState.winW - HorizPadPx:
        let seg = segmentAt(gState.segments, gState.totalWidth,
                             gState.scrollXf.int, x.int - HorizPadPx)
        if seg.headline.link.len > 0:
          discard ShellExecuteW(HWND(0), newWideCString("open"),
                                 newWideCString(seg.headline.link),
                                 nil, nil, SW_SHOWNORMAL)
    else:
      if not gState.onGeomChanged.isNil: gState.onGeomChanged()
    gState.dragging = false
    result = 0

  of WM_SETCURSOR:
    result = 1

  of WM_THEMECHANGED:
    gPosEstablished = false
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_EXITSIZEMOVE:
    gState.dragging    = false
    gState.hoverPaused = false
    gState.hoveredKey  = ""
    hideTooltip(gState)
    if not gState.onGeomChanged.isNil: gState.onGeomChanged()
    result = 0

  of WM_SIZE:
    gState.winW = LOWORD(lParam).int32
    gState.winH = HIWORD(lParam).int32
    result = 0

  of WM_COMMAND:
    let id = LOWORD(wParam).int
    case id
    of 1001:
      if not gState.onRefresh.isNil:   gState.onRefresh()
    of 1002:
      if not gState.onToggleTop.isNil: gState.onToggleTop()
    of 1003:
      if not gState.onSavePos.isNil:   gState.onSavePos()
    of 1004:
      if not gState.onSettings.isNil:  gState.onSettings()
    of 1005:
      if not gState.onQuit.isNil:      gState.onQuit()
    else:
      discard
    result = 0

  of WM_CLOSE:
    diagLog("WM_CLOSE received (wParam=" & $wParam & " lParam=" & $lParam & ")")
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_QUERYENDSESSION:
    diagLog("WM_QUERYENDSESSION received (lParam=" & $lParam & ")")
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_ENDSESSION:
    diagLog("WM_ENDSESSION received (wParam=" & $wParam & " lParam=" & $lParam & ")")
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_DESTROY:
    diagLog("WM_DESTROY -- tearing down")
    gRenderRunning = false
    joinThread(gRenderThread)
    discard KillTimer(hwnd, TIMER_POLL)
    discard KillTimer(hwnd, TIMER_REFRESH)
    if gState.tipHwnd != HWND(0):
      discard DestroyWindow(gState.tipHwnd)
    freeDib(gState)
    freeBrushes(gState)
    freeGpFonts(gState)
    if gState.gpFmt != nil: discard GdipDeleteStringFormat(gState.gpFmt)
    if gState.hFont != HFONT(0): discard DeleteObject(cast[HGDIOBJ](gState.hFont))
    GdiplusShutdown(gdipToken)
    discard timeEndPeriod(1)
    PostQuitMessage(0)
    result = 0

  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

# ── public API ────────────────────────────────────────────────────────────────

proc setHeadlines*(feedResults: seq[FeedResult]) =
  var hs: seq[Headline] = @[]
  var suppressed: seq[SuppressedHeadline] = @[]
  let now = getTime()
  for fr in feedResults:
    if not fr.ok: continue
    for h in fr.items:
      var hh = h
      let key = headlineKey(h)
      if gState.seenTimes.hasKey(key):
        hh.isNew         = false
        hh.firstSeenTime = gState.seenTimes[key]
      else:
        hh.isNew         = gState.hasLoadedOnce
        hh.firstSeenTime = now
        gState.seenTimes[key] = now
      if gState.removeAfterSecs > 0:
        let ageTime = if gState.useAddedDate: hh.firstSeenTime else: hh.publishedTime
        let age = now - ageTime
        if age > initDuration(seconds = gState.removeAfterSecs):
          suppressed.add(SuppressedHeadline(feedUrl: fr.url, title: hh.title,
                                             ageSecs: age.inSeconds))
          continue
      hs.add(hh)
  acquire(gSegLock)
  gState.headlines     = hs
  gState.suppressed    = suppressed
  gState.hasLoadedOnce = true
  rebuildSegments(gState)
  gState.scrollXf      = 0
  release(gSegLock)

proc suppressedHeadlines*(): seq[SuppressedHeadline] = gState.suppressed

proc activeHeadlines*(): seq[Headline] = gState.headlines

proc getWindowPos*(): tuple[x, y, w: int] =
  if gState.hwnd == HWND(0): return (0, 0, 480)
  var rc: RECT
  discard GetWindowRect(gState.hwnd, addr rc)
  (rc.left.int, rc.top.int, (rc.right - rc.left).int)

proc setAlwaysOnTop*(on: bool) =
  gState.alwaysOnTop = on
  if gState.hwnd == HWND(0): return
  let z = if on: HWND_TOPMOST else: HWND_NOTOPMOST
  discard SetWindowPos(gState.hwnd, z, 0, 0, 0, 0,
                        SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

proc setOpacity*(v: float) =
  gState.opacity = uint8(clamp(int(v * 255.0 + 0.5), 0, 255))

proc setScrollSpeed*(pxPerSec: int) =
  gState.pxPerSec = pxPerSec.float

proc setShowAddedTime*(on: bool) =
  if gState.showAddedTime == on: return
  gState.showAddedTime = on
  acquire(gSegLock)
  rebuildSegments(gState)
  release(gSegLock)

proc setRefreshInterval*(minutes: int) =
  if gState.hwnd != HWND(0):
    discard KillTimer(gState.hwnd, TIMER_REFRESH)
    discard SetTimer(gState.hwnd, TIMER_REFRESH, UINT(minutes * 60_000), nil)

proc registerClasses*() =
  discard timeBeginPeriod(1)   # 1ms system timer resolution — reduces WM_TIMER jitter
  var si: GdiplusStartupInput
  si.GdiplusVersion = 1
  discard GdiplusStartup(addr gdipToken, addr si, nil)

  var wc: WNDCLASSEXW
  wc.cbSize        = UINT(sizeof(WNDCLASSEXW))
  wc.style         = UINT(CS_HREDRAW or CS_VREDRAW)
  wc.lpfnWndProc   = tickerWndProc
  wc.hInstance     = GetModuleHandleW(nil)
  wc.hbrBackground = 0
  let wsC1 = +$TICKER_CLASS
  wc.lpszClassName = wsC1
  wc.hCursor       = LoadCursorW(0, IDC_ARROW)
  discard RegisterClassExW(addr wc)

  var wt: WNDCLASSEXW
  wt.cbSize        = UINT(sizeof(WNDCLASSEXW))
  wt.style         = UINT(CS_HREDRAW or CS_VREDRAW)
  wt.lpfnWndProc   = tipWndProc
  wt.hInstance     = GetModuleHandleW(nil)
  wt.hbrBackground = 0
  let wsC2 = +$TOOLTIP_CLASS
  wt.lpszClassName = wsC2
  wt.hCursor       = LoadCursorW(0, IDC_ARROW)
  discard RegisterClassExW(addr wt)

proc createTickerWindow*(x, y, w: int32; family: string; pointSize: int;
                          pxPerSec: int; alwaysOnTop: bool;
                          opacity: float = 0.9): HWND =
  gState.fontFamily    = family
  gState.fontPointSize = pointSize
  gState.pxPerSec      = pxPerSec.float
  gState.alwaysOnTop   = alwaysOnTop
  gState.winW          = w
  gState.opacity       = uint8(clamp(int(opacity * 255.0 + 0.5), 0, 255))
  gState.lastTick      = getMonoTime()
  applyFont(gState)
  buildBrushes(gState)

  let exStyle = DWORD(WS_EX_TOPMOST or WS_EX_TOOLWINDOW or WS_EX_LAYERED or WS_EX_NOACTIVATE)
  result = CreateWindowExW(
    exStyle,
    TICKER_CLASS, "DesktopTicker",
    DWORD(WS_POPUP or WS_VISIBLE),
    x, y, w, gState.winH,
    0, 0, GetModuleHandleW(nil), nil)

  if not alwaysOnTop:
    discard SetWindowPos(result, HWND_NOTOPMOST, 0, 0, 0, 0,
                          SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

  gState.tipHwnd = CreateWindowExW(
    DWORD(WS_EX_TOPMOST or WS_EX_TOOLWINDOW or WS_EX_NOACTIVATE or WS_EX_LAYERED),
    TOOLTIP_CLASS, "",
    DWORD(WS_POPUP),
    0, 0, TooltipW.int32, TooltipH.int32,
    0, 0, GetModuleHandleW(nil), nil)
  discard SetLayeredWindowAttributes(gState.tipHwnd, COLORREF(0), 230'u8, LWA_ALPHA)

  initLock(gSegLock)
  gRenderRunning = true
  createThread(gRenderThread, renderLoop, result)
