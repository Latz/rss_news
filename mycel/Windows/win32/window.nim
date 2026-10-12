## Win32-Fenster, Message-Pumpe und Eingabezustand (Zoom/Pan/Klick/Tasten).
##
## Die Fensterprozedur schreibt nur in `input`; die Hauptschleife konsumiert
## den Zustand pro Frame. Alle Pixelwerte sind Client-Pixel (physisch).
import std/[strutils, unicode]
import winim/lean
import ../pointer

type
  KeyEvent* = object
    vk*: int
    ctrl*, shift*: bool

  InputState* = object
    hwnd*: HWND
    widthPx*, heightPx*: int
    dpi*: float32
    mouseX*, mouseY*: int       ## letzte Mausposition (Client-Pixel)
    wheelNotches*: float32      ## aufsummierte Rad-Schritte seit letztem Frame
    wheelX*, wheelY*: int       ## Mausposition beim letzten Raddrehen
    dragDx*, dragDy*: int       ## aufsummierte Drag-Bewegung seit letztem Frame
    clicked*: bool              ## Linksklick (ohne nennenswerte Bewegung)
    clickX*, clickY*: int
    resized*: bool
    minimized*: bool
    quit*: bool
    keys*: seq[KeyEvent]        ## gedrueckte Tasten (inkl. Auto-Repeat)
    text*: string               ## eingegebener Text (UTF-8) seit dem letzten Frame
    pressed*: bool              ## Linke Maustaste wurde gedrueckt
    pressX*, pressY*: int
    highSurrogate: int

var input*: InputState
var tracker = initTracker(8)   # Schwelle wird mit der DPI neu gesetzt (siehe `updateDragThreshold`)

proc updateDragThreshold() =
  ## Drag-Schwelle aus Windows-Vorgabe (SM_CXDRAG) und aktueller DPI.
  tracker.threshold = dragThreshold(GetSystemMetrics(SM_CXDRAG).int, input.dpi.float)

const
  TitleBarDip* = 32'f32        ## Hoehe der eigenen Titelleiste
  CaptionButtonDip* = 46'f32   ## Breite je Fensterknopf (Minimieren, Maximieren, Schliessen)
  ResizeBorderDip = 6.0
  CornerRadiusDip* = 12'f32    ## Rundung der Fensterecken

let windowClassName = newWideCString("MyzelReaderWindow")

proc setDpiAwareness(ctx: pointer): BOOL
  {.stdcall, dynlib: "user32", importc: "SetProcessDpiAwarenessContext".}
proc rawWindowDpi(h: HWND): uint32
  {.stdcall, dynlib: "user32", importc: "GetDpiForWindow".}
proc legacyDpiAware(): BOOL
  {.stdcall, dynlib: "user32", importc: "SetProcessDPIAware".}

proc metricsForDpi(index: int32, dpi: uint32): int32
  {.stdcall, dynlib: "user32", importc: "GetSystemMetricsForDpi".}

proc windowDpi(h: HWND): uint32 =
  ## DPI des Fensters; 96, falls die API fehlt oder 0 liefert (Absicherung).
  let d = try: rawWindowDpi(h) except Exception: 96
  if d == 0: 96 else: d

proc loWordSigned(v: LPARAM): int = cast[int16](v and 0xFFFF).int
proc hiWordSigned(v: LPARAM): int = cast[int16]((v shr 16) and 0xFFFF).int

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT
    {.stdcall.} =
  case msg
  of WM_SIZE:
    input.minimized = wParam == SIZE_MINIMIZED
    if not input.minimized:
      input.widthPx = loWordSigned(lParam) and 0xFFFF
      input.heightPx = hiWordSigned(lParam) and 0xFFFF
      input.resized = true
      # Abgerundete Ecken per Fensterregion; maximiert eckig
      if wParam == SIZE_MAXIMIZED:
        SetWindowRgn(hwnd, 0, TRUE)
      else:
        let d = int32(2 * CornerRadiusDip * windowDpi(hwnd).float32 / 96)
        SetWindowRgn(hwnd, CreateRoundRectRgn(0, 0, input.widthPx.int32 + 1,
          input.heightPx.int32 + 1, d, d), TRUE)
    return 0
  of 0x02E0:  # WM_DPICHANGED: vorgeschlagenes Rechteck uebernehmen
    input.dpi = windowDpi(hwnd).float32
    updateDragThreshold()
    let r = cast[ptr RECT](lParam)
    SetWindowPos(hwnd, 0, r.left, r.top, r.right - r.left, r.bottom - r.top,
      SWP_NOZORDER or SWP_NOACTIVATE)
    input.resized = true
    return 0
  of WM_MOUSEMOVE:
    let x = loWordSigned(lParam)
    let y = hiWordSigned(lParam)
    let (dx, dy) = tracker.move(x, y)   # erst nach Ueberschreiten der Schwelle != 0
    input.dragDx += dx
    input.dragDy += dy
    input.mouseX = x
    input.mouseY = y
    return 0
  of WM_LBUTTONDOWN:
    SetCapture(hwnd)
    input.pressed = true
    input.pressX = loWordSigned(lParam)
    input.pressY = hiWordSigned(lParam)
    tracker.press(input.pressX, input.pressY)
    return 0
  of WM_LBUTTONUP:
    if tracker.isDown:
      ReleaseCapture()
      if tracker.release() == peClick:
        input.clicked = true
        input.clickX = loWordSigned(lParam)
        input.clickY = hiWordSigned(lParam)
    return 0
  of WM_MOUSEWHEEL:
    var pt = POINT(x: loWordSigned(lParam).int32, y: hiWordSigned(lParam).int32)
    ScreenToClient(hwnd, addr pt)
    input.wheelX = pt.x
    input.wheelY = pt.y
    input.wheelNotches += cast[int16]((wParam shr 16) and 0xFFFF).float32 / 120.0
    return 0
  of WM_KEYDOWN:
    input.keys.add KeyEvent(vk: wParam.int, ctrl: GetKeyState(VK_CONTROL) < 0,
      shift: GetKeyState(VK_SHIFT) < 0)
    return 0
  of WM_CHAR:
    # UTF-16-Code-Unit nach UTF-8; Steuerzeichen (Backspace, Enter, Ctrl+X) ignorieren
    let u = wParam.int
    if u >= 0xD800 and u <= 0xDBFF:
      input.highSurrogate = u
    elif u >= 0xDC00 and u <= 0xDFFF:
      if input.highSurrogate != 0:
        let cp = 0x10000 + ((input.highSurrogate - 0xD800) shl 10) + (u - 0xDC00)
        input.text.add Rune(cp).toUTF8
      input.highSurrogate = 0
    elif u >= 32 and u != 127:
      input.text.add Rune(u).toUTF8
    return 0
  of 0x0024:  # WM_GETMINMAXINFO: Mindestgroesse 640x400 DIP, DPI-skaliert
    let mm = cast[ptr MINMAXINFO](lParam)
    let scale = windowDpi(hwnd).float / 96.0
    mm.ptMinTrackSize.x = int32(640.0 * scale)
    mm.ptMinTrackSize.y = int32(400.0 * scale)
    return 0
  of 0x0083:  # WM_NCCALCSIZE: Client = ganzes Fenster (rahmenlos); maximiert den Rahmenueberstand abziehen
    if wParam != 0:
      if IsZoomed(hwnd) != 0:
        let dpi = windowDpi(hwnd)
        let frame = metricsForDpi(SM_CXSIZEFRAME, dpi) + metricsForDpi(92, dpi)  # + SM_CXPADDEDBORDER
        let r = cast[ptr NCCALCSIZE_PARAMS](lParam)
        r.rgrc[0].left += frame
        r.rgrc[0].right -= frame
        r.rgrc[0].top += frame
        r.rgrc[0].bottom -= frame
      return 0
    return DefWindowProcW(hwnd, msg, wParam, lParam)
  of WM_NCHITTEST:
    var pt = POINT(x: loWordSigned(lParam).int32, y: hiWordSigned(lParam).int32)
    ScreenToClient(hwnd, addr pt)
    let scale = windowDpi(hwnd).float / 96.0
    let b = int32(ResizeBorderDip * scale)
    let w = input.widthPx.int32
    let h = input.heightPx.int32
    if IsZoomed(hwnd) == 0:
      let left = pt.x < b
      let right = pt.x >= w - b
      let top = pt.y < b
      let bottom = pt.y >= h - b
      if top and left: return HTTOPLEFT
      if top and right: return HTTOPRIGHT
      if bottom and left: return HTBOTTOMLEFT
      if bottom and right: return HTBOTTOMRIGHT
      if left: return HTLEFT
      if right: return HTRIGHT
      if top: return HTTOP
      if bottom: return HTBOTTOM
    let buttonsLeft = w - int32(3 * CaptionButtonDip * scale)
    if pt.y < int32(TitleBarDip * scale) and pt.x < buttonsLeft: return HTCAPTION
    return HTCLIENT
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    ValidateRect(hwnd, nil)
    return 0
  of WM_DESTROY:
    input.quit = true
    PostQuitMessage(0)
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

proc createMainWindow*(title: string, widthDip, heightDip: int): HWND =
  ## Aktiviert Per-Monitor-DPI-Awareness (v2) und erzeugt das Hauptfenster.
  # Per-Monitor-v2; auf aelteren Windows-Versionen System-DPI-Awareness als Rueckfall
  if setDpiAwareness(cast[pointer](-4)) == 0: discard legacyDpiAware()
  let inst = GetModuleHandleW(nil)
  var wc = WNDCLASSEXW(
    cbSize: sizeof(WNDCLASSEXW).UINT,
    style: CS_HREDRAW or CS_VREDRAW,
    lpfnWndProc: wndProc,
    hInstance: inst,
    hCursor: LoadCursorW(0, IDC_ARROW),
    lpszClassName: windowClassName)
  if RegisterClassExW(addr wc) == 0:
    raise newException(OSError, "RegisterClassExW fehlgeschlagen")
  let wtitle = newWideCString(title)
  # NOREDIRECTIONBITMAP: kein GDI-Hintergrundpuffer unter dem Glas (sonst scheint er grau/weiss durch)
  result = CreateWindowExW(WS_EX_NOREDIRECTIONBITMAP, windowClassName, wtitle, WS_POPUP or WS_THICKFRAME or WS_MINIMIZEBOX or WS_MAXIMIZEBOX or WS_SYSMENU,
    CW_USEDEFAULT, CW_USEDEFAULT, widthDip.int32, heightDip.int32, 0, 0, inst, nil)
  if result == 0:
    raise newException(OSError, "CreateWindowExW fehlgeschlagen")
  input.hwnd = result
  input.dpi = windowDpi(result).float32
  updateDragThreshold()
  # Fenstergroesse an die DPI des Zielmonitors anpassen
  let scale = input.dpi / 96.0
  var work: RECT
  SystemParametersInfoW(SPI_GETWORKAREA, 0, addr work, 0)
  let winW = min(int32(widthDip.float32 * scale), work.right - work.left)
  let winH = min(int32(heightDip.float32 * scale), work.bottom - work.top)
  SetWindowPos(result, 0, work.left + (work.right - work.left - winW) div 2,
    work.top + (work.bottom - work.top - winH) div 2, winW, winH, SWP_NOZORDER)
  var rc: RECT
  GetClientRect(result, addr rc)
  input.widthPx = rc.right - rc.left
  input.heightPx = rc.bottom - rc.top
  ShowWindow(result, SW_SHOW)
  UpdateWindow(result)

proc pumpMessages*() =
  ## Verarbeitet alle anstehenden Fenster-Nachrichten ohne zu blockieren.
  var msg: MSG
  while PeekMessageW(addr msg, 0, 0, 0, PM_REMOVE) != 0:
    if msg.message == WM_QUIT:
      input.quit = true
    TranslateMessage(addr msg)
    DispatchMessageW(addr msg)

proc beginFrame*() =
  ## Setzt die Pro-Frame-Akkumulatoren zurueck (nach dem Konsumieren aufrufen).
  input.wheelNotches = 0
  input.dragDx = 0
  input.dragDy = 0
  input.clicked = false
  input.resized = false
  input.keys.setLen(0)
  input.text.setLen(0)
  input.pressed = false


proc clipboardText*(): string =
  ## Text aus der Zwischenablage (CF_UNICODETEXT) als UTF-8; "" wenn keiner da ist.
  if OpenClipboard(input.hwnd) == 0: return ""
  defer: CloseClipboard()
  let h = GetClipboardData(13)  # CF_UNICODETEXT
  if h == 0: return ""
  let p = GlobalLock(h)
  if p.isNil: return ""
  defer: GlobalUnlock(h)
  let w = cast[ptr UncheckedArray[uint16]](p)
  var units: seq[uint16]
  var i = 0
  while w[i] != 0 and i < 4096:
    units.add w[i]
    inc i
  result = ""
  var k = 0
  while k < units.len:
    var cp = units[k].int
    if cp >= 0xD800 and cp <= 0xDBFF and k + 1 < units.len:
      cp = 0x10000 + ((cp - 0xD800) shl 10) + (units[k + 1].int - 0xDC00)
      inc k
    result.add Rune(cp).toUTF8
    inc k

proc shellExecuteW(hwnd: HWND, verb, file: WideCString, params, dir: pointer, show: int32): int
  {.stdcall, dynlib: "shell32.dll", importc: "ShellExecuteW".}

proc openUrl*(url: string) =
  ## Oeffnet einen http(s)-Link im Standardbrowser (nur auf ausdruecklichen Klick).
  if not (url.startsWith("http://") or url.startsWith("https://")): return
  let verb = newWideCString("open")
  let file = newWideCString(url)
  discard shellExecuteW(input.hwnd, verb, file, nil, nil, 1)
