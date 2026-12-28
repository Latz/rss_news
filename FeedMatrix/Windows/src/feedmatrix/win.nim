## The few Win32 calls the common code needs (window handle, repaint, timers, browser, clipboard), so it stays free of winim.
##
## Input:  the main window in `hwnd`; what to do there: a timer, address, text, folder to watch.
## Output: the effect in Windows (repaint, title bar, icon, taskbar, browser, clipboard); keys held, clipboard text,
##         answer, window size, theme name; WM_FILECHANGED when a watched file changed.
import std/[strutils, math]
import winim/lean
import winshell
from winsys import systemUsesDark, openInShell

type Key* = enum   ## the non-character keys the application reacts to
  kNone, kUp, kDown, kPageUp, kPageDown, kHome, kEnd, kEnter, kEsc, kTab, kBackTab, kF1, kF2, kF5, kF9, kF11, kDelete, kLeft, kRight, kSpace, kShiftSpace, kLetter

var hwnd*: HWND

proc invalidate*() =
  ## Asks for a repaint of the main window.
  ## Input:  none (hwnd)
  ## Output: WM_PAINT follows
  discard InvalidateRect(hwnd, nil, FALSE)

proc titleBar*(dark: bool, rgb: uint32) =
  ## Dark or light title bar, caption colour `rgb` (0xRRGGBB, Windows 11 only).
  ## Input:  dark: true = dark; rgb: as above
  ## Output: the title bar; nothing on Windows versions without it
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
  ## Called by the feedlink thread when it has news: the window repaints and collects them.
  ## Input:  target: the main window's handle; message: not used
  ## Output: WM_PAINT follows
  discard message
  discard InvalidateRect(HWND(target), nil, FALSE)   ## feedlink thread
proc wakeContext*(context: int) {.nimcall, gcsafe.} =
  ## The same for the refresh thread.
  ## Input:  context: the main window's handle
  ## Output: WM_PAINT follows
  discard InvalidateRect(HWND(context), nil, FALSE)
proc setTimer*(id, milliseconds: int) =
  ## Starts a timer of the main window, or sets a running one anew.
  ## Input:  id: the timer's number; milliseconds: its interval
  ## Output: appTimer is called with `id` until killTimer
  discard SetTimer(hwnd, UINT_PTR(id), UINT(milliseconds), nil)
proc killTimer*(id: int) =
  ## Stops a timer of the main window.
  ## Input:  id: the timer's number
  ## Output: none
  discard KillTimer(hwnd, UINT_PTR(id))
proc quitApp*() =
  ## Ends the program by closing the main window.
  ## Input:  none (hwnd)
  ## Output: WM_DESTROY follows
  discard DestroyWindow(hwnd)

const IconFrames* = 24   ## the program icon (resource 1) and 23 steps of its hues turned round, made at run time
var
  iconFrame = 0
  iconFrames: array[2, seq[HICON]]   # [big, small], made on first use, kept for the program's life

proc hueFrames(size: int32): seq[HICON] =
  ## Resource 1 at `size` px, then the same with its hue turned by 1/IconFrames each (rotation about the grey axis).
  ## Input:  size: width and height in pixels
  ## Output: the icons; only the first one when its pixels cannot be read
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
  ## Shows a frame of the program icon in taskbar and title bar.
  ## Input:  frame: its number
  ## Output: the window's icons, iconFrame
  if iconFrames[0].len == 0:
    iconFrames = [hueFrames(GetSystemMetrics(SM_CXICON)), hueFrames(GetSystemMetrics(SM_CXSMICON))]
  iconFrame = frame
  for (which, frames) in [(ICON_BIG, iconFrames[0]), (ICON_SMALL, iconFrames[1])]:
    discard SendMessage(hwnd, WM_SETICON, which, LPARAM(frames[frame mod frames.len]))   # 1 frame: no icon resource

proc nextIconFrame*() =
  ## The colours turn one step (IconTimer).
  ## Input:  none (iconFrame)
  ## Output: the window's icons
  showIconFrame((iconFrame + 1) mod IconFrames)
proc resetIcon*() =
  ## Shows the program icon in its own colours again.
  ## Input:  none
  ## Output: the window's icons
  showIconFrame(0)
proc unreadChanged*(count: int) =
  ## The number of unread stories changed.
  ## Input:  count: the number
  ## Output: none
  discard count   ## the taskbar badge of the Linux version; Windows shows none
proc fetchProgress*(fraction: float) =
  ## The own fetching went on.
  ## Input:  fraction: 0 to 1, below 0 = finished
  ## Output: none
  discard fraction   ## the taskbar bar of the Linux version (< 0: none); Windows turns the icon
proc systemTheme*(): string =
  ## the palette of theme "auto": light / dark as Windows is set
  ## Input:  none (the Windows setting)
  ## Output: the theme's name
  if systemUsesDark(): "blue-dark" else: "blue-light"
proc ctrlDown*(): bool =
  ## The Ctrl key is held down.
  ## Input:  none
  ## Output: true: it is
  (GetKeyState(VK_CONTROL) and 0x8000) != 0

proc openUrl*(url: string) =
  ## Opens an address in the browser; anything but http(s) is ignored.
  ## Input:  url: the address
  ## Output: the browser
  if url.startsWith("http://") or url.startsWith("https://"):
    openInShell(url)

proc openClipboard(): bool =
  ## Another program may hold the clipboard for a moment: a few tries before giving up.
  ## Input:  none (hwnd)
  ## Output: true: it is open, the caller closes it
  for attempt in 1 .. 10:
    if OpenClipboard(hwnd) != 0: return true
    Sleep(10)

proc toClipboard*(text: string) =
  ## Puts a text into the clipboard.
  ## Input:  text: the text as UTF-8
  ## Output: the clipboard; unchanged while another program holds it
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
  ## Input:  none
  ## Output: the text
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
  ## The size of the main window's content.
  ## Input:  none (hwnd)
  ## Output: width and height in pixels
  var rect: RECT
  discard GetClientRect(hwnd, addr rect)
  (float32(rect.right), float32(rect.bottom))

const WM_ALERTICON* = WM_APP + 2   ## the mouse on the alert icon or its message: the event is in lParam

proc alertIconData(): NOTIFYICONDATAW =
  ## What names the alert icon in the notification area.
  ## Input:  none (hwnd)
  ## Output: the structure for Shell_NotifyIconW
  NOTIFYICONDATAW(cbSize: DWORD(sizeof(NOTIFYICONDATAW)), hWnd: hwnd, uID: 1)

proc putText(field: var openArray[WCHAR], text: string) =
  ## Copies a text into a field of fixed size.
  ## Input:  text: UTF-8, cut to the field
  ## Output: field: UTF-16, NUL-terminated
  let wide = newWideCString(text)
  let units = min(wide.len, field.len - 1)
  if units > 0: copyMem(addr field[0], addr wide[0], units * sizeof(WCHAR))
  field[units] = 0

proc showAlert*(title, text: string) =
  ## A system message. Windows ties it to an icon in the notification area: it appears with the first one and stays.
  ## Input:  title: its heading; text: what is below, not empty
  ## Output: the message; Windows shows several one after the other
  var data = alertIconData()
  data.uFlags = NIF_ICON or NIF_TIP or NIF_MESSAGE or NIF_INFO
  data.uCallbackMessage = WM_ALERTICON
  proc programIcon(size: int32): HICON =
    ## Resource 1, kept by Windows.
    ## Input:  size: width and height in pixels
    ## Output: the icon
    HICON(LoadImage(GetModuleHandle(nil), MAKEINTRESOURCE(1), IMAGE_ICON, size, size, LR_SHARED))
  data.hIcon = programIcon(GetSystemMetrics(SM_CXSMICON))
  data.dwInfoFlags = NIIF_USER or NIIF_LARGE_ICON   # the program's icon in the message
  data.hBalloonIcon = programIcon(GetSystemMetrics(SM_CXICON))
  data.szTip.putText("FeedMatrix")
  data.szInfoTitle.putText(title)
  data.szInfo.putText(text)
  if Shell_NotifyIconW(NIM_MODIFY, addr data) == 0: discard Shell_NotifyIconW(NIM_ADD, addr data)   # the first one, or Explorer was restarted

proc removeAlertIcon*() =
  ## Takes the alert icon away, if there is one.
  ## Input:  none (hwnd)
  ## Output: the notification area
  var data = alertIconData()
  discard Shell_NotifyIconW(NIM_DELETE, addr data)

proc alertIconClicked*(event: LPARAM) =
  ## A click on the icon or on a message brings the window to the front.
  ## Input:  event: lParam of WM_ALERTICON
  ## Output: the window, restored if it was minimized
  const NIN_BALLOONUSERCLICK = WM_USER + 5
  if event notin [LPARAM(WM_LBUTTONUP), LPARAM(NIN_BALLOONUSERCLICK)]: return
  if IsIconic(hwnd) != 0: ShowWindow(hwnd, SW_RESTORE)
  SetForegroundWindow(hwnd)

const WM_FILECHANGED* = WM_APP + 1   ## posted to the main window when one of the watched files in the folder changed

type WatchArgs = object
  dir: string
  names: seq[string]
  target: int

var watcher: Thread[WatchArgs]

proc namesAny*(buffer: openArray[DWORD], bytes: int, names: seq[string]): bool =
  ## Whether a batch of ReadDirectoryChangesW names one of the files.
  ## Input:  buffer: the batch as Windows wrote it; bytes: its length, 0 = overflow; names: the watched files
  ## Output: true: one of them may have changed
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
  ## Input:  args: folder, file names and the window to tell
  ## Output: WM_FILECHANGED posted to the window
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
  ## Input:  dir: the folder; names: the files' names
  ## Output: the thread running
  createThread(watcher, watchMain, WatchArgs(dir: dir, names: names, target: int(hwnd)))
