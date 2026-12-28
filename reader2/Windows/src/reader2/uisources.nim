## The top strip and the SOURCES column.
import std/[times, sets, unicode, strutils]
import glassui/[glassdialog, imguilite]
import store/store
import uistate, uimodel, uilink, uiactions

proc drawStrip*(r: Reader) =
  var unread, failed = 0
  for f in r.feeds:
    unread += f.unread
    if f.error.len > 0: inc failed
  cursor(16, StripY); textColored(now().format("HH:mm"), HeatRgb)
  cursor(px(70), StripY); text($unread & " unread")
  cursor(px(180), StripY); textMuted($r.feeds.len & " feeds")
  if failed > 0:
    cursor(px(260), StripY); textColored($failed & " failing", 0xE05A4F)
  cursor(px(360), StripY); textMuted(if r.unreadOnly: "[UNREAD]" else: "[ALL]")
  cursor(px(440), StripY); textColored(if r.gridView: "[GRID]" else: "[LIST]", HeatRgb)
  cursor(px(520), StripY); itemWidth(px(260))
  if r.focusSearch: focusNext(); r.focusSearch = false
  if input("##search", r.search):
    r.cellHour = 0; r.sel = -1; r.reload()
  let (winW, _) = r.dialog.size
  let statusW = winW.float32 - px(110) - px(800) - 12   # up to the Settings button
  cursor(px(800), StripY); help(cut(r.status, max(int(statusW / px(6.5)), 0)))
  cursor(winW.float32 - px(110), StripY - 6)
  if button("Settings", px(92), px(26)): r.openSettings()

proc allRow(r: Reader) =
  cursor(4, 4)
  if selectable("##all", r.sourcesW - 20, rowH() - 2): r.feedId = 0; r.folderId = 0; r.cellHour = 0; r.reload()
  if itemRightClicked(): r.menuFolder = 0
  cursor(10, px(6)); textScaled("ALL", 1, r.feedId == 0 and r.folderId == 0)

proc treeLabel(r: Reader, row: TreeRow, x, y: float32, on: bool) =
  if row.failed:
    cursor(x - 7, y + px(8)); rect(4, 4, 0xE05A4F)
  if row.isFolder:
    cursor(x, y + px(5)); icon(if row.id in r.collapsed: "\xEE\x9D\xAC" else: "\xEE\x9C\x8D", 0.6)   # segmdl2 ChevronRight / ChevronDown
  cursor(if row.isFolder: x + px(14) else: x, y + px(2))
  let label = cut(if row.isFolder: row.label.toUpper() else: row.label, int((r.sourcesW - px(74)) / px(8)) - min(row.depth, 6) * 2)
  if row.isFolder: textScaled(label, 0.85, on) elif row.unread > 0: textScaled(label, 1, on) else: textMuted(label)
  if row.unread > 0:
    cursor(r.sourcesW - px(50), y + px(3)); help($row.unread)

proc treeRow(r: Reader, i: int, y: float32): tuple[picked, toggled: bool] =
  let row = r.tree[i]
  let x = 10 + float32(min(row.depth, 6)) * px(12)
  let on = (row.isFolder and row.id == r.folderId) or (not row.isFolder and row.id == r.feedId and r.folderId == 0)
  cursor(4, y)
  result.picked = selectable("##t" & $i, r.sourcesW - 20, rowH() - 2)
  if itemRightClicked(): r.menuFolder = row.folderId
  result.toggled = row.isFolder and itemDoubleClicked()
  if on: ensureVisible()
  r.treeLabel(row, x, y, on)

proc toggleFolder(r: Reader, id: int64) =
  ## Double click on a folder: open / close it.
  if id in r.collapsed: r.collapsed.excl id else: r.collapsed.incl id
  r.reloadCounts()

proc drawSources*(r: Reader, h: float32) =
  var pick = -1
  var toggle = 0'i64
  r.menuFolder = -1
  if beginList("##sources", 14, ColumnsY, r.sourcesW, h):
    r.allRow()
    var y = 4 + rowH()
    for i in 0 ..< r.tree.len:
      if i >= r.tree.len: break   # "ALL" reloads inside the frame: the tree may have shrunk
      let hit = r.treeRow(i, y)
      if hit.picked: pick = i
      if hit.toggled: toggle = r.tree[i].id
      y += rowH()
  endCard()
  if pick >= 0: r.pickSource(r.tree[pick])
  if toggle != 0: r.toggleFolder(toggle)
  r.sourceMenu()   # outside the list: the popup is opened and drawn at the window's ID level
