## The few Win32 calls app.nim needs (window handle, repaint, timers, browser, clipboard), so app.nim stays free of winim.
import std/strutils
import winim/lean
import winim/shell

type Key* = enum   ## the non-character keys the application reacts to
  kNone, kUp, kDown, kPageUp, kPageDown, kHome, kEnd, kEnter, kEsc, kTab, kF1, kF2, kF5, kF11, kDelete, kLeft, kRight, kSpace, kLetter

var hwnd*: HWND

proc invalidate*() = discard InvalidateRect(hwnd, nil, FALSE)

proc titleBar*(dark: bool, rgb: uint32) =
  ## Dark or light title bar, caption colour `rgb` (0xRRGGBB, Windows 11 only).
  let dwmapi = LoadLibraryA("dwmapi.dll")
  if dwmapi == 0: return
  let setWindowAttribute = cast[proc(window: HWND, attribute: DWORD, value: pointer, valueSize: DWORD): int32 {.stdcall.}](GetProcAddress(dwmapi, "DwmSetWindowAttribute"))
  if setWindowAttribute == nil: return
  var isDark = int32(ord(dark))
  discard setWindowAttribute(hwnd, 20, addr isDark, 4)
  var caption = int32((rgb and 0xff) shl 16 or (rgb and 0xff00) or (rgb shr 16 and 0xff))   # BGR
  discard setWindowAttribute(hwnd, 35, addr caption, 4)
  let active = WPARAM(ord(GetForegroundWindow() == hwnd))   # Windows 10 repaints the caption only on an activation change
  discard SendMessage(hwnd, WM_NCACTIVATE, WPARAM(1) - active, 0)
  discard SendMessage(hwnd, WM_NCACTIVATE, active, 0)
proc wake*(target: int, message: uint32) {.nimcall, gcsafe.} = discard InvalidateRect(HWND(target), nil, FALSE)   ## feedlink thread
proc wakeContext*(context: int) {.nimcall, gcsafe.} = discard InvalidateRect(HWND(context), nil, FALSE)        ## refresh thread
proc setTimer*(id, milliseconds: int) = discard SetTimer(hwnd, UINT_PTR(id), UINT(milliseconds), nil)
proc killTimer*(id: int) = discard KillTimer(hwnd, UINT_PTR(id))
proc quitApp*() = discard DestroyWindow(hwnd)
proc ctrlDown*(): bool = (GetKeyState(VK_CONTROL) and 0x8000) != 0
proc askYesNo*(question: string): bool = MessageBoxW(hwnd, newWideCString(question), newWideCString("reader"), MB_YESNO or MB_ICONQUESTION) == IDYES

proc openUrl*(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):
    discard ShellExecuteW(0, newWideCString("open"), newWideCString(url), nil, nil, SW_SHOWNORMAL)

proc openClipboard(): bool =
  ## Another program may hold the clipboard for a moment: a few tries before giving up.
  for attempt in 1 .. 10:
    if OpenClipboard(hwnd) != 0: return true
    Sleep(10)

proc toClipboard*(text: string) =
  let wide = newWideCString(text)
  let bytes = (wide.len + 1) * 2
  if not openClipboard(): return
  discard EmptyClipboard()
  let memoryHandle = GlobalAlloc(GMEM_MOVEABLE, SIZE_T(bytes))
  if memoryHandle != 0:
    copyMem(GlobalLock(memoryHandle), addr wide[0], bytes)
    discard GlobalUnlock(memoryHandle)
    discard SetClipboardData(CF_UNICODETEXT, memoryHandle)
  discard CloseClipboard()

proc fromClipboard*(): string =
  ## The clipboard's text as UTF-8; "" when it holds none.
  if not openClipboard(): return
  let clipboardHandle = GetClipboardData(CF_UNICODETEXT)
  if clipboardHandle != 0:
    let lockedText = GlobalLock(clipboardHandle)
    if lockedText != nil:
      result = $cast[WideCString](lockedText)
      discard GlobalUnlock(clipboardHandle)
  discard CloseClipboard()

proc clientSize*(): (float32, float32) =
  var rect: RECT
  discard GetClientRect(hwnd, addr rect)
  (float32(rect.right), float32(rect.bottom))

const WM_FILECHANGED* = WM_APP + 1   ## posted to the main window when one of the watched files in the folder changed

type WatchArgs = object
  dir: string
  names: seq[string]
  target: int

var watcher: Thread[WatchArgs]

proc watchMain(args: WatchArgs) {.thread.} =
  ## Blocks in ReadDirectoryChangesW; every batch that names one of the files becomes one WM_FILECHANGED. Ends with the process.
  let folder = CreateFileW(newWideCString(args.dir), FILE_LIST_DIRECTORY, FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE,
                           nil, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0)
  if folder == INVALID_HANDLE_VALUE: return
  var buffer: array[4096, DWORD]   # DWORD-aligned for FILE_NOTIFY_INFORMATION
  while true:
    var bytes: DWORD
    if ReadDirectoryChangesW(folder, addr buffer[0], DWORD(sizeof(buffer)), FALSE,
                             FILE_NOTIFY_CHANGE_FILE_NAME or FILE_NOTIFY_CHANGE_LAST_WRITE or FILE_NOTIFY_CHANGE_SIZE,
                             addr bytes, nil, nil) == 0: break
    var hit = bytes == 0             # the buffer overflowed: something changed, we do not know what
    var offset = 0
    while not hit and offset < int(bytes):
      let info = cast[ptr FILE_NOTIFY_INFORMATION](cast[int](addr buffer[0]) + offset)
      let chars = cast[ptr UncheckedArray[uint16]](addr info.FileName[0])
      var name = ""
      for i in 0 ..< int(info.FileNameLength) div 2: name.add(if chars[i] < 128: char(chars[i]) else: '?')
      if name in args.names: hit = true
      if info.NextEntryOffset == 0: break
      offset += int(info.NextEntryOffset)
    if hit: discard PostMessageW(HWND(args.target), WM_FILECHANGED, 0, 0)

proc watchFiles*(dir: string, names: seq[string]) =
  ## Starts the watcher (once) for the files `names` directly in `dir`.
  createThread(watcher, watchMain, WatchArgs(dir: dir, names: names, target: int(hwnd)))
