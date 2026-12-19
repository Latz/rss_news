## Windows side of the platform interface that common/src/app.nim imports by name:
## window handle, repaint, UI-thread messages, timers, shell/clipboard and a few process helpers.
import std/[os, strutils]
import winim/lean
import types, uitypes, gfx

const DefaultFont* = "Cascadia Mono"

var hwnd*: HWND

proc invalidate*() = InvalidateRect(hwnd, nil, 0)

proc titleBar*(dark: bool, rgb: uint32) =
  ## Dark or light title bar, caption colour `rgb` (0xRRGGBB, Windows 11 only); as FeedMatrix's win.titleBar.
  let dwmapi = LoadLibraryA("dwmapi.dll")
  if dwmapi == 0 or hwnd == 0: return
  let setWindowAttribute = cast[proc(window: HWND, attribute: DWORD, value: pointer, valueSize: DWORD): int32 {.stdcall.}](GetProcAddress(dwmapi, "DwmSetWindowAttribute"))
  if setWindowAttribute == nil: return
  var isDark = int32(ord(dark))
  discard setWindowAttribute(hwnd, 20, addr isDark, 4)
  var caption = int32((rgb and 0xff) shl 16 or (rgb and 0xff00) or (rgb shr 16 and 0xff))   # BGR
  discard setWindowAttribute(hwnd, 35, addr caption, 4)
  let active = WPARAM(ord(GetForegroundWindow() == hwnd))   # Windows 10 repaints the caption only on an activation change
  discard SendMessage(hwnd, WM_NCACTIVATE, WPARAM(1) - active, 0)
  discard SendMessage(hwnd, WM_NCACTIVATE, active, 0)

proc postUi*(message: UiMsg) =
  ## Callable from any thread.
  {.cast(gcsafe).}:
    discard PostMessage(hwnd, UINT(WM_APP + 1 + ord(message)), 0, 0)

proc uiMsgOf*(windowMessage: UINT): int = int(windowMessage) - WM_APP - 1     ## index into UiMsg, or out of range

proc uiNotify*(target: int, msg: uint32) {.nimcall, gcsafe.} =
  discard target
  postUi(UiMsg(msg))

proc setTimer*(id, milliseconds: int) = SetTimer(hwnd, UINT_PTR(id), UINT(milliseconds), nil)
proc killTimer*(id: int) = KillTimer(hwnd, UINT_PTR(id))
proc quitApp*() = DestroyWindow(hwnd)

proc shellExecW(h: HWND, operation, file, params, dir: ptr uint16, show: int32): pointer {.stdcall, dynlib: "shell32", importc: "ShellExecuteW".}

proc openUrl*(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):
    var operation = toW("open")
    var wide = toW(url)
    discard shellExecW(0, addr operation[0], addr wide[0], nil, nil, 1)

proc toClipboard*(text: string) =
  var w = toW(text)
  if OpenClipboard(hwnd) == 0: return
  EmptyClipboard()
  let h = GlobalAlloc(GMEM_MOVEABLE, w.len * 2)
  if h != 0:
    let locked = GlobalLock(h)
    copyMem(locked, addr w[0], w.len * 2)
    GlobalUnlock(h)
    SetClipboardData(CF_UNICODETEXT, h)
  CloseClipboard()

proc ctrlDown*(): bool = (GetKeyState(VK_CONTROL) and 0x8000) != 0
proc shiftDown*(): bool = (GetKeyState(VK_SHIFT) and 0x8000) != 0

proc trimMemory*() =
  ## Give the idle working set back once a fetch round has settled.
  discard SetProcessWorkingSetSize(GetCurrentProcess(), cast[SIZE_T](-1), cast[SIZE_T](-1))

proc sinceStartMs*(): int64 =
  ## ms since process creation (startup profiling with --timing)
  var creation, exited, k, url, n: FILETIME
  GetProcessTimes(GetCurrentProcess(), addr creation, addr exited, addr k, addr url)
  GetSystemTimeAsFileTime(addr n)
  let t0 = (uint64(creation.dwHighDateTime) shl 32) or uint64(creation.dwLowDateTime)
  let t1 = (uint64(n.dwHighDateTime) shl 32) or uint64(n.dwLowDateTime)
  int64((t1 - t0) div 10000)

proc clientSize*(): (float32, float32) =
  var rect: RECT
  GetClientRect(hwnd, addr rect)
  (float32(rect.right), float32(rect.bottom))

proc preferGpu*() = useSoftware = false       ## `--gpu`: hardware Direct2D instead of the CPU rasteriser

proc initConfigDir*(): string =
  ## feeds.txt, cache and the other files live next to the exe; takes over an old %APPDATA% copy once.
  result = getAppDir()
  let oldDir = getEnv("APPDATA") / "SignalGrid"
  const hidden = [("cache.tsv", ".cache.tsv"), ("ai-usage.txt", ".ai-usage.txt"), ("daemon-feeds.txt", ".daemon-feeds.txt")]
  if not fileExists(result / "feeds.txt") and fileExists(oldDir / "feeds.txt"):
    try: copyFile(oldDir / "feeds.txt", result / "feeds.txt")      # one-time takeover from %APPDATA%, the old copies stay
    except CatchableError: discard
    for (name, dotted) in hidden:
      try: copyFile(oldDir / name, result / dotted)
      except CatchableError: discard
  for (name, dotted) in hidden:                                     # files of an earlier build without the leading dot
    if fileExists(result / name) and not fileExists(result / dotted):
      try: moveFile(result / name, result / dotted)
      except CatchableError: discard
