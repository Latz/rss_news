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
  let (cr, cg, cb) = if alert: (0xF5, 0xA5, 0x24) else: (0x3D, 0xD6, 0xB5)
  let c = (n - 1) / 2
  for y in 0 ..< n:
    for x in 0 ..< n:
      let dx = x.float - c
      let dy = y.float - c
      let r = sqrt(dx * dx + dy * dy)
      var a = 0.0                   # coverage of the colour layer
      var bgA = 0.0
      if r <= 15.0: bgA = clamp(15.5 - r, 0.0, 1.0)
      if r >= 12.8 and r <= 15.0: a = max(a, clamp(min(r - 12.8, 15.0 - r) * 2.5, 0.0, 1.0))
      if r >= 6.2 and r <= 7.6: a = max(a, 0.55 * clamp(min(r - 6.2, 7.6 - r) * 2.5, 0.0, 1.0))
      let ang = arctan2(dy, dx)     # sweep: from straight up, 70 degrees clockwise
      let rel = ang + PI / 2
      if r < 13 and rel > 0 and rel < 1.22: a = max(a, 0.65 * (1 - rel / 1.22))
      if abs(rel) < 0.09 and r < 13 and r > 1: a = max(a, 0.95)
      let bx = x.float - 22.0
      let by = y.float - 9.5
      if bx * bx + by * by < 5.0: a = 1.0
      if alert:
        let ax = x.float - 25.0
        let ay = y.float - 6.0
        let ar = sqrt(ax * ax + ay * ay)
        if ar < 5.2: bgA = 1.0; a = 0.0
      let alphaT = max(bgA, a)
      if alphaT <= 0: continue
      # layers: dark disc, then the coloured layer on top, premultiplied
      var rr = 0x0B.float * (1 - a) * bgA + cr.float * a
      var gg = 0x16.float * (1 - a) * bgA + cg.float * a
      var bb = 0x1C.float * (1 - a) * bgA + cb.float * a
      var al = max(bgA, a)
      if alert:
        let ax = x.float - 25.0
        let ay = y.float - 6.0
        let ar = sqrt(ax * ax + ay * ay)
        if ar < 5.2:
          rr = 0xE5.float; gg = 0x48.float; bb = 0x4D.float; al = clamp(5.7 - ar, 0.0, 1.0)
          rr *= al; gg *= al; bb *= al
      px[y * n + x] = (uint32(al * 255) shl 24) or (uint32(clamp(rr, 0, 255)) shl 16) or
                      (uint32(clamp(gg, 0, 255)) shl 8) or uint32(clamp(bb, 0, 255))
  let color = CreateBitmap(n, n, 1, 32, addr px[0])
  let mask = CreateBitmap(n, n, 1, 1, nil)
  var ii: ICONINFO
  ii.fIcon = TRUE
  ii.hbmMask = mask
  ii.hbmColor = color
  result = CreateIconIndirect(addr ii)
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
  let t = newWideCString(title)
  for i in 0 ..< min(t.len, 63): nid.szInfoTitle[i] = cast[uint16](t[i])
  let b = newWideCString(text)
  for i in 0 ..< min(b.len, 255): nid.szInfo[i] = cast[uint16](b[i])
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
  proc add(m: HMENU, flags: int, id: int, text: string) =
    discard AppendMenuW(m, UINT(flags), UINT_PTR(id), newWideCString(text))
  menu.add(MF_STRING, MenuOpen, if pending > 0: "Open drawer (" & $pending & " pending)" else: "Open drawer")
  for i, a in apps:
    if i >= 60: break
    let label = a.appLabel.replace("&", "&&") & (if a.pending > 0: "  (" & $a.pending & ")" else: "")
    sub.add(MF_STRING or (if a.enabled: MF_CHECKED else: MF_UNCHECKED), MenuAppBase + i, label)
  if apps.len == 0: sub.add(MF_STRING or MF_GRAYED, 0, "(none yet)")
  discard AppendMenuW(sub, MF_SEPARATOR, 0, nil)
  sub.add(MF_STRING, MenuEditFeeds, "Edit feeds.txt…")
  discard AppendMenuW(menu, MF_POPUP, UINT_PTR(sub), newWideCString("Tracked Apps"))
  menu.add(MF_STRING, MenuCheck, "Check Now")
  menu.add(MF_STRING, MenuMarkAll, "Mark all as seen")
  discard AppendMenuW(menu, MF_SEPARATOR, 0, nil)
  menu.add(MF_STRING, MenuQuit, "Quit")
  var pt: POINT
  discard GetCursorPos(addr pt)
  discard SetForegroundWindow(hwnd)     # without it the menu does not close when clicking elsewhere
  result = int(TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON or TPM_BOTTOMALIGN, pt.x, pt.y, 0, hwnd, nil))
  discard PostMessageW(hwnd, WM_NULL, 0, 0)
