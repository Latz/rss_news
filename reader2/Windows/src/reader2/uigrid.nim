## The time grid: stories per feed and hour, instead of STORIES and READ.
import std/[times, tables, unicode]
import glassui/[glassdialog, imguilite]
import grid
import uistate, uimodel

proc hourLabels(r: Reader, labelW, cw: float32) =
  for col in countup(0, grid.Hours - 1, 6):   # every 6 hours, oldest left
    cursor(labelW + float32(col) * cw, 4)
    help(fromUnix((r.heat.firstHour + col) * 3600).local.format("HH") & "h")

proc feedCells(r: Reader, f: auto, y, w, cw: float32): int64 =
  ## One feed's row; the unix hour of a clicked cell with stories, else 0.
  let labelW = px(190)
  let counts = r.heat.counts.getOrDefault(f.id)
  cursor(4, y)
  if selectable("##g" & $f.id, w - 20, rowH() - 2):
    let col = int((itemMouseX() - labelW + 4) / cw)
    if col in 0 ..< grid.Hours and counts[col] > 0: result = r.heat.firstHour + col
  cursor(10, y + px(3)); help(cut(f.title, 24))
  for col in 0 ..< grid.Hours:
    cursor(labelW + float32(col) * cw, y + 2)
    let level = r.heat.level(counts[col])
    rect(cw - 1, rowH() - 6, HeatRgb, if level > 0: level else: 0.06)

proc openCell(r: Reader, feed, hour: int64) =
  r.feedId = feed; r.folderId = 0; r.cellHour = hour; r.gridView = false
  r.search = toBuffer("", 256); r.sel = -1; r.reload()
  r.status = $r.shown.len & " stories " & fromUnix(hour * 3600).local.format("ddd HH") & ":00" & " (pick a feed to leave)"

proc drawGrid*(r: Reader, x, w, h: float32) =
  let labelW = px(190)
  let cw = (w - labelW - 30) / grid.Hours.float32
  var pick: tuple[feed, hour: int64]
  if beginList("##grid", x, ColumnsY, w, h):
    r.hourLabels(labelW, cw)
    var y = 4 + rowH()
    for f in r.feeds:
      let hour = r.feedCells(f, y, w, cw)
      if hour != 0: pick = (f.id, hour)
      y += rowH()
  endCard()
  if pick.feed != 0: r.openCell(pick.feed, pick.hour)
