## Frosted-glass window effect on Windows 10/11 without any Win11-only API.
##
## SetWindowCompositionAttribute is undocumented but stable since Windows 10
## 1607; with ACCENT_ENABLE_BLURBEHIND the DWM blurs whatever is behind every
## pixel of the window that is not fully opaque. We use plain blur-behind and
## not acrylic (ACCENT_ENABLE_ACRYLICBLURBEHIND), which makes window dragging
## stutter on Windows 10 -- the tint is painted by Direct2D instead (see app.nim).
## Everything here fails soft: if the call is unavailable the window is simply
## a translucent tinted surface.

import winim/lean

type
  AccentPolicy = object
    accentState: int32     ## ACCENT_STATE: 3 = ACCENT_ENABLE_BLURBEHIND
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

proc enableBlurBehind*(hwnd: HWND): bool =
  ## True if the DWM accepted the blur-behind request.
  var policy = AccentPolicy(accentState: 3)
  var data = WinCompAttrData(attrib: 19, data: addr policy, size: csize_t(sizeof(AccentPolicy)))
  try:
    SetWindowCompositionAttribute(hwnd, addr data) != 0
  except CatchableError:
    false

proc setRoundedRegion*(hwnd: HWND, w, h, radius: int32) =
  ## Clips the window (and so the blur) to a rounded rectangle. Windows 10 has
  ## no DWM corner preference; the region edge is not antialiased, the
  ## antialiased rim drawn just inside it hides that.
  if w <= 0 or h <= 0: return
  let region = CreateRoundRectRgn(0, 0, w + 1, h + 1, radius * 2, radius * 2)
  if region != 0:
    discard SetWindowRgn(hwnd, region, TRUE)   # the system owns the region from here on
