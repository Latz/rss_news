## The STORIES column: one line per story, headlines wrap.
import std/[unicode, strutils]
import glassui/[glassdialog, imguilite]
import queries/queries
import settings, uistate, uimodel

proc storyRow(r: Reader, i: int, y, w: float32, oneFeed: bool): tuple[height: float32, picked: bool] =
  let s = r.shown[i]
  let titleX = if oneFeed: px(52) else: px(180)
  let wrap = max(w - 20 - titleX - 8, 60)   # headlines wrap; each row is as high as its headline
  let title = (if s.starred: "* " else: "") & s.title
  result.height = max(rowH(), textHeight(title, wrap) + 6)
  cursor(4, y)
  result.picked = selectable("##s" & $s.id, w - 20, result.height - 2)
  if i == r.sel:
    cursor(4, y); rect(3, result.height - 2, HeatRgb)
    if r.scrollSel: ensureVisible()
  cursor(12, y + px(2)); textColored(age(s.published), ageColor(s.published))
  if not oneFeed:
    cursor(px(52), y + px(3)); help(cut(s.feedTitle, 16))
  cursor(titleX, y + px(2))
  if s.read: textMutedWrapped(title, wrap) else: textWrapped(title, wrap)
  if i < r.shown.high:
    cursor(12, y + result.height - 1); rect(w - 36, 1, 0x7A828C, 0.25)   # thin divider between the headlines

proc drawStories*(r: Reader, x, w, h: float32) =
  var pick = -1
  # one feed listed (not a search, which spans all feeds): its name in every row is noise
  let oneFeed = r.feedId != 0 and fromBuffer(r.search).strip().len == 0
  if beginList("##stories", x, ColumnsY, w, h):
    var y = 4'f32
    for i in 0 ..< r.shown.len:
      let row = r.storyRow(i, y, w, oneFeed)
      if row.picked: pick = i
      y += row.height
    if r.shown.len == 0:
      cursor(10, 6); textMuted("Nothing to show.")
  endCard()
  r.scrollSel = false
  if pick >= 0:
    r.select(pick)
    if r.look.layout == lyTitles: r.reading = true
