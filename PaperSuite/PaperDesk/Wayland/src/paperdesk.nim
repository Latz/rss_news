## PaperDesk (Linux / Wayland): the mouse version of PaperRadar on a Qt window (deskwindowqt). Same pipeline as on
## Windows (common/src: feed daemon or own fetch -> score -> gist -> PDF vault), data in $XDG_DATA_HOME/paperdesk.
##
##   paperdesk              run
##   paperdesk --selftest   open the window on a sample database and drive it with simulated mouse events (shell
##                          commands, dialogs and the clipboard are only logged), exit with 1 on a failed check
##   paperdesk --shot FILE  same, and save screenshots of the window (PNG)
import std/[monotimes, os, strutils, times]
import appinfo, sample, config
import db/paper_repo
import engine/vault
import host
import gfxqt/theme
import qtwin, qtwidgets
import desk/[model, palette]
import deskwindowqt, qtfeeds, qttopic

import gfxqt/com
proc qkSaveGrab(widget: pointer, path: cstring) {.importcpp: "qk::saveGrab((QWidget*)#, #)", header: glue.}
import types, topics, ingest

proc nowMs(): int64 = getMonoTime().ticks div 1_000_000

proc pump(milliseconds: int) =
  let until = nowMs() + milliseconds
  while nowMs() < until:
    processEvents()
    sleep(2)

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
  window.show(maximized = false)
  pump(500)
  var failures = 0
  proc expect(name: string, ok: bool) =
    echo (if ok: "PASS  " else: "FAIL  "), name
    if not ok: inc failures
  proc event(kind: int, x, y: float32, a = 0, b = 0) =
    window.handle(WinEvent(kind: kind, x: x, y: y, a: a, b: b))
    pump(20)
  proc click(x, y: float32) =
    event(EvMouseMove, x, y)
    event(EvMouseDown, x, y)
    event(EvMouseUp, x, y)
  proc clickRect(rect: Box) = click(rect.x + rect.w / 2, rect.y + rect.h / 2)
  proc wheel(x, y: float32, notches: float32) = window.handle(WinEvent(kind: EvWheel, x: x, y: notches, b: int(y)))
  proc typeText(text: string) =
    for character in text: window.handle(WinEvent(kind: EvKey, text: $character))
    pump(30)
  proc key(virtualKey: int, text = "") =
    window.handle(WinEvent(kind: EvKey, a: virtualKey, text: text))
    pump(20)
  proc side(kind: SideKind, label = ""): Box =
    for item in window.sc.side:
      if item.kind == kind and (label.len == 0 or item.label == label): return item.sideRect
  proc shot(name: string) =
    if shotPath.len > 0:
      repaintNow(window.hwnd)
      let path = shotPath.changeFileExt("") & name & ".png"
      echo "screenshot: ", path, (if saveGrab(window.hwnd, path): "" else: " (failed)")
  let (viewWidth, viewHeight) = (window.widthDip, window.heightDip)
  let total0 = window.st.total
  expect("all 800 sample papers are listed", total0 == 800)
  expect("the sidebar lists categories", window.sc.side.len > 4)
  shot("")
  let toolbar = toolbarRects(viewWidth)
  event(EvMouseMove, toolbar.pdf.x + 5, toolbar.pdf.y + 5)
  expect("hovering a chip explains it", window.st.hover.kind == hkChipPdf and hintFor(window.st.hover.kind).len > 0)
  let card0 = window.st.cardRect(0, viewWidth, viewHeight)
  click(card0.x + 300, card0.y + 20)
  expect("a click selects the card", window.st.selected == 0)
  wheel(card0.x + 300, card0.y + 20, -3)
  expect("the wheel scrolls", window.st.scrollY > 0)
  let track = trackRect(viewWidth, viewHeight)
  event(EvMouseMove, track.x + 5, track.y + 20)
  event(EvMouseDown, track.x + 5, track.y + 20)
  event(EvMouseMove, track.x + 5, track.y + track.h + 200, a = 1)
  event(EvMouseUp, track.x + 5, track.y + track.h + 200)
  expect("dragging the scrollbar to the end", abs(window.st.scrollY - window.st.maxScroll(viewWidth, viewHeight)) < 1 and
         window.sc.base + window.sc.items.len == 800)
  key(0x24)
  expect("Home goes back to the top", window.st.scrollY == 0 and window.sc.base == 0)
  clickRect(toolbarRects(viewWidth).best)
  expect("Beste sorts by score", window.st.sortBest and window.sc.items[0].relevanceScore >= window.sc.items[10].relevanceScore)
  clickRect(toolbarRects(viewWidth).score)
  expect("Score >= 50 narrows the list", window.st.total < total0 and window.st.total > 0)
  clickRect(toolbarRects(viewWidth).score)
  clickRect(toolbarRects(viewWidth).newest)
  clickRect(side(skCat))
  let cat = window.st.category
  expect("a subject in the sidebar filters", cat.len > 0 and window.st.total < total0)
  clickRect(side(skCat, cat))
  expect("clicking it again lifts the filter", window.st.category == "" and window.st.total == total0)
  click(toolbarRects(viewWidth).search.x + 40, toolbarRects(viewWidth).search.y + 10)
  expect("clicking the box focuses it", window.st.searchFocus)
  typeText("fuzz")
  expect("typing searches", window.st.search == "fuzz" and window.st.total > 0 and window.st.total < total0)
  key(0x08, "\b")
  expect("Backspace edits", window.st.search == "fuz")
  key(0x25); key(0x2E)
  expect("arrows and Delete edit in the middle", window.st.search == "fu")
  clickRect(toolbarRects(viewWidth).clear)
  expect("the x clears the search", window.st.search == "" and window.st.total == total0)
  key(0x1B, "\x1B")
  expect("Esc leaves the box", not window.st.searchFocus)
  # watched topics
  click(toolbarRects(viewWidth).search.x + 40, toolbarRects(viewWidth).search.y + 10)
  typeText("memory safety")
  let hits = window.st.total
  clickRect(toolbarRects(viewWidth).watch)
  expect("★ with a search asks for the topic", window.topicAsked.count == 1 and window.topicAsked.isNew and
         window.topicAsked.topic.terms == @["memory safety"])
  expect("OK saves the topic", window.saveTopicFromDialog(window.topicAsked.topic, true) == "" and watched.len == 1)
  clickRect(toolbarRects(viewWidth).clear)
  clickRect(side(skTopic))
  expect("clicking a topic filters", window.st.topic == "memory safety" and window.st.total == hits)
  clickRect(side(skAll))
  expect("Alle lifts the topic filter", window.st.topic == "" and window.st.total == total0)
  let entry = RawEntry(guid: "g-new", title: "A fresh look at memory safety", link: "https://arxiv.org/abs/2699.12345",
                       feedUrl: "https://rss.arxiv.org/rss/cs.SE", body: "We study memory safety in practice.",
                       published: now + 500)
  expect("a new matching paper is stored", repo.storeEntries(scoreCfg, @[entry], watched) == 1)
  onNewData(1)
  pump(30)
  expect("it is an unseen hit", repo.watchNewTotal() == 1 and window.sc.items[0].watchNew and "1 neue Treffer" in window.title)
  shot("_watch")
  # details
  clickRect(cardButtons(window.st.cardRect(0, viewWidth, viewHeight)).details)
  expect("Details opens the overlay with the abstract", window.st.detailOpen and window.sc.detail.abstractRaw.len > 0)
  expect("looking at it marks it seen", repo.watchNewTotal() == 0)
  shot("_details")
  click(SidebarW + 100, ToolbarH + 40)
  expect("a click outside closes it", not window.st.detailOpen)
  # PDF open / folder against a temporary vault
  let root = getTempDir() / "paperdesk_wl_vault"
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
  shellLog.setLen(0)
  clickRect(cardButtons(window.st.cardRect(0, viewWidth, viewHeight)).open)
  expect("[PDF öffnen] opens the vault file", shellLog == @[file] and repo.loadDetail(tid).isPdfDownloaded)
  shellLog.setLen(0)
  clickRect(cardButtons(window.st.cardRect(0, viewWidth, viewHeight)).folder)
  expect("[Ordner] shows it in the file manager", shellLog == @["reveal " & file])
  window.menuChoice = 5
  let card3 = window.st.cardRect(0, viewWidth, viewHeight)
  event(EvRightUp, card3.x + 300, card3.y + 20)
  expect("the context menu copies the title", window.menuShown and window.clipLog == @["Vault test paper"])
  removeDir(root)
  # stopping a topic
  window.askAnswer = true
  let del = side(skTopic)
  event(EvMouseMove, SidebarW - 20, del.y + 10)
  event(EvMouseDown, SidebarW - 20, del.y + 10)
  event(EvMouseUp, SidebarW - 20, del.y + 10)
  expect("'Yes' stops watching it", watched.len == 0)
  # theme, feeds, help
  window.applyTheme(tmDark)
  clickRect(themeRect(viewHeight))
  expect("the sidebar row cycles dark -> auto", window.themeMode == tmAuto)
  clickRect(themeRect(viewHeight))
  expect("auto -> light", window.themeMode == tmLight and not paletteDark)
  shot("_light")
  clickRect(themeRect(viewHeight)); clickRect(themeRect(viewHeight))
  window.applyTheme(tmDark)
  clickRect(toolbarRects(viewWidth).feeds)
  expect("the Feeds chip asks for the feed dialog", window.feedsOpened)
  if shotPath.len > 0:                                   # the real dialogs, only for the screenshots
    showTopicDialog(widgetOf(window.hwnd), Topic(name: "Fuzzing", terms: @["fuzz", "symbolic execution"]), false,
                    @["cs.SE", "cs.PL"], proc (edited: Topic): string = "")
    pump(400)
    expect("the topic dialog opens", topicDialogWidget() != nil)
    if topicDialogWidget() != nil:
      qkSaveGrab(topicDialogWidget(), (shotPath.changeFileExt("") & "_topic.png").cstring)
      close(topicDialogWidget())
    discard repo.addFeed("https://rss.arxiv.org/rss/cs.SE", "arXiv cs.SE")
    showFeedSettings(widgetOf(window.hwnd), nil)
    pump(400)
    expect("the feed dialog opens", feedDialogWidget() != nil)
    if feedDialogWidget() != nil:
      qkSaveGrab(feedDialogWidget(), (shotPath.changeFileExt("") & "_feeds.png").cstring)
      close(feedDialogWidget())
    pump(200)
    expect("... and both close", topicDialogWidget() == nil and feedDialogWidget() == nil)
  clickRect(toolbarRects(viewWidth).help)
  expect("? opens the help", window.st.helpOpen)
  shot("_help")
  click(300, 300)
  expect("a click closes it", not window.st.helpOpen)
  key(0x28)
  expect("arrow keys move the selection", window.st.selected >= 0)
  echo (if failures == 0: "self test: all passed" else: $failures & " check(s) FAILED")
  if failures > 0: quit(1)

proc main() =
  setAppInfo(AppInfo(name: "PaperDesk", dataDirName: "PaperDesk", dbFileName: "paperdesk.db",
                     daemonAppId: "paperdesk", userAgent: "PaperDesk/0.1"))
  let args = commandLineParams()
  let selftest = "--selftest" in args or "--shot" in args
  german = true
  initQt("de.latz.paperdesk", "PaperDesk")
  initWidgetKit()
  initHost(selftest)
  let window = newDeskWindow()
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
  runLoop()
  stopHost()

main()
