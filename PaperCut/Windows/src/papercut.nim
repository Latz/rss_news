## Papercut - the anti-scroll RSS newspaper. Window, input, paging, animation, edition lifecycle.
import std/[os, strutils, tables, times, monotimes, math, osproc, atomics]
import winim/lean
import winim/inc/psapi
import winshell
import model, d2d, layout, render, demo, store, scheduler, press

const
  WM_DPICHANGED = 0x02E0
  WM_APP_DONE = 0x8001            # worker thread -> UI: edition built (wParam 1) or failed (0)
  WM_APP_IMG = 0x8003             # a background image decode finished
  WM_APP_TICK = 0x8002            # re-run the scheduler (clock change, resume from sleep)
  WM_TIMECHANGE = 0x001E
  WM_POWERBROADCAST = 0x0218
  PBT_APMRESUMEAUTOMATIC = 0x0012
  TimerAnim = 1
  TimerSched = 2
  TimerShot = 3
  FlipMs = 240
  RetrySecs = 15 * 60

proc getDpiForWnd(h: HWND): UINT {.stdcall, dynlib: "user32", importc: "GetDpiForWindow".}

type
  JobArg = tuple[id: string, typ: int, hwnd: int]

  App = object
    hwnd: HWND
    dw: Com
    r: Renderer
    fonts: Fonts
    ed: Edition
    pages: seq[PageLayout]
    cur: int
    animFrom, animTo: int
    animStart: int64
    animating: bool
    W, H: int
    scale: float32
    inSizeMove: bool
    settings: Settings
    archive: seq[string]            # published edition ids, newest first
    pending: string                 # a newer edition is ready but not yet opened
    note: string                    # transient message in the banner
    workerBusy: bool
    lastFail: bool
    source: string                  # where the last edition's articles came from (daemon / own fetch)
    retryAt: int64
    demoMode: bool
    shotPath: string
    layoutMs: float
    laidW, laidH: int           # window size the current layout was typeset for
    layoutCached: bool
    trimPending: bool           # trim the working set once the next paint has finished

proc cMalloc(n: csize_t): pointer {.importc: "malloc", header: "<stdlib.h>".}
proc cCalloc(n, size: csize_t): pointer {.importc: "calloc", header: "<stdlib.h>".}
proc cFree(memory: pointer) {.importc: "free", header: "<stdlib.h>".}

type
  ## Nim's allocator is thread-local: anything a thread allocates with it is released when that thread
  ## exits. Results therefore travel in raw C-heap memory (malloc/free), never in Nim
  ## strings/seqs/tables built on the decode thread.
  DecodeRes = object
    state: Atomic[int32]       # 0 = running, 1 = pixels ready, 2 = failed
    pix: pointer               # C-heap block, premultiplied BGRA
    w, h: int
  DecodeArg = tuple[edId, artId: string, maxW: int, hwnd: int, res: int]

var
  app: App
  workerThread: Thread[JobArg]
  decodeRes: Table[string, ptr DecodeRes]    # UI thread only
  decodeThreads: seq[ptr Thread[DecodeArg]]  # UI thread only

var perfOn = false
var perfDone = false
var perfLines: seq[string]

proc procAgeMs(): float =
  ## Milliseconds since this process was created (includes loader time before main()).
  var c, eased, k, u: FILETIME
  var n: FILETIME
  GetProcessTimes(GetCurrentProcess(), addr c, addr eased, addr k, addr u)
  GetSystemTimeAsFileTime(addr n)
  let ticks = (int64(c.dwHighDateTime) shl 32) or int64(c.dwLowDateTime)
  let nowTicks = (int64(n.dwHighDateTime) shl 32) or int64(n.dwLowDateTime)
  float(nowTicks - ticks) / 10000.0

proc workingSetKb(): int =
  var pmc: PROCESS_MEMORY_COUNTERS
  pmc.cb = DWORD sizeof(pmc)
  discard GetProcessMemoryInfo(GetCurrentProcess(), addr pmc, DWORD sizeof(pmc))
  int(pmc.WorkingSetSize) div 1024

proc mark(name: string) =
  if perfOn: perfLines.add name & ": " & $int(procAgeMs()) & " ms"

proc ms(since: MonoTime): float = float((getMonoTime() - since).inNanoseconds) / 1e6
proc nowUnix(): int64 = getTime().toUnix

proc pickFont(dwrite: Com, cands: openArray[string]): string =
  for cand in cands:
    if hasFont(dwrite, cand): return cand
  cands[^1]

proc doneIndex(): int = app.pages.len
proc invalidate() = InvalidateRect(app.hwnd, nil, FALSE)

# ------------------------------------------------------------------ worker thread
proc workerMain(args: JobArg) {.thread.} =
  discard CoInitializeEx(nil, COINIT_MULTITHREADED)
  var ok = false
  try:
    let settings = loadSettings()
    var state = loadState()
    ok = generate(settings, state, args.id, EditionType(args.typ))
    saveState state
  except CatchableError:
    ok = false
  CoUninitialize()
  PostMessageW(HWND(args.hwnd), WM_APP_DONE, WPARAM(if ok: 1 else: 0), 0)

proc startWorker(id: string, typ: EditionType) =
  if app.workerBusy or app.demoMode: return
  app.workerBusy = true
  createThread(workerThread, workerMain, (id, ord(typ), int(app.hwnd)))
  invalidate()

# ------------------------------------------------------------------ background image decoding
proc decodeMain(args: DecodeArg) {.thread.} =
  discard CoInitializeEx(nil, COINIT_MULTITHREADED)
  let res = cast[ptr DecodeRes](args.res)
  var ok = false
  try:
    let decoded = decodePixels(readFile(imagePath(args.edId, args.artId)), args.maxW)
    if decoded.w > 0:
      res.pix = cMalloc(csize_t decoded.pix.len)
      copyMem(res.pix, unsafeAddr decoded.pix[0], decoded.pix.len)
      res.w = decoded.w
      res.h = decoded.h
      ok = true
  except CatchableError: discard
  res.state.store(if ok: 1'i32 else: 2'i32, moRelease)
  CoUninitialize()
  PostMessageW(HWND(args.hwnd), WM_APP_IMG, 0, 0)

proc prefetchImage(artId: string, maxW: int) =
  if app.demoMode or app.ed.id.len == 0 or app.r.hasImage(artId): return
  let key = app.ed.id & "/" & artId
  if key in decodeRes: return
  let res = cast[ptr DecodeRes](cCalloc(1, csize_t sizeof(DecodeRes)))
  res.state.store(0'i32)
  decodeRes[key] = res
  let thread = create(Thread[DecodeArg])
  createThread(thread[], decodeMain, (app.ed.id, artId, maxW, int(app.hwnd), cast[int](res)))
  decodeThreads.add thread

proc freeDecoded(res: ptr DecodeRes) =
  if res.pix != nil: cFree res.pix
  cFree res

proc dropDecoded() =
  ## Free finished-but-unused results (edition changed). Still-running ones are left to finish.
  var gone: seq[string]
  for k, entry in decodeRes:
    if entry.state.load(moAcquire) != 0:
      freeDecoded entry
      gone.add k
  for k in gone: decodeRes.del k

proc prefetchPage(i: int) =
  if i < 0 or i >= app.pages.len: return
  for slot in app.pages[i].slots:
    if slot.kind == skImage: prefetchImage(slot.articleId, int(slot.rect[2] * 1.5'f32))

proc reapDecodeThreads() =
  var keep: seq[ptr Thread[DecodeArg]]
  for thread in decodeThreads:
    if running(thread[]): keep.add thread
    else:
      joinThread(thread[])
      dealloc thread
  decodeThreads = keep

# ------------------------------------------------------------------ images
proc demoImage(renderTarget: Com, id: string, maxW: int): ImageEntry =
  ## Procedural "photograph": diagonal gradient + soft bands, hue derived from the article id.
  discard maxW
  const W = 640
  const H = 360
  var h = 0
  for character in id: h = (h * 31 + ord(character)) and 0xFFFF
  var px = newSeq[uint32](W * H)
  for y in 0 ..< H:
    for x in 0 ..< W:
      let blend = (float(x) / W + float(y) / H) / 2
      let band = 0.5 + 0.5 * sin(float(x + y * 2) / 38.0 + float(h mod 7))
      let red = uint32(clamp(60 + 120 * blend + 40 * band + float(h mod 50), 0, 255))
      let green = uint32(clamp(80 + 90 * (1 - blend) + 30 * band + float((h div 3) mod 40), 0, 255))
      let blue = uint32(clamp(100 + 80 * blend * (1 - blend) * 4 + float((h div 7) mod 60), 0, 255))
      px[y * W + x] = 0xFF000000'u32 or (red shl 16) or (green shl 8) or blue
  (rawBitmap(renderTarget, W, H, addr px[0]), W, H)

proc diskImage(renderTarget: Com, aid: string, maxW: int): ImageEntry =
  ## Uses a finished (or in-flight) background decode when there is one; otherwise decodes right here.
  let key = app.ed.id & "/" & aid
  if key in decodeRes:
    let res = decodeRes[key]
    var spins = 0
    while res.state.load(moAcquire) == 0 and spins < 3000:
      Sleep(1)
      inc spins
    let state = res.state.load(moAcquire)
    if state != 0:
      decodeRes.del key
      var r: ImageEntry = (nil, 0, 0)
      if state == 1: r = (rawBitmap(renderTarget, res.w, res.h, res.pix), res.w, res.h)
      freeDecoded res
      return r
  try: decodeBitmap(renderTarget, readFile(imagePath(app.ed.id, aid)), maxW)
  except CatchableError: (nil, 0, 0)

# ------------------------------------------------------------------ view / edition handling
proc updateTitle() =
  let t = if app.ed.id.len > 0:
            "Papercut – " & editionName(app.ed.editionType) & " " & dateLong(editionDate app.ed)
          else: "Papercut"
  SetWindowTextW(app.hwnd, newWideCString(t))

proc relayout() =
  let t0 = getMonoTime()
  app.r.dropLayouts()
  app.pages = @[]
  if app.ed.id.len > 0:
    let key = layoutKey(float32 app.W, float32 app.H, app.scale, app.fonts)
    let cache = if app.demoMode: "" else: editionDir(app.ed.id) / "layout.bin"
    if cache.len > 0: app.pages = loadLayout(cache, key)
    app.layoutCached = app.pages.len > 0
    if app.pages.len == 0:
      app.pages = typeset(app.ed, app.r.ss, float32 app.W, float32 app.H)
      if cache.len > 0 and not app.inSizeMove: saveLayout(cache, key, app.pages)
  app.layoutMs = ms t0
  app.laidW = app.W
  app.laidH = app.H
  app.cur = clamp(app.cur, 0, doneIndex())
  prefetchPage(app.cur)
  invalidate()

proc refreshArchive() =
  app.archive.setLen 0
  let now = nowUnix()
  for id in listEditionIds():
    if publishAtOf(id, app.settings) <= now: app.archive.add id

proc loadView(id: string) =
  try:
    app.ed = loadEdition id
  except CatchableError as e:
    logLine "cannot load " & id & ": " & e.msg
    return
  app.r.dropImages()
  dropDecoded()
  app.cur = 0
  app.animating = false
  KillTimer(app.hwnd, TimerAnim)
  if app.pending == id or (app.pending.len > 0 and app.archive.len > 0 and app.pending == app.archive[0]):
    app.pending = ""
  app.note = ""
  updateTitle()
  relayout()

proc bannerText(): string =
  if app.note.len > 0: return app.note
  if app.pending.len > 0:
    let kind = if app.pending.endsWith("morning"): "Morgen-Ausgabe" elif app.pending.endsWith("evening"): "Abend-Ausgabe"
               else: "Sonderausgabe"
    return "Neue " & kind & " bereit  ·  Klick oder N"
  ""

proc doneTexts(): tuple[title, sub, hint: string] =
  if app.ed.id.len == 0:
    result.title = if app.workerBusy: "Ihre erste Ausgabe wird gedruckt …"
                   elif app.lastFail: "Die Presse konnte noch nicht drucken."
                   else: "Noch keine Ausgabe vorhanden."
    result.sub = if app.workerBusy: "Feeds werden gelesen, Meldungen gewichtet und gesetzt.\nDas dauert nur einen Moment."
                 elif app.lastFail: "Bitte Internetverbindung prüfen – nächster Versuch in 15 Minuten."
                 else: "Papercut druckt zur Veröffentlichungszeit automatisch."
    result.hint = "P  Ausgabe anfordern        Esc  beenden"
  else:
    result.title = "Sie sind für heute vollständig informiert."
    let nxt = nextPublishText(nowUnix(), app.settings)
    result.sub = editionName(app.ed.editionType) & " vom " & dateLong(editionDate app.ed) & " gelesen.\n" &
                 (if nxt.len > 0: "Die nächste Ausgabe erscheint " & nxt & "." else: "") &
                 (if app.source.len > 0: "\nFeeds: " & app.source else: "")
    result.hint = "←  zurückblättern        Strg+←  frühere Ausgabe        D  Nachtmodus        Esc  beenden"

# ------------------------------------------------------------------ scheduler glue
proc armTimer(wake: int64) =
  KillTimer(app.hwnd, TimerSched)
  if wake <= 0: return
  var secs = max(1'i64, wake - nowUnix()) + 1
  if app.retryAt > nowUnix(): secs = min(secs, app.retryAt - nowUnix() + 1)
  SetTimer(app.hwnd, TimerSched, UINT(min(secs * 1000, 0x7FFFFFFF'i64)), nil)   # one-shot: killed on fire

proc schedTick() =
  if app.demoMode: return
  KillTimer(app.hwnd, TimerSched)
  let now = nowUnix()
  refreshArchive()
  let currentPlan = plan(now, app.settings, listEditionIds())
  # delivery: a newer published edition than the one on screen
  if currentPlan.currentId.len > 0 and currentPlan.currentId != app.ed.id:
    let newer = app.ed.id.len == 0 or app.archive.find(currentPlan.currentId) < app.archive.find(app.ed.id)
    if app.ed.id.len == 0: loadView currentPlan.currentId
    elif newer and currentPlan.currentId != app.pending:
      app.pending = currentPlan.currentId
      invalidate()
  # generation
  if not app.workerBusy and currentPlan.generate.len > 0 and now >= app.retryAt:
    startWorker(currentPlan.generate[0].id, currentPlan.generate[0].typ)
  armTimer(if app.retryAt > now and currentPlan.generate.len > 0: min(currentPlan.nextWake, app.retryAt) else: currentPlan.nextWake)

proc requestSpecial() =
  if app.demoMode: return
  if app.workerBusy:
    app.note = "Die Presse läuft bereits …"
    invalidate()
    return
  let state = loadState()
  let waitUntil = state.lastManualAt + int64(app.settings.manualCooldownMinutes) * 60
  if nowUnix() < waitUntil:
    app.note = "Nächste Sonderausgabe möglich ab " & fromUnix(waitUntil).local.format("HH:mm") & " Uhr"
    invalidate()
    return
  var st2 = state
  st2.lastManualAt = nowUnix()
  saveState st2
  app.note = "Sonderausgabe wird gedruckt …"
  startWorker(editionIdFor(now(), etSpecial), etSpecial)

# ------------------------------------------------------------------ navigation / painting
proc goTo(n: int) =
  if app.animating: return
  let t = clamp(n, 0, doneIndex())
  if t == app.cur: return
  app.animFrom = app.cur
  app.animTo = t
  app.animStart = int64 GetTickCount64()
  app.animating = true
  app.cur = t
  if t == doneIndex() and app.ed.id.len > 0 and not app.ed.isRead:
    app.ed.isRead = true
    if not app.demoMode: markRead app.ed.id
  app.note = ""
  SetTimer(app.hwnd, TimerAnim, 15, nil)
  invalidate()

proc drawIdx(i: int, offsetX: float32) =
  if i < app.pages.len: app.r.drawPage(i, app.pages[i], offsetX, float32 app.W, float32 app.H)
  else:
    let texts = doneTexts()
    app.r.drawDone(offsetX, float32 app.W, float32 app.H, texts.title, texts.sub, texts.hint)

proc ease(t: float): float = t * t * (3 - 2 * t)

var animFrames: seq[float]

proc paint() =
  let renderTarget = app.r.rt
  if renderTarget == nil: return
  let started = getMonoTime()
  defer:
    if perfOn and app.animating: animFrames.add ms(started)
  renderTarget.beginDraw()
  let W = float32 app.W
  if app.animating:
    let t = min(1.0, float(int64(GetTickCount64()) - app.animStart) / FlipMs)
    let eased = float32 ease(t)
    let dir = if app.animTo > app.animFrom: 1 else: -1
    drawIdx(app.animFrom, -float32(dir) * eased * W)
    drawIdx(app.animTo, float32(dir) * (1 - eased) * W)
    if t < 1.0:
      if dir > 0: app.r.drawShadow(W * (1 - eased), -1, float32 app.H)
      else: app.r.drawShadow(W * eased, 1, float32 app.H)
  else:
    drawIdx(app.cur, 0)
  app.r.bannerRect = [0'f32, 0, 0, 0]
  let text = bannerText()
  if text.len > 0: app.r.drawBanner(text, W)
  let drawResult = renderTarget.endDraw()
  if drawResult == HRESULT(0x8899000C'i32):       # D2DERR_RECREATE_TARGET
    release renderTarget
    app.r.rt = nil

proc finishAnim() =
  if perfOn and animFrames.len > 0:
    var sum = 0.0
    var mx = 0.0
    for frame in animFrames:
      sum += frame
      mx = max(mx, frame)
    var frame = open(getAppDir() / "perf-anim.txt", fmAppend)
    frame.writeLine "flip: ", animFrames.len, " frames, avg paint ", sum / float(animFrames.len), " ms, max ", mx, " ms"
    frame.close()
    animFrames.setLen 0
  KillTimer(app.hwnd, TimerAnim)
  app.animating = false
  app.r.trimImages(app.pages, app.cur - 1, app.cur + 1)
  prefetchPage(app.cur + 1)
  app.trimPending = true
  invalidate()

proc applyScale() =
  app.scale = float32(getDpiForWnd(app.hwnd)) / 96
  app.r.restyle(app.dw, app.scale, app.fonts)

proc openUrl(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):
    discard ShellExecuteW(0, newWideCString("open"), newWideCString(url), nil, nil, SW_SHOWNORMAL)

proc articleAt(x, y: int): string =
  if app.cur >= app.pages.len or app.animating: return ""
  app.r.hit(app.pages[app.cur], float32 x, float32 y)

proc inBanner(x, y: int): bool =
  let banner = app.r.bannerRect
  banner[2] > 0 and float32(x) >= banner[0] and float32(x) <= banner[0] + banner[2] and float32(y) >= banner[1] and float32(y) <= banner[1] + banner[3]

proc stepArchive(older: bool) =
  ## Ctrl+Left / Ctrl+Right: move through past editions.
  if app.archive.len == 0: return
  let i = app.archive.find(app.ed.id)
  let j = if i < 0: 0 elif older: i + 1 else: i - 1
  if j >= 0 and j < app.archive.len: loadView app.archive[j]

proc saveShot(path: string) =
  ## Client-area screen grab to a 24-bit BMP (verification aid for `--shot`).
  var rect: RECT
  GetClientRect(app.hwnd, addr rect)
  var point = POINT(x: 0, y: 0)
  ClientToScreen(app.hwnd, addr point)
  let w = int(rect.right)
  let h = int(rect.bottom)
  let sdc = GetDC(0)
  let mdc = CreateCompatibleDC(sdc)
  var bitmapInfo: BITMAPINFO
  bitmapInfo.bmiHeader.biSize = DWORD sizeof(BITMAPINFOHEADER)
  bitmapInfo.bmiHeader.biWidth = LONG w
  bitmapInfo.bmiHeader.biHeight = LONG(-h)
  bitmapInfo.bmiHeader.biPlanes = 1
  bitmapInfo.bmiHeader.biBitCount = 24
  var bits: pointer
  let dib = CreateDIBSection(mdc, addr bitmapInfo, DIB_RGB_COLORS, addr bits, 0, 0)
  let old = SelectObject(mdc, dib)
  BitBlt(mdc, 0, 0, int32 w, int32 h, sdc, point.x, point.y, SRCCOPY or CAPTUREBLT)
  let stride = ((w * 3 + 3) div 4) * 4
  var file = open(path, fmWrite)
  var fileHeader: array[14, byte]
  let size = 54 + stride * h
  fileHeader[0] = byte 'B'; fileHeader[1] = byte 'M'
  for i in 0 .. 3: fileHeader[2 + i] = byte((size shr (8 * i)) and 0xFF)
  fileHeader[10] = 54
  discard file.writeBuffer(addr fileHeader[0], 14)
  discard file.writeBuffer(addr bitmapInfo.bmiHeader, sizeof(BITMAPINFOHEADER))
  discard file.writeBuffer(bits, stride * h)
  file.close()
  SelectObject(mdc, old)
  DeleteObject(dib)
  DeleteDC(mdc)
  ReleaseDC(0, sdc)

var msgLog: File

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if perfOn and perfDone and msg != 0x0020 and msg != 0x0084:      # skip SETCURSOR / NCHITTEST noise
    if msgLog.isNil: msgLog = open(getAppDir() / "perf-msgs.txt", fmAppend)
    msgLog.writeLine int(procAgeMs()), " msg=0x", toHex(int(msg), 4), " wp=", int(wParam)
    msgLog.flushFile()
  case msg
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    if not perfDone: mark "paint-start"
    BeginPaint(hwnd, addr paintStruct)
    if app.r.rt == nil:
      app.r.rt = createHwndTarget(app.r.factory, hwnd, app.W, app.H)     # device lost: rebuild
    paint()
    if not perfDone: mark "paint-drawn"
    EndPaint(hwnd, addr paintStruct)
    if app.trimPending and not app.animating:
      # idle between page turns: hand untouched pages back to the OS (they fault back in on demand)
      app.trimPending = false
      EmptyWorkingSet(GetCurrentProcess())
    if perfOn and not perfDone:
      perfDone = true
      mark "first-paint-done"
      writeFile(getAppDir() / "perf.txt", perfLines.join("\n") & "\nimg-ms: " & $profImgMs & " text-layouts-ms: " & $profTextMs & "\ninit d2dfactory/rt/styles/grain ms: " & $initTimes & "\nworkingset-kb: " & $(workingSetKb()))
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    if wParam != SIZE_MINIMIZED:
      let newWidth = int(LOWORD(lParam))
      let newHeight = int(HIWORD(lParam))
      if newWidth == app.W and newHeight == app.H: return 0           # ShowWindow & co. repeat the size: nothing to do
      app.W = newWidth
      app.H = newHeight
      if app.r.rt != nil: app.r.rt.resize(app.W, app.H)
      if not app.inSizeMove and app.pages.len > 0: relayout()
      else: invalidate()
    return 0
  of WM_ENTERSIZEMOVE: app.inSizeMove = true
  of WM_EXITSIZEMOVE:
    app.inSizeMove = false
    if app.laidW != app.W or app.laidH != app.H: relayout()
    return 0
  of WM_DPICHANGED:
    let rect = cast[ptr RECT](lParam)
    SetWindowPos(hwnd, 0, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOZORDER or SWP_NOACTIVATE)
    applyScale()
    relayout()
    return 0
  of WM_TIMER:
    if wParam == TimerAnim:
      if int64(GetTickCount64()) - app.animStart >= FlipMs:
        paint()
        finishAnim()
      else: invalidate()
    elif wParam == TimerSched:
      schedTick()
    elif wParam == TimerShot:
      KillTimer(hwnd, TimerShot)
      saveShot(app.shotPath)
      PostQuitMessage(0)
    return 0
  of WM_APP_DONE:
    if app.workerBusy:
      joinThread(workerThread)
      app.workerBusy = false
    app.lastFail = wParam == 0
    app.source = loadState().lastSource
    if app.lastFail: app.retryAt = nowUnix() + RetrySecs
    if app.note.startsWith("Sonderausgabe"):
      app.note = if app.lastFail: "Sonderausgabe konnte nicht gedruckt werden" else: ""
    schedTick()
    invalidate()
    return 0
  of WM_APP_IMG:
    reapDecodeThreads()
    if not app.animating: invalidate()
    return 0
  of WM_APP_TICK, WM_TIMECHANGE:
    schedTick()
    return 0
  of WM_POWERBROADCAST:
    if int(wParam) == PBT_APMRESUMEAUTOMATIC: PostMessageW(hwnd, WM_APP_TICK, 0, 0)
    return 1
  of WM_KEYDOWN:
    let ctrl = (GetKeyState(VK_CONTROL) and 0x8000) != 0
    case int(wParam)
    of VK_SPACE, VK_NEXT, VK_DOWN: goTo(app.cur + 1)
    of VK_RIGHT:
      if ctrl: stepArchive(false) else: goTo(app.cur + 1)
    of VK_PRIOR, VK_UP, VK_BACK: goTo(app.cur - 1)
    of VK_LEFT:
      if ctrl: stepArchive(true) else: goTo(app.cur - 1)
    of VK_HOME: goTo(0)
    of VK_END: goTo(doneIndex())
    of VK_RETURN:
      if app.pending.len > 0: loadView app.pending else: goTo(app.cur + 1)
    of VK_ESCAPE: DestroyWindow(hwnd)
    of ord('N'):
      if app.pending.len > 0: loadView app.pending
    of ord('P'): requestSpecial()
    of ord('D'):
      app.settings.dark = not app.settings.dark
      app.r.setDarkMode(app.settings.dark)
      if not app.demoMode: saveSettings app.settings
      invalidate()
    else: discard
    return 0
  of WM_CHAR:
    if wParam == ord('['): stepArchive(true)
    elif wParam == ord(']'): stepArchive(false)
    return 0
  of WM_MOUSEWHEEL:
    # anti-scroll: one notch = one page turn
    let delta = int16(HIWORD(wParam))
    if delta < 0: goTo(app.cur + 1) elif delta > 0: goTo(app.cur - 1)
    return 0
  of WM_LBUTTONUP:
    let x = int(GET_X_LPARAM(lParam))
    let y = int(GET_Y_LPARAM(lParam))
    if inBanner(x, y):
      if app.pending.len > 0: loadView app.pending
      else:
        app.note = ""
        invalidate()
      return 0
    let id = articleAt(x, y)
    if id.len > 0 and id in app.ed.articles: openUrl app.ed.articles[id].url
    else: goTo(app.cur + 1)
    return 0
  of WM_SETCURSOR:
    var point: POINT
    GetCursorPos(addr point)
    ScreenToClient(hwnd, addr point)
    if LOWORD(lParam) == HTCLIENT and (articleAt(int point.x, int point.y).len > 0 or inBanner(int point.x, int point.y)):
      SetCursor(LoadCursor(0, IDC_HAND))
      return 1
  of WM_DESTROY:
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(hwnd, msg, wParam, lParam)

proc installTasks() =
  ## Registers two daily Windows tasks that run `papercut.exe --generate` shortly before each edition,
  ## so editions are ready even when the reader window is not open.
  let settings = loadSettings()
  let exe = getAppFilename()
  for (name, hm) in [("Papercut Morgen", settings.morningTime), ("Papercut Abend", settings.eveningTime)]:
    let p = hm.split(':')
    var mins = parseInt(p[0]) * 60 + parseInt(p[1]) - settings.leadMinutes
    mins = (mins + 1440) mod 1440
    let timeText = align($(mins div 60), 2, '0') & ":" & align($(mins mod 60), 2, '0')
    let cmd = "schtasks /Create /F /SC DAILY /ST " & timeText & " /TN \"" & name & "\" /TR \"\\\"" & exe & "\\\" --generate\""
    # nimqc:ignore(sink/exec-cmd-ex) reason="times parsed as numbers, rest fixed or own exe path; no cmd.exe"
    let (output, code) = execCmdEx(cmd)
    logLine "install-task " & name & " @" & timeText & " -> " & $code & " " & output.strip()

proc main() =
  var w = 1360
  var h = 880
  var page = 0
  var wantDump = false
  var wantDark = false
  var shotDelay = 700
  var forceRenderer = ""
  var i = 1
  while i <= paramCount():
    case paramStr(i)
    of "--demo": app.demoMode = true
    of "--dark": wantDark = true
    of "--dump-layout": wantDump = true
    of "--perf": perfOn = true
    of "--sw": forceRenderer = "software"
    of "--hw": forceRenderer = "hardware"
    of "--page":
      inc i
      page = parseInt paramStr(i)
    of "--shot":
      inc i
      app.shotPath = paramStr(i)
    of "--delay":
      inc i
      shotDelay = parseInt paramStr(i)
    of "--size":
      inc i
      let p = paramStr(i).split('x')
      w = parseInt p[0]
      h = parseInt p[1]
    of "--generate":
      # headless: build whatever the calendar says is missing, then exit (used by the scheduled tasks)
      discard CoInitializeEx(nil, COINIT_MULTITHREADED)
      let settings = loadSettings()
      var state = loadState()
      for slot in plan(nowUnix(), settings, listEditionIds()).generate: discard generate(settings, state, slot.id, slot.typ)
      saveState state
      return
    of "--install-task":
      installTasks()
      return
    else: discard
    inc i

  mark "main-start"
  discard CoInitializeEx(nil, COINIT_APARTMENTTHREADED)
  app.settings = if app.demoMode: defaultSettings() else: loadSettings()
  if wantDark: app.settings.dark = true
  softwareTarget = (if forceRenderer.len > 0: forceRenderer else: app.settings.renderer) != "hardware"
  app.dw = dwFactory()
  app.fonts = Fonts(body: pickFont(app.dw, ["Georgia", "Palatino Linotype", "Cambria", "Times New Roman"]),
                    head: pickFont(app.dw, ["Playfair Display", "Georgia", "Times New Roman"]),
                    sans: pickFont(app.dw, ["Segoe UI", "Arial"]))

  mark "fonts-ready"
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT sizeof(WNDCLASSEXW)
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = GetModuleHandleW(nil)
  windowClass.hCursor = LoadCursor(0, IDC_ARROW)
  windowClass.lpszClassName = newWideCString("PapercutWnd")
  RegisterClassExW(addr windowClass)
  var rect = RECT(left: 0, top: 0, right: LONG w, bottom: LONG h)
  AdjustWindowRect(addr rect, WS_OVERLAPPEDWINDOW, FALSE)
  var workArea: RECT
  SystemParametersInfoW(SPI_GETWORKAREA, 0, addr workArea, 0)
  let windowWidth = min(rect.right - rect.left, workArea.right - workArea.left)
  let windowHeight = min(rect.bottom - rect.top, workArea.bottom - workArea.top)
  app.hwnd = CreateWindowExW(0, windowClass.lpszClassName, newWideCString("Papercut"), WS_OVERLAPPEDWINDOW,
    workArea.left + (workArea.right - workArea.left - windowWidth) div 2, workArea.top + (workArea.bottom - workArea.top - windowHeight) div 2, windowWidth, windowHeight,
    0, 0, windowClass.hInstance, nil)
  mark "window-created"
  var clientRect: RECT
  GetClientRect(app.hwnd, addr clientRect)
  app.W = int clientRect.right
  app.H = int clientRect.bottom
  app.scale = float32(getDpiForWnd(app.hwnd)) / 96
  app.r = newRenderer(app.hwnd, app.W, app.H, app.dw, app.scale, app.fonts, app.settings.dark)

  mark "renderer-ready"
  if app.demoMode:
    app.ed = demoEdition()
    app.r.provider = demoImage
  else:
    app.r.provider = diskImage
    app.source = loadState().lastSource
    refreshArchive()
    if app.archive.len > 0:
      try: app.ed = loadEdition app.archive[0]
      except CatchableError as e: logLine "cannot load " & app.archive[0] & ": " & e.msg
  mark "renderer+edition-loaded"
  relayout()
  mark "layout-done"
  app.cur = clamp(page, 0, doneIndex())
  prefetchPage(app.cur)
  updateTitle()
  if wantDump:
    var file = open(getAppDir() / "papercut-layout.txt", fmWrite)
    file.writeLine "client ", app.W, "x", app.H, " scale ", app.scale
    file.writeLine "pages ", app.pages.len, " layout(first) ", app.layoutMs, " ms cached=", app.layoutCached
    relayout()
    file.writeLine "layout(second) ", app.layoutMs, " ms"
    relayout()
    file.writeLine "layout(third) ", app.layoutMs, " ms"
    for p in app.pages: file.writeLine "page ", p.pageNumber, " slots ", p.slots.len
    file.close()
  mark "pre-show"
  app.trimPending = true
  ShowWindow(app.hwnd, SW_SHOW)
  mark "post-show"
  UpdateWindow(app.hwnd)
  mark "post-update"
  if app.shotPath.len > 0: SetTimer(app.hwnd, TimerShot, UINT shotDelay, nil)
  PostMessageW(app.hwnd, WM_APP_TICK, 0, 0)      # first scheduler pass after the first paint
  var message: MSG
  while GetMessageW(addr message, 0, 0, 0) > 0:
    TranslateMessage(addr message)
    DispatchMessageW(addr message)

main()
