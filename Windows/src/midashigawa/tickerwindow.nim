## Win32 + Direct2D ticker window. Frameless, always-on-top, transparent via
## DirectComposition. Text is drawn every frame by DirectWrite/Direct2D at the
## fractional scroll offset and presented through a flip-model swapchain.

import std/[times, tables, locks]
import winim/lean
import ./model
import ./tickerlayout
import ./theme
import ./tickerwindow/[state, fonts, segments, render, tooltip, wndproc]

export state, fonts

proc setHeadlines*(feedResults: seq[FeedResult]) =
  var keptHeadlines: seq[Headline] = @[]
  var suppressed: seq[SuppressedHeadline] = @[]
  let now = getTime()
  for fr in feedResults:
    if not fr.ok: continue
    for item in fr.items:
      var headline = item
      let key = headlineKey(item)
      if gState.seenTimes.hasKey(key):
        headline.isNew         = false
        headline.firstSeenTime = gState.seenTimes[key]
      else:
        headline.isNew         = gState.hasLoadedOnce
        headline.firstSeenTime = now
        gState.seenTimes[key] = now
      if gState.removeAfterSecs > 0:
        let ageTime = if gState.useAddedDate: headline.firstSeenTime else: headline.publishedTime
        let age = now - ageTime
        if age > initDuration(seconds = gState.removeAfterSecs):
          suppressed.add(SuppressedHeadline(feedUrl: fr.url, title: headline.title,
                                             ageSecs: age.inSeconds))
          continue
      keptHeadlines.add(headline)
  # headlines/suppressed are UI-thread-only; installLayout does the locked swap.
  gState.headlines     = keptHeadlines
  gState.suppressed    = suppressed
  gState.hasLoadedOnce = true
  gState.everDisplayed = true
  let (segs, width) = buildSegments(gState)
  installLayout(gState, segs, width)
  # drop start-up/parse pages from the working set; they fault back in only if needed
  discard SetProcessWorkingSetSize(GetCurrentProcess(), -1, -1)

proc suppressedHeadlines*(): seq[SuppressedHeadline] = gState.suppressed

proc activeHeadlines*(): seq[Headline] = gState.headlines

proc getWindowPos*(): tuple[x, y, w: int] =
  if gState.hwnd == HWND(0): return (0, 0, 480)
  var windowRect: RECT
  discard GetWindowRect(gState.hwnd, addr windowRect)
  (windowRect.left.int, windowRect.top.int, (windowRect.right - windowRect.left).int)

proc setAlwaysOnTop*(on: bool) =
  gState.alwaysOnTop = on
  if gState.hwnd == HWND(0): return
  let z = if on: HWND_TOPMOST else: HWND_NOTOPMOST
  discard SetWindowPos(gState.hwnd, z, 0, 0, 0, 0,
                        SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

proc setOpacity*(v: float) =
  gState.opacity = uint8(clamp(int(v * 255.0 + 0.5), 0, 255))
  requestRender()

proc setTheme*(p: Palette) =
  gState.palette = p
  inc gState.themeGen
  requestRender()

proc setPerformance*(maxFps: int, pauseOnHover, pauseOnFullscreen: bool) =
  gState.maxFps = maxFps
  gState.pauseOnHover = pauseOnHover
  gState.pauseOnFullscreen = pauseOnFullscreen
  if not pauseOnHover: gState.hoverPaused = false
  requestRender()

proc setScrollSpeed*(pxPerSec: int) =
  gState.pxPerSec = pxPerSec.float

proc setShowAddedTime*(on, published: bool) =
  if gState.showAddedTime == on and gState.showPublishedTime == published: return
  gState.showAddedTime = on
  gState.showPublishedTime = published
  rebuildSegments(gState)

proc setRefreshInterval*(minutes: int) =
  if gState.hwnd != HWND(0):
    discard KillTimer(gState.hwnd, TIMER_REFRESH)
    discard SetTimer(gState.hwnd, TIMER_REFRESH, UINT(minutes * 60_000), nil)

proc registerClasses*() =
  var tickerWndClass: WNDCLASSEXW
  tickerWndClass.cbSize        = UINT(sizeof(WNDCLASSEXW))
  tickerWndClass.style         = UINT(CS_HREDRAW or CS_VREDRAW)
  tickerWndClass.lpfnWndProc   = tickerWndProc
  tickerWndClass.hInstance     = GetModuleHandleW(nil)
  tickerWndClass.hbrBackground = 0
  let tickerClassName = +$TICKER_CLASS
  tickerWndClass.lpszClassName = tickerClassName
  tickerWndClass.hCursor       = LoadCursorW(0, IDC_ARROW)
  discard RegisterClassExW(addr tickerWndClass)

  var tooltipWndClass: WNDCLASSEXW
  tooltipWndClass.cbSize        = UINT(sizeof(WNDCLASSEXW))
  tooltipWndClass.style         = UINT(CS_HREDRAW or CS_VREDRAW)
  tooltipWndClass.lpfnWndProc   = tipWndProc
  tooltipWndClass.hInstance     = GetModuleHandleW(nil)
  tooltipWndClass.hbrBackground = 0
  let tooltipClassName = +$TOOLTIP_CLASS
  tooltipWndClass.lpszClassName = tooltipClassName
  tooltipWndClass.hCursor       = LoadCursorW(0, IDC_ARROW)
  discard RegisterClassExW(addr tooltipWndClass)

proc createTickerWindow*(x, y, w: int32; family: string; pointSize: int;
                          pxPerSec: int; alwaysOnTop: bool;
                          opacity: float = 0.9,
                          palette: Palette = Palette()): HWND =
  initLock(gSegLock)   # applyFont and WM_SIZE (sent inside CreateWindowExW) take it
  gRenderEvent = CreateEventW(nil, FALSE, FALSE, nil)
  gState.fontFamily    = family
  gState.fontPointSize = pointSize
  gState.pxPerSec      = pxPerSec.float
  gState.alwaysOnTop   = alwaysOnTop
  gState.palette       = palette
  gState.pauseOnHover  = true
  gState.winW          = w
  gState.opacity       = uint8(clamp(int(opacity * 255.0 + 0.5), 0, 255))
  applyFont(gState)

  let exStyle = DWORD(WS_EX_TOPMOST or WS_EX_TOOLWINDOW or WS_EX_NOREDIRECTIONBITMAP or WS_EX_NOACTIVATE)
  result = CreateWindowExW(
    exStyle,
    TICKER_CLASS, "Midashigawa",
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

  gRenderRunning = true
  createThread(gRenderThread, renderLoop, result)
