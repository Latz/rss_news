## The few window-system calls `host.nim` and the downloader need, for both platforms: wake the UI thread from a
## worker thread (`postToWindow`), one-shot / repeating timers on the main window, and the window-message names.
## Windows: PostMessage / SetTimer on the HWND. Linux (Wayland, Qt): the program's window installs the hooks below; a
## posted message arrives as `handleMessage(msg, 0)` on the UI thread, a timer as `handleMessage(WM_TIMER, id)`.
when defined(windows):
  import winim/lean
  export HWND, UINT, WPARAM, LPARAM, WM_APP, WM_TIMER

  proc postToWindow*(hwnd: int, msg: uint32) {.nimcall, gcsafe.} =
    ## Any thread.
    discard PostMessageW(HWND(hwnd), UINT(msg), 0, 0)
  proc startTimer*(hwnd: HWND, id, milliseconds: int) = discard SetTimer(hwnd, UINT_PTR(id), UINT(milliseconds), nil)
  proc stopTimer*(hwnd: HWND, id: int) = discard KillTimer(hwnd, UINT_PTR(id))
else:
  type
    HWND* = int        ## the window (the Qt glue's window number)
    UINT* = uint32
    WPARAM* = uint
    LPARAM* = int

  const
    WM_APP* = 0x8000
    WM_TIMER* = 0x0113

  var
    postHook*: proc (hwnd: int, msg: uint32) {.nimcall, gcsafe.}   ## thread safe (a posted Qt event)
    timerHook*: proc (hwnd: HWND, id, milliseconds: int) {.nimcall.}  ## repeating, like SetTimer; again = restart
    killTimerHook*: proc (hwnd: HWND, id: int) {.nimcall.}

  proc postToWindow*(hwnd: int, msg: uint32) {.nimcall, gcsafe.} =
    ## Any thread.
    {.cast(gcsafe).}:
      if postHook != nil: postHook(hwnd, msg)
  proc startTimer*(hwnd: HWND, id, milliseconds: int) =
    if timerHook != nil: timerHook(hwnd, id, milliseconds)
  proc stopTimer*(hwnd: HWND, id: int) =
    if killTimerHook != nil: killTimerHook(hwnd, id)
