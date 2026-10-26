## Frosted-glass window effect on Windows 10/11 without any Win11-only API (copy of Newsboard's ui/glass.nim, with an off switch).
##
## SetWindowCompositionAttribute is undocumented but stable since Windows 10 1607; with ACCENT_ENABLE_BLURBEHIND the DWM
## blurs whatever is behind every pixel of the window that is not fully opaque. Plain blur-behind, not acrylic
## (ACCENT_ENABLE_ACRYLICBLURBEHIND), which makes window dragging stutter on Windows 10: the tint is painted by Direct2D
## (the clear colour's alpha). Everything fails soft: when the call is unavailable (or transparency effects are
## switched off in Windows) the window is simply a translucent tinted surface.
import winim/lean

type
  AccentPolicy = object
    accentState: int32     ## ACCENT_STATE: 0 = disabled, 3 = ACCENT_ENABLE_BLURBEHIND
    accentFlags: int32
    gradientColor: uint32  ## AABBGGRR tint (unused for plain blur)
    animationId: int32

  WinCompAttrData = object
    ## WINDOWCOMPOSITIONATTRIBDATA
    attrib: uint32         ## WCA_ACCENT_POLICY = 19
    data: pointer
    size: csize_t

proc SetWindowCompositionAttribute(hwnd: HWND, data: ptr WinCompAttrData): WINBOOL
  {.stdcall, dynlib: "user32.dll", importc.}

proc enableBlurBehind*(hwnd: HWND, on = true): bool =
  ## True if the DWM accepted the request.
  var policy = AccentPolicy(accentState: if on: 3 else: 0)
  var data = WinCompAttrData(attrib: 19, data: addr policy, size: csize_t(sizeof(AccentPolicy)))
  try:
    SetWindowCompositionAttribute(hwnd, addr data) != 0
  except CatchableError:
    false

proc DwmSetWindowAttribute(h: HWND, attribute: DWORD, value: pointer, size: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}

proc useDarkTitleBar*(hwnd: HWND) =
  ## Dunkle Titelleiste (DWMWA_USE_IMMERSIVE_DARK_MODE = 20; 19 vor Windows 10 20H1),
  ## damit sie nicht als weisser Balken aus dem dunklen Glas faellt.
  var enabled: DWORD = 1
  if DwmSetWindowAttribute(hwnd, 20, addr enabled, 4) != 0:
    discard DwmSetWindowAttribute(hwnd, 19, addr enabled, 4)
  # Nichtclient-Bereich neu zeichnen lassen, sonst bleibt die Leiste bis zum naechsten Wechsel hell
  SetWindowPos(hwnd, 0, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOZORDER or
    SWP_NOACTIVATE or SWP_FRAMECHANGED)
