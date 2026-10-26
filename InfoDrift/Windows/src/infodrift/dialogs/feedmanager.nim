## The "Manage Feeds" window in the glass style (glassui, Dear ImGui): a list of the configured feeds (enable
## checkbox, display name, URL, status) with Add / Edit / Delete, Test Selected / Test All (HTTP checks on a worker
## thread that update the Status column live), Up / Down, the two global keyword lists and OPML import/export.
## Works on a copy of the feed list; OK hands it back through `onDone`, the settings dialog saves it with its own
## OK/Apply. The rules for editing the list live in feedlistlogic.nim. Everything that blocks (message boxes, the
## file picker) runs after the current frame is drawn.

import std/[strutils, atomics]
import winim/lean
import ../config
import ../fetcher
import ../opml
import ../../glassui/[glassdialog, imguilite]
import ./[wincontrols, feedlistlogic]

const
  ManagerTitle = "Manage Feeds"
  ClientWidth  = 760'i32
  ClientHeight = 560'i32
  ListX        = 14'f32
  ListY        = 94'f32
  ListWidth    = 732'f32
  ListHeight   = 330'f32
  RowHeight    = 30'f32
  RowsTop      = 30'f32           # list-local y of the first row (below the column headers)
  NameX        = 48'f32           # list-local column positions
  UrlX         = 250'f32
  StatusX      = 580'f32
  RowWidth     = 700'f32          # leaves room for the list's scrollbar
  EditHeight   = 470'i32
  EditWidth    = 560'i32
  KeywordsHeight = 360'i32
  TextCapacity = 512

type
  TestArgs = object
    ## Input of the feed-test worker thread.
    urls: seq[string]           # feeds to check, in order
    gen: int                    # dialog instance (see gGen)
    hwnd: HWND                  # window that gets a refresh request after each result
    timeoutSec: int             # per-request timeout
    userAgent, proxy: string    # network settings for the requests

  FeedManagerDone* = proc (accepted: bool, feeds: seq[FeedConfig], globalFilters, highlightKeywords: seq[string])

var
  gOpen: bool
  gDialog: GlassDialog
  gFeeds: seq[FeedConfig]         # working copy of the feed list; handed back on OK
  gGlobalFilters: seq[string]     # working copies of the two global keyword lists
  gHighlightKeywords: seq[string]
  gSelected: int                  # selected row, -1 = none
  gStatus: string
  gAccepted: bool
  gOnDone: FeedManagerDone
  gTimeoutSec: int                # network settings used by the Test commands
  gUserAgent, gProxy: string
  gGen: int                       # dialog instance; late test results of an older one are dropped
  gTestChan: Channel[tuple[gen: int, url, status, title: string]]   # worker -> UI: one result per tested feed
  gTestThread: Thread[TestArgs]
  gTestStarted: bool              # a test thread was created at least once (needs joining)
  gTestRunning: Atomic[bool]      # a test run is in progress
  pickFile*: proc(save: bool): string {.nimcall.}   # test seam: replaces the common file dialog

gTestChan.open()

# ── background tests ─────────────────────────────────────────────────────────

proc testWorker(args: TestArgs) {.thread.} =
  ## Checks each feed in turn; after every result (and once more at the end, after clearing the running
  ## flag) it asks the dialog for a frame so the UI thread drains the channel.
  for url in args.urls:
    let checkResult = checkFeed(url, args.timeoutSec, args.userAgent, args.proxy)
    gTestChan.send((args.gen, url, checkResult.status, checkResult.title))
    discard PostMessageW(args.hwnd, UINT(WmGlassRefresh), 0, 0)
  gTestRunning.store(false)
  discard PostMessageW(args.hwnd, UINT(WmGlassRefresh), 0, 0)

proc drainTests() =
  ## Takes all finished test results out of the channel.
  while true:
    let testResult = gTestChan.tryRecv()
    if not testResult.dataAvailable: break
    if testResult.msg.gen != gGen: continue   # result of an earlier dialog instance
    for idx in 0 ..< gFeeds.len:
      if gFeeds[idx].url == testResult.msg.url:
        gFeeds[idx].lastStatus = testResult.msg.status
        if testResult.msg.title.len > 0: gFeeds[idx].title = testResult.msg.title

proc startTest(hwnd: HWND, urls: seq[string]) =
  ## Starts a background check of `urls` and marks their rows "Testing..."; ignored while another run is active.
  if urls.len == 0 or gTestRunning.load(): return
  if gTestStarted: joinThread(gTestThread)   # the previous run has finished
  gTestRunning.store(true)
  gTestStarted = true
  for idx in 0 ..< gFeeds.len:
    if gFeeds[idx].url in urls: gFeeds[idx].lastStatus = "Testing..."
  createThread(gTestThread, testWorker, TestArgs(urls: urls, gen: gGen, hwnd: hwnd,
    timeoutSec: gTimeoutSec, userAgent: gUserAgent, proxy: gProxy))

# ── Add / Edit feed sub-dialog ───────────────────────────────────────────────

var
  gEdOpen: bool
  gEdValues: FeedEditValues
  gEdUrl, gEdName, gEdExclude, gEdHighlight: string   # fixed-size edit buffers
  gEdStatus: string
  gEdAccepted: bool
  gEdCheck: proc (values: FeedEditValues): string
  gEdDone: proc (values: FeedEditValues)

proc label(text: string, y: float32) =
  cursor(14, y + 5)
  imguilite.text(text)

proc editedValues(): FeedEditValues =
  FeedEditValues(url: fromBuffer(gEdUrl).strip(), name: fromBuffer(gEdName).strip(),
                 exclude: fromBuffer(gEdExclude).strip(), highlight: fromBuffer(gEdHighlight).strip(),
                 refreshOverride: gEdValues.refreshOverride, minItems: gEdValues.minItems)

proc drawEditContents(dialog: GlassDialog) =
  const fieldWidth = 500'f32
  if beginCard("##feededit", 14, 54, 532, 340):
    cursor(14, 12); text("Feed URL")
    cursor(14, 34); itemWidth(fieldWidth); discard input("##url", gEdUrl)
    cursor(14, 72); text("Display name (optional)")
    cursor(14, 94); itemWidth(fieldWidth); discard input("##name", gEdName)
    cursor(14, 122); help("Empty: the feed's own title is used as the headline prefix.", fieldWidth)
    cursor(14, 152); text("Exclude keywords (comma-separated, this feed only)")
    cursor(14, 174); itemWidth(fieldWidth); discard input("##exclude", gEdExclude)
    cursor(14, 208); text("Highlight keywords (comma-separated, this feed only)")
    cursor(14, 230); itemWidth(fieldWidth); discard input("##highlight", gEdHighlight)
    label("Refresh override (min, 0 = global)", 266)
    cursor(300, 266); itemWidth(110); discard spin("##refresh", gEdValues.refreshOverride, 0, 1440)
    label("Always keep newest headlines (0 = global)", 298)
    cursor(300, 298); itemWidth(110); discard spin("##minitems", gEdValues.minItems, 0, 500)
  endCard()
  cursor(18, 402); help(gEdStatus, EditWidth.float32 - 36)
  cursor(EditWidth.float32 - 14 - 90 - 8 - 84, EditHeight.float32 - 14 - 32)
  if button("OK", 84, 32):
    let values = editedValues()
    let problem = if gEdCheck.isNil: "" else: gEdCheck(values)
    if problem.len > 0: gEdStatus = problem
    else:
      gEdValues = values
      gEdAccepted = true
      dialog.requestClose()
  sameLine()
  if button("Cancel", 90, 32): dialog.requestClose()

proc showFeedEditDialog(owner: HWND, title: string, initial: FeedEditValues,
                        check: proc (values: FeedEditValues): string, done: proc (values: FeedEditValues)) =
  ## Modal over the manager. `check` returns "" to accept the values or the reason to refuse them;
  ## `done` runs with the edited values when OK was accepted.
  if gEdOpen: return
  gEdOpen = true
  gEdValues = initial
  gEdUrl = toBuffer(initial.url, TextCapacity); gEdName = toBuffer(initial.name, TextCapacity)
  gEdExclude = toBuffer(initial.exclude, TextCapacity); gEdHighlight = toBuffer(initial.highlight, TextCapacity)
  gEdStatus = ""; gEdAccepted = false
  gEdCheck = check; gEdDone = done
  discard openGlassDialog(owner, title, EditWidth, EditHeight, 40, true, drawEditContents,
                          onClosed = proc () =
                            gEdOpen = false
                            if gEdAccepted: gEdDone(gEdValues))

# ── keyword list sub-dialog (global filters / highlight keywords) ────────────

var
  gKwOpen: bool
  gKwText: string
  gKwAccepted: bool
  gKwDone: proc (keywords: seq[string])

proc drawKeywordContents(dialog: GlassDialog) =
  if beginCard("##keywords", 14, 54, 532, 240):
    cursor(14, 12); textMuted("One keyword per line or comma-separated")
    cursor(14, 40); discard inputMultiline("##kwtext", gKwText, 504, 180)
  endCard()
  cursor(EditWidth.float32 - 14 - 90 - 8 - 84, KeywordsHeight.float32 - 14 - 32)
  if button("OK", 84, 32):
    gKwAccepted = true
    dialog.requestClose()
  sameLine()
  if button("Cancel", 90, 32): dialog.requestClose()

proc showKeywordsDialog(owner: HWND, title: string, keywords: seq[string], done: proc (keywords: seq[string])) =
  if gKwOpen: return
  gKwOpen = true
  gKwText = toBuffer(joinKeywords(keywords))
  gKwAccepted = false
  gKwDone = done
  discard openGlassDialog(owner, title, EditWidth, KeywordsHeight, 40, true, drawKeywordContents,
                          onClosed = proc () =
                            gKwOpen = false
                            if gKwAccepted: gKwDone(parseKeywords(fromBuffer(gKwText))))

# ── manager window ───────────────────────────────────────────────────────────

proc fileDialog(hwnd: HWND, save: bool): string =
  ## Export (save) / import (open) file picker for *.opml; "" when cancelled.
  if not pickFile.isNil: return pickFile(save)
  pickFileDialog(hwnd, save, "OPML files (*.opml)", "*.opml", "infodrift-feeds.opml", "opml")

proc fit(text: string, maxWidth: float32): string =
  ## `s` cut with an ellipsis so that it is at most `maxWidth` wide.
  if textWidth(text) <= maxWidth: return text
  var count = text.len
  while count > 0:
    while count > 0 and count < text.len and (ord(text[count]) and 0xC0) == 0x80: dec count   # not inside a UTF-8 sequence
    if count <= 0 or textWidth(text[0 ..< count] & "...") <= maxWidth: break
    dec count
  text[0 ..< max(count, 0)] & "..."

proc doImportOpml(hwnd: HWND) =
  ## Adds the feeds of an OPML file to the list, skipping URLs that are already there.
  let path = fileDialog(hwnd, false)
  if path.len == 0: return
  if not isOpmlFile(path):
    gStatus = "This is not an OPML file."
    return
  let (added, skipped) = mergeImported(gFeeds, loadOpmlFile(path))
  if added > 0: gSelected = gFeeds.len - 1
  gStatus = importSummary(added, skipped)

proc doExportOpml(hwnd: HWND) =
  ## Writes the current feed list to an OPML file.
  let path = fileDialog(hwnd, true)
  if path.len == 0: return
  try:
    saveOpmlFile(gFeeds, path)
    gStatus = "Feeds exported."
  except CatchableError as err:
    gStatus = "Could not write the file: " & err.msg

proc addFeed(dialog: GlassDialog) =
  showFeedEditDialog(dialog.hwnd, "Add Feed", FeedEditValues(),
    check = proc (values: FeedEditValues): string = checkEdit(gFeeds, values),
    done = proc (values: FeedEditValues) =
      gFeeds.add(newFeedFrom(values))
      gSelected = gFeeds.len - 1)

proc editFeed(dialog: GlassDialog) =
  if gSelected < 0 or gSelected >= gFeeds.len: return
  let index = gSelected
  showFeedEditDialog(dialog.hwnd, "Edit Feed", valuesOf(gFeeds[index]),
    check = proc (values: FeedEditValues): string = checkEdit(gFeeds, values, index),
    done = proc (values: FeedEditValues) =
      if index < gFeeds.len: applyEdit(gFeeds[index], values))

proc deleteFeed(dialog: GlassDialog) =
  if gSelected < 0 or gSelected >= gFeeds.len: return
  let prompt = "Delete \"" & displayName(gFeeds[gSelected]) & "\"?"
  if MessageBoxW(dialog.hwnd, prompt, "Delete Feed", MB_YESNO or MB_ICONWARNING) == IDYES:
    gFeeds.delete(gSelected)
    gSelected = min(gSelected, gFeeds.len - 1)

proc drawList() =
  if beginList("##feedlist", ListX, ListY, ListWidth, ListHeight):
    cursor(10, 6); textMuted("On")
    cursor(NameX, 6); textMuted("Display name")
    cursor(UrlX, 6); textMuted("URL")
    cursor(StatusX, 6); textMuted("Status")
    for idx in 0 ..< gFeeds.len:
      let y = RowsTop + idx.float32 * RowHeight
      cursor(0, y)
      if selectable("##row" & $idx, gSelected == idx, RowWidth, RowHeight - 2): gSelected = idx
      cursor(8, y + 2)
      discard checkbox("##on" & $idx, gFeeds[idx].enabled)
      cursor(NameX, y + 5); imguilite.text(fit(displayName(gFeeds[idx]), UrlX - NameX - 10))
      cursor(UrlX, y + 5); imguilite.text(fit(gFeeds[idx].url, StatusX - UrlX - 10))
      cursor(StatusX, y + 5); imguilite.text(fit(gFeeds[idx].lastStatus, RowWidth - StatusX))
    if gFeeds.len == 0:
      cursor(10, RowsTop + 4); help("No feeds yet. Press Add.", 400)
    else:
      cursor(0, RowsTop + gFeeds.len.float32 * RowHeight)   # makes the child scroll to its last row
      imguilite.text("")
  endCard()

proc drawContents(dialog: GlassDialog) =
  drainTests()
  let hasSelection = gSelected >= 0 and gSelected < gFeeds.len
  let testsIdle = not gTestRunning.load()

  # toolbar: manage | reorder | test
  cursor(14, 54)
  if button("Add", 70, 30): dialog.runAfterFrame(proc () = addFeed(dialog))
  sameLine()
  if button("Edit", 70, 30) and hasSelection: dialog.runAfterFrame(proc () = editFeed(dialog))
  sameLine()
  if button("Delete", 76, 30) and hasSelection: dialog.runAfterFrame(proc () = deleteFeed(dialog))
  sameLine(190)
  if button("Up", 56, 30) and hasSelection: gSelected = moveFeed(gFeeds, gSelected, -1)
  sameLine()
  if button("Down", 64, 30) and hasSelection: gSelected = moveFeed(gFeeds, gSelected, 1)
  sameLine(342)
  if button("Test selected", 130, 30) and hasSelection and testsIdle:
    startTest(dialog.hwnd, @[gFeeds[gSelected].url])
  sameLine()
  if button("Test all", 100, 30) and gFeeds.len > 0 and testsIdle:
    var urls: seq[string]
    for feed in gFeeds: urls.add(feed.url)
    startTest(dialog.hwnd, urls)

  drawList()

  cursor(18, ListY + ListHeight + 8); help(gStatus, ClientWidth.float32 - 36)

  # keyword lists and OPML
  let toolsY = ClientHeight.float32 - 14 - 32 - 42
  cursor(14, toolsY)
  if button("Global filters...", 160, 32):
    dialog.runAfterFrame(proc () =
      showKeywordsDialog(dialog.hwnd, "Global Filters", gGlobalFilters,
                         proc (keywords: seq[string]) = gGlobalFilters = keywords))
  sameLine()
  if button("Highlight keywords...", 190, 32):
    dialog.runAfterFrame(proc () =
      showKeywordsDialog(dialog.hwnd, "Highlight Keywords", gHighlightKeywords,
                         proc (keywords: seq[string]) = gHighlightKeywords = keywords))
  sameLine()
  if button("Import OPML...", 140, 32): dialog.runAfterFrame(proc () = doImportOpml(dialog.hwnd))
  sameLine()
  if button("Export OPML...", 140, 32): dialog.runAfterFrame(proc () = doExportOpml(dialog.hwnd))

  cursor(ClientWidth.float32 - 14 - 90 - 8 - 84, ClientHeight.float32 - 14 - 32)
  if button("OK", 84, 32):
    gAccepted = true
    dialog.requestClose()
  sameLine()
  if button("Cancel", 90, 32): dialog.requestClose()

proc showFeedManagerDialog*(owner: HWND, feeds: seq[FeedConfig], globalFilters, highlightKeywords: seq[string],
                            timeoutSec: int, userAgent, proxy: string, onDone: FeedManagerDone) =
  ## Opens the window and returns at once (the program's message loop runs it). `onDone` is called when it is
  ## gone; on OK (accepted) it receives the edited feeds (order, names, enabled flags, statuses, exclude/highlight
  ## keywords) and the two global keyword lists. `timeoutSec`/`userAgent`/`proxy` are what the Test buttons use.
  if gOpen: return
  gOpen = true
  gFeeds = feeds; gGlobalFilters = globalFilters; gHighlightKeywords = highlightKeywords
  gSelected = if feeds.len > 0: 0 else: -1
  gStatus = ""
  gAccepted = false
  gOnDone = onDone
  gTimeoutSec = max(1, timeoutSec); gUserAgent = userAgent; gProxy = proxy
  inc gGen   # results of tests from an earlier instance are then ignored
  gDialog = openGlassDialog(owner, ManagerTitle, ClientWidth, ClientHeight, 40, true, drawContents,
                            onClosed = proc () =
                              gOpen = false
                              gDialog = nil
                              if not gOnDone.isNil: gOnDone(gAccepted, gFeeds, gGlobalFilters, gHighlightKeywords))
