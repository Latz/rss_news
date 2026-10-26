## The "Read Later" box: a small borderless popover listing the saved articles,
## drawn with Direct2D/DirectWrite on the UI thread (its own Gpu, repainted only
## on input -- the content is static). Click a card to open it (and drop it from
## the list); entries are removed only that way. A header button exports.
## Closes on Esc or when it loses the foreground.

import std/[os, times]
import winim/lean
import winim/inc/commdlg   # GetSaveFileNameW
import winim/shell
import ./wincontrols
import ../config/readlaterstore
import ../theme
import ../tickerlayout
import ../tickerwindow/gpu

const
  BOX_CLASS = "InfoDriftReadLater"   # window class name
  BoxW = 450                           # outer size in px
  BoxH = 600
  HeaderH   = 56'f32   # header band with title and buttons
  CardH     = 64'f32
  CardGap   = 8'f32
  MarginPx  = 10'f32   # card inset from the window edge
  WheelStep = 72'f32   # px scrolled per wheel notch
  BtnH      = 28'f32
  ExportBtnW = 70'f32

type
  Rectf = tuple[left, top, right, bottom: float32]
  HitKind = enum hkCard, hkExport
  Hit = object
    rect: Rectf
    kind: HitKind
    index: int   # card index into gEntries (unused for header buttons)

var
  gBox: HWND                    # 0 while closed; guards against a second window
  gGpu: Gpu
  gPalette: Palette
  gFmt, gFmtBold, gFmtSmall, gFmtCenter: ComP   # DirectWrite formats: label, title, caption, empty-state message
  gEntries: seq[ReadLaterEntry]
  gHits: seq[Hit]               # hit rectangles of the last painted frame (client coordinates)
  gHover = -1                   # index into gHits under the cursor, -1 = none
  gScroll: float32              # px the card list is scrolled down
  gStatus: string               # short result of the last action, shown in the header
  gDialogOpen: bool             # a file dialog is up: losing the foreground must not close the box

proc rgb(packedRgb: int, alpha: float32 = 1.0): ColorF =
  ## 0xRRGGBB -> Direct2D colour.
  color((packedRgb shr 16) and 0xFF, (packedRgb shr 8) and 0xFF, packedRgb and 0xFF, alpha)

proc brushColors(palette: Palette): array[Brush, ColorF] =
  ## Same roles as the ticker's brushes; the card background is a tint of bg towards the text colour.
  [brNew: rgb(palette.newColor), brOld: rgb(palette.oldColor), brNormal: rgb(palette.text),
   brAccent: rgb(palette.accent), brHamBg: rgb(blend(palette.bg, palette.text, 9)), brHamIcon: rgb(palette.hamIcon),
   brLoad: rgb(palette.loadColor), brHighlight: rgb(palette.highlightColor),
   brGlow: rgb(palette.highlightColor, 0)]

func contains(rect: Rectf, x, y: float32): bool =
  x >= rect.left and x < rect.right and y >= rect.top and y < rect.bottom

proc contentHeight(): float32 =
  gEntries.len.float32 * (CardH + CardGap) + CardGap

proc maxScroll(): float32 =
  max(0'f32, contentHeight() - (BoxH.float32 - HeaderH))

proc clampScroll() =
  gScroll = clamp(gScroll, 0'f32, maxScroll())

proc drawText(deviceContext: ComP, fmt: ComP, text: string, x, y, w, h: float32, brush: ComP) =
  ## One-line text in the box (x, y, w, h); the format centres it vertically.
  var layout = createLayout(fmt, toUtf16Z(text), w, h)
  if layout == nil: return
  drawLayout(deviceContext, x, y, layout, brush)
  release(layout)

proc button(deviceContext: ComP, label: string, rect: Rectf, kind: HitKind, hovered: bool) =
  ## Header button: tinted rectangle with a label; also registers its hit rectangle.
  fillRect(deviceContext, rect.left, rect.top, rect.right, rect.bottom,
           if hovered: gGpu.brushes[brAccent] else: gGpu.brushes[brHamBg])
  drawText(deviceContext, gFmt, label, rect.left + 10, rect.top, rect.right - rect.left - 10, BtnH,
           if hovered: gGpu.brushes[brHamIcon] else: gGpu.brushes[brNormal])
  gHits.add(Hit(rect: rect, kind: kind))

proc paint() =
  ## Draws the whole box and rebuilds gHits. Fully redraws every time: it is cheap
  ## (a screenful of cards) and only runs in response to input.
  if gGpu.deviceContext == nil: return
  var client: RECT
  discard GetClientRect(gBox, addr client)
  let boxW = (client.right - client.left).float32
  let boxH = (client.bottom - client.top).float32
  if not resizeGpu(gGpu, client.right - client.left, client.bottom - client.top): return
  let deviceContext = gGpu.deviceContext
  # what the cursor is over, from the previous frame's hit list (which is rebuilt below)
  let hasHover = gHover >= 0 and gHover < gHits.len
  let hoverKind = if hasHover: gHits[gHover].kind else: hkCard
  let hoverCard = if hasHover and hoverKind == hkCard: gHits[gHover].index else: -1
  gHits.setLen(0)

  gGpu.beginFrame()
  clear(deviceContext, rgb(gPalette.bg))

  # card list, clipped below the header
  if gEntries.len == 0:
    drawText(deviceContext, gFmtCenter, "No saved articles yet.", 0, HeaderH, boxW, boxH - HeaderH, gGpu.brushes[brOld])
  else:
    pushClip(deviceContext, 0, HeaderH, boxW, boxH)
    for idx, entry in gEntries:
      let top = HeaderH + CardGap + idx.float32 * (CardH + CardGap) - gScroll
      if top + CardH < HeaderH or top > boxH: continue   # off-screen
      let card: Rectf = (MarginPx, top, boxW - MarginPx, top + CardH)
      let cardHot = hasHover and hoverCard == idx
      fillRect(deviceContext, card.left, card.top, card.right, card.bottom, gGpu.brushes[brHamBg])
      if cardHot:   # accent edge on the hovered card
        fillRect(deviceContext, card.left, card.top, card.left + 3, card.bottom, gGpu.brushes[brAccent])
      let textW = card.right - card.left - 24
      pushClip(deviceContext, card.left, card.top, card.right, card.bottom)
      drawText(deviceContext, gFmtBold, entry.title, card.left + 14, top + 6, textW, 28, gGpu.brushes[brNormal])
      let caption = (if entry.source.len > 0: entry.source & "  ·  " else: "") & relativeAge(entry.savedAt)
      drawText(deviceContext, gFmtSmall, caption, card.left + 14, top + 34, textW, 22, gGpu.brushes[brOld])
      popClip(deviceContext)
      gHits.add(Hit(rect: card, kind: hkCard, index: idx))
    popClip(deviceContext)

  # header drawn last so scrolled cards never show through it
  fillRect(deviceContext, 0, 0, boxW, HeaderH, gGpu.brushes[brHamBg])
  drawText(deviceContext, gFmtBold, "📥 Read Later", 16, 0, 160, HeaderH, gGpu.brushes[brNormal])
  let countText = $gEntries.len & (if gStatus.len > 0: "  ·  " & gStatus else: "")
  drawText(deviceContext, gFmtSmall, countText, 150, 0, boxW - 150 - 16 - ExportBtnW - 16, HeaderH,
           gGpu.brushes[brOld])
  let btnTop = (HeaderH - BtnH) / 2
  let exportRect: Rectf = (boxW - 16 - ExportBtnW, btnTop, boxW - 16, btnTop + BtnH)
  button(deviceContext, "Export", exportRect, hkExport, hasHover and hoverKind == hkExport)

  if gGpu.endDrawFrame() >= 0: discard gGpu.presentFrame()

proc reload() =
  ## Re-reads the list from disk and repaints.
  gEntries = loadReadLater()
  clampScroll()
  gHover = -1
  InvalidateRect(gBox, nil, FALSE)

proc hitAt(x, y: float32): int =
  ## Index into gHits of the topmost hit rectangle under (x, y), or -1. Cards
  ## scrolled under the header are not clickable there.
  if y < HeaderH:
    for idx, hit in gHits:
      if hit.kind == hkExport and hit.rect.contains(x, y): return idx
    return -1
  for idx, hit in gHits:
    if hit.kind == hkCard and hit.rect.contains(x, y): return idx
  -1

proc exportList() =
  ## Save-as dialog, then writes the list as Markdown.
  if gEntries.len == 0:
    gStatus = "nothing to export"; return
  var fileBuf: array[MAX_PATH, WCHAR]
  let defaultName = newWideCString("read_later.md")
  for i in 0 ..< min(defaultName.len, MAX_PATH - 1): fileBuf[i] = WCHAR(defaultName[i])
  let filter = newWideCString("Markdown (*.md)\0*.md\0")
  var ofn: OPENFILENAMEW
  ofn.lStructSize = DWORD(sizeof(OPENFILENAMEW))
  ofn.hwndOwner   = gBox
  ofn.lpstrFilter = filter
  ofn.lpstrFile   = cast[LPWSTR](addr fileBuf[0])
  ofn.nMaxFile    = MAX_PATH
  ofn.lpstrDefExt = newWideCString("md")
  ofn.Flags       = OFN_OVERWRITEPROMPT or OFN_PATHMUSTEXIST
  gDialogOpen = true
  let accepted = GetSaveFileNameW(addr ofn) != 0
  gDialogOpen = false
  if not accepted: return
  try:
    writeFile($cast[WideCString](addr fileBuf[0]), exportMarkdown(gEntries))
    gStatus = "exported"
  except CatchableError:
    gStatus = "export failed"

proc activate(hit: Hit) =
  ## Runs the action of a clicked hit rectangle.
  case hit.kind
  of hkCard:
    let entry = gEntries[hit.index]
    let opened = ShellExecuteW(HWND(0), newWideCString("open"), newWideCString(entry.url),
                               nil, nil, SW_SHOWNORMAL)
    if cast[int](opened) > 32:   # <= 32 is an error code: keep the entry
      discard removeReadLater(entry.id)   # opened = read
      gStatus = ""
    else:
      gStatus = "could not open"
  of hkExport:
    exportList()
  reload()

proc freeResources() =
  releaseGpu(gGpu)
  release(gFmt); release(gFmtBold); release(gFmtSmall); release(gFmtCenter)

proc boxWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_PAINT:
    discard ValidateRect(hwnd, nil)
    paint()
    result = 0
  of WM_ERASEBKGND:   # no GDI surface (NOREDIRECTIONBITMAP); Direct2D clears the frame
    result = 1
  of WM_MOUSEMOVE:
    let x = float32(int16(lParam and 0xFFFF))
    let y = float32(int16((lParam shr 16) and 0xFFFF))
    let newHover = hitAt(x, y)
    if newHover != gHover:
      gHover = newHover
      InvalidateRect(hwnd, nil, FALSE)
    var track: TTRACKMOUSEEVENT   # ask for WM_MOUSELEAVE to clear the hover
    track.cbSize    = DWORD(sizeof(TTRACKMOUSEEVENT))
    track.dwFlags   = TME_LEAVE
    track.hwndTrack = hwnd
    discard TrackMouseEvent(addr track)
    discard SetCursor(LoadCursorW(HINSTANCE(0), if newHover >= 0: IDC_HAND else: IDC_ARROW))
    result = 0
  of WM_MOUSELEAVE:
    gHover = -1
    InvalidateRect(hwnd, nil, FALSE)
    result = 0
  of WM_MOUSEWHEEL:
    let notches = float32(int16((wParam shr 16) and 0xFFFF)) / 120
    gScroll -= notches * WheelStep
    clampScroll()
    gHover = -1   # the cards moved under the cursor; the next mouse move re-targets
    InvalidateRect(hwnd, nil, FALSE)
    result = 0
  of WM_LBUTTONUP:
    let x = float32(int16(lParam and 0xFFFF))
    let y = float32(int16((lParam shr 16) and 0xFFFF))
    let idx = hitAt(x, y)
    if idx >= 0:
      let hit = gHits[idx]   # copied: activate() reloads and the list changes
      activate(hit)
    result = 0
  of WM_KEYDOWN:
    case wParam.int
    of VK_ESCAPE: DestroyWindow(hwnd)
    else: discard
    result = 0
  of WM_ACTIVATE:   # lost the foreground (clicked elsewhere, browser opened): close
    if LOWORD(wParam) == WA_INACTIVE and not gDialogOpen:
      DestroyWindow(hwnd)
    result = 0
  of WM_DESTROY:
    gBox = 0
    freeResources()
    result = 0
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc showReadLaterBox*(owner: HWND, palette: Palette, fontFamily: string) =
  ## Opens the box next to `owner` (the ticker), or brings it to the front if it is
  ## already open. Loads the list fresh each time.
  if gBox != 0:
    discard SetForegroundWindow(gBox)
    return
  gPalette = palette
  gEntries = loadReadLater()
  gScroll = 0; gHover = -1; gStatus = ""; gHits.setLen(0)

  # below the ticker if it fits on its monitor, else above; clamped horizontally
  var ownerRect: RECT
  discard GetWindowRect(owner, addr ownerRect)
  var monitorInfo: MONITORINFO
  monitorInfo.cbSize = DWORD(sizeof(MONITORINFO))
  discard GetMonitorInfoW(MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST), addr monitorInfo)
  let work = monitorInfo.rcWork
  let x = clamp(ownerRect.left, work.left, max(work.left, work.right - BoxW))
  var y = ownerRect.bottom + 6
  if y + BoxH > work.bottom: y = max(work.top, ownerRect.top - 6 - BoxH)

  registerDialogClass(BOX_CLASS, boxWndProc)
  gBox = CreateWindowExW(
    DWORD(WS_EX_TOPMOST or WS_EX_TOOLWINDOW or WS_EX_NOREDIRECTIONBITMAP),
    BOX_CLASS, "Read Later", DWORD(WS_POPUP), x, y, BoxW, BoxH, 0, 0, GetModuleHandleW(nil), nil)
  if gBox == 0: return

  let family = if fontFamily.len > 0: fontFamily else: "Segoe UI"
  gFmt      = createFormat(family, false, 14, false)
  gFmtBold  = createFormat(family, true, 14, false)
  gFmtSmall = createFormat(family, false, 12, false)
  gFmtCenter = createFormat(family, false, 14, true)
  if not initGpu(gGpu, gBox, BoxW, BoxH, brushColors(palette)):
    DestroyWindow(gBox)
    return
  discard ShowWindow(gBox, SW_SHOW)
  discard SetForegroundWindow(gBox)
  discard SetFocus(gBox)
  InvalidateRect(gBox, nil, FALSE)
