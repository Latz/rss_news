## The few Win32 calls the common code needs (window handle, repaint, timers, browser, clipboard), so it stays free of winim.
##
## Input:  the main window in `hwnd`; what to do there: a timer, address, text, question, folder to watch.
## Output: the effect in Windows (repaint, title bar, icon, taskbar, browser, clipboard); keys held, clipboard text,
##         answer, window size, theme name; WM_FILECHANGED when a watched file changed.
import std/[strutils, math]
import winim/lean
from winsys import systemUsesDark, openInShell

type Key* = enum   ## the non-character keys the application reacts to
  kNone, kUp, kDown, kPageUp, kPageDown, kHome, kEnd, kEnter, kEsc, kTab, kBackTab, kF1, kF2, kF5, kF9, kF11, kDelete, kLeft, kRight, kSpace, kShiftSpace, kLetter

var hwnd*: HWND

proc invalidate*() = discard InvalidateRect(hwnd, nil, FALSE)

proc titleBar*(dark: bool, rgb: uint32) =
  ## Dark or light title bar, caption colour `rgb` (0xRRGGBB, Windows 11 only).
  let dwmapi = LoadLibraryA("dwmapi.dll")
  if dwmapi == 0: return
  # nimqc:ignore(sink/cast) reason="GetProcAddress returns an untyped address; signature as in the Windows headers"
  let setWindowAttribute = cast[proc(window: HWND, attribute: DWORD, value: pointer, valueSize: DWORD): int32 {.stdcall.}](GetProcAddress(dwmapi, "DwmSetWindowAttribute"))
  if setWindowAttribute == nil: return
  var isDark = int32(ord(dark))
  discard setWindowAttribute(hwnd, 20, addr isDark, 4)
  var caption = int32((rgb and 0xff) shl 16 or (rgb and 0xff00) or (rgb shr 16 and 0xff))   # BGR
  discard setWindowAttribute(hwnd, 35, addr caption, 4)
  let active = WPARAM(ord(GetForegroundWindow() == hwnd))   # Windows 10 repaints the caption only on an activation change
  discard SendMessage(hwnd, WM_NCACTIVATE, WPARAM(1) - active, 0)
  discard SendMessage(hwnd, WM_NCACTIVATE, active, 0)
proc wake*(target: int, message: uint32) {.nimcall, gcsafe.} =
  discard message
  discard InvalidateRect(HWND(target), nil, FALSE)   ## feedlink thread
proc wakeContext*(context: int) {.nimcall, gcsafe.} = discard InvalidateRect(HWND(context), nil, FALSE)        ## refresh thread
proc setTimer*(id, milliseconds: int) = discard SetTimer(hwnd, UINT_PTR(id), UINT(milliseconds), nil)
proc killTimer*(id: int) = discard KillTimer(hwnd, UINT_PTR(id))
proc quitApp*() = discard DestroyWindow(hwnd)

const IconFrames* = 24   ## the program icon (resource 1) and 23 steps of its hues turned round, made at run time
var
  iconFrame = 0
  iconFrames: array[2, seq[HICON]]   # [big, small], made on first use, kept for the program's life

proc hueFrames(size: int32): seq[HICON] =
  ## Resource 1 at `size` px, then the same with its hue turned by 1/IconFrames each (rotation about the grey axis).
  let original = HICON(LoadImage(GetModuleHandle(nil), MAKEINTRESOURCE(1), IMAGE_ICON, size, size, LR_SHARED))
  result.add original
  var info: ICONINFO
  if original == 0 or GetIconInfo(original, addr info) == 0: return
  defer: DeleteObject(info.hbmColor); DeleteObject(info.hbmMask)
  var header: BITMAPINFO
  header.bmiHeader = BITMAPINFOHEADER(biSize: DWORD(sizeof(BITMAPINFOHEADER)), biWidth: size, biHeight: -size,
                                      biPlanes: 1, biBitCount: 32, biCompression: BI_RGB)
  var pixels = newSeq[uint8](size * size * 4)    # BGRA, straight alpha
  var turned = newSeq[uint8](pixels.len)
  let screen = GetDC(0)
  defer: discard ReleaseDC(0, screen)
  if GetDIBits(screen, info.hbmColor, 0, UINT(size), addr pixels[0], addr header, DIB_RGB_COLORS) == 0: return
  for frame in 1 ..< IconFrames:
    let angle = frame.float * 2 * PI / IconFrames
    let (same, plus, minus) = (cos(angle) + (1 - cos(angle)) / 3, (1 - cos(angle)) / 3 + sqrt(1 / 3) * sin(angle),
                               (1 - cos(angle)) / 3 - sqrt(1 / 3) * sin(angle))
    var bits: pointer
    let color = CreateDIBSection(screen, addr header, DIB_RGB_COLORS, addr bits, 0, 0)
    for pixel in 0 ..< size * size:
      let (b, g, r) = (pixels[pixel * 4].float, pixels[pixel * 4 + 1].float, pixels[pixel * 4 + 2].float)
      turned[pixel * 4] = uint8(clamp(b * same + r * plus + g * minus, 0, 255))
      turned[pixel * 4 + 1] = uint8(clamp(g * same + b * plus + r * minus, 0, 255))
      turned[pixel * 4 + 2] = uint8(clamp(r * same + g * plus + b * minus, 0, 255))
      turned[pixel * 4 + 3] = pixels[pixel * 4 + 3]
    copyMem(bits, addr turned[0], turned.len)
    var frameInfo = ICONINFO(fIcon: TRUE, hbmMask: info.hbmMask, hbmColor: color)
    result.add CreateIconIndirect(addr frameInfo)   # copies the bitmaps
    DeleteObject(color)

proc showIconFrame(frame: int) =
  if iconFrames[0].len == 0:
    iconFrames = [hueFrames(GetSystemMetrics(SM_CXICON)), hueFrames(GetSystemMetrics(SM_CXSMICON))]
  iconFrame = frame
  for (which, frames) in [(ICON_BIG, iconFrames[0]), (ICON_SMALL, iconFrames[1])]:
    discard SendMessage(hwnd, WM_SETICON, which, LPARAM(frames[frame mod frames.len]))   # 1 frame: no icon resource

proc nextIconFrame*() = showIconFrame((iconFrame + 1) mod IconFrames)   ## the colours turn one step (IconTimer)
proc resetIcon*() = showIconFrame(0)
proc unreadChanged*(count: int) =
  discard count   ## the taskbar badge of the Linux version; Windows shows none
proc fetchProgress*(fraction: float) =
  discard fraction   ## the taskbar bar of the Linux version (< 0: none); Windows turns the icon
proc systemTheme*(): string =   ## the palette of theme "auto": light / dark as Windows is set
  if systemUsesDark(): "blue-dark" else: "blue-light"
proc ctrlDown*(): bool = (GetKeyState(VK_CONTROL) and 0x8000) != 0
var testAnswer*: proc (question: string): bool   ## tests answer askYesNo here instead of a message box
proc askYesNo*(question: string): bool =
  if testAnswer != nil: return testAnswer(question)
  MessageBoxW(hwnd, newWideCString(question), newWideCString("FeedMatrix"), MB_YESNO or MB_ICONQUESTION) == IDYES

proc openUrl*(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):
    openInShell(url)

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
      let units = int(GlobalSize(clipboardHandle)) div 2
      var wide = newSeq[WCHAR](units + 1)   # NUL-terminated even if the clipboard's text is not
      copyMem(addr wide[0], lockedText, units * 2)
      result = $(addr wide[0])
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

proc namesAny*(buffer: openArray[DWORD], bytes: int, names: seq[string]): bool =
  ## Whether a batch of ReadDirectoryChangesW names one of the files.
  if bytes == 0: return true   # the buffer overflowed: something changed, we do not know what
  # FILE_NOTIFY_INFORMATION in DWORDs: offset of the next entry in bytes (0 = last), action, name length in bytes, UTF-16 name
  var entry = 0
  while entry * 4 < bytes:
    var name = ""
    for i in 0 ..< int(buffer[entry + 2]) div 2:
      let unit = (buffer[entry + 3 + i div 2] shr (i mod 2 * 16)) and 0xFFFF
      name.add(if unit < 128: char(unit) else: '?')
    if name in names: return true
    if buffer[entry] == 0: break
    entry += int(buffer[entry]) div 4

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
    if namesAny(buffer, int(bytes), args.names): discard PostMessageW(HWND(args.target), WM_FILECHANGED, 0, 0)

proc watchFiles*(dir: string, names: seq[string]) =
  ## Starts the watcher (once) for the files `names` directly in `dir`.
  createThread(watcher, watchMain, WatchArgs(dir: dir, names: names, target: int(hwnd)))
