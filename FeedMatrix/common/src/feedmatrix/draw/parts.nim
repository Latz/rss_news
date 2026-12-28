## What several parts of the frame share: panel title, bars, scrollbar; the top strip; the widths and heights of the panes.
##
## Input:  a place and size in pixels with what to show there; the window's width (drawHeader, layoutPanes).
## Output: the drawing; layoutPanes: the layout... variables of the shared state; barHeight, chromeHeight: a height, 0 = not shown.
import std/[times, math]
from std/unicode import runeLen
import gfx
from ../../../../../SignalGrid/common/src/types import fit, wrap
import win
import ../state/state
import gettext_i18n

useDomain "feedmatrix"

proc panelTitle*(x, y, width: float32, title: string, focused: bool) =
  ## The title row of a pane.
  ## Input:  x, y, width: its place; title: the text; focused: the pane has the focus (lit)
  ## Output: the row drawn
  fillRect(x, y, width, rh, colorRow)
  text(x + cw, y, title, if focused: colorAccent else: colorDim, true)
  hline(x, y + rh - 1, width, if focused: colorAccent else: colorLine)

proc sparkBars*(x, y, width, height: float32, values: openArray[int], barColor: Color) =
  ## A small bar chart; the highest value fills the height.
  ## Input:  x, y, width, height: its place; values: one bar each; barColor: colour of the bars above 0
  ## Output: the chart drawn
  var tallest = 1
  for value in values: tallest = max(tallest, value)
  let barWidth = width / values.len.float32
  for barIndex, value in values:
    let barHeight = if value == 0: 1'f32 else: max(2'f32, height * value.float32 / tallest.float32)
    fillRect(x + barIndex.float32 * barWidth, y + height - barHeight, max(1'f32, barWidth - 1), barHeight, if value == 0: colorDimmer else: barColor)

proc drawHeader*(width: float32) =
  ## The top row: time, stories of the last 48 hours, unread count, feeds and errors, fetch progress.
  ## Input:  width: the window's width
  ## Output: the row drawn, the unread count passed on to the taskbar
  fillRect(0, 0, width, rh, colorBar)
  text(cw, 0, "FEEDMATRIX", colorAccent, true)
  text(cw * 12, 0, now().format("HH:mm"), colorDim)
  text(cw * 18, 0, "48h", colorDim)
  sparkBars(cw * 22, 3, cw * 24, rh - 6, storiesPerHour, colorHot)
  var unread, bad = 0
  for feed in feedList:
    unread += feed.unread
    if feed.error.len > 0: inc bad
  unreadChanged(unread)   # the taskbar badge, where the platform has one
  var x = cw * 48
  let unreadLabel = tr("UNREAD")
  text(x, 0, unreadLabel, colorDim); text(x + cw * float32(unreadLabel.runeLen + 1), 0, $unread, colorAccent, true)
  x += cw * float32(unreadLabel.runeLen + 1 + ($unread).len + 2)
  let feedsLabel = tr("FEEDS")
  text(x, 0, feedsLabel, colorDim)
  x += cw * float32(feedsLabel.runeLen + 1)
  let good = $(feedList.len - bad) & "/" & $feedList.len
  text(x, 0, good, colorGood, true)
  if bad > 0: text(x + cw * float32(good.len + 1), 0, tr("$1 err", [$bad]), colorBad, true)
  if refreshing: textR(width - cw, 0, (if refreshInfo.len > 0: refreshInfo else: tr("fetching")), colorWarn, true)
  elif epochTime() < daemonShownUntil and daemonFetched + daemonNew > 0:
    textR(width - cw, 0, tr("daemon: $1 fetched, $2 new", [$daemonFetched, $daemonNew]), colorWarn, true)
  elif feedStatus.len > 0: textR(width - cw, 0, feedStatus.fit(max(10, int((width - cw * 70) / cw))), colorDim)
  hline(0, rh - 1, width, colorLine)

type BarLook* = enum   # of a scrollbar: thin; wide and grabbable with a track; wide and shown even when everything fits
  barThin, barWide, barAlways

proc scrollbar*(x, top, listHeight: float32, rows, total, pos: int, look = barThin) =
  ## A thumb at the right edge `x` when `total` lines do not fit in `rows`; `pos` = first line shown.
  ## Input:  x: right edge; top, listHeight: its place; rows: lines that fit; total: all lines; pos: first line shown;
  ##         look: see BarLook
  ## Output: the bar drawn, nothing when everything fits (without barAlways)
  if rows <= 0 or (total <= rows and look != barAlways): return
  let thumbHeight = max(8'f32, listHeight * rows.float32 / float32(max(total, rows)))
  let thumbY = top + (listHeight - thumbHeight) * pos.float32 / float32(max(1, total - rows))
  if look != barThin:
    fillRect(x - 8, top, 6, listHeight, colorDimmer.withA(0.15))
    fillRect(x - 8, thumbY, 6, thumbHeight, colorDimmer)
  else: fillRect(x - 3, thumbY, 2, thumbHeight, colorDimmer)

proc barHeight*(): float32 =
  ## The height of a button bar.
  ## Input:  none (mouseMode, density, rh)
  ## Output: pixels, 0 = no bars
  (if mouseMode and density < 2: round(rh * 1.7) else: 0'f32)   # dense / insane: no button bars (F11 and the keys still work)

proc chromeHeight*(): float32 =
  ## The header row on top and the status line at the bottom: dense and insane have neither (the status line shows over the panes
  ## only while / or : is typed).
  ## Input:  none (density, rh)
  ## Output: pixels of one of the two rows, 0 = none
  if density >= 2: 0'f32 else: rh

proc layoutPanes*(width: float32) =
  ## The widths of SOURCES, STORIES and READ for a window `width` wide (narrow windows drop SOURCES, then READ),
  ## kept in the ly* variables for the mouse.
  ## Input:  width: the window's width
  ## Output: the layout... variables; a width of 0 = the pane is not shown
  let cols = width / cw
  let navWidth = if cols >= 70: floor(cw * navCols.float32) else: 0'f32
  # at least 30 characters stay for the stories, however wide the other panes are set
  let readWidth = if showRead and cols >= 110: floor(min((width - navWidth) * readPct.float32 / 100, width - navWidth - cw * 30)) else: 0'f32
  layoutWidth = width
  layoutNavWidth = navWidth
  layoutStoriesX = navWidth
  layoutStoriesWidth = width - navWidth - readWidth
  layoutReadX = width - readWidth
  layoutTopY = chromeHeight() + barHeight()
