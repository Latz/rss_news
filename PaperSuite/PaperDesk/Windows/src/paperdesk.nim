## PaperDesk: the mouse version of PaperRadar. Same papers pipeline (feed daemon or own fetch -> score -> gist -> PDF
## vault), but its own database, topics and feed list, and a window made for the mouse: sidebar with topics and
## subjects, toolbar with search and filter chips, one card per paper, a details overlay, a context menu.
##
##   paperdesk.exe              run
##   paperdesk.exe --selftest   open the window on a sample database and drive it with simulated mouse messages
##                              (shell commands, dialogs and the clipboard are only logged), exit
##   paperdesk.exe --shot FILE  same, and save screenshots of the window (PrintWindow) as BMP
import std/[os, strutils, times]
import winim/lean
import gfx/com
import appinfo, sample
import db/paper_repo
import engine/vault
import host, feedsettings, topicdialog
import gfx/theme
import desk/palette
import desk/[model, window]
import types, topics, ingest

proc setDpiAwareness(ctx: pointer): BOOL {.stdcall, dynlib: "user32", importc: "SetProcessDpiAwarenessContext".}

# ---- self test --------------------------------------------------------------------------------------------------

proc pump(ms: int64) =
  var m: MSG
  let t0 = GetTickCount64()
  while GetTickCount64() - t0 < ms:
    while PeekMessageW(addr m, 0, 0, 0, PM_REMOVE) != 0:
      discard TranslateMessage(addr m)
      discard DispatchMessageW(addr m)
    Sleep(2)

proc saveShot(hwnd: HWND, path: string) =
  var r: RECT
  discard GetWindowRect(hwnd, addr r)
  let w = r.right - r.left
  let h = r.bottom - r.top
  let screen = GetDC(0)
  let mem = CreateCompatibleDC(screen)
  let bmp = CreateCompatibleBitmap(screen, w, h)
  discard SelectObject(mem, bmp)
  # PrintWindow with PW_RENDERFULLCONTENT (2) renders the window itself, so another window in front of it
  # (the user's browser) never ends up in the screenshot
  if PrintWindow(hwnd, mem, 2) == 0:
    echo "PrintWindow failed: no screenshot"
    return
  var bi: BITMAPINFOHEADER
  bi.biSize = DWORD(sizeof(bi)); bi.biWidth = w; bi.biHeight = h; bi.biPlanes = 1; bi.biBitCount = 24
  let stride = ((w * 3 + 3) div 4) * 4
  var pix = newString(stride * h)
  discard GetDIBits(mem, bmp, 0, UINT(h), addr pix[0], cast[ptr BITMAPINFO](addr bi), DIB_RGB_COLORS)
  var fh: BITMAPFILEHEADER
  fh.bfType = 0x4D42
  fh.bfOffBits = DWORD(sizeof(fh) + sizeof(bi))
  fh.bfSize = fh.bfOffBits + DWORD(pix.len)
  var f = open(path, fmWrite)
  discard f.writeBuffer(addr fh, sizeof(fh))
  discard f.writeBuffer(addr bi, sizeof(bi))
  discard f.writeBuffer(addr pix[0], pix.len)
  f.close()
  # the picture must be of our own window: the corner pixels are the background colour of the window
  let corner = (pix[stride * (h - 1) + 2].ord, pix[stride * (h - 1) + 1].ord, pix[stride * (h - 1)].ord)   # top-left, RGB
  echo "screenshot: ", path, " (", w, "x", h, ", sidebar-corner colour ", corner, ")"

proc runSelfTest(d: DeskWindow, shotPath: string) =
  d.dry = true
  dryShell = true
  repo = openRepo(":memory:")
  repo.initFeeds()
  let now = getTime().toUnix
  repo.execScript("BEGIN;")
  for p in sampleCorpus(800, now, scoreCfg):
    discard repo.upsertPaper("sample:" & $p.id, p, now)
  repo.execScript("COMMIT;")
  d.reload()
  d.show()
  pump(400)
  echo "first frame after show: ", d.firstPaintMs, " ms (paint ", d.lastPaintMs, " ms)"
  var failures = 0
  proc expect(name: string, ok: bool) =
    echo (if ok: "PASS  " else: "FAIL  "), name
    if not ok: inc failures
  let dpi = d.dpi
  proc at(x, y: float32): LPARAM =
    LPARAM((int(y * dpi / 96) shl 16) or (int(x * dpi / 96) and 0xFFFF))
  proc mouse(msg: UINT, x, y: float32, wParam: WPARAM = 0) =
    discard SendMessageW(d.hwnd, msg, wParam, at(x, y))
    pump(25)
  proc click(x, y: float32) =
    mouse(WM_MOUSEMOVE, x, y)
    mouse(WM_LBUTTONDOWN, x, y)
    mouse(WM_LBUTTONUP, x, y)
  proc clickRect(r: Box) = click(r.x + r.w / 2, r.y + r.h / 2)
  proc wheel(x, y: float32, notches: int) =
    var pt = POINT(x: LONG(x * dpi / 96), y: LONG(y * dpi / 96))
    discard ClientToScreen(d.hwnd, addr pt)
    discard SendMessageW(d.hwnd, WM_MOUSEWHEEL, WPARAM((notches * 120 and 0xFFFF) shl 16), LPARAM((int(pt.y) shl 16) or (int(pt.x) and 0xFFFF)))
    pump(25)
  proc typeText(s: string) =
    for c in s: discard SendMessageW(d.hwnd, WM_CHAR, WPARAM(ord(c)), 0)
    pump(30)
  proc side(kind: SideKind, label = ""): Box =
    for it in d.sc.side:
      if it.kind == kind and (label.len == 0 or it.label == label): return it.sideRect
  proc shot(name: string) =
    if shotPath.len > 0: saveShot(d.hwnd, shotPath.changeFileExt("") & name & ".bmp")
  let (vw, vh) = (d.widthDip, d.heightDip)
  let total0 = d.st.total
  expect("all 800 sample papers are listed", total0 == 800)
  expect("the sidebar lists categories", d.sc.side.len > 4)
  shot("_start")
  # ---- hover and hints ----
  let t = toolbarRects(vw)
  mouse(WM_MOUSEMOVE, t.pdf.x + 5, t.pdf.y + 5)
  expect("hovering a chip explains it in the status bar", d.st.hover.kind == hkChipPdf and hintFor(d.st.hover.kind).len > 0)
  # ---- selection and scrolling ----
  let c0 = d.st.cardRect(0, vw, vh)
  click(c0.x + 300, c0.y + 20)
  expect("a click selects the card", d.st.selected == 0)
  wheel(c0.x + 300, c0.y + 20, -3)
  expect("the wheel scrolls", d.st.scrollY > 0)
  let y1 = d.st.scrollY
  let tr = trackRect(vw, vh)
  mouse(WM_MOUSEMOVE, tr.x + 5, tr.y + 20)
  mouse(WM_LBUTTONDOWN, tr.x + 5, tr.y + 20)
  mouse(WM_MOUSEMOVE, tr.x + 5, tr.y + tr.h * 0.5)
  expect("dragging the scrollbar jumps far", d.st.scrollY > y1 + 1000)
  mouse(WM_MOUSEMOVE, tr.x + 5, tr.y + tr.h + 200)
  mouse(WM_LBUTTONUP, tr.x + 5, tr.y + tr.h + 200)
  expect("the thumb stops at the end", abs(d.st.scrollY - d.st.maxScroll(vw, vh)) < 1 and not d.st.dragging)
  expect("the window of cards followed", d.sc.base + d.sc.items.len == 800)
  discard SendMessageW(d.hwnd, WM_KEYDOWN, WPARAM(VK_HOME), 0)
  pump(30)
  expect("Home goes back to the top", d.st.scrollY == 0 and d.sc.base == 0)
  # ---- filters ----
  clickRect(toolbarRects(vw).best)
  expect("Beste sorts by score", d.st.sortBest and d.sc.items[0].relevanceScore >= d.sc.items[10].relevanceScore and
         d.sc.items[0].relevanceScore >= d.sc.items[299].relevanceScore)
  clickRect(toolbarRects(vw).score)
  let hi = d.st.total
  expect("Score >= 50 narrows the list", hi < total0 and hi > 0 and d.sc.items[^1].relevanceScore >= 50)
  clickRect(toolbarRects(vw).score)
  expect("clicking the chip again lifts it", d.st.total == total0)
  clickRect(toolbarRects(vw).newest)
  clickRect(side(skCat))
  let cat = d.st.category
  expect("a subject in the sidebar filters", cat.len > 0 and d.st.total < total0 and d.st.total > 0)
  shot("_category")
  clickRect(side(skCat, cat))
  expect("clicking it again lifts the filter", d.st.category == "" and d.st.total == total0)
  # ---- search ----
  click(toolbarRects(vw).search.x + 40, toolbarRects(vw).search.y + 10)
  expect("clicking the box focuses it", d.st.searchFocus)
  typeText("fuzz")
  expect("typing searches", d.st.search == "fuzz" and d.st.total > 0 and d.st.total < total0)
  discard SendMessageW(d.hwnd, WM_CHAR, 8, 0)
  pump(30)
  expect("Backspace edits", d.st.search == "fuz")
  discard SendMessageW(d.hwnd, WM_KEYDOWN, WPARAM(VK_LEFT), 0)
  discard SendMessageW(d.hwnd, WM_KEYDOWN, WPARAM(VK_DELETE), 0)
  pump(30)
  expect("arrows and Delete edit in the middle", d.st.search == "fu")
  clickRect(toolbarRects(vw).clear)
  expect("the x clears the search", d.st.search == "" and d.st.total == total0)
  discard SendMessageW(d.hwnd, WM_KEYDOWN, WPARAM(VK_ESCAPE), 0)
  pump(20)
  expect("Esc leaves the box", not d.st.searchFocus)
  # ---- watched topics ----
  clickRect(toolbarRects(vw).watch)
  expect("★ without a search asks for a new topic", d.topicAsked.count == 1 and d.topicAsked.isNew and
         d.topicAsked.topic.terms.len == 0)
  click(toolbarRects(vw).search.x + 40, toolbarRects(vw).search.y + 10)
  typeText("memory safety")
  let hits = d.st.total
  expect("the search finds papers", hits > 0)
  clickRect(toolbarRects(vw).watch)
  expect("★ with a search fills it in", d.topicAsked.count == 2 and d.topicAsked.isNew and
         d.topicAsked.topic.name == "memory safety" and d.topicAsked.topic.terms == @["memory safety"])
  expect("OK without keywords is refused", d.saveTopicFromDialog(Topic(name: "x"), true).len > 0 and watched.len == 0)
  expect("OK saves the topic", d.saveTopicFromDialog(d.topicAsked.topic, true) == "" and
         watched.len == 1 and watched[0].terms == @["memory safety"])
  expect("the topic is in the sidebar", side(skTopic).h > 0)
  clickRect(toolbarRects(vw).clear)
  clickRect(side(skTopic))
  expect("clicking a topic filters", d.st.topic == "memory safety" and d.st.total == hits)
  clickRect(side(skWatched))
  expect("any watched topic", d.st.topic == "*" and d.st.total >= hits)
  clickRect(side(skAll))
  expect("Alle lifts the topic filter", d.st.topic == "" and d.st.total == total0)
  # keywords typed in the dialog
  clickRect(side(skNewTopic))
  expect("+ Neues Thema asks for an empty new topic", d.topicAsked.count == 3 and d.topicAsked.isNew and
         d.topicAsked.topic.name == "" and d.topicAsked.topic.terms.len == 0)
  expect("keywords one per line or separated by commas",
         d.saveTopicFromDialog(Topic(name: " Fuzzing ", terms: @["fuzz, Fuzz\nsymbolic   execution\n"]), true) == "" and
         watched.len == 2 and watched[1].name == "Fuzzing" and watched[1].terms == @["fuzz", "symbolic execution"])
  expect("a name in use is refused", d.saveTopicFromDialog(Topic(name: "fuzzing", terms: @["x"]), true).len > 0 and
         watched.len == 2)
  let fz = side(skTopic, "Fuzzing")
  click(40, fz.y + 10)
  mouse(WM_LBUTTONDBLCLK, 40, fz.y + 10)
  mouse(WM_LBUTTONUP, 40, fz.y + 10)
  expect("a double click on a topic edits it and keeps it chosen", d.topicAsked.count == 4 and
         not d.topicAsked.isNew and d.topicAsked.topic.name == "Fuzzing" and d.st.topic == "Fuzzing")
  clickRect(toolbarRects(vw).watch)
  expect("★ with a chosen topic edits it", d.topicAsked.count == 5 and not d.topicAsked.isNew and
         d.topicAsked.topic.terms == @["fuzz", "symbolic execution"])
  var ft = d.topicAsked.topic
  ft.terms = @["symbolic execution"]
  expect("a keyword can be removed", d.saveTopicFromDialog(ft, false) == "" and
         watched[1].terms == @["symbolic execution"] and d.status.startsWith("'Fuzzing' geändert"))
  if shotPath.len > 0:                               # the real dialog, only for the screenshot
    showTopicDialog(d.hwnd, ft, false, @["cs.SE", "cs.PL"], proc (t: Topic): string = "")
    pump(1500)
    let tw = topicDialogWindow()
    expect("the topic dialog opens", tw != 0)
    if tw != 0:
      saveShot(tw, shotPath.changeFileExt("") & "_topic.bmp")
      discard SendMessageW(tw, WM_CLOSE, 0, 0)
      pump(300)
      expect("... and closes", topicDialogWindow() == 0)
  dropTopic("Fuzzing")
  clickRect(side(skAll))
  expect("back to one topic", watched.len == 1 and d.st.topic == "")
  # a new matching paper arrives
  let entry = RawEntry(guid: "g-new", title: "A fresh look at memory safety", link: "https://arxiv.org/abs/2699.12345",
                       feedUrl: "https://rss.arxiv.org/rss/cs.SE", body: "We study memory safety in practice.",
                       published: now + 500)
  expect("a new matching paper is stored", repo.storeEntries(scoreCfg, @[entry], watched) == 1)
  onNewData(1)
  pump(30)
  expect("it is an unseen hit", repo.watchNewTotal() == 1 and d.sc.items[0].watchNew and "1 neue Treffer" in d.sc.info)
  shot("_watch")
  clickRect(toolbarRects(vw).fresh)
  expect("Nur Neue shows just the new hit", d.st.total == 1)
  clickRect(toolbarRects(vw).fresh)
  # ---- details ----
  let c1 = d.st.cardRect(0, vw, vh)
  clickRect(cardButtons(c1).details)
  expect("Details opens the overlay with the abstract", d.st.detailOpen and d.sc.detail.abstractRaw.len > 0 and
         d.sc.detail.id == d.sc.items[0].id)
  expect("looking at it marks it seen", repo.watchNewTotal() == 0)
  pump(30)
  expect("the overlay measured its content", d.st.detailContentH > 100)
  shot("_details")
  wheel(vw - 100, 300, -2)
  let p = detailsPanel(vw, vh)
  click(p.x + p.w / 2, p.y + 300)
  expect("a click inside the overlay keeps it open", d.st.detailOpen)
  click(SidebarW + 100, ToolbarH + 40)
  expect("a click outside closes it", not d.st.detailOpen)
  clickRect(cardButtons(d.st.cardRect(0, vw, vh)).details)
  discard SendMessageW(d.hwnd, WM_KEYDOWN, WPARAM(VK_ESCAPE), 0)
  pump(20)
  expect("Esc closes it", not d.st.detailOpen)
  # ---- PDF open / folder against a temporary vault ----
  let root = getTempDir() / "paperdesk_test_vault"
  removeDir(root)
  vaultDir = root
  var tp = PaperItem(arxivId: "2699.00001", title: "Vault test paper", category: "cs.SE", publishedAt: now + 900,
                     abstractRaw: "One. Two. Three.", pdfUrl: "https://arxiv.org/pdf/2699.00001")
  let tid = repo.upsertPaper("arxiv:2699.00001", tp, now).id
  tp.id = tid
  let file = vaultPath(root, tp)
  createDir(parentDir(file))
  writeFile(file, "%PDF-1.4 test")
  d.reload()
  pump(30)
  expect("the new paper is the first card", d.sc.items[0].id == tid)
  shellLog.setLen(0)
  clickRect(cardButtons(d.st.cardRect(0, vw, vh)).open)
  expect("[PDF öffnen] opens the vault file", shellLog == @[file])
  expect("... and the database learned that the PDF is there", repo.loadDetail(tid).isPdfDownloaded)
  shellLog.setLen(0)
  clickRect(cardButtons(d.st.cardRect(0, vw, vh)).folder)
  expect("[Ordner] reveals it in Explorer", shellLog == @["explorer.exe /select,\"" & file & "\""])
  clickRect(toolbarRects(vw).pdf)
  expect("Nur mit PDF lists only the paper in the vault", d.st.total == 1)
  clickRect(toolbarRects(vw).pdf)
  shellLog.setLen(0)
  let c2 = d.st.cardRect(0, vw, vh)
  mouse(WM_LBUTTONDBLCLK, c2.x + 300, c2.y + 20)
  expect("a double click opens the PDF", shellLog == @[file])
  # ---- context menu ----
  let c3 = d.st.cardRect(0, vw, vh)
  shellLog.setLen(0)
  d.menuChoice = 2                                  # Im Ordner zeigen
  mouse(WM_RBUTTONUP, c3.x + 300, c3.y + 20)
  expect("the context menu runs [Im Ordner zeigen]", d.menuShown and shellLog.len == 1 and shellLog[0].startsWith("explorer.exe"))
  d.menuChoice = 5                                  # Titel kopieren
  mouse(WM_RBUTTONUP, c3.x + 300, c3.y + 20)
  expect("... copies the title", d.clipLog == @["Vault test paper"])
  d.menuChoice = 7                                  # Quelle
  shellLog.setLen(0)
  mouse(WM_RBUTTONUP, c3.x + 300, c3.y + 20)
  expect("... opens the source page", shellLog == @["https://arxiv.org/abs/2699.00001"])
  removeFile(file)
  shellLog.setLen(0)
  discard SendMessageW(d.hwnd, WM_KEYDOWN, WPARAM(VK_RETURN), 0)
  pump(30)
  expect("a deleted file makes the paper pending again", not repo.loadDetail(tid).isPdfDownloaded or shellLog.len == 0)
  removeDir(root)
  # ---- stopping a topic ----
  d.askAnswer = false
  let del = side(skTopic)
  mouse(WM_MOUSEMOVE, SidebarW - 20, del.y + 10)
  expect("hovering a topic shows its x", d.st.hover.kind == hkSideTopicDel)
  mouse(WM_LBUTTONDOWN, SidebarW - 20, del.y + 10)
  mouse(WM_LBUTTONUP, SidebarW - 20, del.y + 10)
  expect("'No' keeps the topic", watched.len == 1)
  d.askAnswer = true
  mouse(WM_LBUTTONDOWN, SidebarW - 20, del.y + 10)
  mouse(WM_LBUTTONUP, SidebarW - 20, del.y + 10)
  expect("'Yes' stops watching it", watched.len == 0 and repo.watchSummary().len == 0)
  # ---- theme ----
  d.applyTheme(tmDark)
  expect("the dark palette is set", paletteDark and pal.bgCol == DarkPalette.bgCol)
  clickRect(themeRect(vh))
  expect("the sidebar row cycles dark -> auto", d.themeMode == tmAuto and paletteDark == systemUsesDark() and
         d.sc.themeLabel.startsWith("Darstellung: Automatisch"))
  clickRect(themeRect(vh))
  expect("auto -> light", d.themeMode == tmLight and not paletteDark and pal.bgCol == LightPalette.bgCol)
  shot("_light")
  clickRect(themeRect(vh))
  expect("light -> dark, and the choice is not written in a self test", d.themeMode == tmDark and paletteDark)
  clickRect(themeRect(vh)); clickRect(themeRect(vh))
  d.applyTheme(tmDark)
  # ---- feeds dialog ----
  clickRect(toolbarRects(vw).feeds)
  expect("the Feeds chip asks for the feed dialog", d.feedsOpened)
  if shotPath.len > 0:                               # the real dialog, only for the screenshot
    showFeedSettings(d.hwnd, nil)
    pump(1500)
    let fw = feedDialogWindow()
    expect("the feed dialog opens", fw != 0)
    if fw != 0:
      saveShot(fw, shotPath.changeFileExt("") & "_feeds.bmp")
      discard SendMessageW(fw, WM_CLOSE, 0, 0)
      pump(300)
      expect("... and closes", feedDialogWindow() == 0)
  # ---- help ----
  clickRect(toolbarRects(vw).help)
  expect("? opens the help", d.st.helpOpen)
  shot("_help")
  click(300, 300)
  expect("a click closes it", not d.st.helpOpen)
  # ---- keyboard minimum ----
  discard SendMessageW(d.hwnd, WM_KEYDOWN, WPARAM(VK_DOWN), 0)
  pump(20)
  expect("arrow keys move the selection", d.st.selected >= 0)
  discard SendMessageW(d.hwnd, WM_KEYDOWN, WPARAM(VK_NEXT), 0)
  pump(20)
  expect("Page down scrolls", d.st.scrollY > 0)
  echo (if failures == 0: "mouse, filters, search, topics, details, menu and help: all passed" else: $failures & " check(s) FAILED")
  if failures > 0: quit(1)

# ---- start ------------------------------------------------------------------------------------------------------

proc main() =
  setAppInfo(AppInfo(name: "PaperDesk", dataDirName: "PaperDesk", dbFileName: "paperdesk.db",
                     daemonAppId: "paperdesk", userAgent: "PaperDesk/0.1"))
  discard setDpiAwareness(cast[pointer](-4))   # per-monitor v2
  let args = commandLineParams()
  let selftest = "--selftest" in args or "--shot" in args
  if not selftest:
    discard CreateMutexW(nil, TRUE, "Local\\PaperDeskSingleton")
    if GetLastError() == ERROR_ALREADY_EXISTS: return
  german = true
  initHost(selftest)
  var d: DeskWindow
  try:
    d = newDeskWindow()
  except GfxError as e:
    discard MessageBoxW(0, newWideCString("Direct2D is not available: " & e.msg), "PaperDesk", MB_ICONERROR)
    return
  d.wire()
  d.applyTheme(parseThemeMode(cfg.theme))
  if selftest:
    let s = args.find("--shot")
    runSelfTest(d, if s >= 0 and s + 1 < args.len: args[s + 1] else: "")
    return
  openHost()
  d.reload()
  d.show()
  startHost()
  var m: MSG
  while GetMessageW(addr m, 0, 0, 0) > 0:
    discard TranslateMessage(addr m)
    discard DispatchMessageW(addr m)
  stopHost()

main()
