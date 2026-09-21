## The tooltip popup window shown on headline hover.

import std/locks
import winim/lean
import ./state

var tipSummary {.global.}: string

proc tipWndProc*(hwnd: HWND, msg: UINT, wParam: WPARAM,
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

proc tooltipPos(s: TickerState, x, h: int32): tuple[x, y: int32] =
  ## Keeps the tooltip inside the ticker's monitor work area: flips
  ## above/below the ticker if the default side would run off-screen.
  var mi: MONITORINFO
  mi.cbSize = sizeof(MONITORINFO).DWORD
  discard GetMonitorInfoW(MonitorFromWindow(s.hwnd, MONITOR_DEFAULTTONEAREST), addr mi)
  let wa = mi.rcWork
  let yBelow = s.wndY + s.winH + TooltipOffsetY
  let yAbove = s.wndY - TooltipOffsetY - h
  result.y =
    if yBelow + h <= wa.bottom: yBelow
    elif yAbove >= wa.top: yAbove
    else: clamp(yBelow, wa.top, wa.bottom - h)  # ponytail: screen too short for either side, clamp as last resort
  result.x = clamp(x + TooltipOffsetX, wa.left, wa.right - TooltipW)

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
  s.tipH = h.int32
  let (tx, ty) = tooltipPos(s, x, s.tipH)
  discard SetWindowPos(s.tipHwnd, HWND_TOPMOST, tx, ty,
                        TooltipW.int32, h.int32, SWP_NOACTIVATE or SWP_SHOWWINDOW)
  discard InvalidateRect(s.tipHwnd, nil, TRUE)

proc hideTooltip*(s: var TickerState) =
  if s.tipHwnd != HWND(0):
    discard ShowWindow(s.tipHwnd, SW_HIDE)

proc moveTooltip*(s: TickerState, x, y: int32) =
  ## Follows the cursor over the same headline without re-measuring/repainting.
  if s.tipHwnd != HWND(0):
    let (tx, ty) = tooltipPos(s, x, s.tipH)
    discard SetWindowPos(s.tipHwnd, HWND(0), tx, ty,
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
