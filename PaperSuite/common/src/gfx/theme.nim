## Light / dark theme choice shared by PaperRadar and PaperDesk: the mode the user picked (auto follows Windows), the
## system's current setting, and the dark title bar.
import winim/lean

type ThemeMode* = enum
  tmAuto = "auto"      ## follows the Windows app colour setting
  tmLight = "light"
  tmDark = "dark"

func parseThemeMode*(text: string): ThemeMode =
  case text
  of "light": tmLight
  of "dark": tmDark
  else: tmAuto

func nextMode*(mode: ThemeMode): ThemeMode =
  ## The manual switch: auto -> light -> dark -> auto.
  case mode
  of tmAuto: tmLight
  of tmLight: tmDark
  of tmDark: tmAuto

proc systemUsesDark*(): bool =
  ## Windows' "choose your default app mode" (HKCU ...\Themes\Personalize\AppsUseLightTheme = 0 means dark).
  ## Light when the value is missing (Windows before 10 1809).
  var data: DWORD = 1
  var size = DWORD(sizeof(DWORD))
  let status = RegGetValueW(HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                            "AppsUseLightTheme", RRF_RT_REG_DWORD, nil, addr data, addr size)
  status == 0 and data == 0

proc isDark*(mode: ThemeMode): bool =
  case mode
  of tmDark: true
  of tmLight: false
  of tmAuto: systemUsesDark()

proc dwmSetWindowAttribute(hwnd: HWND, attr: DWORD, value: pointer, size: DWORD): int32
  {.stdcall, dynlib: "dwmapi", importc: "DwmSetWindowAttribute".}

const
  DwmaDarkModeOld = 19         ## Windows 10 before build 19041
  DwmaDarkMode = 20
  DwmaCaptionColor = 35        ## Windows 11
  DwmaTextColor = 36

func colorRef(rgb: uint32): uint32 = ((rgb and 0xFF) shl 16) or (rgb and 0xFF00) or ((rgb shr 16) and 0xFF)   # 0x00BBGGRR

proc titleBar*(hwnd: HWND, dark: bool, captionRgb, textRgb: uint32) =
  ## Dark or light system title bar. Windows 10 only knows the dark switch, Windows 11 also takes the colours (as
  ## 0xRRGGBB); what the system does not know is ignored.
  var useDark: int32 = if dark: 1 else: 0
  if dwmSetWindowAttribute(hwnd, DwmaDarkMode, addr useDark, 4) != 0:
    discard dwmSetWindowAttribute(hwnd, DwmaDarkModeOld, addr useDark, 4)
  var cap = colorRef(captionRgb)
  var txt = colorRef(textRgb)
  discard dwmSetWindowAttribute(hwnd, DwmaCaptionColor, addr cap, 4)
  discard dwmSetWindowAttribute(hwnd, DwmaTextColor, addr txt, 4)
  # DWM keeps the old caption until the frame is recalculated
  discard SetWindowPos(hwnd, 0, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE or SWP_FRAMECHANGED)
  discard RedrawWindow(hwnd, nil, 0, RDW_FRAME or RDW_INVALIDATE or RDW_UPDATENOW)
  if GetForegroundWindow() == hwnd:                    # an active caption is drawn from cache: deactivate / activate redraws it
    discard SendMessageW(hwnd, WM_NCACTIVATE, 0, 0)
    discard SendMessageW(hwnd, WM_NCACTIVATE, 1, 0)

proc isThemeChange*(lParam: LPARAM): bool =
  ## WM_SETTINGCHANGE announces a colour change with the string "ImmersiveColorSet".
  lParam != 0 and $cast[LPWSTR](lParam) == "ImmersiveColorSet"
