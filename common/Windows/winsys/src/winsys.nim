## Small Windows system queries shared by the programs.

import std/[base64, strutils]
import winim/lean
import winim/inc/wincrypt
from winshell import ShellExecuteW

proc systemUsesDark*(): bool =
  ## Windows Settings > Personalization > Colors > "Choose your default app
  ## mode": true when apps should use the dark theme. Light when the value
  ## cannot be read (e.g. a Windows version without the setting).
  var flag: DWORD = 4
  var size: DWORD = 4
  let status = RegGetValueW(HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                            "AppsUseLightTheme", RRF_RT_REG_DWORD, nil, addr flag, addr size)
  status == ERROR_SUCCESS and flag == 0

const
  ## Posted to a program's main window when a background feed fetch has results.
  ## A literal (WM_APP + 1, asserted below) so it also works as a `case` label
  ## on a UINT message.
  WmFetchDone* = 0x8001

static: doAssert WmFetchDone == WM_APP + 1

proc wakeWindow*(context: int) {.nimcall, gcsafe.} =
  ## Tells the window whose handle is `context` that a fetch has finished
  ## (posts WmFetchDone). Has the shape of feedcore's NotifyProc, so it is
  ## passed to `fetchAllAsync(.., wakeWindow, int(hwnd))` directly; it runs on
  ## the fetch thread, which is why it only posts a message. A failed post
  ## (window already destroyed) is ignored: nobody is left to refresh.
  discard PostMessageW(HWND(context), UINT(WmFetchDone), 0, 0)

proc openInShell*(target: string) =
  ## Opens a web address or a file with the program Windows has registered for it.
  discard ShellExecuteW(0, newWideCString("open"), newWideCString(target), nil, nil, SW_SHOWNORMAL)

proc setWindowTopmost*(hwnd: HWND, on: bool) =
  ## Keeps the window above all non-topmost windows (or releases it again),
  ## without moving, resizing or activating it.
  discard SetWindowPos(hwnd, if on: HWND_TOPMOST else: HWND_NOTOPMOST, 0, 0, 0, 0,
                       SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

proc trackMouseLeave*(hwnd: HWND) =
  ## Asks Windows to send WM_MOUSELEAVE once the cursor leaves the window
  ## (one-shot: call again after each WM_MOUSELEAVE / from WM_MOUSEMOVE).
  var request = TTRACKMOUSEEVENT(cbSize: DWORD(sizeof(TTRACKMOUSEEVENT)), dwFlags: TME_LEAVE, hwndTrack: hwnd)
  discard TrackMouseEvent(addr request)

proc workAreaOf*(hwnd: HWND, area: var RECT): bool =
  ## The work area (screen minus taskbar) of the monitor nearest to the window.
  ## False, leaving `area` alone, when Windows cannot say.
  var info = MONITORINFO(cbSize: DWORD(sizeof(MONITORINFO)))
  if GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), addr info) == 0: return false
  area = info.rcWork
  true

proc registerWindowClass*(name: string, wndProc: WNDPROC, style: UINT = 0,
                          background: HBRUSH = 0, icon = false): bool =
  ## Registers a window class with the arrow cursor. `style` is e.g.
  ## CS_HREDRAW or CS_VREDRAW; `icon` gives it the default application icon
  ## (large and small). With the default `background` of 0 Windows does not
  ## erase the client area, so the window procedure must paint all of it.
  ## True when the class is usable: newly registered, or already registered
  ## (callers that open several windows of one class need no special case).
  ## False on a real failure; see GetLastError.
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(WNDCLASSEXW))
  windowClass.style = style
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = GetModuleHandleW(nil)   # the EXE; not for use from a DLL
  windowClass.hbrBackground = background
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  if icon:
    windowClass.hIcon = LoadIconW(0, IDI_APPLICATION)
    windowClass.hIconSm = windowClass.hIcon
  let className = +$name   # Windows copies the name during registration
  windowClass.lpszClassName = className
  if RegisterClassExW(addr windowClass) != 0: return true
  GetLastError() == ERROR_CLASS_ALREADY_EXISTS

const SecretPrefix* = "dpapi:"

proc takeBlob(blob: DATA_BLOB): string =
  ## The bytes DPAPI returned; frees its buffer.
  result = newString(int(blob.cbData))
  if result.len > 0: copyMem(addr result[0], blob.pbData, result.len)
  # nimqc:ignore(sink/cast) reason="winim's HLOCAL is an int, DPAPI returns a pointer to free"
  discard LocalFree(cast[HLOCAL](blob.pbData))

proc protectSecret*(plain: string): string =
  ## Settings files keep API keys and tokens only encrypted for the current Windows user (DPAPI), as
  ## "dpapi:<base64>". Empty text stays empty. If encryption fails the text is returned unchanged, so nothing is lost.
  if plain.len == 0 or plain.startsWith(SecretPrefix): return plain
  var bytes = @(plain.toOpenArrayByte(0, plain.high))
  var input = DATA_BLOB(cbData: DWORD(bytes.len), pbData: addr bytes[0])
  var output: DATA_BLOB
  if CryptProtectData(addr input, nil, nil, nil, nil, 0, addr output) == 0: return plain
  SecretPrefix & encode(takeBlob(output))

proc unprotectSecret*(stored: string): string =
  ## The inverse of protectSecret. Text without the prefix (a file from before this existed) is returned as is;
  ## a value that cannot be decrypted (the file came from another user or PC) becomes "" and must be entered again.
  if not stored.startsWith(SecretPrefix): return stored
  var bytes: seq[byte]
  try:
    let decoded = decode(stored[SecretPrefix.len .. ^1])
    bytes = @(decoded.toOpenArrayByte(0, decoded.high))
  except ValueError: discard   # bytes stay empty
  if bytes.len > 0:
    var input = DATA_BLOB(cbData: DWORD(bytes.len), pbData: addr bytes[0])
    var output: DATA_BLOB
    if CryptUnprotectData(addr input, nil, nil, nil, nil, 0, addr output) != 0: result = takeBlob(output)

const RunKey = r"Software\Microsoft\Windows\CurrentVersion\Run"   # per-user autostart entries

proc isAutostart*(valueName: string): bool =
  ## "Start with Windows": the Run key has the entry `valueName` (the registry is the truth, nothing in settings).
  var size: DWORD = 0
  RegGetValueW(HKEY_CURRENT_USER, RunKey, valueName, RRF_RT_REG_SZ, nil, nil, addr size) == 0

proc setAutostart*(valueName: string, enabled: bool) =
  ## Adds (pointing at the running exe) or removes the Run entry `valueName`; does nothing if the key cannot be opened.
  var key: HKEY
  if RegOpenKeyExW(HKEY_CURRENT_USER, RunKey, 0, KEY_SET_VALUE, addr key) != 0: return
  if enabled:
    var path: array[1024, WCHAR]
    discard GetModuleFileNameW(0, addr path[0], 1024)
    let command = newWideCString("\"" & $(addr path[0]) & "\"")   # quoted: the path may contain spaces
    # nimqc:ignore(sink/cast) reason="the registry takes the UTF-16 text as bytes"
    discard RegSetValueExW(key, valueName, 0, REG_SZ, cast[ptr BYTE](unsafeAddr command[0]), DWORD((command.len + 1) * 2))
  else:
    discard RegDeleteValueW(key, valueName)
  discard RegCloseKey(key)
