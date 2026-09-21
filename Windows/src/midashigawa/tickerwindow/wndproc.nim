## The ticker window's message procedure: dragging, resizing, hover/tooltip
## dispatch, hamburger menu, and teardown.

import std/locks
import winim/lean
import winim/shell
import ./state
import ./fonts
import ./tooltip
import ../tickerlayout

const
  WM_WTSSESSION_CHANGE = 0x02B1
  WTS_SESSION_LOCK     = 7
  WTS_SESSION_UNLOCK   = 8
  NOTIFY_FOR_THIS_SESSION = 0

proc WTSRegisterSessionNotification(h: HWND, flags: DWORD): WINBOOL
  {.stdcall, dynlib: "wtsapi32.dll", importc.}
proc WTSUnRegisterSessionNotification(h: HWND): WINBOOL
  {.stdcall, dynlib: "wtsapi32.dll", importc.}

proc tickerWndProc*(hwnd: HWND, msg: UINT, wParam: WPARAM,
                    lParam: LPARAM): LRESULT {.stdcall.} =
  case msg

  of WM_CREATE:
    gState.hwnd = hwnd
    var rc: RECT; discard GetWindowRect(hwnd, addr rc)
    gState.wndX = rc.left; gState.wndY = rc.top
    discard WTSRegisterSessionNotification(hwnd, NOTIFY_FOR_THIS_SESSION)
    result = 0

  of WM_WTSSESSION_CHANGE:
    # nothing is visible while the session is locked: don't render at 60 fps for nobody
    if wParam == WTS_SESSION_LOCK: gRenderPaused = true
    elif wParam == WTS_SESSION_UNLOCK:
      gRenderPaused = false
      requestRender()
    result = 0

  of WM_MOVE:
    gState.wndX = GET_X(lParam)
    gState.wndY = GET_Y(lParam)
    result = 0

  of WM_TIMER:
    case wParam.int
    of TIMER_REFRESH:
      if not gState.onRefreshTimer.isNil: gState.onRefreshTimer()
    of TIMER_HOLD:
      discard KillTimer(hwnd, TIMER_HOLD)
      discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEALL))
    else: discard
    result = 0

  of WM_FETCHDONE:
    if not gState.onFetchDone.isNil: gState.onFetchDone()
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
    else:
      SetCapture(hwnd)   # so a drag keeps receiving moves/button-up outside the window
      discard SetTimer(hwnd, TIMER_HOLD, HoldMs, nil)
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
          discard KillTimer(hwnd, TIMER_HOLD)
          discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEALL))
          setHover(gState, "")
          hideTooltip(gState)
          requestRender()
      if gState.dragging:
        # Moved by hand under mouse capture rather than via the system's modal
        # move loop, whose lost button-up / mouse-leave messages froze the ticker.
        var pt: POINT
        discard GetCursorPos(addr pt)
        discard SetWindowPos(hwnd, HWND(0), pt.x - gState.dragStartX,
                             pt.y - gState.dragStartY, 0, 0,
                             SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE)
    else:
      var tme: TTRACKMOUSEEVENT
      tme.cbSize    = DWORD(sizeof(TTRACKMOUSEEVENT))
      tme.dwFlags   = TME_LEAVE
      tme.hwndTrack = hwnd
      discard TrackMouseEvent(addr tme)

      var newKey = ""
      if x >= gState.winH and x < gState.winW - HorizPadPx:
        let idx = segmentIndexAt(gState.segments, gState.totalWidth,
                                 gState.scrollXf.int, x.int - HorizPadPx)
        if idx >= 0 and gState.segments[idx].headline.title.len > 0:
          newKey = gState.segments[idx].key
          var pt = POINT(x: x, y: y)
          ClientToScreen(hwnd, addr pt)
          if newKey != gState.hoveredKey:
            showTooltip(gState, gState.segments[idx].headline.summary, pt.x, pt.y)
          else:
            moveTooltip(gState, pt.x, pt.y)
        else:
          hideTooltip(gState)
      else:
        hideTooltip(gState)

      setHover(gState, newKey)

      if x < ResizeBorderPx or x >= gState.winW - ResizeBorderPx:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEWE))
      elif newKey.len > 0:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_HAND))
      else:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_ARROW))

    if not gState.hovering:
      gState.hovering = true
      requestRender()
    result = 0

  of WM_MOUSELEAVE:
    gState.hovering = false
    setHover(gState, "")
    hideTooltip(gState)
    requestRender()
    result = 0

  of WM_LBUTTONUP:
    discard KillTimer(hwnd, TIMER_HOLD)
    let wasDragging = gState.dragging
    gState.dragging = false
    if GetCapture() == hwnd: ReleaseCapture()
    if not wasDragging:
      let x   = GET_X(lParam)
      let hbW = gState.winH
      if gState.hovering and x < hbW:
        if not gState.onHamburger.isNil:
          var pt = POINT(x: x, y: GET_Y(lParam))
          ClientToScreen(hwnd, addr pt)
          gState.onHamburger(pt.x, pt.y)
      elif x >= HorizPadPx and x < gState.winW - HorizPadPx:
        let idx = segmentIndexAt(gState.segments, gState.totalWidth,
                                 gState.scrollXf.int, x.int - HorizPadPx)
        if idx >= 0 and gState.segments[idx].headline.link.len > 0:
          discard ShellExecuteW(HWND(0), newWideCString("open"),
                                 newWideCString(gState.segments[idx].headline.link),
                                 nil, nil, SW_SHOWNORMAL)
    else:
      requestRender()
      if not gState.onGeomChanged.isNil: gState.onGeomChanged()
    result = 0

  of WM_CAPTURECHANGED:
    # capture stolen mid-drag (alt-tab, another window): end the drag cleanly
    if gState.dragging:
      gState.dragging = false
      requestRender()
      if not gState.onGeomChanged.isNil: gState.onGeomChanged()
    result = 0

  of WM_SETCURSOR:
    if gState.dragging:
      discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEALL))
    result = 1

  of WM_SETTINGCHANGE:
    if not gState.onSettingChange.isNil: gState.onSettingChange()
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_THEMECHANGED:
    requestRender()
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_EXITSIZEMOVE:
    gState.dragging = false
    gState.hovering = false
    setHover(gState, "")
    hideTooltip(gState)
    # The modal move loop's mouse capture swallows the pending WM_MOUSELEAVE;
    # re-arm it (posts immediately if the cursor is already outside).
    var tme: TTRACKMOUSEEVENT
    tme.cbSize    = DWORD(sizeof(TTRACKMOUSEEVENT))
    tme.dwFlags   = TME_LEAVE
    tme.hwndTrack = hwnd
    discard TrackMouseEvent(addr tme)
    requestRender()
    if not gState.onGeomChanged.isNil: gState.onGeomChanged()
    result = 0

  of WM_SIZE:
    acquire(gSegLock)   # the render thread resizes its swapchain from these
    gState.winW = LOWORD(lParam).int32
    gState.winH = HIWORD(lParam).int32
    release(gSegLock)
    requestRender()
    result = 0

  of WM_COMMAND:
    let id = LOWORD(wParam).int
    case id
    of 1001:
      if not gState.onRefresh.isNil:   gState.onRefresh()
    of 1002:
      if not gState.onToggleTop.isNil: gState.onToggleTop()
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
    requestRender()   # an idle render thread is blocked in WaitForSingleObject
    joinThread(gRenderThread)
    discard CloseHandle(gRenderEvent)
    gRenderEvent = 0
    discard KillTimer(hwnd, TIMER_REFRESH)
    discard WTSUnRegisterSessionNotification(hwnd)
    if gState.tipHwnd != HWND(0):
      discard DestroyWindow(gState.tipHwnd)
    freeFonts(gState)
    if gState.hFont != HFONT(0): discard DeleteObject(cast[HGDIOBJ](gState.hFont))
    PostQuitMessage(0)
    result = 0

  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)
