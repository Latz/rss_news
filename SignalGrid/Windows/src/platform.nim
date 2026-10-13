## Windows side of the platform interface that common/src/app.nim imports by name:
## window handle, repaint, UI-thread messages, timers, shell/clipboard and a few process helpers.
import std/[os, strutils]
import winim/lean
import types, uitypes, gfx

const DefaultFont* = "Cascadia Mono"

var hwnd*: HWND

proc invalidate*() = InvalidateRect(hwnd, nil, 0)

proc postUi*(m: UiMsg) =
  ## Callable from any thread.
  {.cast(gcsafe).}:
    discard PostMessage(hwnd, UINT(WM_APP + 1 + ord(m)), 0, 0)

proc uiMsgOf*(wm: UINT): int = int(wm) - WM_APP - 1     ## index into UiMsg, or out of range

proc uiNotify*(target: int, msg: uint32) {.nimcall, gcsafe.} = postUi(UiMsg(msg))

proc setTimer*(id, ms: int) = SetTimer(hwnd, UINT_PTR(id), UINT(ms), nil)
proc killTimer*(id: int) = KillTimer(hwnd, UINT_PTR(id))
proc quitApp*() = DestroyWindow(hwnd)

proc shellExecW(h: HWND, op, file, params, dir: ptr uint16, show: int32): pointer {.stdcall, dynlib: "shell32", importc: "ShellExecuteW".}

proc openUrl*(u: string) =
  if u.startsWith("http://") or u.startsWith("https://"):
    var op = toW("open")
    var f = toW(u)
    discard shellExecW(0, addr op[0], addr f[0], nil, nil, 1)

proc toClipboard*(s: string) =
  var w = toW(s)
  if OpenClipboard(hwnd) == 0: return
  EmptyClipboard()
  let h = GlobalAlloc(GMEM_MOVEABLE, w.len * 2)
  if h != 0:
    let p = GlobalLock(h)
    copyMem(p, addr w[0], w.len * 2)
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
  var c, e, k, u, n: FILETIME
  GetProcessTimes(GetCurrentProcess(), addr c, addr e, addr k, addr u)
  GetSystemTimeAsFileTime(addr n)
  let t0 = (uint64(c.dwHighDateTime) shl 32) or uint64(c.dwLowDateTime)
  let t1 = (uint64(n.dwHighDateTime) shl 32) or uint64(n.dwLowDateTime)
  int64((t1 - t0) div 10000)

proc clientSize*(): (float32, float32) =
  var rc: RECT
  GetClientRect(hwnd, addr rc)
  (float32(rc.right), float32(rc.bottom))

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
