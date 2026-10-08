## EchoChamber - how differently do publishers cover the same story? Win32 window, Direct2D rendering,
## message-driven (no idle timers).
##   left : stories (the same event from >= 2 publishers) with a sceptical..optimistic scale, most divided first
##   right: the selected story - most sceptical vs. most optimistic article, differing wording, every article
import std/[unicode, strutils, times, os, tables, algorithm]
import winim/lean
import winim/inc/shellapi
import winsys
import echochamber/[d2d, model, worker, contrast, habits, config, aiclient, usage, aititles, feedlist, feedcheck]

proc DwmSetWindowAttribute(h: HWND, a: DWORD, p: pointer, sz: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc DwmExtendFrameIntoClientArea(h: HWND, m: ptr array[4, int32]): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc RtlGetVersion(p: ptr OSVERSIONINFOW): int32 {.stdcall, dynlib: "ntdll.dll", importc.}
proc SetProcessDpiAwarenessContext(c: HANDLE): WINBOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetDpiForWindow(h: HWND): UINT {.stdcall, dynlib: "user32.dll", importc.}

const
  marginX = 24'f32
  headerH = 78'f32
  footerH = 34'f32
  listW = 400'f32
  WM_DPICHANGED = 0x02E0
  wheelStep = 70'f32
  sortW = 190'f32               # width of the sort control, top right; the AI usage sits left of it

type Theme = object
  bg, panel, grid, gridStrong, text, dim, faint, tipBg, tipBorder, accent, sceptic, optimist, pillText: D2DColor

let
  darkTheme = Theme(bg: rgb(0x14161B), panel: rgb(0x1B1E25, 0.62), grid: rgb(0xFFFFFF, 0.06),
    gridStrong: rgb(0xFFFFFF, 0.18), text: rgb(0xEEF0F5), dim: rgb(0x9BA4B5), faint: rgb(0x687083),
    tipBg: rgb(0x242831), tipBorder: rgb(0x3A4150), accent: rgb(0x6EA8FE),
    sceptic: rgb(0xF28B82), optimist: rgb(0x81C995), pillText: rgb(0x1B1E25))
  lightTheme = Theme(bg: rgb(0xF3F4F7), panel: rgb(0xFFFFFF, 0.70), grid: rgb(0x000000, 0.07),
    gridStrong: rgb(0x000000, 0.22), text: rgb(0x1B1E25), dim: rgb(0x4A5163), faint: rgb(0x8A92A3),
    tipBg: rgb(0xFFFFFF), tipBorder: rgb(0xC9CEDA), accent: rgb(0x2F6FE0),
    sceptic: rgb(0xC5221F), optimist: rgb(0x188038), pillText: rgb(0xFFFFFF))

var
  hwnd: HWND
  d2dF, dwF, rt, br: Com
  fTitle, fBody, fSmall, fAxisC, fTitleC, fAxisR, fAxisL, fQuad, fBig, fHead, fRow, fRowN: Com
  theme = darkTheme
  mica: bool
  scale = 1.0'f32               # physical px per DIP
  winW, winH = 0'f32            # client size in DIPs
  pts: seq[Dot]
  mouseX, mouseY = -1'f32       # DIPs; negative = outside the window
  tracking = false
  hotK = (-1, -1, -1)           # (kind, idx, aux) of the click target under the mouse, to repaint only on change
  status = "Starting…"
  clusters: seq[ClusterInfo]
  clMembers: seq[seq[int32]]       # per cluster: indices into pts
  clOf: seq[int32]                 # per point: cluster index or -1
  idToIdx = initTable[string, int32]()
  storyTitles: Table[string, string]   # cluster id -> title written by the AI (titles.json)

let traceOn = existsEnv("ECHO_TRACE")

proc stage(name: string) =
  ## ECHO_TRACE=1: append "ms since process creation  stage" to %TEMP%\echochamber_trace.txt
  if not traceOn: return
  var c, e, k, u, now: FILETIME
  discard GetProcessTimes(GetCurrentProcess(), addr c, addr e, addr k, addr u)
  GetSystemTimeAsFileTime(addr now)
  let t0 = (uint64(c.dwHighDateTime) shl 32) or uint64(c.dwLowDateTime)
  let t1 = (uint64(now.dwHighDateTime) shl 32) or uint64(now.dwLowDateTime)
  let f = open(getTempDir() / "echochamber_trace.txt", fmAppend)
  f.writeLine($(int((t1 - t0) div 10000)) & " ms  " & name)
  f.close()

proc addPoint(p: Dot) =
  idToIdx[p.id] = int32(pts.len)
  pts.add p

# ---- device resources ---------------------------------------------------------------------------
proc releaseTarget() =
  release(br); br = nil
  release(rt); rt = nil

proc createTarget(): bool =
  var rc: RECT
  GetClientRect(hwnd, addr rc)
  rt = createHwndRenderTarget(d2dF, hwnd, uint32(max(1, rc.right)), uint32(max(1, rc.bottom)), 96 * scale, mica)
  if rt == nil: return false
  setTextAA(rt, 1)   # ClearType is unreliable on alpha targets; grayscale text everywhere
  br = createBrush(rt, rgb(0xFFFFFF))
  true

proc refreshTheme() =
  theme = if systemUsesDark(): darkTheme else: lightTheme
  var dark: DWORD = if systemUsesDark(): 1 else: 0
  discard DwmSetWindowAttribute(hwnd, 20, addr dark, 4)

proc rebuildClusterIndex() =
  clMembers.setLen clusters.len
  clOf.setLen pts.len
  for i in 0 ..< clOf.len: clOf[i] = -1
  for ci, c in clusters:
    clMembers[ci].setLen 0
    for id in c.memberIds:
      if idToIdx.hasKey(id):
        let i = idToIdx[id]
        clMembers[ci].add i
        clOf[i] = int32(ci)

proc ago(ts: int64): string =
  let s = max(0'i64, getTime().toUnix - ts)
  if s < 90: "just now"
  elif s < 3600: $(s div 60) & " min ago"
  elif s < 86400: $(s div 3600) & " h ago"
  else: $(s div 86400) & " d ago"

proc cut(s: string, n: int): string =
  if s.runeLen <= n: return s
  s.runeSubStr(0, n - 1) & "…"

proc openUrl(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):   # feed data is untrusted: never ShellExecute other schemes
    discard ShellExecuteW(0, "open", url, nil, nil, SW_SHOWNORMAL)

# ---- drawing ------------------------------------------------------------------------------------
proc fillC(r: D2DRect, c: D2DColor) =
  setColor(br, c); fillRect(rt, r, br)

proc text(s: string, f: Com, r: D2DRect, c: D2DColor) =
  setColor(br, c); drawText(rt, s, f, r, br)

include echochamber/panels
include echochamber/storyview
include echochamber/settingsmenu

proc render() =
  if rt == nil and not createTarget(): return
  beginDraw(rt)
  clear(rt, if mica: rgb(0x000000, 0.0) else: theme.bg)
  hits.setLen 0
  let whole = rect(0, 0, winW, winH)
  drawMenuButton()
  text("EchoChamber", fHead, rect(marginX + 28, 10, 300, 26), theme.text)
  text("How differently do publishers cover the same story?", fSmall, rect(marginX + 28, 36, 520, 16), theme.dim)
  let sortR = rect(winW - marginX - sortW, 14, sortW, 20)
  text("Sort: " & sortNames[ord(sortMode)] & "  ▾  (S)", fAxisR, rect(sortR.left, sortR.top + 2, sortR.right - sortR.left, 16),
       if hotIn(sortR): theme.accent else: theme.dim)
  addHit(sortR, whole, hkSort, 0)
  # what the dots in the list mean
  text("◀ sceptical", fAxisL, rect(marginX + 24, headerH - 20, 120, 16), theme.faint)
  text("optimistic ▶", fAxisR, rect(marginX + listW - 24 - 120, headerH - 20, 120, 16), theme.faint)
  drawUsage()
  drawList()
  drawDetail()
  drawerHitStart = hits.len
  if habitsOpen: drawHabits()
  if menuOpen: drawMenuPopup()
  if dialog != dlgNone:
    drawerHitStart = hits.len           # the dialog is modal: only its own targets count
    if dialog == dlgSettings: drawSettings() else: drawAbout()
  let ph = panelAt(mouseX, mouseY)
  if ph >= 0 and hits[ph].kind == hkDot and hits[ph].idx < pts.len: drawDotTip(hits[ph].idx)
  var nStories = 0
  for r in rows:
    if r.ci >= 0: inc nStories
  text(status, fAxisL, rect(marginX, winH - 26, max(100'f32, winW - marginX - 560), 16), theme.faint)
  text($pts.len & " articles · " & $nStories & " stories · ↑↓ select · S sort · H habits · F5 refresh · right-click bookmark",
       fAxisR, rect(winW - marginX - 560, winH - 26, 560, 16), theme.faint)
  let hr = endDraw(rt)
  if hr == D2DERR_RECREATE_TARGET:
    releaseTarget()
    InvalidateRect(hwnd, nil, FALSE)

proc invalidate() = InvalidateRect(hwnd, nil, FALSE)

proc updateHot() =
  ## Repaints when the click target under the mouse changes (hover highlight), or continuously over a dot (tooltip follows).
  let ph = panelAt(mouseX, mouseY)
  let k = if ph >= 0: (ord(hits[ph].kind), hits[ph].idx, hits[ph].aux) else: (-1, -1, -1)
  if k != hotK or (ph >= 0 and hits[ph].kind == hkDot):
    hotK = k
    invalidate()

# ---- messages -----------------------------------------------------------------------------------
proc drainWorker() =
  while true:
    let (ok, m) = pollUi()
    if not ok: break
    case m.kind
    of umPoints:
      if m.replace:
        pts.setLen 0
        idToIdx.clear()
      for p in m.points: addPoint p
      rebuildClusterIndex()
      rebuildRows()
    of umClusters:
      clusters = m.clusters
      rebuildClusterIndex()
      rebuildRows()
      maybeStartTitles()
    of umHabits: habitStats = m.habits
    of umStatus: status = m.text
  invalidate()

proc wndProc(h: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  if traceOn and msg != WM_NCHITTEST and msg != WM_SETCURSOR: stage("msg 0x" & toHex(int(msg), 4))
  case msg
  of WM_PAINT:
    render()
    ValidateRect(h, nil)
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    if wp != SIZE_MINIMIZED:
      winW = float32(LOWORD(lp)) / scale
      winH = float32(HIWORD(lp)) / scale
      if rt != nil: resize(rt, uint32(max(1, int(LOWORD(lp)))), uint32(max(1, int(HIWORD(lp)))))
      invalidate()
    return 0
  of WM_CHAR:
    if dialog == dlgSettings and focusField >= 0:
      if wp == 8: backspaceField()
      elif wp >= 32 and wp != 127: typeText($Rune(int(wp)))
      invalidate()
    return 0
  of WM_TITLES_READY:
    onTitlesReady()
    invalidate()
    return 0
  of WM_FEEDCHECK_READY:
    feedCheckFinished()
    invalidate()
    return 0
  of WM_MODELS_READY:
    testFinished()
    invalidate()
    return 0
  of WM_NEW_DATA_READY:
    drainWorker()
    return 0
  of WM_MOUSEMOVE:
    mouseX = float32(GET_X_LPARAM(lp)) / scale
    mouseY = float32(GET_Y_LPARAM(lp)) / scale
    if not tracking:
      trackMouseLeave(h); tracking = true
    updateHot()
    return 0
  of WM_MOUSELEAVE:
    tracking = false
    mouseX = -1; mouseY = -1
    hotK = (-1, -1, -1)
    invalidate()
    return 0
  of WM_SETCURSOR:
    if int(LOWORD(lp)) == HTCLIENT:
      SetCursor(LoadCursorW(0, if panelAt(mouseX, mouseY) >= 0: IDC_HAND else: IDC_ARROW))
      return 1
  of WM_LBUTTONDOWN:
    mouseX = float32(GET_X_LPARAM(lp)) / scale
    mouseY = float32(GET_Y_LPARAM(lp)) / scale
    let ph = panelAt(mouseX, mouseY)
    if ph >= 0:
      let hit = hits[ph]
      if hit.kind notin {hkMenu, hkMenuItem}: menuOpen = false
      if hit.kind != hkField: focusField = -1
      if hit.kind notin {hkDropdown, hkModel}: dropOpen = false
      case hit.kind
      of hkRow: selectRow(hit.idx)
      of hkDot:
        if hit.aux != selRow: selectRow(hit.aux)
        if hit.idx < pts.len: selArt = hit.idx
      of hkArticle: openArticle(hit.idx)
      of hkSort: cycleSort()
      of hkMenu: menuOpen = not menuOpen
      of hkMenuItem: pickMenuItem(hit.idx)
      of hkClose, hkCancel: closeDialog()
      of hkOk: applySettings()
      of hkTab: settingsTab = hit.idx
      of hkProvider: chooseProvider(hit.idx)
      of hkModel: chooseModel(hit.idx)
      of hkField: focusField = hit.idx
      of hkFeedOn:
        if hit.idx < feedRows.len: feedRows[hit.idx].enabled = not feedRows[hit.idx].enabled
      of hkFeedDel:
        if hit.idx < feedRows.len: feedRows.delete(hit.idx)
      of hkFeedAdd:
        addFeed()
        focusField = fNewUrl          # stay in the address field: fix a typo, or add the next one
      of hkReveal: keyShown = not keyShown
      of hkDropdown: dropOpen = not dropOpen
      of hkTest: startTest()
      invalidate()
    elif dialog != dlgNone:
      if not inRect(dialogRect(), mouseX, mouseY): closeDialog()    # click on the backdrop = cancel
      invalidate()
    elif menuOpen:
      menuOpen = false
      invalidate()
    return 0
  of WM_RBUTTONUP:
    let ph = panelAt(mouseX, mouseY)
    if ph >= 0:
      let hit = hits[ph]
      var pi = -1
      case hit.kind
      of hkArticle, hkDot: pi = hit.idx
      of hkRow:
        if hit.idx < rows.len and rows[hit.idx].ci < 0: pi = int(rows[hit.idx].members[0])
      of hkSort, hkMenu, hkMenuItem, hkClose, hkOk, hkCancel, hkTab, hkProvider, hkModel, hkField, hkReveal, hkDropdown, hkTest, hkFeedOn, hkFeedDel, hkFeedAdd: discard
      if pi >= 0:
        toggleBookmark(pi)
        invalidate()
    return 0
  of WM_MOUSEWHEEL:
    if dialog == dlgSettings and settingsTab == 0 and not dropOpen:
      feedScroll = clamp(feedScroll - float32(GET_WHEEL_DELTA_WPARAM(wp)) / 120 * 68, 0'f32, feedMax)
      invalidate()
      return 0
    if dialog == dlgSettings and dropOpen:
      dropScroll = max(0, dropScroll - int(GET_WHEEL_DELTA_WPARAM(wp)) div 120)   # clamped when drawn
      invalidate()
      return 0
    if panelCaptures(mouseX, mouseY): return 0
    var p = POINT(x: int32(GET_X_LPARAM(lp)), y: int32(GET_Y_LPARAM(lp)))
    ScreenToClient(h, addr p)
    let notches = float32(GET_WHEEL_DELTA_WPARAM(wp)) / 120
    if float32(p.x) / scale <= listRect().right + 8:
      listScroll = clamp(listScroll - notches * wheelStep, 0'f32, listMaxScroll())
    else:
      detailScroll = clamp(detailScroll - notches * wheelStep, 0'f32, detailMax)
    updateHot()
    invalidate()
    return 0
  of WM_KEYDOWN:
    if dialog == dlgSettings and focusField >= 0 and wp == 0x56 and (GetKeyState(VK_CONTROL) and 0x8000) != 0:
      pasteField()                      # Ctrl+V into the focused field
      invalidate()
      return 0
    if dialog == dlgSettings and wp == VK_RETURN:
      if focusField == fNewUrl: addFeed() else: applySettings()
      invalidate()
      return 0
    if dialog != dlgNone and wp != VK_ESCAPE: return 0
    case wp
    of VK_ESCAPE:
      if dropOpen: dropOpen = false
      elif focusField >= 0: focusField = -1
      elif dialog != dlgNone: closeDialog()
      elif menuOpen: menuOpen = false
      else: habitsOpen = false
    of VK_UP: moveSelection(-1)
    of VK_DOWN: moveSelection(1)
    of VK_PRIOR: moveSelection(-8)
    of VK_NEXT: moveSelection(8)
    of VK_HOME:
      if rows.len > 0:
        selectRow(0); ensureVisible(0)
    of VK_END:
      if rows.len > 0:
        selectRow(rows.high); ensureVisible(rows.high)
    of VK_RETURN:
      if selArt >= 0: openArticle(selArt)
      elif selRow >= 0 and selRow < rows.len and rows[selRow].ci < 0: openArticle(int(rows[selRow].members[0]))
    of 0x53: cycleSort()                  # S
    of 0x48:                              # H: reading-habit drawer
      habitsOpen = not habitsOpen
    of VK_F5:
      sendCmd(Cmd(kind: ckRefresh))
    else: discard
    invalidate()
    return 0
  of WM_SETTINGCHANGE:
    refreshTheme(); invalidate()
    return 0
  of WM_DPICHANGED:
    scale = float32(HIWORD(wp)) / 96
    let rc = cast[ptr RECT](lp)
    SetWindowPos(h, 0, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, SWP_NOZORDER or SWP_NOACTIVATE)
    if rt != nil: setDpi(rt, 96 * scale)
    return 0
  of WM_DESTROY:
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(h, msg, wp, lp)

var initThread: Thread[void]

proc initFonts() {.thread.} =
  {.cast(gcsafe).}:
    var dark: DWORD = if systemUsesDark(): 1 else: 0
    discard DwmSetWindowAttribute(hwnd, 20, addr dark, 4)
    if mica:
      var backdrop: DWORD = 2             # DWMSBT_MAINWINDOW (Mica)
      discard DwmSetWindowAttribute(hwnd, 38, addr backdrop, 4)
      var m = [-1'i32, -1, -1, -1]
      discard DwmExtendFrameIntoClientArea(hwnd, addr m)
    stage("dwm attributes set")
    dwF = createDWriteFactory()
    if dwF == nil: return
    fTitle = createTextFormat(dwF, "Segoe UI", 13, weightSemiBold, alignLeading)
    fBody = createTextFormat(dwF, "Segoe UI", 12, weightRegular, alignLeading)
    fSmall = createTextFormat(dwF, "Segoe UI", 11.5, weightRegular, alignLeading)
    fAxisL = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignLeading, false)
    fTitleC = createTextFormat(dwF, "Segoe UI", 13, weightSemiBold, alignCenter)
    fAxisC = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignCenter, false)
    fAxisR = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignTrailing, false)
    fQuad = createTextFormat(dwF, "Segoe UI", 11, weightSemiBold, alignLeading, false)
    fBig = createTextFormat(dwF, "Segoe UI", 28, weightSemiBold, alignLeading, false)
    fHead = createTextFormat(dwF, "Segoe UI", 18, weightSemiBold, alignLeading, false)
    fRow = createTextFormat(dwF, "Segoe UI", 13, weightSemiBold, alignLeading, false)
    fRowN = createTextFormat(dwF, "Segoe UI", 13, weightRegular, alignLeading, false)
    stage("dwrite + text formats")

proc main() =
  stage("main entered")
  discard SetProcessDpiAwarenessContext(cast[HANDLE](-4))
  var ver: OSVERSIONINFOW
  ver.dwOSVersionInfoSize = DWORD(sizeof(ver))
  discard RtlGetVersion(addr ver)
  mica = ver.dwBuildNumber >= 22621     # DWMWA_SYSTEMBACKDROP_TYPE exists from Win11 22H2

  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(wc))
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.lpszClassName = L"EchoChamberWnd"
  RegisterClassExW(addr wc)
  hwnd = CreateWindowExW(0, wc.lpszClassName, L"EchoChamber", WS_OVERLAPPEDWINDOW,
    CW_USEDEFAULT, CW_USEDEFAULT, 1280, 820, 0, 0, wc.hInstance, nil)
  stage("window created")
  scale = float32(GetDpiForWindow(hwnd)) / 96
  SetWindowPos(hwnd, 0, 0, 0, int32(1280 * scale), int32(820 * scale), SWP_NOMOVE or SWP_NOZORDER)
  theme = if systemUsesDark(): darkTheme else: lightTheme
  ai = loadAi()
  usageLog = loadUsage()
  storyTitles = loadTitles()
  startWorker(hwnd)                    # DB open + first load overlap with the rest of the startup
  # DWM attributes and DirectWrite (factory + text formats) are independent of the render target:
  # do them on a helper thread while this thread creates the Direct2D target.
  createThread(initThread, initFonts)
  d2dF = createD2DFactory()
  stage("d2d factory")

  var rc: RECT
  GetClientRect(hwnd, addr rc)
  winW = float32(rc.right) / scale
  winH = float32(rc.bottom) / scale
  discard createTarget()
  stage("render target")
  joinThread(initThread)
  if d2dF == nil or dwF == nil:
    MessageBoxW(0, "Direct2D / DirectWrite are not available.", "EchoChamber", MB_ICONERROR)
    return
  ShowWindow(hwnd, SW_SHOWNORMAL)
  UpdateWindow(hwnd)
  stage("first paint done")

  var m: MSG
  while GetMessageW(addr m, 0, 0, 0) > 0:
    TranslateMessage(addr m)
    DispatchMessageW(addr m)
  stopWorker()

main()
