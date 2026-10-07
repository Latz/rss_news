## The ticker window's message procedure: dragging, resizing, hover/tooltip
## dispatch, hamburger menu, and teardown.

import std/locks
import winim/lean
import winim/shell
import winsys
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
    var windowRect: RECT; discard GetWindowRect(hwnd, addr windowRect)
    gState.wndX = windowRect.left; gState.wndY = windowRect.top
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
    of TIMER_NOTICE:
      discard KillTimer(hwnd, TIMER_NOTICE)
      hideTooltip(gState)
    else: discard
    result = 0

  of WmFetchDone:
    if not gState.onFetchDone.isNil: gState.onFetchDone()
    result = 0

  of WmFeedLink:
    if not gState.onFeedLink.isNil: gState.onFeedLink()
    result = 0

  of WM_PAINT:
    discard ValidateRect(hwnd, nil)  # render thread owns all drawing
    result = 0

  of WM_LBUTTONDOWN:
    let mouseX = GET_X(lParam)
    let mouseY = GET_Y(lParam)
    gState.dragStartX = mouseX
    gState.dragStartY = mouseY
    gState.dragging   = false
    if mouseX < ResizeBorderPx:
      ReleaseCapture()
      discard SendMessageW(hwnd, WM_NCLBUTTONDOWN, WPARAM(HTLEFT), 0)
    elif mouseX >= gState.winW - ResizeBorderPx:
      ReleaseCapture()
      discard SendMessageW(hwnd, WM_NCLBUTTONDOWN, WPARAM(HTRIGHT), 0)
    else:
      SetCapture(hwnd)   # so a drag keeps receiving moves/button-up outside the window
      discard SetTimer(hwnd, TIMER_HOLD, HoldMs, nil)
    result = 0

  of WM_MOUSEMOVE:
    let mouseX = GET_X(lParam)
    let mouseY = GET_Y(lParam)
    if (wParam.int and MK_LBUTTON.int) != 0:
      if not gState.dragging:
        let deltaX = mouseX - gState.dragStartX
        let deltaY = mouseY - gState.dragStartY
        if abs(deltaX) > DragThresholdPx or abs(deltaY) > DragThresholdPx:
          gState.dragging = true
          discard KillTimer(hwnd, TIMER_HOLD)
          discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEALL))
          setHover(gState, "")
          hideTooltip(gState)
          requestRender()
      if gState.dragging:
        # Moved by hand under mouse capture rather than via the system's modal
        # move loop, whose lost button-up / mouse-leave messages froze the ticker.
        var cursorPos: POINT
        discard GetCursorPos(addr cursorPos)
        discard SetWindowPos(hwnd, HWND(0), cursorPos.x - gState.dragStartX,
                             cursorPos.y - gState.dragStartY, 0, 0,
                             SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE)
    else:
      trackMouseLeave(hwnd)

      var newKey = ""
      if mouseX >= gState.winH and mouseX < gState.winW - HorizPadPx:
        let segIndex = segmentIndexAt(gState.segments, gState.totalWidth,
                                 gState.scrollXf.int, mouseX.int - HorizPadPx)
        if segIndex >= 0 and gState.segments[segIndex].headline.title.len > 0:
          newKey = gState.segments[segIndex].key
          var screenPos = POINT(x: mouseX, y: mouseY)
          ClientToScreen(hwnd, addr screenPos)
          if newKey != gState.hoveredKey:
            showTooltip(gState, gState.segments[segIndex].headline.summary, screenPos.x, screenPos.y)
          else:
            moveTooltip(gState, screenPos.x, screenPos.y)
        else:
          hideTooltip(gState)
      else:
        hideTooltip(gState)

      setHover(gState, newKey)

      if mouseX < ResizeBorderPx or mouseX >= gState.winW - ResizeBorderPx:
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

  of WM_CONTEXTMENU:
    # Sent for a right-click anywhere on the window, and also for the
    # keyboard context-menu key / Shift+F10 (then x/y arrive as -1,-1) --
    # unlike WM_LBUTTONUP's hamburger-only zone, this works anywhere on the
    # ticker, restoring the conventional right-click-for-menu gesture.
    if not gState.onHamburger.isNil:
      var menuX = GET_X(lParam)
      var menuY = GET_Y(lParam)
      if menuX == -1 and menuY == -1:
        menuX = gState.wndX; menuY = gState.wndY
      gState.onHamburger(menuX, menuY)
    result = 0

  of WM_LBUTTONUP:
    discard KillTimer(hwnd, TIMER_HOLD)
    let wasDragging = gState.dragging
    gState.dragging = false
    if GetCapture() == hwnd: ReleaseCapture()
    if not wasDragging:
      let mouseX = GET_X(lParam)
      let hamburgerWidth = gState.winH
      if gState.hovering and mouseX < hamburgerWidth:
        if not gState.onHamburger.isNil:
          var screenPos = POINT(x: mouseX, y: GET_Y(lParam))
          ClientToScreen(hwnd, addr screenPos)
          gState.onHamburger(screenPos.x, screenPos.y)
      elif mouseX >= HorizPadPx and mouseX < gState.winW - HorizPadPx:
        let segIndex = segmentIndexAt(gState.segments, gState.totalWidth,
                                 gState.scrollXf.int, mouseX.int - HorizPadPx)
        if segIndex >= 0 and gState.segments[segIndex].headline.link.len > 0:
          discard ShellExecuteW(HWND(0), newWideCString("open"),
                                 newWideCString(gState.segments[segIndex].headline.link),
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
    trackMouseLeave(hwnd)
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

  of WM_DESTROY:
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
