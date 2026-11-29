## The tooltip popup window shown on headline hover.

import std/locks
import winim/lean
import winsys
import ./state

var tipSummary {.global.}: string

proc tipWndProc*(hwnd: HWND, msg: UINT, wParam: WPARAM,
                lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr paintStruct)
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
    discard SetBkMode(hdc, TRANSPARENT)
    discard SetTextColor(hdc, RGB(240, 240, 240))
    discard SelectObject(hdc, cast[HGDIOBJ](gState.hFont))
    var textRect = RECT(left:6, top:6, right:clientRect.right-6, bottom:clientRect.bottom-6)
    if tipSummary.len > 0:
      discard DrawTextW(hdc, newWideCString(tipSummary), -1, addr textRect,
                         DT_LEFT or DT_TOP or DT_WORDBREAK)
    EndPaint(hwnd, addr paintStruct)
    result = 0
  of WM_NCHITTEST:
    result = HTTRANSPARENT
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc tooltipPos(state: TickerState, desiredX, tipHeight: int32): tuple[x, y: int32] =
  ## Keeps the tooltip inside the ticker's monitor work area: flips
  ## above/below the ticker if the default side would run off-screen.
  var workArea: RECT
  discard workAreaOf(state.hwnd, workArea)
  let yBelow = state.wndY + state.winH + TooltipOffsetY
  let yAbove = state.wndY - TooltipOffsetY - tipHeight
  result.y =
    if yBelow + tipHeight <= workArea.bottom: yBelow
    elif yAbove >= workArea.top: yAbove
    else: clamp(yBelow, workArea.top, workArea.bottom - tipHeight)  # ponytail: screen too short for either side, clamp as last resort
  result.x = clamp(desiredX + TooltipOffsetX, workArea.left, workArea.right - TooltipW)

proc showTooltip*(state: var TickerState, text: string, x, y: int32) =
  ## `text` is the headline's summary; the feed source (daemon / own fetch) is appended as a last line.
  if state.tipHwnd == HWND(0): return
  let summary = if state.feedSource.len > 0: text & "\r\n\r\n" & state.feedSource else: text
  tipSummary = summary
  let hdc = GetDC(state.tipHwnd)
  let prevFont = SelectObject(hdc, cast[HGDIOBJ](state.hFont))
  var measureRect = RECT(left:0, top:0, right: TooltipW - 12, bottom: 10000)
  let summaryWide = newWideCString(summary)
  discard DrawTextW(hdc, summaryWide, -1, addr measureRect,
                    DT_LEFT or DT_TOP or DT_WORDBREAK or DT_CALCRECT)
  discard SelectObject(hdc, prevFont)
  discard ReleaseDC(state.tipHwnd, hdc)
  let tipHeight = clamp(measureRect.bottom + 12, TooltipMinH, TooltipH)
  state.tipH = tipHeight.int32
  let (tooltipX, tooltipY) = tooltipPos(state, x, state.tipH)
  discard SetWindowPos(state.tipHwnd, HWND_TOPMOST, tooltipX, tooltipY,
                        TooltipW.int32, tipHeight.int32, SWP_NOACTIVATE or SWP_SHOWWINDOW)
  discard InvalidateRect(state.tipHwnd, nil, TRUE)

proc showNotice*(state: var TickerState, text: string) =
  ## A short, non-modal message (the feed source changed): the tooltip window under the ticker for a few seconds.
  if state.tipHwnd == HWND(0) or state.hwnd == HWND(0): return
  let saved = state.feedSource
  state.feedSource = ""
  showTooltip(state, text, state.wndX, state.wndY)
  state.feedSource = saved
  discard SetTimer(state.hwnd, TIMER_NOTICE, 6000, nil)

proc hideTooltip*(state: var TickerState) =
  if state.tipHwnd != HWND(0):
    discard ShowWindow(state.tipHwnd, SW_HIDE)

proc moveTooltip*(state: TickerState, x, y: int32) =
  ## Follows the cursor over the same headline without re-measuring/repainting.
  discard y
  if state.tipHwnd != HWND(0):
    let (tooltipX, tooltipY) = tooltipPos(state, x, state.tipH)
    discard SetWindowPos(state.tipHwnd, HWND(0), tooltipX, tooltipY,
                          0, 0, SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE)

proc setHover*(state: var TickerState, key: string) =
  ## The render thread reads hoveredKey while drawing -- swap it under
  ## gSegLock so the old string buffer is never freed mid-read.
  if key == state.hoveredKey and state.hoverPaused == (key.len > 0 and state.pauseOnHover): return
  acquire(gSegLock)
  state.hoveredKey  = key
  state.hoverPaused = key.len > 0 and state.pauseOnHover
  release(gSegLock)
  requestRender()
