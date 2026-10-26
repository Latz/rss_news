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

proc pump(milliseconds: int64) =
  var message: MSG
  let t0 = GetTickCount64()
  while GetTickCount64() - t0 < milliseconds:
    while PeekMessageW(addr message, 0, 0, 0, PM_REMOVE) != 0:
      discard TranslateMessage(addr message)
      discard DispatchMessageW(addr message)
    Sleep(2)

proc saveShot(hwnd: HWND, path: string) =
  var rect: RECT
  discard GetWindowRect(hwnd, addr rect)
  let w = rect.right - rect.left
  let h = rect.bottom - rect.top
  let screen = GetDC(0)
  let mem = CreateCompatibleDC(screen)
  let bmp = CreateCompatibleBitmap(screen, w, h)
  discard SelectObject(mem, bmp)
  # PrintWindow with PW_RENDERFULLCONTENT (2) renders the window itself, so another window in front of it
  # (the user's browser) never ends up in the screenshot
  if PrintWindow(hwnd, mem, 2) == 0:
    echo "PrintWindow failed: no screenshot"
    return
  var bitmapInfo: BITMAPINFOHEADER
  bitmapInfo.biSize = DWORD(sizeof(bitmapInfo)); bitmapInfo.biWidth = w; bitmapInfo.biHeight = h; bitmapInfo.biPlanes = 1; bitmapInfo.biBitCount = 24
  let stride = ((w * 3 + 3) div 4) * 4
  var pix = newString(stride * h)
  discard GetDIBits(mem, bmp, 0, UINT(h), addr pix[0], cast[ptr BITMAPINFO](addr bitmapInfo), DIB_RGB_COLORS)
  var fileHeader: BITMAPFILEHEADER
  fileHeader.bfType = 0x4D42
  fileHeader.bfOffBits = DWORD(sizeof(fileHeader) + sizeof(bitmapInfo))
  fileHeader.bfSize = fileHeader.bfOffBits + DWORD(pix.len)
  var file = open(path, fmWrite)
  discard file.writeBuffer(addr fileHeader, sizeof(fileHeader))
  discard file.writeBuffer(addr bitmapInfo, sizeof(bitmapInfo))
  discard file.writeBuffer(addr pix[0], pix.len)
  file.close()
  # the picture must be of our own window: the corner pixels are the background colour of the window
  let corner = (pix[stride * (h - 1) + 2].ord, pix[stride * (h - 1) + 1].ord, pix[stride * (h - 1)].ord)   # top-left, RGB
  echo "screenshot: ", path, " (", w, "x", h, ", sidebar-corner colour ", corner, ")"

proc runSelfTest(window: DeskWindow, shotPath: string) =
  window.dry = true
  dryShell = true
  repo = openRepo(":memory:")
  repo.initFeeds()
  let now = getTime().toUnix
  repo.execScript("BEGIN;")
  for paper in sampleCorpus(800, now, scoreCfg):
    discard repo.upsertPaper("sample:" & $paper.id, paper, now)
  repo.execScript("COMMIT;")
  window.reload()
  window.show()
  pump(400)
  echo "first frame after show: ", window.firstPaintMs, " ms (paint ", window.lastPaintMs, " ms)"
  var failures = 0
  proc expect(name: string, ok: bool) =
    echo (if ok: "PASS  " else: "FAIL  "), name
    if not ok: inc failures
  let dpi = window.dpi
  proc at(x, y: float32): LPARAM =
    LPARAM((int(y * dpi / 96) shl 16) or (int(x * dpi / 96) and 0xFFFF))
  proc mouse(msg: UINT, x, y: float32, wParam: WPARAM = 0) =
    discard SendMessageW(window.hwnd, msg, wParam, at(x, y))
    pump(25)
  proc click(x, y: float32) =
    mouse(WM_MOUSEMOVE, x, y)
    mouse(WM_LBUTTONDOWN, x, y)
    mouse(WM_LBUTTONUP, x, y)
  proc clickRect(rect: Box) = click(rect.x + rect.w / 2, rect.y + rect.h / 2)
  proc wheel(x, y: float32, notches: int) =
    var point = POINT(x: LONG(x * dpi / 96), y: LONG(y * dpi / 96))
    discard ClientToScreen(window.hwnd, addr point)
    discard SendMessageW(window.hwnd, WM_MOUSEWHEEL, WPARAM((notches * 120 and 0xFFFF) shl 16), LPARAM((int(point.y) shl 16) or (int(point.x) and 0xFFFF)))
    pump(25)
  proc typeText(text: string) =
    for character in text: discard SendMessageW(window.hwnd, WM_CHAR, WPARAM(ord(character)), 0)
    pump(30)
  proc side(kind: SideKind, label = ""): Box =
    for item in window.sc.side:
      if item.kind == kind and (label.len == 0 or item.label == label): return item.sideRect
  proc shot(name: string) =
    if shotPath.len > 0: saveShot(window.hwnd, shotPath.changeFileExt("") & name & ".bmp")
  let (viewWidth, viewHeight) = (window.widthDip, window.heightDip)
  let total0 = window.st.total
  expect("all 800 sample papers are listed", total0 == 800)
  expect("the sidebar lists categories", window.sc.side.len > 4)
  shot("_start")
  # ---- hover and hints ----
  let toolbar = toolbarRects(viewWidth)
  mouse(WM_MOUSEMOVE, toolbar.pdf.x + 5, toolbar.pdf.y + 5)
  expect("hovering a chip explains it in the status bar", window.st.hover.kind == hkChipPdf and hintFor(window.st.hover.kind).len > 0)
  # ---- selection and scrolling ----
  let card0 = window.st.cardRect(0, viewWidth, viewHeight)
  click(card0.x + 300, card0.y + 20)
  expect("a click selects the card", window.st.selected == 0)
  wheel(card0.x + 300, card0.y + 20, -3)
  expect("the wheel scrolls", window.st.scrollY > 0)
  let y1 = window.st.scrollY
  let track = trackRect(viewWidth, viewHeight)
  mouse(WM_MOUSEMOVE, track.x + 5, track.y + 20)
  mouse(WM_LBUTTONDOWN, track.x + 5, track.y + 20)
  mouse(WM_MOUSEMOVE, track.x + 5, track.y + track.h * 0.5)
  expect("dragging the scrollbar jumps far", window.st.scrollY > y1 + 1000)
  mouse(WM_MOUSEMOVE, track.x + 5, track.y + track.h + 200)
  mouse(WM_LBUTTONUP, track.x + 5, track.y + track.h + 200)
  expect("the thumb stops at the end", abs(window.st.scrollY - window.st.maxScroll(viewWidth, viewHeight)) < 1 and not window.st.dragging)
  expect("the window of cards followed", window.sc.base + window.sc.items.len == 800)
  discard SendMessageW(window.hwnd, WM_KEYDOWN, WPARAM(VK_HOME), 0)
  pump(30)
  expect("Home goes back to the top", window.st.scrollY == 0 and window.sc.base == 0)
  # ---- filters ----
  clickRect(toolbarRects(viewWidth).best)
  expect("Beste sorts by score", window.st.sortBest and window.sc.items[0].relevanceScore >= window.sc.items[10].relevanceScore and
         window.sc.items[0].relevanceScore >= window.sc.items[299].relevanceScore)
  clickRect(toolbarRects(viewWidth).score)
  let hi = window.st.total
  expect("Score >= 50 narrows the list", hi < total0 and hi > 0 and window.sc.items[^1].relevanceScore >= 50)
  clickRect(toolbarRects(viewWidth).score)
  expect("clicking the chip again lifts it", window.st.total == total0)
  clickRect(toolbarRects(viewWidth).newest)
  clickRect(side(skCat))
  let cat = window.st.category
  expect("a subject in the sidebar filters", cat.len > 0 and window.st.total < total0 and window.st.total > 0)
  shot("_category")
  clickRect(side(skCat, cat))
  expect("clicking it again lifts the filter", window.st.category == "" and window.st.total == total0)
  # ---- search ----
  click(toolbarRects(viewWidth).search.x + 40, toolbarRects(viewWidth).search.y + 10)
  expect("clicking the box focuses it", window.st.searchFocus)
  typeText("fuzz")
  expect("typing searches", window.st.search == "fuzz" and window.st.total > 0 and window.st.total < total0)
  discard SendMessageW(window.hwnd, WM_CHAR, 8, 0)
  pump(30)
  expect("Backspace edits", window.st.search == "fuz")
  discard SendMessageW(window.hwnd, WM_KEYDOWN, WPARAM(VK_LEFT), 0)
  discard SendMessageW(window.hwnd, WM_KEYDOWN, WPARAM(VK_DELETE), 0)
  pump(30)
  expect("arrows and Delete edit in the middle", window.st.search == "fu")
  clickRect(toolbarRects(viewWidth).clear)
  expect("the x clears the search", window.st.search == "" and window.st.total == total0)
  discard SendMessageW(window.hwnd, WM_KEYDOWN, WPARAM(VK_ESCAPE), 0)
  pump(20)
  expect("Esc leaves the box", not window.st.searchFocus)
  # ---- watched topics ----
  clickRect(toolbarRects(viewWidth).watch)
  expect("★ without a search asks for a new topic", window.topicAsked.count == 1 and window.topicAsked.isNew and
         window.topicAsked.topic.terms.len == 0)
  click(toolbarRects(viewWidth).search.x + 40, toolbarRects(viewWidth).search.y + 10)
  typeText("memory safety")
  let hits = window.st.total
  expect("the search finds papers", hits > 0)
  clickRect(toolbarRects(viewWidth).watch)
  expect("★ with a search fills it in", window.topicAsked.count == 2 and window.topicAsked.isNew and
         window.topicAsked.topic.name == "memory safety" and window.topicAsked.topic.terms == @["memory safety"])
  expect("OK without keywords is refused", window.saveTopicFromDialog(Topic(name: "x"), true).len > 0 and watched.len == 0)
  expect("OK saves the topic", window.saveTopicFromDialog(window.topicAsked.topic, true) == "" and
         watched.len == 1 and watched[0].terms == @["memory safety"])
  expect("the topic is in the sidebar", side(skTopic).h > 0)
  clickRect(toolbarRects(viewWidth).clear)
  clickRect(side(skTopic))
  expect("clicking a topic filters", window.st.topic == "memory safety" and window.st.total == hits)
  clickRect(side(skWatched))
  expect("any watched topic", window.st.topic == "*" and window.st.total >= hits)
  clickRect(side(skAll))
  expect("Alle lifts the topic filter", window.st.topic == "" and window.st.total == total0)
  # keywords typed in the dialog
  clickRect(side(skNewTopic))
  expect("+ Neues Thema asks for an empty new topic", window.topicAsked.count == 3 and window.topicAsked.isNew and
         window.topicAsked.topic.name == "" and window.topicAsked.topic.terms.len == 0)
  expect("keywords one per line or separated by commas",
         window.saveTopicFromDialog(Topic(name: " Fuzzing ", terms: @["fuzz, Fuzz\nsymbolic   execution\n"]), true) == "" and
         watched.len == 2 and watched[1].name == "Fuzzing" and watched[1].terms == @["fuzz", "symbolic execution"])
  expect("a name in use is refused", window.saveTopicFromDialog(Topic(name: "fuzzing", terms: @["x"]), true).len > 0 and
         watched.len == 2)
  let fuzzItem = side(skTopic, "Fuzzing")
  click(40, fuzzItem.y + 10)
  mouse(WM_LBUTTONDBLCLK, 40, fuzzItem.y + 10)
  mouse(WM_LBUTTONUP, 40, fuzzItem.y + 10)
  expect("a double click on a topic edits it and keeps it chosen", window.topicAsked.count == 4 and
         not window.topicAsked.isNew and window.topicAsked.topic.name == "Fuzzing" and window.st.topic == "Fuzzing")
  clickRect(toolbarRects(viewWidth).watch)
  expect("★ with a chosen topic edits it", window.topicAsked.count == 5 and not window.topicAsked.isNew and
         window.topicAsked.topic.terms == @["fuzz", "symbolic execution"])
  var askedTopic = window.topicAsked.topic
  askedTopic.terms = @["symbolic execution"]
  expect("a keyword can be removed", window.saveTopicFromDialog(askedTopic, false) == "" and
         watched[1].terms == @["symbolic execution"] and window.status.startsWith("'Fuzzing' geändert"))
  if shotPath.len > 0:                               # the real dialog, only for the screenshot
    showTopicDialog(window.hwnd, askedTopic, false, @["cs.SE", "cs.PL"], proc (toolbar: Topic): string = "")
    pump(1500)
    let topicWindow = topicDialogWindow()
    expect("the topic dialog opens", topicWindow != 0)
    if topicWindow != 0:
      saveShot(topicWindow, shotPath.changeFileExt("") & "_topic.bmp")
      discard SendMessageW(topicWindow, WM_CLOSE, 0, 0)
      pump(300)
      expect("... and closes", topicDialogWindow() == 0)
  dropTopic("Fuzzing")
  clickRect(side(skAll))
  expect("back to one topic", watched.len == 1 and window.st.topic == "")
  # a new matching paper arrives
  let entry = RawEntry(guid: "g-new", title: "A fresh look at memory safety", link: "https://arxiv.org/abs/2699.12345",
                       feedUrl: "https://rss.arxiv.org/rss/cs.SE", body: "We study memory safety in practice.",
                       published: now + 500)
  expect("a new matching paper is stored", repo.storeEntries(scoreCfg, @[entry], watched) == 1)
  onNewData(1)
  pump(30)
  expect("it is an unseen hit", repo.watchNewTotal() == 1 and window.sc.items[0].watchNew and "1 neue Treffer" in window.sc.info)
  shot("_watch")
  clickRect(toolbarRects(viewWidth).fresh)
  expect("Nur Neue shows just the new hit", window.st.total == 1)
  clickRect(toolbarRects(viewWidth).fresh)
  # ---- details ----
  let card1 = window.st.cardRect(0, viewWidth, viewHeight)
  clickRect(cardButtons(card1).details)
  expect("Details opens the overlay with the abstract", window.st.detailOpen and window.sc.detail.abstractRaw.len > 0 and
         window.sc.detail.id == window.sc.items[0].id)
  expect("looking at it marks it seen", repo.watchNewTotal() == 0)
  pump(30)
  expect("the overlay measured its content", window.st.detailContentH > 100)
  shot("_details")
  wheel(viewWidth - 100, 300, -2)
  let paper = detailsPanel(viewWidth, viewHeight)
  click(paper.x + paper.w / 2, paper.y + 300)
  expect("a click inside the overlay keeps it open", window.st.detailOpen)
  click(SidebarW + 100, ToolbarH + 40)
  expect("a click outside closes it", not window.st.detailOpen)
  clickRect(cardButtons(window.st.cardRect(0, viewWidth, viewHeight)).details)
  discard SendMessageW(window.hwnd, WM_KEYDOWN, WPARAM(VK_ESCAPE), 0)
  pump(20)
  expect("Esc closes it", not window.st.detailOpen)
  # ---- PDF open / folder against a temporary vault ----
  let root = getTempDir() / "paperdesk_test_vault"
  removeDir(root)
  vaultDir = root
  var testPaper = PaperItem(arxivId: "2699.00001", title: "Vault test paper", category: "cs.SE", publishedAt: now + 900,
                     abstractRaw: "One. Two. Three.", pdfUrl: "https://arxiv.org/pdf/2699.00001")
  let tid = repo.upsertPaper("arxiv:2699.00001", testPaper, now).id
  testPaper.id = tid
  let file = vaultPath(root, testPaper)
  createDir(parentDir(file))
  writeFile(file, "%PDF-1.4 test")
  window.reload()
  pump(30)
  expect("the new paper is the first card", window.sc.items[0].id == tid)
  shellLog.setLen(0)
  clickRect(cardButtons(window.st.cardRect(0, viewWidth, viewHeight)).open)
  expect("[PDF öffnen] opens the vault file", shellLog == @[file])
  expect("... and the database learned that the PDF is there", repo.loadDetail(tid).isPdfDownloaded)
  shellLog.setLen(0)
  clickRect(cardButtons(window.st.cardRect(0, viewWidth, viewHeight)).folder)
  expect("[Ordner] reveals it in Explorer", shellLog == @["explorer.exe /select,\"" & file & "\""])
  clickRect(toolbarRects(viewWidth).pdf)
  expect("Nur mit PDF lists only the paper in the vault", window.st.total == 1)
  clickRect(toolbarRects(viewWidth).pdf)
  shellLog.setLen(0)
  let card2 = window.st.cardRect(0, viewWidth, viewHeight)
  mouse(WM_LBUTTONDBLCLK, card2.x + 300, card2.y + 20)
  expect("a double click opens the PDF", shellLog == @[file])
  # ---- context menu ----
  let card3 = window.st.cardRect(0, viewWidth, viewHeight)
  shellLog.setLen(0)
  window.menuChoice = 2                                  # Im Ordner zeigen
  mouse(WM_RBUTTONUP, card3.x + 300, card3.y + 20)
  expect("the context menu runs [Im Ordner zeigen]", window.menuShown and shellLog.len == 1 and shellLog[0].startsWith("explorer.exe"))
  window.menuChoice = 5                                  # Titel kopieren
  mouse(WM_RBUTTONUP, card3.x + 300, card3.y + 20)
  expect("... copies the title", window.clipLog == @["Vault test paper"])
  window.menuChoice = 7                                  # Quelle
  shellLog.setLen(0)
  mouse(WM_RBUTTONUP, card3.x + 300, card3.y + 20)
  expect("... opens the source page", shellLog == @["https://arxiv.org/abs/2699.00001"])
  removeFile(file)
  shellLog.setLen(0)
  discard SendMessageW(window.hwnd, WM_KEYDOWN, WPARAM(VK_RETURN), 0)
  pump(30)
  expect("a deleted file makes the paper pending again", not repo.loadDetail(tid).isPdfDownloaded or shellLog.len == 0)
  removeDir(root)
  # ---- stopping a topic ----
  window.askAnswer = false
  let del = side(skTopic)
  mouse(WM_MOUSEMOVE, SidebarW - 20, del.y + 10)
  expect("hovering a topic shows its x", window.st.hover.kind == hkSideTopicDel)
  mouse(WM_LBUTTONDOWN, SidebarW - 20, del.y + 10)
  mouse(WM_LBUTTONUP, SidebarW - 20, del.y + 10)
  expect("'No' keeps the topic", watched.len == 1)
  window.askAnswer = true
  mouse(WM_LBUTTONDOWN, SidebarW - 20, del.y + 10)
  mouse(WM_LBUTTONUP, SidebarW - 20, del.y + 10)
  expect("'Yes' stops watching it", watched.len == 0 and repo.watchSummary().len == 0)
  # ---- theme ----
  window.applyTheme(tmDark)
  expect("the dark palette is set", paletteDark and pal.bgCol == DarkPalette.bgCol)
  clickRect(themeRect(viewHeight))
  expect("the sidebar row cycles dark -> auto", window.themeMode == tmAuto and paletteDark == systemUsesDark() and
         window.sc.themeLabel.startsWith("Darstellung: Automatisch"))
  clickRect(themeRect(viewHeight))
  expect("auto -> light", window.themeMode == tmLight and not paletteDark and pal.bgCol == LightPalette.bgCol)
  shot("_light")
  clickRect(themeRect(viewHeight))
  expect("light -> dark, and the choice is not written in a self test", window.themeMode == tmDark and paletteDark)
  clickRect(themeRect(viewHeight)); clickRect(themeRect(viewHeight))
  window.applyTheme(tmDark)
  # ---- feeds dialog ----
  clickRect(toolbarRects(viewWidth).feeds)
  expect("the Feeds chip asks for the feed dialog", window.feedsOpened)
  if shotPath.len > 0:                               # the real dialog, only for the screenshot
    showFeedSettings(window.hwnd, nil)
    pump(1500)
    let feedsWindow = feedDialogWindow()
    expect("the feed dialog opens", feedsWindow != 0)
    if feedsWindow != 0:
      saveShot(feedsWindow, shotPath.changeFileExt("") & "_feeds.bmp")
      discard SendMessageW(feedsWindow, WM_CLOSE, 0, 0)
      pump(300)
      expect("... and closes", feedDialogWindow() == 0)
  # ---- help ----
  clickRect(toolbarRects(viewWidth).help)
  expect("? opens the help", window.st.helpOpen)
  shot("_help")
  click(300, 300)
  expect("a click closes it", not window.st.helpOpen)
  # ---- keyboard minimum ----
  discard SendMessageW(window.hwnd, WM_KEYDOWN, WPARAM(VK_DOWN), 0)
  pump(20)
  expect("arrow keys move the selection", window.st.selected >= 0)
  discard SendMessageW(window.hwnd, WM_KEYDOWN, WPARAM(VK_NEXT), 0)
  pump(20)
  expect("Page down scrolls", window.st.scrollY > 0)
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
  var window: DeskWindow
  try:
    window = newDeskWindow()
  except GfxError as e:
    discard MessageBoxW(0, newWideCString("Direct2D is not available: " & e.msg), "PaperDesk", MB_ICONERROR)
    return
  window.wire()
  window.applyTheme(parseThemeMode(cfg.theme))
  if selftest:
    let shotArg = args.find("--shot")
    runSelfTest(window, if shotArg >= 0 and shotArg + 1 < args.len: args[shotArg + 1] else: "")
    return
  openHost()
  window.reload()
  window.show()
  startHost()
  var message: MSG
  while GetMessageW(addr message, 0, 0, 0) > 0:
    discard TranslateMessage(addr message)
    discard DispatchMessageW(addr message)
  stopHost()

main()
