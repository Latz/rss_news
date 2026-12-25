## The feed list of a settings window, drawn with imguilite inside a GlassDialog: one row per feed (on/off, name, address,
## delete) and a card to add a feed by its address, which is checked (feedcore.checkFeed) before it is accepted.
## One source for every program; the program owns the dialog, the tab and the OK button:
##
##   let ed = initFeedEditor(rows, userAgent)       # when the dialog opens
##   ed.draw(dialog, x, y, w, h)                    # in the dialog's draw proc, inside the Feeds tab
##   let feeds = ed.result()                        # on OK (cleaned; empty = nothing valid)
import std/[strutils, tables]
import winim/lean
import winim/inc/commdlg
import feedcore/fetcher
import feedcore/[feedrules, opml]
import ./[glassdialog, imguilite]
export feedrules

const
  FieldCapacity = 512        # bytes of a row's name / address field
  CheckTimeoutSec = 10
  AddCardHeight = 106'f32    # address + Add / OPML buttons / help line
  RowHeight = 34'f32
  ScrollbarRoom = 18'f32
  NameWidth = 150'f32
  DeleteWidth = 32'f32
  OpmlButtonWidth = 150'f32
  IntervalWidth = 56'f32     # the muted "3 h" column (only when the host knows the daemon's intervals)

type
  EditRow = object
    enabled: bool
    name, url: string        # fixed-size edit buffers
    category: string
    refreshMinutes, weight: int

  FeedEditor* = ref object
    rows: seq[EditRow]
    original: seq[FeedRow]
    newUrl: string           # edit buffer of the "add" field
    userAgent: string
    texts*: FeedTexts
    status*: string          ## the last message (checking / found / not valid); the host shows it and may clear it
    onProblem*: proc (title, message, url: string)   ## optional: a feed that could not be added needs more than the status line
    intervals*: Table[string, int]   ## feed address -> seconds between its checks (display only; empty = no column)
    showOptions*: bool       ## per row a "..." button that opens a line with the refresh interval and the weight
    optionsOpen: int         # row whose options line is open (-1 = none)

proc initFeedEditor*(feeds: seq[FeedRow], userAgent: string, texts = defaultFeedTexts()): FeedEditor =
  result = FeedEditor(original: feeds, newUrl: toBuffer("", FieldCapacity), userAgent: userAgent, texts: texts, optionsOpen: -1)
  for feed in feeds:
    result.rows.add EditRow(enabled: feed.enabled, name: toBuffer(feed.name, FieldCapacity),
                            url: toBuffer(feed.url, FieldCapacity), category: feed.category,
                            refreshMinutes: feed.refreshMinutes, weight: feed.weight)

proc intervalText*(seconds: int): string =
  ## "15 min", "3 h", "1 d": the gap between two checks, short enough for a narrow column.
  if seconds <= 0: ""
  elif seconds < 3600: $max(1, (seconds + 30) div 60) & " min"
  elif seconds < 86400: $((seconds + 1800) div 3600) & " h"
  else: $((seconds + 43200) div 86400) & " d"

proc current(editor: FeedEditor): seq[FeedRow] =
  for row in editor.rows:
    result.add FeedRow(url: fromBuffer(row.url), name: fromBuffer(row.name), category: row.category, enabled: row.enabled,
                       refreshMinutes: row.refreshMinutes, weight: row.weight)

proc result*(editor: FeedEditor): seq[FeedRow] = cleanFeedRows(editor.current)
  ## The list to save.

proc changed*(editor: FeedEditor): bool = editor.result != cleanFeedRows(editor.original)

proc addableUrl(editor: FeedEditor, url: string): bool =
  ## Form and duplicate check (no network): a valid http(s) address that is not in the list yet.
  let before = cleanFeedRows(editor.current).len
  var candidate = editor.current
  candidate.add FeedRow(url: url, enabled: true)
  cleanFeedRows(candidate).len > before

proc finishAdd(editor: FeedEditor, url: string) =
  ## Runs after the "checking" frame is on screen: the request blocks. Only a feed that answers and parses is added,
  ## named after the feed's own title when it has one.
  let previousCursor = SetCursor(LoadCursorW(HINSTANCE(0), IDC_WAIT))
  let outcome = checkFeed(url, CheckTimeoutSec, editor.userAgent, "")
  discard SetCursor(previousCursor)
  let problem = feedCheckMessage(outcome.status, editor.texts)
  if problem.len > 0:
    editor.status = problem
    if editor.onProblem != nil:
      editor.status = ""
      editor.onProblem(editor.texts.notAdded, problem, url)   # not just the status line: it must not be overlooked
    return
  let before = cleanFeedRows(editor.current).len
  var candidate = editor.current
  candidate.add FeedRow(url: url, name: outcome.title.splitWhitespace().join(" "), enabled: true)
  let cleaned = cleanFeedRows(candidate)
  if cleaned.len <= before:   # not addable after all (e.g. a duplicate)
    editor.status = editor.texts.invalidOrDuplicate
    return
  let added = cleaned[^1]
  editor.rows.insert(EditRow(enabled: true, name: toBuffer(added.name, FieldCapacity), url: toBuffer(added.url, FieldCapacity)), 0)
  editor.newUrl = toBuffer("", FieldCapacity)
  editor.status = editor.texts.found.replace("{0}", added.name)

proc addFeed(editor: FeedEditor, dialog: GlassDialog) =
  let url = fromBuffer(editor.newUrl).strip()
  if url.len == 0: return
  if not editor.addableUrl(url):
    editor.status = editor.texts.invalidOrDuplicate
    return
  editor.status = editor.texts.checking
  dialog.runAfterFrame(proc () = editor.finishAdd(url))   # show the status text before the request blocks

proc pickOpmlFile(owner: HWND, save: bool): string =
  ## The Windows open / save dialog for one .opml file; "" when cancelled.
  var path: array[1024, WCHAR]
  if save:
    let name = newWideCString("feeds.opml")
    copyMem(addr path[0], unsafeAddr name[0], (name.len + 1) * 2)
  var filter: seq[WCHAR]   # double-NUL list: newWideCString stops at the first NUL
  for part in ["OPML (*.opml, *.xml)", "*.opml;*.xml", "*.*", "*.*"]:
    let wide = newWideCString(part)
    for index in 0 ..< wide.len: filter.add WCHAR(wide[index])
    filter.add WCHAR(0)
  filter.add WCHAR(0)
  var dialog = OPENFILENAMEW(lStructSize: DWORD(sizeof(OPENFILENAMEW)), hwndOwner: owner,
                             lpstrFilter: cast[LPCWSTR](addr filter[0]), lpstrFile: cast[LPWSTR](addr path[0]),
                             nMaxFile: DWORD(path.len), lpstrDefExt: "opml",
                             Flags: DWORD(if save: OFN_OVERWRITEPROMPT or OFN_PATHMUSTEXIST else: OFN_FILEMUSTEXIST or OFN_PATHMUSTEXIST))
  if (if save: GetSaveFileNameW(addr dialog) else: GetOpenFileNameW(addr dialog)) != 0:
    result = $cast[WideCString](addr path[0])

proc importOpmlFile(editor: FeedEditor, owner: HWND) =
  ## Feeds not in the list yet go to its end, enabled and unchecked (a file can hold hundreds); OK saves them.
  let path = pickOpmlFile(owner, save = false)
  if path.len == 0: return
  var incoming: seq[FeedRow]
  try: incoming = opmlFeedRows(readFile(path))
  except IOError as error:
    editor.status = editor.texts.fileFailed & error.msg
    return
  let before = cleanFeedRows(editor.current).len
  let cleaned = cleanFeedRows(editor.current & incoming)
  for added in cleaned[before .. ^1]:
    editor.rows.add EditRow(enabled: true, name: toBuffer(added.name, FieldCapacity), url: toBuffer(added.url, FieldCapacity),
                            category: added.category)
  editor.status = if cleaned.len > before: editor.texts.imported.replace("{0}", $(cleaned.len - before))
                  else: editor.texts.nothingImported

proc exportOpmlFile(editor: FeedEditor, owner: HWND) =
  ## What the list shows now (also unsaved edits and switched-off feeds).
  let path = pickOpmlFile(owner, save = true)
  if path.len == 0: return
  let rows = editor.result
  try:
    writeFile(path, toOpml(rows))
    editor.status = editor.texts.exported.replace("{0}", $rows.len)
  except IOError as error:
    editor.status = editor.texts.fileFailed & error.msg

proc drawAddCard(editor: FeedEditor, dialog: GlassDialog, x, y, w: float32) =
  if beginCard("##addfeed", x, y, w, AddCardHeight):
    cursor(14, 12); itemWidth(w - 28 - 8 - 120); discard input("##newurl", editor.newUrl)
    cursor(w - 14 - 120, 12)
    if button(editor.texts.add, 120, 0): editor.addFeed(dialog)
    # the file dialogs run after the frame: their message loop must not paint into a half-built one
    cursor(14, 44)
    if button(editor.texts.importOpml & "##opmlin", OpmlButtonWidth, 0): dialog.runAfterFrame(proc () = editor.importOpmlFile(dialog.hwnd))
    cursor(14 + OpmlButtonWidth + 8, 44)
    if button(editor.texts.exportOpml & "##opmlout", OpmlButtonWidth, 0): dialog.runAfterFrame(proc () = editor.exportOpmlFile(dialog.hwnd))
    cursor(14, 76); help(editor.texts.addHelp, w - 28)
  endCard()

const UrlX = 46'f32 + NameWidth + 8

proc drawRow(editor: FeedEditor, index: int, rowY, urlWidth, intervalRoom: float32): bool =
  ## One feed of the list; true when its delete button was pressed.
  cursor(8, rowY); discard checkbox("##on" & $index, editor.rows[index].enabled)
  cursor(46, rowY); itemWidth(NameWidth); discard input("##name" & $index, editor.rows[index].name)
  cursor(UrlX, rowY); itemWidth(urlWidth); discard input("##url" & $index, editor.rows[index].url)
  if intervalRoom > 0:
    cursor(UrlX + urlWidth + 8, rowY + 5); textMuted(intervalText(editor.intervals.getOrDefault(fromBuffer(editor.rows[index].url).strip(), 0)))
  cursor(UrlX + urlWidth + 8 + intervalRoom, rowY)
  result = button("x##del" & $index, DeleteWidth, 0)
  if editor.showOptions:
    cursor(UrlX + urlWidth + 8 + intervalRoom + DeleteWidth + 8, rowY)
    if button("...##opt" & $index, DeleteWidth, 0): editor.optionsOpen = if editor.optionsOpen == index: -1 else: index

proc drawRowOptions(editor: FeedEditor, index: int, rowY: float32) =
  cursor(46, rowY + 5); textMuted(editor.texts.minutesLabel)
  cursor(46 + 250, rowY); itemWidth(110); discard spin("##min" & $index, editor.rows[index].refreshMinutes, 0, 1440)
  cursor(46 + 250 + 130, rowY + 5); textMuted(editor.texts.weightLabel)
  cursor(46 + 250 + 130 + 70, rowY); itemWidth(110); discard spin("##weight" & $index, editor.rows[index].weight, -2, 2)

proc drawRows(editor: FeedEditor, urlWidth, intervalRoom: float32) =
  var removeIndex = -1
  var rowY = 6'f32
  for index in 0 ..< editor.rows.len:
    if editor.drawRow(index, rowY, urlWidth, intervalRoom): removeIndex = index
    rowY += RowHeight
    if editor.showOptions and editor.optionsOpen == index:
      editor.drawRowOptions(index, rowY)
      rowY += RowHeight
  if editor.rows.len == 0:
    cursor(10, 10); textMuted(editor.texts.noFeeds)
  if removeIndex >= 0:   # after the loop: the rows were still being drawn
    editor.rows.delete(removeIndex)
    editor.optionsOpen = -1

proc draw*(editor: FeedEditor, dialog: GlassDialog, x, y, w, h: float32) =
  ## The list and the add card inside the rectangle (dialog coordinates).
  let listHeight = h - AddCardHeight - 8
  let buttons = if editor.showOptions: 2 else: 1
  let intervalRoom = if editor.intervals.len > 0: IntervalWidth + 8 else: 0'f32
  let urlWidth = w - 12 - ScrollbarRoom - UrlX - buttons.float32 * (DeleteWidth + 8) - intervalRoom
  if beginList("##feedlist", x, y, w, listHeight):
    editor.drawRows(urlWidth, intervalRoom)
  endCard()
  editor.drawAddCard(dialog, x, y + listHeight + 8, w)
