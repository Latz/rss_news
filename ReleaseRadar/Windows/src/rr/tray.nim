## The notification-area icon (Shell_NotifyIconW): a generated radar icon (calm / alert), tooltip, balloon
## and the context menu. No resources are needed: the icons are drawn into a 32x32 bitmap at start.
import std/[math, strutils]
import winim/lean
import winim/inc/shellapi
import store

const
  WmTray* = WM_APP + 1
  TrayId = 1.UINT
  MenuOpen* = 1
  MenuEditFeeds* = 2
  MenuCheck* = 3
  MenuMarkAll* = 4
  MenuQuit* = 5
  MenuAppBase* = 100                ## tracked app i has the command MenuAppBase + i

type
  TrayIcons* = object
    calm*, alert*: HICON

proc makeIcon(alert: bool): HICON =
  ## Radar: dark disc, ring, inner ring, sweep wedge and a blip; the alert variant is amber with a red dot.
  const n = 32
  var px: array[n * n, uint32]
  let (colorRed, colorGreen, colorBlue) = if alert: (0xF5, 0xA5, 0x24) else: (0x3D, 0xD6, 0xB5)
  let centre = (n - 1) / 2
  for y in 0 ..< n:
    for x in 0 ..< n:
      let dx = x.float - centre
      let dy = y.float - centre
      let radius = sqrt(dx * dx + dy * dy)
      var coverage = 0.0                   # coverage of the colour layer
      var bgA = 0.0
      if radius <= 15.0: bgA = clamp(15.5 - radius, 0.0, 1.0)
      if radius >= 12.8 and radius <= 15.0: coverage = max(coverage, clamp(min(radius - 12.8, 15.0 - radius) * 2.5, 0.0, 1.0))
      if radius >= 6.2 and radius <= 7.6: coverage = max(coverage, 0.55 * clamp(min(radius - 6.2, 7.6 - radius) * 2.5, 0.0, 1.0))
      let ang = arctan2(dy, dx)     # sweep: from straight up, 70 degrees clockwise
      let rel = ang + PI / 2
      if radius < 13 and rel > 0 and rel < 1.22: coverage = max(coverage, 0.65 * (1 - rel / 1.22))
      if abs(rel) < 0.09 and radius < 13 and radius > 1: coverage = max(coverage, 0.95)
      let boxX = x.float - 22.0
      let boxY = y.float - 9.5
      if boxX * boxX + boxY * boxY < 5.0: coverage = 1.0
      if alert:
        let ax = x.float - 25.0
        let ay = y.float - 6.0
        let angularRadius = sqrt(ax * ax + ay * ay)
        if angularRadius < 5.2: bgA = 1.0; coverage = 0.0
      let alphaT = max(bgA, coverage)
      if alphaT <= 0: continue
      # layers: dark disc, then the coloured layer on top, premultiplied
      var redValue = 0x0B.float * (1 - coverage) * bgA + colorRed.float * coverage
      var greenValue = 0x16.float * (1 - coverage) * bgA + colorGreen.float * coverage
      var blueValue = 0x1C.float * (1 - coverage) * bgA + colorBlue.float * coverage
      var alpha = max(bgA, coverage)
      if alert:
        let ax = x.float - 25.0
        let ay = y.float - 6.0
        let angularRadius = sqrt(ax * ax + ay * ay)
        if angularRadius < 5.2:
          redValue = 0xE5.float; greenValue = 0x48.float; blueValue = 0x4D.float; alpha = clamp(5.7 - angularRadius, 0.0, 1.0)
          redValue *= alpha; greenValue *= alpha; blueValue *= alpha
      px[y * n + x] = (uint32(alpha * 255) shl 24) or (uint32(clamp(redValue, 0, 255)) shl 16) or
                      (uint32(clamp(greenValue, 0, 255)) shl 8) or uint32(clamp(blueValue, 0, 255))
  let color = CreateBitmap(n, n, 1, 32, addr px[0])
  let mask = CreateBitmap(n, n, 1, 1, nil)
  var iconInfo: ICONINFO
  iconInfo.fIcon = TRUE
  iconInfo.hbmMask = mask
  iconInfo.hbmColor = color
  result = CreateIconIndirect(addr iconInfo)
  DeleteObject(color)
  DeleteObject(mask)

proc makeIcons*(): TrayIcons = TrayIcons(calm: makeIcon(false), alert: makeIcon(true))

proc fill(nid: var NOTIFYICONDATAW, hwnd: HWND) =
  nid.cbSize = DWORD(sizeof(NOTIFYICONDATAW))
  nid.hWnd = hwnd
  nid.uID = TrayId

proc setTip(nid: var NOTIFYICONDATAW, tip: string) =
  let w = newWideCString(tip)
  let n = min(w.len, 127)
  for i in 0 ..< n: nid.szTip[i] = cast[uint16](w[i])
  nid.szTip[n] = 0

proc trayAdd*(hwnd: HWND, icon: HICON, tip: string): bool =
  var nid: NOTIFYICONDATAW
  nid.fill(hwnd)
  nid.uFlags = NIF_ICON or NIF_MESSAGE or NIF_TIP
  nid.uCallbackMessage = WmTray
  nid.hIcon = icon
  nid.setTip(tip)
  Shell_NotifyIconW(NIM_ADD, addr nid) != 0

proc trayUpdate*(hwnd: HWND, icon: HICON, tip: string) =
  var nid: NOTIFYICONDATAW
  nid.fill(hwnd)
  nid.uFlags = NIF_ICON or NIF_TIP
  nid.hIcon = icon
  nid.setTip(tip)
  discard Shell_NotifyIconW(NIM_MODIFY, addr nid)

proc trayBalloon*(hwnd: HWND, title, text: string) =
  var nid: NOTIFYICONDATAW
  nid.fill(hwnd)
  nid.uFlags = NIF_INFO
  nid.dwInfoFlags = NIIF_INFO
  let wideTitle = newWideCString(title)
  for i in 0 ..< min(wideTitle.len, 63): nid.szInfoTitle[i] = cast[uint16](wideTitle[i])
  let wide = newWideCString(text)
  for i in 0 ..< min(wide.len, 255): nid.szInfo[i] = cast[uint16](wide[i])
  discard Shell_NotifyIconW(NIM_MODIFY, addr nid)

proc trayRemove*(hwnd: HWND) =
  var nid: NOTIFYICONDATAW
  nid.fill(hwnd)
  discard Shell_NotifyIconW(NIM_DELETE, addr nid)

proc showMenu*(hwnd: HWND, apps: seq[App], pending: int): int =
  ## The tray context menu; returns the chosen command (0 = none).
  let menu = CreatePopupMenu()
  let sub = CreatePopupMenu()
  defer:
    DestroyMenu(sub)
    DestroyMenu(menu)
  proc add(popupMenu: HMENU, flags: int, id: int, text: string) =
    discard AppendMenuW(popupMenu, UINT(flags), UINT_PTR(id), newWideCString(text))
  menu.add(MF_STRING, MenuOpen, if pending > 0: "Open drawer (" & $pending & " pending)" else: "Open drawer")
  for i, app in apps:
    if i >= 60: break
    let label = app.appLabel.replace("&", "&&") & (if app.pending > 0: "  (" & $app.pending & ")" else: "")
    sub.add(MF_STRING or (if app.enabled: MF_CHECKED else: MF_UNCHECKED), MenuAppBase + i, label)
  if apps.len == 0: sub.add(MF_STRING or MF_GRAYED, 0, "(none yet)")
  discard AppendMenuW(sub, MF_SEPARATOR, 0, nil)
  sub.add(MF_STRING, MenuEditFeeds, "Edit feeds.txt…")
  discard AppendMenuW(menu, MF_POPUP, UINT_PTR(sub), newWideCString("Tracked Apps"))
  menu.add(MF_STRING, MenuCheck, "Check Now")
  menu.add(MF_STRING, MenuMarkAll, "Mark all as seen")
  discard AppendMenuW(menu, MF_SEPARATOR, 0, nil)
  menu.add(MF_STRING, MenuQuit, "Quit")
  var point: POINT
  discard GetCursorPos(addr point)
  discard SetForegroundWindow(hwnd)     # without it the menu does not close when clicking elsewhere
  result = int(TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON or TPM_BOTTOMALIGN, point.x, point.y, 0, hwnd, nil))
  discard PostMessageW(hwnd, WM_NULL, 0, 0)
