## A dark title bar for a window of the programs (the client area is dark, the system's white caption would clash).
## Windows 10 20H1+ knows the dark-mode attribute; Windows 11 also takes the caption colours. Whatever the system does
## not know is ignored.
import winim/lean

proc dwmSetWindowAttribute(hwnd: HWND, attr: DWORD, value: pointer, size: DWORD): int32
  {.stdcall, dynlib: "dwmapi", importc: "DwmSetWindowAttribute".}

const
  DwmaDarkModeOld = 19         ## Windows 10 before build 19041
  DwmaDarkMode = 20
  DwmaCaptionColor = 35        ## Windows 11
  DwmaTextColor = 36

proc darkTitleBar*(hwnd: HWND, captionRgb: uint32, textRgb: uint32 = 0xD8D8D8'u32) =
  ## `captionRgb` / `textRgb` as 0xRRGGBB.
  var on: int32 = 1
  if dwmSetWindowAttribute(hwnd, DwmaDarkMode, addr on, 4) != 0:
    discard dwmSetWindowAttribute(hwnd, DwmaDarkModeOld, addr on, 4)
  func colorRef(rgb: uint32): uint32 = ((rgb and 0xFF) shl 16) or (rgb and 0xFF00) or ((rgb shr 16) and 0xFF)   # COLORREF = 0x00BBGGRR
  var cap = colorRef(captionRgb)
  var txt = colorRef(textRgb)
  discard dwmSetWindowAttribute(hwnd, DwmaCaptionColor, addr cap, 4)
  discard dwmSetWindowAttribute(hwnd, DwmaTextColor, addr txt, 4)
