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

proc setHeadlines*(feedResults: seq[FeedResult],
                   feedMinItems: Table[string, int] = initTable[string, int]()) =
  ## Applies a fetch cycle's results: marks each headline new/known against the seen
  ## history, hides those older than the remove threshold (remembered in `suppressed`
  ## for the debug window), then re-lays-out and shows the rest.
  ## feedMinItems: per feed URL, how many of its newest headlines are exempt
  ## from age removal (items arrive newest-first), so a feed never goes empty.
  var keptHeadlines: seq[Headline] = @[]
  var suppressed: seq[SuppressedHeadline] = @[]
  let now = getTime()
  for feedResult in feedResults:
    if not feedResult.ok: continue   # failed feeds contribute nothing (merge already substituted cached items)
    let minKeep = feedMinItems.getOrDefault(feedResult.url, 0)
    for idx, item in feedResult.items:
      var headline = item
      let key = headlineKey(item)
      # first-seen bookkeeping: known items keep their time; unseen ones get `now`
      # and count as new, but not on the very first load (everything would be "new")
      if gState.seenTimes.hasKey(key):
        headline.isNew         = false
        headline.firstSeenTime = gState.seenTimes[key]
      else:
        headline.isNew         = gState.hasLoadedOnce
        headline.firstSeenTime = now
        gState.seenTimes[key] = now
      # remove mode: drop items past the age limit (except a feed's newest minKeep),
      # measured from first-seen or publish time
      if gState.removeAfterSecs > 0 and idx >= minKeep:
        let ageTime = if gState.useAddedDate: headline.firstSeenTime else: headline.publishedTime
        let age = now - ageTime
        if age > initDuration(seconds = gState.removeAfterSecs):
          suppressed.add(SuppressedHeadline(feedUrl: feedResult.url, title: headline.title,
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

proc suppressedHeadlines*(): seq[SuppressedHeadline] =
  ## Headlines hidden as too old at the last update (for the debug window).
  gState.suppressed

proc activeHeadlines*(): seq[Headline] =
  ## Headlines currently on the ticker.
  gState.headlines

proc getWindowPos*(): tuple[x, y, w: int] =
  ## Screen position and width of the window (default values before it exists).
  if gState.hwnd == HWND(0): return (0, 0, 480)
  var windowRect: RECT
  discard GetWindowRect(gState.hwnd, addr windowRect)
  (windowRect.left.int, windowRect.top.int, (windowRect.right - windowRect.left).int)

proc setAlwaysOnTop*(alwaysOnTop: bool) =
  ## Switches the window between topmost and normal z-order.
  gState.alwaysOnTop = alwaysOnTop
  if gState.hwnd == HWND(0): return
  let zOrder = if alwaysOnTop: HWND_TOPMOST else: HWND_NOTOPMOST
  discard SetWindowPos(gState.hwnd, zOrder, 0, 0, 0, 0,
                        SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

proc setOpacity*(opacity: float) =
  ## v in 0.0 .. 1.0; stored as 0-255 and applied on the next frame.
  gState.opacity = uint8(clamp(int(opacity * 255.0 + 0.5), 0, 255))
  requestRender()

proc setTheme*(palette: Palette) =
  ## Installs new colours; themeGen tells the render thread to rebuild its brushes.
  gState.palette = palette
  inc gState.themeGen
  requestRender()

proc setAlerts*(holdSecs: int, glow: bool) =
  ## Keyword alert behaviour: hold seconds for a highlighted headline (0 = off) and the edge-glow.
  gState.alertHoldMs = holdSecs.int64 * 1000
  gState.alertGlow = glow
  requestRender()

proc setPerformance*(maxFps: int, pauseOnHover, pauseOnFullscreen: bool) =
  ## Frame-rate cap (0 = display refresh rate) and the two pause options.
  gState.maxFps = maxFps
  gState.pauseOnHover = pauseOnHover
  gState.pauseOnFullscreen = pauseOnFullscreen
  if not pauseOnHover: gState.hoverPaused = false
  requestRender()

proc setScrollSpeed*(pxPerSec: int) =
  ## Scroll speed in pixels per second.
  gState.pxPerSec = pxPerSec.float

proc setShowAddedTime*(enabled, published: bool) =
  ## Shows/hides the "(time)" suffix (`published`: publish time instead of first-seen
  ## time). Re-measures only if something changed, since it changes the text widths.
  if gState.showAddedTime == enabled and gState.showPublishedTime == published: return
  gState.showAddedTime = enabled
  gState.showPublishedTime = published
  rebuildSegments(gState)

proc setRefreshInterval*(minutes: int) =
  ## (Re)starts the periodic refresh timer with the given interval.
  if gState.hwnd != HWND(0):
    discard KillTimer(gState.hwnd, TIMER_REFRESH)
    discard SetTimer(gState.hwnd, TIMER_REFRESH, UINT(minutes * 60_000), nil)

proc registerClasses*() =
  ## Registers the window classes of the ticker and its tooltip. No background brush:
  ## everything is painted by Direct2D.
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
  ## Creates the ticker and tooltip windows and starts the render thread; returns the
  ## ticker's handle. Height comes from the font (applyFont), width and position from
  ## the arguments.
  initLock(gSegLock)   # applyFont and WM_SIZE (sent inside CreateWindowExW) take it
  gRenderEvent = CreateEventW(nil, FALSE, FALSE, nil)   # auto-reset event, see requestRender
  # initial state before the window exists
  gState.fontFamily    = family
  gState.fontPointSize = pointSize
  gState.pxPerSec      = pxPerSec.float
  gState.alwaysOnTop   = alwaysOnTop
  gState.palette       = palette
  gState.pauseOnHover  = true
  gState.winW          = w
  gState.opacity       = uint8(clamp(int(opacity * 255.0 + 0.5), 0, 255))
  applyFont(gState)

  # frameless popup: hidden from the taskbar/Alt-Tab (TOOLWINDOW), never takes focus
  # (NOACTIVATE), no GDI surface (NOREDIRECTIONBITMAP: composed via DirectComposition)
  let exStyle = DWORD(WS_EX_TOPMOST or WS_EX_TOOLWINDOW or WS_EX_NOREDIRECTIONBITMAP or WS_EX_NOACTIVATE)
  result = CreateWindowExW(
    exStyle,
    TICKER_CLASS, "InfoDrift",
    DWORD(WS_POPUP or WS_VISIBLE),
    x, y, w, gState.winH,
    0, 0, GetModuleHandleW(nil), nil)

  if not alwaysOnTop:   # created topmost; drop that if the setting is off
    discard SetWindowPos(result, HWND_NOTOPMOST, 0, 0, 0, 0,
                          SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

  # tooltip window: created hidden, slightly transparent (alpha 230/255), shown by showTooltip
  gState.tipHwnd = CreateWindowExW(
    DWORD(WS_EX_TOPMOST or WS_EX_TOOLWINDOW or WS_EX_NOACTIVATE or WS_EX_LAYERED),
    TOOLTIP_CLASS, "",
    DWORD(WS_POPUP),
    0, 0, TooltipW.int32, TooltipH.int32,
    0, 0, GetModuleHandleW(nil), nil)
  discard SetLayeredWindowAttributes(gState.tipHwnd, COLORREF(0), 230'u8, LWA_ALPHA)

  gRenderRunning = true   # the render thread runs until this is cleared
  createThread(gRenderThread, renderLoop, result)
