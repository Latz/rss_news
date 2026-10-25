## The tooltip popup window shown on headline hover.

import std/locks
import winim/lean
import ./state

var tipSummary {.global.}: string   # text currently shown; read by WM_PAINT

# Window procedure of the tooltip popup: paints a dark box with a blue 1px border
# and the wrapped summary text; mouse-transparent so it never steals hover.
proc tipWndProc*(hwnd: HWND, msg: UINT, wParam: WPARAM,
                lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_PAINT:
    # background, then the border as four 1px filled rects
    var ps: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr ps)
    var clientRect: RECT
    GetClientRect(hwnd, addr clientRect)
    let bgBrush = CreateSolidBrush(RGB(20, 20, 30))
    FillRect(hdc, addr clientRect, bgBrush)
    discard DeleteObject(cast[HGDIOBJ](bgBrush))
    let borderBrush = CreateSolidBrush(RGB(64, 156, 255))
    var topEdge = RECT(left:0, top:0, right:clientRect.right, bottom:1)
    var bottomEdge = RECT(left:0, top:clientRect.bottom-1, right:clientRect.right, bottom:clientRect.bottom)
    var leftEdge = RECT(left:0, top:0, right:1, bottom:clientRect.bottom)
    var rightEdge = RECT(left:clientRect.right-1, top:0, right:clientRect.right, bottom:clientRect.bottom)
    FillRect(hdc, addr topEdge, borderBrush); FillRect(hdc, addr bottomEdge, borderBrush)
    FillRect(hdc, addr leftEdge, borderBrush); FillRect(hdc, addr rightEdge, borderBrush)
    discard DeleteObject(cast[HGDIOBJ](borderBrush))
    # text: light, word-wrapped inside a 6px padding, in the shared GDI tooltip font
    discard SetBkMode(hdc, TRANSPARENT)
    discard SetTextColor(hdc, RGB(240, 240, 240))
    discard SelectObject(hdc, cast[HGDIOBJ](gState.hFont))
    var textRect = RECT(left:6, top:6, right:clientRect.right-6, bottom:clientRect.bottom-6)
    if tipSummary.len > 0:
      discard DrawTextW(hdc, newWideCString(tipSummary), -1, addr textRect,
                         DT_LEFT or DT_TOP or DT_WORDBREAK)
    EndPaint(hwnd, addr ps)
    result = 0
  of WM_NCHITTEST:
    result = HTTRANSPARENT   # clicks and hover fall through to the window below
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc tooltipPos(state: TickerState, desiredX, tipHeight: int32): tuple[x, y: int32] =
  ## Keeps the tooltip inside the ticker's monitor work area: flips
  ## above/below the ticker if the default side would run off-screen.
  var monitorInfo: MONITORINFO
  monitorInfo.cbSize = sizeof(MONITORINFO).DWORD
  discard GetMonitorInfoW(MonitorFromWindow(state.hwnd, MONITOR_DEFAULTTONEAREST), addr monitorInfo)
  let workArea = monitorInfo.rcWork
  let yBelow = state.wndY + state.winH + TooltipOffsetY
  let yAbove = state.wndY - TooltipOffsetY - tipHeight
  result.y =
    if yBelow + tipHeight <= workArea.bottom: yBelow
    elif yAbove >= workArea.top: yAbove
    else: clamp(yBelow, workArea.top, workArea.bottom - tipHeight)  # ponytail: screen too short for either side, clamp as last resort
  result.x = clamp(desiredX + TooltipOffsetX, workArea.left, workArea.right - TooltipW)

proc showTooltip*(s: var TickerState, summary: string, x, y: int32) =
  ## Sizes the popup to the wrapped text (within TooltipMinH..TooltipH), places it
  ## near x and shows it without taking focus. `y` is unused: the vertical position
  ## comes from the ticker window.
  if s.tipHwnd == HWND(0): return
  tipSummary = summary
  # measure the wrapped text height with DT_CALCRECT (nothing is drawn)
  let hdc = GetDC(s.tipHwnd)
  let prevFont = SelectObject(hdc, cast[HGDIOBJ](s.hFont))
  var measureRect = RECT(left:0, top:0, right: TooltipW - 12, bottom: 10000)
  let summaryWide = newWideCString(summary)
  discard DrawTextW(hdc, summaryWide, -1, addr measureRect,
                    DT_LEFT or DT_TOP or DT_WORDBREAK or DT_CALCRECT)
  discard SelectObject(hdc, prevFont)
  discard ReleaseDC(s.tipHwnd, hdc)
  let tipHeight = clamp(measureRect.bottom + 12, TooltipMinH, TooltipH)   # +12 = 2 x 6px padding
  s.tipH = tipHeight.int32
  let (tooltipX, tooltipY) = tooltipPos(s, x, s.tipH)
  discard SetWindowPos(s.tipHwnd, HWND_TOPMOST, tooltipX, tooltipY,
                        TooltipW.int32, tipHeight.int32, SWP_NOACTIVATE or SWP_SHOWWINDOW)
  discard InvalidateRect(s.tipHwnd, nil, TRUE)

proc hideTooltip*(s: var TickerState) =
  ## Hides the popup (no-op if it doesn't exist).
  if s.tipHwnd != HWND(0):
    discard ShowWindow(s.tipHwnd, SW_HIDE)

proc moveTooltip*(s: TickerState, x, y: int32) =
  ## Follows the cursor over the same headline without re-measuring/repainting.
  if s.tipHwnd != HWND(0):
    let (tooltipX, tooltipY) = tooltipPos(s, x, s.tipH)
    discard SetWindowPos(s.tipHwnd, HWND(0), tooltipX, tooltipY,
                          0, 0, SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE)

proc setHover*(s: var TickerState, key: string) =
  ## The render thread reads hoveredKey while drawing -- swap it under
  ## gSegLock so the old string buffer is never freed mid-read.
  if key == s.hoveredKey and s.hoverPaused == (key.len > 0 and s.pauseOnHover): return
  acquire(gSegLock)
  s.hoveredKey  = key
  s.hoverPaused = key.len > 0 and s.pauseOnHover
  release(gSegLock)
  requestRender()
