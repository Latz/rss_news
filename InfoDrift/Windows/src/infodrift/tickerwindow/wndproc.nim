## The ticker window's message procedure: dragging, resizing, hover/tooltip
## dispatch, hamburger menu, and teardown.

import std/locks
import winim/lean
import winim/shell
import ./state
import ./fonts
import ./tooltip
import ../tickerlayout
import ../config/readlaterstore
import ../dialogs/popupmenu

const
  # session lock/unlock notifications (not declared by winim)
  WM_WTSSESSION_CHANGE = 0x02B1   # message; wParam says what happened
  WTS_SESSION_LOCK     = 7
  WTS_SESSION_UNLOCK   = 8
  NOTIFY_FOR_THIS_SESSION = 0     # only this session's events, not all sessions

# wtsapi32: subscribe the window to WM_WTSSESSION_CHANGE
proc WTSRegisterSessionNotification(h: HWND, flags: DWORD): WINBOOL
  {.stdcall, dynlib: "wtsapi32.dll", importc.}
proc WTSUnRegisterSessionNotification(h: HWND): WINBOOL
  {.stdcall, dynlib: "wtsapi32.dll", importc.}

proc openLink(link: string) =
  ## Opens a URL in the default browser.
  discard ShellExecuteW(HWND(0), newWideCString("open"), newWideCString(link),
                        nil, nil, SW_SHOWNORMAL)

proc headlineAt(mouseX: int32): int =
  ## Index of the segment under client x (not over the hamburger square or the
  ## padding), or -1. Accounts for the current scroll offset.
  if mouseX < gState.winH or mouseX >= gState.winW - HorizPadPx: return -1
  let segIndex = segmentIndexAt(gState.segments, gState.totalWidth,
                                gState.scrollXf.int, mouseX.int - HorizPadPx)
  if segIndex >= 0 and gState.segments[segIndex].headline.title.len > 0: segIndex else: -1

proc showHeadlineMenu(hwnd: HWND, segIndex: int, screenX, screenY: int32) =
  ## Right-click menu of a headline: save to the read-later list, or open it.
  let headline = gState.segments[segIndex].headline
  case chooseHeadlineAction(hwnd, screenX, screenY)
  of haSaveLater:
    if addReadLater(headline.title, headline.link, headline.feedTitle):
      acquire(gSegLock)   # the render thread reads these
      gState.pulseKey     = gState.segments[segIndex].key
      gState.pulseUntilMs = GetTickCount64() + PulseMs
      release(gSegLock)
      requestRender()
    else:
      logError("could not write " & readLaterFile())
  of haOpenInBrowser:
    if headline.link.len > 0: openLink(headline.link)
  of haNone: discard

proc tickerWndProc*(hwnd: HWND, msg: UINT, wParam: WPARAM,
                    lParam: LPARAM): LRESULT {.stdcall.} =
  ## Window procedure of the ticker. Drawing happens on the render thread, so this
  ## mostly tracks input (drag, resize, hover, clicks) in gState and forwards
  ## events to the callbacks set by the app.
  case msg

  of WM_CREATE:
    # remember the window and its initial position; subscribe to session lock events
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

  of WM_MOVE:   # cache the screen position (used to place the tooltip)
    gState.wndX = GET_X(lParam)
    gState.wndY = GET_Y(lParam)
    result = 0

  of WM_TIMER:
    case wParam.int
    of TIMER_REFRESH:   # scheduler heartbeat: the app decides which feeds are due
      if not gState.onRefreshTimer.isNil: gState.onRefreshTimer()
    of TIMER_HOLD:   # button held long enough: show the move cursor before any movement
      discard KillTimer(hwnd, TIMER_HOLD)
      discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEALL))
    else: discard
    result = 0

  of WM_FETCHDONE:   # posted by the fetch thread when results are ready
    if not gState.onFetchDone.isNil: gState.onFetchDone()
    result = 0

  of WM_PAINT:
    discard ValidateRect(hwnd, nil)  # render thread owns all drawing
    result = 0

  of WM_LBUTTONDOWN:
    # press on the left/right edge starts a resize; anywhere else arms a possible drag
    # (it only becomes one after DragThresholdPx of movement, otherwise it is a click)
    let mouseX = GET_X(lParam)
    let mouseY = GET_Y(lParam)
    gState.dragStartX = mouseX
    gState.dragStartY = mouseY
    gState.dragging   = false
    if mouseX < ResizeBorderPx:   # hand over to the system's resize loop (left edge)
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
    # two modes: button held (drag) or plain hover
    let mouseX = GET_X(lParam)
    let mouseY = GET_Y(lParam)
    if (wParam.int and MK_LBUTTON.int) != 0:
      # start dragging once the cursor moved far enough from the press position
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
      # hover: ask for WM_MOUSELEAVE when the cursor leaves the window
      var trackEvent: TTRACKMOUSEEVENT
      trackEvent.cbSize    = DWORD(sizeof(TTRACKMOUSEEVENT))
      trackEvent.dwFlags   = TME_LEAVE
      trackEvent.hwndTrack = hwnd
      discard TrackMouseEvent(addr trackEvent)

      # find the headline under the cursor (not over the hamburger square or the padding)
      # and show, move or hide the tooltip accordingly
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

      # cursor: resize arrows at the edges, hand over a headline, else arrow
      if mouseX < ResizeBorderPx or mouseX >= gState.winW - ResizeBorderPx:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEWE))
      elif newKey.len > 0:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_HAND))
      else:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_ARROW))

    if not gState.hovering:   # first move inside the window: redraw with hover decorations
      gState.hovering = true
      requestRender()
    result = 0

  of WM_MOUSELEAVE:   # cursor left the window: clear hover state and tooltip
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
    # (lParam is in screen coordinates.) Over a headline: the Read Later menu.
    var menuX = GET_X(lParam)
    var menuY = GET_Y(lParam)
    let fromKeyboard = menuX == -1 and menuY == -1
    var segIndex = -1
    if not fromKeyboard:
      var clientPos = POINT(x: menuX, y: menuY)
      ScreenToClient(hwnd, addr clientPos)
      segIndex = headlineAt(clientPos.x)
    if segIndex >= 0:
      showHeadlineMenu(hwnd, segIndex, menuX, menuY)
    elif not gState.onHamburger.isNil:
      if fromKeyboard:
        menuX = gState.wndX; menuY = gState.wndY
      gState.onHamburger(menuX, menuY)
    result = 0

  of WM_LBUTTONUP:
    # a release after a drag just ends it; otherwise it is a click: on the hamburger
    # square open the menu, on a headline open its link in the default browser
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
          openLink(gState.segments[segIndex].headline.link)
    else:   # drag finished: redraw without the border, let the app save the position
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

  of WM_SETCURSOR:   # we set the cursor ourselves in WM_MOUSEMOVE; result 1 = "handled"
    if gState.dragging:
      discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEALL))
    result = 1

  of WM_SETTINGCHANGE:   # system settings changed, e.g. Windows light/dark mode
    if not gState.onSettingChange.isNil: gState.onSettingChange()
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_THEMECHANGED:   # redraw so colours follow
    requestRender()
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_EXITSIZEMOVE:   # the system's resize loop ended (edge resize): reset state, save geometry
    gState.dragging = false
    gState.hovering = false
    setHover(gState, "")
    hideTooltip(gState)
    # The modal move loop's mouse capture swallows the pending WM_MOUSELEAVE;
    # re-arm it (posts immediately if the cursor is already outside).
    var trackEvent: TTRACKMOUSEEVENT
    trackEvent.cbSize    = DWORD(sizeof(TTRACKMOUSEEVENT))
    trackEvent.dwFlags   = TME_LEAVE
    trackEvent.hwndTrack = hwnd
    discard TrackMouseEvent(addr trackEvent)
    requestRender()
    if not gState.onGeomChanged.isNil: gState.onGeomChanged()
    result = 0

  of WM_SIZE:   # new client size (also sent during creation)
    acquire(gSegLock)   # the render thread resizes its swapchain from these
    gState.winW = LOWORD(lParam).int32
    gState.winH = HIWORD(lParam).int32
    release(gSegLock)
    requestRender()
    result = 0

  of WM_COMMAND:
    # Fallback for menu commands. In practice infodrift.nim's message loop handles
    # them first and these callbacks stay unset. NB: the numbers here are not the same
    # as IDM_* in popupmenu.nim (1005 is "Debug" there, "Quit" is 1006).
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
    # teardown order: stop and join the render thread first, then free what it used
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
    PostQuitMessage(0)   # ends the message loop, i.e. the app
    result = 0

  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)
